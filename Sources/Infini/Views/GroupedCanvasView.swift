import SwiftUI

/// 按创建时间「小时段」分组的流式画布：
/// - 同一小时段的图片归为一组，时间以大标题形式显示在组首（每张图下方不再重复标注）；
/// - 图片高度统一（cellHeight），宽度 = 高度 × 原图宽高比（w/h），完整等比显示不裁切；
/// - 单行宽度自适应（逐张累计宽度），按可用宽度换行，不再限制单行张数；
/// - 布局运行在固定「逻辑宽度」坐标系中，由外层 NSScrollView 的 magnification 整体缩放，
///   缩放档位线性作用于图片高度与圆角（50% 档：图高 150pt = Retina 300px、圆角 4pt = 8px）。
///
/// 单行方案调研结论：主流图片管理器缩略图高度集中在 120–200pt 为密集浏览态，
/// 本应用定位「画布式大图浏览」，基准取 300pt（100% 档；50% 档即 150pt / Retina 300px）。
/// 画布聚合方式：按小时 / 按天。
enum CanvasGrouping: String, CaseIterable, Identifiable {
    case all
    case hour
    case day

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all:  return "全部"
        case .hour: return "按小时"
        case .day:  return "按天"
        }
    }

    var symbol: String {
        switch self {
        case .all:  return "square.grid.2x2"
        case .hour: return "clock"
        case .day:  return "calendar"
        }
    }
}

/// 目录分组口径：完整目录 / 只按一级目录（把子目录合并进来）。
enum FolderGrouping: String, CaseIterable, Identifiable {
    case full
    case root
    case rootOnly
    case rootFirst

    var id: String { rawValue }

    var title: String {
        switch self {
        case .full: return "完整目录"
        case .root: return "一级目录"
        case .rootOnly: return "仅根目录文件"
        case .rootFirst: return "根目录优先"
        }
    }

    func folder(of item: MediaItem) -> String {
        switch self {
        case .full: return item.groupFolder
        case .root: return item.groupFolderRoot
        case .rootOnly: return ""
        case .rootFirst: return item.relativeFolder.isEmpty ? "根目录" : "子目录"
        }
    }
}

struct GroupedCanvasView: View {
    /// 本屏状态（v0.59.0：不再读进程级单例，两块画布才能各自滚动/缩放/钉住）
    let pane: CanvasPane
    /// 可见范围（用于裁剪渲染；不影响布局结果）
    @ObservedObject var viewport: CanvasViewport
    @ObservedObject var pinStore: CanvasPinStore
    let items: [MediaItem]
    let onSelect: (MediaItem) -> Void
    /// 当前缩放档位对应的圆角比例（圆角 / 图高）。各档目标：
    /// 25%→6px、50%→12px、100%→24px、150%/200%→32px（屏幕像素）。
    var radiusRatio: CGFloat = ThumbnailEngine.cornerRadiusRatio
    /// 聚合方式（按小时 / 按天）
    var grouping: CanvasGrouping = .hour
    /// 目录口径（完整目录 / 一级目录）
    var folderGrouping: FolderGrouping = .full
    /// 是否显示被隐藏的图片
    var showHiddenImages: Bool = false
    /// 当前缩放（1 = 100%）。布局按这个值等比放大，文字/线条保持矢量清晰，不再用 scaleEffect。
    var scale: CGFloat = 1
    /// 文件名是否常显：常显时行距与组标题下留白要更大，否则标签会压到上一行/标题
    var fileNameAlwaysVisible: Bool = false
    /// 画布可用逻辑宽度（含内边距）；0 表示用默认逻辑宽度
    var availableWidth: CGFloat = 0
    /// 疑似重复计数（指纹相同）；用于卡片角标
    var duplicateCounts: [URL: Int] = [:]
    /// 顶部内缩（分屏时 = 屏标题行高度）：第一组从它下面开始，图往毛玻璃底下滚
    var contentTopInset: CGFloat = 0

    // 实例度量：全部乘 scale，让 SwiftUI 以最终尺寸排版（文字不会被位图放大）
    private var pad: CGFloat { Self.padding * scale }
    private var hGap: CGFloat { Self.gap * scale }
    private var vGap: CGFloat { Self.gap * scale }        // 行距 = 左右间距（名称已移到图片内）
    private var groupBottom: CGFloat { Self.groupBottomPadding * scale }
    private var titleSize: CGFloat { Self.groupTitleSize(scale) }
    private var titlePad: CGFloat { 8 * scale }
    private var canvasWidth: CGFloat { availableWidth > 0 ? availableWidth : Self.logicalWidth * scale }
    private var contentW: CGFloat { canvasWidth - pad * 2 }

    /// 顶部文件夹标签条的固定高度：ContentView 的标签条与图钉层的下让位共用这一个数。
    static let folderTabsHeight: CGFloat = 30

    /// 组标题是「画布 chrome」，不跟内容一起线性放大：
    /// 100% 档 13pt，150% 起封顶；25% 给 10pt 下限保证可读。
    /// 依据：参考产品在 100%/150% 两档的日期标题几乎同高，而我们的标题会从 17 长到 25.5，显得又大又重。
    static func groupTitleSize(_ scale: CGFloat) -> CGFloat {
        min(13, max(10, 9 + 4 * scale))
    }

    /// 组标题占用的纵向块（标题 + 与首行间距）：字号封顶后，间距也不再按 32×scale 膨胀。
    static func groupTitleBlock(_ scale: CGFloat) -> CGFloat {
        groupTitleSize(scale) + 12
    }

    /// 逻辑图片高度：100% 档 300pt，50% 档 150pt（Retina 屏幕上 = 300 像素，与用户口径一致）。
    static let cellHeight: CGFloat = 300
    /// 逻辑画布总宽（含两侧内边距）：50% 档 = 1200pt，正好铺满默认 1200pt 宽窗口，
    /// 因此「适合窗口」算出的缩放也正好落在默认的 50% 档。
    static let logicalWidth: CGFloat = 2400
    /// 行排布的可用宽度（去掉两侧内边距）。
    static func contentWidth(_ scale: CGFloat = 1) -> CGFloat { (logicalWidth - padding * 2) * scale }

    /// 可用内容宽度：优先用容器传入的视口宽度，未传时退回默认逻辑宽度。
    static func availableContentWidth(scale: CGFloat, width: CGFloat) -> CGFloat {
        let total = width > 0 ? width : logicalWidth * scale
        return max(200, total - padding * 2 * scale)
    }
    static let gap: CGFloat = 12
    /// 行与行之间的垂直间距（水平间距仍用 gap）。
    /// v0.13.1：按用户要求比原来 +50%（12 → 18），让常显文件名落在行间隙里不压上一行图片。
    static let rowGap: CGFloat = 12
    /// 一组结束后的底部留白（原来 20，+50% → 30）。
    static let groupBottomPadding: CGFloat = 30
    static let padding: CGFloat = 12
    /// 内容末尾留白（滚到底时的呼吸空间）
    static let bottomInset: CGFloat = 300

    struct Group: Identifiable {
        let id: String
        let title: String
        let rows: [[MediaItem]]
    }

    private var groups: [Group] {
        pane.layout.groups(items: items, grouping: grouping, folderGrouping: folderGrouping, scale: scale, width: canvasWidth)
    }


    /// 画布坐标空间（左上原点、未缩放）：框选、单元格 frame 都用它。
    static let canvasSpace = "canvasSpace"

    @State private var marqueeStart: CGPoint?
    @State private var marqueeEnd: CGPoint?

    var body: some View {
        ZStack(alignment: .topLeading) {
            // 空白处：点击 = 取消选择；拖拽 = 框选
            Color.clear
                .contentShape(Rectangle())
                .gesture(marqueeGesture)
                .onTapGesture {
                    CanvasPanes.shared.focus(pane)
                    pane.selection.clear()
                }

            canvasContent

            if let rect = marqueeRect {
                Rectangle()
                    .fill(Color.accentColor.opacity(0.12))
                    .overlay(
                        Rectangle().strokeBorder(Color.accentColor.opacity(0.9), lineWidth: 1)
                    )
                    .frame(width: rect.width, height: rect.height)
                    .offset(x: rect.minX, y: rect.minY)
                    .allowsHitTesting(false)
            }
        }
        .coordinateSpace(name: Self.canvasSpace)

    }

    /// 顶部文件夹标签条是否露出（与 ContentView 的 `showsFolderSwitcher` 同口径）。
    /// 图钉组要落在它下面，所以这里必须保留标签条、不能用「钉住就隐藏」。
    private func folderTabsVisible(in layout: CanvasLayout) -> Bool {
        let folders = Set(layout.groups.map { Self.folderOf($0.id) })
        return folders.count > 1 && viewport.top > 30
    }

    /// 当前钉住的组；不存在（被筛选掉/换分组）就不画。
    private func pinnedInfo(in layout: CanvasLayout) -> CanvasLayout.GroupInfo? {
        guard let id = pinStore.pinnedGroupID else { return nil }
        return layout.groups.first { $0.id == id }
    }

    /// 点图钉：切换钉住状态；钉一个还没滚到顶部的组时，先把它滚到顶（否则看起来「没反应」）。
    private func togglePin(_ info: CanvasLayout.GroupInfo) {
        let nowPinned = pinStore.toggle(info.id)
        guard nowPinned else { return }
        if info.titleY > pane.scrollOffset.top + 1 {
            pane.scroll(toY: info.titleY)
        }
    }

    private var canvasContent: some View {
        let layout = pane.layout.layout(items: items, grouping: grouping, folderGrouping: folderGrouping,
                                        scale: scale, width: canvasWidth,
                                        vGap: vGap, groupBottom: groupBottom,
                                        pad: pad, titleBlock: Self.groupTitleBlock(scale),
                                        topInset: contentTopInset)
        let top = viewport.top
        let bottom = top + viewport.height
        let overscan = 240 * scale       // 与视口更新步长一致：滚动一屏之内不闪白
        let visibleRows = layout.rows.filter { $0.y < bottom + overscan && $0.y + $0.height > top - overscan }
        return ZStack(alignment: .topLeading) {
            // 组标题（只渲染可见组）
            ForEach(layout.groups.filter { $0.titleY < bottom + overscan && $0.endY > top - overscan }) { info in
                GroupTitle(text: info.title, size: titleSize, bottomPad: 0, topPad: 0,
                           isPinned: pinStore.isPinned(info.id),
                           onTogglePin: { togglePin(info) })
                    .offset(x: 0, y: info.titleY)
            }

            // 行（只渲染可见行）。每行用 EquatableView：滚动换页时，仍留在屏幕里的行
            // 不需要重建 8 个 ThumbnailCell，只有新进入的行才付代价。
            ForEach(visibleRows) { row in
                CanvasRow(
                    pane: pane,
                    row: row,
                    scale: scale,
                    canvasWidth: canvasWidth,
                    radiusRatio: radiusRatio,
                    duplicateCounts: duplicateCounts,
                    showHiddenImages: showHiddenImages
                )
                .equatable()
            }

            // 钉住的那一组：固定在上层，下面内容从它底下滚过去
            if let info = pinnedInfo(in: layout) {
                PinnedGroupLayer(
                    pane: pane,
                    info: info,
                    rows: layout.rows.filter { $0.groupID == info.id },
                    scale: scale,
                    canvasWidth: canvasWidth,
                    duplicateCounts: duplicateCounts,
                    showHiddenImages: showHiddenImages,
                    topInset: folderTabsVisible(in: layout) ? Self.folderTabsHeight : contentTopInset,
                    onTogglePin: { togglePin(info) }
                )
            }
        }
        .frame(width: contentW, height: layout.totalHeight, alignment: .topLeading)
        .padding(pad)
    }

    /// 单行：独立 Equatable，滚动时只有新进入视口的行需要重建单元格。
    private struct CanvasRow: View, Equatable {
        let pane: CanvasPane
        let row: CanvasLayout.Row
        let scale: CGFloat
        let canvasWidth: CGFloat
        let radiusRatio: CGFloat
        let duplicateCounts: [URL: Int]
        let showHiddenImages: Bool

        static func == (lhs: CanvasRow, rhs: CanvasRow) -> Bool {
            guard lhs.pane.id == rhs.pane.id,
                  lhs.row.id == rhs.row.id,
                  lhs.row.y == rhs.row.y,
                  lhs.row.height == rhs.row.height,
                  lhs.scale == rhs.scale,
                  lhs.canvasWidth == rhs.canvasWidth,
                  lhs.radiusRatio == rhs.radiusRatio,
                  lhs.showHiddenImages == rhs.showHiddenImages,
                  lhs.row.items == rhs.row.items
            else { return false }
            for item in lhs.row.items {
                if (lhs.duplicateCounts[item.id] ?? 0) != (rhs.duplicateCounts[item.id] ?? 0) {
                    return false
                }
            }
            return true
        }

        var body: some View {
            HStack(alignment: .top, spacing: GroupedCanvasView.gap * scale) {
                ForEach(row.items) { item in
                    ThumbnailCell(
                        pane: pane,
                        item: item,
                        size: GroupedCanvasView.cellSize(for: item, scale: scale, width: canvasWidth),
                        radiusRatio: radiusRatio,
                        duplicateCount: duplicateCounts[item.id] ?? 0,
                        showHiddenImages: showHiddenImages,
                        groupID: row.groupID
                    )
                    .background(
                        GeometryReader { proxy in
                            let frame = proxy.frame(in: .named(GroupedCanvasView.canvasSpace))
                            Color.clear
                                .onAppear { pane.frames.set(frame, for: item.id) }
                                .onChange(of: frame) { _, new in
                                    pane.frames.set(new, for: item.id)
                                }
                        }
                    )
                }
            }
            .offset(x: 0, y: row.y)
        }
    }

    // MARK: - 框选

    private var marqueeRect: CGRect? {
        guard let start = marqueeStart, let end = marqueeEnd else { return nil }
        return CGRect(
            x: min(start.x, end.x),
            y: min(start.y, end.y),
            width: abs(end.x - start.x),
            height: abs(end.y - start.y)
        )
    }

    private var marqueeGesture: some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .named(Self.canvasSpace))
            .onChanged { value in
                if marqueeStart == nil {
                    marqueeStart = value.startLocation
                    CanvasPanes.shared.focus(pane)
                }
                marqueeEnd = value.location
                applyMarqueeSelection()
            }
            .onEnded { _ in
                marqueeStart = nil
                marqueeEnd = nil
            }
    }

    /// 框到的单元格（按画布顺序）即时选中；框选过程中就能看到结果。
    private func applyMarqueeSelection() {
        guard let rect = marqueeRect, rect.width > 2, rect.height > 2 else { return }
        let hits = items
            .map(\.id)
            .filter { pane.frames.frames[$0]?.intersects(rect) ?? false }
        pane.selection.set(hits)
    }

    // MARK: - 布局计算（供画布容器计算 documentView 尺寸，保持同一口径）

    static func makeGroups(_ items: [MediaItem], grouping: CanvasGrouping = .hour,
                           folderGrouping: FolderGrouping = .full,
                           scale: CGFloat = 1, width: CGFloat = 0) -> [Group] {
        let keyFormatter = grouping == .hour ? hourKeyFormatter : dayKeyFormatter
        var buckets: [String: [MediaItem]] = [:]
        var titles: [String: String] = [:]
        var order: [String] = []
        for item in items {
            if folderGrouping == .rootOnly && !item.relativeFolder.isEmpty { continue }
            if grouping == .all {
                // 全部：一个组，忽略目录口径；组内按时间倒序。
                let key = "全部"
                if buckets[key] == nil {
                    order.append(key)
                    titles[key] = "全部"
                }
                buckets[key, default: []].append(item)
                continue
            }
            if folderGrouping == .rootFirst {
                let folder = item.relativeFolder.isEmpty ? "根目录" : "子目录"
                let key = folder + "|"
                if buckets[key] == nil {
                    order.append(key)
                    titles[key] = folder
                }
                buckets[key, default: []].append(item)
                continue
            }
            if folderGrouping == .root {
                // 一级目录模式：整个根目录一组，子目录合并，时间不再切碎。
                let folder = item.groupFolderRoot
                let key = folder + "|"
                if buckets[key] == nil {
                    order.append(key)
                    titles[key] = folder.isEmpty ? "根目录" : folderDisplayName(folder)
                }
                buckets[key, default: []].append(item)
                continue
            }
            let timeKey = keyFormatter.string(from: item.creationDate)
            let folder = item.groupFolder
            let key = folder.isEmpty ? timeKey : folder + "|" + timeKey
            if buckets[key] == nil {
                order.append(key)
                let timeTitle = grouping == .hour ? hourTitle(timeKey) : dayTitle(timeKey)
                titles[key] = folder.isEmpty ? timeTitle : groupTitle(folder: folder, time: timeTitle)
            }
            buckets[key, default: []].append(item)
        }
        // 排序：先按文件夹名（根目录在前），同一文件夹内按时间从新到旧。
        // 这样同一文件夹的分组是连续的，顶部的文件夹标签才能「跳过去就是那一摞」。
        let folders = Array(Set(order.map { folderOf($0) }))
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        let rank = Dictionary(uniqueKeysWithValues: folders.enumerated().map { ($1, $0) })
        var sortedKeys = order.sorted { a, b in
            let fa = rank[folderOf(a)] ?? 0, fb = rank[folderOf(b)] ?? 0
            if fa != fb { return fa < fb }
            return timeOf(a) > timeOf(b)
        }
        if folderGrouping == .rootFirst {
            sortedKeys.sort { a, b in
                let ra = a.hasPrefix("根目录"), rb = b.hasPrefix("根目录")
                return ra && !rb
            }
        }
        return sortedKeys.map { key in
            var items = buckets[key] ?? []
            if grouping == .all || folderGrouping == .root || folderGrouping == .rootFirst {
                items.sort { $0.creationDate > $1.creationDate }
            }
            return Group(
                id: key,
                title: titles[key] ?? key,
                rows: chunkRows(items, scale: scale, width: width)
            )
        }
    }

    /// 组标题：`显示用目录 · 时间`
    static func groupTitle(folder: String, time: String) -> String {
        "\(folderDisplayName(folder)) · \(time)"
    }

    /// 分组标题里展示的目录名：根目录为空；一级目录原样；更深的取**末两级**
    /// （如 `00_跑步角色1_街道/_gpt/ring-set-s2-stride` → `_gpt/ring-set-s2-stride`），避免标题过长。
    static func folderDisplayName(_ path: String) -> String {
        let parts = path.split(separator: "/")
        guard parts.count > 2 else { return path }
        return parts.suffix(2).joined(separator: "/")
    }

    /// 组 id 里的文件夹部分（根目录为空）。
    static func folderOf(_ groupID: String) -> String {
        guard let bar = groupID.firstIndex(of: "|") else { return "" }
        return String(groupID[groupID.startIndex..<bar])
    }

    /// 组 id 里的时间段部分。
    static func timeOf(_ groupID: String) -> String {
        guard let bar = groupID.firstIndex(of: "|") else { return groupID }
        return String(groupID[groupID.index(after: bar)...])
    }

    /// 行拆分：逐张累计「单元宽 + 间距」，超过可用宽度或达上限即换行。
    static func chunkRows(_ items: [MediaItem], scale: CGFloat = 1, width: CGFloat = 0) -> [[MediaItem]] {
        var rows: [[MediaItem]] = []
        var current: [MediaItem] = []
        var currentWidth: CGFloat = 0
        let available = availableContentWidth(scale: scale, width: width)
        for item in items {
            let w = cellSize(for: item, scale: scale, width: width).width + gap * scale
            // 先放进来，再把这一行收掉 —— 于是每行会「多出」半张左右，右侧可以横向滑出来
            current.append(item)
            currentWidth += w
            if currentWidth >= available {
                rows.append(current)
                current = []
                currentWidth = 0
            }
        }
        if !current.isEmpty { rows.append(current) }
        return rows
    }

    /// 画布内容总高度：内边距 + 各组「标题 + 行高 + 间距」。
    /// 静态口径的高度计算（用于离屏探针/尺寸校验），不碰任何一屏的缓存。
    private static let scratchCache = LayoutCache()

    static func contentHeight(for items: [MediaItem], grouping: CanvasGrouping = .hour,
                              folderGrouping: FolderGrouping = .full, scale: CGFloat = 1,
                              width: CGFloat = 0) -> CGFloat {
        scratchCache.layout(items: items, grouping: grouping, folderGrouping: folderGrouping,
                                  scale: scale, width: width,
                                  vGap: gap * scale, groupBottom: groupBottomPadding * scale,
                                  pad: padding * scale, titleBlock: Self.groupTitleBlock(scale)).totalHeight
    }

    private static func legacyContentHeight(for items: [MediaItem], grouping: CanvasGrouping = .hour,
                                            folderGrouping: FolderGrouping = .full, scale: CGFloat = 1,
                                            width: CGFloat = 0) -> CGFloat {
        let groups = makeGroups(items, grouping: grouping, folderGrouping: folderGrouping, scale: scale, width: width)
        var height: CGFloat = padding * scale * 2
        for group in groups {
            height += Self.groupTitleBlock(scale)   // 组标题 + 与首行的间距
            for (index, row) in group.rows.enumerated() {
                height += rowHeight(row, scale: scale, width: width)
                height += (index == group.rows.count - 1 ? groupBottomPadding : rowGap) * scale
            }
        }
        return height + bottomInset * scale
    }

    /// 内容真正需要的宽度（行会略超出视口，取最宽的一行为准）。
    /// 内容实际需要的宽度：必须用**真实可用宽度**算，不能再用固定的 logicalWidth × scale。
    /// 否则高倍时文档宽度会比实际排出的行宽大出一大截，右侧变成空白「死区」，
    /// 缩放锚点补偿一滚进去就整屏空白（⌘+ 放大后看不到内容就是这个）。
    static func requiredWidth(items: [MediaItem], grouping: CanvasGrouping = .hour,
                              folderGrouping: FolderGrouping = .full,
                              scale: CGFloat = 1, width: CGFloat = 0) -> CGFloat {
        let layoutWidth = width > 0 ? width : logicalWidth * scale
        let groups = makeGroups(items, grouping: grouping, folderGrouping: folderGrouping, scale: scale, width: layoutWidth)
        var widest: CGFloat = 0
        for group in groups {
            for row in group.rows {
                let w = row.reduce(0) { $0 + cellSize(for: $1, scale: scale, width: layoutWidth).width + gap * scale }
                widest = max(widest, w)
            }
        }
        return widest + padding * 2 * scale
    }

    static func rowHeight(_ row: [MediaItem], scale: CGFloat = 1, width: CGFloat = 0) -> CGFloat {
        row.map { cellSize(for: $0, scale: scale, width: width).height }.max() ?? cellHeight * scale
    }

    /// 原图宽高比 = 宽 / 高（横向图 > 1，竖向图 < 1）。
    static func aspectRatio(of item: MediaItem) -> CGFloat {
        guard let size = item.pixelSize, size.width > 0, size.height > 0 else {
            return 4.0 / 3.0      // 读不到尺寸时的兜底比例
        }
        return size.width / size.height
    }

    /// 单元尺寸：高度统一取 cellHeight，宽度 = 高度 × 宽高比；
    /// 超宽全景图按可用宽度截断宽度并等比降低高度，避免横向溢出画布。
    static func cellSize(for item: MediaItem, scale: CGFloat = 1, width: CGFloat = 0) -> CGSize {
        let available = availableContentWidth(scale: scale, width: width)
        let aspect = aspectRatio(of: item)
        var height = cellHeight * scale
        var width = height * aspect
        if width > available {
            width = available
            height = width / aspect
        }
        return CGSize(width: width.rounded(), height: height.rounded())
    }

    // MARK: - 时间格式化（主线程调用，共享实例避免重复创建）

    private static let hourKeyFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy-MM-dd HH"
        return f
    }()

    private static let hourTitleFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy年M月d日 HH:mm"
        return f
    }()

    private static let dayKeyFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private static let dayTitleFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy年M月d日"
        return f
    }()

    private static func dayTitle(_ key: String) -> String {
        guard let date = dayKeyFormatter.date(from: key) else { return key }
        return dayTitleFormatter.string(from: date)
    }

    private static func hourTitle(_ key: String) -> String {
        guard let date = hourKeyFormatter.date(from: key) else { return key }
        return hourTitleFormatter.string(from: date)
    }
}


/// 收集每个单元格在画布坐标空间里的 frame（框选用）。
struct CellFramesKey: PreferenceKey {
    static var defaultValue: [URL: CGRect] = [:]
    static func reduce(value: inout [URL: CGRect], nextValue: () -> [URL: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { $1 })
    }
}

/// 组标题：固定显示（不随悬停变化）；右侧一枚图钉，把它钉在视口顶部。
struct GroupTitle: View {
    let text: String
    let size: CGFloat
    let bottomPad: CGFloat
    let topPad: CGFloat
    let isPinned: Bool
    let onTogglePin: () -> Void

    /// 命中区跟着标题字号缩放，但至少 14pt（50% 档也能点到），不超过 22pt。
    private var pinHitSize: CGFloat {
        max(14, min(22, size * 0.9))
    }

    var body: some View {
        HStack(spacing: max(3, size * 0.2)) {
            Text(text)
                .font(.system(size: size, weight: .regular))
                // 钉住时用主色（黑）拉开层级；字重不变
                .foregroundStyle(isPinned ? Color.primary : Color.secondary)
            Button(action: onTogglePin) {
                Image(systemName: isPinned ? "pin.fill" : "pin")
                    .font(.system(size: pinHitSize * 0.62, weight: .semibold))
                    .foregroundStyle(isPinned ? Color.accentColor : Color.secondary.opacity(0.55))
                    .frame(width: pinHitSize, height: pinHitSize)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusable(false)
            .help(isPinned ? "取消钉住这一组" : "钉住这一组：滚动时固定在最上层")
            .accessibilityLabel(isPinned ? "取消钉住这一组" : "钉住这一组")
        }
        .padding(.bottom, bottomPad)
        .padding(.top, topPad)
    }
}

/// 布局缓存：分组 / 换行结果只与「items + 分组方式 + scale + 宽度」有关，不必每次 body 重算。
@MainActor
final class LayoutCache {
    private var key: String = ""
    private var cached: [GroupedCanvasView.Group] = []

    func groups(items: [MediaItem], grouping: CanvasGrouping, folderGrouping: FolderGrouping,
                scale: CGFloat, width: CGFloat) -> [GroupedCanvasView.Group] {
        let newKey = "\(items.signature)|\(grouping.rawValue)|\(folderGrouping.rawValue)|\(Int(scale * 1000))|\(Int(width))"
        if newKey == key { return cached }
        let result = GroupedCanvasView.makeGroups(items, grouping: grouping, folderGrouping: folderGrouping, scale: scale, width: width)
        key = newKey
        cached = result
        return result
    }

    private var layoutKey = ""
    private var layoutCache: CanvasLayout?

    /// 行布局（含每行 y 偏移）：与渲染、文档高度同源。
    func layout(items: [MediaItem], grouping: CanvasGrouping, folderGrouping: FolderGrouping,
                scale: CGFloat, width: CGFloat,
                vGap: CGFloat, groupBottom: CGFloat, pad: CGFloat, titleBlock: CGFloat,
                topInset: CGFloat = 0) -> CanvasLayout {
        let key = "\(items.signature)|\(grouping.rawValue)|\(folderGrouping.rawValue)|\(Int(scale * 1000))|\(Int(width))|t\(Int(topInset))"
        if key == layoutKey, let cachedLayout = layoutCache { return cachedLayout }

        let started = CFAbsoluteTimeGetCurrent()
        let groups = self.groups(items: items, grouping: grouping, folderGrouping: folderGrouping, scale: scale, width: width)
        var rows: [CanvasLayout.Row] = []
        var infos: [CanvasLayout.GroupInfo] = []
        var y = pad + topInset

        // 行宽顺带在这里算：CanvasSurface.body 之前每帧还要再调一次 O(n) 的 requiredWidth，
        // 3000 项时那是 11ms 的重复分组（见 docs/research/split-view.md §5）。
        var widestRow: CGFloat = 0
        for group in groups {
            let titleY = y
            y += titleBlock
            for (index, row) in group.rows.enumerated() {
                let height = GroupedCanvasView.rowHeight(row, scale: scale, width: width)
                let rowWidth = row.reduce(CGFloat(0)) {
                    $0 + GroupedCanvasView.cellSize(for: $1, scale: scale, width: width).width
                        + GroupedCanvasView.gap * scale
                }
                widestRow = max(widestRow, rowWidth)
                rows.append(CanvasLayout.Row(id: "\(group.id)#\(index)", groupID: group.id,
                                             y: y, height: height, items: row))
                y += height
                y += index == group.rows.count - 1 ? groupBottom : vGap
            }
            infos.append(CanvasLayout.GroupInfo(id: group.id, title: group.title, titleY: titleY, endY: y))
        }

        let result = CanvasLayout(rows: rows, groups: infos,
                                  totalHeight: y + pad + GroupedCanvasView.bottomInset * scale,
                                  docWidth: widestRow + pad * 2)
        if ProcessInfo.processInfo.environment["INFINI_PROFILE"] == "1" {
            let ms = (CFAbsoluteTimeGetCurrent() - started) * 1000
            NSLog("[infini-perf] layout n=%d w=%.0f ms=%.2f", items.count, width, ms)
        }
        layoutKey = key
        layoutCache = result
        return result
    }
}

/// 画布行布局结果。
struct CanvasLayout {
    struct Row: Identifiable {
        let id: String
        let groupID: String
        let y: CGFloat
        let height: CGFloat
        let items: [MediaItem]
    }

    struct GroupInfo: Identifiable {
        let id: String
        let title: String
        let titleY: CGFloat
        let endY: CGFloat
    }

    let rows: [Row]
    let groups: [GroupInfo]
    let totalHeight: CGFloat
    /// 内容所需宽度（含两侧内边距）：与行布局同一次循环算出，替代外层的 requiredWidth。
    let docWidth: CGFloat
}
