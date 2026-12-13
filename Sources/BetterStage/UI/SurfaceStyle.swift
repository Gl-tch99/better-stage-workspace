import AppKit
import Observation
import SwiftUI
import WorkspaceCore

@MainActor @Observable
final class StageAppearance {
    static let shared = StageAppearance()
    var style: InterfaceStyle = .classic
    var container = ContainerSettings()
    var theme: Theme = .system
    var reduceTransparency: Bool
    var increaseContrast: Bool
    var effectiveIsDark: Bool
    @ObservationIgnored var onChange: (() -> Void)?
    @ObservationIgnored var onContainerChange: (() -> Void)?
    @ObservationIgnored private var accessibilityObserver: NSObjectProtocol?
    @ObservationIgnored private var appearanceObserver: NSKeyValueObservation?
    @ObservationIgnored private var observing = false

    init() {
        reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        increaseContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        effectiveIsDark = Self.resolveIsDark(theme: .system)
    }
    var nsAppearance: NSAppearance? { switch theme { case .system: nil; case .dark: NSAppearance(named: .darkAqua); case .light: NSAppearance(named: .aqua) } }

    func startObserving() {
        guard !observing else { return }; observing = true
        accessibilityObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.refreshSystemState() } }
        appearanceObserver = NSApp?.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in MainActor.assumeIsolated { self?.refreshSystemState() } }
        refreshSystemState()
    }
    func apply(theme: Theme, style: InterfaceStyle, container: ContainerSettings? = nil) {
        self.theme = theme; self.style = style
        if let container { self.container = container }
        NSApp?.appearance = nsAppearance; effectiveIsDark = Self.resolveIsDark(theme: theme); onChange?()
    }
    func applyContainer(_ container: ContainerSettings) { self.container = container; onContainerChange?() }
    func refreshSystemState() {
        reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        increaseContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        effectiveIsDark = Self.resolveIsDark(theme: theme); onChange?()
    }
    private static func resolveIsDark(theme: Theme) -> Bool {
        switch theme { case .dark: true; case .light: false; case .system: (NSApp as NSApplication?)?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua }
    }
}

struct ClassicBackdropView: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .popover, cornerRadius: CGFloat = 0, appearance: NSAppearance?
    private static var maskCache: [CGFloat: NSImage] = [:]
    final class Coordinator { var cornerRadius: CGFloat = -1 }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView(); v.blendingMode = .behindWindow; v.state = .active; v.material = material
        v.appearance = appearance; context.coordinator.cornerRadius = cornerRadius
        v.maskImage = cornerRadius > 0 ? Self.cachedMaskImage(cornerRadius: cornerRadius) : nil; return v
    }
    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        if view.material != material { view.material = material }; if view.appearance !== appearance { view.appearance = appearance }
        if context.coordinator.cornerRadius != cornerRadius { context.coordinator.cornerRadius = cornerRadius; view.maskImage = cornerRadius > 0 ? Self.cachedMaskImage(cornerRadius: cornerRadius) : nil }
    }
    static func cachedMaskImage(cornerRadius: CGFloat) -> NSImage {
        if let cached = maskCache[cornerRadius] { return cached }
        let side = cornerRadius * 2 + 4
        let img = NSImage(size: CGSize(width: side, height: side), flipped: false) { r in NSColor.black.setFill(); NSBezierPath(roundedRect: r, xRadius: cornerRadius, yRadius: cornerRadius).fill(); return true }
        img.capInsets = NSEdgeInsets(top: cornerRadius, left: cornerRadius, bottom: cornerRadius, right: cornerRadius); img.resizingMode = .stretch; maskCache[cornerRadius] = img; return img
    }
}

struct StageBackdropView: View {
    var accent: Color? = nil
    @Environment(StageAppearance.self) private var appearance; @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var envReduceTransparency
    var body: some View {
        let isDark = colorScheme == .dark
        ZStack {
            if appearance.reduceTransparency || envReduceTransparency {
                isDark ? Color(red: 0.06, green: 0.07, blue: 0.10) : Color(white: 0.90)
                if let accent {
                    RadialGradient(colors: [accent.opacity(isDark ? 0.12 : 0.08), .clear], center: UnitPoint(x: 0.5, y: 0.45), startRadius: 40, endRadius: 900)
                }
            } else {
                ClassicBackdropView(material: .fullScreenUI, appearance: NSAppearance(named: isDark ? .darkAqua : .aqua))
                RadialGradient(colors: isDark ? [.black.opacity(0.38), .black.opacity(0.80)] : [Color(white: 0.94).opacity(0.62), Color(white: 0.85).opacity(0.78)], center: UnitPoint(x: 0.5, y: 0.42), startRadius: 40, endRadius: 1100)
                if let accent {
                    RadialGradient(colors: [accent.opacity(isDark ? 0.14 : 0.09), .clear], center: UnitPoint(x: 0.5, y: 0.44), startRadius: 60, endRadius: 960)
                }
            }
        }.ignoresSafeArea()
    }
}

enum StageSurfaceRole {
    case floatingDock(cornerRadius: CGFloat, tint: Color? = nil), toast, popoverPanel(cornerRadius: CGFloat)
    case overviewCard(cornerRadius: CGFloat, selected: Bool, accent: Color), deckFanCard(cornerRadius: CGFloat, selected: Bool, accent: Color), fanLabel
}
extension View { func stageSurface(_ role: StageSurfaceRole) -> some View { modifier(StageSurfaceModifier(role: role)) } }

private struct StageSurfaceModifier: ViewModifier {
    let role: StageSurfaceRole; @Environment(StageAppearance.self) private var appearance; @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var envReduceTransparency; @Environment(\.colorSchemeContrast) private var envContrast
    private var isDark: Bool { colorScheme == .dark }
    private var reduceTransparency: Bool { appearance.reduceTransparency || envReduceTransparency }
    private var increaseContrast: Bool { appearance.increaseContrast || envContrast == .increased }

    func body(content: Content) -> some View {
        switch role {
        case .floatingDock(let r, let tint): chrome(content, shape: RoundedRectangle(cornerRadius: r, style: .continuous), cornerRadius: r, tint: tint)
        case .popoverPanel(let r): chrome(content, shape: RoundedRectangle(cornerRadius: r, style: .continuous), cornerRadius: r, tint: nil)
        case .fanLabel: chrome(content, shape: RoundedRectangle(cornerRadius: 16, style: .continuous), cornerRadius: 16, tint: nil)
        case .toast: chrome(content, shape: Capsule(), cornerRadius: 0, tint: nil)
        case .overviewCard(let r, let sel, let acc): card(content, r: r, selected: sel, accent: acc, isFan: false, shadowY: sel ? 2 : 6, classicY: sel ? 0 : 7)
        case .deckFanCard(let r, let sel, let acc): card(content, r: r, selected: sel, accent: acc, isFan: true, shadowY: sel ? 4 : 8, classicY: sel ? 2 : 8)
        }
    }

    @ViewBuilder
    private func chrome<S: InsettableShape>(_ content: Content, shape: S, cornerRadius: CGFloat, tint: Color?) -> some View {
        if reduceTransparency {
            let border = isDark ? Color.white.opacity(increaseContrast ? 0.38 : 0.26) : Color.black.opacity(increaseContrast ? 0.32 : 0.22)
            content.background { shape.fill(Color(white: isDark ? 0.13 : 0.96)); if let tint { shape.fill(tint.opacity(isDark ? 0.24 : 0.18)) } }
                .overlay { shape.strokeBorder(border, lineWidth: increaseContrast ? 1.5 : 1) }.shadow(color: .black.opacity(isDark ? 0.42 : 0.18), radius: 10, y: 3)
        } else if appearance.style == .glass {
            content.glassEffect(tint.map { .regular.tint($0) } ?? .regular, in: shape)
                .overlay { if increaseContrast { shape.strokeBorder(isDark ? Color.white.opacity(0.32) : Color.black.opacity(0.26), lineWidth: 1) } }
        } else {
            let bg = Color(white: isDark ? 0.11 : 0.98).opacity(increaseContrast ? 0.74 : (isDark ? 0.48 : 0.52))
            let border = (isDark ? Color.white : .black).opacity(increaseContrast ? (isDark ? 0.30 : 0.24) : (isDark ? 0.18 : 0.14))
            content.background {
                let b = ClassicBackdropView(material: .popover, cornerRadius: cornerRadius, appearance: appearance.nsAppearance)
                b.clipShape(shape); shape.fill(bg); if let tint { shape.fill(tint.opacity(isDark ? 0.18 : 0.14)) }
            }.overlay { shape.strokeBorder(border, lineWidth: increaseContrast ? 1.25 : 1) }
                .overlay { shape.inset(by: 1).strokeBorder(Color.white.opacity(isDark ? 0.08 : 0.55), lineWidth: 0.75) }
                .shadow(color: .black.opacity(isDark ? 0.40 : 0.18), radius: 10, y: 3)
        }
    }

    @ViewBuilder
    private func card(_ content: Content, r: CGFloat, selected: Bool, accent: Color, isFan: Bool, shadowY: CGFloat, classicY: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: r, style: .continuous)
        let edge = Group {
            if isFan && selected {
                shape.stroke(accent.opacity(increaseContrast ? 1 : 0.85), lineWidth: increaseContrast ? 12 : 8)
                    .blur(radius: 6)
            } else {
                let border = selected ? accent : (isDark ? Color.white.opacity(increaseContrast ? 0.30 : 0.17) : Color.black.opacity(increaseContrast ? 0.25 : 0.14))
                shape.strokeBorder(border, lineWidth: selected ? 2 : (increaseContrast ? 1 : 0.75))
            }
        }.allowsHitTesting(false)
        let selGrad = LinearGradient(colors: [accent.opacity(isDark ? 0.22 : 0.15), accent.opacity(0.05)], startPoint: .top, endPoint: .bottom)
        if !reduceTransparency && appearance.style == .glass {
            content.glassEffect(selected ? .regular.tint(accent.opacity(0.19)) : .regular, in: .rect(cornerRadius: r)).overlay { edge }
                .shadow(color: selected ? accent.opacity(isDark ? 0.45 : 0.28) : .black.opacity(isDark ? 0.36 : 0.13), radius: selected ? 23 : 13, y: shadowY)
        } else {
            let fill: Color = if reduceTransparency {
                isDark ? Color(white: selected ? 0.20 : 0.15) : Color.white.opacity(selected ? 0.98 : 0.92)
            } else if isFan {
                isDark ? Color(white: 0.16).opacity(selected ? 0.91 : 0.76) : Color.white.opacity(selected ? 0.95 : 0.85)
            } else {
                isDark
                    ? Color(white: 0.14).opacity(selected ? (increaseContrast ? 0.78 : 0.60) : (increaseContrast ? 0.66 : 0.46))
                    : Color.white.opacity(selected ? (increaseContrast ? 0.90 : 0.74) : (increaseContrast ? 0.80 : 0.60))
            }
            content.background { shape.fill(fill); if selected { shape.fill(selGrad) } }
                .overlay { if !reduceTransparency && !selected { shape.inset(by: 0.75).strokeBorder(Color.white.opacity(isDark ? 0.10 : 0.55), lineWidth: 0.75) } }
                .overlay { edge }
                .shadow(color: selected ? accent.opacity(isDark ? 0.45 : 0.28) : .black.opacity(isDark ? 0.45 : 0.16), radius: selected ? (reduceTransparency ? 23 : 25) : (reduceTransparency ? 13 : 14), y: reduceTransparency ? shadowY : classicY)
        }
    }
}

struct DeckSurfaceTokens {
    let isDark: Bool, reduceTransparency: Bool, increaseContrast: Bool, isGlass: Bool
    func depthShade(depth: Int, hovering: Bool) -> Color { Color.black.opacity((hovering ? 0 : min(Double(depth), 4)) * (isDark ? 0.065 : 0.038)) }
    func hoverTint(accent: Color) -> Color { accent.opacity(isDark ? 0.11 : 0.08) }
    var borderColor: Color {
        let base: Double = (reduceTransparency || increaseContrast) ? (isDark ? (increaseContrast ? 0.38 : 0.24) : (increaseContrast ? 0.32 : 0.20)) : (isDark ? 0.18 : (isGlass ? 0.12 : 0.14))
        return (isDark ? Color.white : .black).opacity(base)
    }
    var borderWidth: CGFloat { increaseContrast ? 1.25 : 0.5 }
    var innerHighlightColor: Color { Color.white.opacity(isDark ? (reduceTransparency || isGlass ? 0.08 : 0.09) : (reduceTransparency || isGlass ? 0.40 : 0.55)) }
    var stepShadowColor: Color { Color.black.opacity(isDark ? 0.36 : 0.18) }; var bandShadowColor: Color { stepShadowColor }
    var overflowFill: Color { (isDark ? Color.white : .black).opacity(isDark ? 0.04 : 0.035) }
}

struct DeckBandBackdrop<Outline: Shape>: View {
    let outline: Outline; @Environment(StageAppearance.self) private var appearance; @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var envReduceTransparency; @Environment(\.colorSchemeContrast) private var envContrast
    var body: some View {
        let isDark = colorScheme == .dark, rt = appearance.reduceTransparency || envReduceTransparency, hc = appearance.increaseContrast || envContrast == .increased
        if rt { outline.fill(Color(white: isDark ? 0.13 : 0.96)) }
        else if appearance.style == .glass { Color.clear.glassEffect(.regular, in: .rect(cornerRadius: DeckBandOutline.radius)).clipShape(outline) }
        else {
            ZStack { ClassicBackdropView(material: .popover, appearance: appearance.nsAppearance); outline.fill(Color(white: isDark ? 0.11 : 0.98).opacity(hc ? 0.74 : (isDark ? 0.48 : 0.52))) }.clipShape(outline)
        }
    }
}
