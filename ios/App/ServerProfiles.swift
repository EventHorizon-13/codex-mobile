import CodexProtocol
import Foundation
import Security

struct ServerProfile: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var name: String
    var address: String
    var accountId: String?
    var accountDeviceId: String?
    // Legacy username/password records must never become bearer profiles.
    var isRetiredAccount: Bool { accountId != nil || accountDeviceId != nil }
    var isWebGateway: Bool {
        guard let url = URL(string: address) else { return false }
        return url.scheme == "https" || allowsSimulatorGateway(url)
    }
}

func allowsSimulatorGateway(_ url: URL) -> Bool {
    #if DEBUG && targetEnvironment(simulator)
    let process = ProcessInfo.processInfo
    return process.environment["CODEX_UI_TEST_GATEWAY"] == "1"
        && process.arguments.contains("--codex-ui-test-gateway")
        && url.scheme == "http" && url.host == "localhost" && url.port == 49162
    #else
    return false
    #endif
}

// A disposable, opt-in visual run is separate from the onboarding UI test.
// Never take an endpoint or credentials from the environment.
enum VisualFixture {
    #if DEBUG && targetEnvironment(simulator)
    static let address = "http://localhost:49162"
    static let enabled: Bool = {
        let process = ProcessInfo.processInfo
        guard process.arguments.contains("--codex-visual-review"),
              process.environment["CODEX_VISUAL_REVIEW"] == "1",
              let url = URL(string: address) else { return false }
        return allowsSimulatorGateway(url)
    }()
    #else
    static let enabled = false
    #endif
}

enum ServerProfiles {
    private static let service = "com.eventhorizon13.codex-mobile.connection"

    static func load() -> [ServerProfile] { stored().filter { !$0.isRetiredAccount } }

    private static func stored() -> [ServerProfile] {
        guard !VisualFixture.enabled else { return [] }
        guard let data = UserDefaults.standard.data(forKey: service) else { return [] }
        return (try? JSONDecoder().decode([ServerProfile].self, from: data)) ?? []
    }

    static func save(_ profiles: [ServerProfile]) {
        guard !VisualFixture.enabled else { return }
        // Preserve old namespaces for an explicit offline migration. Do not
        // delete their Keychain material, outboxes or project history here.
        let retired = stored().filter(\.isRetiredAccount)
        let retiredIDs = Set(retired.map(\.id))
        let visible = profiles.filter { !$0.isRetiredAccount && !retiredIDs.contains($0.id) }
        if let data = try? JSONEncoder().encode(visible + retired) {
            UserDefaults.standard.set(data, forKey: service)
        }
    }

    static func token(for id: UUID, slot: String = "") throws -> String {
        var query = key(id, slot: slot)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data,
              let token = String(data: data, encoding: .utf8) else {
            throw KeychainError(status: status)
        }
        return token
    }

    static func setToken(_ token: String, for id: UUID, slot: String = "") throws {
        let query = key(id, slot: slot)
        let attributes: [String: Any] = [kSecValueData as String: Data(token.utf8)]
        var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var record = query.merging(attributes) { _, new in new }
            record[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            status = SecItemAdd(record as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }

    static func deleteToken(for id: UUID, slot: String = "") throws {
        let status = SecItemDelete(key(id, slot: slot) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status: status) }
    }

    private static func key(_ id: UUID, slot: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service, kSecAttrAccount as String: id.uuidString + slot]
    }

    struct KeychainError: LocalizedError {
        let status: OSStatus
        var errorDescription: String? { "Unable to access the server credential in Keychain (\(status))." }
    }
}
