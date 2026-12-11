import CodexProtocol
import Combine
import Foundation

struct ThreadSummary: Identifiable, Equatable {
    let id: String
    let title: String
    let directory: String
    let model: String?
    let activity: String?

    init?(_ value: JSONValue) {
        guard let id = value["id"].string else { return nil }
        self.id = id
        title = [value["name"].string, value["preview"].string].compactMap { $0 }
            .first { !$0.isEmpty } ?? "New Conversation"
        directory = value["cwd"].string ?? ""
        model = value["model"].string
        activity = value["status"]["type"].string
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
    @Published private(set) var pinned: Set<String> = []
    @Published var draft = "" {
        didSet { if !restoringDraft { scheduleDraftSave() } }
    }
    @Published var workspacePath = ""
    @Published var preferredModel: String?
    @Published var reasoningEffort: String?
    @Published var attachment: DraftAttachment?
    @Published var skillMention: JSONValue?

    private let connection = AppServerConnection()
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
    }

    func saveServer(name: String, address: String, token: String, editing: ServerProfile?) throws -> ServerProfile {
        guard let url = ServerEndpoint.url(address) else {
            throw RPCError(code: -1, message: "Enter a WSS address without credentials, a query, or a fragment.")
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
        if !secret.isEmpty { try ServerProfiles.setToken(secret, for: profile.id) }
        servers.removeAll { $0.id == profile.id }
        servers.append(profile)
        ServerProfiles.save(servers)
        if server?.id == profile.id { switchServer(profile) }
        return profile
    }

    func removeServer(_ profile: ServerProfile) throws {
        if server?.id == profile.id { switchServer(nil) }
        try localStore.remove(server: profile.id)
        try ServerProfiles.deleteToken(for: profile.id)
        servers.removeAll { $0.id == profile.id }
        ServerProfiles.save(servers)
    }

    func switchServer(_ profile: ServerProfile?) {
        saveDraftNow()
        epoch = UUID()
        reconnectTask?.cancel()
        reconnectTask = nil
        connection.close()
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
        loadDraft()
    }

    func togglePin(_ thread: ThreadSummary) {
        guard let server else { return }
        let pin = !pinned.contains(thread.id)
        do {
            try localStore.setPin(pin, server: server.id, thread: thread.id)
            if pin { pinned.insert(thread.id) } else { pinned.remove(thread.id) }
        } catch { report(error) }
    }

    func refreshThreads(query: String, archived: Bool, more: Bool = false) async {
        guard state == .ready else { return }
        let requested = UUID()
        listing = requested
        listQuery = query
        self.archived = archived
        var params: [String: JSONValue] = ["limit": .number(35), "archived": .bool(archived)]
        if !query.isEmpty { params["searchTerm"] = .string(query) }
        if more, let cursor = nextThreadCursor { params["cursor"] = .string(cursor) }
        do {
            let result = try await rpc("thread/list", params)
            guard requested == listing else { return }
            let page = result["data"].array.compactMap(ThreadSummary.init)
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
        guard state == .ready, !busy, !loadingThread, !text.isEmpty || image != nil || mention != nil else { return }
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
        do { try await connection.respond(id: approval.id, result: approval.reply(allow: allow)) }
        catch {
            if current == epoch { report(error) }
        }
    }

    func changeThread(_ thread: ThreadSummary, method: String, name: String? = nil) async {
        var params: [String: JSONValue] = ["threadId": .string(thread.id)]
        if let name { params["name"] = .string(name) }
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
        let result = try await connection.call(method, params)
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
        guard requested == epoch, let url = ServerEndpoint.url(profile.address) else { return }
        do {
            let secret = try ServerProfiles.token(for: profile.id)
            _ = try await connection.connect(url: url, token: secret)
            guard requested == epoch else { return }
            state = .ready
            notification = nil
            if recovering, let selected { await restore(selected, selection: selection) }
            if requested == epoch { await refreshThreads(query: listQuery, archived: archived) }
        } catch {
            guard requested == epoch else { return }
            connection.close()
            state = recovering ? .reconnecting : .offline
            report(error)
        }
    }

    private func lostConnection(_ error: any Error) {
        guard state == .ready else { return }
        approvals = []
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
        return try await rpc("thread/turns/list", params)
    }

    private func replaceTranscript() {
        refreshTask?.cancel()
        refreshTask = nil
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
            bufferedDeltas.append((id, kind, delta))
            if bufferedDeltas.count >= 96 { flushDeltas() }
            else if refreshTask == nil {
                refreshTask = Task { [weak self] in
                    do { try await Task.sleep(for: .milliseconds(45)) } catch { return }
                    self?.flushDeltas()
                }
            }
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
