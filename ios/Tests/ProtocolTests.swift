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
