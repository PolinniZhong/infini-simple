import SwiftUI
import UniformTypeIdentifiers

/// 主界面：空态引导 + 工具栏（参考 macOS 预览 App 风格）+ 画布 + 全屏预览。
struct ContentView: View {
    @EnvironmentObject var vm: LibraryViewModel
    @Environment(\.colorScheme) private var colorScheme
    /// 所有屏（单屏 = 1 个，分屏 = 左/右 2 个）。焦点屏的选中/缩放/图钉变化会冒泡，
    /// 因此这里不再单独 @ObservedObject 某个 store（那会在换焦点后绑到旧对象上）。
    @ObservedObject private var panes = CanvasPanes.shared
    @ObservedObject private var ui = AppUIState.shared
    @ObservedObject private var ratings = RatingStore.shared

    /// 焦点屏：工具栏、快捷键、操作条、预览的作用对象。
    private var focusedPane: CanvasPane { panes.focused }
    /// 焦点屏的选中集（分屏后两侧各自独立）。
    private var selection: CanvasSelection { panes.focused.selection }
    /// 焦点屏的缩放（工具栏百分比、⌘±、适合窗口都读它）。
    private var magnification: CGFloat { panes.focused.scale.scale }

    /// 空格键本地监听（画布/预览两种状态下都有效）
    @State private var spaceMonitor: Any?

    /// 画布整体缩放（0.25–4.0）：真源是焦点屏的 CanvasScaleStore，默认 50% 档。
    /// 聚合方式：hour / day（持久化）
    @AppStorage("canvasGrouping") private var groupingRaw: String = "hour"
    @AppStorage("canvasFolderGrouping") private var folderGroupingRaw: String = "full"
    /// 拖入文件夹时的高亮
    @State private var isDropTargeted = false
    /// 顶部文件夹标签拖到左侧导航时的落点高亮。
    @State private var isSidebarFolderDropTargeted = false
    /// 侧栏宽度（默认 196，可拖右侧把手加宽）
    @State private var sidebarWidth: CGFloat = 140
    /// 已应用到画布的侧栏宽度（拖动中不变，松手才更新）
    /// 是否正在拖侧栏
    @State private var resizingSidebar = false
    /// 拖拽起始宽度（避免累加漂移）
    @State private var sidebarDragStart: CGFloat?
    /// 搜索框焦点（⌘F）
    @FocusState private var searchFocused: Bool
    /// 是否处于输入态（未点击时只是按钮，不会出现光标）
    @State private var searchEditing = false
    /// 选中操作条的星条是否展开（悬停时）
    @State private var barStarsExpanded = false
    /// 审片按钮悬停态（只在悬停时显示底色）
    @State private var reviewHovered = false
    /// 画布视口（用于「有新图」提示）
    /// 有新图时显示回顶浮条
    @State private var showNewItemsPill = false
    @State private var lastItemCount = 0
    /// 隐藏后的撤销提示
    @State private var showHiddenToast = false

    /// 只看已选（临时视图，Esc 退出）
    @State private var onlySelected = false
    /// 只看候选篮（临时视图）
    @State private var onlyTray = false
    /// 只看今天
    @State private var todayOnly = false
    @ObservedObject private var tray = TrayStore.shared
    @ObservedObject private var openRequests = OpenRequestCenter.shared

    /// 分屏左屏宽度占比（可拖中线调整，记住上次）
    @AppStorage("splitRatio") private var splitRatio: Double = 0.5
    /// 拖动过程中的临时比例（松手才写 AppStorage，避免每帧写 UserDefaults）
    @State private var splitDragRatio: Double?
    @State private var splitDragStartRatio: Double?
    @State private var splitDragging = false
    @State private var splitHovered = false

    /// 是否显示被隐藏的图片（挑图场景）
    @AppStorage("showHiddenImages") private var showHiddenImages = false
    /// 文件名显示方式：hover / always / off（默认悬停）
    @AppStorage("fileNameDisplay") private var fileNameDisplayRaw = FileNameDisplay.hover.rawValue
    private var grouping: CanvasGrouping {
        if let raw = ProcessInfo.processInfo.environment["INFINI_GROUPING"],
           let mode = CanvasGrouping(rawValue: raw) { return mode }
        return CanvasGrouping(rawValue: groupingRaw) ?? .hour
    }
    private var folderGrouping: FolderGrouping { FolderGrouping(rawValue: folderGroupingRaw) ?? .full }

    /// 左侧文件夹列表是否收起（参考 macOS 边栏的收起按钮）。
    @State private var sidebarCollapsed = false

    /// 右边栏预览宽度（可拖，记住上次宽度）
    @AppStorage("sidePreviewWidth") private var sidePreviewWidth: Double = 440
    @State private var sidePreviewDragStart: CGFloat?
    @State private var resizingSidePreview = false
    @State private var sidePreviewHandleHovered = false
    /// 右边栏所在的容器宽度：用来把栏宽限制在 62% 以内（窗口变窄时自动收）
    @State private var sidePreviewContainerWidth: CGFloat = 1200

    /// 画布 / 列表视图（记住上次选择）
    @AppStorage("mediaViewMode") private var viewModeRaw = MediaViewMode.canvas.rawValue
    @State private var searchLocateTask: Task<Void, Never>?
    private var viewMode: MediaViewMode { MediaViewMode(rawValue: viewModeRaw) ?? .canvas }

    /// 缩放档位（下拉菜单与 −/+ 按钮共用）。
    private let zoomLevels: [CGFloat] = [0.25, 0.5, 0.75, 1.0, 1.5, 2.0, 3.0, 4.0]

    var body: some View {
        Group {
            if vm.folder == nil {
                emptyState
            } else {
                mainContent
            }
        }
        .frame(minWidth: 900, minHeight: 600)
        .fileImporter(
            isPresented: $ui.showFolderPicker,
            allowedContentTypes: [.folder],
            allowsMultipleSelection: true
        ) { result in
            if case .success(let urls) = result, !urls.isEmpty {
                vm.openFolders(urls)
            }
        }
        .overlay {
            if let item = vm.selectedItem {
                if item.kind == .markdown {
                    DocumentReaderView()
                } else {
                    ImagePreviewOverlay()
                }
            }
        }
        // 放到预览 overlay 之后：选中操作条在预览之上，能被点到；裁剪时由 isCropping 隐藏。
        .overlay(alignment: .bottom) {
            if !selection.orderedIDs.isEmpty, !ui.isCropping, !ui.isAnnotating {
                selectionActionBar
                    .padding(.leading, vm.selectedItem != nil ? ui.previewRailWidth : 0)
                    .padding(.bottom, 18)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.16), value: selection.orderedIDs.count)
        .overlay(alignment: .bottom) {
            SavedFileToast()
                .padding(.bottom, 64)
        }
        .overlay(alignment: .bottom) {
            TrashToast()
                .padding(.bottom, 18)
        }
        .sheet(isPresented: $ui.showShortcuts) {
            ShortcutSheet()
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDrop(providers)
        }
        .onAppear(perform: automationOpenIfNeeded)
        .onAppear(perform: automationFakeSaveIfNeeded)
        .onAppear(perform: automationTrashFirstIfNeeded)
        .onAppear(perform: profileResizeIfNeeded)
        .overlay(alignment: .topTrailing) {
            if showNewItemsPill {
                Button {
                    withAnimation(.easeOut(duration: 0.2)) { showNewItemsPill = false }
                    CanvasScroller.scrollToTop()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 10, weight: .semibold))
                        Text("有新图")
                            .font(.system(size: 12, weight: .medium))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(
                        ZStack {
                            VisualEffectBackground(material: .hudWindow, blending: .withinWindow)
                            Color.black.opacity(0.78)
                        }
                        .clipShape(Capsule())
                    )
                    .shadow(color: .black.opacity(0.3), radius: 10, y: 4)
                }
                .buttonStyle(.plain)
                .padding(.top, 64)
                .padding(.trailing, 22)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .overlay(alignment: .bottomLeading) {
            if !tray.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "tray.full.fill")
                        .font(.system(size: 10))
                    Text("候选篮 \(tray.count)")
                        .font(.system(size: 12, weight: .medium))
                    Divider().frame(height: 12).overlay(Color.white.opacity(0.2))
                    Button { onlySelected = false; onlyTray.toggle() } label: {
                        Text(onlyTray ? "显示全部" : "只看篮内").font(.system(size: 12))
                    }
                    .buttonStyle(.plain)
                    Button { copyTray() } label: {
                        Text("复制路径").font(.system(size: 12))
                    }
                    .buttonStyle(.plain)
                    Button { TrayStore.shared.clear() } label: {
                        Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
                    }
                    .buttonStyle(.plain)
                    .help("清空候选篮")
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(
                    ZStack {
                        VisualEffectBackground(material: .hudWindow, blending: .withinWindow)
                        Color.black.opacity(0.8)
                    }
                    .clipShape(Capsule())
                )
                .shadow(color: .black.opacity(0.3), radius: 10, y: 4)
                .padding(.leading, 22)
                .padding(.bottom, 20)
            }
        }
        .overlay(alignment: .bottom) {
            if showHiddenToast {
                HStack(spacing: 10) {
                    Text(ui.lastHiddenNames)
                        .font(.system(size: 12))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Button {
                        HiddenStore.shared.setHidden(false, urls: ui.lastHiddenURLs)
                        withAnimation(.easeIn(duration: 0.15)) { showHiddenToast = false }
                    } label: {
                        Text("撤销")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(
                    ZStack {
                        VisualEffectBackground(material: .hudWindow, blending: .withinWindow)
                        Color.black.opacity(0.8)
                    }
                    .clipShape(Capsule())
                )
                .shadow(color: .black.opacity(0.3), radius: 12, y: 4)
                .padding(.bottom, selection.orderedIDs.isEmpty ? 22 : 78)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.accentColor, lineWidth: 3)
                    .padding(6)
                    .allowsHitTesting(false)
            }
        }
        .toolbar {
            // 左端：收起/展开文件夹列表。只有一个项目文件夹时也保留入口：
            // 用户仍然需要从侧栏的文件夹图标直接打开当前项目目录。
            if !vm.tabs.isEmpty {
                ToolbarItem(placement: .navigation) {
                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) { sidebarCollapsed.toggle() }
                    } label: {
                        Image(systemName: "sidebar.leading")
                    }
                    .help(sidebarCollapsed ? "显示文件夹列表" : "收起文件夹列表")
                }
            }

            // 弹性分隔：把「文件夹名」与右侧操作分成两块（否则系统会把相邻项并成一个胶囊）
            ToolbarItem(placement: .primaryAction) { Spacer() }

            // 选中时：复制 / 拼图 / 导出 / 分享
            ToolbarItem(placement: .primaryAction) {
                if selection.count > 0 {
                    ControlGroup {
                        Button {
                            CanvasController.exportCollage(CanvasController.shared.selectionItems())
                        } label: {
                            Image(systemName: "square.grid.2x2")
                        }
                        .disabled(selection.count < 2)
                        .help("拼成一张图并导出（≥2 张）")

                        Button {
                            CanvasController.export(CanvasController.shared.selectionItems())
                        } label: {
                            Image(systemName: "square.and.arrow.down")
                        }
                        .help("导出到文件夹")

                        Button {
                            CanvasController.share(CanvasController.shared.selectionItems())
                        } label: {
                            Image(systemName: "square.and.arrow.up")
                        }
                        .help("分享")
                    }
                }
            }

            // 审片 + 筛选：在同一个 item 里，视觉上是一块
            ToolbarItem(placement: .primaryAction) {
                HStack(spacing: 10) {
                    Button {
                        startReview()
                    } label: {
                        Image(systemName: "play.rectangle").font(.system(size: 15))
                            .frame(width: 26, height: 24)
                            .background(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(reviewHovered ? Color.primary.opacity(0.07) : Color.clear)
                            )
                    }
                    .buttonStyle(.plain)
                    .focusable(false)
                    .onHover { reviewHovered = $0 }
                    .focusEffectDisabled()
                    .help("审片模式（F）")
                    .padding(.leading, 12)   // 距组背景 +24px（12pt）

                    Menu {
                        Picker("分组方式", selection: $groupingRaw) {
                            ForEach(CanvasGrouping.allCases) { mode in
                                Label(mode.title, systemImage: mode.symbol).tag(mode.rawValue)
                            }
                        }
                        .pickerStyle(.inline)
                        .disabled(folderGrouping == .root || folderGrouping == .rootFirst)
                        Picker("目录分组", selection: $folderGroupingRaw) {
                            ForEach(FolderGrouping.allCases) { mode in
                                Text(mode.title).tag(mode.rawValue)
                            }
                        }
                        .pickerStyle(.inline)
                        .disabled(grouping == .all)
                        Divider()
                        Toggle("显示隐藏图片", isOn: $showHiddenImages)
                        Picker("文件名", selection: $fileNameDisplayRaw) {
                            ForEach(FileNameDisplay.allCases) { mode in
                                Text(mode.title).tag(mode.rawValue)
                            }
                        }
                        .pickerStyle(.inline)
                        Divider()
                        Toggle("只看收藏", isOn: Binding(
                            get: { vm.minRating > 0 },
                            set: { vm.minRating = $0 ? 1 : 0 }
                        ))
                    } label: {
                        Image(systemName: "line.3.horizontal")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(vm.minRating > 0 ? Color.accentColor : Color.primary)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .focusable(false)
                    .focusEffectDisabled()
                    .help("分组 / 显示 / 筛选")
                }
                .padding(.horizontal, 6)
            }

            // 组间分隔：淡淡的竖线
            ToolbarItem(placement: .primaryAction) {
                Rectangle()
                    .fill(Color.primary.opacity(0.10))
                    .frame(width: 1, height: 16)
            }

            // 缩放：− / 百分比 / + 在同一个 item 里，视觉上是一块
            ToolbarItem(placement: .primaryAction) {
                HStack(spacing: 8) {
                    Button {
                        zoomStep(-1)
                    } label: {
                        MagnifierGlyph(sign: "minus", size: 17)
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .focusable(false)
                    .disabled(magnification <= 0.25 + 0.0001)
                    .help("缩小（⌘-）")

                    Menu {
                        Button("适合窗口") { ui.fitRequest += 1 }
                        Divider()
                        ForEach(zoomLevels, id: \.self) { level in
                            Button(percent(level)) { CanvasZoom.set(level) }
                        }
                    } label: {
                        Text(percent(magnification))
                            .font(.system(size: 12, weight: .medium))
                            .monospacedDigit()
                            .frame(minWidth: 38)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .focusable(false)
                    .focusEffectDisabled()
                    .help("缩放比例")

                    Button {
                        zoomStep(1)
                    } label: {
                        MagnifierGlyph(sign: "plus", size: 17)
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .focusable(false)
                    .disabled(magnification >= 4.0 - 0.0001)
                    .help("放大（⌘=）")
                }
                .padding(.horizontal, 6)
            }

            ToolbarItem(placement: .primaryAction) {
                Rectangle()
                    .fill(Color.primary.opacity(0.10))
                    .frame(width: 1, height: 16)
            }

            ToolbarItem(placement: .primaryAction) {
                HStack(spacing: 6) {
                    MagnifierGlyph(size: 16, color: .secondary)

                    if searchEditing {
                        TextField("搜索文件名", text: $vm.searchQuery)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12))
                            .focused($searchFocused)
                            .frame(width: 128)
                            .onSubmit {
                                searchEditing = false
                                locateSearchHit(advance: true)
                            }
                            .onExitCommand { searchEditing = false }
                            .onChange(of: searchFocused) { _, focused in
                                if !focused { searchEditing = false }
                            }
                    } else {
                        // 未点进来时是纯按钮：没有输入框就没有光标
                        Button {
                            searchEditing = true
                            searchFocused = true
                        } label: {
                            Text(vm.searchQuery.isEmpty ? "搜索文件名" : vm.searchQuery)
                                .font(.system(size: 12))
                                .foregroundStyle(vm.searchQuery.isEmpty ? Color.secondary : Color.primary)
                                .lineLimit(1)
                                .frame(width: 128, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .focusable(false)
                        .help("搜索文件名（⌘F）")
                    }

                    if !vm.searchQuery.isEmpty {
                        Button {
                            vm.searchQuery = ""
                            searchEditing = false
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .focusable(false)
                        .help("清除搜索")
                    }
                }
                .padding(.horizontal, 4)
                .padding(.vertical, 3)
            }

            ToolbarItem(placement: .primaryAction) {
                ControlGroup {
                    Button {
                        reloadVisibleTabs()
                    } label: {
                        if vm.isReloading {
                            ProgressView()
                                .controlSize(.small)
                                .scaleEffect(0.7)
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 15))
                                .scaleEffect(0.78)
                        }
                    }
                    .focusable(false)
                    .focusEffectDisabled()
                    .help("重新扫描文件夹")

                    Button {
                        ui.showFolderPicker = true
                    } label: {
                        Image(systemName: "folder.badge.plus")
                            .font(.system(size: 15))
                            .scaleEffect(0.78)
                    }
                    .focusable(false)
                    .focusEffectDisabled()
                    .help(vm.tabs.count > 1 ? "添加文件夹（⌘O）" : "更换文件夹（⌘O）")
                }
            }
        }
        .background(
            WindowChromeConfigurator(
                title: (vm.activeTab?.name).map { "\($0) — \(vm.displayItems.count) 项 · \(grouping.title)" } ?? "Infini",
                showsTitle: true
            )
            .id("\(vm.activeTabID?.path ?? "none")|\(vm.displayItems.count)|\(groupingRaw)|\(vm.tabs.count)|\(sidebarCollapsed)")
        )
        .onAppear {
            CanvasController.shared.viewModel = vm
            installKeyMonitor()
        }
        .onChange(of: ui.searchFocusToken) { _, _ in
            searchEditing = true
            searchFocused = true
        }
        .onAppear {
            // 启动时不要抢焦点：搜索框只在点它或按 ⌘F 时才聚焦
            for delay in [0.1, 0.4, 0.9] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                    if searchFocused {
                        searchFocused = false
                    }
                    if NSApp.keyWindow?.firstResponder is NSTextView {
                        NSApp.keyWindow?.makeFirstResponder(nil)
                    }
                }
            }
        }
        .onChange(of: groupingRaw) { _, _ in
            vm.grouping = grouping
        }
        .onChange(of: folderGroupingRaw) { _, _ in
            guard ProcessInfo.processInfo.environment["INFINI_FOLDER_GROUPING"] == nil else { return }
            CanvasFolderGroupingStore.shared.mode = folderGrouping
            vm.folderGrouping = folderGrouping
        }
        .onAppear {
            let envMode = ProcessInfo.processInfo.environment["INFINI_FOLDER_GROUPING"]
                .flatMap(FolderGrouping.init(rawValue:))
            let initialFolderMode = envMode ?? folderGrouping
            CanvasFolderGroupingStore.shared.mode = initialFolderMode
            vm.folderGrouping = initialFolderMode
            vm.grouping = grouping
            vm.showHidden = showHiddenImages
            migrateFileNameSetting()
        }        .onChange(of: showHiddenImages) { _, newValue in
            vm.showHidden = newValue
        }
        .onChange(of: vm.searchQuery) { _, _ in
            searchLocateTask?.cancel()
            guard !vm.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            searchLocateTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard !Task.isCancelled else { return }
                locateSearchHit(advance: false)
            }
        }
        .onChange(of: vm.items.count) { old, new in
            if new > old, CanvasViewport.shared.top > 120 {
                showNewItemsPill = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
                    showNewItemsPill = false
                }
            }
        }
        .onChange(of: ui.hiddenToastToken) { _, _ in
            withAnimation(.easeOut(duration: 0.15)) { showHiddenToast = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                withAnimation(.easeIn(duration: 0.15)) { showHiddenToast = false }
            }
        }
        .onChange(of: openRequests.latest) { _, request in
            guard let request else { return }
            handleOpenRequest(request.urls)
        }
        .onChange(of: ui.onlySelectedToken) { _, _ in
            onlyTray = false
            onlySelected = !CanvasSelection.shared.isEmpty
        }
        .onChange(of: ui.onlyTrayToken) { _, _ in
            guard !tray.isEmpty else { return }
            onlySelected = false
            onlyTray.toggle()
        }
        .onChange(of: ui.zoomToSelectionToken) { _, _ in
            CanvasScroller.zoomToSelection()
        }
        .onChange(of: ui.favoritesOnlyToken) { _, _ in vm.minRating = 1 }
        .onChange(of: ui.showAllToken) { _, _ in vm.minRating = 0 }
        .onDisappear {
            if let spaceMonitor { NSEvent.removeMonitor(spaceMonitor) }
            spaceMonitor = nil
        }
    }

    /// 空格：有选中项就开预览，预览打开时再按关闭。
    /// 用本地事件监听而不是 `.keyboardShortcut`，避免把空格吞给整个 App（输入框里还要能打空格）。
    private func installKeyMonitor() {
        guard spaceMonitor == nil else { return }
        spaceMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            // 方向键在 macOS 上带 .function / .numericPad，比较前先剔除，否则匹配不到
            let flags = event.modifierFlags
                .intersection(.deviceIndependentFlagsMask)
                .subtracting([.function, .numericPad])

            // 正在输入（重命名/搜索）时不拦截；但 ⌘+ / ⌘- / ⌘0 是全局缩放，输入时也应生效
            if NSApp.keyWindow?.firstResponder is NSTextView {
                let zoomKeys: Set<UInt16> = [24, 69, 27, 78, 29]
                if !(flags.contains(.command) && zoomKeys.contains(event.keyCode)) { return event }
            }

            let targets = CanvasController.shared.selectionItems()

            switch (event.keyCode, flags) {
            case (49, []):                      // 空格：开/关预览
                if vm.selectedItem != nil {
                    vm.selectedItem = nil
                    return nil
                }
                if let target = CanvasController.shared.previewTarget {
                    vm.selectedItem = target
                    return nil
                }
                return event

            // 缩放：⌘= / ⌘+ / 小键盘 + 放大；⌘- / 小键盘 - 缩小；⌘0 实际大小
            case (24, .command), (24, [.command, .shift]), (69, .command):
                zoomStep(1)
                return nil

            case (27, .command), (78, .command):
                zoomStep(-1)
                return nil

            case (29, .command):
                CanvasZoom.set(1.0)
                return nil

            case (18, .command):                // ⌘1：全部类型
                applyKindFilter(.all)
                return nil

            case (19, .command):                // ⌘2：只看图片
                applyKindFilter(.images)
                return nil

            case (20, .command):                // ⌘3：只看文档
                applyKindFilter(.documents)
                return nil

            case (37, .command):                // ⌘L：画布 / 列表
                viewModeRaw = viewMode == .list ? MediaViewMode.canvas.rawValue
                                                : MediaViewMode.list.rawValue
                return nil

            case (8, .command):                 // ⌘C：复制图片
                guard !targets.isEmpty else { return event }
                CanvasController.copyImages(targets)
                return nil

            case (8, [.command, .shift]):       // ⇧⌘C：复制路径
                guard !targets.isEmpty else { return event }
                CanvasController.copyPaths(targets)
                return nil

            case (0, .command):                 // ⌘A：全选
                guard !vm.displayItems.isEmpty else { return event }
                CanvasController.shared.selectAllVisible()
                return nil

            case (1, []):                       // S：只看已选（临时视图）
                if onlySelected { onlySelected = false } else if !CanvasSelection.shared.isEmpty {
                    onlyTray = false; onlySelected = true
                }
                return nil

            case (17, []):                      // T：收进 / 取出候选篮
                guard !targets.isEmpty else { return event }
                TrayStore.shared.toggle(targets.map(\.id))
                return nil

            case (11, []):                      // B：只看候选篮
                guard !tray.isEmpty else { return event }
                if onlyTray { onlyTray = false } else { onlySelected = false; onlyTray = true }
                return nil

            case (7, []):                       // X：隐藏选中（可撤销）
                guard !targets.isEmpty else { return event }
                CanvasController.shared.setHidden(true, for: targets)
                return nil

            case (19, .shift):                  // ⇧2：缩放到选中
                CanvasScroller.zoomToSelection()
                return nil

            case (6, .command):                 // ⌘Z：撤销上一步隐藏/收藏
                if UndoCenter.shared.undoLast() { return nil }
                return event

            case (51, []):                      // Delete：隐藏选中（可撤销）
                guard !targets.isEmpty else { return event }
                CanvasController.shared.setHidden(true, for: targets)
                return nil

            case (53, []):                      // Esc：先退出临时视图，再关预览/清空
                if inTemporaryView { onlySelected = false; onlyTray = false; return nil }
                if vm.selectedItem != nil { return event }
                guard !CanvasSelection.shared.isEmpty else { return event }
                CanvasSelection.shared.clear()
                return nil

            case (3, []):                       // F：审片全屏
                let items = vm.displayItems
                guard !items.isEmpty else { return event }
                let start = CanvasController.shared.previewTarget ?? items.first
                ReviewWindowController.shared.show(items: items, startAt: start)
                return nil

            case (123, []), (124, []), (125, []), (126, []):
                // 预览打开时方向键归预览（切图 / 切篇），画布选中不许在背后偷偷动
                if vm.selectedItem != nil { return event }
                // ← → ↑ ↓：在画布内移动选中
                let direction: CanvasKeyNavigator.MoveDirection = {
                    switch event.keyCode {
                    case 123: return .left
                    case 124: return .right
                    case 125: return .down
                    default:  return .up
                    }
                }()
                guard let target = CanvasKeyNavigator.target(from: CanvasSelection.shared.anchorItemID,
                                                             direction: direction,
                                                             items: vm.displayItems,
                                                             grouping: grouping) else { return event }
                CanvasSelection.shared.selectOnly(target)
                CanvasScroller.reveal(target)
                return nil

            case (126, .command):               // ⌘↑：回到最新
                CanvasScroller.scrollToTop()
                return nil

            default:
                return event
            }
        }
    }

    private var mainContent: some View {
        // 每帧只算一次 folderSections；可见性与高亮交给 FolderSwitcherOverlay 自己订阅 viewport，
        // 这样滚动时只刷新这一条标签，不会重建整个 ContentView。
        let sections = folderSections
        return ZStack(alignment: .leading) {
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    filterChips
                    tagChipsRow
                    ZStack(alignment: .top) {
                        canvasSlot
                            .overlay {
                                if canvasItems.isEmpty, !vm.items.isEmpty {
                                    emptyFilterHint
                                }
                            }

                        // 分屏时每屏自带 30pt 标题行（显示各自目录），全局标签条让位，避免两条标签抢位置
                        if !panes.isSplit {
                            FolderSwitcherOverlay(pane: panes.focused,
                                                  sections: sections,
                                                  onJump: { jump(to: $0) },
                                                  onSplit: { section, active in
                                                      splitRight(section, from: active ?? currentSection)
                                                  })
                        }
                    }
                }

                // 右边栏预览：从筛选条顶部开始占满右侧，文档名与「图片 / 文档」同一高度
                if let sideItem = ui.sidePreviewItem {
                    sidePreviewResizeHandle
                    SidePreviewPane(
                        item: sideItem,
                        onClose: { ui.sidePreviewItem = nil },
                        onExpand: { vm.selectedItem = sideItem }
                    )
                    .frame(width: sidePreviewRenderedWidth)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .background(
                GeometryReader { proxy in
                    Color.clear
                        .onAppear { sidePreviewContainerWidth = proxy.size.width }
                        .onChange(of: proxy.size.width) { _, width in
                            sidePreviewContainerWidth = width
                        }
                }
            )
            .animation(.easeOut(duration: 0.18), value: ui.sidePreviewItem?.id)
            // 直接用 sidebarWidth：让位与侧栏在同一次状态更新里生效，避免画布比侧栏晚一帧（看起来像「跳」）
            .padding(.leading, showsSidebar ? sidebarWidth : 0)

            // 侧栏：覆盖在画布之上，拖动时只是「盖住图片」，画布不重排
            if showsSidebar {
                folderSidebar
                    .frame(width: sidebarWidth)
                    .clipped()
                    .animation(nil, value: sidebarWidth)
                    .transition(.move(edge: .leading).combined(with: .opacity))
                    .zIndex(1)

                // 手柄放在 ZStack 里（而不是 sidebar 的 overlay），保证在父容器内可命中
                sidebarResizeHandle
                    .offset(x: sidebarWidth - 3)
                    .zIndex(2)
            }
        }
        .onAppear {
            // 自动化取证：把真实视图环境里的外观与压暗值写出来（不依赖截图权限）
            if let path = ProcessInfo.processInfo.environment["INFINI_DUMP_SCHEME"] {
                let text = "colorScheme=\(colorScheme == .dark ? "dark" : "light")\nveil=\(darkCanvasVeilOpacity)\nsidebarDark=\(colorScheme == .dark ? "0.13" : "white")\nappActive=\(NSApp.isActive)\n"
                try? text.write(toFile: path, atomically: true, encoding: .utf8)
            }
            syncPaneScopes()
            for pane in panes.panes { pane.selection.retain(canvasItems(for: pane).map(\.id)) }
            splitIfAutomated()
        }
        .onChange(of: canvasItems.map(\.id)) { _, _ in
            // 拼图/⇧ 区间只认当前画布真正展示的条目；筛选、候选篮、只看已选切换时同步。
            syncPaneScopes()
            // 同时剪掉画面外仍留着的旧选中，避免「选了 6 张却拼出 9 张」。
            for pane in panes.panes { pane.selection.retain(canvasItems(for: pane).map(\.id)) }
        }
        .onChange(of: panes.focusedIndex) { _, _ in
            // 焦点屏变了：可见条目、预览范围、图钉状态都跟着切
            syncPaneScopes()
        }
        .onChange(of: panes.panes.count) { _, _ in
            syncPaneScopes()
        }
        .onChange(of: viewModeRaw) { _, mode in
            // 列表视图不支持分屏：切回画布模式的分屏入口会重新出现
            if mode != MediaViewMode.canvas.rawValue { panes.exitSplit() }
        }
        .onChange(of: vm.activeTabID) { _, _ in
            // 换文件夹后右栏那篇文档已经不在当前库里，直接关掉
            ui.sidePreviewItem = nil
            // 图钉是当前画布的分组 id，换文件夹后失效
            for pane in panes.panes { pane.pin.clear() }
            // 未绑定文件夹的旧式分屏（同一 tab 的两个二级目录）换 tab 就退出；
            // 绑定了文件夹的分屏各自独立，保持不动。
            if panes.isSplit && panes.panes.contains(where: { $0.tabID == nil }) {
                panes.exitSplit()
            }
        }
        .onChange(of: vm.items.count) { _, _ in
            if let item = ui.sidePreviewItem, !vm.items.contains(where: { $0.id == item.id }) {
                ui.sidePreviewItem = nil
            }
        }
    }

    /// 右边栏最多占内容区的 62%（窗口变窄时自动收），最少 320。
    private var sidePreviewMaxWidth: CGFloat {
        // 单屏：给画布/筛选条至少留 620pt；分屏：给**每一屏**至少 420pt，否则缩到 320 以下会触发窄屏分支
        let reserved: CGFloat = panes.isSplit ? 2 * 420 : 620
        return max(320, min(720, sidePreviewContainerWidth - reserved))
    }

    private var sidePreviewRenderedWidth: CGFloat {
        min(CGFloat(sidePreviewWidth), sidePreviewMaxWidth)
    }

    /// 右边栏左缘的拖拽手柄：往左拖变宽、往右拖变窄。
    ///
    /// 命中区 12pt、**骑在分隔线上**（线在正中）——之前 6pt 且线贴在命中区右缘，
    /// 用户对着灰线去抓时，鼠标只要稍微偏右就落进右栏，抓不到。
    /// 悬停时线变 accent、整条显示一层淡底，明确「这里能拖」。
    private var sidePreviewResizeHandle: some View {
        ZStack {
            Color.clear
            Rectangle()
                .fill(resizingSidePreview
                      ? Color.accentColor
                      : (sidePreviewHandleHovered ? Color.accentColor.opacity(0.55)
                                                  : Color.primary.opacity(0.14)))
                .frame(width: 1)
        }
        .frame(width: 14)
        .frame(maxHeight: .infinity)
        .background(resizingSidePreview ? Color.accentColor.opacity(0.10) : Color.clear)
        .contentShape(Rectangle())
        .onHover { inside in
            sidePreviewHandleHovered = inside
            if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
        }
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    if sidePreviewDragStart == nil { sidePreviewDragStart = CGFloat(sidePreviewWidth) }
                    resizingSidePreview = true
                    let next = (sidePreviewDragStart ?? CGFloat(sidePreviewWidth)) - value.translation.width
                    sidePreviewWidth = Double(min(sidePreviewMaxWidth, max(320, next)))
                }
                .onEnded { _ in
                    resizingSidePreview = false
                    sidePreviewDragStart = nil
                }
        )
        .simultaneousGesture(
            TapGesture(count: 2).onEnded { sidePreviewWidth = 440 }
        )
        .zIndex(10)
        .help("拖动调整右边栏宽度（双击恢复 440pt）")
    }

    /// Finder「打开方式 → Infini」：文件夹直接打开；图片建临时集合并进预览。
    private func handleOpenRequest(_ urls: [URL]) {
        let folders = urls.filter { InfiniAppDelegate.isFolder($0) }
        let images = urls.filter { !InfiniAppDelegate.isFolder($0) && InfiniAppDelegate.isImage($0) }

        if !folders.isEmpty { vm.openFolders(folders) }
        guard !images.isEmpty else { return }

        guard let dir = vm.openTemporaryCollection(images) else { return }
        guard images.count == 1 else { return }

        // 等扫描完成再把这一张打进预览（最多等 2 秒）
        let target = images[0].lastPathComponent
        waitForItem(named: target, in: dir, attempts: 20)
    }

    /// 性能探针：INFINI_PROFILE_RESIZE=1 时模拟一次侧栏拖拽（140 → 460 → 140，每 16ms 一格）。
    private func profileResizeIfNeeded() {
        guard ProcessInfo.processInfo.environment["INFINI_PROFILE_RESIZE"] == "1" else { return }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            for step in 0...40 {
                let width = 140 + CGFloat(step) * 8
                sidebarWidth = width
                try? await Task.sleep(nanoseconds: 16_000_000)
            }
            for step in stride(from: 40, through: 0, by: -1) {
                let width = 140 + CGFloat(step) * 8
                sidebarWidth = width
                try? await Task.sleep(nanoseconds: 16_000_000)
            }
        }
    }

    /// 自动化取证：INFINI_OPEN_FOLDER=/path 启动即打开；INFINI_PREVIEW_FIRST=1|markdown 直接进预览。
    /// 自动化入口：INFINI_SPLIT=目录A|目录B 启动即左右分屏（用环境变量，不抢用户光标）。
    private func splitIfAutomated() {
        guard let raw = ProcessInfo.processInfo.environment["INFINI_SPLIT"],
              viewMode == .canvas else { return }
        let parts = raw.split(separator: "|").map(String.init)
        guard parts.count == 2 else { return }
        // 可选：INFINI_SPLIT_RATIO=0.35（验证中线比例；正常使用由拖动写入 AppStorage）
        if let ratioRaw = ProcessInfo.processInfo.environment["INFINI_SPLIT_RATIO"],
           let value = Double(ratioRaw) {
            splitRatio = value
        }
        panes.enterSplit(left: .folder(parts[0]), right: .folder(parts[1]))
        panes.left?.tabID = vm.activeTabID
        panes.right?.tabID = vm.activeTabID
        syncPaneScopes()
    }

    /// 取证钩子：INFINI_TRASH_FIRST=1 启动约 1.5s 后删除当前第一张（仅用于 /tmp 测试库）。
    private func automationTrashFirstIfNeeded() {
        guard ProcessInfo.processInfo.environment["INFINI_TRASH_FIRST"] == "1" else { return }
        // 等扫描完成：每 0.5s 试一次，只删一次
        for attempt in 0..<10 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2 + Double(attempt) * 0.5) {
                guard !WindowAutomation.didAutoTrash,
                      let item = vm.displayItems.first(where: { $0.kind == .image }) else { return }
                WindowAutomation.didAutoTrash = true
                CanvasController.shared.trash([item])
            }
        }
        // INFINI_TRASH_UNDO=1：删完 1.2s 后撤销一次，验证文件能回到原位
        if ProcessInfo.processInfo.environment["INFINI_TRASH_UNDO"] == "1" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 4.0) {
                _ = UndoCenter.shared.undoLast()
            }
        }
    }

    /// 取证钩子：INFINI_FAKE_SAVE=<绝对路径> 启动约 1.2s 后模拟一次「已保存到 …」提示。
    private func automationFakeSaveIfNeeded() {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["INFINI_FAKE_SAVE"], let root = vm.folder else { return }
        let url = URL(fileURLWithPath: path)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            AppUIState.shared.noteSavedFile(url, relativePath: LibraryViewModel.relativePath(of: url, in: root))
        }
    }

    private func automationOpenIfNeeded() {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["INFINI_OPEN_FOLDER"], !path.isEmpty else { return }
        let dir = URL(fileURLWithPath: path).standardizedFileURL
        if let kind = env["INFINI_KIND_FILTER"], let filter = MediaKindFilter(rawValue: kind) {
            applyKindFilter(filter)
        }
        if let view = env["INFINI_VIEW"], let mode = MediaViewMode(rawValue: view) {
            viewModeRaw = mode.rawValue
        }
        if let query = env["INFINI_SEARCH"], !query.isEmpty {
            vm.searchQuery = query
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
                locateSearchHit(advance: false)
            }
        }
        if let scrollY = env["INFINI_SCROLL_Y"], let y = Double(scrollY) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) {
                CanvasScroller.scroll(toY: CGFloat(y))
            }
        }
        // 性能取证：不移动鼠标，程序化从顶到底扫一遍，供 sample/instruments 采样。
        if env["INFINI_SCROLL_SWEEP"] == "1" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {
                Task { @MainActor in
                    let started = CFAbsoluteTimeGetCurrent()
                    var y: CGFloat = 0
                    var steps = 0
                    while y <= 60000 {
                        CanvasScroller.scroll(toY: y)
                        y += 240
                        steps += 1
                        try? await Task.sleep(nanoseconds: 16_000_000)
                    }
                    if env["INFINI_SCROLL_LOG"] == "1" {
                        NSLog("[infini-scroll] completed steps=%d in %.2fs",
                              steps, CFAbsoluteTimeGetCurrent() - started)
                    }
                }
            }
        }
        if let extra = env["INFINI_EXTRA_FOLDER"], !extra.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) {
                let extraURL = URL(fileURLWithPath: extra, isDirectory: true).standardizedFileURL
                vm.openFolder(extraURL)
                if env["INFINI_SPLIT_TABS"] == "1" {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2.6) {
                        guard let right = vm.tabs.first(where: {
                            $0.id.standardizedFileURL == extraURL
                        }) else { return }
                        guard let left = vm.tabs.first(where: {
                            $0.id.standardizedFileURL != extraURL
                        }) else { return }
                        splitTabs(left: left.id, right: right.id)
                    }
                }
            }
        }
        if let zoom = env["INFINI_ZOOM"], let value = Double(zoom) {
            // 扫描/自动适配会在打开后改写缩放，延迟一点再设
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
                CanvasZoom.set(CGFloat(value))
            }
        }
        vm.openFolder(dir)
        // 自动化取证：把第一组钉住，方便按窗口截图对照「图钉 75% 固定」。
        if env["INFINI_PIN_FIRST"] == "1" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.8) {
                guard let first = GroupedCanvasView.makeGroups(vm.displayItems, grouping: grouping).first else { return }
                CanvasPinStore.shared.clear()
                CanvasPinStore.shared.toggle(first.id)
            }
        }
        if let name = env["INFINI_PREVIEW_NAME"], !name.isEmpty {
            waitForItem(named: name, in: dir, attempts: 30)
        } else if let mode = env["INFINI_PREVIEW_FIRST"], !mode.isEmpty {
            waitForFirstItem(in: dir, mode: mode)
        }
        // 自动化取证：INFINI_PREVIEW_FLIP=next|prev 在预览打开后切一篇/一张，用来截图对照。
        if let flip = env["INFINI_PREVIEW_FLIP"], !flip.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) {
                if flip == "prev" { vm.selectPrevious() } else { vm.selectNext() }
            }
        }
    }

    /// 自动化取证用：等扫描完成，把第一条（或第一条 Markdown）打进预览。
    private func waitForFirstItem(in dir: URL, mode: String, attempts: Int = 25) {
        guard attempts > 0 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            let tab = vm.tabs.first { $0.id == dir || $0.id.standardizedFileURL == dir }
            let candidates = tab?.items ?? []
            let item = mode == "markdown"
                ? candidates.first(where: { $0.kind == .markdown })
                : candidates.first
            if let item {
                vm.selectedItem = item
                CanvasSelection.shared.selectOnly(item.id)
            } else {
                waitForFirstItem(in: dir, mode: mode, attempts: attempts - 1)
            }
        }
    }

    private func waitForItem(named name: String, in dir: URL, attempts: Int) {
        guard attempts > 0 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            if let tab = vm.tabs.first(where: { $0.id == dir }),
               let item = tab.items.first(where: { $0.url.lastPathComponent == name }) {
                vm.selectedItem = item
                CanvasSelection.shared.selectOnly(item.id)
            } else {
                waitForItem(named: name, in: dir, attempts: attempts - 1)
            }
        }
    }

    private func copyTray() {
        let paths = tray.ids.map(\.path).joined(separator: "\n")
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(paths, forType: .string)
    }

    /// 是否显示左侧文件夹列表（单标签也显示，左上开关可收起）
    private var showsSidebar: Bool { !vm.tabs.isEmpty && !sidebarCollapsed }

    /// 常驻筛选 chips：全部 / 收藏 / 今天 / 已选 / 候选篮
    /// 右边栏打开后左列变窄，所以整行可横向滚，避免 chip 被裁掉。
    private var filterChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                chip("全部", active: !onlySelected && !onlyTray && !todayOnly && vm.minRating == 0 && !showHiddenImages) {
                    onlySelected = false; onlyTray = false; todayOnly = false
                    vm.minRating = 0; showHiddenImages = false
                }
                chip("收藏", active: vm.minRating > 0) {
                    vm.minRating = vm.minRating > 0 ? 0 : 1
                }
                chip("今天", active: todayOnly) { todayOnly.toggle() }
                chip("已选 \(selection.orderedIDs.count)", active: onlySelected,
                     enabled: !selection.orderedIDs.isEmpty) {
                    onlyTray = false; onlySelected.toggle()
                }
                chip("候选篮 \(tray.count)", active: onlyTray, enabled: !tray.isEmpty) {
                    onlySelected = false; onlyTray.toggle()
                }
                if showHiddenImages {
                    chip("含隐藏", active: true) { showHiddenImages = false }
                }
                // 类型轴：与左边的「范围」轴用一条细分隔线分开（左边筛子集，右边筛图片/文档）
                Divider()
                    .frame(height: 14)
                    .opacity(0.5)
                    .padding(.horizontal, 6)
                Text("类型")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.secondary)
                kindFilterControl
                // 视图切换挪到「图片 / 文档」后面：右上角腾出来给右边栏的文档名
                viewModeControl
            }
            .padding(.horizontal, 12)
            .offset(y: -6)
            .frame(height: 44, alignment: .center)
        }
        .frame(height: 44)
    }

    /// 按类型筛选（⌘1 / ⌘2 / ⌘3）。用与左侧「收藏 / 今天」同款的 chip，
    /// 不再用系统 segmented（未选中的文字太黑，跟左边融不到一起）。
    private var kindFilterControl: some View {
        HStack(spacing: 6) {
            ForEach(MediaKindFilter.allCases) { filter in
                chip(filter.title, active: vm.kindFilter == filter) {
                    applyKindFilter(filter)
                }
            }
        }
        .help(kindFilterHelp)
    }

    /// 悬停提示里带上各类型的实际数量：横向筛选条不适合把计数塞进每一个分段（宽度会跳）。
    private var kindFilterHelp: String {
        let images = vm.items.filter { $0.kind == .image }.count
        let docs = vm.items.filter { $0.kind == .markdown }.count
        return "按类型筛选：全部 \(images + docs) · 图片 \(images) · 文档 \(docs)（⌘1 / ⌘2 / ⌘3）"
    }

    /// 画布 / 列表切换（⌘L）。图标分段，放在筛选条最右：它改变的是「同一批条目怎么摆」。
    private var viewModeControl: some View {
        Picker("视图", selection: Binding(
            get: { viewMode },
            set: { viewModeRaw = $0.rawValue }
        )) {
            ForEach(MediaViewMode.allCases) { mode in
                Image(systemName: mode.symbol)
                    .help(mode.title)
                    .tag(mode)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .controlSize(.regular)
        .fixedSize()
        .help("切换视图：画布 / 列表（⌘L）")
    }

    private func applyKindFilter(_ filter: MediaKindFilter) {
        vm.kindFilter = filter
        let visible = Set(vm.displayItems.map(\.id))
        if let selected = vm.selectedItem, !visible.contains(selected.id) {
            vm.selectedItem = nil
        }
        let remaining = CanvasSelection.shared.orderedIDs.filter { visible.contains($0) }
        if remaining.count != CanvasSelection.shared.orderedIDs.count {
            CanvasSelection.shared.set(remaining)
        }
    }

    // MARK: - 顶部文件夹标签（向上滚动时出现）

    private struct FolderSection: Identifiable {
        let id: String
        let title: String
        let titleY: CGFloat
        let count: Int
        /// 这个标签对应的真实文件夹；拖到左侧导航时直接 openFolder。
        let url: URL
    }

    /// 当前画布里各个二级文件夹的「段落」：第一个分组的 y 与条目数。
    private var folderSections: [FolderSection] {
        guard viewMode == .canvas, !canvasItems.isEmpty else { return [] }
        let scale = magnification
        let width = panes.focused.width.viewportWidth
        let layout = panes.focused.layout.layout(items: canvasItems, grouping: grouping,
                                               folderGrouping: folderGrouping,
                                               scale: scale, width: width, vGap: 12 * scale,
                                               groupBottom: 30 * scale, pad: 12 * scale,
                                               titleBlock: GroupedCanvasView.groupTitleBlock(scale))
        var counts: [String: Int] = [:]
        for item in canvasItems { counts[folderGrouping.folder(of: item), default: 0] += 1 }

        let root = vm.folder ?? URL(fileURLWithPath: "/")
        var result: [FolderSection] = []
        var seen = Set<String>()
        for info in layout.groups {
            let folder = GroupedCanvasView.folderOf(info.id)
            guard seen.insert(folder).inserted else { continue }
            result.append(FolderSection(id: folder,
                                        title: folder.isEmpty ? "根目录" : GroupedCanvasView.folderDisplayName(folder),
                                        titleY: info.titleY,
                                        count: counts[folder] ?? 0,
                                        url: folder.isEmpty
                                            ? root
                                            : root.appendingPathComponent(folder, isDirectory: true)))
        }
        return result
    }

    /// 顶部文件夹标签条：自己订阅视口，避免滚动时重建整个 ContentView。
    private struct FolderSwitcherOverlay: View {
        let sections: [FolderSection]
        let onJump: (FolderSection) -> Void
        var onSplit: (FolderSection, FolderSection?) -> Void = { _, _ in }
        @ObservedObject private var viewport: CanvasViewport
        @ObservedObject private var pinStore: CanvasPinStore

        init(pane: CanvasPane,
             sections: [FolderSection],
             onJump: @escaping (FolderSection) -> Void,
             onSplit: @escaping (FolderSection, FolderSection?) -> Void) {
            self.sections = sections
            self.onJump = onJump
            self.onSplit = onSplit
            _viewport = ObservedObject(wrappedValue: pane.viewport)
            _pinStore = ObservedObject(wrappedValue: pane.pin)
        }

        private var visible: Bool { sections.count > 1 && viewport.top > 30 }
        private var activeSection: FolderSection? {
            let probe = viewport.top + 80
            return sections.last { $0.titleY <= probe } ?? sections.first
        }
        private var activeID: String? { activeSection?.id }

        var body: some View {
            Group {
                if visible {
                    bar
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .animation(.easeOut(duration: 0.15), value: visible)
        }

        private var bar: some View {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    Image(systemName: "folder")
                        .font(.system(size: 9))
                        .foregroundStyle(.secondary)
                    ForEach(sections) { section in
                        let active = activeID == section.id
                        Button { onJump(section) } label: {
                            HStack(spacing: 4) {
                                Text(section.title)
                                    .font(.system(size: 11.5, weight: .regular))
                                Text("\(section.count)")
                                    .font(.system(size: 10))
                                    .foregroundStyle(active ? Color.primary.opacity(0.55) : Color.secondary.opacity(0.75))
                            }
                            .foregroundStyle(active ? Color.primary : Color.secondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .focusable(false)
                        .help("\(section.id)（\(section.count) 项） · 右键可「在右侧分屏打开」 · 可拖到左侧导航新增")
                        .onDrag {
                            NSItemProvider(contentsOf: section.url) ?? NSItemProvider()
                        }
                        .contextMenu {
                            Button("跳到这一段") { onJump(section) }
                            Button("在右侧分屏打开") { onSplit(section, activeSection) }
                                .help("把这一段和当前这一段左右并排，方便逐张对照")
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
            }
            .frame(height: GroupedCanvasView.folderTabsHeight)
            .background {
                if !pinStore.isOverlayVisible { FrostedBarBackground() }
            }
            .overlay(alignment: .bottom) {
                if !pinStore.isOverlayVisible {
                    Rectangle()
                        .fill(Color.black.opacity(0.06))
                        .frame(height: 0.5)
                }
            }
        }
    }

    private func jump(to section: FolderSection) {
        // 顶部标签条会盖住约 32pt，往上留出它的高度，让分组标题正好露在标签条下面
        CanvasScroller.scroll(toY: max(0, section.titleY - 40))
    }

    /// 标签分面：来自 front matter 的 tags，点一个只看这一类。
    @ViewBuilder
    private var tagChipsRow: some View {
        let tags = vm.availableTags
        if !tags.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    Image(systemName: "tag")
                        .font(.system(size: 9))
                        .foregroundStyle(.secondary)
                    ForEach(tags.prefix(24), id: \.tag) { entry in
                        chip("#\(entry.tag)  \(entry.count)", active: vm.activeTag == entry.tag) {
                            vm.activeTag = (vm.activeTag == entry.tag) ? nil : entry.tag
                        }
                    }
                    if vm.activeTag != nil {
                        chip("清除标签", active: false) { vm.activeTag = nil }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 4)
            }
        }
    }

    private func chip(_ title: String, active: Bool, enabled: Bool = true,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13.5, weight: .regular))
                .foregroundStyle(active ? Color.white : (enabled ? Color.secondary : Color.secondary.opacity(0.4)))
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(
                    Capsule().fill(active ? Color.accentColor : Color.primary.opacity(0.06))
                )
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .disabled(!enabled)
    }

    /// 类型筛选把结果筛空时的提示（不隐藏入口，用户能立刻看懂为什么是空的）。
    private var emptyFilterHint: some View {
        VStack(spacing: 10) {
            Image(systemName: vm.kindFilter.symbol)
                .font(.system(size: 30, weight: .light))
                .foregroundStyle(.secondary)
            Text(emptyFilterText)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
            Button("看全部") { applyKindFilter(.all) }
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
        .padding(24)
        .allowsHitTesting(true)
    }

    private var emptyFilterText: String {
        // 区分「这个文件夹真的没有这种类型」和「被搜索/收藏/隐藏筛掉了」，避免误导
        let matchingKind = vm.items.filter { vm.kindFilter.matches($0.kind) }.count
        if matchingKind == 0 {
            switch vm.kindFilter {
            case .documents: return "这个文件夹里没有 Markdown 文档"
            case .images: return "这个文件夹里没有图片"
            case .all: return "这个文件夹里没有可显示的条目"
            }
        }
        return "当前筛选下没有可显示的条目"
    }

    /// 搜索即定位：画布滚到命中的那一块并闪一下高亮；再按一次（回车）跳到下一个。
    private func locateSearchHit(advance: Bool) {
        let matches = vm.displayItems
        guard !matches.isEmpty else { return }
        let target: MediaItem?
        if advance,
           let current = AppUIState.shared.searchHitURL,
           let index = matches.firstIndex(where: { $0.id == current }) {
            target = matches[(index + 1) % matches.count]
        } else {
            target = matches.first
        }
        guard let target else { return }
        CanvasScroller.reveal(target.id)
        CanvasSelection.shared.selectOnly(target.id)
        AppUIState.shared.markSearchHit(target.id)
    }

    // MARK: - 分屏（v0.59.0）

    /// 画布槽位：单屏 = 一块画布；分屏 = 左屏 + 1px 分隔线 + 右屏（本版不可拖）。
    /// 只动画布槽位内部，标题栏/工具栏/侧栏/筛选条都不动。
    @ViewBuilder
    private var canvasSlot: some View {
        if viewMode == .list {
            MediaListView(items: canvasItems)
        } else if panes.isSplit, let left = panes.left, let right = panes.right {
            GeometryReader { geo in
                let total = max(1, geo.size.width)
                let available = max(1, total - splitDividerWidth)
                let ratio = clampedSplitRatio(total: total)
                HStack(spacing: 0) {
                    paneColumn(left)
                        .frame(width: available * ratio)
                    splitDivider(total: total)
                    paneColumn(right)
                        .frame(maxWidth: .infinity)
                }
            }
        } else {
            canvasPane(panes.focused)
        }
    }

    // MARK: 分屏中线（可拖）

    private let splitDividerWidth: CGFloat = 9
    /// 单屏最小宽度：再窄就触发画布的 320pt 下限，布局会跳
    private let splitMinPaneWidth: CGFloat = 280

    private func clampedRatio(_ value: Double, available: CGFloat) -> Double {
        let minRatio = Double(splitMinPaneWidth / max(1, available))
        guard minRatio < 0.5 else { return 0.5 }
        return min(max(value, minRatio), 1 - minRatio)
    }

    private func clampedSplitRatio(total: CGFloat) -> Double {
        clampedRatio(splitDragRatio ?? splitRatio, available: max(1, total - splitDividerWidth))
    }

    /// 中线：1px 线画在 9pt 命中区正中（同右栏/侧栏手柄），拖动改左右宽度，双击回 50/50。
    private func splitDivider(total: CGFloat) -> some View {
        let active = splitHovered || splitDragging
        return ZStack {
            Rectangle()
                .fill(active ? Color.accentColor.opacity(0.55) : Color.primary.opacity(0.10))
                .frame(width: 1)
        }
        .frame(width: splitDividerWidth)
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        .onHover { inside in
            splitHovered = inside
            if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
        }
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    if !splitDragging {
                        splitDragging = true
                        splitDragStartRatio = splitRatio
                    }
                    let available = max(1, total - splitDividerWidth)
                    let start = splitDragStartRatio ?? splitRatio
                    splitDragRatio = clampedRatio(start + Double(value.translation.width / available),
                                                  available: available)
                }
                .onEnded { _ in
                    if let ratio = splitDragRatio { splitRatio = ratio }
                    splitDragRatio = nil
                    splitDragging = false
                    splitDragStartRatio = nil
                }
        )
        .onTapGesture(count: 2) {
            splitDragRatio = nil
            splitRatio = 0.5
        }
        .help("拖动调整左右宽度 · 双击恢复 50/50")
        .accessibilityLabel("左右分屏分隔线")
    }

    /// 分屏里的一屏：画布铺满，30pt 目录标题**浮在画布上**（毛玻璃，图片从它下面滑过）。
    private func paneColumn(_ pane: CanvasPane) -> some View {
        ZStack(alignment: .top) {
            canvasPane(pane, contentTopInset: GroupedCanvasView.folderTabsHeight)
            paneHeader(pane)
                .frame(maxWidth: .infinity)
                .zIndex(1)
        }
    }

    /// 深色模式下画布内容统一压暗（v0.59.1）。
    /// 只盖一层 5% 黑：不烘焙进缩略图（否则缓存/悬停都会重复变暗），也不给每个单元格加遮罩
    /// （会破坏 `ThumbnailCell.hasChrome` 的省层优化）。浅色模式下为 0。
    private var darkCanvasVeilOpacity: Double {
        colorScheme == .dark ? 0.05 : 0
    }

    /// 一屏的画布内容（分屏/单屏共用）。
    /// `contentTopInset`：分屏时 = 屏标题行高度，让第一组从毛玻璃下面开始；单屏为 0。
    private func canvasPane(_ pane: CanvasPane, contentTopInset: CGFloat = 0) -> some View {
        CanvasView(
            pane: pane,
            items: canvasItems(for: pane),
            onSelect: { item in
                panes.focus(pane)
                vm.selectedItem = item
            },
            fitToken: ui.fitRequest,
            contentTopInset: contentTopInset,
            grouping: grouping,
            showHiddenImages: showHiddenImages,
            fileNameAlwaysVisible: fileNameDisplayRaw == FileNameDisplay.always.rawValue,
            duplicateCounts: vm.duplicateCounts
        )
        .overlay {
            if darkCanvasVeilOpacity > 0 {
                Color.black.opacity(darkCanvasVeilOpacity)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }

    /// 分屏标题：绑定了文件夹标签就显示文件夹名，否则显示当前段落名。
    private func paneTitle(_ pane: CanvasPane) -> String {
        if let tabID = pane.tabID, let tab = vm.tabs.first(where: { $0.id == tabID }) {
            return tab.name
        }
        return pane.scope.title
    }

    /// 左侧导航：把另一个文件夹放到右屏，和当前文件夹并排比对。
    private func openTabInRightPane(_ tab: LibraryViewModel.Tab) {
        guard tab.id != vm.activeTabID || panes.isSplit else { return }
        let leftTab = panes.isSplit ? panes.left?.tabID : vm.activeTabID
        splitTabs(left: leftTab, right: tab.id)
    }

    /// 左右两屏各绑一个文件夹标签：真正实现「不同文件夹并排审图」。
    private func splitTabs(left leftTab: URL?, right rightTab: URL) {
        if !panes.isSplit {
            panes.enterSplit(left: .all, right: .all)
        }
        panes.left?.tabID = leftTab
        panes.left?.scope = .all
        panes.right?.tabID = rightTab
        panes.right?.scope = .all
        if let right = panes.right { panes.focus(right) }
        syncPaneScopes()
    }

    /// 刷新当前所有可见屏对应的文件夹（分屏时两屏都刷），否则只刷当前标签。
    private func reloadVisibleTabs() {
        var ids = Set<URL>()
        for pane in panes.panes {
            if let id = pane.tabID { ids.insert(id) }
        }
        if ids.isEmpty, let active = vm.activeTabID { ids.insert(active) }
        vm.reload(tabIDs: ids)
    }

    private func closeTab(_ tab: LibraryViewModel.Tab) {
        vm.closeTab(tab.id)
        for pane in panes.panes where pane.tabID == tab.id {
            pane.tabID = nil
        }
        syncPaneScopes()
    }

    /// 分屏标题行：目录名 + 张数 + 焦点标识 + 退出。焦点屏底部一条 accent 线。
    private func paneHeader(_ pane: CanvasPane) -> some View {
        let isFocused = panes.focused.id == pane.id
        return HStack(spacing: 6) {
            Image(systemName: "folder")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
            Text(paneTitle(pane))
                .font(.system(size: 11.5, weight: .regular))
                .foregroundStyle(isFocused ? Color.primary : Color.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
            Text("\(canvasItems(for: pane).count)")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
            if isFocused {
                Text("焦点")
                    .font(.system(size: 9))
                    .foregroundStyle(Color.accentColor)
            }
            Spacer(minLength: 0)
            Button {
                panes.exitSplit()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusable(false)
            .help("退出左右分屏")
        }
        .padding(.horizontal, 12)
        .frame(height: GroupedCanvasView.folderTabsHeight)
        .background(FrostedBarBackground())
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(isFocused ? Color.accentColor : Color.primary.opacity(0.08))
                .frame(height: isFocused ? 2 : 0.5)
        }
        .contentShape(Rectangle())
        .onTapGesture { panes.focus(pane) }
    }

    /// 把某个标签分到右侧：左屏取当前滚到的段落，右屏取被点的这个。
    private func splitRight(_ target: FolderSection, from current: FolderSection?) {
        guard viewMode == .canvas, let targetSection = folderSections.first(where: { $0.id == target.id }) else { return }
        if panes.isSplit {
            panes.setScope(.folder(targetSection.id), for: panes.focused)
            return
        }
        var left = current ?? folderSections.first ?? targetSection
        if left.id == targetSection.id {
            left = folderSections.first(where: { $0.id != targetSection.id }) ?? left
        }
        guard left.id != targetSection.id else { return }
        panes.enterSplit(left: .folder(left.id), right: .folder(targetSection.id))
        panes.left?.tabID = vm.activeTabID
        panes.right?.tabID = vm.activeTabID
        syncPaneScopes()
    }

    /// 当前焦点屏滚动所在的段落（决定分屏时左屏放哪一段）。
    private var currentSection: FolderSection? {
        let sections = folderSections
        let probe = panes.focused.viewport.top + 80
        return sections.last { $0.titleY <= probe } ?? sections.first
    }

    /// 把每屏实际的条目写回 CanvasPane（⇧ 区间 / 框选 / 拼图的作用域都读它），
    /// 同时同步焦点屏的可见条目与预览范围。
    private func syncPaneScopes() {
        for pane in panes.panes {
            pane.items = canvasItems(for: pane)
        }
        let focusedItems = canvasItems(for: panes.focused)
        CanvasController.shared.setVisibleItems(focusedItems)
        vm.previewScopeIDs = Set(focusedItems.map(\.id))
    }

    /// 某一屏实际展示的条目：基础列表 → 本屏范围 → 临时视图（只看已选 / 只看候选篮）。
    private func canvasItems(for pane: CanvasPane) -> [MediaItem] {
        var base = vm.displayItems(for: pane.tabID)
        if todayOnly {
            base = base.filter { Calendar.current.isDateInToday($0.creationDate) }
        }
        if folderGrouping == .rootOnly {
            base = base.filter { $0.relativeFolder.isEmpty }
        }
        if let folder = pane.scope.folder {
            base = base.filter { folderGrouping.folder(of: $0) == folder }
        }
        if onlyTray {
            let ids = Set(tray.ids)
            return base.filter { ids.contains($0.id) }
        }
        if onlySelected {
            let ids = Set(pane.selection.orderedIDs)
            return base.filter { ids.contains($0.id) }
        }
        return base
    }

    /// 焦点屏的条目（现有代码里的 `canvasItems` 口径）
    private var canvasItems: [MediaItem] { canvasItems(for: panes.focused) }

    /// 临时视图是否开启（用于标题角标与 Esc 退出）
    private var inTemporaryView: Bool { onlySelected || onlyTray }

    /// 侧栏右缘的拖拽手柄（悬停变左右箭头，拖动改宽度）
    private var sidebarResizeHandle: some View {
        Rectangle()
            .fill(resizingSidebar ? Color.accentColor.opacity(0.35) : Color.clear)
            .frame(width: 6)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .onHover { inside in
                if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
            }
            .gesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { value in
                        if sidebarDragStart == nil { sidebarDragStart = sidebarWidth }
                        resizingSidebar = true
                        sidebarWidth = min(460, max(130, (sidebarDragStart ?? sidebarWidth) + value.translation.width))
                        // 实时让位：画布跟着缩/扩，松手后不再「突然跳一下」
                    }
                    .onEnded { _ in
                        resizingSidebar = false
                        sidebarDragStart = nil
                        // 拖完（无论变宽还是变窄）都把画布让位对齐：
                        // 变宽时如果继续覆盖，右侧数据会被挡住，用户还得把侧栏拖回去
                    }
            )
    }

    // MARK: - 选中操作条（把快捷键变成看得见的按钮）

    /// 选中项当前的共同评分；不一致时返回 0（星条不点亮）。
    private var selectionRating: Int {
        let values = CanvasController.shared.selectionItems().map { ratings.rating(for: $0.url) }
        guard let first = values.first, values.allSatisfy({ $0 == first }) else { return 0 }
        return first
    }

    /// 选中条上的「裁剪」：预览开着时以当前预览图为准，避免和画布选中不同步时跳到另一张。
    private var cropActionItem: MediaItem? {
        if let preview = vm.selectedItem, preview.kind == .image {
            return preview
        }
        guard selection.orderedIDs.count == 1,
              let id = selection.orderedIDs.first,
              let item = CanvasController.shared.selectionItems().first(where: { $0.id == id }),
              item.kind == .image else { return nil }
        return item
    }

    private var selectionActionBar: some View {
        HStack(spacing: 14) {
            // 星级：只显示已评的星（0 星时不占宽度）；悬停展开 5 颗可点
            starSection

            Divider().frame(height: 18).overlay(Color.white.opacity(0.18))

            Menu {
                Button("复制图片") { CanvasController.copyImages(CanvasController.shared.selectionItems()) }
                Button("复制路径") { CanvasController.copyPaths(CanvasController.shared.selectionItems()) }
                Button("复制文件名") { CanvasController.copyNames(CanvasController.shared.selectionItems()) }
            } label: {
                HStack(spacing: 5) {
                    Text("复制")
                        .font(.system(size: 12.5))
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8, weight: .semibold))
                }
                .foregroundStyle(.white.opacity(0.9))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .tint(.white)
            .fixedSize()

            Button { CanvasController.exportCollage(CanvasController.shared.selectionItems()) } label: {
                Text("拼图…")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.white.opacity(0.9))
            }
            .buttonStyle(.plain)
            .disabled(selection.orderedIDs.count < 2)
            .help("拼成一张图并导出（≥2 张）")

            Button { CanvasController.export(CanvasController.shared.selectionItems()) } label: {
                Text("导出")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.white.opacity(0.9))
            }
            .buttonStyle(.plain)

            Button { CanvasController.share(CanvasController.shared.selectionItems()) } label: {
                Text("分享")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.white.opacity(0.9))
            }
            .buttonStyle(.plain)

            Divider().frame(height: 18).overlay(Color.white.opacity(0.18))

            // 产品特有动作：必须有固定按钮入口（快捷键只是加速）
            Button {
                onlyTray = false
                onlySelected = true
            } label: {
                Text("只看已选")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.white.opacity(0.9))
            }
            .buttonStyle(.plain)
            .help("只看已选（S）")

            Button {
                TrayStore.shared.toggle(CanvasController.shared.selectionItems().map(\.id))
            } label: {
                Text(TrayStore.shared.ids.contains(where: { selection.orderedIDs.contains($0) })
                      ? "移出候选篮" : "收进候选篮")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.white.opacity(0.9))
            }
            .buttonStyle(.plain)
            .help("收进 / 取出候选篮（T）")

            Divider().frame(height: 18).overlay(Color.white.opacity(0.18))

            Button {
                let items = vm.displayItems
                guard !items.isEmpty else { return }
                ReviewWindowController.shared.show(items: items, startAt: CanvasController.shared.previewTarget)
            } label: {
                Text("审片")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.white.opacity(0.9))
            }
            .buttonStyle(.plain)

            if let item = cropActionItem {
                Button {
                    // 已经在预览这张图时不要再 openPreview：那会重新走选中/预览状态，
                    // 极端情况下把当前预览清空，裁剪层只剩黑底。
                    if vm.selectedItem?.id != item.id {
                        CanvasController.shared.openPreview(item)
                    }
                    ui.pendingCropURL = item.id
                } label: {
                    Text("裁剪")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.white.opacity(0.9))
                }
                .buttonStyle(.plain)
                .help("在预览里裁剪这张图")
            }
        }
        .foregroundStyle(.white)
        .fixedSize()
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(
            ZStack {
                VisualEffectBackground(material: .hudWindow, blending: .withinWindow)
                Color.black.opacity(0.8)
            }
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.35), radius: 14, y: 5)
    }

    /// 收藏按钮：一颗星，亮 = 选中项都已收藏。
    @ViewBuilder
    private var starSection: some View {
        let rating = selectionRating
        Button {
            let next = rating > 0 ? 0 : 1
            RatingStore.shared.set(next, for: CanvasController.shared.selectionItems().map(\.url))
        } label: {
            StarIcon(filled: rating > 0, size: 14)
        }
        .buttonStyle(.plain)
        .help(rating > 0 ? "取消收藏" : "收藏")
    }

    /// 左侧文件夹列表：可收起的浮层面板（参考 macOS 边栏）。
    /// 顶部右侧是收起按钮，底部是「添加文件夹」。
    /// 侧栏：文件夹列表（图标 + 名称 + 张数），纯白底、无分割线。
    private var folderSidebar: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 1) {
                    ForEach(vm.tabs) { tab in
                        sidebarFolderRow(tab)
                    }
                }
                .padding(.horizontal, 6)
                .padding(.top, 0)       // 再上移 24px，与首行日期齐平
                .padding(.bottom, 8)
            }

        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(SidebarTheme.background(colorScheme))
        .overlay {
            if isSidebarFolderDropTargeted {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.accentColor, lineWidth: 2)
                    .padding(4)
                    .allowsHitTesting(false)
                VStack(spacing: 5) {
                    Image(systemName: "folder.badge.plus")
                        .font(.system(size: 15))
                    Text("松手加入导航")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .allowsHitTesting(false)
            }
        }
        .contentShape(Rectangle())
        .animation(.easeOut(duration: 0.12), value: isSidebarFolderDropTargeted)
        .onDrop(of: [UTType.fileURL.identifier],
                isTargeted: $isSidebarFolderDropTargeted) { providers in
            acceptFolderDrop(providers)
        }
    }

    /// 把拖入侧栏的文件夹加成一个新的导航项；文件忽略，避免把单张图误开成标签。
    private func acceptFolderDrop(_ providers: [NSItemProvider]) -> Bool {
        var accepted = false
        for provider in providers {
            guard provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) else { continue }
            accepted = true
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return }
                let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
                guard isDirectory else { return }
                Task { @MainActor in
                    vm.openFolder(url)
                }
            }
        }
        return accepted
    }

    /// 侧栏名称最多显示 6 个字符，其余用省略号。
    static func shortName(_ name: String, limit: Int = 9) -> String {
        name.count <= limit ? name : String(name.prefix(limit)) + "…"
    }

    /// 文件夹行：图标 + 名称 + 张数（原来的列表格式）。
    private func sidebarFolderRow(_ tab: LibraryViewModel.Tab) -> some View {
        let isActive = vm.activeTabID == tab.id
        return HStack(spacing: 7) {
            // 左侧图标单独一颗按钮：点它直接在访达里打开文件夹；
            // 行其余区域仍然是切换文件夹，互不误触。
            Button {
                // 打开上层目录并选中当前文件夹，同时把访达带到前台（旧版行为）
                NSWorkspace.shared.activateFileViewerSelecting([tab.id])
                NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder")
                    .first?.activate(options: [.activateAllWindows])
            } label: {
                Image(systemName: tab.isTemporary ? "clock" : "folder")
                    .font(.system(size: 12))
                    .foregroundStyle(isActive ? Color.accentColor : Color.secondary)
                    .frame(width: 17, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusable(false)
            .focusEffectDisabled()
            .help("在访达中打开上层文件夹")

            Button {
                if panes.isSplit {
                    // 分屏时，点左侧导航 = 把该文件夹装进当前焦点屏（另一屏保持不动）。
                    panes.focused.tabID = tab.id
                    panes.focused.scope = .all
                    vm.selectTab(tab.id)
                    syncPaneScopes()
                } else {
                    vm.selectTab(tab.id)
                }
            } label: {
                HStack(spacing: 7) {
                    Text(tab.name)
                        .font(.system(size: 12.5))
                        .foregroundStyle(isActive ? Color.accentColor : Color.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        // 拖动时保持完整文本、由侧栏边缘裁切：字符是"被揭开"而不是反复重排
                        .fixedSize(horizontal: resizingSidebar, vertical: false)
                        .layoutPriority(resizingSidebar ? 1 : 0)
                    Spacer(minLength: 2)
                    // 窄侧栏时不显示张数，把宽度让给文件名（保证能显示到 9 个字符）
                    if sidebarWidth >= 170 {
                        Text("\(tab.items.count)")
                            .font(.system(size: 11))
                            .foregroundStyle(isActive ? Color.accentColor.opacity(0.8) : Color.secondary)
                            .monospacedDigit()
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusable(false)
            .focusEffectDisabled()
        }
        .padding(.horizontal, 8)
        // 行高 +16px（8pt）：多文件夹时列表更透气
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)   // +4px（2pt）更圆
                .fill(isActive ? Color.accentColor.opacity(0.14) : Color.clear)
        )
        .help(tab.id.path)
        .contextMenu {
            Button("在右侧分屏打开") { openTabInRightPane(tab) }
                .disabled(panes.isSplit && panes.right?.tabID == tab.id)
            Divider()
            Button("在访达中打开文件夹") { NSWorkspace.shared.open(tab.id) }
            Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([tab.id]) }
            Button("关闭标签") { closeTab(tab) }
        }
    }

    /// 旧版「悬停显示文件名」布尔开关 → 新版三档；只迁一次。
    private func migrateFileNameSetting() {
        let defaults = UserDefaults.standard
        guard defaults.string(forKey: "fileNameDisplay") == nil,
              defaults.object(forKey: "showFileNameOnHover") != nil else { return }
        let old = defaults.bool(forKey: "showFileNameOnHover")
        defaults.set(old ? FileNameDisplay.hover.rawValue : FileNameDisplay.off.rawValue,
                     forKey: "fileNameDisplay")
    }

    /// 接收拖进来的文件夹：当作「添加文件夹」处理。
    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        let group = DispatchGroup()
        var urls: [URL] = []
        let lock = NSLock()

        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            group.enter()
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                if let url {
                    lock.lock()
                    urls.append(url)
                    lock.unlock()
                }
                group.leave()
            }
        }
        group.notify(queue: .main) {
            let folders = urls.filter { url in
                var isDir: ObjCBool = false
                return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
            }
            let files = urls.filter { url in
                guard !folders.contains(url) else { return false }
                return FolderScanner.isMediaFile(url)
            }

            if !folders.isEmpty { vm.openFolders(folders) }
            // 拖进来的是图片 / Markdown：临时建一个「时:分:秒」的集合
            if !files.isEmpty { vm.openTemporaryCollection(files) }
        }
        return true
    }

    /// 进入审片全屏：从当前选中（或第一张）开始。
    private func startReview() {
        let items = vm.displayItems
        guard !items.isEmpty else { return }
        let start = CanvasController.shared.previewTarget ?? items.first
        ReviewWindowController.shared.show(items: items, startAt: start)
    }

    private func percent(_ value: CGFloat) -> String {
        "\(Int((value * 100).rounded()))%"
    }

    /// 沿档位前进/后退一格。
    private func zoomStep(_ dir: CGFloat) {
        // 用焦点屏的 CanvasScaleStore 作为唯一真源：键盘/按钮/捏合最后都落到这里。
        // 从任意中间值（捏合后的 63%）出发，向上找第一个更大的档、向下找第一个更小的档。
        let current = magnification
        let target: CGFloat
        if dir > 0 {
            target = zoomLevels.first(where: { $0 > current + 0.0001 }) ?? zoomLevels.last!
        } else {
            target = zoomLevels.last(where: { $0 < current - 0.0001 }) ?? zoomLevels.first!
        }
        guard abs(target - current) > 0.0001 else { return }
        CanvasZoom.set(target)
    }

    private var emptyState: some View {
        VStack(spacing: 16) {
            Image(systemName: "photo.on.rectangle.angled")
                .font(.system(size: 48))
                .foregroundStyle(.secondary)
            Text("选择含图片或 Markdown 的文件夹，以画布方式浏览")
                .font(.title3)
            Text("支持 PNG / JPG / HEIC / TIFF / WebP 与 .md，按创建时间分组平铺")
                .font(.caption)
                .foregroundStyle(.secondary)
            Button("选择文件夹…") {
                ui.showFolderPicker = true
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// 侧栏材质：对齐 Finder / 预览的原生侧栏（NSVisualEffectView .sidebar）。
struct SidebarMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

/// 文件夹封面：取该文件夹最新一张图的缩略图。
struct FolderCover: View {
    let item: MediaItem?
    @State private var image: NSImage?

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color.primary.opacity(0.10), Color.primary.opacity(0.04)],
                           startPoint: .top, endPoint: .bottom)
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                Image(systemName: "folder")
                    .font(.system(size: 28))
                    .foregroundStyle(.secondary)
            }
        }
        .task(id: item?.id) {
            guard let url = item?.url else { return }
            let thumb = await Task.detached(priority: .utility) {
                ThumbnailEngine.rawThumbnail(for: url, maxPixel: 360)
            }.value
            image = thumb
        }
    }
}

/// 侧栏缩略图：异步取小图，宽度撑满侧栏。
struct SidebarThumbnail: View {
    let item: MediaItem
    @State private var image: NSImage?

    /// 侧栏宽度 208 − 左右各 12 = 184
    private let width: CGFloat = 184

    private var height: CGFloat {
        let aspect = GroupedCanvasView.aspectRatio(of: item)
        return min(170, max(70, width / max(aspect, 0.3)))
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.primary.opacity(0.045))
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            }
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .task(id: item.id) {
            let url = item.url
            let thumb = await Task.detached(priority: .utility) {
                ThumbnailEngine.rawThumbnail(for: url, maxPixel: 320)
            }.value
            image = thumb
        }
    }
}

/// 侧栏背景：浅色纯白，深色维持深灰。
/// 「已保存到 <相对路径>」浮条：裁剪默认保存到原图同目录，
/// 原图在二级目录（`_gpt/...`）时用户只在顶层找就会以为文件丢了。
/// 这里明确写出相对路径，并给一个用户主动点击的「在访达中显示」（不自动抢前台）。
struct SavedFileToast: View {
    @ObservedObject private var ui = AppUIState.shared
    @State private var visible = false
    @State private var dismissTask: Task<Void, Never>?

    var body: some View {
        Group {
            if visible, let url = ui.lastSavedFileURL {
                content(url: url)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .onChange(of: ui.savedFileToastToken) { _, _ in
            withAnimation(.easeOut(duration: 0.16)) { visible = true }
            dismissTask?.cancel()
            dismissTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 6_000_000_000)
                guard !Task.isCancelled else { return }
                withAnimation(.easeIn(duration: 0.15)) { visible = false }
            }
        }
    }

    /// 相对路径拆成目录 / 文件名：目录用 head 截断（保住子目录名），文件名单独一行。
    private var directory: String {
        (ui.lastSavedRelativePath as NSString).deletingLastPathComponent
    }

    private var fileName: String {
        (ui.lastSavedRelativePath as NSString).lastPathComponent
    }

    private func content(url: URL) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 12))
                .foregroundStyle(Color.green)
            VStack(alignment: .leading, spacing: 1) {
                Text(directory.isEmpty ? "已保存" : "已保存到子目录")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Color.white)
                if !directory.isEmpty {
                    // 目录保留尾部（子目录名才是用户要找的线索），文件名单独一行再截断
                    Text(directory + "/")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Color.white.opacity(0.72))
                        .lineLimit(1)
                        .truncationMode(.head)
                        .help(url.deletingLastPathComponent().path)
                }
                Text(fileName)
                    .font(.system(size: 10.5))
                    .foregroundStyle(Color.white.opacity(directory.isEmpty ? 0.72 : 0.55))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(url.path)
            }
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } label: {
                Text("在访达中显示")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Color.accentColor)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(
            ZStack {
                VisualEffectBackground(material: .hudWindow, blending: .withinWindow)
                Color.black.opacity(0.8)
            }
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.28), radius: 10, y: 4)
        .frame(maxWidth: 620)
    }
}

/// 「已移到废纸篓 · 撤销」：删除图片后 6 秒内可一键找回（⌘Z 同样有效）。
struct TrashToast: View {
    @ObservedObject private var ui = AppUIState.shared
    @State private var visible = false
    @State private var dismissTask: Task<Void, Never>?

    var body: some View {
        Group {
            if visible {
                HStack(spacing: 10) {
                    Image(systemName: "trash")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.white.opacity(0.8))
                    Text(ui.lastTrashedNames)
                        .font(.system(size: 12))
                        .foregroundStyle(Color.white)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: 260, alignment: .leading)
                    Button {
                        UndoCenter.shared.undoLast()
                        hide()
                    } label: {
                        Text("撤销")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(
                    ZStack {
                        VisualEffectBackground(material: .hudWindow, blending: .withinWindow)
                        Color.black.opacity(0.8)
                    }
                    .clipShape(Capsule())
                )
                .shadow(color: .black.opacity(0.28), radius: 10, y: 4)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .onChange(of: ui.trashedToastToken) { _, _ in
            withAnimation(.easeOut(duration: 0.16)) { visible = true }
            dismissTask?.cancel()
            dismissTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 6_000_000_000)
                guard !Task.isCancelled else { return }
                hide()
            }
        }
    }

    private func hide() {
        withAnimation(.easeIn(duration: 0.15)) { visible = false }
    }
}

/// 侧栏底色：浅色纯白，深色 #212121（`calibratedWhite: 0.13`）。
///
/// 为什么不再用 `NSViewRepresentable + layer.backgroundColor = color.cgColor`：
/// 动态 `NSColor` 的 `.cgColor` 是按**赋值那一刻的 `NSAppearance.current`** 解析的。
/// App 跟随系统深色时（没有强制 `NSApp.appearance`），在 SwiftUI 的更新时机里
/// 这个 current 仍是 aqua，于是侧栏被固化成白色；之后切外观也不会重算。
/// 现在直接把动态色交给 SwiftUI：它按视图所处的 `colorScheme` 解析，切换外观会自动重绘。
enum SidebarTheme {
    /// 按 SwiftUI 的 `colorScheme` 取色，而不是按 AppKit 的 `NSAppearance.current`：
    /// 视图重绘时 SwiftUI 会把当前环境传进来，切换外观立即生效，也便于离屏断言。
    static func background(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(white: 0.13) : .white   // 深色 #212121
    }
}

/// 毛玻璃底（用于悬浮操作条）。
struct VisualEffectBackground: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .hudWindow
    var blending: NSVisualEffectView.BlendingMode = .withinWindow

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blending
        view.state = .followsWindowActiveState
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        view.material = material
        view.blendingMode = blending
    }
}


