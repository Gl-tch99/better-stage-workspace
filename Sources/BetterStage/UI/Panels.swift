import AppKit
import ImageIO
import SwiftUI
import WorkspaceCore

/// Window levels of Better Stage's own surfaces, from the bottom up. App windows sit at
/// `.normal`; the Dock is at 20 and the menu bar at 24.
enum StageLevel {
    /// The simulated desktop of `--demo`, above the real windows.
    static let demoDesktop = NSWindow.Level(rawValue: 18)
    /// The switch curtain covers app windows but not the Dock.
    static let curtain = NSWindow.Level(rawValue: 19)
    static let shelf = NSWindow.Level(rawValue: 21)
    /// The overview, the deck fan and the fly-in of a moved window.
    static let overlay = NSWindow.Level(rawValue: 22)
    static let toast = NSWindow.Level(rawValue: 23)
}

/// Borderless, non-activating panel: clicking it never steals keyboard focus from the user's
/// window, and it stays on every Space but not inside native full screen.
final class OverlayPanel: NSPanel {
    init(level: NSWindow.Level, interactive: Bool = true) {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isFloatingPanel = true
        self.level = level
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isMovable = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        becomesKeyOnlyIfNeeded = true
        ignoresMouseEvents = !interactive
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    /// `frame` is in AX coordinates.
    func place(_ frame: CGRect) {
        let target = ScreenSpace.toCocoa(frame)
        if self.frame != target { setFrame(target, display: true) }
    }

    func fade(to alpha: CGFloat, duration: TimeInterval, completion: (() -> Void)? = nil) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Motion.reduceMotion ? min(duration, 0.12) : duration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            animator().alphaValue = alpha
        } completionHandler: {
            MainActor.assumeIsolated { completion?() }
        }
    }
}

/// Hosts a layer tree with a top-left origin, like AX coordinates. AppKit keeps a view's layer
/// geometry in line with `isFlipped`, so the flip has to come from the view itself: setting it
/// on the layer alone is undone.
final class FlippedLayerView: NSView {
    init(root: CALayer) {
        super.init(frame: .zero)
        layer = root
        wantsLayer = true
        root.isGeometryFlipped = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
}

final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Downsampled, cached desktop pictures used as the backdrop of previews and the curtain.
@MainActor
enum WallpaperCache {
    private static var images: [String: CGImage] = [:]
    private static var loading: Set<String> = []

    /// `maxPixels` is the longest side to decode; previews need far less than the curtain.
    static func image(for display: DisplayID, maxPixels: Int = 720, completion: @escaping (CGImage?) -> Void) {
        guard let screen = NSScreen.screen(for: display), let url = NSWorkspace.shared.desktopImageURL(for: screen) else {
            completion(nil)
            return
        }
        let key = "\(url.path)#\(maxPixels)"
        if let image = images[key] { return completion(image) }
        guard !loading.contains(key) else { return }
        loading.insert(key)
        DispatchQueue.global(qos: .utility).async {
            let image = downsample(url, maxPixels: maxPixels)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    loading.remove(key)
                    images[key] = image
                    completion(image)
                }
            }
        }
    }

    private nonisolated static func downsample(_ url: URL, maxPixels: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
