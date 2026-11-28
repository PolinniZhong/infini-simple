import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// 单张缩略图：无背景框，尺寸由布局层给定（高统一、宽 = 高 × 原图宽高比），
/// 完整等比显示不裁切。时间只保留在组标题，此处不再重复标注。
/// 圆角已由 ThumbnailEngine 烘进缩略图像素，随画布缩放自动等比（50% 档 4pt、100% 档 8pt）。
///
/// 操作层（对齐 Eagle 的「右键即沟通」）：
/// - 单击选中并预览；⌘ 点选/⇧ 范围选择；
/// - 右键：复制图片 / 复制路径 / 在访达中显示 / 导出 / 分享 / 拼图；
/// - 可直接拖到飞书、微信、访达（落地是原文件）。
/// 缩略图解码并发闸门：同时最多 4 个任务，避免滚动时几十个解码抢 CPU/IO。
actor ThumbnailLoadQueue {
    static let shared = ThumbnailLoadQueue()
    private let limit = 3
    private var running = 0
    private var waiters: [(id: UUID, continuation: CheckedContinuation<Bool, Never>)] = []

    /// 取消感知的闸门：cell 滚出屏幕后，等待中的请求必须能被移出队列，
    /// 否则快速滚动会积压几百个「已经取消但还在排队」的请求，新出现的 cell 只能排在它们后面。
    private func acquire() async -> Bool {
        if Task.isCancelled { return false }
        if running < limit {
            running += 1
            return true
        }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(returning: false)
                } else {
                    waiters.append((id, continuation))
                }
            }
        } onCancel: {
            Task { await self.cancel(id) }
        }
    }

    private func cancel(_ id: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        let waiter = waiters.remove(at: index)
        waiter.continuation.resume(returning: false)
    }

    private func release() {
        // 有等待者就把这个 slot 直接交给它（running 不变）；没有才真正释放。
        if !waiters.isEmpty {
            let next = waiters.removeFirst()
            next.continuation.resume(returning: true)
        } else {
            running -= 1
        }
    }

    func load(url: URL, maxPixel: CGFloat, ratio: CGFloat) async -> NSImage? {
        guard await acquire() else { return nil }
        defer { release() }
        if Task.isCancelled { return nil }
        return await Task.detached(priority: .utility) {
            ThumbnailEngine.thumbnail(for: url, maxPixel: maxPixel, radiusRatio: ratio)
        }.value
    }
}

struct ThumbnailCell: View {
    /// 把显示高度量化成像素档位，避免捏合时每帧重算缩略图。
    static func pixelTier(for height: CGFloat) -> Int {
        let target = max(320, height * 2)
        let tiers: [Int] = [320, 640, 1200, 2048]
        return tiers.first { CGFloat($0) >= target } ?? 2048
    }

    /// 本屏状态：选中/悬停/缩放都按屏走（v0.59.0 分屏）
    let pane: CanvasPane
    let item: MediaItem
    let size: CGSize
    /// 当前缩放档位对应的圆角比例（圆角 / 图高），由布局层按档位给出。
    var radiusRatio: CGFloat = ThumbnailEngine.cornerRadiusRatio
    /// 指纹相同的条目数（含自己）；>1 时显示「×N」角标
    var duplicateCount: Int = 0

    @ObservedObject private var selection: CanvasSelection
    @ObservedObject private var ratings = RatingStore.shared
    @ObservedObject private var hiddenStore = HiddenStore.shared
    /// 是否在画布里显示被隐藏的图片（由上层传入，避免子视图 @AppStorage 不刷新）
    var showHiddenImages: Bool = false
    /// 所属分组 id（悬停时用于隐藏该组日期标题）
    var groupID: String = ""
    /// 覆盖「画布缩放」用于文字尺度的判断：图钉层固定 0.75，不能跟着画布放大缩小。
    /// nil = 用全局画布缩放（普通画布）。
    var chromeScale: CGFloat?
    @State private var image: NSImage?
    @ObservedObject private var uiState = AppUIState.shared
    @ObservedObject private var scaleStore: CanvasScaleStore
    @State private var searchFlash = false
    @State private var hovering = false
    /// 文件名显示方式：悬停 / 常显 / 关闭（默认悬停）
    @AppStorage("fileNameDisplay") private var fileNameDisplayRaw = FileNameDisplay.hover.rawValue
    private var fileNameDisplay: FileNameDisplay { FileNameDisplay(rawValue: fileNameDisplayRaw) ?? .hover }
    /// 当前是否显示文件名
    private var showsFileName: Bool {
        switch fileNameDisplay {
        case .hover:  return hovering
        case .always: return true
        case .off:    return false
        }
    }
    /// 复制文件名后的短暂反馈（1.2s）
    @State private var justCopiedName = false

    init(pane: CanvasPane, item: MediaItem, size: CGSize,
         radiusRatio: CGFloat = ThumbnailEngine.cornerRadiusRatio,
         duplicateCount: Int = 0,
         showHiddenImages: Bool = false,
         groupID: String = "",
         chromeScale: CGFloat? = nil) {
        self.pane = pane
        self.item = item
        self.size = size
        self.radiusRatio = radiusRatio
        self.duplicateCount = duplicateCount
        self.showHiddenImages = showHiddenImages
        self.groupID = groupID
        self.chromeScale = chromeScale
        _selection = ObservedObject(wrappedValue: pane.selection)
        _scaleStore = ObservedObject(wrappedValue: pane.scale)
    }

    private var isSelected: Bool { selection.isSelected(item.id) }
    private var rating: Int { ratings.rating(for: item.url) }
    private var isHidden: Bool { hiddenStore.isHidden(item.url) }

    private func copyFileName() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(item.url.lastPathComponent, forType: .string)
        justCopiedName = true
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            justCopiedName = false
        }
    }

    /// 与缩略图一致的圆角（ThumbnailEngine 用同样的比例把像素角切出来）。
    private var cornerRadius: CGFloat {
        max(2, (size.height * radiusRatio).rounded())
    }

    /// 图片悬停：整张压 90% 黑，名字/图标像浮在黑色上；文档卡只压 7%，不遮正文。
    /// 文件名常显时保持 5%，否则整屏图片都发黑。
    private var hoverScrimOpacity: Double {
        if hovering { return item.kind == .image ? 0.15 : 0 }
        if fileNameDisplay == .always { return item.kind == .image ? 0.05 : 0 }
        return 0
    }

    /// 文件名与上方图标的右/上下内边距：同一值才能让两者右对齐。
    private let overlayInset: CGFloat = 8

    /// 文档卡没有压黑遮罩，用 5% 放大作为「选中了」的反馈；图片仍靠压黑。
    private var hoverScale: CGFloat {
        item.kind == .markdown && hovering ? 1.05 : 1.0
    }

    /// 图片名跟组标题同一套字号/字重：25%→10、50%→11、100%→13、150%+→13。
    /// 用画布缩放、而不是单张图的高度：竖图/横图高度不同，但名字必须一样大。
    /// 图钉层传 `chromeScale = 0.75`，名字固定在 12pt，不随画布放大缩小。
    private var nameFontSize: CGFloat {
        item.kind == .image
            ? GroupedCanvasView.groupTitleSize(chromeScale ?? scaleStore.scale)
            : 8
    }

    /// 只有需要显示额外东西时才挂 chrome；普通 cell 退化成「一张图 + 手势」。
    /// 3000 项滚动时，绝大多数 cell 没有悬停/选中/重复，少掉 5 层 overlay 是最大的收益。
    private var hasChrome: Bool {
        showsFileName || hovering || rating > 0 || isSelected || duplicateCount > 1 || searchFlash
            || hoverScrimOpacity > 0 || item.nestedSubpath != nil
    }

    private var imageBase: some View {
        ZStack {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(width: size.width, height: size.height)
            } else {
                // 静态骨架：3000 项快速滚动时，几十个 NSProgressIndicator 一起转会明显拖慢主线程。
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Color.black.opacity(0.045))
                    .frame(width: size.width, height: size.height)
            }
        }
    }

    private var chrome: some View {
        ZStack(alignment: .topLeading) {
            if hoverScrimOpacity > 0 {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Color.black.opacity(hoverScrimOpacity))
                    .frame(width: size.width, height: size.height)
                    .allowsHitTesting(false)
            }
            if duplicateCount > 1 {
                Text("×\(duplicateCount)")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.black.opacity(0.55)))
                    .padding(6)
                    .allowsHitTesting(false)
                    .help("疑似重复：还有 \(duplicateCount - 1) 个同尺寸/同名的文件")
                    .frame(width: size.width, height: size.height, alignment: .topLeading)
            }
            if searchFlash {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Color.accentColor, lineWidth: 3)
                    .shadow(color: Color.accentColor.opacity(0.6), radius: 8)
                    .frame(width: size.width, height: size.height)
                    .allowsHitTesting(false)
            }
            if showsFileName {
                HStack(alignment: .bottom, spacing: 5) {
                    Text(item.url.lastPathComponent)
                        .font(.system(size: nameFontSize,
                                     weight: item.kind == .image ? .regular : .light))
                        .lineLimit(1)
                        .multilineTextAlignment(.trailing)
                        .truncationMode(item.kind == .image ? .tail : .middle)
                        .foregroundStyle(.white)
                        .frame(width: max(70, size.width - 44), alignment: .trailing)
                        .allowsHitTesting(false)

                    Button {
                        copyFileName()
                    } label: {
                        Image(systemName: justCopiedName ? "checkmark" : "square.on.square")
                            .font(.system(size: max(9, nameFontSize - 2), weight: .medium))
                            .foregroundStyle(justCopiedName ? Color.green : Color.white)
                            .frame(width: 16, height: 16)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .focusable(false)
                    .help("复制文件名")
                }
                .padding(.vertical, 1)
                .padding(.trailing, overlayInset)
                .padding(.bottom, overlayInset)
                .frame(width: size.width, height: size.height, alignment: .bottomTrailing)
                .transition(.opacity)
            }
            if hovering || rating > 0 {
                VStack(alignment: .trailing, spacing: 6) {
                    Button {
                        let next = rating > 0 ? 0 : 1
                        RatingStore.shared.set(next, for: [item.url])
                        pane.selection.selectOnly(item.id)
                    } label: {
                        StarIcon(filled: rating > 0, size: 11)
                            .frame(width: 16, height: 16)
                    }
                    .buttonStyle(.plain)
                    .focusable(false)
                    .help(rating > 0 ? "取消收藏" : "收藏")

                    Button {
                        CanvasController.shared.setHidden(!isHidden, for: [item], in: pane)
                    } label: {
                        Image(systemName: isHidden ? "eye" : "eye.slash")
                            .font(.system(size: 9.6, weight: .regular))
                            .foregroundStyle(isHidden ? Color.accentColor : Color.white)
                            .frame(width: 16, height: 16)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .focusable(false)
                    .help(isHidden ? "取消隐藏" : "隐藏这张（挑图用）")
                }
                .padding(.trailing, overlayInset)
                .padding(.top, overlayInset)
                .opacity(hovering ? 1 : 0.92)
                .frame(width: size.width, height: size.height, alignment: .topTrailing)
            }
            // 这张图在子目录里（如 `_gpt/ring-set-s2-stride`）：常显一个小角标，
            // 避免它在画布上和顶层图混在一起、用户却去顶层文件夹找它。
            if let subpath = item.nestedSubpath {
                let folderName = (subpath as NSString).lastPathComponent
                HStack(spacing: 3) {
                    Image(systemName: "folder")
                        .font(.system(size: 7, weight: .semibold))
                    Text(folderName)
                        .font(.system(size: 8.5, weight: .medium))
                        .lineLimit(1)
                }
                .foregroundStyle(Color.white.opacity(0.92))
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(Capsule().fill(Color.black.opacity(0.45)))
                .padding(overlayInset)
                .frame(width: size.width, height: size.height, alignment: .bottomLeading)
                .help("这张图在子目录：\(subpath)")
                .allowsHitTesting(false)
            }
            if isSelected {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Color.accentColor, lineWidth: 3)
                    .frame(width: size.width, height: size.height)
                    .allowsHitTesting(false)
            }
        }
        .frame(width: size.width, height: size.height)
    }

    var body: some View {
        imageBase
            .frame(width: size.width, height: size.height)
            .overlay {
                if hasChrome { chrome }
            }
            .onChange(of: uiState.searchHitToken) { _, _ in
                guard uiState.searchHitURL == item.id else { return }
                searchFlash = true
                Task {
                    try? await Task.sleep(nanoseconds: 1_600_000_000)
                    if uiState.searchHitURL == item.id { searchFlash = false }
                }
            }
            .animation(.easeOut(duration: 0.12), value: hovering)
            .onContinuousHover { phase in
                switch phase {
                case .active(_):
                    hovering = true
                    if !groupID.isEmpty { pane.hover.enter(groupID) }
                case .ended:
                    hovering = false
                    if !groupID.isEmpty { pane.hover.leave(groupID) }
                }
            }
            .scaleEffect(hoverScale)
            .animation(.easeOut(duration: 0.14), value: hovering)
            .contentShape(Rectangle())
            // 单击 = 只选择；双击 = 选中并预览。
            // 用事件自带的 clickCount 判断，而不是 `.onTapGesture(count:)`：
            // 两者同时挂时双击会被单击手势吃掉（实机验证过）。
            .onTapGesture {
                let clickCount = NSApp.currentEvent?.clickCount ?? 1
                CanvasController.shared.handleClick(
                    item,
                    modifiers: [],
                    openPreview: clickCount >= 2,
                    in: pane
                )
            }
            // ⌘ 点选 / ⇧ 范围选择：用 SwiftUI 自带的带修饰键手势，避免依赖全局修饰键状态
            .highPriorityGesture(
                TapGesture().modifiers(.command).onEnded {
                    CanvasController.shared.handleClick(item, modifiers: .command, in: pane)
                }
            )
            .highPriorityGesture(
                TapGesture().modifiers(.shift).onEnded {
                    CanvasController.shared.handleClick(item, modifiers: .shift, in: pane)
                }
            )
            .contextMenu { menu }
            .onDrag {
                NSItemProvider(contentsOf: item.url) ?? NSItemProvider()
            }
            .task(id: "\(item.id.absoluteString)|\(Int(radiusRatio * 100_000))|\(Self.pixelTier(for: size.height))") {
            // 缩略图按档位取（150/300/600/1200/2048 像素），捏合缩放时不会每一帧重新解码
            let ratio = radiusRatio
            let targetPixels = CGFloat(Self.pixelTier(for: size.height))
            // 高倍档先垫一张 320 档（通常在内存/磁盘里，几十毫秒）：放大瞬间不会满屏转圈，
            // 高清版在后台就位后再替换。
            if image == nil, targetPixels > 320, ThumbnailCache.shared.image(for: item.url) != nil {
                let low = await Task.detached(priority: .userInitiated) {
                    ThumbnailEngine.thumbnail(for: item.url, maxPixel: 320, radiusRatio: ratio)
                }.value
                if !Task.isCancelled, let low { image = low }
            }
            // 已经有图时，档位升级先等一下：捏合过程中不要为每个中间档位解码
            if image != nil {
                try? await Task.sleep(nanoseconds: 220_000_000)
                if Task.isCancelled { return }
            }
            let thumb = await ThumbnailLoadQueue.shared.load(url: item.url, maxPixel: targetPixels, ratio: ratio)
            // 只有拿到新图才替换：高倍档解码失败时保留手上这张（低倍）图，不要退回转圈
            if !Task.isCancelled, let thumb { image = thumb }
        }
    }

    /// 菜单动作先把自己这一屏变成焦点屏：只看已选 / 缩放到选中 / 全选都读焦点屏。
    private func focusThen(_ body: () -> Void) {
        CanvasPanes.shared.focus(pane)
        body()
    }

    // MARK: - 右键菜单

    /// 右键目标：点在已选中的图上 → 操作整个选中集；点在未选中的图上 → 只操作它。
    /// 注意这里**不能**顺手改选中状态：菜单在 body 求值期构建，改 @Published 会触发
    /// “Publishing changes from within view updates”，进而出现渲染异常。
    private var contextTargets: [MediaItem] {
        pane.selection.isSelected(item.id)
            ? CanvasController.shared.selectionItems(in: pane)
            : [item]
    }

    @ViewBuilder
    private var menu: some View {
        let targets = contextTargets
        let onlyImages = targets.allSatisfy { $0.kind.isImage }
        // 拼图只算「当前画布可见 + 选中 + 图片」，菜单张数与真正输出一致。
        let collageTargets = CanvasController.shared.collageItems(targets)
        let collageCount = min(collageTargets.count, CollageComposer.maxImages)
        // 只有单选时才谈「另一份」；重复列表留到点击时再算，别在每次布局时扫全库
        let hasDuplicates = targets.count == 1 && duplicateCount > 1

        // 这张图实际在哪个子目录：裁剪默认存原图同目录，二级目录里容易"找不到"
        if let subpath = item.nestedSubpath {
            Button("子目录：\(subpath)") {}
                .disabled(true)
        }
        Button("预览") {
            CanvasController.shared.openPreview(item, in: pane)
        }
        if targets.count == 1, item.kind == .markdown {
            Button("在右边栏预览") { AppUIState.shared.sidePreviewItem = item }
                .help("右边栏打开这篇文档，画布留着看图（双击仍是全屏阅读）")
        }
        if hasDuplicates {
            Button(duplicateCount == 2 ? "显示重复的另一份" : "显示另外 \(duplicateCount - 1) 份重复") {
                if let first = targets.first { CanvasController.shared.showDuplicates(of: first) }
            }
            .help("把同指纹的文件一起选中，在「只看已选」里对照")
        }
        Divider()
        Button(onlyImages
               ? (targets.count > 1 ? "复制 \(targets.count) 张图片" : "复制图片")
               : (targets.count > 1 ? "复制 \(targets.count) 个文件" : "复制文件")) {
            CanvasController.copyImages(targets)
        }
        Button("复制路径") {
            CanvasController.copyPaths(targets)
        }
        Button("复制文件名") {
            CanvasController.copyNames(targets)
        }
        let allFavorited = targets.allSatisfy { RatingStore.shared.rating(for: $0.url) > 0 }
        Button(allFavorited ? "取消收藏" : "收藏") {
            CanvasController.shared.setFavorite(!allFavorited, for: targets, in: pane)
        }
        Divider()
        // 挑图动作：与快捷键 S / T / B / ⇧2 / X 等价，右键也能找到
        Button("只看已选 \(targets.count) 张") { focusThen { AppUIState.shared.onlySelectedToken += 1 } }
        if targets.count == 1, TrayStore.shared.contains(item.id) {
            Button("从候选篮移出") { TrayStore.shared.toggle([item.id]) }
        } else {
            Button("收进候选篮") { TrayStore.shared.toggle(targets.map(\.id)) }
        }
        if !TrayStore.shared.isEmpty {
            Button("只看候选篮（\(TrayStore.shared.count)）") { AppUIState.shared.onlyTrayToken += 1 }
        }
        Button("缩放到选中") { focusThen { AppUIState.shared.zoomToSelectionToken += 1 } }
        Button("隐藏") { CanvasController.shared.setHidden(true, for: targets, in: pane) }
        Divider()
        Button("在访达中显示") {
            CanvasController.reveal(targets)
        }
        Button("导出到文件夹…") {
            CanvasController.export(targets)
        }
        Button("分享…") {
            CanvasController.share(targets)
        }
        Divider()
        Button("拼成一张图…（\(collageCount) 张）") {
            CanvasController.exportCollage(collageTargets)
        }
        .disabled(collageCount < 2)
        Button("复制拼图") {
            CanvasController.copyCollage(collageTargets)
        }
        .disabled(collageCount < 2)
        Divider()
        Button("全选") {
            CanvasController.shared.selectAllVisible(in: pane)
        }
        Button("取消选择") {
            pane.selection.clear()
        }
        .disabled(selection.isEmpty)
    }
}

/// 圆角星星：尖角用 round join 描边打圆，比 SF Symbol 的锐角柔和。
struct StarIcon: View {
    var filled: Bool
    var size: CGFloat = 10

    var body: some View {
        RoundedStar()
            .fill(filled ? Color.yellow : Color.clear)
            .overlay(
                // 未收藏只画线（70% 白，和隐藏图标一致），已收藏实心黄
                RoundedStar()
                    .stroke(filled ? Color.yellow : Color.white.opacity(0.7),
                            style: StrokeStyle(lineWidth: filled ? 0.9 : 1.4, lineJoin: .round))
            )
            .frame(width: size, height: size)
            .shadow(color: .black.opacity(0.35), radius: 0.8, y: 0.3)
    }
}

/// 五角星路径（默认向上）。
struct RoundedStar: Shape {
    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let outer = min(rect.width, rect.height) / 2
        let inner = outer * 0.42
        var path = Path()
        for i in 0..<10 {
            let radius = i.isMultiple(of: 2) ? outer : inner
            let angle = -CGFloat.pi / 2 + CGFloat(i) * .pi / 5
            let point = CGPoint(x: center.x + cos(angle) * radius,
                                y: center.y + sin(angle) * radius)
            if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        path.closeSubpath()
        return path
    }
}
