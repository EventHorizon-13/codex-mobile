import Foundation

public enum JSONValue: Codable, Hashable, Sendable {
    case object([String: JSONValue]), array([JSONValue]), string(String)
    case number(Int64), decimal(Double), bool(Bool), null

    public init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        if value.decodeNil() { self = .null }
        else if let result = try? value.decode(Bool.self) { self = .bool(result) }
        else if let result = try? value.decode(Int64.self) { self = .number(result) }
        else if let result = try? value.decode(Double.self) { self = .decimal(result) }
        else if let result = try? value.decode(String.self) { self = .string(result) }
        else if let result = try? value.decode([JSONValue].self) { self = .array(result) }
        else { self = .object(try value.decode([String: JSONValue].self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var value = encoder.singleValueContainer()
        switch self {
        case .object(let result): try value.encode(result)
        case .array(let result): try value.encode(result)
        case .string(let result): try value.encode(result)
        case .number(let result): try value.encode(result)
        case .decimal(let result): try value.encode(result)
        case .bool(let result): try value.encode(result)
        case .null: try value.encodeNil()
        }
    }

    public var string: String? { if case .string(let value) = self { value } else { nil } }
    public var integer: Int64? { if case .number(let value) = self { value } else { nil } }
    public var boolean: Bool? { if case .bool(let value) = self { value } else { nil } }
    public var array: [JSONValue] { if case .array(let value) = self { value } else { [] } }
    public subscript(key: String) -> JSONValue {
        if case .object(let fields) = self { return fields[key] ?? .null }
        return .null
    }
}

public struct RPCMessage: Codable, Sendable {
    public var id: JSONValue?
    public var method: String?
    public var params: [String: JSONValue]?
    public var result: JSONValue?
    public var error: RPCError?

    public init(id: JSONValue? = nil, method: String? = nil, params: [String: JSONValue]? = nil,
                result: JSONValue? = nil, error: RPCError? = nil) {
        self.id = id
        self.method = method
        self.params = params
        self.result = result
        self.error = error
    }
}

public struct RPCError: Codable, LocalizedError, Sendable {
    public let code: Int
    public let message: String
    public var errorDescription: String? { message }

    public init(code: Int, message: String) {
        self.code = code
        self.message = message
    }
}

public enum ServerEndpoint {
    public static func url(_ input: String) -> URL? {
        guard let parts = URLComponents(string: input.trimmingCharacters(in: .whitespacesAndNewlines)),
              let host = parts.host?.lowercased(), !host.isEmpty, parts.user == nil,
              parts.password == nil, parts.query == nil, parts.fragment == nil else { return nil }
        let local = ["127.0.0.1", "::1", "[::1]", "localhost"].contains(host)
        guard parts.scheme?.lowercased() == "wss" ||
                (local && parts.scheme?.lowercased() == "ws") else { return nil }
        return parts.url
    }
}

public struct Approval: Equatable, Identifiable, Sendable {
    public let id: JSONValue
    public let threadID: String
    public let itemID: String?
    public let isFileChange: Bool
    public let hasScope: Bool
    public let title: String
    public let details: String

    public init?(_ message: RPCMessage) {
        guard let identifier = message.id, let params = message.params,
              let thread = params["threadId"]?.string else { return nil }
        let fields: [String]
        let networkHost = params["networkApprovalContext"]?["host"].string
        switch message.method {
        case "item/commandExecution/requestApproval":
            title = networkHost == nil ? "Run Command" : "Allow Command Network Access"
            isFileChange = false
            hasScope = params["command"]?.string?.isEmpty == false || networkHost != nil
            fields = ["command", "cwd", "reason"]
        case "item/fileChange/requestApproval":
            title = "Apply File Changes"
            isFileChange = true
            hasScope = false
            fields = ["grantRoot", "reason"]
        default:
            return nil
        }
        id = identifier
        threadID = thread
        itemID = params["itemId"]?.string
        details = (fields.compactMap { params[$0]?.string } + [networkHost].compactMap { $0 })
            .joined(separator: "\n")
    }

    public func reply(allow: Bool) -> JSONValue {
        .object(["decision": .string(allow ? "accept" : "decline")])
    }
}

public struct TranscriptItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let kind: String
    public var text: String
    public var details: String
}

public struct Transcript: Sendable {
    public private(set) var items: [TranscriptItem] = []
    private var index: [String: Int] = [:]

    public init() {}

    public mutating func upsert(_ item: JSONValue) {
        guard let id = item["id"].string, let kind = item["type"].string else { return }
        let previous = index[id].map { items[$0] }
        let text: String
        let details: String
        switch kind {
        case "userMessage":
            text = item["content"].array.compactMap { part in
                part["text"].string ?? part["name"].string ?? (part["type"].string == "image" ? "[Image]" : nil)
            }.joined(separator: "\n")
            details = ""
        case "reasoning":
            text = item["summary"].array.compactMap(\.string).joined(separator: "\n")
            details = ""
        case "commandExecution":
            text = item["command"].string ?? ""
            details = item["aggregatedOutput"].string ?? previous?.details ?? ""
        case "fileChange":
            text = item["changes"].array.compactMap { $0["path"].string }.joined(separator: "\n")
            details = item["changes"].array.compactMap { $0["diff"].string }.joined(separator: "\n")
        case "mcpToolCall":
            text = [item["server"].string, item["tool"].string].compactMap { $0 }.joined(separator: " / ")
            details = item["status"].string ?? ""
        default:
            text = item["text"].string ?? previous?.text ?? ""
            details = previous?.details ?? ""
        }
        write(TranscriptItem(id: id, kind: kind, text: Self.bounded(text), details: Self.bounded(details)))
    }

    public mutating func append(_ delta: String, to id: String, kind: String) {
        var item = index[id].map { items[$0] } ?? TranscriptItem(id: id, kind: kind, text: "", details: "")
        if kind == "commandExecution" {
            item.details = Self.bounded(item.details + delta)
        } else {
            item.text = Self.bounded(item.text + delta)
        }
        write(item)
    }

    private mutating func write(_ item: TranscriptItem) {
        if let offset = index[item.id] {
            items[offset] = item
        } else {
            index[item.id] = items.count
            items.append(item)
        }
    }

    private static func bounded(_ text: String) -> String {
        let limit = 96_000
        if text.utf8.count <= limit { return text }
        return String(decoding: text.utf8.prefix(limit), as: UTF8.self) + "\n[Truncated]"
    }
}
