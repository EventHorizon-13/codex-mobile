import Foundation
import XCTest
@testable import CodexProtocol

final class ProtocolTests: XCTestCase {
    func testRequestUsesAppServerEnvelope() throws {
        let message = RPCMessage(id: .string("client-1"), method: "thread/read", params: [
            "threadId": .string("thread-1"), "includeTurns": .bool(false)
        ])
        let data = try JSONEncoder().encode(message)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["method"] as? String, "thread/read")
        XCTAssertEqual(object["id"] as? String, "client-1")
        XCTAssertNil(object["jsonrpc"])
        XCTAssertNil(object["result"])
    }

    func testServerRequestKeepsNumericIDAndFailsClosedForUnknownMethods() throws {
        let command = #"{"id":8,"method":"item/commandExecution/requestApproval","params":{"threadId":"th","command":"git status"}}"#
        let message = try JSONDecoder().decode(RPCMessage.self, from: Data(command.utf8))
        let approval = try XCTUnwrap(Approval(message))
        XCTAssertEqual(approval.id, .number(8))
        XCTAssertEqual(approval.reply(allow: true), .object(["decision": .string("accept")]))
        let unknown = RPCMessage(id: .number(9), method: "future/request", params: [:])
        XCTAssertNil(Approval(unknown))
    }

    func testCompletionReplacesStreamWithoutDuplicatingText() {
        var transcript = Transcript()
        transcript.append("hello", to: "item-1", kind: "agentMessage")
        transcript.append(" world", to: "item-1", kind: "agentMessage")
        transcript.upsert(.object(["id": .string("item-1"), "type": .string("agentMessage"),
                                   "text": .string("hello world")]))
        XCTAssertEqual(transcript.items.map(\.text), ["hello world"])
    }

    func testEndpointRejectsCredentialsAndInsecureRemoteURLs() {
        XCTAssertNotNil(ServerEndpoint.url("wss://example.test:443/codex"))
        XCTAssertNotNil(ServerEndpoint.url("ws://127.0.0.1:4500"))
        XCTAssertNil(ServerEndpoint.url("ws://example.test/codex"))
        XCTAssertNil(ServerEndpoint.url("wss://example.test/codex?token=abc"))
        XCTAssertNil(ServerEndpoint.url("wss://name:secret@example.test"))
    }
}

extension ProtocolTests {
    func testGatewaySocketFramingKeepsArgumentsAndAckID() throws {
        let command = try WebSocketPacket.event("thread:list", ["limit": .number(35)], ack: 7)
        XCTAssertTrue(command.hasPrefix("427["))
        XCTAssertEqual(try WebSocketPacket.parse(#"437[{"ok":true,"threads":[]}]"#),
                       .ack(7, .object(["ok": .bool(true), "threads": .array([])])))
        XCTAssertEqual(try WebSocketPacket.parse("2"), .ping(""))
        XCTAssertEqual(try WebSocketPacket.parse(#"42["agent:event",{"type":"init"}]"#),
                       .event("agent:event", .object(["type": .string("init")])))
    }

    func testFullLongRepliesAndToolOutputRemainAvailable() {
        let long = String(repeating: "会话正文\n", count: 20_000)
        var transcript = Transcript()
        transcript.append(long, to: "long", kind: "agentMessage")
        transcript.append("finished", to: "long", kind: "agentMessage")
        transcript.upsert(.object(["id": .string("command"), "type": .string("commandExecution"),
                                   "aggregatedOutput": .string(long)]))
        XCTAssertEqual(transcript.items.first?.text, long + "finished")
        XCTAssertEqual(transcript.items.last?.details, long)
    }

    func testGatewayHistoryKeepsOrderAndStableIDs() {
        let older: JSONValue = .object(["id": .string("old")])
        let newer: JSONValue = .object(["id": .string("new")])
        let result: JSONValue = .object(["thread": .object(["turns": .array([older, newer])]),
                                         "nextCursor": .string("opaque")])
        XCTAssertEqual(WebGatewayHistory.paginatedTurns(result)["data"].array, [newer, older])
        XCTAssertEqual(WebGatewayHistory.paginatedTurns(result)["nextCursor"].string, "opaque")
    }
}

extension ProtocolTests {
    func testMarkdownShowsFencesHeadingsAndTables() {
        let source = """
        ## Result

        | Step | Status |
        | --- | --- |
        | Build | Passed |

        ~~~swift
        print("OK")
        ~~~

        Final paragraph.
        """
        XCTAssertEqual(ConversationMarkdown.blocks(source), [
            .heading(2, "Result"), .table([["Step", "Status"], ["Build", "Passed"]]),
            .code("swift", "print(\"OK\")"), .paragraph("Final paragraph.")
        ])
    }
}


extension ProtocolTests {
    func testSourceHighlightPreservesUnicodeAndDoesNotColorKeywordsInsideStrings() {
        let source = "struct SessionSummary { let 名称 = \"return\" // comment\n42"
        let tokens = SourcePresentation.tokens(source, language: "swift")
        XCTAssertEqual(tokens.map(\.text).joined(), source)
        XCTAssertTrue(tokens.contains(.init("let", .keyword)))
        XCTAssertTrue(tokens.contains(.init("\"return\"", .string)))
        XCTAssertTrue(tokens.contains(.init("// comment", .comment)))
        XCTAssertTrue(tokens.contains(.init("42", .number)))
        XCTAssertTrue(tokens.contains(.init("SessionSummary", .type)))
        XCTAssertEqual(SourcePresentation.tokens(source, language: "unknown"), [.init(source, .plain)])
    }

    func testTerminalColorsResetAndStripControlStrings() {
        let source = "plain\u{1B}[31;1mred\u{1B}[0mnormal\u{1B}]8;;https://example.test\u{07}link\u{1B}]8;;\u{07}"
        let spans = TerminalPresentation.spans(source)
        XCTAssertEqual(spans.map(\.text).joined(), "plainrednormallink")
        XCTAssertEqual(spans[1], .init("red", foreground: 1, bold: true))
        XCTAssertNil(spans[2].foreground)
        XCTAssertFalse(spans[2].bold)
    }

    func testSplitDiffKeepsHeadersAndPairsChanges() {
        let patch = "--- a/file\n+++ b/file\n@@ -1,2 +1,3 @@\n same\n-old\n+new\n+extra"
        XCTAssertEqual(SplitDiff.rows(patch), [
            .metadata("--- a/file"), .metadata("+++ b/file"), .metadata("@@ -1,2 +1,3 @@"),
            .lines(old: "same", new: "same", changed: false),
            .lines(old: "old", new: "new", changed: true),
            .lines(old: nil, new: "extra", changed: true)
        ])
    }
}


extension ProtocolTests {
    func testDisplayMathAndInlineMathRespectCodeAndStreaming() {
        XCTAssertEqual(ConversationMarkdown.blocks("$$\nx^2\n$$"), [.code("latex", "x^2")])
        XCTAssertEqual(ConversationMarkdown.blocks("\\[a+b\\]"), [.code("latex", "a+b")])
        XCTAssertEqual(ConversationMarkdown.blocks("$$\nunfinished"), [.paragraph("$$\nunfinished")])
        XCTAssertEqual(ConversationMarkdown.inlineMath("Cost $10, but \\(x^2\\) and $a+b$."), ["x^2", "a+b"])
    }
}
