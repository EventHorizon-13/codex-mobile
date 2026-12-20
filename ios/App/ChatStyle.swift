import SwiftUI
import UIKit

enum AppearanceMode: String, CaseIterable, Identifiable {
    case system, light, dark

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }
}

enum AppThemePreset: String, CaseIterable, Identifiable {
    case system, openCode, tokyoNight, catppuccin, dracula, rosePine

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: String(localized: "System")
        case .openCode: "OpenCode"
        case .tokyoNight: "Tokyo Night"
        case .catppuccin: "Catppuccin"
        case .dracula: "Dracula"
        case .rosePine: "Rosé Pine"
        }
    }

    var swatches: [Color] {
        switch self {
        case .system: [appColor(0x3A3A3C), appColor(0x84BCFA), appColor(0xEA9DC4)]
        case .openCode: [appColor(0x252525), appColor(0xE9A471), appColor(0xEA9DC4)]
        case .tokyoNight: [appColor(0x1A1B26), appColor(0x9AB6F9), appColor(0xB69BF1)]
        case .catppuccin: [appColor(0x1E1E2E), appColor(0xA7B0F9), appColor(0xC5A7F2)]
        case .dracula: [appColor(0x282A36), appColor(0xC2A4F9), appColor(0xEE81C3)]
        case .rosePine: [appColor(0x191724), appColor(0x66CAE0), appColor(0x52839D)]
        }
    }
}

func appColor(_ hex: UInt32, alpha: Double = 1) -> Color {
    Color(.sRGB,
          red: Double((hex >> 16) & 0xFF) / 255,
          green: Double((hex >> 8) & 0xFF) / 255,
          blue: Double(hex & 0xFF) / 255,
          opacity: alpha)
}

private struct ThemeSeed {
    let background: UInt32
    let surface: UInt32
    let inset: UInt32
    let track: UInt32
    let selected: UInt32
    let separator: UInt32
    let textPrimary: UInt32
    let textSecondary: UInt32
    let textTertiary: UInt32
    let accent: UInt32
    let secondaryAccent: UInt32
    let userBubble: UInt32
    let userText: UInt32
    let codeBackground: UInt32
    let codeText: UInt32
    let inlineCodeBackground: UInt32
    let inlineCodeText: UInt32
    let codeKeyword: UInt32
    let codeType: UInt32
    let codeString: UInt32
    let codeNumber: UInt32
    let codeComment: UInt32
    let destructive: UInt32
    let sparkline: UInt32
}

struct ThemePalette {
    let preset: AppThemePreset
    let scheme: ColorScheme
    let background: Color
    let surface: Color
    let inset: Color
    let field: Color
    let track: Color
    let selectedSegment: Color
    let separator: Color
    let textPrimary: Color
    let textSecondary: Color
    let textTertiary: Color
    let accent: Color
    let secondaryAccent: Color
    let userBubble: Color
    let userText: Color
    let codeBackground: Color
    let codeText: Color
    let inlineCodeBackground: Color
    let inlineCodeText: Color
    let codeKeyword: Color
    let codeType: Color
    let codeString: Color
    let codeNumber: Color
    let codeComment: Color
    let destructive: Color
    let sparkline: Color

    var canvas: Color { background }
    var sidebar: Color { background }
    var hairline: Color { separator.opacity(scheme == .dark ? 0.7 : 0.55) }
    var selection: Color { accent.opacity(scheme == .dark ? 0.20 : 0.14) }
    var accentSoft: Color { accent.opacity(scheme == .dark ? 0.22 : 0.14) }
    var fieldStrong: Color { selectedSegment }
    var glass: Color { surface }

    init(preset: AppThemePreset, scheme: ColorScheme,
         customAccent: Color? = nil, customBackground: Color? = nil) {
        let seed = ThemePalette.seed(for: preset, scheme: scheme)
        self.preset = preset
        self.scheme = scheme
        background = customBackground ?? appColor(seed.background)
        surface = appColor(seed.surface)
        inset = appColor(seed.inset)
        field = appColor(seed.surface)
        track = appColor(seed.track)
        selectedSegment = appColor(seed.selected)
        separator = appColor(seed.separator)
        textPrimary = appColor(seed.textPrimary)
        textSecondary = appColor(seed.textSecondary)
        textTertiary = appColor(seed.textTertiary)
        accent = customAccent ?? appColor(seed.accent)
        secondaryAccent = appColor(seed.secondaryAccent)
        userBubble = appColor(seed.userBubble)
        userText = appColor(seed.userText)
        codeBackground = appColor(seed.codeBackground)
        codeText = appColor(seed.codeText)
        inlineCodeBackground = appColor(seed.inlineCodeBackground)
        inlineCodeText = appColor(seed.inlineCodeText)
        codeKeyword = appColor(seed.codeKeyword)
        codeType = appColor(seed.codeType)
        codeString = appColor(seed.codeString)
        codeNumber = appColor(seed.codeNumber)
        codeComment = appColor(seed.codeComment)
        destructive = appColor(seed.destructive)
        sparkline = appColor(seed.sparkline)
    }

    private static func seed(for preset: AppThemePreset, scheme: ColorScheme) -> ThemeSeed {
        let dark = scheme == .dark
        switch preset {
        case .system:
            return dark
                ? ThemeSeed(background: 0x000000, surface: 0x1C1C1E, inset: 0x131314,
                            track: 0x303033, selected: 0x69696F, separator: 0x3A3A3D,
                            textPrimary: 0xFFFFFF, textSecondary: 0x8E8E93, textTertiary: 0x636366,
                            accent: 0x40A0F8, secondaryAccent: 0xF19BC4,
                            userBubble: 0x1C1C1E, userText: 0xFFFFFF,
                            codeBackground: 0x080808, codeText: 0xEBEBF0,
                            inlineCodeBackground: 0x313136, inlineCodeText: 0x3888F8,
                            codeKeyword: 0xE898C0, codeType: 0x9898F0, codeString: 0xA8E0A8,
                            codeNumber: 0xE8B880, codeComment: 0x7A7A85,
                            destructive: 0xFF5A5F, sparkline: 0xE8B880)
                : ThemeSeed(background: 0xFFFFFF, surface: 0xF2F2F7, inset: 0xE8E8EE,
                            track: 0xE5E5EA, selected: 0xFFFFFF, separator: 0xD1D1D6,
                            textPrimary: 0x000000, textSecondary: 0x6C6C70, textTertiary: 0x8E8E93,
                            accent: 0x007AFF, secondaryAccent: 0xE85D9B,
                            userBubble: 0xE9E9EB, userText: 0x000000,
                            codeBackground: 0xF4F4F7, codeText: 0x1C1C1E,
                            inlineCodeBackground: 0xE2E2E8, inlineCodeText: 0x0066CC,
                            codeKeyword: 0xA626A4, codeType: 0x3F51B5, codeString: 0x1B7F3A,
                            codeNumber: 0xB35900, codeComment: 0x6C6C70,
                            destructive: 0xFF3B30, sparkline: 0xC77A30)
        case .openCode:
            return dark
                ? ThemeSeed(background: 0x121212, surface: 0x1E1E1E, inset: 0x0D0D0D,
                            track: 0x2A2A2A, selected: 0x6A6A6A, separator: 0x383838,
                            textPrimary: 0xF2F2F2, textSecondary: 0x9A9A9A, textTertiary: 0x6E6E6E,
                            accent: 0xF5A97F, secondaryAccent: 0xF5C2E7,
                            userBubble: 0x272727, userText: 0xF2F2F2,
                            codeBackground: 0x0B0B0B, codeText: 0xE6E6E6,
                            inlineCodeBackground: 0x303030, inlineCodeText: 0xF5A97F,
                            codeKeyword: 0xF5C2E7, codeType: 0xF5A97F, codeString: 0x9ECE6A,
                            codeNumber: 0xF7768E, codeComment: 0x6E6E6E,
                            destructive: 0xF7768E, sparkline: 0xF5A97F)
                : ThemeSeed(background: 0xFAFAFA, surface: 0xF0F0F0, inset: 0xEDEDED,
                            track: 0xE6E6E6, selected: 0xFFFFFF, separator: 0xD4D4D4,
                            textPrimary: 0x1E1E1E, textSecondary: 0x6A6A6A, textTertiary: 0x929292,
                            accent: 0xC96A35, secondaryAccent: 0xC95D8F,
                            userBubble: 0xEEEEEE, userText: 0x1E1E1E,
                            codeBackground: 0xF3F3F3, codeText: 0x2A2A2A,
                            inlineCodeBackground: 0xE4E4E4, inlineCodeText: 0xB85A25,
                            codeKeyword: 0xB83279, codeType: 0xB85A25, codeString: 0x3A7D3A,
                            codeNumber: 0x9B4D9B, codeComment: 0x8A8A8A,
                            destructive: 0xD13C45, sparkline: 0xC96A35)
        case .tokyoNight:
            return dark
                ? ThemeSeed(background: 0x1A1B26, surface: 0x24283B, inset: 0x15161F,
                            track: 0x31364F, selected: 0x656B8A, separator: 0x3B4261,
                            textPrimary: 0xC8D3F5, textSecondary: 0x8A93B8, textTertiary: 0x565F89,
                            accent: 0x7AA2F7, secondaryAccent: 0xBB9AF7,
                            userBubble: 0x2A2F45, userText: 0xE0E6FF,
                            codeBackground: 0x16161E, codeText: 0xC0CAF5,
                            inlineCodeBackground: 0x2E3350, inlineCodeText: 0x7DCFFF,
                            codeKeyword: 0xBB9AF7, codeType: 0x7AA2F7, codeString: 0x9ECE6A,
                            codeNumber: 0xFF9E64, codeComment: 0x565F89,
                            destructive: 0xF7768E, sparkline: 0xFF9E64)
                : ThemeSeed(background: 0xF4F6FB, surface: 0xE8ECF5, inset: 0xE1E6F1,
                            track: 0xDDE3F0, selected: 0xFFFFFF, separator: 0xC7CEDF,
                            textPrimary: 0x1F2335, textSecondary: 0x5F6784, textTertiary: 0x8B93AD,
                            accent: 0x3D59A1, secondaryAccent: 0x7B5BD6,
                            userBubble: 0xE2E8F6, userText: 0x1F2335,
                            codeBackground: 0xEEF1F8, codeText: 0x2A2E45,
                            inlineCodeBackground: 0xD9E1F3, inlineCodeText: 0x3D59A1,
                            codeKeyword: 0x7B5BD6, codeType: 0x3D59A1, codeString: 0x4C7A34,
                            codeNumber: 0xB5651D, codeComment: 0x7A8199,
                            destructive: 0xC53B53, sparkline: 0xB5651D)
        case .catppuccin:
            return dark
                ? ThemeSeed(background: 0x1E1E2E, surface: 0x282A3A, inset: 0x181825,
                            track: 0x313244, selected: 0x6C7086, separator: 0x45475A,
                            textPrimary: 0xCDD6F4, textSecondary: 0xA6ADC8, textTertiary: 0x6C7086,
                            accent: 0x89B4FA, secondaryAccent: 0xCBA6F7,
                            userBubble: 0x313244, userText: 0xCDD6F4,
                            codeBackground: 0x181825, codeText: 0xCDD6F4,
                            inlineCodeBackground: 0x313244, inlineCodeText: 0x89DCEB,
                            codeKeyword: 0xCBA6F7, codeType: 0x89B4FA, codeString: 0xA6E3A1,
                            codeNumber: 0xFAB387, codeComment: 0x6C7086,
                            destructive: 0xF38BA8, sparkline: 0xFAB387)
                : ThemeSeed(background: 0xEFF1F5, surface: 0xE6E9EF, inset: 0xDFE3EA,
                            track: 0xDCE0E8, selected: 0xFFFFFF, separator: 0xBCC0CC,
                            textPrimary: 0x4C4F69, textSecondary: 0x6C6F85, textTertiary: 0x8C8FA1,
                            accent: 0x1E66F5, secondaryAccent: 0x8839EF,
                            userBubble: 0xE6E9EF, userText: 0x4C4F69,
                            codeBackground: 0xE6E9EF, codeText: 0x4C4F69,
                            inlineCodeBackground: 0xDCE0E8, inlineCodeText: 0x1E66F5,
                            codeKeyword: 0x8839EF, codeType: 0x1E66F5, codeString: 0x40A02B,
                            codeNumber: 0xFE640B, codeComment: 0x9CA0B0,
                            destructive: 0xD20F39, sparkline: 0xFE640B)
        case .dracula:
            return dark
                ? ThemeSeed(background: 0x282A36, surface: 0x313342, inset: 0x21222C,
                            track: 0x44475A, selected: 0x7C8094, separator: 0x4B4E62,
                            textPrimary: 0xF8F8F2, textSecondary: 0xB8B9C7, textTertiary: 0x6272A4,
                            accent: 0xBD93F9, secondaryAccent: 0xFF79C6,
                            userBubble: 0x3A3D4D, userText: 0xF8F8F2,
                            codeBackground: 0x21222C, codeText: 0xF8F8F2,
                            inlineCodeBackground: 0x44475A, inlineCodeText: 0x8BE9FD,
                            codeKeyword: 0xFF79C6, codeType: 0x8BE9FD, codeString: 0xF1FA8C,
                            codeNumber: 0xBD93F9, codeComment: 0x6272A4,
                            destructive: 0xFF5555, sparkline: 0xFFB86C)
                : ThemeSeed(background: 0xF8F8F2, surface: 0xEDEDE6, inset: 0xE7E7E0,
                            track: 0xE3E3DB, selected: 0xFFFFFF, separator: 0xCFCFC5,
                            textPrimary: 0x282A36, textSecondary: 0x5A5D6C, textTertiary: 0x8A8D9C,
                            accent: 0x7C4DDB, secondaryAccent: 0xD6338B,
                            userBubble: 0xE8E8F0, userText: 0x282A36,
                            codeBackground: 0xEEEEEA, codeText: 0x282A36,
                            inlineCodeBackground: 0xDCDCEA, inlineCodeText: 0x7C4DDB,
                            codeKeyword: 0xB02C89, codeType: 0x176C8A, codeString: 0x5C7A1A,
                            codeNumber: 0x7C4DDB, codeComment: 0x7C8094,
                            destructive: 0xCC3333, sparkline: 0xB56017)
        case .rosePine:
            return dark
                ? ThemeSeed(background: 0x191724, surface: 0x1F1D2E, inset: 0x16141F,
                            track: 0x26233A, selected: 0x6E6A86, separator: 0x403D52,
                            textPrimary: 0xE0DEF4, textSecondary: 0x908CAA, textTertiary: 0x6E6A86,
                            accent: 0xC4A7E7, secondaryAccent: 0x9CCFD8,
                            userBubble: 0x26233A, userText: 0xE0DEF4,
                            codeBackground: 0x1F1D2E, codeText: 0xE0DEF4,
                            inlineCodeBackground: 0x2E2A46, inlineCodeText: 0x9CCFD8,
                            codeKeyword: 0xEB6F92, codeType: 0xC4A7E7, codeString: 0xF6C177,
                            codeNumber: 0x9CCFD8, codeComment: 0x6E6A86,
                            destructive: 0xEB6F92, sparkline: 0xF6C177)
                : ThemeSeed(background: 0xFAF4ED, surface: 0xF2E9E1, inset: 0xEDE5DD,
                            track: 0xDFD9D2, selected: 0xFFFFFF, separator: 0xCECAC3,
                            textPrimary: 0x575279, textSecondary: 0x797593, textTertiary: 0x9893A5,
                            accent: 0x286983, secondaryAccent: 0x907AA9,
                            userBubble: 0xF2E9E1, userText: 0x575279,
                            codeBackground: 0xF2E9E1, codeText: 0x575279,
                            inlineCodeBackground: 0xE5DDD5, inlineCodeText: 0x286983,
                            codeKeyword: 0xB4637A, codeType: 0x907AA9, codeString: 0x568D5A,
                            codeNumber: 0xEA9D34, codeComment: 0x9893A5,
                            destructive: 0xB4637A, sparkline: 0xEA9D34)
        }
    }
}

private struct AppThemeKey: EnvironmentKey {
    static var defaultValue: ThemePalette {
        ThemePalette(preset: .system, scheme: .dark)
    }
}

extension EnvironmentValues {
    var appTheme: ThemePalette {
        get { self[AppThemeKey.self] }
        set { self[AppThemeKey.self] = newValue }
    }
}

struct ChatPalette {
    let scheme: ColorScheme

    private var theme: ThemePalette {
        ThemePalette(preset: .system, scheme: scheme)
    }

    var canvas: Color { theme.background }
    var sidebar: Color { theme.background }
    var field: Color { theme.surface }
    var hairline: Color { theme.hairline }
    var selection: Color { theme.selection }
    var userBubble: Color { theme.userBubble }
    var userText: Color { theme.userText }
}

enum ChatStyle {
    static let gutter: CGFloat = 18
    static let readableWidth: CGFloat = 740
    static let control: CGFloat = 44
    static let bodyRadius: CGFloat = 18
    static let composerRadius: CGFloat = 28
    static let composerMinHeight: CGFloat = 64
    static let drawerMaxWidth: CGFloat = 312
    static let drawerCornerRadius: CGFloat = 36
    static let cardRadius: CGFloat = 26
    static let title = Font.system(.title, design: .rounded).weight(.semibold)
    static let heading = Font.system(.headline, design: .rounded)
    static let transition = Animation.interactiveSpring(response: 0.30, dampingFraction: 0.9)
}

/// Blurred material used before iOS 26, where native Liquid Glass is unavailable.
struct AppGlassBackdrop: UIViewRepresentable {
    let dark: Bool

    func makeUIView(context: Context) -> UIVisualEffectView {
        let view = UIVisualEffectView(effect: UIBlurEffect(style: style))
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: UIVisualEffectView, context: Context) {
        view.effect = UIBlurEffect(style: style)
    }

    private var style: UIBlurEffect.Style {
        dark ? .systemUltraThinMaterialDark : .systemUltraThinMaterialLight
    }
}

struct TerminalMark: View {
    let size: CGFloat

    var body: some View {
        Image("TerminalMark")
            .resizable().scaledToFit()
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: size * 0.235, style: .continuous))
            .accessibilityHidden(true)
    }
}

struct WorkspaceBadge: View {
    let symbol: String
    @Environment(\.appTheme) private var theme

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 16, weight: .medium))
            .foregroundStyle(theme.textPrimary)
            .frame(width: 34, height: 34)
            .background(theme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .accessibilityHidden(true)
    }
}

struct StatusDot: View {
    let connected: Bool

    var body: some View {
        Circle().fill(connected ? Color.green : Color.secondary)
            .frame(width: 8, height: 8)
            .accessibilityHidden(true)
    }
}

struct ActionPill: ButtonStyle {
    @Environment(\.appTheme) private var theme
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.headline)
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: 52)
            .background(theme.accent, in: Capsule())
            .opacity(enabled ? (configuration.isPressed ? 0.78 : 1) : 0.4)
    }
}

struct ChatGlassGroup<Controls: View>: View {
    let spacing: CGFloat
    @ViewBuilder let controls: () -> Controls

    var body: some View {
        if #available(iOS 26, *) {
            GlassEffectContainer(spacing: spacing, content: controls)
        } else {
            controls()
        }
    }
}

extension View {
    @MainActor @ViewBuilder
    func chatBar<Bar: View>(edge: VerticalEdge, @ViewBuilder content: () -> Bar) -> some View {
        if #available(iOS 26, *) {
            safeAreaBar(edge: edge, spacing: 0, content: content)
        } else {
            safeAreaInset(edge: edge, spacing: 0, content: content)
        }
    }
}
