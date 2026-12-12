import Foundation

/// Only confirmed, credential-free origins are launch targets. The hosted
/// app, never the native shell, owns login, pairing and provider selection.
public enum WebLaunchOrigin {
    public enum Route { case inside, external, blocked }

    public static func parse(_ input: String) -> URL? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.utf8.count <= 512,
              text.utf8.allSatisfy({ (33...126).contains($0) }),
              !text.contains(where: { "@?#%\\".contains($0) }) else { return nil }
        #if DEBUG && targetEnvironment(simulator)
        if text == "http://localhost:49162/" || text == "http://localhost:49162",
           ProcessInfo.processInfo.arguments.contains("--codex-web-shell-test"),
           ProcessInfo.processInfo.environment["CODEX_UI_TEST_GATEWAY"] == "1" {
            return URL(string: "http://localhost:49162/")
        }
        #endif
        let address = text.contains("://") ? text : "https://" + text
        guard var parts = URLComponents(string: address), parts.scheme?.lowercased() == "https",
              let host = parts.host?.lowercased(), validHost(host),
              (parts.path.isEmpty || parts.path == "/"),
              !(address.dropLast(parts.path.count).last == ":"),
              (1...65535).contains(parts.port ?? 443) else { return nil }
        parts.scheme = "https"
        parts.host = host
        if parts.port == 443 { parts.port = nil }
        parts.path = "/"
        return parts.url
    }

    private static func validHost(_ host: String) -> Bool {
        if host.first == "[", host.last == "]", host.contains(":") {
            return host.dropFirst().dropLast().allSatisfy { $0.isHexDigit || $0 == ":" || $0 == "." }
        }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard host.utf8.count <= 253, !labels.isEmpty, labels.allSatisfy({ label in
            (1...63).contains(label.count) && label.first != "-" && label.last != "-" &&
                label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        }) else { return false }
        // Avoid WebKit's historical octal / hex / short IPv4 canonicalization.
        if let last = labels.last, last.allSatisfy(\.isNumber) || last.hasPrefix("0x") {
            return labels.count == 4 && labels.allSatisfy { label in
                guard let octet = UInt8(label) else { return false }
                return String(octet) == label
            }
        }
        return true
    }

    /// A setup link suggests an address. A native confirmation is still required.
    public static func link(_ url: URL) -> URL? {
        guard url.absoluteString.utf8.count < 1024,
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme == "codexmobile", parts.percentEncodedHost == "connect",
              parts.user == nil, parts.password == nil, parts.port == nil,
              parts.path.isEmpty, parts.fragment == nil, parts.queryItems?.count == 1,
              let item = parts.queryItems?.first, item.name == "origin",
              let value = item.value, value.hasPrefix("https://") else { return nil }
        return parse(value)
    }

    public static func route(_ url: URL?, origin: URL, userTap: Bool) -> Route {
        guard let url, let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let host = parts.host?.lowercased(), !host.isEmpty,
              parts.user == nil, parts.password == nil,
              parts.scheme?.lowercased() == "https" || isTestOrigin(url, origin) else { return .blocked }
        if parts.scheme?.lowercased() == origin.scheme, host == origin.host?.lowercased(),
           (parts.port ?? 443) == (origin.port ?? 443) { return .inside }
        return userTap ? .external : .blocked
    }

    private static func isTestOrigin(_ url: URL, _ origin: URL) -> Bool {
        #if DEBUG && targetEnvironment(simulator)
        return origin.scheme == "http" && parse(origin.absoluteString) == origin &&
            url.scheme == "http" && url.host == origin.host && url.port == origin.port
        #else
        return false
        #endif
    }

    /// WKWebsiteDataRecord commonly uses a registrable domain rather than the
    /// full host. Never clear unrelated WebKit records on iOS 16.
    public static func owns(record name: String, origin: URL) -> Bool {
        guard let host = origin.host?.lowercased() else { return false }
        let domain = name.lowercased()
        return domain == host || (domain.contains(".") && host.hasSuffix("." + domain))
    }
}
