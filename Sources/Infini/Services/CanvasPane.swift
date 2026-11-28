import SwiftUI
import AppKit
import Combine

/// 一个「屏」的范围：整个 tab，或 tab 内的某个二级目录（顶部文件夹标签对应的那一段）。
///
/// 为什么要有这一层：分屏的两侧可以是同一 tab 的两个二级目录（附件 1 的用法），
/// 也可以是未来的两个项目文件夹。把「看哪些条目」做成数据，而不是写死两套画布代码。
@MainActor
enum PaneScope: Equatable, Hashable {
    case all
    case folder(String)

    var folder: String? {
        if case .folder(let name) = self { return name }
        return nil
    }

    var title: String {
        switch self {
        case .all: return "全部"
        case .folder(let path):
            if path.isEmpty { return "根目录" }
            // 与分组标题同一口径：完整相对目录，展示末两级
            return GroupedCanvasView.folderDisplayName(path)
        }
    }

    /// 条目是否落在本范围内。
    func contains(_ item: MediaItem) -> Bool {
        switch self {
        case .all: return true
        case .folder(let name): return item.groupFolder == name
        }
    }
}

/// 一块画布的全部可观察状态。
///
/// v0.59.0 之前这些都是 `static let shared` 单例（原因见 `CanvasSelection` 的注释：
/// 画布跑在独立 NSHostingView 里，拿不到外层 environmentObject）。
/// 分屏要求「两块画布各自的滚动/缩放/悬停/图钉/选中」，所以把它们收进一个屏级容器：
/// 单屏模式仍然是同一份状态，只是从「进程唯一」变成「每屏一份」。
@MainActor
final class CanvasPane: ObservableObject, Identifiable {
    let id = UUID()
    /// 本屏显示的范围（整个 tab / 某个二级目录）
    var scope: PaneScope {
        didSet { if scope != oldValue { selection.clear() } }
    }
    /// 本屏绑定的文件夹标签；nil = 跟随当前标签（单屏 / 同文件夹分屏的默认行为）。
    var tabID: URL? {
        didSet { if tabID != oldValue { selection.clear() } }
    }
    /// 本屏当前实际展示的条目（由 ContentView 写入；⇧ 区间、框选、拼图的作用域都读它）
    var items: [MediaItem] = []
    /// 本屏的滚动视图（由 CanvasScrollViewRepresentable 在 makeNSView 登记）
    weak var scrollView: NSScrollView?

    let width = CanvasWidthStore()
    let scale = CanvasScaleStore()
    let viewport = CanvasViewport()
    let scrollOffset = CanvasScrollOffset()
    let hover = CanvasHover()
    let pin = CanvasPinStore()
    let frames = CanvasLayoutStore()
    let selection = CanvasSelection()
    /// 每屏一份布局缓存：共用一份会在两块画布之间互相顶掉（实测 1500 项 5.0ms → 0.001ms）。
    let layout = LayoutCache()

    nonisolated init(scope: PaneScope, tabID: URL? = nil) {
        self.scope = scope
        self.tabID = tabID
    }

    // MARK: - 滚动路由（替代原来的 CanvasScroller 静态单槽 handler）
    //
    // 之前这五个 handler 是全局静态变量，后创建的 scroll view 会覆盖前者，
    // 分屏后「滚到选中 / 回到顶部 / 跳到分组」只能对一屏生效。

    func reveal(_ url: URL) {
        guard let scrollView, let frame = frames.frames[url] else { return }
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: max(0, frame.minY - 24)))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    func scrollToTop() {
        guard let scrollView else { return }
        scrollView.contentView.scroll(to: .zero)
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    func scroll(toY y: CGFloat) {
        guard let scrollView else { return }
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: max(0, y)))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    /// 缩放到当前选中（⇧2）：按帧并集算目标缩放，缩完把中心滚到视口中心。
    func zoomToSelection() {
        guard let scrollView else { return }
        let ids = selection.orderedIDs
        let rects = ids.compactMap { frames.frames[$0] }
        guard !rects.isEmpty else { return }
        let union = rects.dropFirst().reduce(rects[0]) { $0.union($1) }
        let viewport = scrollView.contentView.bounds.size
        guard union.width > 1, union.height > 1 else { return }
        let current = max(0.25, scale.scale)
        let fit = min(viewport.width / union.width, viewport.height / union.height) * current
        let target = CanvasPane.clampScale(fit * 0.88)
        scale.set(target)
        // 缩放是异步生效的，下一拍再居中
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak scrollView] in
            guard let scrollView else { return }
            let ratio = target / current
            let center = CGPoint(x: union.midX * ratio, y: union.midY * ratio)
            let origin = CGPoint(x: max(0, center.x - viewport.width / 2),
                                 y: max(0, center.y - viewport.height / 2))
            scrollView.contentView.scroll(to: origin)
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }
    }

    static func clampScale(_ value: CGFloat) -> CGFloat { max(0.25, min(4.0, value)) }
}

/// 当前窗口里的所有屏。单屏 = 1 个；分屏 = 2 个（左/右）。
///
/// 分屏时「焦点屏」决定工具栏/快捷键/操作条/预览的作用对象；
/// 未分屏时焦点屏就是 `panes[0]`，与 v0.58.3 的行为一致。
@MainActor
final class CanvasPanes: ObservableObject {
    static let shared = CanvasPanes()

    @Published private(set) var panes: [CanvasPane]
    @Published private(set) var focusedIndex: Int = 0

    /// 焦点屏的选中/图钉变化要冒泡出来：ContentView 据此刷新操作条与图钉状态。
    private var forwarders = Set<AnyCancellable>()

    var focused: CanvasPane { panes[min(max(0, focusedIndex), panes.count - 1)] }
    var isSplit: Bool { panes.count > 1 }
    var left: CanvasPane? { isSplit ? panes[0] : nil }
    var right: CanvasPane? { isSplit ? panes[1] : nil }

    private init() {
        panes = [CanvasPane(scope: .all)]
        forwardFocused()
    }

    func focus(_ pane: CanvasPane) {
        guard let index = panes.firstIndex(where: { $0.id == pane.id }), index != focusedIndex else { return }
        focusedIndex = index
        forwardFocused()
    }

    /// 进入左右分屏。两个屏的缩放继承当前焦距，避免一进来一屏大屏一小屏。
    func enterSplit(left leftScope: PaneScope, right rightScope: PaneScope) {
        guard !isSplit else { return }
        let base = focused.scale.scale
        let left = CanvasPane(scope: leftScope)
        let right = CanvasPane(scope: rightScope)
        for pane in [left, right] {
            pane.scale.set(base)
            pane.width.snap(viewport: focused.width.viewportWidth)
        }
        panes = [left, right]
        focusedIndex = 0
        forwardFocused()
    }

    func exitSplit() {
        guard isSplit else { return }
        let current = focused
        let single = CanvasPane(scope: .all)
        single.scale.set(current.scale.scale)
        single.width.snap(viewport: current.width.viewportWidth)
        // 退出分屏不丢挑好的图：焦点屏的选中带回来（条目都在同一个 tab 里）
        single.selection.set(current.selection.orderedIDs)
        panes = [single]
        focusedIndex = 0
        forwardFocused()
    }

    /// 交换左右两屏（保留各自状态与选中）。
    func swap() {
        guard isSplit else { return }
        let current = focused.id
        panes = [panes[1], panes[0]]
        focusedIndex = panes.firstIndex(where: { $0.id == current }) ?? 0
        forwardFocused()
    }

    /// 某一屏换范围（例如从标签条把另一个目录换到这一屏）。
    func setScope(_ scope: PaneScope, for pane: CanvasPane) {
        pane.scope = scope
    }

    private func forwardFocused() {
        forwarders.removeAll()
        let pane = focused
        pane.selection.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &forwarders)
        pane.pin.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &forwarders)
        // 缩放：工具栏百分比、边界置灰都读焦点屏这一份（和分屏前一样，捏合时整条工具栏刷新）
        pane.scale.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &forwarders)
    }
}

// MARK: - 全局门面（焦点屏）
//
// 这些 `static var shared` 让既有的全局入口（快捷键、操作条、预览、菜单）继续工作，
// 语义从「唯一的画布」变成「焦点屏的画布」。画布子树内部**不要**用它们，一律显式接收 pane。

extension CanvasPane {
    static var main: CanvasPane { CanvasPanes.shared.focused }
}

extension CanvasSelection {
    static var shared: CanvasSelection { CanvasPanes.shared.focused.selection }
}

extension CanvasViewport {
    static var shared: CanvasViewport { CanvasPanes.shared.focused.viewport }
}

extension CanvasScrollOffset {
    static var shared: CanvasScrollOffset { CanvasPanes.shared.focused.scrollOffset }
}

extension CanvasHover {
    static var shared: CanvasHover { CanvasPanes.shared.focused.hover }
}

extension CanvasPinStore {
    static var shared: CanvasPinStore { CanvasPanes.shared.focused.pin }
}

extension CanvasLayoutStore {
    static var shared: CanvasLayoutStore { CanvasPanes.shared.focused.frames }
}

extension CanvasWidthStore {
    static var shared: CanvasWidthStore { CanvasPanes.shared.focused.width }
}

extension CanvasScaleStore {
    static var shared: CanvasScaleStore { CanvasPanes.shared.focused.scale }
}

extension LayoutCache {
    static var shared: LayoutCache { CanvasPanes.shared.focused.layout }
}

/// 画布的滚动/导航入口，统一路由到焦点屏。
@MainActor
enum CanvasScroller {
    static func reveal(_ id: URL) { CanvasPanes.shared.focused.reveal(id) }
    static func scrollToTop() { CanvasPanes.shared.focused.scrollToTop() }
    static func scroll(toY y: CGFloat) { CanvasPanes.shared.focused.scroll(toY: y) }
    static func zoomToSelection() { CanvasPanes.shared.focused.zoomToSelection() }
}
