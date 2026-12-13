import CodexProtocol
import Foundation
#if DEBUG && targetEnvironment(simulator)
import OSLog
#endif

@MainActor
final class WebGatewayConnection {
    private struct Pending {
        let continuation: CheckedContinuation<JSONValue, any Error>
        let timeout: Task<Void, Never>
    }

    // Never reuse a session cookie across profiles, including two accounts
    // on the same host. Attach only this login's cookie to its own upgrade.
    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        return URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
    }()
    private static func reviewTrace(_ fixture: Bool, _ stage: String, error: (any Error)? = nil) {
        #if DEBUG && targetEnvironment(simulator)
        guard fixture else { return }
        let logger = Logger(subsystem: "com.eventhorizon13.codexmobile.review", category: "gateway")
        if let error {
            let failure = error as NSError
            logger.notice("\(stage, privacy: .public) \(failure.domain, privacy: .public) \(failure.code, privacy: .public)")
        } else {
            logger.notice("\(stage, privacy: .public)")
        }
        #endif
    }

    private var socket: URLSessionWebSocketTask?
    private var reader: Task<Void, Never>?
    private var pending: [Int: Pending] = [:]
    private var sequence = 0
    private var generation = UUID()
    private var isApproved = false
    private var awaitingApproval = false
    var onEvent: ((JSONValue) -> Void)?
    var onDisconnect: ((any Error) -> Void)?
    var onPairing: (() -> Void)?

    func connect(url: URL, profileID: UUID, enrollment: String) async throws -> JSONValue {
        close()
        let requested = generation
        let device = profileID.uuidString
        let fixture = allowsSimulatorGateway(url)
        let saved = fixture ? nil : try? ServerProfiles.token(for: profileID, slot: "web-device")
        let authenticated: JSONValue
        if let saved {
            do {
                authenticated = try await authorize(url, device: device, value: saved, deviceSecret: true)
            } catch let error as RPCError where error.code == 401 {
                authenticated = try await authorize(url, device: device, value: enrollment, deviceSecret: false)
            }
        } else {
            authenticated = try await authorize(url, device: device, value: enrollment, deviceSecret: false)
        }
        guard requested == generation else { throw CancellationError() }
        Self.reviewTrace(fixture, "http-enrolled")
        if !fixture, let secret = authenticated["deviceSecret"].string {
            try ServerProfiles.setToken(secret, for: profileID, slot: "web-device")
        }
        guard var endpoint = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw AppServerConnection.Failure.malformed
        }
        endpoint.scheme = allowsSimulatorGateway(url) ? "ws" : "wss"
        endpoint.path = "/socket.io/"
        endpoint.queryItems = [.init(name: "EIO", value: "4"), .init(name: "transport", value: "websocket")]
        guard let wss = endpoint.url, let host = url.host else { throw AppServerConnection.Failure.malformed }
        var request = URLRequest(url: wss)
        request.setValue("\(url.scheme ?? "https")://\(host)\(url.port.map { ":\($0)" } ?? "")", forHTTPHeaderField: "Origin")
        request.setValue("CodexMobile-iOS/0.2", forHTTPHeaderField: "User-Agent")
        let authPacket: String
        if let cookie = authenticated["sessionCookie"].string {
            Self.reviewTrace(fixture, "http-cookie-present")
            request.setValue("codex_session=" + cookie, forHTTPHeaderField: "Cookie")
            authPacket = "40" + String(decoding: try JSONEncoder().encode(["deviceToken": device]), as: UTF8.self)
        } else if let token = authenticated["sessionToken"].string, !token.isEmpty {
            authPacket = try WebSocketPacket.connect(device: device, session: token)
        } else {
            Self.reviewTrace(fixture, "http-no-session")
            throw AppServerConnection.Failure.malformed
        }
        let socket = session.webSocketTask(with: request)
        socket.maximumMessageSize = 32 * 1024 * 1024
        self.socket = socket
        let result = try await wait(id: 0) { [weak self, socket] in
            guard let self else { return }
            Self.reviewTrace(fixture, "socket-resuming")
            socket.resume()
            self.reader = Task { [weak self, socket] in
                while !Task.isCancelled {
                    do {
                        let frame = try await socket.receive()
                        guard let self, self.socket === socket else { return }
                        guard case .string(let text) = frame else { throw AppServerConnection.Failure.malformed }
                        try await self.receive(try WebSocketPacket.parse(text), auth: authPacket, socket: socket)
                    } catch {
                        guard let self, self.socket === socket else { return }
                        Self.reviewTrace(fixture, "socket-read-failure", error: error)
                        self.resolve(0, .failure(error))
                        self.disconnect(error)
                        return
                    }
                }
            }
        }
        if !fixture, authenticated["deviceSecret"].string == nil, saved == nil {
            // A newly approved device can now obtain its long-lived Keychain credential.
            Task {
                guard let confirmed = try? await authorize(url, device: device, value: enrollment, deviceSecret: false),
                      generation == requested, let secret = confirmed["deviceSecret"].string else { return }
                try? ServerProfiles.setToken(secret, for: profileID, slot: "web-device")
            }
        }
        return result
    }

    func event(_ name: String, _ parameters: [String: JSONValue] = [:]) async throws -> JSONValue {
        guard let socket, isApproved else { throw AppServerConnection.Failure.disconnected }
        guard pending.count < 32 else { throw AppServerConnection.Failure.busy }
        sequence += 1
        let id = sequence
        let message = try WebSocketPacket.event(name, parameters, ack: id)
        let result = try await wait(id: id) {
            guard self.socket === socket else { throw AppServerConnection.Failure.disconnected }
            try await socket.send(.string(message))
        }
        if result["ok"].boolean == false {
            throw RPCError(code: -32000, message: result["error"].string ?? result["errorCode"].string ?? "Gateway request failed.")
        }
        return result
    }

    func close() {
        generation = UUID()
        reader?.cancel()
        reader = nil
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        isApproved = false
        awaitingApproval = false
        for id in Array(pending.keys) { resolve(id, .failure(AppServerConnection.Failure.disconnected)) }
    }

    private func authorize(_ url: URL, device: String, value: String, deviceSecret: Bool) async throws -> JSONValue {
        guard let base = URL(string: "/auth/session", relativeTo: url)?.absoluteURL else {
            throw AppServerConnection.Failure.malformed
        }
        var request = URLRequest(url: base)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue(device, forHTTPHeaderField: "X-Device-Token")
        request.setValue(value, forHTTPHeaderField: deviceSecret ? "X-Device-Secret" : "X-Auth-Token")
        let (data, response) = try await session.data(for: request)
        guard let status = (response as? HTTPURLResponse)?.statusCode, status == 201 else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            let message = code == 401 ? "Codex Mobile Web rejected the enrollment token." :
                "Codex Mobile Web could not establish a device session (HTTP \(code))."
            throw RPCError(code: code, message: message)
        }
        guard var result = try JSONDecoder().decode(JSONValue.self, from: data).object else {
            throw AppServerConnection.Failure.malformed
        }
        result.removeValue(forKey: "sessionCookie")
        if let cookieHeader = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Set-Cookie"),
           let sessionCookie = HTTPCookie.cookies(withResponseHeaderFields: ["Set-Cookie": cookieHeader], for: base)
                .first(where: { $0.name == "codex_session" }),
           !sessionCookie.value.isEmpty,
           sessionCookie.value.utf8.allSatisfy({ $0 > 32 && $0 < 127 && $0 != 59 && $0 != 44 }) {
            result["sessionCookie"] = .string(sessionCookie.value)
        }
        return .object(result)
    }

    private func wait(id: Int, start: @escaping () async throws -> Void) async throws -> JSONValue {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                let timeout = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(id == 0 ? 45 : 30)) } catch { return }
                    guard let self else { return }
                    let error: any Error = id == 0 && self.awaitingApproval
                        ? RPCError(code: -1, message: "Approve this device in Codex Mobile Web, then reconnect.")
                        : AppServerConnection.Failure.timedOut
                    self.resolve(id, .failure(error))
                }
                pending[id] = Pending(continuation: continuation, timeout: timeout)
                Task {
                    do { try await start() } catch { resolve(id, .failure(error)) }
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.resolve(id, .failure(CancellationError())) }
        }
    }

    private func receive(_ packet: WebSocketPacket, auth: String, socket: URLSessionWebSocketTask) async throws {
        switch packet {
        case .engineOpen:
            try await socket.send(.string(auth))
        case .ping(let data):
            try await socket.send(.string("3" + data))
        case .closed:
            throw AppServerConnection.Failure.disconnected
        case .rejected(let message):
            throw RPCError(code: 401, message: message)
        case .ack(let id, let result):
            resolve(id, .success(result))
        case .event("agent:event", let envelope):
            let type = envelope["type"].string
            if type == "init", !isApproved {
                isApproved = true
                resolve(0, .success(envelope["payload"]))
            }
            if type == "device_status" {
                switch envelope["payload"]["status"].string {
                case "pending": awaitingApproval = true; onPairing?()
                case "denied": throw RPCError(code: 403, message: "Web device approval was denied.")
                default: break
                }
            }
            onEvent?(envelope)
        default:
            break
        }
    }

    private func resolve(_ id: Int, _ result: Result<JSONValue, any Error>) {
        guard let request = pending.removeValue(forKey: id) else { return }
        request.timeout.cancel()
        request.continuation.resume(with: result)
    }

    private func disconnect(_ error: any Error) {
        close()
        onDisconnect?(error)
    }
}
