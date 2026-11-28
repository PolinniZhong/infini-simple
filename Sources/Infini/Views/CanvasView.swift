import SwiftUI

/// 画布主视图：容器 + 网格内容。透传本屏的状态容器与显示参数。
struct CanvasView: View {
    let pane: CanvasPane
    let items: [MediaItem]
    let onSelect: (MediaItem) -> Void
    var fitToken: Int = 0
    /// 分屏时屏标题行占的高度：画布内容从它下面开始，往上滚时图从毛玻璃底下滑过
    var contentTopInset: CGFloat = 0
    var grouping: CanvasGrouping = .hour
    var showHiddenImages: Bool = false
    var fileNameAlwaysVisible: Bool = false
    var duplicateCounts: [URL: Int] = [:]

    var body: some View {
        CanvasScrollViewRepresentable(
            pane: pane,
            items: items,
            onSelect: onSelect,
            fitToken: fitToken,
            contentTopInset: contentTopInset,
            grouping: grouping,
            showHiddenImages: showHiddenImages,
            fileNameAlwaysVisible: fileNameAlwaysVisible,
            duplicateCounts: duplicateCounts
        )
    }
}
