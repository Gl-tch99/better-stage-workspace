import Foundation

/// Reloads the configuration when its content changes on disk. Watches the directory (editors
/// often save by replacing the file) and the file itself (in-place writes), then compares bytes
/// so unrelated events and saves without changes never trigger a reload.
@MainActor
final class ConfigWatcher {
    private let url: URL
    private let onChange: () -> Void
    private var directorySource: DispatchSourceFileSystemObject?
    private var fileSource: DispatchSourceFileSystemObject?
    private var lastData: Data?
    private var pending: DispatchWorkItem?

    init(url: URL, onChange: @escaping () -> Void) {
        self.url = url
        self.onChange = onChange
    }

    func start() {
        lastData = try? Data(contentsOf: url)
        directorySource = watch(url.deletingLastPathComponent().path)
        fileSource = watch(url.path)
    }

    func stop() {
        directorySource?.cancel()
        fileSource?.cancel()
        directorySource = nil
        fileSource = nil
    }

    /// The app wrote the file itself and applied it already; the write is not a change to reload.
    func noteWritten() {
        lastData = try? Data(contentsOf: url)
    }

    private func watch(_ path: String) -> DispatchSourceFileSystemObject? {
        let fd = open(path, O_EVTONLY)
        guard fd >= 0 else { return nil }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: [.write, .extend, .rename, .delete], queue: .main)
        source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.schedule() } }
        source.setCancelHandler { close(fd) }
        source.resume()
        return source
    }

    private func schedule() {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.check() }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    private func check() {
        // A replaced file is a new inode; follow it.
        fileSource?.cancel()
        fileSource = watch(url.path)
        guard let data = try? Data(contentsOf: url), data != lastData else { return }
        lastData = data
        onChange()
    }
}
