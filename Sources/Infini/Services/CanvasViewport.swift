import SwiftUI

/// 画布视口（逻辑坐标，未缩放）：由 NSScrollView 在滚动时更新。
/// 只用于「按可见范围裁剪渲染」，不影响布局结果。
@MainActor
final class CanvasViewport: ObservableObject {
    /// 可见区域顶部（逻辑点）
    @Published private(set) var top: CGFloat = 0
    /// 可见高度（逻辑点）
    @Published private(set) var height: CGFloat = 900

    init() {}

    /// 每 240pt 才发布一次，避免滚动时每帧重算视图。
    func update(top newTop: CGFloat, height newHeight: CGFloat) {
        let snapped = (newTop / 240).rounded() * 240
        let changedTop = abs(snapped - top) > 1
        let changedHeight = abs(newHeight - height) > 1
        if changedTop { top = max(0, snapped) }
        if changedHeight { height = newHeight }
    }
}
