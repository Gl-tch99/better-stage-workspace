import AppKit
import WorkspaceCore

@MainActor
final class WorkspaceGlassView: NSView {
    private static let cornerRadius: CGFloat = 28
    private let effect = NSGlassEffectView(), classicEffect = NSVisualEffectView()
    private let tint = NSView(), sheen = CAGradientLayer(), stageAppearance: StageAppearance
    private var workspaceColor: StageColor?, currentCornerRadius: CGFloat = 0

    init(appearance: StageAppearance, blendingMode: NSVisualEffectView.BlendingMode = .behindWindow) {
        stageAppearance = appearance
        super.init(frame: .zero)
        wantsLayer = true; layer?.masksToBounds = true; layer?.cornerCurve = .continuous
        effect.style = .regular
        classicEffect.blendingMode = blendingMode; classicEffect.material = .popover; classicEffect.state = .active
        classicEffect.isHidden = true
        sheen.startPoint = CGPoint(x: 0.2, y: 1); sheen.endPoint = CGPoint(x: 0.8, y: 0)
        tint.layer = sheen; tint.wantsLayer = true
        for view in [effect, classicEffect, tint] {
            view.frame = bounds; view.autoresizingMask = [.width, .height]; addSubview(view)
        }
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func update(frame: CGRect, color: StageColor) {
        var radiusChanged = false
        if self.frame != frame {
            self.frame = frame
            let radius = min(Self.cornerRadius, min(frame.width, frame.height) / 2)
            radiusChanged = currentCornerRadius != radius
            currentCornerRadius = radius
            effect.cornerRadius = radius; layer?.cornerRadius = radius
        }
        if workspaceColor != color { workspaceColor = color; updateAppearance() }
        else if radiusChanged, !classicEffect.isHidden { updateClassicMask() }
    }

    func updateAppearance() {
        guard let workspaceColor else { return }
        appearance = stageAppearance.nsAppearance
        let cfg = stageAppearance.container.clamped
        let opacity = CGFloat(cfg.opacity), blur = CGFloat(cfg.blur)
        let transparent = cfg.isTransparent
        let opaque = !transparent && (stageAppearance.reduceTransparency || cfg.isOpaque)

        if transparent {
            isHidden = true
            effect.isHidden = true; classicEffect.isHidden = true; tint.isHidden = true
            sheen.colors = nil; tint.layer?.backgroundColor = nil
            return
        }

        isHidden = false; tint.isHidden = false
        let color = workspaceColor.nsColor
        let white: CGFloat = stageAppearance.effectiveIsDark ? 0.14 : 0.95
        let base = NSColor(srgbRed: white - 0.01, green: white, blue: white + 0.01, alpha: 1)
        let solid = base.blended(withFraction: 0.13, of: color) ?? base

        if opaque {
            effect.isHidden = true; classicEffect.isHidden = true
            sheen.colors = nil
            tint.layer?.backgroundColor = solid.cgColor
            return
        }

        if blur <= 0.001 {
            effect.isHidden = true; classicEffect.isHidden = true
        } else if cfg.style == .glass {
            classicEffect.isHidden = true
            effect.isHidden = false; effect.style = .regular; effect.alphaValue = blur
        } else {
            effect.isHidden = true
            classicEffect.isHidden = false; classicEffect.appearance = stageAppearance.nsAppearance; classicEffect.alphaValue = blur
            updateClassicMask()
        }

        let sheenFactor = (cfg.style == .glass && blur > 0.001) ? blur * max(0, 1 - max(0, (opacity - 0.16) / 0.84)) : 0
        sheen.colors = sheenFactor > 0.001 ? [
            NSColor.white.withAlphaComponent(0.22 * sheenFactor).cgColor,
            NSColor.white.withAlphaComponent(0.04 * sheenFactor).cgColor,
            NSColor.black.withAlphaComponent(0.06 * sheenFactor).cgColor,
        ] : nil

        if opacity <= 0.001 {
            tint.layer?.backgroundColor = nil
        } else {
            let mix = min(1, max(0, (opacity - 0.25) / 0.75))
            let blended = mix > 0 ? (color.blended(withFraction: mix, of: solid) ?? solid) : color
            let effectiveAlpha = stageAppearance.increaseContrast ? min(1, opacity + 0.10) : opacity
            tint.layer?.backgroundColor = blended.withAlphaComponent(effectiveAlpha).cgColor
        }
    }

    private func updateClassicMask() {
        classicEffect.maskImage = currentCornerRadius > 0 ? ClassicBackdropView.cachedMaskImage(cornerRadius: currentCornerRadius) : nil
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
