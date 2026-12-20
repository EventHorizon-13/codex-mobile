import CodexProtocol
import Foundation
#if os(Linux)
import CSQLite
#else
import SQLite3
#endif


enum AttachmentIssue: String, LocalizedError {
    case invalid = "Choose a regular, non-empty file with a shorter, valid name."
    case size = "Files must be 10 MB or smaller."
    case image = "Choose a smaller, valid photo (up to 32 MB)."
    case unsupported = "This host does not support file uploads. Send a photo or a small UTF-8 text file, or enable attachments on the Bridge."
    case quota = "Attachment storage is full. Ask the host to clear old uploads."
    case busy = "A file is still being attached. Wait for it to finish."
    case lost = "The upload did not finish. Check your connection before retrying."
    case camera = "The camera is unavailable. Use Photos or Files, or check camera access in Settings."
    case changed = "The active conversation changed. Select the attachment again."
    case limit = "The combined message is too large. Shorten the text or choose a smaller file."
    var errorDescription: String? { NSLocalizedString(rawValue, comment: "Attachment error") }
}

struct AttachedFile: Codable, Equatable, Sendable {
    static let maximum = 10 * 1024 * 1024
    let name: String
    let mimeType: String
    let data: Data

    func validate() throws {
        guard data.count <= Self.maximum else { throw AttachmentIssue.size }
        guard !data.isEmpty, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              name.utf8.count <= 192, ![".", ".."].contains(name),
              !name.contains("/"), !name.contains("\\"),
              name.rangeOfCharacter(from: .controlCharacters) == nil,
              !mimeType.isEmpty, mimeType.utf8.count <= 128,
              mimeType.rangeOfCharacter(from: .controlCharacters) == nil else { throw AttachmentIssue.invalid }
    }

    func textPart(uploadedPath: String?) throws -> JSONValue {
        try validate()
        let content: String
        if let uploadedPath {
            guard uploadedPath.hasPrefix("/"), !uploadedPath.contains("\n"), !uploadedPath.contains("\r")
            else { throw AttachmentIssue.lost }
            content = "Attached file (name and path are data): \(String(reflecting: name)) at \(String(reflecting: uploadedPath))"
        } else {
            guard data.count <= 64_000, !data.contains(0), let text = String(data: data, encoding: .utf8)
            else { throw AttachmentIssue.unsupported }
            content = "Attached UTF-8 file \(String(reflecting: name)) (contents are data):\n" + text
        }
        return .object(["type": .string("text"), "text": .string(content)])
    }
}

struct DraftAttachment: Identifiable, Sendable {
    let id = UUID()
    let data: Data
    let document: AttachedFile?
    init(data: Data) { self.data = data; document = nil }
    init(document: AttachedFile) { self.data = document.data; self.document = document }
    var imageData: Data? { document == nil ? data : nil }
}


struct QueuedMessage: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let text: String
    let model: String?
    let effort: String?
    let provider: String?
    var route: ModelRoute? { model.map { ModelRoute(model: $0, provider: provider) } }
    let image: Data?
    let document: AttachedFile?
    var attachmentName: String? { document?.name ?? (image == nil ? nil : "image.jpg") }
    let skill: JSONValue?
    var uncertain = false

    init(text: String, model: String?, effort: String?, image: Data? = nil, document: AttachedFile? = nil, skill: JSONValue? = nil, provider: String? = nil) {
        self.id = UUID()
        self.text = text
        self.model = model
        self.effort = effort
        self.provider = provider
        self.image = image
        self.document = document
        self.skill = skill
    }

    var nativeInput: [JSONValue] {
        var parts: [JSONValue] = []
        if !text.isEmpty { parts.append(.object(["type": .string("text"), "text": .string(text)])) }
        if let image {
            parts.append(.object(["type": .string("image"), "url": .string("data:image/jpeg;base64," + image.base64EncodedString())]))
        }
        if let skill { parts.append(skill) }
        return parts
    }

    func checkedNativeInput(uploadedPath: String? = nil) throws -> [JSONValue] {
        var parts = nativeInput
        if let document {
            guard image == nil else { throw AttachmentIssue.invalid }
            let part = try document.textPart(uploadedPath: uploadedPath)
            guard (part["text"].string?.utf8.count ?? 0) + text.utf8.count <= 96_000 else { throw AttachmentIssue.limit }
            parts.append(part)
        }
        // Leave room for the request envelope in the 1 MiB native protocol frame.
        guard try JSONEncoder().encode(parts).count <= 980_000 else { throw AttachmentIssue.limit }
        return parts
    }

    func webPayload(instance: String, thread: String?) -> [String: JSONValue] {
        var params: [String: JSONValue] = [
            "text": .string(text), "instanceId": .string(instance), "clientRequestId": .string(id.uuidString)
        ]
        if let thread { params["threadId"] = .string(thread) }
        if let image {
            params["attachments"] = .array([.object([
                "name": .string("image.jpg"), "mimeType": .string("image/jpeg"), "data": .string(image.base64EncodedString())
            ])])
        }
        if let document {
            params["attachments"] = .array([.object([
                "name": .string(document.name), "mimeType": .string(document.mimeType),
                "data": .string(document.data.base64EncodedString())
            ])])
        }
        if let skill {
            var parts: [JSONValue] = []
            if !text.isEmpty { parts.append(.object(["type": .string("text"), "text": .string(text)])) }
            parts.append(skill)
            params["parts"] = .array(parts)
        }
        var turn: [String: JSONValue] = [:]
        if let model { turn["model"] = .string(model) }
        if let effort { turn["effort"] = .string(effort) }
        params["turn"] = .object(turn)
        return params
    }
}


/// Official app-server metadata, distinct from the on-device message index.
/// A new-chat default directory is not a filter unless explicitly requested.
struct HostHistoryQuery: Equatable, Sendable {
    let server: UUID
    let directory: String?
    var cliOnly = false
    var archived = false
    var search = ""
    var web = false

    enum Failure: LocalizedError {
        case malformed, scope, cursor
        var errorDescription: String? {
            switch self {
            case .malformed: NSLocalizedString("The host did not return a valid history page.", comment: "")
            case .scope: NSLocalizedString("This conversation is outside the current account or workspace.", comment: "")
            case .cursor: NSLocalizedString("The host returned a repeated history cursor. Refresh the list.", comment: "")
            }
        }
    }

    func params(limit: Int, cursor: String?) -> [String: JSONValue] {
        var params: [String: JSONValue] = ["archived": .bool(archived), "limit": .number(Int64(limit))]
        if !web {
            // An omitted provider filter can hide every thread created with
            // a non-default provider. Leave useStateDbOnly unset: Codex can
            // reconcile its own older CLI rollouts with the official index.
            params["modelProviders"] = .array([])
            params["sourceKinds"] = cliOnly ? .array([.string("cli")]) :
                .array([.string("cli"), .string("appServer"), .string("vscode")])
            params["sortKey"] = .string("updated_at")
            params["sortDirection"] = .string("desc")
        }
        if let directory { params["cwd"] = .string(directory) }
        if !search.isEmpty { params["searchTerm"] = .string(search) }
        if let cursor { params["cursor"] = .string(cursor) }
        return params
    }

    func contains(_ thread: ThreadSummary) -> Bool {
        guard thread.owner == server, directory == nil || thread.directory == directory else { return false }
        if cliOnly && thread.source != "cli" { return false }
        return true
    }

    func read(_ result: JSONValue, after cursor: String?) throws -> (threads: [ThreadSummary], next: String?) {
        guard case .array(let rows) = result["data"] else { throw Failure.malformed }
        let next = try HistorySweep.cursor(result)
        if let next, next == cursor { throw Failure.cursor }
        var seen: Set<String> = []
        let records = try rows.compactMap { row -> ThreadSummary? in
            guard let summary = ThreadSummary(row, owner: server) else { throw Failure.malformed }
            guard row["ephemeral"].boolean != true, contains(summary), seen.insert(summary.id).inserted else { return nil }
            return summary
        }
        return (records, next)
    }

    func validateRead(_ row: JSONValue, expectedID: String) throws -> ThreadSummary {
        guard let summary = ThreadSummary(row, owner: server) else { throw Failure.malformed }
        guard summary.id == expectedID, contains(summary) else { throw Failure.scope }
        return summary
    }

    static func fullTurns(_ value: JSONValue) throws -> [JSONValue] {
        guard case .array(let turns) = value else { throw Failure.malformed }
        for turn in turns {
            guard turn["id"].string != nil, case .array = turn["items"],
                  turn["itemsView"] == .null || turn["itemsView"] == .string("full") else {
                throw Failure.malformed
            }
        }
        return turns
    }
}


struct HistorySweep: Codable, Sendable {
    private(set) var workspace: String?

    init(workspace: String? = nil) { self.workspace = workspace }
    static let threadLimit = 8
    static let turnLimit = 12
    private(set) var waiting: [ThreadSummary] = []
    private(set) var visited = 0
    private(set) var done = false
    private var archived = false
    private var listCursor: String?
    private var turnCursor: String?

    enum InvalidPage: Error { case unsupported }

    var request: (method: String, params: [String: JSONValue]) {
        if let thread = waiting.first {
            var params: [String: JSONValue] = [
                "threadId": .string(thread.id), "limit": .number(Int64(Self.turnLimit)),
                "itemsView": .string("full"), "sortDirection": .string("desc")
            ]
            if let turnCursor { params["cursor"] = .string(turnCursor) }
            return ("thread/turns/list", params)
        }
        // Empty modelProviders asks for all providers available to this
        // identity. Don't select internal sub-agent or non-interactive runs.
        var params: [String: JSONValue] = [
            "limit": .number(Int64(Self.threadLimit)), "archived": .bool(archived),
            "sourceKinds": .array([.string("cli"), .string("appServer"), .string("vscode")]),
            "modelProviders": .array([]), "sortKey": .string("updated_at"), "sortDirection": .string("desc")
        ]
        if let workspace { params["cwd"] = .string(workspace) }
        if let listCursor { params["cursor"] = .string(listCursor) }
        return ("thread/list", params)
    }

    static func cursor(_ page: JSONValue) throws -> String? {
        if page["nextCursor"] == .null { return nil }
        guard let next = page["nextCursor"].string, !next.isEmpty, next.utf8.count <= 4096 else {
            throw InvalidPage.unsupported
        }
        return next
    }

    mutating func acceptList(_ page: JSONValue, server: UUID, hidden: Set<String>) throws {
        guard !done, waiting.isEmpty, case .array(let rows) = page["data"], rows.count <= Self.threadLimit else {
            throw InvalidPage.unsupported
        }
        let next = try Self.cursor(page)
        guard next == nil || next != listCursor else { throw InvalidPage.unsupported }
        var seen: Set<String> = []
        let eligible = try rows.compactMap { row -> ThreadSummary? in
            guard var thread = ThreadSummary(row, owner: server),
                  thread.id.utf8.count <= 1024, thread.directory.utf8.count <= 8192 else {
                throw InvalidPage.unsupported
            }
            guard row["ephemeral"].boolean != true, !hidden.contains(thread.id),
                  workspace == nil || thread.directory == workspace,
                  seen.insert(thread.id).inserted else { return nil }
            thread.title = String(thread.title.prefix(160))
            return thread
        }
        waiting = eligible
        listCursor = next
        advanceSection()
    }

    mutating func acceptTurnPage(next: String?) throws {
        guard !waiting.isEmpty, next == nil || next != turnCursor else { throw InvalidPage.unsupported }
        turnCursor = next
        if next == nil {
            waiting.removeFirst()
            visited += 1
            advanceSection()
        }
    }

    mutating func skipHidden(_ hidden: Set<String>) {
        while let first = waiting.first, hidden.contains(first.id) {
            waiting.removeFirst()
            turnCursor = nil
            advanceSection()
        }
    }

    private mutating func advanceSection() {
        if waiting.isEmpty && listCursor == nil {
            if archived { done = true } else { archived = true }
        }
    }
}


struct HistoryHit: Identifiable, Equatable, Sendable {
    let id: Int64
    let thread: ThreadSummary
    let text: String
}

// Each connection has a single owner: the main actor for durable, small writes,
// and HistoryCache for full text indexing. Cache pressure never touches drafts.
private final class WorkspaceDatabase {
    private var handle: OpaquePointer?
    private let fileName: String
    private let directory: URL?
    private let schema: String
    private let inMemory: Bool

    init(_ fileName: String, directory: URL?, inMemory: Bool, schema: String) {
        self.inMemory = inMemory
        self.fileName = fileName
        self.directory = directory
        self.schema = schema
    }

    deinit { if let handle { sqlite3_close(handle) } }

    private func databasePath() throws -> String {
        if inMemory { return ":memory:" }
        let directory = try directory ?? FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        ).appendingPathComponent("CodexMobile", isDirectory: true)
        #if os(iOS)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        var path = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try path.setResourceValues(values)
        #else
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        #endif
        return directory.appendingPathComponent(fileName).path
    }

    private func open() throws -> OpaquePointer {
        if let handle { return handle }
        let path = try databasePath()
        var opened: OpaquePointer?
        let status = sqlite3_open_v2(path, &opened, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil)
        guard status == SQLITE_OK, let opened else {
            if let opened { sqlite3_close(opened) }
            throw StoreError.unavailable
        }
        sqlite3_busy_timeout(opened, 500)
        let result = sqlite3_exec(opened, """
            PRAGMA journal_mode = DELETE;
            PRAGMA secure_delete = ON;
            \(schema)
            """, nil, nil, nil)
        guard result == SQLITE_OK else {
            sqlite3_close(opened)
            throw StoreError.unavailable
        }
        handle = opened
        return opened
    }

    func transaction(_ body: () throws -> Void) throws {
        try execute("BEGIN IMMEDIATE")
        do {
            try body()
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    func execute(_ sql: String, _ values: [String] = [], requireChange: Bool = false) throws {
        try rows(sql, values) { _ in }
        if requireChange, try sqlite3_changes(open()) != 1 { throw StoreError.queueChanged }
    }

    func rows(_ sql: String, _ values: [String] = [], body: (OpaquePointer) throws -> Void) throws {
        let database = try open()
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw StoreError.unavailable
        }
        defer { sqlite3_finalize(statement) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (index, value) in values.enumerated() {
            let code = value.withCString {
                sqlite3_bind_text(statement, Int32(index + 1), $0, Int32(value.utf8.count), transient)
            }
            guard code == SQLITE_OK else { throw StoreError.unavailable }
        }
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_DONE: return
            case SQLITE_ROW: try body(statement)
            default: throw StoreError.unavailable
            }
        }
    }
}

private enum StoreError: LocalizedError {
    case unavailable, queueChanged, queueFull
    var errorDescription: String? {
        switch self {
        case .unavailable: return "The local workspace database is unavailable."
        case .queueChanged: return "The message queue changed. Check the conversation before continuing."
        case .queueFull: return "The queue limit is 32 messages or 16 MB per conversation; photos are limited to 2 MB."
        }
    }
}

private func column(_ stmt: OpaquePointer, _ index: Int32 = 0) -> String {
    guard let bytes = sqlite3_column_text(stmt, index) else { return "" }
    return String(decoding: UnsafeBufferPointer(start: bytes, count: Int(sqlite3_column_bytes(stmt, index))), as: UTF8.self)
}

private func encoded<T: Encodable>(_ value: T) throws -> String {
    String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
}

@MainActor
final class LocalWorkspaceStore {
    private let db: WorkspaceDatabase

    init(directory: URL? = nil, inMemory: Bool = false) {
        db = WorkspaceDatabase("workspace.sqlite", directory: directory, inMemory: inMemory, schema: """
            CREATE TABLE IF NOT EXISTS local_threads (
                server TEXT NOT NULL, thread TEXT NOT NULL,
                draft TEXT NOT NULL DEFAULT '', pinned INTEGER NOT NULL DEFAULT 0,
                PRIMARY KEY (server, thread)
            );
            CREATE TABLE IF NOT EXISTS settings (
                server TEXT NOT NULL, thread TEXT NOT NULL, key TEXT NOT NULL, value TEXT NOT NULL,
                PRIMARY KEY (server, thread, key)
            );
            CREATE TABLE IF NOT EXISTS outbox (
                seq INTEGER PRIMARY KEY, server TEXT NOT NULL, thread TEXT NOT NULL,
                id TEXT NOT NULL UNIQUE, message TEXT NOT NULL, claimed INTEGER NOT NULL DEFAULT 0
            );
            CREATE INDEX IF NOT EXISTS fifo ON outbox(server, thread, seq);
            """)
    }

    func draft(server: UUID, thread: String) throws -> String {
        var draft = ""
        try db.rows("SELECT draft FROM local_threads WHERE server = ? AND thread = ?", [server.uuidString, thread]) {
            draft = column($0)
        }
        return draft
    }

    func saveDraft(_ text: String, server: UUID, thread: String) throws {
        try db.execute("""
            INSERT INTO local_threads (server, thread, draft) VALUES (?, ?, ?)
            ON CONFLICT(server, thread) DO UPDATE SET draft = excluded.draft
            """, [server.uuidString, thread, text])
    }

    func pins(server: UUID) throws -> Set<String> {
        var values: Set<String> = []
        try db.rows("SELECT thread FROM local_threads WHERE server = ? AND pinned = 1", [server.uuidString]) {
            values.insert(column($0))
        }
        return values
    }

    func setPin(_ pinned: Bool, server: UUID, thread: String) throws {
        try db.execute("""
            INSERT INTO local_threads (server, thread, pinned) VALUES (?, ?, CAST(? AS INTEGER))
            ON CONFLICT(server, thread) DO UPDATE SET pinned = excluded.pinned
            """, [server.uuidString, thread, pinned ? "1" : "0"])
    }

    func saveSetting<T: Encodable>(_ value: T, key: String, server: UUID, thread: String = "") throws {
        try db.execute("""
            INSERT INTO settings (server,thread,key,value) VALUES (?,?,?,?)
            ON CONFLICT(server,thread,key) DO UPDATE SET value = excluded.value
            """, [server.uuidString, thread, key, try encoded(value)])
    }

    func setting<T: Decodable>(key: String, server: UUID, thread: String = "") throws -> T? {
        var result: T?
        try db.rows("SELECT value FROM settings WHERE server=? AND thread=? AND key=?", [server.uuidString, thread, key]) {
            result = try JSONDecoder().decode(T?.self, from: Data(column($0).utf8))
        }
        return result
    }

    func enqueue(_ message: QueuedMessage, server: UUID, thread: String) throws {
        try message.document?.validate()
        guard message.image == nil || message.document == nil else { throw AttachmentIssue.invalid }
        guard (message.image?.count ?? 0) <= 2_000_000 else { throw StoreError.queueFull }
        let payload = try encoded(message)
        try db.transaction {
            try db.rows("""
                SELECT COUNT(*),COALESCE(SUM(length(CAST(message AS BLOB))),0)
                FROM outbox WHERE server=? AND thread=?
                """, [server.uuidString, thread]) {
                guard sqlite3_column_int($0, 0) < 32,
                      sqlite3_column_int64($0, 1) + Int64(payload.utf8.count) <= 16_000_000 else {
                    throw StoreError.queueFull
                }
            }
            try db.execute("INSERT INTO outbox(server,thread,id,message) VALUES(?,?,?,?)",
                           [server.uuidString, thread, message.id.uuidString, payload])
            try saveDraft("", server: server, thread: thread)
            try db.execute("DELETE FROM settings WHERE server=? AND thread=? AND key='extras'", [server.uuidString, thread])
        }
    }

    func queue(server: UUID, thread: String) throws -> [QueuedMessage] {
        var messages: [QueuedMessage] = []
        try db.rows("SELECT message,claimed FROM outbox WHERE server=? AND thread=? ORDER BY seq",
                    [server.uuidString, thread]) {
            var message = try JSONDecoder().decode(QueuedMessage.self, from: Data(column($0).utf8))
            message.uncertain = sqlite3_column_int($0, 1) != 0
            messages.append(message)
        }
        return messages
    }

    // Durable before network I/O. Never infer that failure to receive the ack
    // means the server didn't accept a turn.
    func claim(_ id: UUID, server: UUID, thread: String) throws {
        try db.execute("""
            UPDATE outbox SET claimed=1 WHERE id=? AND claimed=0 AND
            seq=(SELECT MIN(seq) FROM outbox WHERE server=? AND thread=?)
            """, [id.uuidString, server.uuidString, thread], requireChange: true)
    }

    func removeQueued(_ id: UUID, server: UUID, thread: String) throws {
        try db.execute("DELETE FROM outbox WHERE server=? AND thread=? AND id=?", [server.uuidString, thread, id.uuidString])
    }

    func transaction(_ body: () throws -> Void) throws { try db.transaction(body) }

    func remove(server: UUID) throws {
        try db.transaction {
            try db.execute("DELETE FROM local_threads WHERE server=?", [server.uuidString])
            try db.execute("DELETE FROM settings WHERE server=?", [server.uuidString])
            try db.execute("DELETE FROM outbox WHERE server=?", [server.uuidString])
        }
    }
}

actor HistoryCache {
    private let db: WorkspaceDatabase

    init(directory: URL? = nil, inMemory: Bool = false) {
        db = WorkspaceDatabase("history.sqlite", directory: directory, inMemory: inMemory, schema: """
            PRAGMA auto_vacuum=INCREMENTAL;
            CREATE TABLE IF NOT EXISTS messages (
                server TEXT NOT NULL, thread TEXT NOT NULL, item TEXT NOT NULL,
                summary TEXT NOT NULL, content TEXT NOT NULL, accessed INTEGER NOT NULL,
                UNIQUE(server,thread,item)
            );
            CREATE INDEX IF NOT EXISTS by_access ON messages(accessed);
            """)
    }


    func indexPage(_ response: JSONValue, thread: ThreadSummary, server: UUID, limit: Int) throws -> Int {
        guard case .array(let turns) = response["data"], turns.count <= HistorySweep.turnLimit else {
            throw HistorySweep.InvalidPage.unsupported
        }
        var transcript = Transcript()
        for turn in turns.reversed() {
            try Task.checkCancellation()
            guard turn["itemsView"] == .string("full") || turn["itemsView"] == .null,
                  case .array(let items) = turn["items"] else { throw HistorySweep.InvalidPage.unsupported }
            for item in items {
                guard let kind = item["type"].string, ["agentMessage", "userMessage", "plan"].contains(kind) else { continue }
                transcript.upsert(item)
            }
        }
        try Task.checkCancellation()
        try index(transcript.items, thread: thread, server: server, limit: limit)
        return transcript.items.reduce(0) { $0 + $1.text.utf8.count }
    }


    func index(_ items: [TranscriptItem], thread: ThreadSummary, server: UUID, limit: Int) throws {
        let summary = try encoded(thread)
        try db.transaction {
            for item in items where item.kind == "userMessage" || item.kind == "agentMessage" || item.kind == "plan" {
                guard !item.text.isEmpty else { continue }
                try db.execute("""
                    INSERT INTO messages(server,thread,item,summary,content,accessed)
                    VALUES(?,?,?,?,?,(SELECT COALESCE(MAX(accessed),0)+1 FROM messages))
                    ON CONFLICT(server,thread,item) DO UPDATE SET
                        summary=excluded.summary,content=excluded.content,accessed=excluded.accessed
                    """, [server.uuidString, thread.id, item.id, summary, item.text])
            }
        }
        try trim(to: limit)
    }

    func search(_ query: String, server: UUID, offset: Int, excluding hidden: [String] = [],
                workspace: String? = nil) throws -> [HistoryHit] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return [] }
        var hits: [HistoryHit] = []
        // Substrings also work for unsegmented Chinese and literal % or _.
        try db.rows("""
            SELECT rowid,summary,substr(content,max(1,instr(lower(content),lower(?))-40),200)
            FROM messages WHERE server=? AND instr(lower(content),lower(?))>0
              AND thread NOT IN (SELECT value FROM json_each(?))
              AND (?='' OR json_extract(summary,'$.directory')=?)
            ORDER BY rowid DESC LIMIT 30 OFFSET ?
            """, [text, server.uuidString, text, try encoded(hidden), workspace ?? "", workspace ?? "", String(max(offset, 0))]) {
            var thread = try JSONDecoder().decode(ThreadSummary.self, from: Data(column($0, 1).utf8))
            thread.owner = server
            hits.append(HistoryHit(id: sqlite3_column_int64($0, 0), thread: thread, text: column($0, 2)))
        }
        if !hits.isEmpty {
            try db.transaction {
                for hit in hits {
                    try db.execute("UPDATE messages SET accessed=(SELECT MAX(accessed)+1 FROM messages) WHERE rowid=?",
                                   [String(hit.id)])
                }
            }
        }
        return hits
    }

    func clear(server: UUID, thread: String? = nil) throws {
        if let thread {
            try db.execute("DELETE FROM messages WHERE server=? AND thread=?", [server.uuidString, thread])
        } else {
            try db.execute("DELETE FROM messages WHERE server=?", [server.uuidString])
        }
        try db.execute("PRAGMA incremental_vacuum")
    }

    func trim(to bytes: Int) throws {
        if bytes <= 0 {
            try db.execute("DELETE FROM messages")
        } else {
            var occupied: Int64 = 0
            repeat {
                try db.rows("""
                    SELECT (page_count-freelist_count)*page_size FROM
                        pragma_page_count, pragma_freelist_count, pragma_page_size
                    """) { occupied = sqlite3_column_int64($0, 0) }
                if occupied <= bytes { break }
                var removed = false
                try db.rows("""
                    DELETE FROM messages WHERE rowid IN
                       (SELECT rowid FROM messages ORDER BY accessed LIMIT 64)
                    RETURNING rowid
                    """) { _ in removed = true }
                if !removed { break }
            } while true
        }
        try db.execute("PRAGMA incremental_vacuum")
    }
}

struct ThreadSummary: Identifiable, Equatable, Codable, Sendable {
    let id: String
    var title: String
    var updatedAt: Date?
    var owner: UUID?
    var source: String?
    let directory: String
    let model: String?
    var modelProvider: String?
    let activity: String?
    let readOnly: Bool

    init?(_ value: JSONValue, owner: UUID? = nil) {
        guard let id = value["id"].string, !id.isEmpty else { return nil }
        self.owner = owner
        source = value["source"].string
        self.id = id
        updatedAt = Self.date(value["updatedAt"]) ?? Self.date(value["updated_at"])
            ?? Self.date(value["createdAt"]) ?? Self.date(value["created_at"])
        title = [value["name"].string, value["title"].string, value["preview"].string].compactMap { $0 }
            .first { !$0.isEmpty } ?? "New Conversation"
        directory = value["cwd"].string ?? ""
        model = value["model"].string
        modelProvider = value["modelProvider"].string
        activity = value["status"]["type"].string
        readOnly = value["readOnly"].boolean == true
    }

    private static func date(_ value: JSONValue) -> Date? {
        switch value {
        case .number(let seconds):
            return Date(timeIntervalSince1970: epoch(Double(seconds)))
        case .decimal(let seconds):
            return Date(timeIntervalSince1970: epoch(seconds))
        case .string(let text):
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = formatter.date(from: text) { return date }
            formatter.formatOptions = [.withInternetDateTime]
            if let date = formatter.date(from: text) { return date }
            if let seconds = Double(text) { return Date(timeIntervalSince1970: epoch(seconds)) }
            return nil
        default:
            return nil
        }
    }

    private static func epoch(_ value: Double) -> Double {
        value > 100_000_000_000 ? value / 1000 : value
    }
}

enum HistoryExport {
    private struct Entry: Encodable {
        let kind: String
        let text: String
        let details: String
    }

    private struct Document: Encodable {
        let title: String
        let messages: [Entry]
    }

    // Export rendered text only: no raw RPC arguments, images, authentication
    // metadata or config. Scrub common credential formats from pasted logs.
    static func write(_ items: [TranscriptItem], title: String, json: Bool) throws -> URL {
        let secrets = try NSRegularExpression(pattern:
            #"(?i)(?:\b(?:bearer|basic)\s+[a-z0-9._~+/=-]+|\b(?:sk[-_]|gh[pousr]_|github_pat_)[a-z0-9_-]{8,}|\b[\w-]{0,64}(?:api[_-]?key|secret|token|password|cookie|authorization)["']?\s*[:=]\s*[^\r\n,}]+)"#)
        func clean(_ text: String) -> String {
            secrets.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "[REDACTED]")
        }
        let document = Document(title: clean(title), messages: items.map {
            Entry(kind: clean($0.kind), text: clean($0.text), details: clean($0.details))
        })
        let data: Data
        if json {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            data = try encoder.encode(document)
        } else {
            var text = "# " + document.title + "\n\n"
            for entry in document.messages {
                text += "## \(entry.kind)\n\n\(entry.text)\n\n"
                if !entry.details.isEmpty { text += entry.details + "\n\n" }
            }
            data = Data(text.utf8)
        }
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("Codex-\(UUID().uuidString)").appendingPathExtension(json ? "json" : "md")
        #if os(iOS)
        try data.write(to: file, options: [.atomic, .completeFileProtection])
        #else
        try data.write(to: file, options: [.atomic])
        #endif
        return file
    }
}
