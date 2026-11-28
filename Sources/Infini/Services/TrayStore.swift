import SwiftUI

/// 候选篮：挑图时的「待定区」。`T` 收进/取出，可只看篮内、一键复制。
@MainActor
final class TrayStore: ObservableObject {
    static let shared = TrayStore()

    @Published private(set) var ids: [URL] = []

    private init() {}

    var isEmpty: Bool { ids.isEmpty }
    var count: Int { ids.count }
    func contains(_ id: URL) -> Bool { ids.contains(id) }

    /// 加入（已在篮内则移除），保持顺序
    func toggle(_ newIDs: [URL]) {
        for id in newIDs {
            if let index = ids.firstIndex(of: id) {
                ids.remove(at: index)
            } else {
                ids.append(id)
            }
        }
    }

    func clear() { ids.removeAll() }

    /// 只保留仍然存在的（切换文件夹后清理）
    func prune(valid: Set<URL>) {
        let filtered = ids.filter { valid.contains($0) }
        if filtered.count != ids.count { ids = filtered }
    }
}

/// 一步撤销：隐藏 / 收藏 都可回退。
@MainActor
final class UndoCenter: ObservableObject {
    static let shared = UndoCenter()

    struct Action {
        let label: String
        let undo: () -> Void
    }

    @Published private(set) var last: Action?

    private init() {}

    func push(_ action: Action) { last = action }

    @discardableResult
    func undoLast() -> Bool {
        guard let action = last else { return false }
        action.undo()
        last = nil
        return true
    }
}
