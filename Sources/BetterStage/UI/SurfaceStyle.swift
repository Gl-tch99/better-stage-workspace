import AppKit
import Observation
import SwiftUI
import WorkspaceCore

/// Shared visual style and resolved appearance state propagated across SwiftUI and AppKit surfaces.
@MainActor
@Observable
final class StageAppearance {
    static let shared = StageAppearance()

    var style: InterfaceStyle = .classic
    var theme: Theme = .system
    var reduceTransparency: Bool
    var increaseContrast: Bool
    var effectiveIsDark: Bool

    @ObservationIgnored var onChange: (() -> Void)?
    @ObservationIgnored private var accessibilityObserver: NSObjectProtocol?
    @ObservationIgnored private var appearanceObserver: NSKeyValueObservation?
    @ObservationIgnored private var observing = false

    init() {
        reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        increaseContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        effectiveIsDark = Self.resolveIsDark(theme: .system)
    }

    var nsAppearance: NSAppearance? {
        switch theme {
        case .system: nil
        case .dark: NSAppearance(named: .darkAqua)
        case .light: NSAppearance(named: .aqua)
        }
    }

    func startObserving() {
        guard !observing else { return }
        observing = true
        accessibilityObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshSystemState() }
        }
        if let app = NSApp {
            appearanceObserver = app.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.refreshSystemState() }
            }
        }
        refreshSystemState()
    }

    func apply(theme: Theme, style: InterfaceStyle) {
        self.theme = theme
        self.style = style
        NSApp?.appearance = nsAppearance
        effectiveIsDark = Self.resolveIsDark(theme: theme)
        onChange?()
    }

    func refreshSystemState() {
        reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        increaseContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        effectiveIsDark = Self.resolveIsDark(theme: theme)
        onChange?()
    }

    private static func resolveIsDark(theme: Theme) -> Bool {
        switch theme {
        case .dark: return true
        case .light: return false
        case .system:
            let app: NSApplication? = NSApp
            return app?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        }
    }
}

/// Classic macOS behind-window frosted material for `NSVisualEffectView`.
struct ClassicBackdropView: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .popover
    var cornerRadius: CGFloat = 0
    var appearance: NSAppearance?

    private static var maskCache: [CGFloat: NSImage] = [:]

    final class Coordinator {
        var cornerRadius: CGFloat = -1
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.blendingMode = .behindWindow
        view.state = .active
        view.material = material
        view.appearance = appearance
        context.coordinator.cornerRadius = cornerRadius
        view.maskImage = cornerRadius > 0 ? Self.cachedMaskImage(cornerRadius: cornerRadius) : nil
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        if view.material != material { view.material = material }
        if view.appearance !== appearance { view.appearance = appearance }
        if context.coordinator.cornerRadius != cornerRadius {
            context.coordinator.cornerRadius = cornerRadius
            view.maskImage = cornerRadius > 0 ? Self.cachedMaskImage(cornerRadius: cornerRadius) : nil
        }
    }

    static func cachedMaskImage(cornerRadius: CGFloat) -> NSImage {
        if let cached = maskCache[cornerRadius] { return cached }
        let side = cornerRadius * 2 + 4
        let image = NSImage(size: CGSize(width: side, height: side), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: cornerRadius, yRadius: cornerRadius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: cornerRadius, left: cornerRadius, bottom: cornerRadius, right: cornerRadius)
        image.resizingMode = .stretch
        maskCache[cornerRadius] = image
        return image
    }
}

/// Full-screen stage backdrop for Overview and DeckFan, supporting Light, Dark, and Reduce Transparency.
struct StageBackdropView: View {
    @Environment(StageAppearance.self) private var appearance
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var envReduceTransparency

    var body: some View {
        let isDark = colorScheme == .dark
        let reduceTransparency = appearance.reduceTransparency || envReduceTransparency
        ZStack {
            if reduceTransparency {
                isDark ? Color(red: 0.06, green: 0.07, blue: 0.10) : Color(white: 0.86)
            } else {
                ClassicBackdropView(
                    material: .fullScreenUI,
                    cornerRadius: 0,
                    appearance: NSAppearance(named: isDark ? .darkAqua : .aqua)
                )
                RadialGradient(
                    colors: isDark
                        ? [.black.opacity(0.42), .black.opacity(0.82)]
                        : [Color(white: 0.88).opacity(0.58), Color(white: 0.78).opacity(0.76)],
                    center: UnitPoint(x: 0.5, y: 0.42),
                    startRadius: 40,
                    endRadius: 1100
                )
            }
        }
        .ignoresSafeArea()
    }
}

enum StageSurfaceRole {
    case floatingDock(cornerRadius: CGFloat, tint: Color? = nil)
    case toast
    case popoverPanel(cornerRadius: CGFloat)
    case deckTab(cornerRadius: CGFloat, depth: Int, hovering: Bool)
    case overviewCard(cornerRadius: CGFloat, selected: Bool, accent: Color)
    case deckFanCard(cornerRadius: CGFloat, selected: Bool, accent: Color)
    case fanLabel
}

extension View {
    func stageSurface(_ role: StageSurfaceRole) -> some View {
        modifier(StageSurfaceModifier(role: role))
    }
}

private struct StageSurfaceModifier: ViewModifier {
    let role: StageSurfaceRole
    @Environment(StageAppearance.self) private var appearance
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var envReduceTransparency
    @Environment(\.colorSchemeContrast) private var envContrast

    private var isDark: Bool { colorScheme == .dark }
    private var reduceTransparency: Bool { appearance.reduceTransparency || envReduceTransparency }
    private var increaseContrast: Bool { appearance.increaseContrast || envContrast == .increased }

    func body(content: Content) -> some View {
        switch role {
        case .floatingDock(let radius, let tint):
            roundedSurface(content, cornerRadius: radius, tint: tint)
        case .popoverPanel(let radius):
            roundedSurface(content, cornerRadius: radius, tint: nil)
        case .fanLabel:
            roundedSurface(content, cornerRadius: 16, tint: nil)
        case .toast:
            capsuleSurface(content)
        case .deckTab(let radius, let depth, let hovering):
            deckTabSurface(content, cornerRadius: radius, depth: depth, hovering: hovering)
        case .overviewCard(let radius, let selected, let accent):
            overviewCardSurface(content, cornerRadius: radius, selected: selected, accent: accent)
        case .deckFanCard(let radius, let selected, let accent):
            deckFanCardSurface(content, cornerRadius: radius, selected: selected, accent: accent)
        }
    }

    @ViewBuilder
    private func roundedSurface(_ content: Content, cornerRadius: CGFloat, tint: Color?) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if reduceTransparency {
            content
                .background {
                    shape.fill(opaqueSurfaceColor)
                    if let tint { shape.fill(tint.opacity(isDark ? 0.24 : 0.18)) }
                }
                .overlay { shape.strokeBorder(opaqueBorderColor, lineWidth: increaseContrast ? 1.5 : 1) }
                .shadow(color: .black.opacity(isDark ? 0.42 : 0.18), radius: 10, y: 3)
        } else if appearance.style == .glass {
            let glass: Glass = tint.map { .regular.tint($0) } ?? .regular
            content
                .glassEffect(glass, in: .rect(cornerRadius: cornerRadius))
                .overlay {
                    if increaseContrast {
                        shape.strokeBorder(isDark ? Color.white.opacity(0.32) : Color.black.opacity(0.26), lineWidth: 1)
                    }
                }
        } else {
            content
                .background {
                    ClassicBackdropView(material: .popover, cornerRadius: cornerRadius, appearance: appearance.nsAppearance)
                    shape.fill(classicBackingColor)
                    if let tint { shape.fill(tint.opacity(isDark ? 0.18 : 0.14)) }
                }
                .overlay { shape.strokeBorder(classicOuterBorderColor, lineWidth: increaseContrast ? 1.25 : 1) }
                .overlay { shape.inset(by: 1).strokeBorder(classicInnerHighlightColor, lineWidth: 0.75) }
                .shadow(color: .black.opacity(isDark ? 0.40 : 0.18), radius: 10, y: 3)
        }
    }

    @ViewBuilder
    private func capsuleSurface(_ content: Content) -> some View {
        if reduceTransparency {
            content
                .background { Capsule().fill(opaqueSurfaceColor) }
                .overlay { Capsule().strokeBorder(opaqueBorderColor, lineWidth: increaseContrast ? 1.5 : 1) }
                .shadow(color: .black.opacity(isDark ? 0.42 : 0.18), radius: 10, y: 3)
        } else if appearance.style == .glass {
            content
                .glassEffect(.regular, in: .capsule)
                .overlay {
                    if increaseContrast {
                        Capsule().strokeBorder(isDark ? Color.white.opacity(0.32) : Color.black.opacity(0.26), lineWidth: 1)
                    }
                }
        } else {
            content
                .background {
                    ClassicBackdropView(material: .popover, cornerRadius: 0, appearance: appearance.nsAppearance)
                        .clipShape(Capsule())
                    Capsule().fill(classicBackingColor)
                }
                .overlay { Capsule().strokeBorder(classicOuterBorderColor, lineWidth: increaseContrast ? 1.25 : 1) }
                .overlay { Capsule().inset(by: 1).strokeBorder(classicInnerHighlightColor, lineWidth: 0.75) }
                .shadow(color: .black.opacity(isDark ? 0.40 : 0.18), radius: 10, y: 3)
        }
    }

    @ViewBuilder
    private func deckTabSurface(_ content: Content, cornerRadius: CGFloat, depth: Int, hovering: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let recession = hovering ? 0 : min(Double(depth - 1), 4)
        let shade = Color.black.opacity(recession * (isDark ? 0.055 : 0.035))
        let glassFace = appearance.style == .glass && !reduceTransparency
        content.background {
            Group {
                if reduceTransparency {
                    shape.fill(opaqueSurfaceColor).overlay { shape.fill(shade) }
                } else if glassFace {
                    Color.clear.glassEffect(.regular.tint(shade), in: shape)
                } else {
                    ZStack {
                        ClassicBackdropView(material: .popover, cornerRadius: 0, appearance: appearance.nsAppearance)
                            .clipShape(shape)
                        shape.fill(classicBackingColor)
                        shape.fill(shade)
                    }
                }
            }
            .overlay {
                if hovering { shape.fill(Color.primary.opacity(0.035)) }
                if increaseContrast || !glassFace {
                    shape.strokeBorder(opaqueBorderColor.opacity(increaseContrast ? 1 : 0.5),
                                       lineWidth: increaseContrast ? 1.5 : 0.5)
                }
                if !glassFace {
                    shape.inset(by: 0.5).strokeBorder(classicInnerHighlightColor, lineWidth: 0.5)
                }
            }
            // Only the surface casts a shadow onto the card behind it.
            .shadow(color: .black.opacity(isDark ? 0.38 : 0.22), radius: depth == 1 ? 4 : 3, y: -2)
        }
    }

    @ViewBuilder
    private func overviewCardSurface(_ content: Content, cornerRadius: CGFloat, selected: Bool, accent: Color) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let border = selected
            ? accent
            : (isDark ? Color.white.opacity(increaseContrast ? 0.28 : 0.16) : Color.black.opacity(increaseContrast ? 0.24 : 0.14))
        let lineWidth: CGFloat = selected ? 2 : (increaseContrast ? 1 : 0.75)

        if reduceTransparency {
            content
                .background {
                    shape.fill(isDark ? Color(white: selected ? 0.20 : 0.15) : Color.white.opacity(selected ? 0.98 : 0.92))
                    if selected {
                        shape.fill(LinearGradient(colors: [accent.opacity(isDark ? 0.22 : 0.15), accent.opacity(0.05)],
                                                  startPoint: .top, endPoint: .bottom))
                    }
                }
                .overlay { shape.strokeBorder(border, lineWidth: lineWidth) }
                .shadow(color: selected ? accent.opacity(isDark ? 0.45 : 0.28) : .black.opacity(isDark ? 0.45 : 0.16),
                        radius: selected ? 22 : 12, y: selected ? 2 : 6)
        } else if appearance.style == .glass {
            content
                .glassEffect(selected ? .regular.tint(accent.opacity(0.20)) : .regular, in: .rect(cornerRadius: cornerRadius))
                .overlay { shape.strokeBorder(border, lineWidth: lineWidth) }
                .shadow(color: selected ? accent.opacity(isDark ? 0.45 : 0.28) : .black.opacity(isDark ? 0.36 : 0.12),
                        radius: selected ? 22 : 12, y: selected ? 2 : 6)
        } else {
            content
                .background {
                    shape.fill(isDark ? Color(white: 0.16).opacity(selected ? 0.90 : 0.74)
                                      : Color.white.opacity(selected ? 0.94 : 0.84))
                    if selected {
                        shape.fill(LinearGradient(colors: [accent.opacity(isDark ? 0.22 : 0.16), accent.opacity(isDark ? 0.06 : 0.04)],
                                                  startPoint: .top, endPoint: .bottom))
                    }
                }
                .overlay { shape.strokeBorder(border, lineWidth: lineWidth) }
                .shadow(color: selected ? accent.opacity(isDark ? 0.48 : 0.30) : .black.opacity(isDark ? 0.45 : 0.16),
                        radius: selected ? 24 : 14, y: selected ? 0 : 7)
        }
    }

    @ViewBuilder
    private func deckFanCardSurface(_ content: Content, cornerRadius: CGFloat, selected: Bool, accent: Color) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let border = selected
            ? accent
            : (isDark ? Color.white.opacity(increaseContrast ? 0.32 : 0.18) : Color.black.opacity(increaseContrast ? 0.26 : 0.14))
        let lineWidth: CGFloat = selected ? 2 : (increaseContrast ? 1 : 0.75)

        if reduceTransparency {
            content
                .background {
                    shape.fill(isDark ? Color(white: selected ? 0.21 : 0.15) : Color.white.opacity(selected ? 0.98 : 0.93))
                    if selected {
                        shape.fill(LinearGradient(colors: [accent.opacity(isDark ? 0.22 : 0.15), accent.opacity(0.05)],
                                                  startPoint: .top, endPoint: .bottom))
                    }
                }
                .overlay { shape.strokeBorder(border, lineWidth: lineWidth) }
                .shadow(color: selected ? accent.opacity(isDark ? 0.45 : 0.28) : .black.opacity(isDark ? 0.45 : 0.16),
                        radius: selected ? 24 : 14, y: selected ? 4 : 8)
        } else if appearance.style == .glass {
            content
                .glassEffect(selected ? .regular.tint(accent.opacity(0.18)) : .regular, in: .rect(cornerRadius: cornerRadius))
                .overlay { shape.strokeBorder(border, lineWidth: lineWidth) }
                .shadow(color: selected ? accent.opacity(isDark ? 0.45 : 0.28) : .black.opacity(isDark ? 0.36 : 0.14),
                        radius: selected ? 24 : 14, y: selected ? 4 : 8)
        } else {
            content
                .background {
                    shape.fill(isDark ? Color(white: 0.16).opacity(selected ? 0.92 : 0.78)
                                      : Color.white.opacity(selected ? 0.95 : 0.86))
                    if selected {
                        shape.fill(LinearGradient(colors: [accent.opacity(isDark ? 0.22 : 0.16), accent.opacity(isDark ? 0.06 : 0.04)],
                                                  startPoint: .top, endPoint: .bottom))
                    }
                }
                .overlay { shape.inset(by: 0.75).strokeBorder(classicInnerHighlightColor, lineWidth: 0.75) }
                .overlay { shape.strokeBorder(border, lineWidth: lineWidth) }
                .shadow(color: selected ? accent.opacity(isDark ? 0.48 : 0.30) : .black.opacity(isDark ? 0.45 : 0.16),
                        radius: selected ? 26 : 14, y: selected ? 2 : 8)
        }
    }

    private var opaqueSurfaceColor: Color {
        isDark ? Color(white: 0.13) : Color(white: 0.96)
    }

    private var opaqueBorderColor: Color {
        isDark ? Color.white.opacity(increaseContrast ? 0.38 : 0.26) : Color.black.opacity(increaseContrast ? 0.32 : 0.22)
    }

    private var classicBackingColor: Color {
        isDark ? Color(white: 0.11).opacity(increaseContrast ? 0.74 : 0.48)
               : Color(white: 0.98).opacity(increaseContrast ? 0.74 : 0.52)
    }

    private var classicOuterBorderColor: Color {
        isDark ? Color.white.opacity(increaseContrast ? 0.30 : 0.18)
               : Color.black.opacity(increaseContrast ? 0.24 : 0.14)
    }

    private var classicInnerHighlightColor: Color {
        isDark ? Color.white.opacity(0.08) : Color.white.opacity(0.55)
    }
}

/// Shared color & stroke tokens for `DeckBandView` so deck card edges match `StageAppearance`
/// without allocating per-card backdrop layers.
struct DeckSurfaceTokens {
    let isDark: Bool
    let reduceTransparency: Bool
    let increaseContrast: Bool
    let isGlass: Bool

    func depthShade(depth: Int, hovering: Bool) -> Color {
        let recession = hovering ? 0 : min(Double(depth), 4)
        return Color.black.opacity(recession * (isDark ? 0.065 : 0.038))
    }

    func hoverTint(accent: Color) -> Color {
        accent.opacity(isDark ? 0.11 : 0.08)
    }

    var borderColor: Color {
        if reduceTransparency || increaseContrast {
            return isDark ? Color.white.opacity(increaseContrast ? 0.38 : 0.24)
                          : Color.black.opacity(increaseContrast ? 0.32 : 0.20)
        }
        if isGlass {
            return isDark ? Color.white.opacity(0.18) : Color.black.opacity(0.12)
        }
        return isDark ? Color.white.opacity(0.18) : Color.black.opacity(0.14)
    }

    var borderWidth: CGFloat {
        increaseContrast ? 1.25 : 0.5
    }

    var innerHighlightColor: Color {
        if reduceTransparency || isGlass {
            return isDark ? Color.white.opacity(0.08) : Color.white.opacity(0.40)
        }
        return isDark ? Color.white.opacity(0.09) : Color.white.opacity(0.55)
    }

    var stepShadowColor: Color {
        Color.black.opacity(isDark ? 0.36 : 0.18)
    }

    var bandShadowColor: Color {
        Color.black.opacity(isDark ? 0.36 : 0.18)
    }

    var overflowFill: Color {
        isDark ? Color.white.opacity(0.04) : Color.black.opacity(0.035)
    }
}

/// Single unified backdrop shared across the entire `DeckBand` silhouette, eliminating per-card
/// `NSVisualEffectView` / `.glassEffect` stacking and compositor seams.
struct DeckBandBackdrop<Outline: Shape>: View {
    let outline: Outline
    @Environment(StageAppearance.self) private var appearance
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var envReduceTransparency
    @Environment(\.colorSchemeContrast) private var envContrast

    private var isDark: Bool { colorScheme == .dark }
    private var reduceTransparency: Bool { appearance.reduceTransparency || envReduceTransparency }
    private var increaseContrast: Bool { appearance.increaseContrast || envContrast == .increased }

    var body: some View {
        Group {
            if reduceTransparency {
                outline.fill(isDark ? Color(white: 0.13) : Color(white: 0.96))
            } else if appearance.style == .glass {
                Color.clear
                    .glassEffect(.regular, in: .rect(cornerRadius: DeckBandOutline.radius))
                    .clipShape(outline)
            } else {
                ZStack {
                    ClassicBackdropView(material: .popover, cornerRadius: 0, appearance: appearance.nsAppearance)
                    outline.fill(
                        isDark ? Color(white: 0.11).opacity(increaseContrast ? 0.74 : 0.48)
                               : Color(white: 0.98).opacity(increaseContrast ? 0.74 : 0.52)
                    )
                }
                .clipShape(outline)
            }
        }
    }
}
