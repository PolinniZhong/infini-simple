import Foundation
import CoreServices

/// 文件夹实时监听：基于 FSEvents 捕获目录内文件变化（新建/删除/重命名），回调事件路径集合。
final class FolderWatcher {

    var onChange: ((Set<String>) -> Void)?
    private var stream: FSEventStreamRef?

    func start(watching url: URL) {
        stop()
        let path = url.path

        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )

        let callback: FSEventStreamCallback = { _, info, _, eventPaths, _, _ in
            guard let info else { return }
            let watcher = Unmanaged<FolderWatcher>.fromOpaque(info).takeUnretainedValue()
            let paths = unsafeBitCast(eventPaths, to: NSArray.self) as? [String] ?? []
            watcher.onChange?(Set(paths))
        }

        let newStream = FSEventStreamCreate(
            kCFAllocatorDefault,
            callback,
            &context,
            [path] as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            0.5,
            FSEventStreamCreateFlags(
                kFSEventStreamCreateFlagUseCFTypes
                | kFSEventStreamCreateFlagFileEvents
                | kFSEventStreamCreateFlagWatchRoot
            )
        )

        if let newStream {
            FSEventStreamSetDispatchQueue(newStream, DispatchQueue.main)
            if FSEventStreamStart(newStream) {
                stream = newStream
            } else {
                FSEventStreamRelease(newStream)
            }
        }
    }

    func stop() {
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
        stream = nil
    }

    deinit {
        stop()
    }
}
