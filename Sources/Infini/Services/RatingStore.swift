import SwiftUI
import Combine

/// 评分存储：文件路径 → 0–5 星。
///
/// 为什么不写进图片文件夹：保持「目录即真相」，不在用户的素材目录里丢文件。
/// 存到 `~/Library/Application Support/Infini/ratings.json`，按绝对路径索引。
@MainActor
final class RatingStore: ObservableObject {
    static let shared = RatingStore()

    @Published private(set) var ratings: [String: Int] = [:]

    private var saveTask: Task<Void, Never>?
    private let fileURL: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = base.appendingPathComponent("Infini", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("ratings.json")
    }()

    private init() {
        load()
    }

    func rating(for url: URL) -> Int {
        ratings[url.path] ?? 0
    }

    /// 给一组图片打分（0 = 清除）。
    /// 变更计数：给 displayItems 做缓存键用。
    private(set) var revision: Int = 0

    func set(_ stars: Int, for urls: [URL]) {
        let value = max(0, min(5, stars))
        for url in urls {
            if value == 0 {
                ratings.removeValue(forKey: url.path)
            } else {
                ratings[url.path] = value
            }
        }
        revision &+= 1
        scheduleSave()
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([String: Int].self, from: data) else { return }
        ratings = decoded
    }

    /// 连续打分时合并写盘，避免每按一次键都落盘。
    private func scheduleSave() {
        saveTask?.cancel()
        let snapshot = ratings
        saveTask = Task { [fileURL] in
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled else { return }
            guard let data = try? JSONEncoder().encode(snapshot) else { return }
            try? data.write(to: fileURL, options: .atomic)
        }
    }
}
