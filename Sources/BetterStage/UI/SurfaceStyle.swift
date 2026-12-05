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
    case deckTab(topRadius: CGFloat, depth: Int, hovering: Bool)
    case overviewCard(cornerRadius: CGFloat, selected: Bool, accent: Color)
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
        case .deckTab(let topRadius, let depth, let hovering):
            deckTabSurface(content, topRadius: topRadius, depth: depth, hovering: hovering)
        case .overviewCard(let radius, let selected, let accent):
            overviewCardSurface(content, cornerRadius: radius, selected: selected, accent: accent)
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
    private func deckTabSurface(_ content: Content, topRadius: CGFloat, depth: Int, hovering: Bool) -> some View {
        let shape = UnevenRoundedRectangle(topLeadingRadius: topRadius, topTrailingRadius: topRadius, style: .continuous)
        let depthDim = (!hovering && depth > 1)
            ? Color.black.opacity(isDark ? min(0.08 * Double(depth - 1), 0.28) : min(0.05 * Double(depth - 1), 0.16))
            : Color.clear
        if reduceTransparency {
            content
                .background {
                    shape.fill(opaqueSurfaceColor)
                    shape.fill(depthDim)
                }
                .overlay {
                    shape.strokeBorder(
                        isDark ? Color.white.opacity(hovering ? 0.36 : 0.22) : Color.black.opacity(hovering ? 0.30 : 0.18),
                        lineWidth: increaseContrast ? 1.25 : 0.75
                    )
                }
                .shadow(color: .black.opacity(isDark ? 0.30 : 0.14), radius: 4, y: -1)
        } else if appearance.style == .glass {
            content
                .glassEffect(.regular, in: shape)
                .background { shape.fill(depthDim) }
                .overlay {
                    shape.strokeBorder(
                        isDark ? Color.white.opacity(hovering ? 0.30 : 0.15) : Color.black.opacity(hovering ? 0.22 : 0.11),
                        lineWidth: increaseContrast ? 1.0 : 0.75
                    )
                }
        } else {
            content
                .background {
                    ClassicBackdropView(material: .popover, cornerRadius: 0, appearance: appearance.nsAppearance)
                        .clipShape(shape)
                    shape.fill(classicBackingColor)
                    shape.fill(depthDim)
                }
                .overlay {
                    shape.strokeBorder(
                        isDark ? Color.white.opacity(hovering ? 0.28 : 0.16) : Color.black.opacity(hovering ? 0.24 : 0.13),
                        lineWidth: increaseContrast ? 1.0 : 0.75
                    )
                }
                .shadow(color: .black.opacity(isDark ? 0.28 : 0.14), radius: 4, y: -1)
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
