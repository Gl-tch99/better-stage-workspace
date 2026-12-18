import AppKit
import QuartzCore
import WorkspaceCore

@MainActor
final class WorkspaceGlassView: NSView {
    private static let cornerRadius: CGFloat = 28
    private let effect = NSGlassEffectView(), glassContent = NSView(), fallbackSurface = NSView()
    private let stageAppearance: StageAppearance
    private var workspaceColor: StageColor?, currentCornerRadius: CGFloat = 0

    init(appearance: StageAppearance) {
        stageAppearance = appearance
        super.init(frame: .zero)
        wantsLayer = true
        effect.style = .clear
        glassContent.wantsLayer = true
        glassContent.layer?.masksToBounds = true
        glassContent.layer?.cornerCurve = .continuous
        effect.contentView = glassContent

        fallbackSurface.wantsLayer = true
        fallbackSurface.layer?.masksToBounds = true
        fallbackSurface.layer?.cornerCurve = .continuous
        fallbackSurface.isHidden = true

        for view in [effect, fallbackSurface] {
            view.frame = bounds
            view.autoresizingMask = [.width, .height]
            addSubview(view)
        }
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func update(frame: CGRect, color: StageColor) {
        if self.frame != frame {
            self.frame = frame
            let radius = min(Self.cornerRadius, min(frame.width, frame.height) / 2)
            if currentCornerRadius != radius {
                currentCornerRadius = radius
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                effect.cornerRadius = radius
                glassContent.layer?.cornerRadius = radius
                fallbackSurface.layer?.cornerRadius = radius
                CATransaction.commit()
            }
        }
        if workspaceColor != color {
            workspaceColor = color
            updateAppearance()
        }
    }

    func updateAppearance() {
        guard let workspaceColor else { return }
        appearance = stageAppearance.nsAppearance
        let cfg = stageAppearance.container.clamped
        let opacity = CGFloat(cfg.opacity), blur = CGFloat(cfg.blur)
        let isDark = stageAppearance.effectiveIsDark, hc = stageAppearance.increaseContrast
        let transparent = cfg.isTransparent
        let opaque = !transparent && (stageAppearance.reduceTransparency || cfg.isOpaque)

        let wsColor = workspaceColor.nsColor
        let solidWhite: CGFloat = isDark ? 0.12 : 0.95
        let neutralSolid = NSColor(srgbRed: solidWhite - 0.006, green: solidWhite, blue: solidWhite + 0.01, alpha: 1)
        let solid = neutralSolid.blended(withFraction: 0.10, of: wsColor) ?? neutralSolid
        let neutralGlass = isDark ? NSColor(srgbRed: 0.07, green: 0.08, blue: 0.10, alpha: 1) : NSColor(srgbRed: 0.97, green: 0.975, blue: 0.985, alpha: 1)
        let glassBaseTint = neutralGlass.blended(withFraction: isDark ? 0.22 : 0.18, of: wsColor) ?? neutralGlass
        let highMix = min(1, max(0, (opacity - 0.35) / 0.65))
        let tintedColor = highMix > 0 ? (glassBaseTint.blended(withFraction: highMix, of: solid) ?? solid) : glassBaseTint

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        if transparent {
            isHidden = true
            effect.isHidden = true
            fallbackSurface.isHidden = true
            clearEffectStyling()
            clearFallbackStyling()
            return
        }

        isHidden = false

        if opaque {
            effect.isHidden = true
            clearEffectStyling()
            fallbackSurface.isHidden = false
            fallbackSurface.layer?.backgroundColor = solid.cgColor
            fallbackSurface.layer?.borderWidth = hc ? 1.5 : 0
            fallbackSurface.layer?.borderColor = hc ? (isDark ? NSColor.white.withAlphaComponent(0.32) : NSColor.black.withAlphaComponent(0.24)).cgColor : nil
            return
        }

        if blur <= 0.001 {
            effect.isHidden = true
            clearEffectStyling()
            fallbackSurface.isHidden = false
            let effectiveAlpha = hc ? min(1, opacity + 0.10) : opacity
            fallbackSurface.layer?.backgroundColor = tintedColor.withAlphaComponent(effectiveAlpha).cgColor
            fallbackSurface.layer?.borderWidth = hc ? 1.0 : 0.5
            fallbackSurface.layer?.borderColor = (isDark ? NSColor.white.withAlphaComponent(hc ? 0.28 : 0.10) : NSColor.black.withAlphaComponent(hc ? 0.22 : 0.08)).cgColor
            return
        }

        fallbackSurface.isHidden = true
        clearFallbackStyling()
        effect.isHidden = false
        effect.alphaValue = 1.0
        effect.style = (cfg.style == .glass) ? .clear : .regular
        effect.appearance = stageAppearance.nsAppearance

        if opacity <= 0.001 {
            effect.tintColor = hc ? neutralGlass.withAlphaComponent(isDark ? 0.14 : 0.12) : nil
        } else {
            let styleScale: CGFloat = (cfg.style == .glass) ? 0.72 : 0.88
            let mappedOpacity = min(1, pow(opacity, 1.05) * styleScale + max(0, opacity - 0.55) * (1 - styleScale) / 0.45)
            let effectiveTintAlpha = hc ? min(1, mappedOpacity + 0.10) : mappedOpacity
            effect.tintColor = tintedColor.withAlphaComponent(effectiveTintAlpha)
        }

        let maxVeil: CGFloat = (cfg.style == .glass) ? (isDark ? 0.06 : 0.08) : (isDark ? 0.16 : 0.20)
        let veilTaper = max(0, 1 - opacity * 0.75)
        let veilAlpha = maxVeil * blur * veilTaper
        glassContent.layer?.backgroundColor = veilAlpha > 0.001 ? neutralGlass.withAlphaComponent(veilAlpha).cgColor : nil

        let rimWidth: CGFloat = hc ? 1.0 : 0.5
        let baseRimAlpha: CGFloat = isDark ? (cfg.style == .glass ? 0.14 : 0.12) : (cfg.style == .glass ? 0.28 : 0.22)
        let rimAlpha = hc ? (isDark ? 0.32 : 0.26) : (baseRimAlpha * (0.35 + 0.65 * blur))
        glassContent.layer?.borderWidth = rimWidth
        glassContent.layer?.borderColor = (isDark ? NSColor.white : (hc ? NSColor.black : NSColor.white)).withAlphaComponent(rimAlpha).cgColor
    }

    private func clearEffectStyling() {
        effect.tintColor = nil
        glassContent.layer?.backgroundColor = nil
        glassContent.layer?.borderWidth = 0
        glassContent.layer?.borderColor = nil
    }

    private func clearFallbackStyling() {
        fallbackSurface.layer?.backgroundColor = nil
        fallbackSurface.layer?.borderWidth = 0
        fallbackSurface.layer?.borderColor = nil
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Stepped Liquid Glass highlight container rendered behind the focused tiled window.
@MainActor
final class TileFocusContainerView: NSView {
    private static let cornerRadius: CGFloat = 12 + StageGeometry.focusedTilePadding
    private let effect = NSGlassEffectView(), glassContent = NSView(), fallbackSurface = NSView()
    private let stageAppearance: StageAppearance
    private var workspaceColor: StageColor?, currentCornerRadius: CGFloat = 0, isAnimatingFrame = false
    private(set) var targetFrame: CGRect?

    init(appearance: StageAppearance) {
        stageAppearance = appearance
        super.init(frame: .zero)
        wantsLayer = true
        effect.style = .regular
        glassContent.wantsLayer = true
        glassContent.layer?.masksToBounds = true
        glassContent.layer?.cornerCurve = .continuous
        effect.contentView = glassContent

        fallbackSurface.wantsLayer = true
        fallbackSurface.layer?.masksToBounds = true
        fallbackSurface.layer?.cornerCurve = .continuous
        fallbackSurface.isHidden = true

        for view in [effect, fallbackSurface] {
            view.frame = bounds
            view.autoresizingMask = [.width, .height]
            addSubview(view)
        }
        isHidden = true
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func update(frame: CGRect?, color: StageColor, animated: Bool) {
        guard let frame else {
            if isAnimatingFrame { cancelFrameAnimation(to: self.frame) }
            targetFrame = nil
            isHidden = true
            return
        }
        if workspaceColor != color {
            workspaceColor = color
            updateAppearance()
        }
        let radius = min(Self.cornerRadius, min(frame.width, frame.height) / 2)
        applyCornerRadius(radius)
        if !isHidden, targetFrame == frame {
            if !animated, isAnimatingFrame { cancelFrameAnimation(to: frame) }
            return
        }
        let shouldAnimate = animated && !isHidden && !Motion.reduceMotion && targetFrame != frame
        targetFrame = frame
        if isHidden { isHidden = false }
        if shouldAnimate {
            isAnimatingFrame = true
            let expected = frame
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.22
                ctx.timingFunction = Motion.glideTiming
                ctx.allowsImplicitAnimation = true
                self.animator().frame = frame
            } completionHandler: { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.targetFrame == expected else { return }
                    self.isAnimatingFrame = false
                }
            }
        } else {
            cancelFrameAnimation(to: frame)
        }
    }

    private func cancelFrameAnimation(to frame: CGRect) {
        if isAnimatingFrame {
            isAnimatingFrame = false
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0
                self.animator().frame = frame
            }
            layer?.removeAllAnimations()
            effect.layer?.removeAllAnimations()
            fallbackSurface.layer?.removeAllAnimations()
        }
        if self.frame != frame { self.frame = frame }
    }

    func updateAppearance() {
        guard let workspaceColor else { return }
        appearance = stageAppearance.nsAppearance
        let cfg = stageAppearance.container.clamped
        let isDark = stageAppearance.effectiveIsDark, hc = stageAppearance.increaseContrast
        let opaque = stageAppearance.reduceTransparency || cfg.isOpaque
        let wsColor = workspaceColor.nsColor
        let neutralSurface = isDark
            ? NSColor(srgbRed: 0.18, green: 0.19, blue: 0.22, alpha: 1)
            : NSColor(srgbRed: 0.99, green: 0.99, blue: 1.0, alpha: 1)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        if opaque {
            effect.isHidden = true
            clearEffectStyling()
            fallbackSurface.isHidden = false
            let base = neutralSurface.blended(withFraction: isDark ? 0.22 : 0.16, of: wsColor) ?? neutralSurface
            fallbackSurface.layer?.backgroundColor = base.cgColor
            fallbackSurface.layer?.borderWidth = hc ? 2.0 : 1.5
            fallbackSurface.layer?.borderColor = wsColor.withAlphaComponent(hc ? 0.95 : (isDark ? 0.72 : 0.65)).cgColor
            return
        }

        if !cfg.isTransparent && cfg.blur <= 0.001 {
            effect.isHidden = true
            clearEffectStyling()
            fallbackSurface.isHidden = false
            let base = neutralSurface.blended(withFraction: isDark ? 0.30 : 0.22, of: wsColor) ?? neutralSurface
            let alpha = min(0.85, max(CGFloat(cfg.opacity) + 0.22, isDark ? 0.42 : 0.46))
            fallbackSurface.layer?.backgroundColor = base.withAlphaComponent(hc ? min(0.95, alpha + 0.12) : alpha).cgColor
            fallbackSurface.layer?.borderWidth = hc ? 1.75 : 1.25
            fallbackSurface.layer?.borderColor = wsColor.withAlphaComponent(hc ? 0.92 : (isDark ? 0.70 : 0.62)).cgColor
            return
        }

        fallbackSurface.isHidden = true
        clearFallbackStyling()
        effect.isHidden = false
        effect.alphaValue = 1.0
        effect.style = .regular
        effect.appearance = stageAppearance.nsAppearance

        let tintAlpha: CGFloat = cfg.isTransparent
            ? (isDark ? 0.28 : 0.22)
            : min(0.65, CGFloat(cfg.opacity) + (isDark ? 0.22 : 0.18))
        let lifted = neutralSurface.blended(withFraction: isDark ? 0.42 : 0.34, of: wsColor) ?? wsColor
        effect.tintColor = lifted.withAlphaComponent(hc ? min(0.82, tintAlpha + 0.14) : tintAlpha)

        glassContent.layer?.backgroundColor = NSColor.white.withAlphaComponent(isDark ? 0.09 : 0.24).cgColor
        glassContent.layer?.borderWidth = hc ? 1.75 : 1.25
        glassContent.layer?.borderColor = wsColor.withAlphaComponent(hc ? 0.92 : (isDark ? 0.70 : 0.62)).cgColor
    }

    private func applyCornerRadius(_ radius: CGFloat) {
        guard abs(currentCornerRadius - radius) > 0.01 else { return }
        currentCornerRadius = radius
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        effect.cornerRadius = radius
        glassContent.layer?.cornerRadius = radius
        fallbackSurface.layer?.cornerRadius = radius
        CATransaction.commit()
    }

    private func clearEffectStyling() {
        effect.tintColor = nil
        glassContent.layer?.backgroundColor = nil
        glassContent.layer?.borderWidth = 0
        glassContent.layer?.borderColor = nil
    }

    private func clearFallbackStyling() {
        fallbackSurface.layer?.backgroundColor = nil
        fallbackSurface.layer?.borderWidth = 0
        fallbackSurface.layer?.borderColor = nil
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
