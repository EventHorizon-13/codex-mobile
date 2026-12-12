import Foundation
import XCTest
import CodexProtocol
@testable import WorkspaceStorage

final class HostHistoryTests: XCTestCase {
    func testFirstPageIncludesCLIAndAllProvidersWithoutAssumingANewChatDirectory() throws {
        let request = HostHistoryQuery(server: UUID(), directory: nil)
        let params = request.params(limit: 35, cursor: nil)
        XCTAssertEqual(params["modelProviders"], .array([]))
        XCTAssertEqual(params["sourceKinds"], .array([.string("cli"), .string("appServer"), .string("vscode")]))
        XCTAssertNil(params["cwd"])
        XCTAssertNil(params["cursor"])
        XCTAssertNil(params["useStateDbOnly"])
        XCTAssertEqual(params["sortKey"], .string("updated_at"))
        let thread = JSONValue.object(["id": .string("old"), "source": .string("cli"), "cwd": .string("/project"),
                                        "preview": .string("来自命令行")])
        let page = try request.read(.object(["data": .array([thread, thread]), "nextCursor": .string("p2")]), after: nil)
        XCTAssertEqual(page.threads.map(\.title), ["来自命令行"])
        XCTAssertEqual(page.threads.first?.owner, request.server)
        XCTAssertEqual(page.threads.first?.source, "cli")
        XCTAssertEqual(page.next, "p2")
        XCTAssertThrowsError(try request.read(.object(["data": .array([]), "nextCursor": .string("p2")]), after: "p2"))
        XCTAssertThrowsError(try request.read(.object([:]), after: nil))
    }

    func testOnlyAuthorizedThreadCanBeListedReopenedAndIndexed() throws {
        let server = UUID()
        let request = HostHistoryQuery(server: server, directory: "/mine", cliOnly: true)
        let params = request.params(limit: 35, cursor: "page-2")
        XCTAssertEqual(params["cwd"], .string("/mine"))
        XCTAssertEqual(params["sourceKinds"], .array([.string("cli")]))
        XCTAssertEqual(params["cursor"], .string("page-2"))
        let own = JSONValue.object(["id": .string("same"), "source": .string("cli"), "cwd": .string("/mine")])
        let outside = JSONValue.object(["id": .string("same"), "source": .string("cli"), "cwd": .string("/mine-other")])
        let notCLI = JSONValue.object(["id": .string("unknown"), "cwd": .string("/mine")])
        let response = JSONValue.object(["data": .array([outside, own])])
        XCTAssertTrue(try request.read(.object(["data": .array([notCLI])]), after: nil).threads.isEmpty)
        let accepted = try XCTUnwrap(request.read(response, after: nil).threads.first)
        XCTAssertEqual(accepted.directory, "/mine")
        XCTAssertThrowsError(try request.validateRead(outside, expectedID: "same"))
        XCTAssertThrowsError(try request.validateRead(own, expectedID: "wrong"))
        XCTAssertFalse(HostHistoryQuery(server: UUID(), directory: "/mine").contains(accepted))
        var sweep = HistorySweep(workspace: "/mine")
        XCTAssertEqual(sweep.request.params["cwd"], .string("/mine"))
        try sweep.acceptList(response, server: server, hidden: [])
        XCTAssertEqual(sweep.waiting.map(\.directory), ["/mine"])
        XCTAssertNil(sweep.request.params["cwd"])
    }

    func testCacheAppliesScopeBeforePaginating() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = HistoryCache(directory: directory), server = UUID()
        for root in ["/one", "/two"] {
            let thread = try XCTUnwrap(ThreadSummary(.object(["id": .string(root), "cwd": .string(root)]), owner: server))
            var transcript = Transcript()
            transcript.upsert(.object(["id": .string("a"), "type": .string("agentMessage"), "text": .string("needle")]))
            try await cache.index(transcript.items, thread: thread, server: server, limit: 10_000_000)
        }
        let results = try await cache.search("needle", server: server, offset: 0, workspace: "/two")
        XCTAssertEqual(results.map(\.thread.directory), ["/two"])
    }
}
