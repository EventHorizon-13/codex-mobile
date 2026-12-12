import Foundation
import XCTest
import CodexProtocol
@testable import WorkspaceStorage

@MainActor
final class WorkspaceStorageTests: XCTestCase {
    func testVisualStorageIsIsolatedAndNeverCreatesFiles() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let server = UUID()
        let thread = try XCTUnwrap(ThreadSummary(.object(["id": .string("test-web-thread")])))
        let store = LocalWorkspaceStore(directory: directory, inMemory: true)
        let cache = HistoryCache(directory: directory, inMemory: true)
        try store.saveDraft("temporary", server: server, thread: thread.id)
        XCTAssertEqual(try store.draft(server: server, thread: thread.id), "temporary")
        let other = LocalWorkspaceStore(directory: directory, inMemory: true)
        XCTAssertEqual(try other.draft(server: server, thread: thread.id), "")
        var transcript = Transcript()
        transcript.upsert(.object(["id": .string("answer"), "type": .string("agentMessage"), "text": .string("temporary")]))
        try await cache.index(transcript.items, thread: thread, server: server, limit: 1_000_000)
        let hits = try await cache.search("temporary", server: server, offset: 0)
        XCTAssertEqual(hits.count, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
    }

    func testOutboxDoesNotReplayUncertainRequestsOrMixProfiles() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let a = UUID(), b = UUID(), thread = "same-id"
        let first = QueuedMessage(text: "排队 A", model: "A", effort: "high")
        let second = QueuedMessage(text: "排队 B", model: nil, effort: nil)
        let store = LocalWorkspaceStore(directory: directory)
        try store.saveDraft(first.text, server: a, thread: thread)
        try store.enqueue(first, server: a, thread: thread)
        try store.enqueue(second, server: a, thread: thread)
        XCTAssertEqual(try store.draft(server: a, thread: thread), "")
        XCTAssertTrue(try store.queue(server: b, thread: thread).isEmpty)
        XCTAssertThrowsError(try store.claim(second.id, server: a, thread: thread))
        try store.claim(first.id, server: a, thread: thread)
        let reopened = LocalWorkspaceStore(directory: directory)
        let read = try reopened.queue(server: a, thread: thread)
        XCTAssertEqual(read.map(\.id), [first.id, second.id])
        XCTAssertTrue(read[0].uncertain)
        XCTAssertEqual(read[0].effort, "high")
        XCTAssertThrowsError(try reopened.claim(first.id, server: a, thread: thread))
        try reopened.removeQueued(first.id, server: b, thread: thread)
        XCTAssertEqual(try reopened.queue(server: a, thread: thread).count, 2)
        try reopened.removeQueued(first.id, server: a, thread: thread)
        try reopened.claim(second.id, server: a, thread: thread)
        try reopened.saveSetting("custom", key: "model", server: a, thread: thread)
        let other: String? = try store.setting(key: "model", server: b, thread: thread)
        XCTAssertNil(other)
        try store.remove(server: a)
        XCTAssertTrue(try reopened.queue(server: a, thread: thread).isEmpty)
        let removed: String? = try store.setting(key: "model", server: a, thread: thread)
        XCTAssertNil(removed)
    }

    func testSearchPaginationAndLRUProtectDrafts() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = HistoryCache(directory: directory), store = LocalWorkspaceStore(directory: directory)
        let a = UUID(), b = UUID()
        let thread = try XCTUnwrap(ThreadSummary(.object(["id": .string("same"), "name": .string("title")])))
        var transcript = Transcript()
        for i in 0...30 {
            transcript.upsert(.object(["id": .string(String(i)), "type": .string("agentMessage"),
                                       "text": .string("历史 ABC_% \(i)")]))
        }
        try store.saveDraft("保留", server: a, thread: thread.id)
        try await cache.index(transcript.items, thread: thread, server: a, limit: 10_000_000)
        let hits = try await cache.search("历史 abc_%", server: a, offset: 0)
        let next = try await cache.search("历史 abc_%", server: a, offset: 30)
        let other = try await cache.search("历史", server: b, offset: 0)
        XCTAssertEqual(hits.count, 30)
        XCTAssertEqual(next.count, 1)
        XCTAssertTrue(other.isEmpty)
        let hidden = try await cache.search("历史", server: a, offset: 0, excluding: [thread.id])
        XCTAssertTrue(hidden.isEmpty)
        var large = Transcript()
        for index in 0..<150 {
            large.upsert(.object(["id": .string("cold-\(index)"), "type": .string("agentMessage"),
                                  "text": .string("cold \(index) " + String(repeating: "x", count: 4000))]))
        }
        try await cache.index(large.items, thread: thread, server: a, limit: 10_000_000)
        _ = try await cache.search("历史", server: a, offset: 0)
        try await cache.trim(to: 370_000)
        let hot = try await cache.search("历史", server: a, offset: 0)
        let cold = try await cache.search("cold 0 ", server: a, offset: 0)
        XCTAssertFalse(hot.isEmpty)
        XCTAssertTrue(cold.isEmpty)
        try await cache.trim(to: 0)
        let empty = try await cache.search("历史", server: a, offset: 0)
        XCTAssertTrue(empty.isEmpty)
        XCTAssertEqual(try store.draft(server: a, thread: thread.id), "保留")
    }

    func testRenderedExportsDoNotIncludeRawParametersOrBearerTokens() async throws {
        var transcript = Transcript()
        transcript.upsert(.object(["id": .string("id"), "type": .string("agentMessage"),
            "text": .string("你好\\nAuthorization: Bearer example-not-a-real-key"),
            "unrelatedPrivateField": .string("excluded")]))
        for json in [true, false] {
            let file = try HistoryExport.write(transcript.items, title: "测试", json: json)
            defer { try? FileManager.default.removeItem(at: file) }
            let text = try String(contentsOf: file, encoding: .utf8)
            XCTAssertTrue(text.contains("你好"))
            XCTAssertTrue(text.contains("[REDACTED]"))
            XCTAssertFalse(text.contains("example-not-a-real-key"))
            XCTAssertFalse(text.contains("excluded"))
            if json { XCTAssertNoThrow(try JSONSerialization.jsonObject(with: Data(text.utf8))) }
        }
    }

    func testResumableAuthorizedScanIncludesUnreadCLIAndArchivedThreads() async throws {
        let server = UUID()
        var checkpoint = HistorySweep()
        XCTAssertEqual(checkpoint.request.method, "thread/list")
        XCTAssertEqual(checkpoint.request.params["archived"], .bool(false))
        XCTAssertTrue(checkpoint.request.params["sourceKinds"]?.array.contains(.string("cli")) == true)
        try checkpoint.acceptList(.object(["data": .array([
            .object(["id": .string("hidden")]), .object(["id": .string("unopened")])
        ])]), server: server, hidden: ["hidden"])
        XCTAssertEqual(checkpoint.request.method, "thread/turns/list")
        XCTAssertEqual(checkpoint.request.params["threadId"], .string("unopened"))
        XCTAssertEqual(checkpoint.waiting.first?.owner, server)
        try checkpoint.acceptTurnPage(next: "page-2")
        let resumed = try JSONDecoder().decode(HistorySweep.self, from: JSONEncoder().encode(checkpoint))
        XCTAssertEqual(resumed.request.params["cursor"], .string("page-2"))
        XCTAssertThrowsError(try checkpoint.acceptTurnPage(next: "page-2"))
        try checkpoint.acceptTurnPage(next: nil)
        XCTAssertEqual(checkpoint.request.params["archived"], .bool(true))
        try checkpoint.acceptList(.object(["data": .array([])]), server: server, hidden: [])
        XCTAssertTrue(checkpoint.done)
        XCTAssertEqual(checkpoint.visited, 1)
        var bad = HistorySweep()
        XCTAssertThrowsError(try bad.acceptList(.object([:]), server: server, hidden: []))
    }

    func testQueuePreservesAttachmentsAndSkillWithoutDuplicateDraft() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let server = UUID(), store = LocalWorkspaceStore(directory: directory)
        let skill = JSONValue.object(["type": .string("skill"), "name": .string("review")])
        let payload = QueuedMessage(text: "", model: "local", effort: nil, image: Data([1, 2, 3]), skill: skill)
        try store.saveSetting("stored draft", key: "extras", server: server, thread: "one")
        try store.enqueue(payload, server: server, thread: "one")
        let extras: String? = try store.setting(key: "extras", server: server, thread: "one")
        XCTAssertNil(extras)
        let restored = try XCTUnwrap(try LocalWorkspaceStore(directory: directory).queue(server: server, thread: "one").first)
        XCTAssertEqual(restored, payload)
        XCTAssertEqual(restored.nativeInput.first?["url"], .string("data:image/jpeg;base64,AQID"))
        XCTAssertEqual(restored.nativeInput.last, skill)
        let web = restored.webPayload(instance: "a", thread: "one")
        XCTAssertEqual(web["attachments"]?.array.first?["data"], .string("AQID"))
        XCTAssertEqual(web["parts"]?.array.last, skill)
        XCTAssertEqual(web["clientRequestId"], .string(payload.id.uuidString))
        let tooBig = QueuedMessage(text: "", model: nil, effort: nil, image: Data(count: 2_000_001))
        XCTAssertThrowsError(try store.enqueue(tooBig, server: server, thread: "one"))
    }
}

@MainActor
final class AttachmentRoutingTests: XCTestCase {
    func testDocumentSurvivesQueueAndRetainsItsWebIdentity() async throws {
        let file = AttachedFile(name: "预算表.xlsx", mimeType: "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet", data: Data([0x50, 0x4b, 0, 1]))
        let draft = QueuedMessage(text: "Review", model: nil, effort: nil, document: file)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let server = UUID()
        let store = LocalWorkspaceStore(directory: dir)
        try store.enqueue(draft, server: server, thread: "test")
        let restored = try XCTUnwrap(try store.queue(server: server, thread: "test").first)
        XCTAssertEqual(restored.attachmentName, file.name)
        let web = restored.webPayload(instance: "A", thread: "test")
        let item = try XCTUnwrap(web["attachments"]?.array.first)
        XCTAssertEqual(item["name"].string, file.name)
        XCTAssertEqual(item["mimeType"].string, file.mimeType)
        XCTAssertEqual(item["data"].string, file.data.base64EncodedString())
        XCTAssertThrowsError(try restored.checkedNativeInput())
        let input = try restored.checkedNativeInput(uploadedPath: "/root/.codex-mobile-attachments/42.xlsx")
        XCTAssertTrue(input.contains { $0["text"].string?.contains("42.xlsx") == true })
        XCTAssertFalse(input.contains { $0["type"].string == "image" })
    }

    func testTextFallbackAndLimits() async throws {
        let text = AttachedFile(name: "notes.txt", mimeType: "text/plain", data: Data("测试".utf8))
        let msg = QueuedMessage(text: "", model: nil, effort: nil, document: text)
        XCTAssertTrue(try msg.checkedNativeInput().first?["text"].string?.contains("测试") == true)
        let bad = AttachedFile(name: "../secret", mimeType: "text/plain", data: Data([1, 2]))
        XCTAssertThrowsError(try bad.validate())
        let huge = AttachedFile(name: "huge.bin", mimeType: "application/octet-stream", data: Data(count: AttachedFile.maximum + 1))
        XCTAssertThrowsError(try huge.validate())
    }
}
