import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import CodexProtocol

final class AccountGatewayTests: XCTestCase {
    func testRejectsPlaintextAndCredentialBearingAddresses() throws {
        for unsafe in ["http://example.invalid", "ws://127.0.0.1/codex", "https://user:pass@example.invalid",
                       "https://example.invalid?token=test", "https://example.invalid/a%2fb", "https://example.invalid/../b"] {
            XCTAssertThrowsError(try AccountGateway(address: unsafe))
        }
        XCTAssertEqual(try AccountGateway(address: "https://example.invalid:9443/bridge/").socketURL.absoluteString,
                       "wss://example.invalid:9443/bridge/codex")
        XCTAssertEqual(try AccountGateway(address: "wss://example.invalid/codex").socketURL.path, "/codex")
    }

    func testLoginHasNoBearerAndDeviceRevocationRequiresExplicitConfirmation() async throws {
        let token = String(repeating: "a", count: 64)
        let gateway = try AccountGateway(address: "https://example.invalid/lab") { request in
            XCTAssertEqual(request.url?.scheme, "https")
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertNil(request.url?.query)
            let body = try JSONDecoder().decode(JSONValue.self, from: XCTUnwrap(request.httpBody))
            switch request.url?.path {
            case "/lab/account/login":
                XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
                XCTAssertEqual(body["username"].string, "Client")
                XCTAssertEqual(body["deviceName"].string, "Phone")
                XCTAssertEqual(body["password"].string, "fixture-only")
                return (200, Data("""
                {"token":"\(token)","deviceId":"ios","username":"Client","role":"user","group":"developer",
                 "workspace":"/work","accountId":"0123456789abcdef0123456789abcdef","expiresAt":4102444800}
                """.utf8))
            case "/lab/account/revoke":
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer " + token)
                XCTAssertEqual(body["id"].string, "ios")
                XCTAssertEqual(body["confirmed"].boolean, true)
                XCTAssertNil(body["password"].string)
                return (200, Data(#"{"ok":true}"#.utf8))
            default: throw AccountGateway.Error.invalidResponse
            }
        }
        let grant = try await gateway.login(username: "Client", password: "fixture-only", deviceName: " Phone ")
        XCTAssertEqual(grant.account.workspace, "/work")
        XCTAssertEqual(grant.account.role, .user)
        try await gateway.revoke(id: grant.account.deviceId, token: grant.token)
    }

    func testDenialDoesNotLeakResponseOrAcceptUnconfirmedWrites() async throws {
        let token = String(repeating: "b", count: 64)
        let gateway = try AccountGateway(address: "https://example.invalid") { request in
            if request.url?.path == "/account/me" {
                return (401, Data(#"{"error":"unauthorized","message":"private data"}"#.utf8))
            }
            return (200, Data(#"{"ok":false}"#.utf8))
        }
        do {
            _ = try await gateway.me(token: token)
            XCTFail("Expected denial")
        } catch let error as AccountGateway.Error {
            XCTAssertEqual(error, .unauthorized)
            XCTAssertFalse(error.localizedDescription.contains("private data"))
        }
        do {
            try await gateway.revoke(id: "ios", token: token)
            XCTFail("Expected mutation rejection")
        } catch let error as AccountGateway.Error {
            XCTAssertEqual(error, .invalidResponse)
        }
    }

    func testCapabilitiesMustMatchTheAuthenticatedAccountAndWorkspace() throws {
        let current = try JSONDecoder().decode(BridgeAccount.self, from: Data("""
        {"deviceId":"ios","username":"Client","role":"admin","group":"viewer","workspace":"/work",
        "accountId":"0123456789abcdef0123456789abcdef","expiresAt":4102444800}
        """.utf8))
        var caps: [String: JSONValue] = ["accounts": .bool(true), "username": .string("Client"), "role": .string("admin"),
                                         "group": .string("viewer"), "workspaceRoot": .string("/work")]
        XCTAssertTrue(current.matches(.object(caps)))
        caps["workspaceRoot"] = .string("/different")
        XCTAssertFalse(current.matches(.object(caps)))
        caps["workspaceRoot"] = .string("/work")
        caps["accountId"] = .string("new-account")
        XCTAssertFalse(current.matches(.object(caps)))
        XCTAssertFalse(current.matches(.object([:])))
    }
}
