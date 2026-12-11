import Foundation

public enum WebSocketPacket: Equatable, Sendable {
    case engineOpen, connected, closed, ping(String), rejected(String)
    case ack(Int, JSONValue), event(String, JSONValue), ignored

    public static func parse(_ message: String) throws -> Self {
        guard let opcode = message.first else { return .ignored }
        if opcode == "0" { return .engineOpen }
        if opcode == "1" || message == "41" { return .closed }
        if opcode == "2" { return .ping(String(message.dropFirst())) }
        if message.hasPrefix("40") { return .connected }
        let json = JSONDecoder()
        if message.hasPrefix("44") {
            let error = try json.decode(JSONValue.self, from: Data(message.dropFirst(2).utf8))
            return .rejected(error["message"].string ?? "Gateway authentication failed.")
        }
        if message.hasPrefix("42") {
            let values = try json.decode([JSONValue].self, from: Data(message.dropFirst(2).utf8))
            guard let name = values.first?.string else { return .ignored }
            return .event(name, values.dropFirst().first ?? .null)
        }
        if message.hasPrefix("43") {
            let payload = message.dropFirst(2)
            let digits = payload.prefix(while: { $0.isASCII && $0.isNumber })
            guard let id = Int(digits) else { return .ignored }
            let values = try json.decode([JSONValue].self, from: Data(payload.dropFirst(digits.count).utf8))
            return .ack(id, values.first ?? .null)
        }
        return .ignored
    }

    public static func event(_ name: String, _ payload: [String: JSONValue], ack: Int) throws -> String {
        "42\(ack)" + String(decoding: try JSONEncoder().encode([.string(name), .object(payload)] as [JSONValue]),
                            as: UTF8.self)
    }

    public static func connect(device: String, session: String) throws -> String {
        let data = try JSONEncoder().encode(["deviceToken": device, "sessionToken": session])
        return "40" + String(decoding: data, as: UTF8.self)
    }
}

public enum WebGatewayHistory {
    public static func thread(_ value: JSONValue) -> JSONValue {
        guard case .object(var object) = value else { return value }
        if object["name"]?.string == nil { object["name"] = object["title"] }
        return .object(object)
    }

    public static func paginatedTurns(_ response: JSONValue) -> JSONValue {
        let turns = response["thread"]["turns"].array
        return .object(["data": .array(Array(turns.reversed())), "nextCursor": response["nextCursor"]])
    }

    public static func rootItems(_ response: JSONValue, page: String?) -> [JSONValue] {
        response["messages"].array.enumerated().compactMap { index, message in
            if let item = message["item"].object { return .object(item) }
            let id = "root:\(page ?? "initial"):\(index)"
            if message["role"].string == "user", let text = message["content"].string {
                return .object(["id": .string(id), "type": .string("userMessage"),
                                "content": .array([.object(["type": .string("text"), "text": .string(text)])])])
            }
            if message["role"].string == "assistant", let text = message["content"].string {
                return .object(["id": .string(id), "type": .string("agentMessage"), "text": .string(text)])
            }
            if message["kind"].string == "command" {
                return .object(["id": .string(id), "type": .string("commandExecution"),
                                "command": message["command"], "aggregatedOutput": message["output"]])
            }
            return nil
        }
    }
}
