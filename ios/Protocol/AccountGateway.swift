import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum AccountRole: String, Decodable, Sendable { case admin, user }
public enum AccountGroup: String, Decodable, CaseIterable, Sendable { case viewer, developer, maintainer }

public struct BridgeAccount: Decodable, Sendable, Equatable {
    public let accountId: String
    public let deviceId: String
    public let username: String
    public let role: AccountRole
    public let group: AccountGroup
    public let workspace: String
    public let expiresAt: Int64

    public func matches(_ capabilities: JSONValue) -> Bool {
        capabilities["accounts"].boolean == true &&
            (capabilities["accountId"] == .null || capabilities["accountId"].string == accountId) &&
            capabilities["username"].string == username &&
            capabilities["role"].string == role.rawValue && capabilities["group"].string == group.rawValue &&
            capabilities["workspaceRoot"].string == workspace
    }
}

public struct AccountDevice: Decodable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public let createdAt: Int64
    public let expiresAt: Int64
    public let current: Bool
}

public struct GatewayUser: Decodable, Sendable, Identifiable {
    public var id: String { username }
    public let username: String
    public let role: AccountRole
    public let group: AccountGroup
    public let enabled: Bool
    public let workspace: String
}

/// The HTTPS identity plane is separate from Codex's JSON-RPC connection.
/// No credential, account name or mutation parameter is placed in a URL.
public struct AccountGateway: Sendable {
    typealias Transport = @Sendable (URLRequest) async throws -> (Int, Data)
    private let transport: Transport
    public let socketURL: URL
    private let root: URL

    public enum Error: LocalizedError, Equatable {
        case address, invalidInput, unauthorized, forbidden, passwordPolicy, deviceLimit, busy, unavailable, invalidResponse, identity
        public var errorDescription: String? {
            switch self {
            case .address: NSLocalizedString("Enter an HTTPS Bridge address without credentials, query or fragment.", comment: "")
            case .invalidInput: NSLocalizedString("Check the username, device name and input fields.", comment: "")
            case .unauthorized: NSLocalizedString("Sign-in failed or this device is no longer authorized.", comment: "")
            case .forbidden: NSLocalizedString("This account does not have permission for that action.", comment: "")
            case .passwordPolicy: NSLocalizedString("The password must contain 12 to 256 UTF-8 bytes.", comment: "")
            case .deviceLimit: NSLocalizedString("The device limit was reached. Revoke another device first.", comment: "")
            case .busy: NSLocalizedString("Too many attempts. Wait before trying again.", comment: "")
            case .unavailable: NSLocalizedString("Account service unavailable. Check the Bridge and TLS connection.", comment: "")
            case .invalidResponse: NSLocalizedString("The Bridge did not confirm this account operation.", comment: "")
            case .identity: NSLocalizedString("The server identity or workspace changed. Sign in again.", comment: "")
            }
        }
    }

    public init(address: String) throws {
        try self.init(address: address, transport: Self.fetch)
    }

    init(address: String, transport: @escaping Transport) throws {
        let clean = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var parts = URLComponents(string: clean), ["https", "wss"].contains(parts.scheme?.lowercased()),
              parts.user == nil, parts.password == nil, parts.host?.isEmpty == false,
              parts.query == nil, parts.fragment == nil, (1...65535).contains(parts.port ?? 443),
              !parts.percentEncodedPath.contains("%") else { throw Error.address }
        var segments = parts.path.split(separator: "/")
        guard segments.allSatisfy({ $0 != "." && $0 != ".." }) else { throw Error.address }
        if segments.last == "codex" { segments.removeLast() }
        let prefix = segments.isEmpty ? "" : "/" + segments.joined(separator: "/")
        parts.scheme = "https"
        parts.path = prefix + "/account/"
        guard let root = parts.url else { throw Error.address }
        parts.scheme = "wss"
        parts.path = prefix + "/codex"
        guard let socketURL = parts.url else { throw Error.address }
        self.root = root
        self.socketURL = socketURL
        self.transport = transport
    }

    public func login(username: String, password: String, deviceName: String) async throws -> (account: BridgeAccount, token: String) {
        let device = deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.validUsername(username), (1...96).contains(device.utf8.count),
              device.rangeOfCharacter(from: .controlCharacters) == nil else { throw Error.invalidInput }
        try Self.checkPassword(password)
        let data = try await post("login", [
            "username": .string(username), "password": .string(password), "deviceName": .string(device)
        ])
        struct Login: Decodable { let token: String }
        let token = try decode(Login.self, data).token
        let identity = try account(data)
        guard Self.isHex(token, count: 64), username == identity.username else { throw Error.identity }
        return (identity, token)
    }

    public func me(token: String) async throws -> BridgeAccount {
        try account(await post("me", token: token))
    }

    public func devices(token: String) async throws -> [AccountDevice] {
        struct Reply: Decodable { let devices: [AccountDevice] }
        let result = try decode(Reply.self, await post("devices", token: token)).devices
        guard Set(result.map(\.id)).count == result.count else { throw Error.invalidResponse }
        return result
    }

    public func users(token: String) async throws -> [GatewayUser] {
        struct Reply: Decodable { let users: [GatewayUser] }
        let result = try decode(Reply.self, await post("users", token: token)).users
        guard Set(result.map(\.username)).count == result.count else { throw Error.invalidResponse }
        return result
    }

    public func revoke(id: String, token: String) async throws {
        guard !id.isEmpty else { throw Error.invalidInput }
        try await mutate("revoke", ["id": .string(id)], token: token)
    }

    public func update(username: String, group: AccountGroup, enabled: Bool, token: String) async throws {
        guard Self.validUsername(username) else { throw Error.invalidInput }
        try await mutate("update", ["username": .string(username), "group": .string(group.rawValue),
                                    "enabled": .bool(enabled)], token: token)
    }

    public func changePassword(current: String, replacement: String, token: String) async throws {
        try Self.checkPassword(current)
        try Self.checkPassword(replacement)
        try await mutate("password", ["password": .string(current), "newPassword": .string(replacement)], token: token)
    }

    private func mutate(_ method: String, _ params: [String: JSONValue], token: String) async throws {
        struct Reply: Decodable { let ok: Bool }
        var body = params
        body["confirmed"] = .bool(true)
        let result = try decode(Reply.self, await post(method, body, token: token))
        guard result.ok else { throw Error.invalidResponse }
    }

    private func account(_ data: Data) throws -> BridgeAccount {
        let result = try decode(BridgeAccount.self, data)
        guard Self.isHex(result.accountId, count: 32), Self.validUsername(result.username),
              !result.deviceId.isEmpty, result.workspace.hasPrefix("/"),
              result.expiresAt > Int64(Date().timeIntervalSince1970) else { throw Error.identity }
        return result
    }

    private static func isHex(_ value: String, count: Int) -> Bool {
        value.utf8.count == count && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    private static func validUsername(_ value: String) -> Bool {
        (1...48).contains(value.utf8.count) && value.utf8.allSatisfy {
            (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95
        }
    }

    private static func checkPassword(_ value: String) throws {
        guard (12...256).contains(value.utf8.count), !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Error.passwordPolicy }
    }

    private func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        guard let body = try? JSONDecoder().decode(type, from: data) else { throw Error.invalidResponse }
        return body
    }

    private func post(_ method: String, _ fields: [String: JSONValue] = [:], token: String? = nil) async throws -> Data {
        var request = URLRequest(url: root.appendingPathComponent(method))
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let token {
            guard Self.isHex(token, count: 64) else { throw Error.unauthorized }
            request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        }
        request.httpBody = try JSONEncoder().encode(fields)
        let (status, data): (Int, Data)
        do { (status, data) = try await transport(request) }
        catch is CancellationError { throw CancellationError() }
        catch { throw Error.unavailable }
        guard (200...299).contains(status) else {
            struct Denial: Decodable { let error: String }
            let code = (try? JSONDecoder().decode(Denial.self, from: data))?.error
            switch code {
            case "unauthorized": throw Error.unauthorized
            case "forbidden": throw Error.forbidden
            case "password_policy": throw Error.passwordPolicy
            case "invalid_request": throw Error.invalidInput
            case "device_limit": throw Error.deviceLimit
            case "busy": throw Error.busy
            default: throw status == 401 ? Error.unauthorized : Error.unavailable
            }
        }
        return data
    }

    private static func fetch(_ request: URLRequest) async throws -> (Int, Data) {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForResource = 30
        let session = URLSession(configuration: config, delegate: RefuseRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let cap = 1_048_576
        #if canImport(FoundationNetworking)
        let (data, response) = try await session.data(for: request)
        #else
        let (stream, response) = try await session.bytes(for: request)
        var data = Data()
        for try await byte in stream {
            guard data.count < cap else { throw Error.invalidResponse }
            data.append(byte)
        }
        #endif
        guard data.count <= cap, let http = response as? HTTPURLResponse,
              http.url == request.url else { throw Error.invalidResponse }
        return (http.statusCode, data)
    }
}

private final class RefuseRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
