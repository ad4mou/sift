import CoreServices
import Foundation

/// Calls `onChange` (debounced) whenever Mail writes to its data folder,
/// which happens within a second or two of new mail arriving.
final class MailWatcher: @unchecked Sendable {
    private var stream: FSEventStreamRef?
    private let onChange: @Sendable () -> Void
    private let queue = DispatchQueue(label: "sift.watcher")
    private var pending: DispatchWorkItem?

    init(onChange: @escaping @Sendable () -> Void) {
        self.onChange = onChange
    }

    func start(path: URL) {
        stop()
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, _, _, _, _ in
            guard let info else { return }
            Unmanaged<MailWatcher>.fromOpaque(info).takeUnretainedValue().changed()
        }
        guard let stream = FSEventStreamCreate(nil, callback, &context, [path.path] as CFArray,
                                               FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.2,
                                               FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer))
        else { return }
        FSEventStreamSetDispatchQueue(stream, queue)
        FSEventStreamStart(stream)
        self.stream = stream
    }

    func stop() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }

    /// React within half a second; while Mail keeps writing, at most once per
    /// half second (a burst never delays new mail).
    private func changed() {
        guard pending == nil else { return }
        let item = DispatchWorkItem { [weak self, onChange] in
            self?.pending = nil
            onChange()
        }
        pending = item
        queue.asyncAfter(deadline: .now() + 0.5, execute: item)
    }

    deinit { stop() }
}
