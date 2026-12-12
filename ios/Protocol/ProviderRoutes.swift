import Foundation

/// A model ID alone is not a delivery address. Never derive the provider from
/// a display name, URL, vendor prefix, or the server's first matching model.
public struct ModelRoute: Hashable, Codable, Sendable {
    public let model: String
    public let provider: String?

    public init(model: String, provider: String?) {
        self.model = model
        self.provider = provider
    }

    public init?(_ row: JSONValue) {
        guard let id = row["model"].string, !id.isEmpty else { return nil }
        self.init(model: id, provider: row["modelProvider"].string ?? row["provider"].string)
    }
}

public enum ProviderRouteError: String, LocalizedError, Sendable {
    case unsupported = "This server cannot select that provider. Choose a supported route or Server Default."
    case differentThread = "This conversation belongs to another provider. Start a new conversation to switch."
    case unconfirmed = "The host did not confirm the selected provider. Nothing was sent to the model."
    case pickAgain = "Select this model again with its provider before sending."
    case invalidCatalog = "The model catalog did not match the requested provider."

    public var errorDescription: String? { NSLocalizedString(rawValue, comment: "Provider route error") }
}

public struct ProviderRoutes: Equatable, Sendable {
    public let ids: [String]
    public let primary: String?
    public let chatModels: [String]?

    /// Only keep IDs. Provider settings, authentication and URLs don't belong
    /// in the conversation catalog or the persisted model preference.
    public init(advertisement: JSONValue?) {
        let advertised = advertisement?["data"].array.compactMap { $0["id"].string } ?? []
        let unique = Set(advertised.filter { !$0.isEmpty && $0.utf8.count <= 256 })
        let first = advertisement?["defaultProviderId"].string.flatMap { unique.contains($0) ? $0 : nil }
        self.primary = first
        self.ids = (first.map { [$0] } ?? []) + unique.filter { $0 != first }.sorted()
        self.chatModels = nil
    }

    /// A host running the Chat Completions adapter pins a single provider
    /// via Codex CLI overrides. Its operator allowlist is authoritative.
    public init(chatModels: [String]) {
        self.ids = ["mobile_chat"]
        self.primary = "mobile_chat"
        self.chatModels = chatModels
    }

    public func qualify(_ entry: JSONValue, for provider: String?) throws -> JSONValue {
        guard var row = entry.object, let original = ModelRoute(entry) else { throw ProviderRouteError.invalidCatalog }
        if let provider {
            guard ids.contains(provider), original.provider == nil || original.provider == provider else {
                throw ProviderRouteError.invalidCatalog
            }
            row["modelProvider"] = .string(provider)
        }
        return .object(row)
    }

    public static func merging(_ existing: [JSONValue], _ additional: [JSONValue]) -> [JSONValue] {
        var positions: [ModelRoute: Int] = [:]
        var result = [JSONValue]()
        for entry in existing + additional {
            guard let key = ModelRoute(entry) else { continue }
            if let index = positions[key] { result[index] = entry }
            else { positions[key] = result.count; result.append(entry) }
        }
        return result
    }

    public func validate(_ route: ModelRoute?, threadProvider: String?, existing: Bool) throws {
        if existing, chatModels != nil, threadProvider != primary { throw ProviderRouteError.differentThread }
        guard let route else { return }
        guard let provider = route.provider else {
            // Pre-routing persistence contained only a model string. Don't
            // guess its owner after a migration to a multi-provider server.
            if !ids.isEmpty { throw ProviderRouteError.pickAgain }
            return
        }
        if existing, provider != threadProvider { throw ProviderRouteError.differentThread }
        guard ids.contains(provider), chatModels?.contains(route.model) != false else {
            throw ProviderRouteError.unsupported
        }
    }

    /// modelProvider is a thread/start parameter, NEVER a turn/start option.
    public func start(_ route: ModelRoute?) throws -> [String: JSONValue] {
        try validate(route, threadProvider: nil, existing: false)
        guard let route else { return [:] }
        var fields: [String: JSONValue] = ["model": .string(route.model)]
        if let provider = route.provider { fields["modelProvider"] = .string(provider) }
        return fields
    }

    /// Must run before uploading any attachments or transmitting user input.
    @discardableResult
    public static func confirm(_ response: JSONValue, expected: String?, model: String? = nil) throws -> String? {
        if let model {
            let name = response["model"].string
            let nested = response["thread"]["model"].string
            guard (name ?? nested) == model, nested == nil || nested == model else {
                throw ProviderRouteError.unconfirmed
            }
        }
        let outer = response["modelProvider"].string
        let inner = response["thread"]["modelProvider"].string
        if let outer, let inner, outer != inner { throw ProviderRouteError.unconfirmed }
        if let expected, (outer ?? inner) != expected { throw ProviderRouteError.unconfirmed }
        return outer ?? inner
    }
}
