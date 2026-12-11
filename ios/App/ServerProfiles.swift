import CodexProtocol
import Foundation
import Security

struct ServerProfile: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var name: String
    var address: String
}

enum ServerProfiles {
    private static let service = "com.eventhorizon13.codex-mobile.connection"

    static func load() -> [ServerProfile] {
        guard let data = UserDefaults.standard.data(forKey: service) else { return [] }
        return (try? JSONDecoder().decode([ServerProfile].self, from: data)) ?? []
    }

    static func save(_ profiles: [ServerProfile]) {
        if let data = try? JSONEncoder().encode(profiles) {
            UserDefaults.standard.set(data, forKey: service)
        }
    }

    static func token(for id: UUID) throws -> String {
        var query = key(id)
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

    static func setToken(_ token: String, for id: UUID) throws {
        let query = key(id)
        let attributes: [String: Any] = [kSecValueData as String: Data(token.utf8)]
        var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var record = query.merging(attributes) { _, new in new }
            record[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            status = SecItemAdd(record as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }

    static func deleteToken(for id: UUID) throws {
        let status = SecItemDelete(key(id) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status: status) }
    }

    private static func key(_ id: UUID) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service, kSecAttrAccount as String: id.uuidString]
    }

    struct KeychainError: LocalizedError {
        let status: OSStatus
        var errorDescription: String? { "Unable to access the server credential in Keychain (\(status))." }
    }
}
