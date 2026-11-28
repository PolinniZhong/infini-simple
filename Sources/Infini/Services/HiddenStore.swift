import SwiftUI
import Combine

/// 隐藏图片存储：文件路径 → 是否隐藏。
///
/// 与评分一致，放进 Application Support，不往素材目录丢文件。
/// 用途：挑图时先把不要的隐藏掉，只留好的给客户看；隐藏是可恢复的（不是删除）。
@MainActor
final class HiddenStore: ObservableObject {
    static let shared = HiddenStore()

    @Published private(set) var hidden: Set<String> = []

    private var saveTask: Task<Void, Never>?
    private let fileURL: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = base.appendingPathComponent("Infini", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("hidden.json")
    }()

    private init() {
        load()
    }

    /// 变更计数：给 displayItems 做缓存键用（hidden 集合变化时递增）。
    private(set) var revision: Int = 0

    func isHidden(_ url: URL) -> Bool {
        hidden.contains(url.path)
    }

    func setHidden(_ isHidden: Bool, urls: [URL]) {
        for url in urls {
            if isHidden {
                hidden.insert(url.path)
                revision &+= 1
            } else {
                hidden.remove(url.path)
                revision &+= 1
            }
        }
        scheduleSave()
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([String].self, from: data) else { return }
        hidden = Set(decoded)
        revision &+= 1
    }

    private func scheduleSave() {
        saveTask?.cancel()
        let snapshot = Array(hidden)
        saveTask = Task { [fileURL] in
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled else { return }
            guard let data = try? JSONEncoder().encode(snapshot) else { return }
            try? data.write(to: fileURL, options: .atomic)
        }
    }
}
