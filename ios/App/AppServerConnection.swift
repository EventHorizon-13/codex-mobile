import CodexProtocol
import Foundation

@MainActor
final class AppServerConnection {
    enum Failure: LocalizedError {
        case disconnected, timedOut, busy, malformed

        var errorDescription: String? {
            switch self {
            case .disconnected: "The server connection closed."
            case .timedOut: "The server did not reply. Check the conversation before retrying."
            case .busy: "Too many requests are in progress."
            case .malformed: "The server returned an invalid response."
            }
        }
    }

    private struct Pending {
        let continuation: CheckedContinuation<JSONValue, any Error>
        let timeout: Task<Void, Never>
    }

    private let session = URLSession(configuration: .ephemeral, delegate: NoRedirects(), delegateQueue: nil)
    private var socket: URLSessionWebSocketTask?
    private var reader: Task<Void, Never>?
    private var pending: [JSONValue: Pending] = [:]
    var onMessage: ((RPCMessage) -> Void)?
    var onDisconnect: ((any Error) -> Void)?

    func connect(url: URL, token: String) async throws -> JSONValue {
        close()
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let socket = session.webSocketTask(with: request)
        socket.maximumMessageSize = 8 * 1024 * 1024
        self.socket = socket
        socket.resume()
        reader = Task { [weak self, socket] in
            while !Task.isCancelled {
                do {
                    let frame = try await socket.receive()
                    guard let self, self.socket === socket else { return }
                    try self.receive(frame)
                } catch {
                    guard let self, self.socket === socket else { return }
                    self.close()
                    self.onDisconnect?(error)
                    return
                }
            }
        }
        let info = try await call("initialize", [
            "clientInfo": .object(["name": .string("codex_mobile_ios"), "title": .string("Codex Mobile"),
                                  "version": .string(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown")])
        ])
        try await send(RPCMessage(method: "initialized", params: [:]), on: socket)
        return info
    }

    func call(_ method: String, _ params: [String: JSONValue] = [:]) async throws -> JSONValue {
        guard let socket else { throw Failure.disconnected }
        guard pending.count < 32 else { throw Failure.busy }
        let id = JSONValue.string(UUID().uuidString)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                let timeout = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(25)) } catch { return }
                    self?.resolve(id, with: .failure(Failure.timedOut))
                }
                pending[id] = Pending(continuation: continuation, timeout: timeout)
                Task {
                    do {
                        try await send(RPCMessage(id: id, method: method, params: params), on: socket)
                    } catch {
                        resolve(id, with: .failure(error))
                    }
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.resolve(id, with: .failure(CancellationError())) }
        }
    }

    func respond(id: JSONValue, result: JSONValue) async throws {
        guard let socket else { throw Failure.disconnected }
        try await send(RPCMessage(id: id, result: result), on: socket)
    }

    func unsupported(id: JSONValue) async {
        guard let socket else { return }
        try? await send(RPCMessage(id: id, error: RPCError(code: -32601, message: "Unsupported client request")), on: socket)
    }

    func close() {
        reader?.cancel()
        reader = nil
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        for id in Array(pending.keys) { resolve(id, with: .failure(Failure.disconnected)) }
    }

    private func send(_ message: RPCMessage, on socket: URLSessionWebSocketTask) async throws {
        guard self.socket === socket else { throw Failure.disconnected }
        let data = try JSONEncoder().encode(message)
        try await socket.send(.string(String(decoding: data, as: UTF8.self)))
    }

    private func receive(_ frame: URLSessionWebSocketTask.Message) throws {
        guard case .string(let text) = frame else { throw Failure.malformed }
        let message = try JSONDecoder().decode(RPCMessage.self, from: Data(text.utf8))
        if message.method != nil {
            onMessage?(message)
        } else if let id = message.id {
            if let error = message.error { resolve(id, with: .failure(error)) }
            else { resolve(id, with: .success(message.result ?? .null)) }
        }
    }

    private func resolve(_ id: JSONValue, with result: Result<JSONValue, any Error>) {
        guard let request = pending.removeValue(forKey: id) else { return }
        request.timeout.cancel()
        request.continuation.resume(with: result)
    }
}


final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
