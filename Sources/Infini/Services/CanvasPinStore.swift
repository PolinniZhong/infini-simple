import SwiftUI

/// 「图钉」：把某一组（文件夹 · 时间段）钉在画布视口顶部，滚动时永远在最上层。
///
/// 为什么是单例：画布内容跑在独立的 `NSHostingView` 里，拿不到外层的 `EnvironmentObject`；
/// 而图钉状态要跨「重建 rootView」存活（切分组/筛选会重建），所以放在全局 store。
@MainActor
final class CanvasPinStore: ObservableObject {
    /// 当前钉住的分组 id（`GroupedCanvasView` 的 group id：`文件夹|时间段`）；nil = 没钉。
    @Published private(set) var pinnedGroupID: String?
    /// 图钉层当前是否真的显示在视口里（用于让文件夹标签条与图钉共用一块毛玻璃）。
    @Published private(set) var isOverlayVisible = false

    /// 用户把图钉区底边向上拖后的行区高度；nil = 默认（最多两行）。
    @Published private(set) var pinnedRowsHeight: CGFloat?

    init() {}

    func isPinned(_ groupID: String) -> Bool {
        pinnedGroupID == groupID
    }

    /// 返回操作后是否处于「已钉」。
    @discardableResult
    func toggle(_ groupID: String) -> Bool {
        if pinnedGroupID == groupID {
            pinnedGroupID = nil
            isOverlayVisible = false
            pinnedRowsHeight = nil
            return false
        }
        pinnedGroupID = groupID
        isOverlayVisible = false
        pinnedRowsHeight = nil
        return true
    }

    func clear() {
        if pinnedGroupID != nil { pinnedGroupID = nil }
        if isOverlayVisible { isOverlayVisible = false }
        pinnedRowsHeight = nil
    }

    func setPinnedRowsHeight(_ height: CGFloat?) {
        if pinnedRowsHeight != height { pinnedRowsHeight = height }
    }

    func setOverlayVisible(_ visible: Bool) {
        if isOverlayVisible != visible { isOverlayVisible = visible }
    }
}

/// 画布滚动的**精确**偏移（不抽稀）。
///
/// `CanvasViewport` 为了 windowing 把 top 吸附到 240pt；图钉层要贴着视口顶走，
/// 用抽稀值会一格一格地跳，所以单独存一份逐像素的 top/left，只给图钉层订阅。
@MainActor
final class CanvasScrollOffset: ObservableObject {
    @Published private(set) var top: CGFloat = 0
    @Published private(set) var left: CGFloat = 0

    init() {}

    func update(top: CGFloat, left: CGFloat) {
        // 0.25pt 以下的抖动不发布，避免滚动时无意义地刷图钉层
        if abs(self.top - top) > 0.25 { self.top = top }
        if abs(self.left - left) > 0.25 { self.left = left }
    }
}
