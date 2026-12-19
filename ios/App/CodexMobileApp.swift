import LocalAuthentication
import SwiftUI
import UIKit
import UniformTypeIdentifiers

@main
struct CodexMobileApp: App {
    @StateObject private var model = WorkspaceModel()

    var body: some Scene {
        WindowGroup {
            AppRootView(model: model)
        }
    }
}

private struct AppRootView: View {
    @ObservedObject var model: WorkspaceModel
    @Environment(\.scenePhase) private var phase
    @Environment(\.colorScheme) private var systemScheme
    @AppStorage("theme") private var theme = "system"
    @AppStorage("themePreset") private var themePreset = "system"
    @AppStorage("accent") private var accent = "blue"
    @AppStorage("chatBackground") private var chatBackground = ""
    @AppStorage("appLock") private var appLock = false
    @State private var unlocked = false
    @State private var authenticating = false
    @State private var lockError: String?
    @State private var suggestedSite: WebSetupLink?

    private var appearance: AppearanceMode {
        switch theme {
        case "light": return .light
        case "dark", "black": return .dark
        default: return .system
        }
    }

    private var resolvedScheme: ColorScheme {
        switch appearance {
        case .light: return .light
        case .dark: return .dark
        case .system: return systemScheme
        }
    }

    private var palette: ThemePalette {
        let preset = AppThemePreset(rawValue: themePreset) ?? .system
        let customAccent: Color? = {
            guard preset == .system else { return nil }
            switch accent {
            case "blue": return nil
            case "purple": return .purple
            case "teal": return .teal
            default: return ChatTheme.color(accent)
            }
        }()
        let customBackground: Color? = {
            guard theme != "black", preset == .system else { return nil }
            return ChatTheme.color(chatBackground)
        }()
        return ThemePalette(preset: preset, scheme: resolvedScheme,
                            customAccent: customAccent, customBackground: customBackground)
    }

    var body: some View {
        Group {
            if appLock && !unlocked {
                lockedView
            } else {
                WebLaunchView(model: model, suggestion: $suggestedSite)
            }
        }
        .environment(\.appTheme, palette)
        .environment(\.chatBackground, theme == "black" ? .black : ChatTheme.color(chatBackground))
        .tint(palette.accent)
        .preferredColorScheme(appearance == .system ? nil : (appearance == .light ? .light : .dark))
        .onOpenURL { url in
            // Never start a connection or present a sheet over the app lock.
            if let candidate = WebSetupLink(url) { suggestedSite = candidate }
        }
        .onChange(of: phase) { newPhase in
            model.setForeground(newPhase == .active)
            if newPhase == .background { unlocked = false }
        }
        .onChange(of: appLock) { enabled in
            if enabled { unlocked = true }
        }
    }

    private var lockedView: some View {
        VStack(spacing: 18) {
            Spacer()
            TerminalMark(size: 72)
            Image(systemName: "lock.fill").font(.headline).foregroundStyle(palette.textSecondary)
            Text("Codex Mobile Is Locked")
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(palette.textPrimary)
            Button(action: unlock) {
                Text("Unlock")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 180, height: 50)
                    .background(palette.accent, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(authenticating)
            if let lockError {
                Text(lockError).font(.footnote).foregroundStyle(palette.textSecondary)
            }
            Spacer()
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.background.ignoresSafeArea())
    }

    private func unlock() {
        let context = LAContext()
        authenticating = true
        lockError = nil
        Task { @MainActor in
            defer { authenticating = false }
            do {
                let allowed = try await context.evaluatePolicy(.deviceOwnerAuthentication,
                                                               localizedReason: "Unlock Codex Mobile")
                if phase == .active { unlocked = allowed }
            } catch { lockError = error.localizedDescription }
        }
    }
}

struct ChatTheme: Codable, FileDocument {
    var appearance = "system"
    var accent = "blue"
    var background = ""
    var compact = false

    static var readableContentTypes: [UTType] { [.json] }

    init(appearance: String = "system", accent: String = "blue", background: String = "", compact: Bool = false) {
        self.appearance = appearance
        self.accent = accent
        self.background = background
        self.compact = compact
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        self = try Self.decode(data)
    }

    static func decode(_ data: Data) throws -> Self {
        guard data.count <= 16_384 else { throw CocoaError(.fileReadCorruptFile) }
        let theme = try JSONDecoder().decode(Self.self, from: data)
        guard ["system", "light", "dark", "black"].contains(theme.appearance),
              ["blue", "purple", "teal"].contains(theme.accent) || color(theme.accent) != nil,
              theme.background.isEmpty || color(theme.background) != nil else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return theme
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return FileWrapper(regularFileWithContents: try encoder.encode(self))
    }

    @MainActor static func contrastingScheme(for background: Color?) -> ColorScheme? {
        guard let background else { return nil }
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        guard UIColor(background).getRed(&red, green: &green, blue: &blue, alpha: &alpha) else { return nil }
        func linear(_ component: CGFloat) -> Double {
            let value = Double(component)
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        let luminance = 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
        return luminance < 0.179 ? .dark : .light
    }

    static func tint(_ value: String) -> Color {
        color(value) ?? (value == "purple" ? .purple : value == "teal" ? .teal : .blue)
    }

    static func color(_ hex: String) -> Color? {
        guard hex.count == 6, let rgb = UInt32(hex, radix: 16) else { return nil }
        return Color(red: Double(rgb >> 16) / 255, green: Double((rgb >> 8) & 255) / 255,
                     blue: Double(rgb & 255) / 255)
    }

    @MainActor static func hex(_ color: Color) -> String {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        guard UIColor(color).getRed(&red, green: &green, blue: &blue, alpha: &alpha) else { return "" }
        return [red, green, blue].map { String(format: "%02x", Int((min(max($0, 0), 1) * 255).rounded())) }.joined()
    }
}

private struct ChatBackgroundKey: EnvironmentKey {
    static let defaultValue: Color? = nil
}

extension EnvironmentValues {
    var chatBackground: Color? {
        get { self[ChatBackgroundKey.self] }
        set { self[ChatBackgroundKey.self] = newValue }
    }
}
