import Foundation
import XCTest
import CodexProtocol

final class WebLaunchTests: XCTestCase {
    func testSetupOnlyRestoresAConfirmedHTTPSOrigin() throws {
        let server = try XCTUnwrap(WebLaunchOrigin.parse("  EXAMPLE.org:443/  "))
        XCTAssertEqual(server.absoluteString, "https://example.org/")
        XCTAssertEqual(WebLaunchOrigin.parse("https://example.org:8443")?.port, 8443)
        XCTAssertEqual(WebLaunchOrigin.link(URL(string: "codexmobile://connect?origin=https%3A%2F%2Fexample.org")!), server)
        for input in ["https://me:secret@example.org", "http://example.org", "https://example.org:99999", "example.org:0",
                      "//example.org", "https://example.org/other", "file:///tmp", "https://example.org?token=X", "example.org/#x",
                      "https://example.org\\@other.org", "https://example.org%2Etest", "https://example.org/../", "https://example.org:",
                      "https://example.org\n.evil", "https://127.1", "https://0x7f000001", "https://", ""] {
            XCTAssertNil(WebLaunchOrigin.parse(input), input)
        }
        for input in ["https://connect?origin=https://example.org", "codexmobile://other?origin=https://example.org",
                      "codexmobile://connect?origin=https://example.org&token=x", "codexmobile://connect?origin=example.org",
                      "codexmobile://connect?origin=https://example.org%3Ftoken%3DX", "codexmobile://connect?origin=https://example.org#secret",
                      "codexmobile://connect?origin=https://a.example&origin=https://b.example",
                      "codexmobile://connect@other?origin=https://example.org"] {
            XCTAssertNil(WebLaunchOrigin.link(try XCTUnwrap(URL(string: input))), input)
        }
    }

    func testNavigationNeverEscapesIntoOtherSitesSilently() throws {
        let origin = try XCTUnwrap(WebLaunchOrigin.parse("https://example.org"))
        func decision(_ candidate: String, userTap: Bool = false) -> WebLaunchOrigin.Route {
            WebLaunchOrigin.route(URL(string: candidate), origin: origin, userTap: userTap)
        }
        XCTAssertEqual(decision("https://EXAMPLE.ORG:443/?thread=1#b"), .inside)
        XCTAssertEqual(decision("https://a.example.org"), .blocked)
        XCTAssertEqual(decision("https://example.org:8443"), .blocked)
        XCTAssertEqual(decision("https://example.org.evil.org"), .blocked)
        XCTAssertEqual(decision("https://external.example.org", userTap: true), .external)
        XCTAssertEqual(decision("https://x@example.org", userTap: true), .blocked)
        XCTAssertEqual(decision("tel:123", userTap: true), .blocked)
        XCTAssertEqual(decision("http://example.org", userTap: true), .blocked)
        XCTAssertEqual(decision("codexmobile://connect?origin=https://example.org", userTap: true), .blocked)
    }

    func testLegacyStoreSelectionIsLimitedToThisWebsite() throws {
        let origin = try XCTUnwrap(WebLaunchOrigin.parse("https://chat.example.org:8443"))
        XCTAssertTrue(WebLaunchOrigin.owns(record: "example.org", origin: origin))
        XCTAssertTrue(WebLaunchOrigin.owns(record: "chat.example.org", origin: origin))
        XCTAssertFalse(WebLaunchOrigin.owns(record: "other.example.org", origin: origin))
        XCTAssertFalse(WebLaunchOrigin.owns(record: "ample.org", origin: origin))
        XCTAssertFalse(WebLaunchOrigin.owns(record: "org", origin: origin))
    }
}
