import SwiftUI
import AppKit

/// Finder「打开方式 → Infini」进来的文件/文件夹。
/// AppDelegate 收到后放这里，ContentView 消费（新建临时集合并直接进预览）。
@MainActor
final class OpenRequestCenter: ObservableObject {
    static let shared = OpenRequestCenter()

    struct Request: Equatable {
        let urls: [URL]
        let token: Int
    }

    @Published private(set) var latest: Request?

    private var counter = 0
    private var pending: [URL] = []
    private var flush: Task<Void, Never>?
    private init() {}

    /// Finder / Dock 一次拖入多个文件时，系统可能**每个文件发一次** open 事件；
    /// 这里做 120ms 合并，把「一次拖入」还原成「一个集合」，而不是 N 个临时集合 / N 个窗口。
    func enqueue(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        pending.append(contentsOf: urls)
        flush?.cancel()
        flush = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 120_000_000)
            guard !Task.isCancelled, let self else { return }
            var seen = Set<String>()
            let merged = self.pending.filter { url in
                let key = url.standardizedFileURL.resolvingSymlinksInPath().path
                return seen.insert(key).inserted
            }
            self.pending = []
            guard !merged.isEmpty else { return }
            self.counter += 1
            self.latest = Request(urls: merged, token: self.counter)
        }
    }
}
