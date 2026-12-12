import CodexProtocol
import Combine
import CryptoKit
import Foundation

@MainActor
final class WorkspaceModel: ObservableObject {
    enum State: Equatable { case offline, connecting, ready, reconnecting }
    struct ConnectionChanged: LocalizedError {
        var errorDescription: String? { "The active server or conversation changed." }
    }

    @Published private(set) var servers = ServerProfiles.load()
    @Published private(set) var server: ServerProfile?
    @Published private(set) var signedInAccount: BridgeAccount?
    private var pendingAccount: ServerProfile?
    var readOnlyAccount: Bool { signedInAccount?.group == .viewer }
    private var mayDeleteOnHost: Bool { signedInAccount == nil || signedInAccount?.group == .maintainer }
    private func accountAllowsMessage(_ skill: JSONValue?) -> Bool {
        guard !readOnlyAccount else { report(AccountGateway.Error.forbidden); return false }
        if signedInAccount != nil && skill != nil {
            notification = NSLocalizedString("This gateway does not allow direct skill attachments.", comment: "")
            return false
        }
        return true
    }
    @Published private(set) var state: State = .offline
    @Published private(set) var threads: [ThreadSummary] = []
    @Published private(set) var hiddenThreads: [ThreadSummary] = []
    enum HistorySyncPhase { case idle, running, paused, complete, unsupported, failed }
    @Published private(set) var historySyncPhase: HistorySyncPhase = .idle
    @Published private(set) var historySyncCount = 0
    var historySyncRunning: Bool { historySyncPhase == .running }
    private var historySyncJob: Task<Void, Never>?
    private var historySyncTicket = UUID()
    private var forkPoints: [String: String] = [:]
    private var unsupportedTurnFork = false
    private var unsupportedDelete = false
    @Published private(set) var selected: ThreadSummary?
    @Published private(set) var items: [TranscriptItem] = []
    @Published private(set) var approvals: [Approval] = []
    @Published private(set) var busy = false
    @Published private(set) var loadingThread = false
    @Published private(set) var running = false
    @Published private(set) var nextThreadCursor: String?
    @Published private(set) var nextTurnCursor: String?
    @Published private(set) var notification: String?
    @Published private(set) var contextFraction: Double?
    @Published private(set) var contextUsedTokens: Int64?
    @Published private(set) var contextWindowTokens: Int64?
    @Published private(set) var pinned: Set<String> = []
    @Published private(set) var availableModels: [JSONValue] = []
    @Published private(set) var gatewayWorkspaces: [String] = []
    @Published private(set) var pairedGateway = false
    @Published var draft = "" {
        didSet { if !restoringDraft { scheduleDraftSave() } }
    }
    @Published var workspacePath = "" {
        didSet { if !restoringDraft { scheduleDraftSave() } }
    }
    @Published private(set) var mobileCapabilities: [String: JSONValue] = [:]
    @Published private(set) var queuedMessages: [QueuedMessage] = []
    @Published var cacheLimitMB = max(1, min(2048, UserDefaults.standard.object(forKey: "historyLimitMB") as? Int ?? 256)) {
        didSet {
            if !(1...2048).contains(cacheLimitMB) {
                cacheLimitMB = min(2048, max(1, cacheLimitMB))
            }
            UserDefaults.standard.set(cacheLimitMB, forKey: "historyLimitMB")
            let bytes = cacheLimitMB * 1_000_000
            Task {
                do { try await historyCache.trim(to: bytes) }
                catch { report(error) }
            }
        }
    }
    @Published private(set) var preferredModel: String?
    @Published private(set) var preferredProvider: String?
    @Published private(set) var providerRoutes = ProviderRoutes(advertisement: nil)
    @Published var reasoningEffort: String?
    @Published var importingAttachment = false
    @Published private(set) var attachmentProgress: Double?
    @Published var attachment: DraftAttachment? {
        didSet { if !restoringDraft { scheduleDraftSave() } }
    }
    @Published var skillMention: JSONValue? {
        didSet { if !restoringDraft { scheduleDraftSave() } }
    }

    private var simulatorCredential: [UUID: String] = [:]
    private let connection = AppServerConnection()
    private let web = WebGatewayConnection()
    private var webInstance: String?
    private var webMessageItem: String?
    private var webApprovalTargets: [JSONValue: [String: JSONValue]] = [:]
    @Published private(set) var historyListLoading = false
    @Published private(set) var historyListError: String?
    private var cliHistoryOnly = false
    private var historyProjectOnly = false
    private var listedScope: HostHistoryQuery?
    private var indexDirectory: String? {
        authorizedDirectory ?? (historyProjectOnly && !workspacePath.isEmpty ? workspacePath : nil)
    }
    private let historyCache = HistoryCache(inMemory: VisualFixture.enabled)
    private var queueReady = false
    private var queuedAfterTurn: String?
    private var sendingQueueID: UUID?
    private var snapshotLoaded = false
    private var lastWebSequence: [String: Int64] = [:]
    var usesWebGateway: Bool { server?.isWebGateway == true }
    var webWorkspaceForTools: String? {
        if let selected, !selected.readOnly, !selected.directory.isEmpty { return selected.directory }
        if !workspacePath.isEmpty { return workspacePath }
        return gatewayWorkspaces.first
    }
    private let localStore = LocalWorkspaceStore(inMemory: VisualFixture.enabled)
    private var draftTask: Task<Void, Never>?
    private var restoringDraft = false
    private var transcript = Transcript()
    private var bufferedDeltas: [(id: String, kind: String, text: String)] = []
    private var refreshTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var activeTurn: String?
    private var finishedTurns: Set<String> = []
    private var epoch = UUID()
    private var selection = UUID()
    private var listing = UUID()
    private var snapshotEvents: [RPCMessage]?
    private var olderHistory: [TranscriptItem] = []
    private var loadedTurnIDs: Set<String> = []
    private var foreground = true
    private var listQuery = ""
    private var archived = false
    private var resumedThread: String?
    private var reconstructing = false

    init() {
        connection.onMessage = { [weak self] in self?.process($0) }
        connection.onDisconnect = { [weak self] in self?.lostConnection($0) }
        web.onEvent = { [weak self] in self?.processWeb($0) }
        web.onDisconnect = { [weak self] in self?.lostConnection($0) }
        web.onPairing = { [weak self] in
            self?.notification = "Approve this device in Codex-Mobile-Web."
        }
        #if DEBUG && targetEnvironment(simulator)
        if VisualFixture.enabled {
            // No saved connection or synthetic response injection: the standard
            // login, Socket.IO handshake, history and model requests still run.
            let fixture = ServerProfile(name: "Mock", address: VisualFixture.address)
            simulatorCredential[fixture.id] = "test-enrollment"
            servers = [fixture]
            switchServer(fixture)
        }
        #endif
    }

    func saveServer(name: String, address: String, token: String, editing: ServerProfile?) throws -> ServerProfile {
        guard editing?.accountId == nil else { throw AccountGateway.Error.identity }
        guard let url = validatedAddress(address) else {
            throw RPCError(code: -1, message: "Enter the HTTPS URL of Codex-Mobile-Web or a WSS App Server address.")
        }
        let secret = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard secret.utf8.count <= 8192, secret.unicodeScalars.allSatisfy({ (33...126).contains($0.value) }) else {
            throw RPCError(code: -1, message: "Enter a valid bearer token.")
        }
        let isSameAddress = editing?.address == url.absoluteString
        guard !secret.isEmpty || isSameAddress else {
            throw RPCError(code: -1, message: "A bearer token is required for this endpoint.")
        }
        // A changed principal gets a new namespace. Retain the old profile and
        // its outbox until the owner explicitly removes it.
        var profileID = UUID()
        if let editing, isSameAddress {
            if secret.isEmpty {
                profileID = editing.id
            } else {
                let existing = allowsSimulatorGateway(url) ? simulatorCredential[editing.id] :
                    try ServerProfiles.token(for: editing.id)
                if secret == existing { profileID = editing.id }
            }
        }
        let profile = ServerProfile(id: profileID,
                                    name: name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                    ? (url.host ?? "Server") : name,
                                    address: url.absoluteString)
        if allowsSimulatorGateway(url) {
            if !secret.isEmpty { simulatorCredential[profile.id] = secret }
        } else {
            if !isSameAddress { try ServerProfiles.deleteToken(for: profile.id, slot: "web-device") }
            if !secret.isEmpty { try ServerProfiles.setToken(secret, for: profile.id) }
        }
        servers.removeAll { $0.id == profile.id }
        servers.append(profile)
        ServerProfiles.save(servers)
        if let editing, server?.id == editing.id { switchServer(profile) }
        return profile
    }

    func removeServer(_ profile: ServerProfile) throws {
        if server?.id == profile.id || pendingAccount?.id == profile.id { switchServer(nil) }
        try localStore.remove(server: profile.id)
        if profile.accountId != nil {
            UserDefaults.standard.removeObject(forKey: "personalPromptLibrary." + profile.id.uuidString)
        }
        Task {
            do { try await historyCache.clear(server: profile.id) }
            catch { report(error) }
        }
        if let url = URL(string: profile.address), allowsSimulatorGateway(url) {
            simulatorCredential.removeValue(forKey: profile.id)
        } else {
            try ServerProfiles.deleteToken(for: profile.id)
            try ServerProfiles.deleteToken(for: profile.id, slot: "web-device")
        }
        servers.removeAll { $0.id == profile.id }
        ServerProfiles.save(servers)
    }

    func switchServer(_ profile: ServerProfile?) {
        selectServer(profile, recoveringAccount: false)
    }

    private func selectServer(_ profile: ServerProfile?, recoveringAccount: Bool) {
        saveDraftNow()
        stopHistorySync()
        historySyncPhase = .idle
        historySyncCount = 0
        epoch = UUID()
        reconnectTask?.cancel()
        reconnectTask = nil
        connection.close()
        web.close()
        pairedGateway = false
        gatewayWorkspaces = []
        cliHistoryOnly = false
        historyProjectOnly = false
        historyListLoading = false
        historyListError = nil
        listedScope = nil
        mobileCapabilities = [:]
        providerRoutes = ProviderRoutes(advertisement: nil)
        availableModels = []
        attachmentProgress = nil
        webApprovalTargets = [:]
        listing = UUID()
        listQuery = ""
        archived = false
        sendingQueueID = nil
        restoringDraft = true
        selection = UUID()
        selected = nil
        resumedThread = nil
        replaceTranscript()
        workspacePath = ""
        preferredModel = nil
        preferredProvider = nil
        reasoningEffort = nil
        threads = []
        hiddenThreads = []
        unsupportedTurnFork = false
        unsupportedDelete = false
        nextThreadCursor = nil
        approvals = []
        notification = nil
        busy = false
        signedInAccount = nil
        pendingAccount = profile?.accountId == nil ? nil : profile
        server = pendingAccount == nil ? profile : nil
        pinned = []
        restoreLocalState(server)
        state = .offline
        if recoveringAccount {
            state = .reconnecting
            scheduleReconnect()
        } else if let profile {
            state = .connecting
            let current = epoch
            Task { await connect(profile, epoch: current, recovering: false) }
        }
    }

    private func restoreLocalState(_ profile: ServerProfile?) {
        restoringDraft = true
        if let profile {
            do {
                if let sweep: HistorySweep = try localStore.setting(key: "historySweep", server: profile.id),
                   sweep.workspace == authorizedDirectory {
                    historySyncCount = sweep.visited
                    historySyncPhase = .paused
                }
                pinned = try localStore.pins(server: profile.id)
                hiddenThreads = try localStore.setting(key: "hidden", server: profile.id) ?? []
                workspacePath = try localStore.setting(key: "workspace", server: profile.id) ?? ""
                selected = try localStore.setting(key: "selected", server: profile.id)
                if selected?.owner == nil { selected?.owner = profile.id }
                if let selected, !authorized(selected) { self.selected = nil }
                hiddenThreads = hiddenThreads.filter { authorized($0) }
            } catch { report(error) }
        }
        recallModel()
        loadDraft()
    }

    func setForeground(_ isActive: Bool) {
        let returning = isActive && !foreground
        foreground = isActive
        if !isActive {
            stopHistorySync()
            saveDraftNow()
            return
        }
        if state == .reconnecting { scheduleReconnect() }
        if returning, state == .ready, let selected, !busy, !loadingThread {
            // The OS may suspend an apparently open socket. Re-read, but do
            // not infer that an unacknowledged action needs to be repeated.
            let requested = selection
            queueReady = false
            Task {
                guard requested == selection, foreground, !loadingThread, !busy else { return }
                await restore(selected, selection: requested)
            }
        }
    }

    func dismissNotice() { notification = nil }

    func newConversation() {
        saveDraftNow()
        selection = UUID()
        selected = nil
        resumedThread = nil
        replaceTranscript()
        recallModel()
        loadDraft()
        rememberSelection()
    }

    var selectedCatalogModel: JSONValue? {
        let provider = preferredProvider ?? (providerRoutes.ids.isEmpty ? nil : selected?.modelProvider ?? providerRoutes.primary)
        let rows = availableModels.filter { ModelRoute($0)?.provider == provider }
        if let id = preferredModel ?? selected?.model {
            return rows.first { $0["model"].string == id || $0["id"].string == id }
        }
        return rows.first { $0["isDefault"].boolean == true }
    }

    var modelButtonTitle: String {
        if let name = selectedCatalogModel?["displayName"].string {
            return name.components(separatedBy: " · ").last ?? name
        }
        return preferredModel ?? selected?.model ?? "Choose Model"
    }

    var displayedReasoningEffort: String? {
        reasoningEffort ?? selectedCatalogModel?["defaultReasoningEffort"].string
    }

    var supportedReasoningEfforts: [String] {
        selectedCatalogModel?["supportedReasoningEfforts"].array.compactMap { $0["reasoningEffort"].string } ?? []
    }

    func executionPermissions() async throws -> (sandbox: String?, approval: String?) {
        if signedInAccount != nil { return (nil, nil) }
        var params: [String: JSONValue] = [:]
        let cwd = selected?.directory ?? workspacePath
        if !cwd.isEmpty { params["cwd"] = .string(cwd) }
        if usesWebGateway {
            let effective = try await web.event("session-settings:read", params)["effective"]
            return (effective["sandboxPolicy"]["type"].string ?? effective["sandboxPolicy"].string,
                    effective["approvalPolicy"].string)
        }
        params["includeLayers"] = .bool(false)
        let config = try await rpc("config/read", params)["config"]
        return (config["sandbox_mode"].string, config["approval_policy"].string)
    }

    private func updateContextUsage(_ tokenUsage: JSONValue) {
        guard let used = tokenUsage["last"]["totalTokens"].integer,
              let window = tokenUsage["modelContextWindow"].integer, used >= 0, window > 0 else { return }
        contextUsedTokens = used
        contextWindowTokens = window
        contextFraction = min(Double(used) / Double(window), 1)
    }


    var selectedRoute: ModelRoute? {
        preferredModel.map { ModelRoute(model: $0, provider: preferredProvider) }
    }

    var catalogProvider: String? {
        for id in [preferredProvider, selected?.modelProvider, providerRoutes.primary].compactMap({ $0 }) {
            if providerRoutes.ids.contains(id) { return id }
        }
        return providerRoutes.ids.first
    }

    func chooseModel(_ id: String?, effort: String? = nil) {
        // Effort controls must not lose the chosen provider.
        chooseRoute(id.map { ModelRoute(model: $0, provider: preferredProvider) }, effort: effort)
    }

    func chooseRoute(_ route: ModelRoute?, effort: String? = nil) {
        guard !busy, !running, !loadingThread, state == .ready else { return }
        do {
            if route != nil { try validateRoute(route) }
            preferredModel = route?.model
            preferredProvider = route?.provider
            reasoningEffort = effort
            guard let server else { return }
            try localStore.saveSetting(ModelChoice(model: preferredModel, effort: effort, provider: preferredProvider),
                                       key: "model", server: server.id, thread: selected?.id ?? "")
        } catch { report(error) }
    }

    private func validateRoute(_ route: ModelRoute?) throws {
        try providerRoutes.validate(route, threadProvider: selected?.modelProvider, existing: selected != nil)
    }

    private func applyChatAdapter() {
        guard mobileCapabilities["chatAdapter"]?.boolean == true, signedInAccount == nil else { return }
        let ids = mobileCapabilities["chatModels"]?.array.compactMap(\.string) ?? []
        providerRoutes = ProviderRoutes(chatModels: ids)
        availableModels = ids.map { id in
            .object(["id": .string(id), "model": .string(id), "displayName": .string(id),
                     "isDefault": .bool(id == ids.first), "modelProvider": .string("mobile_chat")])
        }
    }

    // The older Web transport and the scoped account policy do not advertise
    // modelProvider overrides. Never probe around the gateway policy.
    func refreshProviders() async {
        guard state == .ready, !usesWebGateway, signedInAccount == nil else { return }
        if mobileCapabilities["chatAdapter"]?.boolean == true { applyChatAdapter(); return }
        let requested = epoch
        let response = try? await rpc("modelProvider/list")
        guard requested == epoch, state == .ready else { return }
        if mobileCapabilities["chatAdapter"]?.boolean == true { applyChatAdapter(); return }
        let next = ProviderRoutes(advertisement: response)
        if next != providerRoutes {
            availableModels = []
            providerRoutes = next
        }
    }

    func modelPage(provider: String?, includeHidden: Bool, cursor: String? = nil) async throws -> JSONValue {
        if providerRoutes.chatModels != nil {
            guard provider == "mobile_chat" else { throw ProviderRouteError.unsupported }
            return .object(["data": .array(availableModels)])
        }
        var params: [String: JSONValue] = ["limit": .number(100), "includeHidden": .bool(includeHidden)]
        if let cursor { params["cursor"] = .string(cursor) }
        if let provider {
            guard providerRoutes.ids.contains(provider) else { throw ProviderRouteError.unsupported }
            params["modelProvider"] = .string(provider)
        }
        let cwd = selected?.directory ?? workspacePath
        if usesWebGateway, !cwd.isEmpty { params["cwd"] = .string(cwd) }
        let routes = providerRoutes
        let response = try await rpc("model/list", params)
        guard routes == providerRoutes else { throw ConnectionChanged() }
        let rows = try response["data"].array.map { try routes.qualify($0, for: provider) }
        return .object(["data": .array(rows), "nextCursor": response["nextCursor"]])
    }

    func refreshModels() async {
        guard state == .ready else { return }
        let requested = epoch
        await refreshProviders()
        guard requested == epoch, state == .ready, providerRoutes.chatModels == nil else { return }
        let provider = catalogProvider
        do {
            var cursor: String?
            var visited: Set<String> = []
            var rows: [JSONValue] = []
            repeat {
                let response = try await modelPage(provider: provider, includeHidden: false, cursor: cursor)
                guard requested == epoch else { return }
                rows += response["data"].array
                guard let next = response["nextCursor"].string, !next.isEmpty,
                      visited.insert(next).inserted, visited.count < 100 else { break }
                cursor = next
            } while !Task.isCancelled
            mergeModelCatalog(rows, serverID: server?.id)
        } catch { if requested == epoch { report(error) } }
    }

    func mergeModelCatalog(_ entries: [JSONValue], serverID: UUID?) {
        guard server?.id == serverID, serverID != nil else { return }
        availableModels = ProviderRoutes.merging(availableModels, entries)
    }

    func togglePin(_ thread: ThreadSummary) {
        guard let server, thread.owner == server.id else { return }
        let pin = !pinned.contains(thread.id)
        do {
            try localStore.setPin(pin, server: server.id, thread: thread.id)
            if pin { pinned.insert(thread.id) } else { pinned.remove(thread.id) }
        } catch { report(error) }
    }

    /// Scope applied to both fresh and previously cached records. A single-
    /// user App Server's default is its own entire authorized history.
    private var authorizedDirectory: String? {
        if let account = signedInAccount { return account.workspace }
        if mobileCapabilities["accounts"]?.boolean == true { return mobileCapabilities["workspaceRoot"]?.string }
        if usesWebGateway, !workspacePath.isEmpty { return workspacePath }
        return nil
    }

    private func authorized(_ thread: ThreadSummary) -> Bool {
        guard let server else { return false }
        return HostHistoryQuery(server: server.id, directory: authorizedDirectory).contains(thread)
    }

    func refreshThreads(query: String, archived: Bool, more: Bool = false, rootHistory: Bool? = nil,
                        projectOnly: Bool? = nil) async {
        guard state == .ready, let server else { return }
        let cliOnly = !usesWebGateway && (rootHistory ?? cliHistoryOnly)
        let project = (projectOnly ?? historyProjectOnly) && !workspacePath.isEmpty
        let scope = HostHistoryQuery(server: server.id,
            directory: authorizedDirectory ?? (project ? workspacePath : nil),
            cliOnly: cliOnly, archived: archived, search: query, web: usesWebGateway)
        guard !more || (nextThreadCursor != nil && scope == listedScope) else { return }
        if historyListLoading && scope == listedScope { return }
        if listedScope != scope {
            threads = []
            nextThreadCursor = nil
        }
        listedScope = scope
        let requested = UUID()
        listing = requested
        listQuery = query
        self.archived = archived
        cliHistoryOnly = cliOnly
        historyProjectOnly = project
        historyListLoading = true
        historyListError = nil
        defer { if requested == listing { historyListLoading = false } }
        do {
            var cursor = more ? nextThreadCursor : nil
            var seen = Set(more ? threads.map(\.id) : [])
            var results: [ThreadSummary] = []
            var visited: Set<String> = []
            // A page may contain only hidden rows. Bound automatic advances;
            // retain the actual cursor for an explicit "More" request.
            for _ in 0..<3 {
                if let cursor, !visited.insert(cursor).inserted { throw HostHistoryQuery.Failure.cursor }
                let params = scope.params(limit: 35, cursor: cursor)
                let result = try await rpc("thread/list", params)
                guard requested == listing, self.server?.id == server.id else { return }
                let page = try scope.read(result, after: cursor)
                let hidden = Set(hiddenThreads.map(\.id))
                for thread in page.threads where authorized(thread) && !hidden.contains(thread.id) {
                    if seen.insert(thread.id).inserted { results.append(thread) }
                }
                cursor = page.next
                if !results.isEmpty || cursor == nil { break }
            }
            threads = more ? threads + results : results
            nextThreadCursor = cursor
        } catch {
            guard requested == listing, !(error is CancellationError), !(error is ConnectionChanged) else { return }
            historyListError = (error as? HostHistoryQuery.Failure)?.localizedDescription ??
                NSLocalizedString("Could not load host history. Check the connection and account access.", comment: "")
            if !more { nextThreadCursor = nil }
        }
    }


    func open(_ thread: ThreadSummary) async {
        guard state == .ready, authorized(thread) else { report(HostHistoryQuery.Failure.scope); return }
        saveDraftNow()
        selection = UUID()
        let requested = selection
        selected = thread
        resumedThread = nil
        replaceTranscript()
        recallModel()
        loadDraft()
        rememberSelection()
        await restore(thread, selection: requested)
    }

    func moreHistory() async {
        guard let selected, let cursor = nextTurnCursor, !loadingThread else { return }
        let requested = selection
        loadingThread = true
        defer { if selection == requested { loadingThread = false } }
        do {
            let page = try await turnPage(selected.id, cursor: cursor)
            guard selection == requested else { return }
            var merged = Transcript()
            let next = try HistorySweep.cursor(page)
            if next == cursor { throw HostHistoryQuery.Failure.cursor }
            for turn in try HostHistoryQuery.fullTurns(page["data"]).reversed() {
                guard let id = turn["id"].string, loadedTurnIDs.insert(id).inserted else { continue }
                recordForkPoints(turn)
                for item in turn["items"].array { merged.upsert(item) }
            }
            indexHistory(merged.items)
            olderHistory.insert(contentsOf: merged.items, at: 0)
            nextTurnCursor = next
            publishItems()
        } catch { report(error) }
    }

    private func canSendAttachment(_ value: DraftAttachment?) -> Bool {
        guard !importingAttachment else { report(AttachmentIssue.busy); return false }
        guard let file = value?.document else { return true }
        do {
            try file.validate()
            if !usesWebGateway && mobileCapabilities["attachments"]?.boolean != true {
                _ = try file.textPart(uploadedPath: nil)
            }
            return true
        } catch { report(error); return false }
    }

    /// Only reached on Send or when a previously authorized outbox item runs.
    /// Never reuse a partial upload after a socket or conversation switch.
    private func prepareInput(_ message: QueuedMessage) async throws -> [JSONValue] {
        guard let file = message.document, mobileCapabilities["attachments"]?.boolean == true else {
            return try message.checkedNativeInput()
        }
        try file.validate()
        let session = epoch, context = selection
        let digest = await Task.detached(priority: .userInitiated) {
            SHA256.hash(data: file.data).map { String(format: "%02x", $0) }.joined()
        }.value
        func verifyContext() throws {
            try Task.checkCancellation()
            guard epoch == session, selection == context, !usesWebGateway, !readOnlyAccount,
                  mobileCapabilities["attachments"]?.boolean == true else { throw AttachmentIssue.changed }
        }
        try verifyContext()
        attachmentProgress = 0
        defer { if session == epoch { attachmentProgress = nil } }
        var token: String?
        do {
            let begin = try await rpc("mobile/attachments/begin", [
                "name": .string(file.name), "size": .number(Int64(file.data.count)), "sha256": .string(digest)
            ])
            guard let id = begin["id"].string, id.utf8.count == 32, id.allSatisfy({ $0.isHexDigit }),
                  let block = begin["chunkSize"].integer, (1...262_144).contains(block) else { throw AttachmentIssue.lost }
            token = id
            for start in stride(from: 0, to: file.data.count, by: Int(block)) {
                try verifyContext()
                let end = min(start + Int(block), file.data.count)
                let response = try await rpc("mobile/attachments/chunk", [
                    "id": .string(id), "offset": .number(Int64(start)),
                    "data": .string(file.data[start..<end].base64EncodedString())
                ])
                guard response["offset"].integer == Int64(end) else { throw AttachmentIssue.lost }
                try verifyContext()
                attachmentProgress = Double(end) / Double(file.data.count)
            }
            try verifyContext()
            let result = try await rpc("mobile/attachments/finish", ["id": .string(id)])
            token = nil
            try verifyContext()
            guard result["size"].integer == Int64(file.data.count), result["sha256"].string == digest,
                  let path = result["path"].string, path.utf8.count <= 4096,
                  path.contains("/.codex-mobile-attachments/" + id + "-"),
                  (path as NSString).lastPathComponent.hasPrefix(id + "-") else { throw AttachmentIssue.lost }
            return try message.checkedNativeInput(uploadedPath: path)
        } catch {
            if let token, epoch == session, state == .ready {
                _ = try? await rpc("mobile/attachments/cancel", ["id": .string(token)])
            }
            if let failure = error as? RPCError {
                if failure.message == "attachment_quota" { throw AttachmentIssue.quota }
                if failure.message == "attachments_disabled_or_unsafe" { throw AttachmentIssue.unsupported }
                if failure.message == "attachment_busy" { throw AttachmentIssue.busy }
            }
            throw error
        }
    }

    func send() async {
        guard accountAllowsMessage(skillMention) else { return }
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let selectedAttachment = attachment
        let mention = skillMention
        guard state == .ready, !busy, !loadingThread, selected?.readOnly != true,
              !text.isEmpty || selectedAttachment != nil || mention != nil else { return }
        guard canSendAttachment(selectedAttachment) else { return }
        if selected != nil && !snapshotLoaded {
            notification = "Reload the conversation to confirm its current state before sending."
            return
        }
        do { try validateRoute(selectedRoute) } catch { report(error); return }
        if usesWebGateway {
            await sendWeb(text: text, attachment: selectedAttachment, mention: mention)
            return
        }
        guard text.utf8.count <= 96_000 else {
            notification = "The message exceeds the 96 KB client limit."
            return
        }
        let requestEpoch = epoch
        let requestSelection = selection
        let message = QueuedMessage(text: text, model: preferredModel, effort: reasoningEffort,
                                     image: selectedAttachment?.imageData, document: selectedAttachment?.document, skill: mention, provider: preferredProvider)
        busy = true
        defer { if requestEpoch == epoch { busy = false; advanceAfterCompletion() } }
        do {
            var thread = selected
            if thread == nil {
                var params = try providerRoutes.start(message.route)
                if !workspacePath.isEmpty { params["cwd"] = .string(workspacePath) }
                let result = try await rpc("thread/start", params)
                guard requestSelection == selection else { throw ConnectionChanged() }
                let expected = message.provider ?? (providerRoutes.chatModels == nil ? nil : "mobile_chat")
                let confirmed = try ProviderRoutes.confirm(result, expected: expected, model: message.provider == nil ? nil : message.model)
                guard var created = ThreadSummary(result["thread"], owner: server?.id) else { throw AppServerConnection.Failure.malformed }
                created.modelProvider = confirmed
                adoptThread(created)
                snapshotLoaded = true
                resumedThread = created.id
                thread = created
            }
            guard let thread else { throw AppServerConnection.Failure.malformed }
            if resumedThread != thread.id { try await resume(thread.id, selection: requestSelection) }
            guard requestSelection == selection else { throw ConnectionChanged() }
            try validateRoute(message.route)
            let intendedTurn = activeTurn
            let input = try await prepareInput(message)
            guard requestSelection == selection, requestEpoch == epoch, activeTurn == intendedTurn,
                  thread.id == selected?.id else { throw AttachmentIssue.changed }
            var params: [String: JSONValue] = ["threadId": .string(thread.id), "input": .array(input)]
            if let activeTurn {
                params["expectedTurnId"] = .string(activeTurn)
                _ = try await rpc("turn/steer", params)
            } else {
                guard !running else {
                    throw RPCError(code: -1, message: "The active turn is still syncing. Wait for its status before sending.")
                }
                if let model = message.model { params["model"] = .string(model) }
                if let effort = message.effort { params["effort"] = .string(effort) }
                let result = try await rpc("turn/start", params)
                guard result["turn"]["id"].string != nil else { throw AppServerConnection.Failure.malformed }
                if requestSelection == selection { updateTurn(result["turn"]) }
            }
            if requestSelection == selection {
                if draft.trimmingCharacters(in: .whitespacesAndNewlines) == text { draft = "" }
                if attachment?.id == selectedAttachment?.id { attachment = nil }
                if skillMention == mention { skillMention = nil }
                saveDraftNow()
            }
            await refreshThreads(query: listQuery, archived: archived)
        } catch { if requestEpoch == epoch { report(error) } }
    }

    func interrupt() async {
        guard !readOnlyAccount else { return }
        if usesWebGateway {
            guard let webInstance, selected?.readOnly != true else { return }
            do {
                var target: [String: JSONValue] = ["instanceId": .string(webInstance)]
                if let selected { target["threadId"] = .string(selected.id) }
                if let activeTurn { target["turnId"] = .string(activeTurn) }
                _ = try await web.event("user:interrupt", target)
            } catch { report(error) }
            return
        }
        guard let selected, let activeTurn else { return }
        do { _ = try await rpc("turn/interrupt", ["threadId": .string(selected.id), "turnId": .string(activeTurn)]) }
        catch { report(error) }
    }

    func affectedChange(for approval: Approval) -> TranscriptItem? {
        guard approval.isFileChange, approval.threadID == selected?.id else { return nil }
        return items.first { $0.id == approval.itemID && $0.kind == "fileChange" && !$0.text.isEmpty }
    }

    func decide(_ approval: Approval, allow: Bool) async {
        guard !readOnlyAccount else { return }
        guard state == .ready, approvals.contains(approval),
              !allow || approval.hasScope || affectedChange(for: approval) != nil else { return }
        let current = epoch
        approvals.removeAll { $0.id == approval.id }
        do {
            if usesWebGateway {
                guard var target = webApprovalTargets.removeValue(forKey: approval.id) else { return }
                target["decision"] = .string(allow ? "accept" : "decline")
                _ = try await web.event("user:approval", target)
            } else {
                try await connection.respond(id: approval.id, result: approval.reply(allow: allow))
            }
        }
        catch {
            if current == epoch { report(error) }
        }
    }

    func changeThread(_ thread: ThreadSummary, method: String, name: String? = nil) async {
        guard !readOnlyAccount else { report(AccountGateway.Error.forbidden); return }
        guard authorized(thread), !thread.readOnly else { return }
        if method == "thread/delete" {
            guard let server, canDelete(thread) else { return }
            do {
                let pending = try localStore.queue(server: server.id, thread: thread.id)
                let savedDraft = try localStore.draft(server: server.id, thread: thread.id)
                let extras: DraftExtras? = try localStore.setting(key: "extras", server: server.id, thread: thread.id)
                guard pending.isEmpty, savedDraft.isEmpty, extras?.image == nil, extras?.skill == nil else {
                    notification = "Resolve pending messages and drafts before deleting this conversation."
                    return
                }
            } catch { report(error); return }
        }
        var params: [String: JSONValue] = ["threadId": .string(thread.id)]
        if let name { params["name"] = .string(name) }
        if usesWebGateway { params["cwd"] = .string(thread.directory) }
        do {
            let response = try await rpc(method, params)
            if method == "thread/fork", let fork = ThreadSummary(response["thread"], owner: server?.id) {
                await open(fork)
            } else if method == "thread/name/set", selected?.id == thread.id, let name {
                selected?.title = name
                rememberSelection()
                indexHistory(items)
            } else if method == "thread/delete", let server {
                if selected?.id == thread.id { newConversation() }
                if pinned.contains(thread.id) { togglePin(thread) }
                threads.removeAll { $0.id == thread.id }
                try await historyCache.clear(server: server.id, thread: thread.id)
                guard self.server?.id == server.id else { return }
            } else if method == "thread/archive", selected?.id == thread.id {
                newConversation()
            }
            await refreshThreads(query: listQuery, archived: archived)
        } catch {
            if method == "thread/delete", (error as? RPCError)?.code == -32601 { unsupportedDelete = true }
            report(error)
        }
    }

    func rpc(_ method: String, _ params: [String: JSONValue] = [:]) async throws -> JSONValue {
        guard state == .ready else { throw AppServerConnection.Failure.disconnected }
        let current = epoch
        let result: JSONValue
        if usesWebGateway { result = try await webRPC(method, params) }
        else { result = try await connection.call(method, params) }
        guard current == epoch else { throw ConnectionChanged() }
        return result
    }

    func report(_ error: any Error) {
        guard !(error is CancellationError), !(error is ConnectionChanged) else { return }
        notification = error.localizedDescription
    }

    private func loadDraft() {
        restoringDraft = true
        defer { restoringDraft = false }
        draft = ""
        attachment = nil
        skillMention = nil
        queuedMessages = []
        guard let server else { return }
        let id = selected?.id ?? ""
        do {
            draft = try localStore.draft(server: server.id, thread: id)
            queuedMessages = try localStore.queue(server: server.id, thread: id)
            let extras: DraftExtras? = try localStore.setting(key: "extras", server: server.id, thread: id)
            attachment = extras?.document.map { DraftAttachment(document: $0) }
                ?? extras?.image.map { DraftAttachment(data: $0) }
            skillMention = extras?.skill
        }
        catch { report(error) }
    }

    private func scheduleDraftSave() {
        draftTask?.cancel()
        draftTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
            self?.saveDraftNow()
        }
    }

    private func saveDraftNow() {
        draftTask?.cancel()
        draftTask = nil
        guard let server else { return }
        let id = selected?.id ?? ""
        do {
            try localStore.transaction {
                try writeDraft(server: server.id, thread: id)
                try localStore.saveSetting(selected, key: "selected", server: server.id)
                try localStore.saveSetting(workspacePath, key: "workspace", server: server.id)
            }
        } catch { report(error) }
    }

    private func writeDraft(server: UUID, thread: String) throws {
        try localStore.saveDraft(draft, server: server, thread: thread)
        try localStore.saveSetting(DraftExtras(image: attachment?.imageData, skill: skillMention, document: attachment?.document),
                                   key: "extras", server: server, thread: thread)
    }

    private func connect(_ profile: ServerProfile, epoch requested: UUID, recovering: Bool) async {
        guard requested == epoch, let url = validatedAddress(profile.address) else { return }
        do {
            let secret: String
            if allowsSimulatorGateway(url), let fixture = simulatorCredential[profile.id] { secret = fixture }
            else { secret = try ServerProfiles.token(for: profile.id) }
            if profile.accountId != nil {
                try await authenticate(profile, token: secret, epoch: requested)
            } else if profile.isWebGateway {
                let initData = try await web.connect(url: url, profileID: profile.id, enrollment: secret)
                guard requested == epoch else { return }
                pairedGateway = true
                gatewayWorkspaces = initData["workDirs"].array.compactMap {
                    $0.string ?? $0["path"].string ?? $0["cwd"].string
                }
                if gatewayWorkspaces.isEmpty, let cwd = initData["cwd"].string { gatewayWorkspaces = [cwd] }
            } else {
                _ = try await connection.connect(url: url, token: secret)
            }
            guard requested == epoch else { return }
            state = .ready
            notification = nil
            if !usesWebGateway && profile.accountId == nil {
                Task {
                    guard requested == epoch else { return }
                    let capability = try? await rpc("mobile/capabilities")
                    guard requested == epoch, state == .ready else { return }
                    mobileCapabilities = capability?.object ?? [:]
                    applyChatAdapter()
                }
            }
            // A stale last-open thread must not delay first paint of the host
            // index. Metadata fetch is independent from restoring a transcript.
            Task {
                guard requested == epoch, state == .ready else { return }
                await refreshThreads(query: listQuery, archived: archived)
            }
            if let selected { await restore(selected, selection: selection) }
            if requested == epoch { await refreshModels() }
        } catch {
            guard requested == epoch else { return }
            connection.close()
            web.close()
            pairedGateway = false
            if let cause = error as? AccountGateway.Error, cause == .unauthorized || cause == .identity {
                state = .offline
                if cause == .unauthorized { try? ServerProfiles.deleteToken(for: profile.id) }
            } else {
                state = recovering ? .reconnecting : .offline
            }
            report(error)
        }
    }

    private func lostConnection(_ error: any Error) {
        guard state == .ready else { return }
        listing = UUID()
        historyListLoading = false
        if let server, server.accountId != nil {
            selectServer(server, recoveringAccount: true)
            report(error)
            return
        }
        approvals = []
        webApprovalTargets = [:]
        webInstance = nil
        activeTurn = nil
        resumedThread = nil
        selection = UUID()
        snapshotEvents = nil
        loadingThread = false
        snapshotLoaded = false
        mobileCapabilities = [:]
        providerRoutes = ProviderRoutes(advertisement: nil)
        availableModels = []
        attachmentProgress = nil
        queueReady = false
        queuedAfterTurn = nil
        stopHistorySync()
        state = .reconnecting
        report(error)
        scheduleReconnect()
    }

    private func scheduleReconnect() {
        guard reconnectTask == nil, let server = server ?? pendingAccount, foreground else { return }
        let requested = epoch
        reconnectTask = Task { [weak self] in
            for seconds in [1, 2, 4, 8, 16, 30] {
                do { try await Task.sleep(for: .milliseconds(seconds * 1000 + Int.random(in: 0...350))) }
                catch { return }
                guard let self, self.epoch == requested, self.state == .reconnecting, self.foreground else { break }
                await self.connect(server, epoch: requested, recovering: true)
                if self.state == .ready { break }
            }
            guard let self, self.epoch == requested else { return }
            self.reconnectTask = nil
            if self.foreground, self.state == .reconnecting { self.state = .offline }
        }
    }

    private func restore(_ thread: ThreadSummary, selection requested: UUID) async {
        snapshotLoaded = false
        if usesWebGateway {
            await restoreWeb(thread, selection: requested)
            return
        }
        loadingThread = true
        snapshotEvents = []
        defer {
            if requested == selection {
                loadingThread = false
                let buffered = snapshotEvents ?? []
                let historicalIDs = Set(transcript.items.map(\.id))
                snapshotEvents = nil
                for event in buffered {
                    if event.method?.hasSuffix("Delta") == true || event.method?.hasSuffix("/delta") == true {
                        if let id = event.params?["itemId"]?.string, historicalIDs.contains(id) { continue }
                    }
                    process(event)
                }
                flushDeltas()
            }
        }
        do {
            guard let owner = server?.id, authorized(thread) else { throw HostHistoryQuery.Failure.scope }
            let scope = HostHistoryQuery(server: owner, directory: authorizedDirectory)
            let params: [String: JSONValue] = ["threadId": .string(thread.id), "includeTurns": .bool(false)]
            let info = try await rpc("thread/read", params)
            guard requested == selection else { return }
            var current = try scope.validateRead(info["thread"], expectedID: thread.id)
            if current.source == nil { current.source = thread.source }
            if let known = thread.modelProvider, let reported = current.modelProvider, known != reported {
                throw ProviderRouteError.differentThread
            }
            if current.modelProvider == nil { current.modelProvider = thread.modelProvider }
            selected = current
            do {
                let page = try await turnPage(thread.id)
                guard requested == selection else { return }
                let turns = try HostHistoryQuery.fullTurns(page["data"])
                installSnapshot(turns.reversed(), cursor: try HistorySweep.cursor(page))
            } catch let error as RPCError where error.code == -32601 ||
                     (error.code == -32602 && info["thread"]["historyMode"].string == "legacy") {
                // This is a read-only fallback, never a resume or task replay.
                let full = try await rpc("thread/read", ["threadId": .string(thread.id), "includeTurns": .bool(true)])
                guard requested == selection else { return }
                _ = try scope.validateRead(full["thread"], expectedID: thread.id)
                installSnapshot(try HostHistoryQuery.fullTurns(full["thread"]["turns"]), cursor: nil)
            }
            running = selected?.activity == "active" || activeTurn != nil
            if running && !readOnlyAccount { try await resume(thread.id, selection: requested) }
        } catch {
            if requested == selection {
                snapshotEvents = nil
                if !snapshotLoaded { replaceTranscript() }
                report(error)
            }
        }
    }


    private func resume(_ id: String, selection requested: UUID) async throws {
        let response = try await rpc("thread/resume", ["threadId": .string(id), "excludeTurns": .bool(true)])
        guard requested == selection, selected?.id == id else { throw ConnectionChanged() }
        let confirmed = try ProviderRoutes.confirm(response, expected: selected?.modelProvider)
        if let confirmed { selected?.modelProvider = confirmed }
        resumedThread = id
    }

    private func turnPage(_ id: String, cursor: String? = nil) async throws -> JSONValue {
        var params: [String: JSONValue] = [
            "threadId": .string(id), "limit": .number(12), "itemsView": .string("full"),
            "sortDirection": .string("desc")
        ]
        if let cursor { params["cursor"] = .string(cursor) }
        if usesWebGateway, let selected {
            params["cwd"] = .string(selected.directory)
            params["readOnly"] = .bool(selected.readOnly)
        }
        return try await rpc("thread/turns/list", params)
    }

    private func replaceTranscript() {
        contextFraction = nil
        contextUsedTokens = nil
        contextWindowTokens = nil
        refreshTask?.cancel()
        refreshTask = nil
        webInstance = nil
        webMessageItem = nil
        transcript = Transcript()
        bufferedDeltas = []
        snapshotEvents = nil
        olderHistory = []
        loadedTurnIDs = []
        items = []
        activeTurn = nil
        finishedTurns = []
        running = false
        loadingThread = false
        nextTurnCursor = nil
        queueReady = false
        queuedAfterTurn = nil
        snapshotLoaded = false
        lastWebSequence = [:]
        forkPoints = [:]
    }

    private func installSnapshot(_ turns: some Sequence<JSONValue>, cursor: String?) {
        transcript = Transcript()
        olderHistory = []
        loadedTurnIDs = []
        activeTurn = nil
        finishedTurns = []
        reconstructing = true
        forkPoints = [:]
        for turn in turns {
            recordForkPoints(turn)
            if let id = turn["id"].string { loadedTurnIDs.insert(id) }
            for item in turn["items"].array { transcript.upsert(item) }
            updateTurn(turn)
        }
        reconstructing = false
        nextTurnCursor = cursor
        items = transcript.items
        snapshotLoaded = true
        indexHistory(items)
    }

    private func process(_ message: RPCMessage) {
        guard let method = message.method, let params = message.params else { return }
        if let id = message.id {
            if let approval = Approval(message), approvals.count < 32 {
                if !approvals.contains(where: { $0.id == id }) { approvals.append(approval) }
            } else if !approvals.contains(where: { $0.id == id }) {
                Task { await connection.unsupported(id: id) }
            }
            return
        }
        if method == "serverRequest/resolved" {
            approvals.removeAll { $0.id == params["requestId"] }
        }
        guard let selectedID = selected?.id, params["threadId"]?.string == selectedID else { return }
        if let count = snapshotEvents?.count {
            if count < 1024 {
                snapshotEvents?.append(message)
                return
            }
            let events = snapshotEvents ?? []
            snapshotEvents = nil
            for event in events { process(event) }
            notification = "Live updates exceeded the snapshot buffer. Reopen the conversation to resync."
            selection = UUID()
            loadingThread = false
        }
        switch method {
        case "thread/tokenUsage/updated":
            if let usage = params["tokenUsage"] { updateContextUsage(usage) }
        case "turn/started", "turn/completed":
            if let turn = params["turn"] {
                recordForkPoints(turn)
                updateTurn(turn)
            }
        case "thread/status/changed":
            if let status = params["status"]?["type"].string {
                running = status == "active"
                if !running { activeTurn = nil }
            }
        case "item/started", "item/completed":
            if let item = params["item"] {
                flushDeltas()
                transcript.upsert(item)
                publishItems()
            }
        case "item/fileChange/patchUpdated":
            if let id = params["itemId"], let changes = params["changes"] {
                transcript.upsert(.object(["id": id, "type": .string("fileChange"), "changes": changes]))
                publishItems()
            }
        case "item/agentMessage/delta", "item/plan/delta", "item/commandExecution/outputDelta":
            guard let id = params["itemId"]?.string, let delta = params["delta"]?.string else { return }
            let kind = method.components(separatedBy: "/")[1]
            enqueueDelta(id: id, kind: kind, text: delta)
        case "error":
            if params["willRetry"]?.boolean != true { notification = params["error"]?["message"].string }
        default:
            break
        }
    }

    private func updateTurn(_ turn: JSONValue) {
        guard let id = turn["id"].string, let status = turn["status"].string else { return }
        if status == "inProgress", !finishedTurns.contains(id) {
            activeTurn = id
            running = true
        } else if status != "inProgress" {
            if finishedTurns.count >= 128 { finishedTurns.removeAll(keepingCapacity: true) }
            let newlyFinished = finishedTurns.insert(id).inserted
            let wasCurrent = activeTurn == id
            if wasCurrent {
                activeTurn = nil
                running = false
            }
            if !reconstructing, newlyFinished {
                if status == "failed" { notification = turn["error"]["message"].string ?? "The turn failed." }
                flushDeltas()
                indexHistory(transcript.items)
                if (wasCurrent || queuedAfterTurn == id) && status == "completed" && !queuedMessages.isEmpty {
                    queuedAfterTurn = nil
                    queueReady = true
                    advanceAfterCompletion()
                }
            }
        }
    }

    private func validatedAddress(_ value: String) -> URL? {
        if let direct = ServerEndpoint.url(value) { return direct }
        guard let url = URLComponents(string: value.trimmingCharacters(in: .whitespacesAndNewlines)),
              let checked = url.url, (url.scheme == "https" || allowsSimulatorGateway(checked)),
              url.host?.isEmpty == false, url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil, ["", "/"].contains(url.path) else { return nil }
        return checked
    }

    private func recallModel() {
        var choice: ModelChoice?
        if let server {
            do { choice = try localStore.setting(key: "model", server: server.id, thread: selected?.id ?? "") }
            catch { report(error) }
        }
        preferredModel = choice?.model
        preferredProvider = choice?.provider
        reasoningEffort = choice?.effort
    }

    private func webRPC(_ method: String, _ params: [String: JSONValue]) async throws -> JSONValue {
        switch method {
        case "thread/list":
            let response = try await web.event("thread:list", params)
            guard case .array(let rows) = response["threads"] else { throw HostHistoryQuery.Failure.malformed }
            return .object(["data": .array(rows.map(WebGatewayHistory.thread)),
                            "nextCursor": response["nextCursor"]])
        case "thread/turns/list":
            return WebGatewayHistory.paginatedTurns(try await web.event("thread:history", params))
        case "model/list":
            let response = try await web.event("models:read", params)
            return .object(["data": response["models"], "nextCursor": response["nextCursor"]])
        case "thread/name/set":
            return try await web.event("thread:rename", params)
        case "thread/archive":
            return try await web.event("thread:archive", params)
        case "thread/delete":
            let response = try await web.event("thread:delete", params)
            guard response["ok"].boolean == true, response["threadId"] == params["threadId"] else {
                throw AppServerConnection.Failure.malformed
            }
            return response
        case "thread/unarchive":
            return try await web.event("thread:unarchive", params)
        case "thread/fork":
            let response = try await web.event("session:fork", params)
            if let id = response["threadId"].string ?? response["sessionId"].string {
                return .object(["thread": .object(["id": .string(id), "cwd": params["cwd"] ?? .null])])
            }
            return response
        case "skills/list":
            var adjusted = params
            if let cwd = params["cwds"]?.array.first { adjusted["cwd"] = cwd }
            return .object(["data": try await web.event("skills:read", adjusted)["entries"]])
        case "mcpServerStatus/list":
            let response = try await web.event("mcp:read", params)
            return .object(["data": response["servers"], "nextCursor": response["nextCursor"]])
        case "git/status", "git/diff":
            return try await web.event(method == "git/status" ? "git:status" : "git:diff", params)
        case "fs/readDirectory", "fs/readFile":
            return try await web.event(method == "fs/readDirectory" ? "fs:readDirectory" : "fs:readFile", params)
        default:
            throw RPCError(code: -32601, message: "This operation is unavailable through Codex-Mobile-Web.")
        }
    }

    private func restoreWeb(_ thread: ThreadSummary, selection requested: UUID) async {
        loadingThread = true
        var params: [String: JSONValue] = [
            "threadId": .string(thread.id), "cwd": .string(thread.directory),
            "readOnly": .bool(thread.readOnly), "limit": .number(12), "targetMessages": .number(30)
        ]
        if thread.directory.isEmpty { params.removeValue(forKey: "cwd") }
        defer { if selection == requested { loadingThread = false } }
        do {
            let response = try await web.event("thread:history", params)
            guard selection == requested else { return }
            guard let owner = server?.id else { throw ConnectionChanged() }
            let value = try HostHistoryQuery(server: owner, directory: authorizedDirectory, web: true)
                .validateRead(WebGatewayHistory.thread(response["thread"]), expectedID: thread.id)
            if !thread.readOnly { selected = value }
            installSnapshot(try HostHistoryQuery.fullTurns(response["thread"]["turns"]),
                            cursor: try HistorySweep.cursor(response))
            running = !thread.readOnly && (selected?.activity == "active" || activeTurn != nil)
            if !thread.readOnly {
                let target = try await web.event("thread:select", params)
                if selection == requested { webInstance = target["instanceId"].string }
            }
        } catch { if requested == selection { report(error) } }
    }

    private func sendWeb(text: String, attachment: DraftAttachment?, mention: JSONValue?) async {
        let requestEpoch = epoch
        let current = selection
        guard text.utf16.count <= 50_000 else {
            notification = "The server accepts messages up to 50,000 characters."
            return
        }
        busy = true
        defer { if requestEpoch == epoch { busy = false; advanceAfterCompletion() } }
        do {
            if webInstance == nil {
                let event = selected == nil ? "session:new" : "thread:select"
                let cwd = selected?.directory ?? workspacePath
                var params: [String: JSONValue] = [:]
                if !cwd.isEmpty { params["cwd"] = .string(cwd) }
                if let selected { params["threadId"] = .string(selected.id) }
                let target = try await web.event(event, params)
                guard current == selection else { return }
                webInstance = target["instanceId"].string
            }
            guard let webInstance else { throw AppServerConnection.Failure.malformed }
            let params = QueuedMessage(text: text, model: preferredModel, effort: reasoningEffort,
                                       image: attachment?.imageData, document: attachment?.document, skill: mention)
                .webPayload(instance: webInstance, thread: selected?.id)
            let result = try await web.event("user:message", params)
            guard result["ok"].boolean == true else { throw AppServerConnection.Failure.malformed }
            guard current == selection else { return }
            if selected == nil, let id = result["threadId"].string { adoptWebThread(id, title: text) }
            if draft.trimmingCharacters(in: .whitespacesAndNewlines) == text { draft = "" }
            if self.attachment?.id == attachment?.id { self.attachment = nil }
            if skillMention == mention { skillMention = nil }
            saveDraftNow()
            await refreshThreads(query: listQuery, archived: archived)
        } catch { if requestEpoch == epoch { report(error) } }
    }

    private func adoptWebThread(_ id: String, title: String) {
        guard selected == nil else { return }
        if let thread = ThreadSummary(.object(["id": .string(id), "name": .string(String(title.prefix(84))),
                                               "cwd": .string(workspacePath)]), owner: server?.id) {
            adoptThread(thread)
            snapshotLoaded = true
        }
    }

    private func processWeb(_ envelope: JSONValue) {
        guard let type = envelope["type"].string else { return }
        let payload = envelope["payload"]
        let threadID = envelope["sessionId"].string ?? payload["sessionId"].string
        let instance = envelope["instanceId"].string ?? payload["instanceId"].string
        guard selected?.readOnly != true, (threadID != nil && threadID == selected?.id) ||
              (instance != nil && instance == webInstance) else { return }
        let seq = envelope["seq"].integer ?? 0
        if seq > 0, let stream = envelope["epoch"].string {
            if seq <= lastWebSequence[stream, default: 0] { return }
            if lastWebSequence.count > 8 { lastWebSequence.removeAll() }
            lastWebSequence[stream] = seq
        }
        let id = "web:\(envelope["epoch"].string ?? "live"):\(seq)"
        switch type {
        case "usage":
            updateContextUsage(payload["tokenUsage"])
        case "init":
            if let instance { webInstance = instance }
            if let threadID { adoptWebThread(threadID, title: draft) }
        case "result":
            flushDeltas()
            indexHistory(transcript.items)
            queueReady = !queuedMessages.isEmpty && payload["ok"].boolean == true && payload["status"].string == "completed"
        case "status":
            running = payload["busy"].boolean == true
            activeTurn = payload["turnId"].string
            if !running {
                activeTurn = nil
                webMessageItem = nil
                flushDeltas()
                advanceAfterCompletion()
            }
        case "user_message":
            webMessageItem = nil
            if let threadID { adoptWebThread(threadID, title: payload["text"].string ?? "") }
            let text = payload["text"].string ?? ""
            var content: [JSONValue] = [.object(["type": .string("text"), "text": .string(text)])]
            content += payload["attachments"].array.map { attachment in
                .object(["type": .string(attachment["mimeType"].string?.hasPrefix("image/") == true ? "image" : "file"),
                         "name": attachment["name"]])
            }
            transcript.upsert(.object(["id": .string(id), "type": .string("userMessage"), "content": .array(content)]))
            publishItems()
        case "text_delta":
            guard let text = payload["text"].string else { return }
            if webMessageItem == nil { webMessageItem = id }
            enqueueDelta(id: webMessageItem ?? id, kind: "agentMessage", text: text)
        case "reasoning":
            guard let text = payload["text"].string else { return }
            let item = payload["itemId"].string ?? "reasoning:\(activeTurn ?? id)"
            enqueueDelta(id: item, kind: "reasoning", text: text)
        case "tool_use", "tool_result":
            webMessageItem = nil
            flushDeltas()
            if let name = payload["name"].string ?? payload["toolName"].string {
                transcript.upsert(.object(["id": .string(payload["toolUseId"].string ?? id),
                    "type": .string("mcpToolCall"), "tool": .string(name),
                    "status": .string(payload["output"].string ?? payload["result"].string ?? "")]))
                publishItems()
            }
        case "approval_request":
            guard let threadID, payload["command"].string?.isEmpty == false || payload["reason"].string != nil,
                  let request = payload["approvalId"].string ?? payload["requestId"].string else { return }
            let identifier = JSONValue.string("web:\(request)")
            let message = RPCMessage(id: identifier, method: "item/commandExecution/requestApproval",
                                     params: ["threadId": .string(threadID), "command": payload["command"],
                                              "reason": payload["reason"], "cwd": payload["cwd"]])
            if let approval = Approval(message), !approvals.contains(where: { $0.id == identifier }) {
                approvals.append(approval)
                webApprovalTargets[identifier] = [
                    "approvalId": .string(request), "threadId": .string(threadID),
                    "instanceId": instance.map(JSONValue.string) ?? .null,
                    "turnId": payload["turnId"], "itemId": payload["itemId"], "needId": payload["needId"],
                ]
            }
        case "error":
            notification = payload["message"].string ?? payload["text"].string
        default:
            break
        }
    }

    private func enqueueDelta(id: String, kind: String, text: String) {
        bufferedDeltas.append((id, kind, text))
        if bufferedDeltas.count >= 96 { flushDeltas() }
        else if refreshTask == nil {
            refreshTask = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(45)) } catch { return }
                self?.flushDeltas()
            }
        }
    }

    private func flushDeltas() {
        refreshTask?.cancel()
        refreshTask = nil
        guard !bufferedDeltas.isEmpty else { return }
        for delta in bufferedDeltas { transcript.append(delta.text, to: delta.id, kind: delta.kind) }
        bufferedDeltas.removeAll(keepingCapacity: true)
        publishItems()
    }

    private func publishItems() { items = olderHistory + transcript.items }

    private struct ModelChoice: Codable {
        let model: String?
        let effort: String?
        let provider: String?
    }

    private struct DraftExtras: Codable {
        let image: Data?
        let skill: JSONValue?
        var document: AttachedFile? = nil
    }

    private func rememberSelection() {
        guard let server else { return }
        do {
            try localStore.saveSetting(selected, key: "selected", server: server.id)
            try localStore.saveSetting(workspacePath, key: "workspace", server: server.id)
        } catch { report(error) }
    }

    private func adoptThread(_ thread: ThreadSummary) {
        selected = thread
        draftTask?.cancel()
        guard let server else { return }
        do {
            try localStore.transaction {
                try writeDraft(server: server.id, thread: thread.id)
                try localStore.saveSetting(thread, key: "selected", server: server.id)
                try localStore.saveSetting(ModelChoice(model: preferredModel, effort: reasoningEffort, provider: preferredProvider),
                                           key: "model", server: server.id, thread: thread.id)
                try localStore.saveDraft("", server: server.id, thread: "")
                try localStore.saveSetting(DraftExtras(image: nil, skill: nil), key: "extras", server: server.id)
            }
        } catch { report(error) }
    }

    func enqueueDraft() {
        guard accountAllowsMessage(skillMention) else { return }
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let server, let thread = selected, !thread.readOnly, !busy,
              !text.isEmpty || attachment != nil || skillMention != nil else { return }
        guard text.utf8.count <= 96_000, !usesWebGateway || text.utf16.count <= 50_000 else {
            notification = "The message exceeds the client limit."
            return
        }
        guard canSendAttachment(attachment) else { return }
        let message = QueuedMessage(text: text, model: preferredModel, effort: reasoningEffort,
                                    image: attachment?.imageData, document: attachment?.document, skill: skillMention, provider: preferredProvider)
        do {
            try validateRoute(message.route)
            try localStore.enqueue(message, server: server.id, thread: thread.id)
            queuedMessages.append(message)
            if running { queuedAfterTurn = activeTurn }
            draft = ""
            attachment = nil
            skillMention = nil
        } catch { report(error) }
    }

    func removeQueuedMessage(_ id: UUID) {
        guard let server, let selected, sendingQueueID != id else { return }
        do {
            try localStore.removeQueued(id, server: server.id, thread: selected.id)
            queuedMessages.removeAll { $0.id == id }
        } catch { report(error) }
    }

    func resumeQueue() {
        guard let message = queuedMessages.first, !message.uncertain else { return }
        let requested = selection
        Task { [weak self] in
            guard let self, requested == self.selection else { return }
            await self.dispatchQueued(message)
        }
    }

    private func advanceAfterCompletion() {
        guard queueReady, !busy, !running, !loadingThread, foreground else { return }
        queueReady = false
        resumeQueue()
    }

    private func dispatchQueued(_ message: QueuedMessage) async {
        guard accountAllowsMessage(message.skill) else { return }
        guard let server, let thread = selected, !thread.readOnly, state == .ready, snapshotLoaded, foreground,
              !busy, !running, !loadingThread, activeTurn == nil, queuedMessages.first == message,
              !approvals.contains(where: { $0.threadID == thread.id }) else { return }
        let requested = selection, session = epoch
        busy = true
        sendingQueueID = message.id
        defer {
            if session == epoch {
                sendingQueueID = nil
                busy = false
                advanceAfterCompletion()
            }
        }
        do {
            try validateRoute(message.route)
            if !usesWebGateway && resumedThread != thread.id {
                try await resume(thread.id, selection: requested)
            }
            guard selection == requested, !running, activeTurn == nil, state == .ready,
                  queuedMessages.first == message, foreground else { return }
            if usesWebGateway && webInstance == nil { throw AppServerConnection.Failure.disconnected }
            var options: [String: JSONValue] = [:]
            if let model = message.model { options["model"] = .string(model) }
            if let effort = message.effort { options["effort"] = .string(effort) }
            if let file = message.document {
                try file.validate()
                if !usesWebGateway && mobileCapabilities["attachments"]?.boolean != true {
                    _ = try message.checkedNativeInput()
                }
            }
            try validateRoute(message.route)
            try localStore.claim(message.id, server: server.id, thread: thread.id)
            queuedMessages[0].uncertain = true
            if let webInstance, usesWebGateway {
                let reply = try await web.event("user:message", message.webPayload(instance: webInstance, thread: thread.id))
                guard reply["ok"].boolean == true, reply["threadId"].string == thread.id else {
                    throw AppServerConnection.Failure.malformed
                }
            } else {
                options["threadId"] = .string(thread.id)
                let input = try await prepareInput(message)
                guard selection == requested, session == epoch, !running, activeTurn == nil, foreground,
                      selected?.id == thread.id else { throw AttachmentIssue.changed }
                options["input"] = .array(input)
                let reply = try await rpc("turn/start", options)
                guard reply["turn"]["id"].string != nil else { throw AppServerConnection.Failure.malformed }
                if selection == requested {
                    updateTurn(reply["turn"])
                    if queuedMessages.count > 1 { queuedAfterTurn = activeTurn }
                }
            }
            try localStore.removeQueued(message.id, server: server.id, thread: thread.id)
            if self.server?.id == server.id && selected?.id == thread.id {
                queuedMessages.removeAll { $0.id == message.id }
            }
        } catch {
            if session == epoch, requested == selection { report(error) }
        }
    }

    private func indexHistory(_ batch: [TranscriptItem]) {
        guard let server, let selected, authorized(selected), !batch.isEmpty else { return }
        let bytes = cacheLimitMB * 1_000_000
        Task {
            do { try await historyCache.index(batch, thread: selected, server: server.id, limit: bytes) }
            catch { if self.server?.id == server.id { report(error) } }
        }
    }

    func clearCache() {
        guard let id = server?.id else { return }
        resetHistorySync()
        Task {
            do { try await historyCache.clear(server: id) }
            catch { if server?.id == id { report(error) } }
        }
    }


    // Explicitly started, bounded and read-only. Stop at one screenful of
    // threads, a dozen RPCs, a byte budget or a time slice, whichever is first.
    func syncHistoryBatch() async {
        guard let profile = server?.id, !usesWebGateway, state == .ready,
              foreground, !historySyncRunning else { return }
        let ticket = UUID()
        historySyncTicket = ticket
        historySyncPhase = .running
        let job = Task { [weak self] in
            guard let self else { return }
            await self.scanAuthorizedHistory(profile: profile, ticket: ticket)
        }
        historySyncJob = job
        await withTaskCancellationHandler { await job.value } onCancel: { job.cancel() }
        if ticket == historySyncTicket { historySyncJob = nil }
    }

    func stopHistorySync() {
        historySyncTicket = UUID()
        historySyncJob?.cancel()
        historySyncJob = nil
        if historySyncRunning { historySyncPhase = .paused }
    }

    func resetHistorySync() {
        stopHistorySync()
        guard let profile = server?.id else { return }
        do {
            try localStore.saveSetting(HistorySweep?.none, key: "historySweep", server: profile)
            historySyncPhase = .idle
            historySyncCount = 0
        } catch { report(error) }
    }

    private func scanAuthorizedHistory(profile: UUID, ticket: UUID) async {
        let directory = indexDirectory
        func validate() throws {
            guard !Task.isCancelled, historySyncTicket == ticket, foreground, indexDirectory == directory,
                  state == .ready, !usesWebGateway, server?.id == profile else { throw CancellationError() }
        }
        do {
            try validate()
            let previous: HistorySweep? = try localStore.setting(key: "historySweep", server: profile)
            var sweep = previous.flatMap { $0.workspace == directory ? $0 : nil } ?? HistorySweep(workspace: directory)
            let initialCount = sweep.visited
            let started = ContinuousClock.now
            var processed = 0
            for _ in 0..<12 {
                try validate()
                sweep.skipHidden(Set(hiddenThreads.map(\.id)))
                if sweep.done { break }
                let request = sweep.request
                let response = try await rpc(request.method, request.params)
                try validate()
                let hidden = Set(hiddenThreads.map(\.id))
                if let thread = sweep.waiting.first {
                    let scope = HostHistoryQuery(server: profile, directory: directory)
                    guard scope.contains(thread) else { throw HistorySweep.InvalidPage.unsupported }
                    if hidden.contains(thread.id) {
                        sweep.skipHidden(hidden)
                    } else {
                        let next = try HistorySweep.cursor(response)
                        try sweep.acceptTurnPage(next: next)
                        processed += try await historyCache.indexPage(response, thread: thread, server: profile,
                                                                      limit: cacheLimitMB * 1_000_000)
                        try validate()
                    }
                } else {
                    try sweep.acceptList(response, server: profile, hidden: hidden)
                }
                // Persist only after indexing. Redoing a page is a keyed upsert,
                // never a replay of an unfinished command, turn or approval.
                try localStore.saveSetting(sweep.done ? nil : sweep, key: "historySweep", server: profile)
                historySyncCount = sweep.visited
                if sweep.done || sweep.visited - initialCount >= HistorySweep.threadLimit ||
                    processed >= 4_000_000 || started.duration(to: .now) >= .seconds(15) { break }
            }
            if sweep.done {
                try localStore.saveSetting(HistorySweep?.none, key: "historySweep", server: profile)
            }
            historySyncPhase = sweep.done ? .complete : .paused
        } catch {
            guard historySyncTicket == ticket, server?.id == profile else { return }
            if error is CancellationError || error is ConnectionChanged {
                historySyncPhase = .paused
            } else if error is HistorySweep.InvalidPage || (error as? RPCError)?.code == -32601 {
                historySyncPhase = .unsupported
            } else {
                historySyncPhase = .failed
                report(error)
            }
        }
    }


    func searchHistory(_ query: String, offset: Int = 0) async -> [HistoryHit] {
        guard let id = server?.id else { return [] }
        do {
            let directory = indexDirectory
            let results = try await historyCache.search(query, server: id, offset: offset,
                                                        excluding: hiddenThreads.map(\.id), workspace: directory)
            return server?.id == id && indexDirectory == directory ? results : []
        } catch {
            if server?.id == id { report(error) }
            return []
        }
    }

    func exportHistory(json: Bool) async -> URL? {
        guard let selected, !loadingThread, state == .ready, snapshotLoaded else {
            notification = "Load this conversation before exporting."
            return nil
        }
        let requested = selection
        var cursors: Set<String> = []
        while let cursor = nextTurnCursor {
            guard cursors.insert(cursor).inserted, !Task.isCancelled else {
                notification = "Unable to load the complete conversation for export."
                return nil
            }
            await moreHistory()
            guard requested == selection else { return nil }
        }
        flushDeltas()
        let entries = items
        do {
            let file = try await Task.detached(priority: .utility) {
                try HistoryExport.write(entries, title: selected.title, json: json)
            }.value
            guard requested == selection, !Task.isCancelled else {
                try? FileManager.default.removeItem(at: file)
                return nil
            }
            return file
        } catch {
            if requested == selection { report(error) }
            return nil
        }
    }


    func hideThread(_ thread: ThreadSummary) {
        guard let server, thread.owner == server.id, !hiddenThreads.contains(where: { $0.id == thread.id }) else { return }
        do {
            let updated = [thread] + hiddenThreads
            try localStore.saveSetting(updated, key: "hidden", server: server.id)
            hiddenThreads = updated
            threads.removeAll { $0.id == thread.id }
            if selected?.id == thread.id { newConversation() }
        } catch { report(error) }
    }

    func unhideThread(_ thread: ThreadSummary) {
        guard let server, thread.owner == server.id else { return }
        do {
            let updated = hiddenThreads.filter { $0.id != thread.id }
            try localStore.saveSetting(updated, key: "hidden", server: server.id)
            hiddenThreads = updated
            Task {
                if self.server?.id == server.id { await refreshThreads(query: listQuery, archived: archived) }
            }
        } catch { report(error) }
    }

    func canDelete(_ thread: ThreadSummary) -> Bool {
        guard mayDeleteOnHost, authorized(thread), state == .ready, !busy, !unsupportedDelete, !thread.readOnly, thread.activity != "active",
              !approvals.contains(where: { $0.threadID == thread.id }),
              threads.contains(where: { $0.id == thread.id }) || selected?.id == thread.id else { return false }
        return selected?.id != thread.id ||
            (!running && !loadingThread && queuedMessages.isEmpty && draft.isEmpty && attachment == nil && skillMention == nil)
    }

    private func recordForkPoints(_ turn: JSONValue) {
        guard turn["status"].string == "completed", let id = turn["id"].string else { return }
        for item in turn["items"].array {
            if let itemID = item["id"].string { forkPoints[itemID] = id }
        }
    }

    func canFork(after item: TranscriptItem) -> Bool {
        !readOnlyAccount && !usesWebGateway && !unsupportedTurnFork && selected?.readOnly == false &&
            state == .ready && !busy && !loadingThread && !running && forkPoints[item.id] != nil
    }

    func fork(after item: TranscriptItem) async {
        guard let selected, canFork(after: item), let turn = forkPoints[item.id] else { return }
        let requested = selection, session = epoch
        busy = true
        defer { if session == epoch { busy = false } }
        do {
            let response = try await rpc("thread/fork", [
                "threadId": .string(selected.id), "lastTurnId": .string(turn), "excludeTurns": .bool(true)
            ])
            guard selection == requested else { return }
            guard let fork = ThreadSummary(response["thread"], owner: server?.id), fork.id != selected.id else {
                throw AppServerConnection.Failure.malformed
            }
            // Older servers may silently ignore unknown request fields. Never
            // edit the original or roll back an unexpected full-history copy.
            let latest = try await turnPage(fork.id)["data"].array.first
            guard selection == requested else { return }
            guard latest?["id"].string == turn else {
                unsupportedTurnFork = true
                notification = "The server created a copy but did not confirm the requested fork point. The original is unchanged."
                await refreshThreads(query: listQuery, archived: archived)
                return
            }
            await open(fork)
            if epoch == session { await refreshThreads(query: listQuery, archived: archived) }
        } catch {
            guard selection == requested else { return }
            if (error as? RPCError)?.code == -32601 { unsupportedTurnFork = true }
            report(error)
        }
    }


    /// Passwords stay in the sign-in form and the HTTPS request. Cache identity
    /// uses the server-issued immutable account ID, endpoint and workspace, never
    /// a display name. Account data remains sealed until me + WSS agree.
    func signIn(address: String, username: String, password: String, deviceName: String) async throws {
        let gateway = try AccountGateway(address: address)
        let requested = epoch
        let grant = try await gateway.login(username: username, password: password, deviceName: deviceName)
        let identity = grant.account
        let socket = gateway.socketURL.absoluteString
        let previous = servers.first { profile in
            guard profile.address == socket, profile.accountId == identity.accountId else { return false }
            let scope: String? = try? localStore.setting(key: "accountWorkspace", server: profile.id)
            return scope == identity.workspace
        }
        let profile = ServerProfile(id: previous?.id ?? UUID(), name: identity.username,
                                    address: socket, accountId: identity.accountId, accountDeviceId: identity.deviceId)
        do {
            guard epoch == requested, !Task.isCancelled else { throw CancellationError() }
            try localStore.saveSetting(identity.workspace, key: "accountWorkspace", server: profile.id)
            try ServerProfiles.setToken(grant.token, for: profile.id)
        } catch {
            // Only revoke the freshly issued, otherwise orphaned credential.
            try? await gateway.revoke(id: identity.deviceId, token: grant.token)
            throw error
        }
        servers.removeAll { $0.id == profile.id }
        servers.append(profile)
        ServerProfiles.save(servers)
        switchServer(profile)
    }

    private func accountContext(_ current: BridgeAccount) throws -> (ServerProfile, AccountGateway, String) {
        guard state == .ready, let server, signedInAccount == current,
              server.accountId == current.accountId, server.accountDeviceId == current.deviceId else {
            throw ConnectionChanged()
        }
        return try (server, AccountGateway(address: server.address), ServerProfiles.token(for: server.id))
    }

    func accountDevices(_ current: BridgeAccount) async throws -> [AccountDevice] {
        let (_, gateway, token) = try accountContext(current)
        let devices = try await gateway.devices(token: token)
        guard signedInAccount == current else { throw ConnectionChanged() }
        guard devices.filter(\.current).map(\.id) == [current.deviceId] else { throw AccountGateway.Error.identity }
        return devices
    }

    func accountUsers(_ current: BridgeAccount) async throws -> [GatewayUser] {
        guard current.role == .admin else { throw AccountGateway.Error.forbidden }
        let (_, gateway, token) = try accountContext(current)
        let users = try await gateway.users(token: token)
        guard signedInAccount == current else { throw ConnectionChanged() }
        return users
    }

    func updateAccountUser(_ user: GatewayUser, group: AccountGroup, enabled: Bool, current: BridgeAccount) async throws {
        guard current.role == .admin, user.role == .user, user.username != current.username else {
            throw AccountGateway.Error.forbidden
        }
        let (_, gateway, token) = try accountContext(current)
        try await gateway.update(username: user.username, group: group, enabled: enabled, token: token)
    }

    func revokeDevice(_ device: AccountDevice, current: BridgeAccount) async throws {
        let (profile, gateway, token) = try accountContext(current)
        try await gateway.revoke(id: device.id, token: token)
        if device.id == current.deviceId { try finishSignOut(profile) }
    }

    func changeAccountPassword(_ password: String, replacement: String, current: BridgeAccount) async throws {
        let (profile, gateway, token) = try accountContext(current)
        try await gateway.changePassword(current: password, replacement: replacement, token: token)
        try finishSignOut(profile)
    }

    private func finishSignOut(_ profile: ServerProfile) throws {
        guard servers.contains(profile) else { return }
        if server == profile || pendingAccount == profile { switchServer(nil) }
        try ServerProfiles.deleteToken(for: profile.id)
    }

    private func authenticate(_ profile: ServerProfile, token: String, epoch requested: UUID) async throws {
        let gateway = try AccountGateway(address: profile.address)
        let current = try await gateway.me(token: token)
        guard requested == epoch else { throw ConnectionChanged() }
        let scope: String? = try localStore.setting(key: "accountWorkspace", server: profile.id)
        guard current.accountId == profile.accountId, current.deviceId == profile.accountDeviceId,
              current.username == profile.name, current.workspace == scope else { throw AccountGateway.Error.identity }
        _ = try await connection.connect(url: gateway.socketURL, token: token)
        guard requested == epoch else { throw ConnectionChanged() }
        let capabilities = try await connection.call("mobile/capabilities")
        guard requested == epoch else { throw ConnectionChanged() }
        guard current.matches(capabilities) else { throw AccountGateway.Error.identity }
        mobileCapabilities = capabilities.object ?? [:]
        pendingAccount = nil
        signedInAccount = current
        gatewayWorkspaces = [current.workspace]
        server = profile
        restoreLocalState(profile)
        if workspacePath != current.workspace { workspacePath = current.workspace }
    }

}
