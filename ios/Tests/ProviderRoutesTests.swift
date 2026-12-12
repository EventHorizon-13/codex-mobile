import Foundation
import XCTest
@testable import CodexProtocol

final class ProviderRoutesTests: XCTestCase {
    private let first = ModelRoute(model: "shared", provider: "openai")
    private let second = ModelRoute(model: "shared", provider: "opencode-go")
    private let routes = ProviderRoutes(advertisement: .object([
        "defaultProviderId": .string("openai"), "data": .array([
            .object(["id": .string("openai")]), .object(["id": .string("opencode-go")])
        ])
    ]))

    func testPersistedChoiceKeepsBothCatalogRoutesAndStartsOnChosenProvider() throws {
        let row: JSONValue = .object(["model": .string("shared")])
        let entries = try [first, second].map { try routes.qualify(row, for: $0.provider) }
        XCTAssertEqual(ProviderRoutes.merging(entries, entries).compactMap(ModelRoute.init), [first, second])
        let choice = try JSONDecoder().decode(ModelRoute.self, from: JSONEncoder().encode(second))
        XCTAssertEqual(try routes.start(choice), ["modelProvider": .string("opencode-go"), "model": .string("shared")])
        let answer: JSONValue = .object(["modelProvider": .string("opencode-go"), "model": .string("shared"),
                                         "thread": .object(["modelProvider": .string("opencode-go")])])
        XCTAssertEqual(try ProviderRoutes.confirm(answer, expected: second.provider, model: second.model), "opencode-go")
        XCTAssertThrowsError(try ProviderRoutes.confirm(answer, expected: first.provider))
        XCTAssertThrowsError(try ProviderRoutes.confirm(answer, expected: second.provider, model: "wrong"))
        XCTAssertThrowsError(try ProviderRoutes.confirm(.null, expected: first.provider))
    }

    func testRefusesUnsupportedAndCrossProviderResume() throws {
        XCTAssertThrowsError(try ProviderRoutes(advertisement: nil).start(second))
        XCTAssertThrowsError(try routes.validate(second, threadProvider: "openai", existing: true))
        XCTAssertThrowsError(try routes.validate(second, threadProvider: nil, existing: true))
        XCTAssertNoThrow(try routes.validate(second, threadProvider: "opencode-go", existing: true))
        XCTAssertThrowsError(try routes.start(ModelRoute(model: "shared", provider: nil)))
        let adapter = ProviderRoutes(chatModels: ["test"])
        XCTAssertThrowsError(try adapter.start(second))
        XCTAssertThrowsError(try adapter.start(ModelRoute(model: "unknown", provider: "mobile_chat")))
        let target = try adapter.start(ModelRoute(model: "test", provider: "mobile_chat"))
        XCTAssertEqual(target["modelProvider"], .string("mobile_chat"))
    }
}
