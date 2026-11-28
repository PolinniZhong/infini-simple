import SwiftUI
import AppKit

/// 画布内容：逻辑布局 + 整体缩放。
///
/// 关键决定：**不用 NSScrollView 的 magnification**，而是在 SwiftUI 里按 scale 计算尺寸，
/// 再把 documentView 的尺寸设成「逻辑尺寸 × 缩放」。
/// 原因：NSHostingView 放在被 magnify 的 NSScrollView 里时，点击命中会把缩放多算一次
/// （实测 50% 档点第 2 张会选中第 1 张，且星条、右键也跟着错位）。
///
/// v0.59.0：宽度/缩放/布局缓存全部来自 `pane`，不再读进程级单例 —— 两块画布才能各自滚动、各自缩放。
struct CanvasSurface: View {
    let pane: CanvasPane
    @ObservedObject var widthStore: CanvasWidthStore
    @ObservedObject var scaleStore: CanvasScaleStore
    let items: [MediaItem]
    let grouping: CanvasGrouping
    let showHiddenImages: Bool
    let fileNameAlwaysVisible: Bool
    /// 顶部内缩：分屏时让出屏标题行（毛玻璃浮层）
    var contentTopInset: CGFloat = 0
    var duplicateCounts: [URL: Int] = [:]
    let onSelect: (MediaItem) -> Void
    /// 布局变化后回报文档尺寸（宽可能大于视口，用于右侧出血）
    let onContentSize: (CGSize) -> Void

    @ObservedObject private var folderGroupingStore = CanvasFolderGroupingStore.shared

    private var viewport: CGFloat { max(320, widthStore.viewportWidth) }

    /// 预热任务去重键：换文件夹 / 换缩放才重排预热
    private var prefetchKey: String {
        "\(items.signature)|\(Int(scale * 100))|\(Int(viewport))"
    }
    private var scale: CGFloat { scaleStore.scale }

    /// 圆角比例从当前缩放现算，不再通过 rootView 注入：
    /// 缩放跨档时若重建 hosting rootView，所有 ThumbnailCell 的 @State 会被丢掉，
    /// 满屏缩略图一起回到「转圈」——这正是「⌘+ 放大后一直在加载」的根因。
    private var radiusRatio: CGFloat { CanvasScrollViewRepresentable.cornerRadiusRatio(for: scale) }

    var body: some View {
        // 行布局与内容宽度**同一次**算出来（docWidth 在 LayoutCache 的循环里顺带得到），
        // 不再每帧额外调一次 O(n) 的 requiredWidth。
        let layout = pane.layout.layout(items: items, grouping: grouping,
                                        folderGrouping: folderGroupingStore.mode,
                                        scale: scale, width: viewport, vGap: 12 * scale,
                                        groupBottom: 30 * scale, pad: 12 * scale,
                                        titleBlock: GroupedCanvasView.groupTitleBlock(scale),
                                        topInset: contentTopInset)
        let docWidth = max(viewport, layout.docWidth)

        GroupedCanvasView(pane: pane,
                          viewport: pane.viewport,
                          pinStore: pane.pin,
                          items: items, onSelect: onSelect, radiusRatio: radiusRatio,
                          grouping: grouping, folderGrouping: folderGroupingStore.mode,
                          showHiddenImages: showHiddenImages, scale: scale,
                          fileNameAlwaysVisible: fileNameAlwaysVisible, availableWidth: viewport,
                          duplicateCounts: duplicateCounts, contentTopInset: contentTopInset)
            .frame(width: viewport, height: layout.totalHeight, alignment: .topLeading)
            .frame(width: docWidth, alignment: .topLeading)
            .onAppear { onContentSize(CGSize(width: docWidth, height: layout.totalHeight)) }
            .task(id: prefetchKey) {
                // 静止 2 秒后才预热，且只预热可见区里最前面的几张的下一档
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                if Task.isCancelled { return }
                let top = pane.viewport.top
                let bottom = top + pane.viewport.height
                let visible = layout.rows
                    .filter { $0.y < bottom && $0.y + $0.height > top }
                    .prefix(2)
                    .flatMap(\.items)
                    .prefix(4)
                let tier = CGFloat(ThumbnailCell.pixelTier(for: GroupedCanvasView.cellHeight * scale))
                // 预热最多到 1200px：2048 档只对 300%+ 有用，但解码很贵，
                // 会跟可见区的加载抢 CPU/IO，表现为「放大后一直在转圈」。宁可少预热。
                let next = min(1200, max(640, tier * 2))
                await ThumbnailPrefetcher.shared.schedule(visible.map { ($0.url, next) })
            }
            .onChange(of: docWidth) { _, new in
                onContentSize(CGSize(width: new, height: layout.totalHeight))
            }
            .onChange(of: layout.totalHeight) { _, new in
                onContentSize(CGSize(width: docWidth, height: new))
            }
    }
}

/// 支持触控板捏合（把放大倍数交给 SwiftUI 层）的滚动视图。
final class CanvasScaleScrollView: NSScrollView {
    /// 捏合/外部缩放请求（参数是「目标倍数」）。
    var onScaleRequest: ((CGFloat) -> Void)?
    /// 视口宽度变化（窗口缩放）时重排内容
    var onViewportResize: (() -> Void)?
    /// 滚动时通知（用于按可见范围裁剪渲染）
    var onScroll: (() -> Void)?

    override func reflectScrolledClipView(_ cView: NSClipView) {
        super.reflectScrolledClipView(cView)
        onScroll?()
    }
    private var lastViewportWidth: CGFloat = 0

    override func layout() {
        super.layout()
        let width = contentView.bounds.width
        if width > 0, abs(width - lastViewportWidth) > 0.5 {
            lastViewportWidth = width
            onViewportResize?()
        }
    }

    override func magnify(with event: NSEvent) {
        guard let onScaleRequest else { return }
        let point = convert(event.locationInWindow, from: nil)
        let inClip = contentView.convert(point, from: self)
        zoomAnchor = inClip
        onScaleRequest(1.0 + event.magnification)
    }

    /// 缩放锚点（clip view 坐标）：缩放后让这一点下的内容保持不动。
    var zoomAnchor: CGPoint?

    /// 键盘/菜单缩放时，以鼠标位置为锚点（鼠标不在窗口内则用视口中心）。
    func anchorAtMouse() {
        guard let window else { zoomAnchor = nil; return }
        let inWindow = window.convertPoint(fromScreen: NSEvent.mouseLocation)
        let local = convert(inWindow, from: nil)
        guard bounds.contains(local) else { zoomAnchor = nil; return }
        zoomAnchor = contentView.convert(local, from: self)
    }
}

/// 画布容器：NSScrollView + SwiftUI 画布，缩放通过布局尺寸实现。
struct CanvasScrollViewRepresentable: NSViewRepresentable {
    /// 这块画布的状态容器（宽度/缩放/视口/滚动偏移/布局缓存各自独立）。
    let pane: CanvasPane
    let items: [MediaItem]
    let onSelect: (MediaItem) -> Void
    /// 「适合窗口」全局令牌：只有焦点屏会响应（两块画布共用同一个递增计数）
    var fitToken: Int = 0
    /// 画布内容顶部内缩（分屏时 = 屏标题行高度）
    var contentTopInset: CGFloat = 0
    var grouping: CanvasGrouping = .hour
    var showHiddenImages: Bool = false
    var fileNameAlwaysVisible: Bool = false
    var duplicateCounts: [URL: Int] = [:]

    /// 画布背景：浅色 #F6F6F6 / 深色 #1C1C1E（动态色，随系统外观切换）。
    static let canvasBackground: NSColor = NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return isDark
            ? NSColor(calibratedWhite: 0.11, alpha: 1.0)   // #1C1C1E
            : NSColor.white                                  // 浅色下纯白
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = CanvasScaleScrollView()
        scroll.allowsMagnification = false
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        // 滚动条改成 overlay 细条并自动隐藏，透明度再降一半，避免抢画面
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        scroll.verticalScroller?.alphaValue = 0.5
        scroll.horizontalScroller?.alphaValue = 0.5
        scroll.drawsBackground = true
        scroll.backgroundColor = Self.canvasBackground
        pane.width.snap(viewport: max(320, scroll.contentView.bounds.width))
        pane.scrollView = scroll
        scroll.documentView = makeHosting(items, scale: CanvasPane.clampScale(pane.scale.scale),
                                          grouping: grouping, showHiddenImages: showHiddenImages,
                                          fileNameAlwaysVisible: fileNameAlwaysVisible)
        scroll.onScaleRequest = { factor in
            context.coordinator.requestScale(factor: factor)
        }
        context.coordinator.attach(scroll)
        scroll.onScroll = { [weak scroll, weak pane] in
            guard let scroll, let pane else { return }
            MainActor.assumeIsolated {
                let origin = scroll.contentView.bounds.origin
                pane.viewport.update(top: origin.y, height: scroll.contentView.bounds.height)
                pane.scrollOffset.update(top: origin.y, left: origin.x)
            }
        }
        // 滚动 → 更新视口（用于手工 windowing）
        scroll.contentView.postsBoundsChangedNotifications = true
        scroll.contentView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification,
            object: scroll.contentView, queue: .main
        ) { [weak scroll, weak pane] _ in
            guard let scroll, let pane else { return }
            MainActor.assumeIsolated {
                let origin = scroll.contentView.bounds.origin
                pane.viewport.update(top: origin.y, height: scroll.contentView.bounds.height)
                pane.scrollOffset.update(top: origin.y, left: origin.x)
            }
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        let scale = CanvasPane.clampScale(pane.scale.scale)

        // 缩放锚点补偿：缩放前后让锚点下的内容保持在同一屏幕位置
        if let canvas = scroll as? CanvasScaleScrollView,
           let oldScale = context.coordinator.lastScale, abs(oldScale - scale) > 0.0001 {
            // 有鼠标锚点：绕着光标缩放（光标下的内容不动）。
            // 没有锚点（键盘 ⌘+ / 菜单，光标不在窗口内）：绕视口中心缩放，
            // 但**水平方向保持不动**——文档比视口宽是因为个别行出血，
            // 按中心把 x 放大 4 倍会一头扎进窄行右侧的空白区，看起来像整屏没了。
            let explicitAnchor = canvas.zoomAnchor
            let anchor = explicitAnchor
                ?? CGPoint(x: scroll.contentView.bounds.width / 2, y: scroll.contentView.bounds.height / 2)
            let ratio = scale / oldScale
            let origin = scroll.contentView.bounds.origin
            let anchorInDoc = CGPoint(x: origin.x + anchor.x, y: origin.y + anchor.y)
            var newOrigin = CGPoint(x: anchorInDoc.x * ratio - anchor.x,
                                    y: anchorInDoc.y * ratio - anchor.y)
            if explicitAnchor == nil { newOrigin.x = origin.x }
            // 夹到新的可滚动范围：锚点补偿会把 origin 推出内容边界，
            // 推出去以后窗口只看到文档外的空白，看起来就像「放大后整屏没了」。
            let clip = scroll.contentView.bounds.size
            let newSize = contentSize(for: items, scale: scale, width: clip.width)
            newOrigin.x = min(max(0, newOrigin.x), max(0, newSize.width - clip.width))
            newOrigin.y = min(max(0, newOrigin.y), max(0, newSize.height - clip.height))
            // 关键：**不要立刻滚**。缩放后的内容尺寸是异步写回 hostingView 的，
            // 先滚会滚进「旧画面还没铺到」的区域，屏幕停在旧帧上，看起来就是一片空白/半截图。
            // 记下目标位置，等 onContentSize 把新尺寸落地后再滚（另加 120ms 兜底）。
            context.coordinator.pendingZoomOrigin = newOrigin
            canvas.zoomAnchor = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak scroll, weak coordinator = context.coordinator] in
                guard let scroll, let coordinator else { return }
                coordinator.applyPendingZoom(in: scroll)
            }
        }

        if let hosting = scroll.documentView as? NSHostingView<CanvasSurface> {
            let signature = items.signature
            if context.coordinator.lastScale != scale {
                context.coordinator.lastScale = scale
            }
            if context.coordinator.lastItemsSignature != signature
                || context.coordinator.lastGrouping != grouping
                || context.coordinator.lastShowHidden != showHiddenImages
                || context.coordinator.lastFileNameAlways != fileNameAlwaysVisible
                || context.coordinator.lastContentTopInset != contentTopInset {
                context.coordinator.lastItemsSignature = signature
                context.coordinator.lastGrouping = grouping
                context.coordinator.lastShowHidden = showHiddenImages
                context.coordinator.lastFileNameAlways = fileNameAlwaysVisible
                context.coordinator.lastContentTopInset = contentTopInset
                hosting.rootView = CanvasSurface(
                    pane: pane,
                    widthStore: pane.width,
                    scaleStore: pane.scale,
                    items: items,
                    grouping: grouping,
                    showHiddenImages: showHiddenImages,
                    fileNameAlwaysVisible: fileNameAlwaysVisible,
                    contentTopInset: contentTopInset,
                    duplicateCounts: duplicateCounts,
                    onSelect: onSelect,
                    onContentSize: { size in
                        hosting.setFrameSize(NSSize(width: size.width, height: size.height))
                        // 大画布换尺寸后，AppKit 可能沿用旧 tiles；显式标脏，避免「新尺寸 + 旧画面」
                        hosting.needsLayout = true
                        hosting.needsDisplay = true
                        hosting.layer?.setNeedsDisplay()
                        hosting.layoutSubtreeIfNeeded()
                        DispatchQueue.main.async { [weak scroll, weak coordinator = context.coordinator] in
                            guard let scroll, let coordinator else { return }
                            coordinator.applyPendingZoom(in: scroll)
                        }
                    }
                )
            }
        }

        // 「适合窗口」请求：令牌是全局的，只有焦点屏执行，另一屏不动
        if fitToken != context.coordinator.lastFitRequest {
            context.coordinator.lastFitRequest = fitToken
            if CanvasPanes.shared.focused.id == pane.id {
                context.coordinator.fitToWindow()
            }
        }
    }

    private func makeHosting(_ items: [MediaItem], scale: CGFloat, grouping: CanvasGrouping,
                             showHiddenImages: Bool, fileNameAlwaysVisible: Bool) -> NSHostingView<CanvasSurface> {
        let hosting = NSHostingView(rootView: CanvasSurface(
            pane: pane,
            widthStore: pane.width,
            scaleStore: pane.scale,
            items: items,
            grouping: grouping,
            showHiddenImages: showHiddenImages,
            fileNameAlwaysVisible: fileNameAlwaysVisible,
            contentTopInset: contentTopInset,
            duplicateCounts: duplicateCounts,
            onSelect: onSelect,
            onContentSize: { _ in }
        ))
        hosting.wantsLayer = false
        hosting.rootView = CanvasSurface(
            pane: pane,
            widthStore: pane.width,
            scaleStore: pane.scale,
            items: items,
            grouping: grouping,
            showHiddenImages: showHiddenImages,
            fileNameAlwaysVisible: fileNameAlwaysVisible,
            duplicateCounts: duplicateCounts,
            onSelect: onSelect,
            onContentSize: { [weak hosting] size in
                hosting?.setFrameSize(NSSize(width: size.width, height: size.height))
            }
        )
        return hosting
    }

    static func clampScale(_ value: CGFloat) -> CGFloat {
        CanvasPane.clampScale(value)
    }

    /// 档位 → 圆角比例（圆角 / 图高）。用户口径（屏幕像素）：
    /// 25%→6、50%→12、100%→24、150%/200%→32；中间档位取最近的档：0.75 归 100%、1.25 归 150%。
    /// 屏幕图高 = 300pt × 档位 × 2，所以比例 = 目标像素 / 屏幕图高像素。
    static func cornerRadiusRatio(for magnification: CGFloat) -> CGFloat {
        let tier: CGFloat
        switch magnification {
        case ..<0.375: tier = 0.25
        case ..<0.75:  tier = 0.5
        case ..<1.25:  tier = 1.0
        case ..<1.75:  tier = 1.5
        default:       tier = 2.0
        }
        let targetPixels: CGFloat = tier <= 1.0 ? 24 * tier : 32
        return targetPixels / (600 * tier)
    }

    /// 内容尺寸：逻辑宽高 × 缩放。走本屏的布局缓存（顺带拿到 docWidth）。
    private func contentSize(for items: [MediaItem], scale: CGFloat, width: CGFloat) -> NSSize {
        let layout = pane.layout.layout(items: items, grouping: grouping,
                                        folderGrouping: CanvasFolderGroupingStore.shared.mode,
                                        scale: scale, width: width,
                                        vGap: 12 * scale, groupBottom: 30 * scale,
                                        pad: 12 * scale,
                                        titleBlock: GroupedCanvasView.groupTitleBlock(scale),
                                        topInset: contentTopInset)
        return NSSize(width: max(width, layout.docWidth).rounded(),
                      height: layout.totalHeight.rounded())
    }

    // MARK: - Coordinator

    @MainActor
    final class Coordinator: NSObject {
        var parent: CanvasScrollViewRepresentable
        var scrollView: NSScrollView?
        var lastFitRequest = 0
        var lastScale: CGFloat?
        var lastGrouping: CanvasGrouping?
        var lastShowHidden: Bool?
        var lastFileNameAlways: Bool?
        var lastContentTopInset: CGFloat?
        var lastItemsSignature: Int?
        /// 缩放锚点补偿的目标位置：等内容尺寸写入后再滚（见 updateNSView）。
        var pendingZoomOrigin: CGPoint?

        func applyPendingZoom(in scroll: NSScrollView) {
            guard let origin = pendingZoomOrigin else { return }
            pendingZoomOrigin = nil
            scroll.contentView.scroll(to: origin)
            scroll.reflectScrolledClipView(scroll.contentView)
        }

        init(_ parent: CanvasScrollViewRepresentable) {
            self.parent = parent
        }

        func attach(_ scroll: NSScrollView) {
            scrollView = scroll
            if let canvas = scroll as? CanvasScaleScrollView {
                canvas.onViewportResize = { [weak self] in
                    self?.rebuildForViewport()
                }
            }
        }

        /// 窗口宽度变化：只更新本屏的宽度 store，由 SwiftUI 自己重排（不重建 hosting view）。
        func rebuildForViewport() {
            guard let scroll = scrollView else { return }
            let pane = parent.pane
            let width = max(320, scroll.contentView.bounds.width)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    pane.width.update(viewport: width)
                }
            }
            // 拖动结束后对齐一次最终宽度（避免最后一帧被 30fps 节流丢掉）
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                MainActor.assumeIsolated {
                    pane.width.snap(viewport: width)
                }
            }
        }

        /// 捏合/菜单缩放：以当前倍数为基准做乘法。
        func requestScale(factor: CGFloat) {
            let current = parent.pane.scale.scale
            parent.pane.scale.set(CanvasPane.clampScale(current * factor))
        }

        /// 「适合窗口」：让纵向大约放下 5 行（布局是响应式的，宽度不再决定密度）。
        func fitToWindow() {
            guard let sv = scrollView else { return }
            let visibleH = sv.contentView.bounds.height
            guard visibleH > 0 else { return }
            let target = (visibleH / 5) / GroupedCanvasView.cellHeight
            parent.pane.scale.set(CanvasPane.clampScale(target))
            // 让内容回到顶部，符合「适合窗口」的预期
            sv.contentView.scroll(to: .zero)
            sv.reflectScrolledClipView(sv.contentView)
        }
    }
}
