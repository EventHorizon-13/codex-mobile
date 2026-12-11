import Foundation
import SQLite3

@MainActor
final class LocalWorkspaceStore {
    private var handle: OpaquePointer?
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    func draft(server: UUID, thread: String) throws -> String {
        try run("SELECT draft FROM local_threads WHERE server = ? AND thread = ?", [server.uuidString, thread]) {
            guard sqlite3_step($0) == SQLITE_ROW, let text = sqlite3_column_text($0, 0) else { return "" }
            return String(cString: text)
        }
    }

    func saveDraft(_ text: String, server: UUID, thread: String) throws {
        let limited = String(decoding: text.utf8.prefix(96_000), as: UTF8.self)
        try run("""
            INSERT INTO local_threads (server, thread, draft) VALUES (?, ?, ?)
            ON CONFLICT(server, thread) DO UPDATE SET draft = excluded.draft
            """, [server.uuidString, thread, limited], finish)
    }

    func pins(server: UUID) throws -> Set<String> {
        try run("SELECT thread FROM local_threads WHERE server = ? AND pinned = 1", [server.uuidString]) {
            var values: Set<String> = []
            while sqlite3_step($0) == SQLITE_ROW {
                if let value = sqlite3_column_text($0, 0) { values.insert(String(cString: value)) }
            }
            return values
        }
    }

    func setPin(_ pinned: Bool, server: UUID, thread: String) throws {
        try run("""
            INSERT INTO local_threads (server, thread, pinned) VALUES (?, ?, CAST(? AS INTEGER))
            ON CONFLICT(server, thread) DO UPDATE SET pinned = excluded.pinned
            """, [server.uuidString, thread, pinned ? "1" : "0"], finish)
    }

    func remove(server: UUID) throws {
        try run("DELETE FROM local_threads WHERE server = ?", [server.uuidString], finish)
    }

    private func finish(_ statement: OpaquePointer) throws {
        guard sqlite3_step(statement) == SQLITE_DONE else { throw StoreError.unavailable }
    }

    private func run<T>(_ sql: String, _ values: [String], _ body: (OpaquePointer) throws -> T) throws -> T {
        let database = try open()
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw StoreError.unavailable
        }
        defer { sqlite3_finalize(statement) }
        for (index, value) in values.enumerated() {
            let code = value.withCString { sqlite3_bind_text(statement, Int32(index + 1), $0, -1, transient) }
            guard code == SQLITE_OK else { throw StoreError.unavailable }
        }
        return try body(statement)
    }

    private func open() throws -> OpaquePointer {
        if let handle { return handle }
        let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                               appropriateFor: nil, create: true)
        let directory = base.appendingPathComponent("CodexMobile", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        var path = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try path.setResourceValues(values)
        let file = directory.appendingPathComponent("workspace.sqlite")
        var opened: OpaquePointer?
        let status = sqlite3_open_v2(file.path, &opened, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil)
        guard status == SQLITE_OK, let opened else {
            if let opened { sqlite3_close(opened) }
            throw StoreError.unavailable
        }
        let result = sqlite3_exec(opened, """
            PRAGMA journal_mode = DELETE;
            PRAGMA secure_delete = ON;
            CREATE TABLE IF NOT EXISTS local_threads (
                server TEXT NOT NULL,
                thread TEXT NOT NULL,
                draft TEXT NOT NULL DEFAULT '',
                pinned INTEGER NOT NULL DEFAULT 0,
                PRIMARY KEY (server, thread)
            );
            """, nil, nil, nil)
        guard result == SQLITE_OK else {
            sqlite3_close(opened)
            throw StoreError.unavailable
        }
        handle = opened
        return opened
    }

    enum StoreError: LocalizedError {
        case unavailable
        var errorDescription: String? { "The local drafts and pins database is unavailable." }
    }
}
