import SwiftUI
import AppKit

/// 全屏预览层（遵循 macOS HIG 的浮层预览形态）：
/// - 背景：抓一张画布快照做 CoreImage 均匀模糊 + 饱和度 50%，再叠 30% #F6F6F6，
///   让「背后画布的颜色透上来」而不是一块不透明的灰（参数见 CanvasSnapshot）；
/// - 左侧：同一小时段的缩略图列表，当前图高亮，点选即切换（参考 Codex / Knit 的大图预览）；
/// - 右侧：图片最大占应用窗口的 80%，四周留呼吸空间，带柔和投影；
/// - 交互：捏合缩放、拖拽平移、双击复位；← → 切图，Esc 关闭。
struct ImagePreviewOverlay: View {
    @EnvironmentObject var vm: LibraryViewModel
    @ObservedObject private var ui = AppUIState.shared

    @Environment(\.colorScheme) private var colorScheme

    @State private var preview: NSImage?
    /// 预览打开瞬间抓取的「画布 → 模糊」底图。
    @State private var backdrop: NSImage?
    @State private var scale: CGFloat = 1.0
    @State private var offset: CGSize = .zero
    /// 非空 = 正在裁剪；裁剪层盖住预览，用全分辨率原图保存。
    @State private var crop: CropSession?
    /// 从左边栏切到另一张图时，把当前裁剪框带到新图。
    @State private var pendingCropRecipe: CropRecipe?
    /// 连续裁剪：切换过图片后，保存不退出裁剪，方便一张张处理。
    @State private var batchCrop = false
    /// 最近一次裁剪配方：切图加载的瞬间 crop 会短暂为 nil，仍能继续带框。
    @State private var lastCropRecipe: CropRecipe?
    /// 自动化入口只触发一次，避免保存后预览切到新图又自动进裁剪。
    @State private var didAutoCrop = false

    // 标注
    @State private var annotating = false
    @State private var tool: AnnotationTool = .rect
    @State private var annotations: [Annotation] = []
    @State private var draft: Annotation?
    @State private var nextNumber = 1
    @FocusState private var isFocused: Bool

    /// 左侧缩略图栏宽度（同组只有一张图时整栏隐藏）。
    private let railWidth: CGFloat = 108

    private var effectiveRailWidth: CGFloat {
        groupItems.count > 1 ? railWidth : 0
    }
    /// 图片最大占应用窗口的比例（0.8 → 四周各留 10%）。
    private let imageFillRatio: CGFloat = 0.8

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                backdropLayer(size: proxy.size)
                // 半透明底色：浅色 #F6F6F6 30%（设计稿参数），深色时压得更实一些
                Rectangle()
                    .fill(veilColor)
                    .ignoresSafeArea()
                    // 点大图以外的空白关闭；图片本身/左右按钮在更上层，不会触发这里
                    .contentShape(Rectangle())
                    .onTapGesture { if crop == nil { vm.selectedItem = nil } }

                HStack(spacing: 0) {
                    if groupItems.count > 1 { rail }
                    mainArea(size: proxy.size)
                }
                .frame(width: proxy.size.width, height: proxy.size.height)

                VStack(spacing: 0) {
                    header
                    Spacer(minLength: 0)
                }

                // 右上角删除：悬停出二次确认，只有点「删除」才真删；
                // 鼠标移出图标+弹窗的范围就收起（不确认 = 什么都没发生）。
                if crop == nil, vm.selectedItem?.kind == .image {
                    VStack {
                        HStack {
                            Spacer(minLength: 0)
                            DeleteImageControl(onConfirm: { deleteCurrentImage() })
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.top, 10)
                    .padding(.trailing, 14)
                }

            }
        }
        .focusable()
        .focused($isFocused)
        .onAppear {
            isFocused = true
            ui.isCropping = false
            ui.isAnnotating = false
            ui.previewRailWidth = effectiveRailWidth
            makeBackdrop()
        }
        .onDisappear {
            ui.isCropping = false
            ui.isAnnotating = false
            ui.pendingCropURL = nil
            ui.previewRailWidth = 0
        }
        .onChange(of: groupItems.count) { _, _ in
            ui.previewRailWidth = effectiveRailWidth
        }
        .onChange(of: vm.selectedItem?.id) { _, _ in
            // 预览切图（左栏/方向键）时把画布选中同步到当前图，避免操作条仍指向旧图。
            if let id = vm.selectedItem?.id {
                CanvasSelection.shared.selectOnly(id)
            }
        }
        .onChange(of: crop != nil) { _, isCropping in
            ui.isCropping = isCropping
        }
        .onChange(of: annotating) { _, isAnnotating in
            ui.isAnnotating = isAnnotating
        }
        .onChange(of: ui.pendingCropURL) { _, url in
            guard let url, url == vm.selectedItem?.id, preview != nil else { return }
            ui.pendingCropURL = nil
            beginCrop()
        }
        .onExitCommand {
            if crop != nil {
                crop = nil
            } else {
                vm.selectedItem = nil
            }
        }
        .onKeyPress(phases: .down) { press in
            let step: CGFloat = press.modifiers.contains(.shift) ? 10 : 1
            switch press.key {
            case .leftArrow:
                if let crop, press.modifiers.contains(.option) {
                    crop.nudge(dx: -step, dy: 0)
                    return .handled
                }
                vm.selectPrevious()
                return .handled
            case .rightArrow:
                if let crop, press.modifiers.contains(.option) {
                    crop.nudge(dx: step, dy: 0)
                    return .handled
                }
                vm.selectNext()
                return .handled
            case .upArrow:
                if let crop, press.modifiers.contains(.option) {
                    crop.nudge(dx: 0, dy: -step)
                    return .handled
                }
                // 左侧列表是竖排，用户天然会按上下；和左右一样切图
                vm.selectPrevious()
                return .handled
            case .downArrow:
                if let crop, press.modifiers.contains(.option) {
                    crop.nudge(dx: 0, dy: step)
                    return .handled
                }
                vm.selectNext()
                return .handled
            default:
                return .ignored
            }
        }
        .onKeyPress("a") {
            guard crop == nil, vm.selectedItem?.kind == .image else { return .ignored }
            withAnimation(.easeOut(duration: 0.15)) {
                annotating.toggle()
                if annotating { scale = 1; offset = .zero }
            }
            return .handled
        }
        .task(id: vm.selectedItem?.id) {
            guard let item = vm.selectedItem else { return }
            let inheritedRecipe = pendingCropRecipe ?? crop?.recipe
            pendingCropRecipe = nil
            let keepCrop = inheritedRecipe != nil && item.kind == .image && (crop != nil || batchCrop)
            if let inheritedRecipe, keepCrop {
                // 顶层裁剪框不拆：立即用新图尺寸+上一张配方换一个 session，
                // 旧图先留在 preview 里，等新图解码完再换底图。这样不会闪黑/闪加载态。
                let session = CropSession(url: item.url,
                                          pixelSize: item.pixelSize ?? preview?.size ?? CGSize(width: 1, height: 1))
                session.apply(inheritedRecipe)
                crop = session
                batchCrop = true
                lastCropRecipe = inheritedRecipe
                Task {
                    await session.load()
                    session.apply(inheritedRecipe)
                    lastCropRecipe = session.recipe
                }
            } else {
                crop = nil
                batchCrop = false
            }
            scale = 1.0
            offset = .zero
            annotations.removeAll()
            draft = nil
            nextNumber = 1

            // 切图时不要先把 preview 清空：旧图继续显示，裁剪框和底栏都不消失。
            if !keepCrop { preview = nil }

            // 在后台按显示尺寸降采样解码（不阻塞主线程、不把整张大图解码进内存）
            let target = Self.previewMaxPixel
            let loaded = await Task.detached(priority: .userInitiated) {
                PreviewImageLoader.load(url: item.url, maxPixel: target)
            }.value
            // 期间用户可能已经切到别的图
            guard vm.selectedItem?.id == item.id else { return }
            if let loaded { preview = loaded }
            if keepCrop { return }

            // 从选中操作条点「裁剪」进来：预览加载完成后自动进入裁剪。
            if ui.pendingCropURL == item.id {
                ui.pendingCropURL = nil
                beginCrop()
            }

            // 自动化验收：直接进入裁剪并预设尺寸（不移动鼠标）
            let env = ProcessInfo.processInfo.environment
            if env["INFINI_CROP_PREVIEW"] == "1", !didAutoCrop {
                didAutoCrop = true
                beginCrop()
                if let spec = env["INFINI_CROP_SIZE"] {
                    let parts = spec.split(separator: "x").compactMap { Double($0) }
                    if parts.count == 2 {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                            crop?.setWidth(CGFloat(parts[0]))
                            crop?.setHeight(CGFloat(parts[1]))
                        }
                    }
                }
            }
        }
    }

    // MARK: - 模糊底图

    /// 铺满窗口的模糊画布；抓取失败时退回系统窗口底色，保证不会闪黑。
    private func backdropLayer(size: CGSize) -> some View {
        Group {
            if let backdrop {
                Image(nsImage: backdrop)
                    .resizable()
                    .scaledToFill()
            } else {
                Rectangle()
                    .fill(Color(nsColor: .windowBackgroundColor))
            }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
        .ignoresSafeArea()
    }

    /// 半透明压色：浅色 = #F6F6F6 30%，深色 = #1C1C1E 45%。
    private var veilColor: Color {
        colorScheme == .dark
            ? Color(red: 0.11, green: 0.11, blue: 0.12).opacity(0.45)
            : Color(red: 0.965, green: 0.965, blue: 0.965).opacity(0.30)
    }

    /// 抓图在主线程（必须），模糊放后台 —— 2x 抓图 + 主线程模糊实测 254ms，是「点开卡一下」的主因。
    private func makeBackdrop() {
        guard backdrop == nil else { return }
        guard let shot = CanvasSnapshot.shared.capture(scale: 1) else { return }
        let image = shot.image
        let captureScale = shot.scale
        Task.detached(priority: .userInitiated) { [image, captureScale] in
            let blurred = CanvasSnapshot.shared.blurredBackdrop(image, captureScale: captureScale)
            guard let blurred else { return }
            await MainActor.run { backdrop = blurred }
        }
    }

    /// 预览大图的目标像素：覆盖 100% 档在 2x 屏上的最长边（1440 × 2），上限 3200。
    private static let previewMaxPixel: CGFloat = 2880

    // MARK: - 大图

    private func mainArea(size: CGSize) -> some View {
        let mainWidth = max(0, size.width - effectiveRailWidth)
        // 以「占应用窗口 80%」为准，同时不能压到左侧缩略图栏
        let maxWidth = min(size.width * imageFillRatio, mainWidth - 32)
        let maxHeight = size.height * imageFillRatio

        let pixelSize = crop?.pixelSize ?? vm.selectedItem?.pixelSize ?? CGSize(width: 3, height: 2)
        let fitted = Self.fittedSize(for: pixelSize, maxWidth: maxWidth, maxHeight: maxHeight)
        return ZStack {
            if let preview {
                imageContent(preview: preview, fitted: fitted, pixelSize: pixelSize)
            } else {
                ProgressView()
                    .controlSize(.large)
            }
        }
        .frame(width: mainWidth, height: size.height)
        .overlay(alignment: .bottom) {
            if let crop {
                CropControlBar(
                    session: crop,
                    previewScale: fitted.width / max(1, crop.pixelSize.width),
                    isBatchCrop: batchCrop,
                    rootFolder: vm.folder,
                    onCancel: {
                        self.crop = nil
                        self.batchCrop = false
                        self.pendingCropRecipe = nil
                    },
                    onSaved: { url in
                        if batchCrop {
                            // 连续裁剪：保留裁剪模式和配方，输出文件交给文件夹监听。
                        } else {
                            self.crop = nil
                            vm.selectSavedFile(url)
                        }
                    }
                )
                .padding(.horizontal, 16)
                .padding(.bottom, 14)
            } else if annotating {
                annotationToolbar
            }
        }
    }

    /// 图片内容：捏合缩放、拖拽平移、双击复位、标注——保持原有行为一字不改。
    private func imageContent(preview: NSImage, fitted: CGSize, pixelSize: CGSize) -> some View {
        Image(nsImage: preview)
            .resizable()
            .scaledToFit()
            .frame(width: fitted.width, height: fitted.height)
            .overlay {
                if let crop {
                    CropOverlayView(session: crop)
                }
            }
            .overlay {
                if annotating {
                    AnnotationCanvas(
                        annotations: annotations,
                        draft: draft,
                        pixelSize: pixelSize,
                        tool: tool
                    ) { candidate, finished in
                        handleAnnotation(candidate, finished: finished)
                    }
                }
            }
            .shadow(color: .black.opacity(0.30), radius: 26, x: 0, y: 12)
            .scaleEffect((annotating || crop != nil) ? 1 : scale)
            .offset((annotating || crop != nil) ? .zero : offset)
            .gesture(
                MagnificationGesture()
                    .onChanged { value in
                        guard !annotating, crop == nil else { return }
                        scale = max(0.5, min(8.0, value))
                    },
                // 标注/裁剪时父层手势只对子视图生效，把拖拽让给覆盖层
                including: (annotating || crop != nil) ? .subviews : .all
            )
            .simultaneousGesture(
                DragGesture()
                    .onChanged { value in
                        guard !annotating, crop == nil else { return }
                        offset = value.translation
                    },
                including: annotating ? .subviews : .all
            )
            .onTapGesture(count: 2) {
                guard !annotating else { return }
                withAnimation(.easeOut(duration: 0.2)) {
                    scale = 1.0
                    offset = .zero
                }
            }
    }

    /// 在给定框内按原图比例做 aspect-fit。
    private static func fittedSize(for pixel: CGSize, maxWidth: CGFloat, maxHeight: CGFloat) -> CGSize {
        guard pixel.width > 0, pixel.height > 0, maxWidth > 0, maxHeight > 0 else {
            return CGSize(width: maxWidth, height: maxHeight)
        }
        let scale = min(maxWidth / pixel.width, maxHeight / pixel.height)
        return CGSize(width: (pixel.width * scale).rounded(), height: (pixel.height * scale).rounded())
    }

    private func handleAnnotation(_ candidate: Annotation, finished: Bool) {
        var annotation = candidate
        annotation.tool = tool
        if tool == .number {
            if finished {
                annotation.number = nextNumber
                nextNumber += 1
                annotations.append(annotation)
                draft = nil
            }
            return
        }
        if finished {
            annotations.append(annotation)
            draft = nil
        } else {
            draft = annotation
        }
    }

    private var annotationToolbar: some View {
        HStack(spacing: 14) {
            ForEach(AnnotationTool.allCases) { item in
                Button {
                    tool = item
                } label: {
                    Image(systemName: item.symbol)
                        .font(.system(size: 13))
                        .foregroundStyle(tool == item ? Color.accentColor : Color.secondary)
                }
                .buttonStyle(.plain)
                .help(item.title)
            }

            Divider().frame(height: 16)

            Button("撤销") {
                _ = annotations.popLast()
                draft = nil
            }
            .buttonStyle(.plain)
            .disabled(annotations.isEmpty)

            Button("清空") {
                annotations.removeAll()
                draft = nil
                nextNumber = 1
            }
            .buttonStyle(.plain)
            .disabled(annotations.isEmpty)

            Divider().frame(height: 16)

            Button("复制标注图") { copyAnnotated() }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(annotations.isEmpty)

            Button("完成") {
                withAnimation(.easeOut(duration: 0.15)) { annotating = false }
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(.regularMaterial, in: Capsule())
        .padding(.bottom, 20)
    }

    /// 把标注烘进原图后复制到剪贴板（直接粘给同事）。
    private func copyAnnotated() {
        guard let item = vm.selectedItem, !annotations.isEmpty else { return }
        let marks = annotations
        Task.detached(priority: .userInitiated) {
            guard let image = AnnotationRenderer.render(url: item.url, annotations: marks) else { return }
            await MainActor.run {
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()
                let entry = NSPasteboardItem()
                if let tiff = image.tiffRepresentation { entry.setData(tiff, forType: .tiff) }
                if let png = image.pngData { entry.setData(png, forType: .png) }
                pasteboard.writeObjects([entry])
            }
        }
    }

    /// 左栏切图：裁剪模式下保留当前裁剪配方，切换后继续裁。
    private func selectRailItem(_ item: MediaItem) {
        guard item.id != vm.selectedItem?.id else { return }
        let recipe = crop?.recipe ?? (batchCrop ? lastCropRecipe : nil)
        if let recipe, item.kind == .image {
            pendingCropRecipe = recipe
            lastCropRecipe = recipe
            batchCrop = true
        } else {
            pendingCropRecipe = nil
            batchCrop = false
        }
        CanvasSelection.shared.selectOnly(item.id)
        vm.selectedItem = item
    }

    private var currentRating: Int {
        guard let item = vm.selectedItem else { return 0 }
        return RatingStore.shared.rating(for: item.url)
    }

    // MARK: - 左侧同时间段列表

    private var groupItems: [MediaItem] {
        guard let selected = vm.selectedItem else { return [] }
        return vm.sameHourGroup(as: selected)
    }

    private var rail: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let selected = vm.selectedItem {
                Text(vm.groupLabel(for: selected) + " · \(groupItems.count) 项")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .padding(.horizontal, 12)
                    .padding(.top, 54)
            }

            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(spacing: 8) {
                        ForEach(groupItems) { item in
                            railThumb(item)
                                .id(item.id)
                                .onTapGesture { selectRailItem(item) }
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 4)
                }
                .onAppear { scrollToSelection(proxy, animated: false) }
                .onChange(of: vm.selectedItem?.id) { _, _ in
                    scrollToSelection(proxy, animated: true)
                }
            }
        }
        .frame(width: railWidth, alignment: .leading)
    }

    private func railThumb(_ item: MediaItem) -> some View {
        let isSelected = vm.selectedItem == item
        // 1:1 方格；整体 -24px（12pt），选中项仍比未选大 ~20%
        let side: CGFloat = isSelected ? 88 : 72
        let corner: CGFloat = 11

        return ZStack {
            RoundedRectangle(cornerRadius: corner, style: .continuous)
                .fill(Color.black.opacity(0.10))
            RailThumbImage(item: item)
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: corner, style: .continuous)
                .strokeBorder(
                    isSelected ? Color.accentColor : Color.white.opacity(0.28),
                    lineWidth: isSelected ? 2 : 1
                )
        )
        .opacity(isSelected ? 1.0 : 0.82)
        .shadow(color: .black.opacity(isSelected ? 0.3 : 0.18), radius: 4, x: 0, y: 1)
        .animation(.spring(response: 0.28, dampingFraction: 0.82), value: isSelected)
        .contentShape(Rectangle())
        .help(item.url.lastPathComponent)
    }

    private func scrollToSelection(_ proxy: ScrollViewProxy, animated: Bool) {
        guard let id = vm.selectedItem?.id else { return }
        if animated {
            withAnimation(.easeOut(duration: 0.2)) {
                proxy.scrollTo(id, anchor: .center)
            }
        } else {
            proxy.scrollTo(id, anchor: .center)
        }
    }

    // MARK: - 顶部栏

    /// 顶部：只保留文件名与裁剪入口。关闭靠点图片外 / Esc；标注用 A。
    private func beginCrop(recipe: CropRecipe? = nil, isBatch: Bool = false) {
        guard let item = vm.selectedItem, item.kind == .image, let preview else { return }
        annotating = false
        scale = 1
        offset = .zero
        batchCrop = isBatch
        let pixelSize = item.pixelSize ?? preview.size
        let session = CropSession(url: item.url, pixelSize: pixelSize)
        crop = session
        Task {
            await session.load()
            if let recipe { session.apply(recipe) }
            lastCropRecipe = session.recipe
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            if let item = vm.selectedItem {
                Text(item.url.lastPathComponent)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(colorScheme == .dark ? Color.white : Color.black.opacity(0.86))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 420, alignment: .leading)
                    .help(item.url.path)
            }

            Spacer(minLength: 0)

        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    /// 删除当前预览图：移到废纸篓（可撤销），并自动预览下一张。
    private func deleteCurrentImage() {
        guard let item = vm.selectedItem, item.kind == .image else { return }
        let images = vm.displayItems.filter { $0.kind == .image }
        let index = images.firstIndex(where: { $0.id == item.id }) ?? 0
        let remaining = images.filter { $0.id != item.id }
        let next = remaining.isEmpty ? nil : remaining[min(index, remaining.count - 1)]
        CanvasController.shared.trash([item], nextSelection: next)
    }
}

/// 左侧列表里的单张缩略图：复用 ThumbnailEngine 的三级缓存，异步加载。
private struct RailThumbImage: View {
    let item: MediaItem
    @State private var image: NSImage?

    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Color.black.opacity(0.06)
            }
        }
        .task(id: item.id) {
            image = await Task.detached(priority: .utility) {
                ThumbnailEngine.thumbnail(for: item.url)
            }.value
        }
    }
}


/// 预览右上角的删除：常态低对比（不抢图），**悬停弹出二次确认**。
/// 只有点弹窗里的「删除」才真删；鼠标移出图标 + 弹窗的范围，弹窗直接收起。
private struct DeleteImageControl: View {
    let onConfirm: () -> Void

    @State private var hovering = false
    @State private var confirming = false
    @State private var pendingShow: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            Button {
                confirming = true
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 12, weight: .regular))
                    .foregroundStyle(Color.primary.opacity(hovering ? 0.82 : 0.45))
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusable(false)
            .accessibilityLabel("删除图片")

            if confirming {
                confirmPanel
                    .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .topTrailing)))
            }
        }
        .onAppear {
            // 取证钩子：强制展开确认弹窗，用于截图核对（不触发删除）
            if ProcessInfo.processInfo.environment["INFINI_DELETE_CONFIRM_POPUP"] == "1" {
                confirming = true
            }
        }
        // 只在这一个容器上跟踪悬停：图标与弹窗都在它的范围内，
        // 鼠标从图标移到弹窗不会闪断；移出容器则收起。
        .onHover { inside in
            hovering = inside
            pendingShow?.cancel()
            if inside {
                guard !confirming else { return }
                pendingShow = Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 120_000_000)
                    guard !Task.isCancelled else { return }
                    withAnimation(.easeOut(duration: 0.12)) { confirming = true }
                }
            } else {
                withAnimation(.easeIn(duration: 0.10)) { confirming = false }
            }
        }
    }

    private var confirmPanel: some View {
        HStack(spacing: 10) {
            Text("移到废纸篓？")
                .font(.system(size: 11.5))
                .foregroundStyle(Color.white)
            Button {
                withAnimation(.easeIn(duration: 0.10)) { confirming = false }
                onConfirm()
            } label: {
                Text("删除")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Color.red.opacity(0.95))
            }
            .buttonStyle(.plain)
            .help("移到废纸篓，可 ⌘Z 撤销")

            Button {
                withAnimation(.easeIn(duration: 0.10)) { confirming = false }
            } label: {
                Text("取消")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.white.opacity(0.7))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            ZStack {
                VisualEffectBackground(material: .hudWindow, blending: .withinWindow)
                Color.black.opacity(0.82)
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.3), radius: 10, y: 4)
    }
}
