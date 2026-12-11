import CodexProtocol
import Combine
import Foundation

struct ThreadSummary: Identifiable, Equatable {
    let id: String
    let title: String
    let directory: String
    let model: String?
    let activity: String?
    let readOnly: Bool

    init?(_ value: JSONValue) {
        guard let id = value["id"].string else { return nil }
        self.id = id
        title = [value["name"].string, value["title"].string, value["preview"].string].compactMap { $0 }
            .first { !$0.isEmpty } ?? "New Conversation"
        directory = value["cwd"].string ?? ""
        model = value["model"].string
        activity = value["status"]["type"].string
        readOnly = value["readOnly"].boolean == true
    }
}

@MainActor
final class WorkspaceModel: ObservableObject {
    enum State: Equatable { case offline, connecting, ready, reconnecting }
    struct ConnectionChanged: LocalizedError {
        var errorDescription: String? { "The active server or conversation changed." }
    }

    @Published private(set) var servers = ServerProfiles.load()
    @Published private(set) var server: ServerProfile?
    @Published private(set) var state: State = .offline
    @Published private(set) var threads: [ThreadSummary] = []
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
    @Published var workspacePath = ""
    @Published var preferredModel: String?
    @Published var reasoningEffort: String?
    @Published var attachment: DraftAttachment?
    @Published var skillMention: JSONValue?

    private var simulatorCredential: [UUID: String] = [:]
    private let connection = AppServerConnection()
    private let web = WebGatewayConnection()
    private var webInstance: String?
    private var webMessageItem: String?
    private var webApprovalTargets: [JSONValue: [String: JSONValue]] = [:]
    private var webRootHistory = false
    private var modelOverrides: [String: (model: String?, effort: String?)] = [:]
    var usesWebGateway: Bool { server?.isWebGateway == true }
    var webWorkspaceForTools: String? {
        if let selected, !selected.readOnly, !selected.directory.isEmpty { return selected.directory }
        if !workspacePath.isEmpty { return workspacePath }
        return gatewayWorkspaces.first
    }
    private let localStore = LocalWorkspaceStore()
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
    }

    func saveServer(name: String, address: String, token: String, editing: ServerProfile?) throws -> ServerProfile {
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
        let profile = ServerProfile(id: editing?.id ?? UUID(),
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
        if server?.id == profile.id { switchServer(profile) }
        return profile
    }

    func removeServer(_ profile: ServerProfile) throws {
        if server?.id == profile.id { switchServer(nil) }
        try localStore.remove(server: profile.id)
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
        saveDraftNow()
        epoch = UUID()
        reconnectTask?.cancel()
        reconnectTask = nil
        connection.close()
        web.close()
        pairedGateway = false
        availableModels = []
        gatewayWorkspaces = []
        webRootHistory = false
        modelOverrides = [:]
        selection = UUID()
        selected = nil
        resumedThread = nil
        replaceTranscript()
        workspacePath = ""
        preferredModel = nil
        reasoningEffort = nil
        threads = []
        nextThreadCursor = nil
        approvals = []
        notification = nil
        busy = false
        server = profile
        pinned = []
        if let profile {
            do { pinned = try localStore.pins(server: profile.id) } catch { report(error) }
        }
        loadDraft()
        state = .offline
        if let profile {
            state = .connecting
            let current = epoch
            Task { await connect(profile, epoch: current, recovering: false) }
        }
    }

    func setForeground(_ isActive: Bool) {
        foreground = isActive
        if isActive, state == .reconnecting { scheduleReconnect() }
        if !isActive { saveDraftNow() }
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
    }

    var selectedCatalogModel: JSONValue? {
        if let id = preferredModel ?? selected?.model {
            return availableModels.first { $0["model"].string == id || $0["id"].string == id }
        }
        return availableModels.first { $0["isDefault"].boolean == true }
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

    func chooseModel(_ id: String?, effort: String? = nil) {
        preferredModel = id
        reasoningEffort = effort
        modelOverrides[selected?.id ?? ""] = (id, effort)
    }

    func refreshModels() async {
        guard state == .ready else { return }
        do {
            var params: [String: JSONValue] = ["limit": .number(100)]
            let cwd = selected?.directory ?? workspacePath
            if !cwd.isEmpty { params["cwd"] = .string(cwd) }
            let requested = epoch
            if !usesWebGateway { params.removeValue(forKey: "cwd") }
            let response = try await rpc("model/list", params)
            guard requested == epoch else { return }
            availableModels = response["data"].array
        } catch { report(error) }
    }

    func mergeModelCatalog(_ entries: [JSONValue], serverID: UUID?) {
        guard server?.id == serverID, serverID != nil else { return }
        var catalog = availableModels
        for entry in entries {
            guard let id = entry["model"].string, !id.isEmpty else { continue }
            if let index = catalog.firstIndex(where: { $0["model"].string == id }) {
                catalog[index] = entry
            } else {
                catalog.append(entry)
            }
        }
        availableModels = catalog
    }

    func togglePin(_ thread: ThreadSummary) {
        guard let server else { return }
        let pin = !pinned.contains(thread.id)
        do {
            try localStore.setPin(pin, server: server.id, thread: thread.id)
            if pin { pinned.insert(thread.id) } else { pinned.remove(thread.id) }
        } catch { report(error) }
    }

    func refreshThreads(query: String, archived: Bool, more: Bool = false, rootHistory: Bool? = nil) async {
        guard state == .ready else { return }
        let requested = UUID()
        listing = requested
        listQuery = query
        self.archived = archived
        if let rootHistory { webRootHistory = rootHistory }
        var params: [String: JSONValue] = ["limit": .number(35), "archived": .bool(archived)]
        if !query.isEmpty { params["searchTerm"] = .string(query) }
        if usesWebGateway && !workspacePath.isEmpty && !webRootHistory { params["cwd"] = .string(workspacePath) }
        if more, let cursor = nextThreadCursor { params["cursor"] = .string(cursor) }
        do {
            let result = try await rpc(webRootHistory ? "history/list" : "thread/list", params)
            guard requested == listing else { return }
            let matches = result["data"].array.compactMap(ThreadSummary.init)
            let page = webRootHistory && !query.isEmpty ? matches.filter { $0.title.localizedCaseInsensitiveContains(query) } : matches
            let known = Set(threads.map(\.id))
            threads = more ? threads + page.filter { !known.contains($0.id) } : page
            nextThreadCursor = result["nextCursor"].string
        } catch {
            if requested == listing { report(error) }
        }
    }

    func open(_ thread: ThreadSummary) async {
        saveDraftNow()
        selection = UUID()
        let requested = selection
        selected = thread
        resumedThread = nil
        replaceTranscript()
        recallModel()
        loadDraft()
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
            for turn in page["data"].array.reversed() {
                guard let id = turn["id"].string, loadedTurnIDs.insert(id).inserted else { continue }
                for item in turn["items"].array { merged.upsert(item) }
            }
            olderHistory.insert(contentsOf: merged.items, at: 0)
            nextTurnCursor = page["nextCursor"].string
            publishItems()
        } catch { report(error) }
    }

    func send() async {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let image = attachment
        let mention = skillMention
        guard state == .ready, !busy, !loadingThread, selected?.readOnly != true,
              !text.isEmpty || image != nil || mention != nil else { return }
        if usesWebGateway {
            await sendWeb(text: text, attachment: image, mention: mention)
            return
        }
        guard text.utf8.count <= 96_000 else {
            notification = "The message exceeds the 96 KB client limit."
            return
        }
        let requestEpoch = epoch
        let requestSelection = selection
        var input: [JSONValue] = []
        if !text.isEmpty { input.append(.object(["type": .string("text"), "text": .string(text)])) }
        if let image { input.append(.object(["type": .string("image"), "url": .string(image.dataURL)])) }
        if let mention { input.append(mention) }
        busy = true
        defer { if requestEpoch == epoch { busy = false } }
        do {
            var thread = selected
            if thread == nil {
                var params: [String: JSONValue] = [:]
                if !workspacePath.isEmpty { params["cwd"] = .string(workspacePath) }
                if let preferredModel { params["model"] = .string(preferredModel) }
                let result = try await rpc("thread/start", params)
                guard requestSelection == selection else { throw ConnectionChanged() }
                guard let created = ThreadSummary(result["thread"]) else { throw AppServerConnection.Failure.malformed }
                if let server {
                    draftTask?.cancel()
                    do {
                        try localStore.saveDraft(draft, server: server.id, thread: created.id)
                        try localStore.saveDraft("", server: server.id, thread: "")
                    } catch { report(error) }
                }
                selected = created
                resumedThread = created.id
                thread = created
            }
            guard let thread else { throw AppServerConnection.Failure.malformed }
            if resumedThread != thread.id { try await resume(thread.id, selection: requestSelection) }
            guard requestSelection == selection else { throw ConnectionChanged() }
            var params: [String: JSONValue] = ["threadId": .string(thread.id), "input": .array(input)]
            if let activeTurn {
                params["expectedTurnId"] = .string(activeTurn)
                _ = try await rpc("turn/steer", params)
            } else {
                guard !running else {
                    throw RPCError(code: -1, message: "The active turn is still syncing. Wait for its status before sending.")
                }
                if let preferredModel { params["model"] = .string(preferredModel) }
                if let reasoningEffort { params["effort"] = .string(reasoningEffort) }
                let result = try await rpc("turn/start", params)
                if requestSelection == selection { updateTurn(result["turn"]) }
            }
            if requestSelection == selection {
                if draft.trimmingCharacters(in: .whitespacesAndNewlines) == text { draft = "" }
                if attachment?.id == image?.id { attachment = nil }
                if skillMention == mention { skillMention = nil }
            }
            await refreshThreads(query: listQuery, archived: archived)
        } catch { if requestEpoch == epoch { report(error) } }
    }

    func interrupt() async {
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
        guard !thread.readOnly else { return }
        var params: [String: JSONValue] = ["threadId": .string(thread.id)]
        if let name { params["name"] = .string(name) }
        if usesWebGateway { params["cwd"] = .string(thread.directory) }
        do {
            let response = try await rpc(method, params)
            if method == "thread/fork", let fork = ThreadSummary(response["thread"]) {
                await open(fork)
            } else if method == "thread/name/set", selected?.id == thread.id, let name {
                selected = ThreadSummary(.object([
                    "id": .string(thread.id), "name": .string(name), "cwd": .string(thread.directory)
                ]))
            } else if method == "thread/archive", selected?.id == thread.id {
                newConversation()
            }
            await refreshThreads(query: listQuery, archived: archived)
        } catch { report(error) }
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
        guard let server else { return }
        do { draft = try localStore.draft(server: server.id, thread: selected?.id ?? "") }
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
        do { try localStore.saveDraft(draft, server: server.id, thread: selected?.id ?? "") }
        catch { report(error) }
    }

    private func connect(_ profile: ServerProfile, epoch requested: UUID, recovering: Bool) async {
        guard requested == epoch, let url = validatedAddress(profile.address) else { return }
        do {
            let secret: String
            if allowsSimulatorGateway(url), let fixture = simulatorCredential[profile.id] { secret = fixture }
            else { secret = try ServerProfiles.token(for: profile.id) }
            if profile.isWebGateway {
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
            if recovering, let selected { await restore(selected, selection: selection) }
            if requested == epoch { await refreshThreads(query: listQuery, archived: archived) }
            if requested == epoch { await refreshModels() }
        } catch {
            guard requested == epoch else { return }
            connection.close()
            web.close()
            pairedGateway = false
            state = recovering ? .reconnecting : .offline
            report(error)
        }
    }

    private func lostConnection(_ error: any Error) {
        guard state == .ready else { return }
        approvals = []
        webApprovalTargets = [:]
        webInstance = nil
        activeTurn = nil
        resumedThread = nil
        state = .reconnecting
        report(error)
        scheduleReconnect()
    }

    private func scheduleReconnect() {
        guard reconnectTask == nil, let server, foreground else { return }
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
            let params: [String: JSONValue] = ["threadId": .string(thread.id), "includeTurns": .bool(false)]
            let info = try await rpc("thread/read", params)
            guard requested == selection else { return }
            if let current = ThreadSummary(info["thread"]) { selected = current }
            let page = try await turnPage(thread.id)
            guard requested == selection else { return }
            installSnapshot(page["data"].array.reversed(), cursor: page["nextCursor"].string)
            running = selected?.activity == "active" || activeTurn != nil
            if running { try await resume(thread.id, selection: requested) }
        } catch let error as RPCError where error.code == -32601 {
            do {
                let info = try await rpc("thread/read", ["threadId": .string(thread.id), "includeTurns": .bool(true)])
                guard requested == selection else { return }
                installSnapshot(info["thread"]["turns"].array, cursor: nil)
                running = selected?.activity == "active" || activeTurn != nil
                if running { try await resume(thread.id, selection: requested) }
            } catch { if requested == selection { report(error) } }
        } catch { if requested == selection { report(error) } }
    }

    private func resume(_ id: String, selection requested: UUID) async throws {
        _ = try await rpc("thread/resume", ["threadId": .string(id), "excludeTurns": .bool(true)])
        guard requested == selection else { throw ConnectionChanged() }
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
    }

    private func installSnapshot(_ turns: some Sequence<JSONValue>, cursor: String?) {
        transcript = Transcript()
        olderHistory = []
        loadedTurnIDs = []
        activeTurn = nil
        finishedTurns = []
        reconstructing = true
        for turn in turns {
            if let id = turn["id"].string { loadedTurnIDs.insert(id) }
            for item in turn["items"].array { transcript.upsert(item) }
            updateTurn(turn)
        }
        reconstructing = false
        nextTurnCursor = cursor
        items = transcript.items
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
            if let turn = params["turn"] { updateTurn(turn) }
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
            finishedTurns.insert(id)
            if activeTurn == id {
                activeTurn = nil
                running = false
            }
            if !reconstructing, status == "failed" { notification = turn["error"]["message"].string ?? "The turn failed." }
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
        let choice = modelOverrides[selected?.id ?? ""]
        preferredModel = choice?.model
        reasoningEffort = choice?.effort
    }

    private func webRPC(_ method: String, _ params: [String: JSONValue]) async throws -> JSONValue {
        switch method {
        case "thread/list", "history/list":
            let response = try await web.event(method == "history/list" ? "history:list" : "thread:list", params)
            return .object(["data": .array(response["threads"].array.map(WebGatewayHistory.thread)),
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
            if let value = ThreadSummary(WebGatewayHistory.thread(response["thread"])), !thread.readOnly {
                selected = value
            }
            installSnapshot(response["thread"]["turns"].array, cursor: response["nextCursor"].string)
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
        defer { if requestEpoch == epoch { busy = false } }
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
            var params: [String: JSONValue] = [
                "text": .string(text), "instanceId": .string(webInstance),
                "clientRequestId": .string(UUID().uuidString)
            ]
            if let selected { params["threadId"] = .string(selected.id) }
            if let attachment {
                params["attachments"] = .array([.object([
                    "name": .string("image.jpg"), "mimeType": .string("image/jpeg"),
                    "data": .string(attachment.data.base64EncodedString())
                ])])
            }
            if let mention {
                var parts: [JSONValue] = []
                if !text.isEmpty { parts.append(.object(["type": .string("text"), "text": .string(text)])) }
                parts.append(mention)
                params["parts"] = .array(parts)
            }
            var turn: [String: JSONValue] = [:]
            if let preferredModel { turn["model"] = .string(preferredModel) }
            if let reasoningEffort { turn["effort"] = .string(reasoningEffort) }
            params["turn"] = .object(turn)
            let result = try await web.event("user:message", params)
            guard current == selection else { return }
            if selected == nil, let id = result["threadId"].string { adoptWebThread(id, title: text) }
            if draft.trimmingCharacters(in: .whitespacesAndNewlines) == text { draft = "" }
            if self.attachment?.id == attachment?.id { self.attachment = nil }
            if skillMention == mention { skillMention = nil }
            await refreshThreads(query: listQuery, archived: archived)
        } catch { if requestEpoch == epoch { report(error) } }
    }

    private func adoptWebThread(_ id: String, title: String) {
        guard selected == nil else { return }
        selected = ThreadSummary(.object(["id": .string(id), "name": .string(String(title.prefix(84))),
                                          "cwd": .string(workspacePath)]))
        modelOverrides[id] = modelOverrides[""]
        modelOverrides.removeValue(forKey: "")
        guard let server else { return }
        do {
            try localStore.saveDraft(draft, server: server.id, thread: id)
            try localStore.saveDraft("", server: server.id, thread: "")
        } catch { report(error) }
    }

    private func processWeb(_ envelope: JSONValue) {
        guard let type = envelope["type"].string else { return }
        let payload = envelope["payload"]
        let threadID = envelope["sessionId"].string ?? payload["sessionId"].string
        let instance = envelope["instanceId"].string ?? payload["instanceId"].string
        guard selected?.readOnly != true, (threadID != nil && threadID == selected?.id) ||
              (instance != nil && instance == webInstance) else { return }
        let seq = envelope["seq"].integer ?? 0
        let id = "web:\(envelope["epoch"].string ?? "live"):\(seq)"
        switch type {
        case "usage":
            updateContextUsage(payload["tokenUsage"])
        case "init":
            if let instance { webInstance = instance }
            if let threadID { adoptWebThread(threadID, title: draft) }
        case "status":
            running = payload["busy"].boolean == true
            activeTurn = payload["turnId"].string
            if !running { webMessageItem = nil; flushDeltas() }
        case "user_message":
            webMessageItem = nil
            if let threadID { adoptWebThread(threadID, title: payload["text"].string ?? "") }
            let text = payload["text"].string ?? ""
            var content: [JSONValue] = [.object(["type": .string("text"), "text": .string(text)])]
            content += payload["attachments"].array.map { attachment in
                .object(["type": .string("image"), "name": attachment["name"]])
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
}
