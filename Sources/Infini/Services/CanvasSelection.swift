import Foundation
import AppKit

/// 画布的多选状态。
///
/// 为什么是单例而不是通过 SwiftUI 环境传递：画布内容跑在一个独立创建的
/// `NSHostingView`（`CanvasScrollViewRepresentable` 里），外层 `environmentObject` 传不进去；
/// 而为了性能我们又只在「items / 圆角档位」变化时才重建这棵树。
/// 用一个可观察的单例，选中变化只会让单元格重绘，不会重建整棵树。
@MainActor
final class CanvasSelection: ObservableObject {

    /// 按选中顺序保存（⌘ 点选追加；⇧ 区间 / 框选 / 全选按当前画布顺序）。
    @Published private(set) var orderedIDs: [URL] = []
    private(set) var anchorID: URL?

    /// 最后一次点击的条目（空格预览用它，而不是「选中集里的第一张」）。
    var anchorItemID: URL? { anchorID }

    private var membership: Set<URL> { Set(orderedIDs) }

    var count: Int { orderedIDs.count }
    var isEmpty: Bool { orderedIDs.isEmpty }

    func isSelected(_ url: URL) -> Bool {
        orderedIDs.contains(url)
    }

    /// 单击：只选它，并把锚点移到这里。
    func selectOnly(_ url: URL) {
        // 相同选择不重复发布，避免拖拽框选时每帧刷全部单元格
        if orderedIDs != [url] || anchorID != url {
            orderedIDs = [url]
            anchorID = url
        }
    }

    /// ⌘ 点击：切换该条的选中状态。
    func toggle(_ url: URL) {
        if let index = orderedIDs.firstIndex(of: url) {
            orderedIDs.remove(at: index)
        } else {
            orderedIDs.append(url)
        }
        anchorID = url
    }

    /// ⇧ 点击：从锚点到目标的范围选中（按画布顺序）。
    func extend(to url: URL, within items: [MediaItem]) {
        let ordered = items.map(\.id)
        guard let target = ordered.firstIndex(of: url) else { return }
        let anchor = anchorID.flatMap { ordered.firstIndex(of: $0) } ?? target
        let range = min(anchor, target)...max(anchor, target)
        orderedIDs = Array(ordered[range])
    }

    /// 移除一项（隐藏图片时用）。
    func remove(_ id: URL) {
        orderedIDs.removeAll { $0 == id }
        if anchorID == id { anchorID = orderedIDs.last }
    }

    /// 当前可见范围变化时，剪掉已经不在画面里的选中项。
    /// 否则在候选篮/筛选里选中 6 张，选中集里可能还留着 3 张画面外的旧选择，拼图会多出 3 张。
    func retain(_ ids: [URL]) {
        let allowed = Set(ids)
        let filtered = orderedIDs.filter { allowed.contains($0) }
        guard filtered != orderedIDs else { return }
        orderedIDs = filtered
        if let anchorID, !allowed.contains(anchorID) {
            self.anchorID = filtered.last
        }
    }

    /// 框选：用一个有序 id 列表整体替换选中（保持画布顺序）。
    /// 内容相同直接返回 —— 拖拽框选时这是每帧都会走的高频路径。
    func set(_ ids: [URL]) {
        guard orderedIDs != ids else { return }
        orderedIDs = ids
        anchorID = ids.last
    }

    func selectAll(_ items: [MediaItem]) {
        orderedIDs = items.map(\.id)
        anchorID = items.first?.id
    }

    func clear() {
        orderedIDs = []
        anchorID = nil
    }

    /// 右键时若点在未选中项上，先把它变成唯一选中。
    func ensureSelected(_ url: URL) {
        guard !isSelected(url) else { return }
        selectOnly(url)
    }
}
