import AppKit
import CoreMedia
import ScreenCaptureKit
import WorkspaceCore

/// One ScreenCaptureKit stream per live window, plus single-shot stills, all using
/// desktop-independent window filters so occluded and parked windows deliver their full content.
@MainActor
final class WindowCaptureService {
    private let hub: PreviewHub
    private var streams: [WindowID: WindowStream] = [:]
    private var shareable: [CGWindowID: SCWindow] = [:]
    private var desired: [WindowID: CGSize] = [:]
    private var stillsWanted: [WindowID: CGSize] = [:]
    private var stillsInFlight: Set<WindowID> = []
    private var refreshInFlight = false
    private var lastRefresh: Date = .distantPast
    private var retryAfter: [WindowID: Date] = [:]

    var framesPerSecond: Double = 8 {
        didSet { if oldValue != framesPerSecond { streams.values.forEach { $0.update(size: $0.size, fps: framesPerSecond) } } }
    }

    init(hub: PreviewHub) {
        self.hub = hub
    }

    /// Declares which windows stream right now, which need one still, and at which pixel size.
    func setDesired(live: [WindowID: CGSize], still: [WindowID: CGSize]) {
        desired = live
        stillsWanted = still.filter { live[$0.key] == nil }
        reconcile()
    }

    func stopAll() {
        streams.values.forEach { $0.stop() }
        streams.removeAll()
    }

    private func reconcile() {
        for (id, stream) in streams where desired[id] == nil {
            stream.stop()
            streams[id] = nil
        }
        guard Permissions.hasScreenRecordingRecently else {
            for id in Array(desired.keys) + Array(stillsWanted.keys) where !hub.hasFrame(id) {
                hub.setStatus(.unavailable(tr("Screen Recording permission required", "需要屏幕录制权限")), for: id)
            }
            return
        }
        var missing = false
        let now = Date()
        for (id, size) in desired {
            if let stream = streams[id] {
                if abs(stream.size.width - size.width) > 24 || abs(stream.size.height - size.height) > 24 {
                    stream.update(size: size, fps: framesPerSecond)
                }
                continue
            }
            if let until = retryAfter[id], now < until { continue }
            guard let window = shareable[id.rawValue] else {
                missing = true
                continue
            }
            start(id, window: window, size: size)
        }
        for (id, size) in stillsWanted where !stillsInFlight.contains(id) {
            if let until = retryAfter[id], now < until { continue }
            guard let window = shareable[id.rawValue] else {
                missing = true
                continue
            }
            captureStill(id, window: window, size: size)
        }
        if missing { refreshShareableContent() }
    }

    private func captureStill(_ id: WindowID, window: SCWindow, size: CGSize) {
        stillsInFlight.insert(id)
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let configuration = WindowStream.configuration(size: size, fps: framesPerSecond)
        SCScreenshotManager.captureSampleBuffer(contentFilter: filter, configuration: configuration) { [weak self] sample, error in
            let buffer = sample?.imageBuffer
            let message = error?.localizedDescription
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.stillsInFlight.remove(id)
                    if let buffer {
                        self.stillsWanted[id] = nil
                        self.hub.publish(buffer, for: id)
                        return
                    }
                    if !self.hub.hasFrame(id) { self.hub.setStatus(.unavailable(message ?? tr("Cannot capture this window", "无法采集此窗口")), for: id) }
                    self.retryAfter[id] = Date().addingTimeInterval(3)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 3.1) { [weak service = self] in service?.reconcile() }
                }
            }
        }
    }

    private func start(_ id: WindowID, window: SCWindow, size: CGSize) {
        let stream = WindowStream(id: id, window: window, size: size, fps: framesPerSecond) { [weak self] buffer in
            self?.hub.publish(buffer, for: id)
        } onError: { [weak self] message in
            guard let self else { return }
            self.streams[id]?.stop()
            self.streams[id] = nil
            if self.hub.status(for: id) != .minimized { self.hub.setStatus(.unavailable(message), for: id) }
            // Until the stream can restart, a still keeps the preview as recent as possible.
            if !self.stillsInFlight.contains(id) { self.captureStill(id, window: window, size: size) }
            self.retryAfter[id] = Date().addingTimeInterval(3)
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.1) { [weak service = self] in service?.reconcile() }
        }
        streams[id] = stream
        retryAfter[id] = nil
    }

    private func refreshShareableContent() {
        guard !refreshInFlight, Date().timeIntervalSince(lastRefresh) > 0.4 else {
            if !refreshInFlight {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in self?.reconcile() }
            }
            return
        }
        refreshInFlight = true
        SCShareableContent.getExcludingDesktopWindows(true, onScreenWindowsOnly: false) { [weak self] content, error in
            let windows = content?.windows ?? []
            let message = error?.localizedDescription
            DispatchQueue.main.async {
                guard let self else { return }
                self.refreshInFlight = false
                self.lastRefresh = Date()
                self.shareable = Dictionary(windows.map { ($0.windowID, $0) }, uniquingKeysWith: { a, _ in a })
                let wanted = Array(self.desired.keys) + Array(self.stillsWanted.keys)
                for id in wanted where self.shareable[id.rawValue] == nil && self.streams[id] == nil {
                    if !self.hub.hasFrame(id) { self.hub.setStatus(.unavailable(message ?? tr("Cannot capture this window", "无法采集此窗口")), for: id) }
                    self.retryAfter[id] = Date().addingTimeInterval(2)
                }
                self.reconcile()
            }
        }
    }
}

/// Owns one SCStream. Sample buffers arrive on a private queue and are forwarded to the main
/// thread only when ScreenCaptureKit reports a complete (changed) frame.
///
/// The stream is created, started, reconfigured and stopped on that queue too: creating and
/// starting one blocks for milliseconds (tens for the first in a process), and the overview starts
/// one for every window as it opens. `stream` and `stopped` are only touched there.
final class WindowStream: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    let id: WindowID
    /// Main thread only.
    private(set) var size: CGSize
    private var stream: SCStream?
    private let onFrame: @MainActor (CVPixelBuffer) -> Void
    private let onError: @MainActor (String) -> Void
    private let queue: DispatchQueue
    private var stopped = false

    init(id: WindowID, window: SCWindow, size: CGSize, fps: Double,
         onFrame: @escaping @MainActor (CVPixelBuffer) -> Void, onError: @escaping @MainActor (String) -> Void) {
        self.id = id
        self.size = size
        self.onFrame = onFrame
        self.onError = onError
        queue = DispatchQueue(label: "dev.betterstage.capture.\(id.rawValue)", qos: .userInitiated)
        super.init()
        let configuration = Self.configuration(size: size, fps: fps)
        queue.async { [self] in
            guard !stopped else { return }
            let stream = SCStream(filter: SCContentFilter(desktopIndependentWindow: window), configuration: configuration, delegate: self)
            do {
                try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
            } catch {
                report(error)
                return
            }
            self.stream = stream
            stream.startCapture { [weak self] error in
                guard let self, let error else { return }
                self.queue.async { if !self.stopped { self.report(error) } }
            }
        }
    }

    static func configuration(size: CGSize, fps: Double) -> SCStreamConfiguration {
        let config = SCStreamConfiguration()
        config.width = max(32, Int(size.width.rounded()) & ~1)
        config.height = max(32, Int(size.height.rounded()) & ~1)
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(max(1, fps.rounded())))
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.queueDepth = 4
        config.showsCursor = false
        config.scalesToFit = true
        config.preservesAspectRatio = true
        config.capturesAudio = false
        config.colorSpaceName = CGColorSpace.sRGB
        config.ignoreShadowsSingleWindow = true
        return config
    }

    func update(size: CGSize, fps: Double) {
        self.size = size
        let configuration = Self.configuration(size: size, fps: fps)
        queue.async { self.stream?.updateConfiguration(configuration) { _ in } }
    }

    func stop() {
        queue.async {
            guard !self.stopped else { return }
            self.stopped = true
            self.stream?.stopCapture { _ in }
            self.stream = nil
        }
    }

    /// On `queue`.
    private func report(_ error: Error) {
        let message = error.localizedDescription
        DispatchQueue.main.async { MainActor.assumeIsolated { self.onError(message) } }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let rawStatus = attachments.first?[.status] as? Int,
              SCFrameStatus(rawValue: rawStatus) == .complete,
              let buffer = sampleBuffer.imageBuffer else { return }
        let onFrame = self.onFrame
        DispatchQueue.main.async { MainActor.assumeIsolated { onFrame(buffer) } }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        queue.async { if !self.stopped { self.report(error) } }
    }
}
