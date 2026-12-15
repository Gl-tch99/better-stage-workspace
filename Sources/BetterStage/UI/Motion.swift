import AppKit
@preconcurrency import QuartzCore
import SwiftUI
import WorkspaceCore

enum Motion {
    static let select = Animation.spring(duration: 0.6, bounce: 0.15)
    static let drop = Animation.spring(duration: 0.5, bounce: 0.2)
    static let hover = Animation.spring(duration: 0.3, bounce: 0.08)
    static let press = Animation.spring(duration: 0.22, bounce: 0.35)
    static let fade = Animation.easeOut(duration: 0.28)
    static let reduced = Animation.easeInOut(duration: 0.16)
    static let deckFlip = Animation.spring(duration: 0.28, bounce: 0.04)
    static let deckFan = Animation.spring(duration: 0.36, bounce: 0.08)
    static let deckClose = Animation.spring(duration: 0.24, bounce: 0.0)
    static let deckCloseDuration: TimeInterval = 0.24
    static let deckCloseReducedDuration: TimeInterval = 0.08
    static let deckFadeOutDuration: TimeInterval = 0.12
    static let deckHandoffSafetyTimeout: TimeInterval = 0.45
    static let stagger = 0.04
    @MainActor static let glideTiming = CAMediaTimingFunction(controlPoints: 0.22, 1, 0.36, 1)

    static var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    static func animation(_ animation: Animation) -> Animation { reduceMotion ? reduced : animation }
}

final class SpringAction: NSObject, CAAction {
    private let duration: Double, bounce: Double
    init(duration: Double, bounce: Double) { self.duration = duration; self.bounce = bounce }

    @MainActor static let settle = SpringAction(duration: 0.5, bounce: 0.12)
    @MainActor static let pop = SpringAction(duration: 0.42, bounce: 0.22)
    @MainActor static let stretch = SpringAction(duration: 0.55, bounce: 0.3)
    @MainActor static let frameActions: [String: CAAction] = ["position": settle, "bounds": settle]

    func run(forKey event: String, object: Any, arguments: [AnyHashable: Any]?) {
        guard !Motion.reduceMotion, let layer = object as? CALayer,
              let from = layer.presentation()?.value(forKeyPath: event) else { return }
        let spring = CASpringAnimation(perceptualDuration: duration, bounce: bounce)
        spring.keyPath = event; spring.fromValue = from; spring.toValue = layer.value(forKeyPath: event)
        spring.duration = spring.settlingDuration
        layer.add(spring, forKey: event)
    }
}

struct PressableStyle: ButtonStyle {
    var scale: CGFloat
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.scaleEffect(configuration.isPressed ? scale : 1)
            .animation(Motion.press, value: configuration.isPressed)
    }
}

extension StageColor {
    var color: Color { Color(.sRGB, red: red, green: green, blue: blue) }
    var cgColor: CGColor { CGColor(srgbRed: red, green: green, blue: blue, alpha: 1) }
    var nsColor: NSColor { NSColor(srgbRed: red, green: green, blue: blue, alpha: 1) }
}
