import AppKit
import ImageIO
import SwiftUI
import WorkspaceCore

enum StageLevel {
    static let demoDesktop = NSWindow.Level(rawValue: 18)
    static let shelf = NSWindow.Level(rawValue: 21)
    static let overlay = NSWindow.Level(rawValue: 22)
    static let toast = NSWindow.Level(rawValue: 23)
}

final class OverlayPanel: NSPanel {
    init(level: NSWindow.Level, interactive: Bool = true) {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isFloatingPanel = true; self.level = level
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
        hidesOnDeactivate = false; isOpaque = false; backgroundColor = .clear; hasShadow = false
        isMovable = false; isReleasedWhenClosed = false; animationBehavior = .none
        becomesKeyOnlyIfNeeded = true; ignoresMouseEvents = !interactive
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    @discardableResult
    func host<V: View>(_ view: V, appearance: StageAppearance? = nil, firstMouse: Bool = true) -> NSHostingView<AnyView> {
        let root = AnyView(view.environment(appearance ?? .shared))
        let hv: NSHostingView<AnyView> = firstMouse ? FirstMouseHostingView(rootView: root) : NSHostingView(rootView: root)
        hv.sizingOptions = []; contentView = hv; return hv
    }

    func place(_ frame: CGRect) {
        let target = ScreenSpace.toCocoa(frame)
        if self.frame != target { setFrame(target, display: true) }
    }

    func fade(to alpha: CGFloat, duration: TimeInterval, completion: (@Sendable @MainActor () -> Void)? = nil) {
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = Motion.reduceMotion ? min(duration, 0.12) : duration
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            animator().alphaValue = alpha
        } completionHandler: { MainActor.assumeIsolated { completion?() } }
    }

    func dismissFadeOut(duration: TimeInterval, stillClosed: @escaping @Sendable @MainActor () -> Bool) {
        ignoresMouseEvents = true
        fade(to: 0, duration: duration) { [weak self] in if stillClosed() { self?.orderOut(nil) } }
    }

    func orderBehindCover(_ cover: UInt32?, defaultLevel: NSWindow.Level, showWhenUncovered: Bool) {
        if let cover { level = .normal; order(.below, relativeTo: Int(cover)) }
        else { level = defaultLevel; if showWhenUncovered { orderFrontRegardless() } }
    }
}

extension NSView {
    func installTrackingArea(_ owner: Any, cursorUpdate: Bool = false) {
        trackingAreas.forEach(removeTrackingArea)
        var opts: NSTrackingArea.Options = [.mouseEnteredAndExited, .activeAlways, .inVisibleRect]
        if cursorUpdate { opts.insert(.cursorUpdate) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: opts, owner: owner, userInfo: nil))
    }
}

final class FlippedLayerView: NSView {
    init(root: CALayer) { super.init(frame: .zero); layer = root; wantsLayer = true; root.isGeometryFlipped = true }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
}

final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
enum WallpaperCache {
    private static var images: [String: CGImage] = [:], loading: Set<String> = []

    static func image(for display: DisplayID, maxPixels: Int = 720, completion: @escaping @Sendable @MainActor (CGImage?) -> Void) {
        guard let screen = NSScreen.screen(for: display), let url = NSWorkspace.shared.desktopImageURL(for: screen) else {
            completion(nil); return
        }
        let key = "\(url.path)#\(maxPixels)"
        if let image = images[key] { return completion(image) }
        guard loading.insert(key).inserted else { return }
        DispatchQueue.global(qos: .utility).async {
            let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                         kCGImageSourceThumbnailMaxPixelSize: maxPixels,
                                         kCGImageSourceCreateThumbnailWithTransform: true]
            let image = CGImageSourceCreateWithURL(url as CFURL, nil).flatMap { CGImageSourceCreateThumbnailAtIndex($0, 0, opts as CFDictionary) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { loading.remove(key); images[key] = image; completion(image) }
            }
        }
    }
}
