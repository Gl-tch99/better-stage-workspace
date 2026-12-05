import AppKit
import WorkspaceCore

/// A frosted workspace surface behind the app windows. The live desktop samples
/// behind its panel, while the demo samples its wallpaper within the same window.
@MainActor
final class WorkspaceGlassView: NSView {
    private static let cornerRadius: CGFloat = 28
    private let effect = NSVisualEffectView()
    private let tint = NSView()
    private let sheen = CAGradientLayer()
    private let stageAppearance: StageAppearance
    private var workspaceColor: StageColor?

    init(appearance: StageAppearance, blendingMode: NSVisualEffectView.BlendingMode) {
        stageAppearance = appearance
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.cornerCurve = .continuous
        effect.blendingMode = blendingMode
        effect.material = .popover
        effect.state = .active
        effect.maskImage = ClassicBackdropView.cachedMaskImage(cornerRadius: Self.cornerRadius)
        sheen.startPoint = CGPoint(x: 0.2, y: 1)
        sheen.endPoint = CGPoint(x: 0.8, y: 0)
        tint.layer = sheen
        tint.wantsLayer = true
        for view in [effect, tint] {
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
            layer?.cornerRadius = min(Self.cornerRadius, min(frame.width, frame.height) / 2)
        }
        if workspaceColor != color {
            workspaceColor = color
            updateAppearance()
        }
    }

    func updateAppearance() {
        guard let workspaceColor else { return }
        appearance = stageAppearance.nsAppearance
        let opaque = stageAppearance.reduceTransparency
        effect.isHidden = opaque
        effect.alphaValue = stageAppearance.increaseContrast ? 0.88 : 0.60
        sheen.colors = opaque ? nil : [NSColor.white.withAlphaComponent(0.22).cgColor,
                                       NSColor.white.withAlphaComponent(0.04).cgColor,
                                       NSColor.black.withAlphaComponent(0.06).cgColor]
        let color = workspaceColor.nsColor
        if opaque {
            let white: CGFloat = stageAppearance.effectiveIsDark ? 0.14 : 0.95
            let base = NSColor(srgbRed: white - 0.01, green: white, blue: white + 0.01, alpha: 1)
            tint.layer?.backgroundColor = (base.blended(withFraction: 0.13, of: color) ?? base).cgColor
        } else {
            tint.layer?.backgroundColor = color.withAlphaComponent(stageAppearance.increaseContrast ? 0.26 : 0.16).cgColor
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
