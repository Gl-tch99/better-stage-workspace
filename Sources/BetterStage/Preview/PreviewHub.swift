import AppKit
import CoreVideo
import QuartzCore
import WorkspaceCore

/// Capture state of one window, kept separately from its last frame: a static
/// window that produces no new frames is still `.live`.
enum CaptureStatus: Equatable {
    case pending
    case live
    case minimized
    case unavailable(String)
}

/// Routes captured frames straight into Core Animation layers. Frames never pass through
/// SwiftUI, so a busy preview never invalidates the strip's view hierarchy.
@MainActor
final class PreviewHub {
    private struct Frame {
        let surface: IOSurfaceRef
        /// Retained so ScreenCaptureKit does not recycle the surface while it is on screen.
        let buffer: CVPixelBuffer
    }

    private var latest: [WindowID: Frame] = [:]
    private var sinks: [WindowID: NSHashTable<CALayer>] = [:]
    private(set) var statuses: [WindowID: CaptureStatus] = [:]

    /// Called when a status changes, so the strip can update badges.
    var onStatusChange: ((WindowID, CaptureStatus) -> Void)?
    /// Called for every frame, live or still.
    var onFrame: ((WindowID) -> Void)?

    func publish(_ buffer: CVPixelBuffer, for id: WindowID) {
        guard let surface = CVPixelBufferGetIOSurface(buffer)?.takeUnretainedValue() else { return }
        latest[id] = Frame(surface: surface, buffer: buffer)
        onFrame?(id)
        if statuses[id] == .pending || statuses[id] == nil || isUnavailable(id) { setStatus(.live, for: id) }
        guard let layers = sinks[id], layers.count > 0 else { return }
        // No explicit transaction: sink layers have no `contents` action, and frames arriving in
        // the same run loop pass reach the render server in one implicit commit.
        for layer in layers.allObjects { layer.contents = surface }
    }

    func setStatus(_ status: CaptureStatus, for id: WindowID) {
        guard statuses[id] != status else { return }
        statuses[id] = status
        onStatusChange?(id, status)
    }

    func status(for id: WindowID) -> CaptureStatus { statuses[id] ?? .pending }

    func hasFrame(_ id: WindowID) -> Bool { latest[id] != nil }

    func attach(_ layer: CALayer, to id: WindowID) {
        let table = sinks[id] ?? .weakObjects()
        table.add(layer)
        sinks[id] = table
        layer.contents = latest[id]?.surface
    }

    func detach(_ layer: CALayer, from id: WindowID) {
        sinks[id]?.remove(layer)
    }

    func forget(_ id: WindowID) {
        latest[id] = nil
        statuses[id] = nil
        sinks[id] = nil
    }

    private func isUnavailable(_ id: WindowID) -> Bool {
        if case .unavailable = statuses[id] { return true }
        return false
    }
}
