import SwiftUI

@MainActor struct ChatPalette {
    let scheme: ColorScheme
    var canvas: Color { Color(uiColor: .systemBackground) }
    var sidebar: Color { canvas }
    var field: Color { Color(uiColor: .secondarySystemBackground) }
    var accent: Color { .accentColor }
    var hairline: Color { Color(uiColor: .separator).opacity(0.55) }
    var selection: Color { Color.primary.opacity(scheme == .dark ? 0.12 : 0.065) }
    var userBubble: Color { scheme == .dark ? Color(red: 0.035, green: 0.19, blue: 0.29) : Color(red: 0.89, green: 0.95, blue: 1.0) }
    var userText: Color { .primary }
}

@MainActor enum ChatStyle {
    static let gutter: CGFloat = 18
    static let readableWidth: CGFloat = 740
    static let control: CGFloat = 44
    static let bodyRadius: CGFloat = 18
    static let composerRadius: CGFloat = 28
    static let title = Font.system(.title, design: .rounded).weight(.semibold)
    static let heading = Font.system(.headline, design: .rounded)
    static let transition = Animation.interactiveSpring(response: 0.30, dampingFraction: 0.9)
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

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 16, weight: .medium))
            .foregroundStyle(.tint)
            .frame(width: 34, height: 34)
            .background(Color.accentColor.opacity(0.11), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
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
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.headline)
            .foregroundStyle(scheme == .dark ? Color.black : Color.white)
            .frame(maxWidth: .infinity, minHeight: 52)
            .background(scheme == .dark ? Color.white : Color.black, in: Capsule())
            .opacity(enabled ? (configuration.isPressed ? 0.78 : 1) : 0.4)
    }
}

struct ChatControlSurface<Outline: Shape>: ViewModifier {
    let shape: Outline
    var tint: Color? = nil
    var interactive = true
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var opaque

    func body(content: Content) -> some View {
        let palette = ChatPalette(scheme: scheme)
        if opaque {
            content.foregroundStyle(tint == nil ? Color.primary : Color.white)
                .background(tint ?? palette.field, in: shape)
        } else if #available(iOS 26, *) {
            if let tint {
                content.foregroundStyle(.white).glassEffect(.regular.tint(tint).interactive(), in: shape)
            } else if interactive {
                content.glassEffect(.regular.interactive(), in: shape)
            } else {
                content.glassEffect(.regular, in: shape)
            }
        } else if let tint {
            content.foregroundStyle(.white).background(tint, in: shape)
        } else {
            content.background(.regularMaterial, in: shape)
                .overlay { shape.stroke(palette.hairline, lineWidth: 0.75).allowsHitTesting(false) }
        }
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
