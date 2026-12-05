import AppKit
import QuartzCore
import SwiftUI
import WorkspaceCore

/// The motion vocabulary: smooth deceleration for anything that travels, a spring with a little
/// bounce for the moment something lands, and plain fades when the system asks for reduced motion.
enum Motion {
    /// The light gliding to another card and cards lifting: lands with a trace of overshoot.
    static let select = Animation.spring(duration: 0.6, bounce: 0.15)
    /// The shelf dropping down, menu bar marks stretching.
    static let drop = Animation.spring(duration: 0.5, bounce: 0.2)
    /// Cards answering the pointer.
    static let hover = Animation.spring(duration: 0.3, bounce: 0.08)
    static let press = Animation.spring(duration: 0.22, bounce: 0.35)
    static let fade = Animation.easeOut(duration: 0.28)
    static let reduced = Animation.easeInOut(duration: 0.16)
    /// Deck band card flip: crisp deceleration with minimal overshoot for rapid key presses.
    static let deckFlip = Animation.spring(duration: 0.28, bounce: 0.04)
    /// Deck fan spread & browse carousel.
    static let deckFan = Animation.spring(duration: 0.36, bounce: 0.08)
    /// Deck fan card settling back to the front window frame.
    static let deckClose = Animation.spring(duration: 0.24, bounce: 0.0)
    static let deckCloseDuration: TimeInterval = 0.24
    static let deckCloseReducedDuration: TimeInterval = 0.08
    static let deckFadeOutDuration: TimeInterval = 0.12
    static let deckHandoffSafetyTimeout: TimeInterval = 0.45
    /// Delay between consecutive cards rising into the overview.
    static let stagger = 0.04

    /// Smooth deceleration for travelling, the CSS-style cubic-bezier(.22, 1, .36, 1).
    static let glideTiming = CAMediaTimingFunction(controlPoints: 0.22, 1, 0.36, 1)
    static let glideDuration: CFTimeInterval = 0.6

    static var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    static func animation(_ animation: Animation) -> Animation { reduceMotion ? reduced : animation }
}

/// Moves of layers settle with a spring instead of a fixed curve, the same feel as the SwiftUI
/// motion, and an interrupted move carries on from where it was. Runs only in transactions with
/// actions enabled.
final class SpringAction: NSObject, CAAction {
    private let duration: Double
    private let bounce: Double

    init(duration: Double, bounce: Double) {
        self.duration = duration
        self.bounce = bounce
    }

    static let settle = SpringAction(duration: 0.5, bounce: 0.12)
    static let pop = SpringAction(duration: 0.42, bounce: 0.22)
    static let stretch = SpringAction(duration: 0.55, bounce: 0.3)
    static let deckFan = SpringAction(duration: 0.36, bounce: 0.08)
    static let deckFanClose = SpringAction(duration: 0.24, bounce: 0.0)

    /// Position and bounds follow `settle`.
    static let frameActions: [String: CAAction] = ["position": settle, "bounds": settle]

    func run(forKey event: String, object: Any, arguments: [AnyHashable: Any]?) {
        // Run after the change: the model holds the new value, the presentation the one on screen.
        guard let layer = object as? CALayer, let from = layer.presentation()?.value(forKeyPath: event) else { return }
        guard !Motion.reduceMotion else { return }
        let spring = CASpringAnimation(perceptualDuration: duration, bounce: bounce)
        spring.keyPath = event
        spring.fromValue = from
        spring.toValue = layer.value(forKeyPath: event)
        spring.duration = spring.settlingDuration
        layer.add(spring, forKey: event)
    }
}

/// Immediate, springy press feedback without the default highlight flash.
struct PressableStyle: ButtonStyle {
    var scale: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1)
            .animation(Motion.press, value: configuration.isPressed)
    }
}

extension StageColor {
    var color: Color { Color(.sRGB, red: red, green: green, blue: blue) }
    var cgColor: CGColor { CGColor(srgbRed: red, green: green, blue: blue, alpha: 1) }
    var nsColor: NSColor { NSColor(srgbRed: red, green: green, blue: blue, alpha: 1) }
}
