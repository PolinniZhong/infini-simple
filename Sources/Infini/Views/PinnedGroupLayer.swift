import SwiftUI

/// 钉住的组：视口顶部「组标题 + 至多两行」，支持内部滚动与底边向上拖拽。
///
/// 性能要点：
/// - 拖拽时只改本地 `liveRowsHeight`，松开才写 `CanvasPinStore`；避免 ContentView 跟着每帧重排；
/// - 每次 body 只计算一次行布局（含每张卡尺寸），不再为 max/total/width 反复重排；
/// - 行内容用缓存的 `PinnedCell`，拖拽时不会重新算/重新解码缩略图。
struct PinnedGroupLayer: View {
    let pane: CanvasPane
    let info: CanvasLayout.GroupInfo
    let rows: [CanvasLayout.Row]
    /// 画布当前缩放：只用来抵消父层 `padding(12 × scale)`，不参与图钉自身排版。
    let scale: CGFloat
    let canvasWidth: CGFloat
    let duplicateCounts: [URL: Int]
    let showHiddenImages: Bool
    let topInset: CGFloat
    let onTogglePin: () -> Void

    @ObservedObject private var offset: CanvasScrollOffset
    @ObservedObject private var pinStore: CanvasPinStore

    init(pane: CanvasPane,
         info: CanvasLayout.GroupInfo,
         rows: [CanvasLayout.Row],
         scale: CGFloat,
         canvasWidth: CGFloat,
         duplicateCounts: [URL: Int],
         showHiddenImages: Bool,
         topInset: CGFloat,
         onTogglePin: @escaping () -> Void) {
        self.pane = pane
        self.info = info
        self.rows = rows
        self.scale = scale
        self.canvasWidth = canvasWidth
        self.duplicateCounts = duplicateCounts
        self.showHiddenImages = showHiddenImages
        self.topInset = topInset
        self.onTogglePin = onTogglePin
        _offset = ObservedObject(wrappedValue: pane.scrollOffset)
        _pinStore = ObservedObject(wrappedValue: pane.pin)
    }

    private let pinnedScale: CGFloat = 0.75
    /// 父层 `GroupedCanvasView` 在 canvasContent 外层的 padding（12 × 当前缩放）。
    /// 图钉层的 frame 也在那层 padding 里，所以 offset 必须减掉它才能贴住视口左/上缘。
    private var hostPad: CGFloat { GroupedCanvasView.padding * scale }
    /// 图钉自己的内边距：固定按 75% 算，不跟画布缩放变化。
    /// 之前用的是 12 × 当前缩放，于是 50% 时贴边 6pt、200% 时变成 24pt，看起来像「图钉跟着缩放漂」。
    private var contentPad: CGFloat { GroupedCanvasView.padding * pinnedScale }
    private var gap: CGFloat { GroupedCanvasView.gap * pinnedScale }
    private var rowGap: CGFloat { GroupedCanvasView.rowGap * pinnedScale }
    private var titleSize: CGFloat { GroupedCanvasView.groupTitleSize(pinnedScale) }
    private var titleBlock: CGFloat { GroupedCanvasView.groupTitleBlock(pinnedScale) }
    private var pinnedRadiusRatio: CGFloat {
        CanvasScrollViewRepresentable.cornerRadiusRatio(for: pinnedScale)
    }
    private var available: CGFloat {
        max(0, canvasWidth - contentPad - contentPad)
    }

    @State private var liveRowsHeight: CGFloat?
    @State private var dragStartHeight: CGFloat?

    // MARK: - 75% 行布局（一次算完）

    private struct PinnedCell: Identifiable {
        let item: MediaItem
        let size: CGSize
        var id: URL { item.id }
    }

    private struct RowsLayout {
        var rows: [[PinnedCell]]
        var heights: [CGFloat]

        var maxRowsHeight: CGFloat {
            guard !heights.isEmpty else { return 0 }
            if heights.count == 1 { return heights[0] }
            return heights[0] + PinnedGroupLayer.rowGapConstant + heights[1]
        }
        var totalHeight: CGFloat {
            guard !heights.isEmpty else { return 0 }
            return heights.reduce(0, +) + PinnedGroupLayer.rowGapConstant * CGFloat(heights.count - 1)
        }
    }

    private static let rowGapConstant: CGFloat = GroupedCanvasView.rowGap * 0.75

    private func makeLayout() -> RowsLayout {
        let items = rows.flatMap(\.items)
        guard !items.isEmpty else { return RowsLayout(rows: [], heights: []) }
        var packed: [[PinnedCell]] = []
        var current: [PinnedCell] = []
        var currentWidth: CGFloat = 0
        for item in items {
            let size = GroupedCanvasView.cellSize(for: item, scale: pinnedScale, width: canvasWidth)
            let needed = current.isEmpty ? size.width : currentWidth + gap + size.width
            if !current.isEmpty && needed > available + 0.5 {
                packed.append(current)
                current = [PinnedCell(item: item, size: size)]
                currentWidth = size.width
            } else {
                current.append(PinnedCell(item: item, size: size))
                currentWidth = needed
            }
        }
        if !current.isEmpty { packed.append(current) }
        let heights = packed.map { $0.map(\.size.height).max() ?? 0 }
        return RowsLayout(rows: packed, heights: heights)
    }

    private func resolvedRowsHeight(_ layout: RowsLayout) -> CGFloat {
        let desired = liveRowsHeight ?? pinStore.pinnedRowsHeight ?? layout.maxRowsHeight
        return min(layout.totalHeight, max(40, min(desired, layout.maxRowsHeight)))
    }

    // MARK: - View

    var body: some View {
        let layout = makeLayout()
        if !layout.rows.isEmpty {
            let visible = resolvedRowsHeight(layout)
            VStack(alignment: .leading, spacing: 0) {
                // 标签条区域 + 标题下移 8pt
                Color.clear.frame(height: max(0, topInset) + 8)

                GroupTitle(
                    text: info.title,
                    size: titleSize,
                    bottomPad: 0,
                    topPad: 0,
                    isPinned: true,
                    onTogglePin: onTogglePin
                )
                .frame(height: titleBlock, alignment: .topLeading)

                ScrollView(.vertical) {
                    VStack(spacing: rowGap) {
                        ForEach(Array(layout.rows.enumerated()), id: \.offset) { _, cells in
                            rowView(cells)
                        }
                    }
                }
                .frame(height: visible)
                .scrollIndicators(.visible)

                // 底部 16pt 就是拖拽区（无可见线；上下箭头光标）
                resizeHandle(layout: layout, visible: visible)
            }
            .padding(.leading, contentPad)
            .frame(width: max(0, canvasWidth), alignment: .leading)
            .background(FrostedBarBackground())
            .offset(x: offset.left - hostPad, y: offset.top - hostPad)
            .onAppear { pane.pin.setOverlayVisible(true) }
            .onDisappear { pane.pin.setOverlayVisible(false) }
            .zIndex(50)
        }
    }

    private func rowView(_ cells: [PinnedCell]) -> some View {
        HStack(alignment: .top, spacing: gap) {
            ForEach(cells) { cell in
                ThumbnailCell(
                    pane: pane,
                    item: cell.item,
                    size: cell.size,
                    radiusRatio: pinnedRadiusRatio,
                    duplicateCount: duplicateCounts[cell.item.id] ?? 0,
                    showHiddenImages: showHiddenImages,
                    groupID: info.id,
                    chromeScale: pinnedScale
                )
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func resizeHandle(layout: RowsLayout, visible: CGFloat) -> some View {
        Color.clear
            .frame(height: 16)
            .contentShape(Rectangle())
            .onHover { inside in
                if inside { NSCursor.resizeUpDown.push() } else { NSCursor.pop() }
            }
            .gesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { value in
                        if dragStartHeight == nil { dragStartHeight = visible }
                        let start = dragStartHeight ?? visible
                        // 向上拖（负值）变矮；向下最多回到默认两行高度
                        let next = min(layout.maxRowsHeight, max(40, start + value.translation.height))
                        liveRowsHeight = next
                    }
                    .onEnded { _ in
                        if let h = liveRowsHeight {
                            pane.pin.setPinnedRowsHeight(h)
                        }
                        liveRowsHeight = nil
                        dragStartHeight = nil
                    }
            )
            .help("向上拖动缩短图钉区（最多两行）")
    }
}
