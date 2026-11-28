import SwiftUI

/// 画布单元格位置（画布坐标系），供侧栏缩略图导航定位。
@MainActor
final class CanvasLayoutStore: ObservableObject {
    init() {}

    private(set) var frames: [URL: CGRect] = [:]

    /// 只在真的变化时写入，避免滚动时每帧刷字典。
    func set(_ frame: CGRect, for id: URL) {
        if frames[id] == frame { return }
        frames[id] = frame
    }
}

/// 画布内键盘导航：方向键移动选中（←/→ 顺序，↑/↓ 换行到相邻行同列）。
@MainActor
enum CanvasKeyNavigator {
    /// 返回移动后的目标；nil 表示没有变化。
    static func target(from current: URL?, direction: MoveDirection,
                       items: [MediaItem], grouping: CanvasGrouping) -> URL? {
        guard !items.isEmpty else { return nil }
        let ids = items.map(\.id)
        guard let current, let index = ids.firstIndex(of: current) else { return ids.first }

        switch direction {
        case .left:
            return ids[max(0, index - 1)]
        case .right:
            return ids[min(ids.count - 1, index + 1)]
        case .up, .down:
            let scale = CanvasScaleStore.shared.scale
            let width = CanvasWidthStore.shared.viewportWidth
            let layout = LayoutCache.shared.layout(items: items, grouping: grouping,
                                                   folderGrouping: CanvasFolderGroupingStore.shared.mode,
                                                   scale: scale, width: width, vGap: 12 * scale,
                                                   groupBottom: 30 * scale, pad: 12 * scale,
                                                   titleBlock: GroupedCanvasView.groupTitleBlock(scale))
            guard let rowIndex = layout.rows.firstIndex(where: { $0.items.contains { $0.id == current } })
            else { return direction == .up ? ids.first : ids.last }
            let row = layout.rows[rowIndex]
            guard let col = row.items.firstIndex(where: { $0.id == current }) else { return nil }
            let targetRow = direction == .up ? rowIndex - 1 : rowIndex + 1
            guard layout.rows.indices.contains(targetRow) else {
                return direction == .up ? ids.first : ids.last
            }
            let next = layout.rows[targetRow].items
            return next[min(col, next.count - 1)].id
        }
    }

    enum MoveDirection { case left, right, up, down }
}
