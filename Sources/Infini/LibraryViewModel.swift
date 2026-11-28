import SwiftUI
import Combine

/// 画布视图模型：持有多个「文件夹标签」、各自的图片条目与选中项。
///
/// 多标签的意义：AI 出图常分散在多个目录（不同批次 / 不同模型），
/// 以前一次只能看一个文件夹；现在一次选多个文件夹 → 左侧标签切换，不必反复换目录。
@MainActor
final class LibraryViewModel: ObservableObject {

    struct Tab: Identifiable, Equatable {
        let id: URL
        var items: [MediaItem] = []
        var isLoading = false
        /// 自定义显示名（临时集合用时间命名，否则用文件夹名）
        var displayName: String?
        /// 临时集合：关闭标签时要连同缓存目录一起删掉
        var isTemporary = false

        var name: String { displayName ?? id.lastPathComponent }
    }

    @Published private(set) var tabs: [Tab] = []
    @Published private(set) var activeTabID: URL?
    @Published var errorMessage: String?
    @Published var selectedItem: MediaItem?
    /// 评分筛选：0 = 全部，1–5 = 只看 ≥N 星。
    @Published var minRating: Int = 0
    /// 搜索关键字（按文件名匹配）
    @Published var searchQuery: String = ""
    /// 类型筛选：全部 / 只看图片 / 只看文档。预览的 ←→、左栏「同组」也走同一份过滤结果。
    @Published var kindFilter: MediaKindFilter = .all
    /// 标签分面：选中的 tag（nil = 不限）。来自 front matter。
    @Published var activeTag: String?
    /// 画布/预览的聚合方式（由 ContentView 同步）
    @Published var grouping: CanvasGrouping = .hour
    @Published var folderGrouping: FolderGrouping = .full
    /// 是否显示被隐藏的图片（由 ContentView 同步）
    @Published var showHidden = false

    private var watchers: [URL: FolderWatcher] = [:]
    private var cancellables = Set<AnyCancellable>()

    init() {
        // 启动时清掉 24 小时前的临时集合缓存（异常退出会留下）
        Self.purgeStaleTemp()
        CanvasController.purgeAppTrash()
        // 便于自动化验收：CV_SEARCH=关键字 启动时直接带上搜索词
        if let q = ProcessInfo.processInfo.environment["CV_SEARCH"] { searchQuery = q }
        // 隐藏状态变化时也要让画布重算 displayItems（它不是 @Published 在 VM 里）
        HiddenStore.shared.objectWillChange
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)
    }

    /// 清理过期的临时集合目录。
    private static func purgeStaleTemp() {
        let fm = FileManager.default
        guard let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Infini/Temp", isDirectory: true),
              let dirs = try? fm.contentsOfDirectory(at: base, includingPropertiesForKeys: [.contentModificationDateKey])
        else { return }
        let cutoff = Date().addingTimeInterval(-24 * 3600)
        for dir in dirs {
            let date = (try? dir.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            if date < cutoff { try? fm.removeItem(at: dir) }
        }
    }

    // MARK: - 派生状态

    var activeTab: Tab? { tabs.first { $0.id == activeTabID } }
    var items: [MediaItem] { activeTab?.items ?? [] }
    var folder: URL? { activeTab?.id }
    var isLoading: Bool { activeTab?.isLoading ?? false }

    /// 经过评分筛选后的条目（画布与预览都用它，避免「看得见却切到隐藏图」）。
    private var displayCache: (key: String, value: [MediaItem])?
    private var secondaryDisplayCache: (key: String, value: [MediaItem])?

    var displayItems: [MediaItem] { displayItems(for: nil) }

    /// 某一屏实际展示的条目：`tabID` 为 nil 时跟随当前标签；否则取指定文件夹标签的条目。
    func displayItems(for tabID: URL?) -> [MediaItem] {
        let ratings = RatingStore.shared
        let hidden = HiddenStore.shared
        let isActive = tabID == nil || tabID == activeTabID
        let source: [MediaItem]
        if isActive {
            source = items
        } else {
            source = tabs.first { $0.id == tabID }?.items ?? []
        }

        let key = "\(tabID?.path ?? "active")|\(source.signature)|\(searchQuery)|\(minRating)|\(showHidden)|\(hidden.revision)|\(ratings.revision)|\(kindFilter.rawValue)|\(activeTag ?? "")"
        if isActive {
            if let cached = displayCache, cached.key == key { return cached.value }
        } else if let cached = secondaryDisplayCache, cached.key == key {
            return cached.value
        }

        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered = source.filter { item in
            guard kindFilter.matches(item.kind) else { return false }
            if let activeTag, !item.tags.contains(activeTag) { return false }
            if !showHidden && hidden.isHidden(item.url) { return false }
            if minRating > 0 && ratings.rating(for: item.url) < minRating { return false }
            if !query.isEmpty {
                let haystack = [item.url.lastPathComponent, item.relativeFolder]
                    + item.tags.map { "#" + $0 }
                guard haystack.contains(where: {
                    $0.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
                }) else { return false }
            }
            return true
        }
        let sorted = filtered.sorted { a, b in
            if a.creationDate == b.creationDate {
                return a.url.lastPathComponent > b.url.lastPathComponent
            }
            return a.creationDate > b.creationDate
        }
        if isActive {
            displayCache = (key, sorted)
        } else {
            secondaryDisplayCache = (key, sorted)
        }
        return sorted
    }

    /// 当前文件里出现过的 tag 与计数（按次数降序）。
    var availableTags: [(tag: String, count: Int)] {
        var counts: [String: Int] = [:]
        for item in items {
            for tag in item.tags { counts[tag, default: 0] += 1 }
        }
        return counts
            .sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
            .map { (tag: $0.key, count: $0.value) }
    }

    /// 按 id 查条目：多选时每个卡片的右键菜单都会要「当前选中的条目」，
    /// 每次都 `items.map` 会变成 O(单元格 × 全库)；这里按 items.signature 缓存。
    private var byIDCache: (key: Int, value: [URL: MediaItem])?
    var itemsByID: [URL: MediaItem] {
        let key = items.signature
        if let cached = byIDCache, cached.key == key { return cached.value }
        let value = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
        byIDCache = (key, value)
        return value
    }

    /// 疑似重复：指纹相同的条目数（包含自己）。只用来在卡片上提示，不做合并。
    private var duplicateCache: (key: Int, value: [URL: Int])?
    var duplicateCounts: [URL: Int] {
        let key = items.signature
        if let cached = duplicateCache, cached.key == key { return cached.value }
        var counts: [String: Int] = [:]
        for item in items {
            guard let fingerprint = item.fingerprint else { continue }
            counts[fingerprint, default: 0] += 1
        }
        var result: [URL: Int] = [:]
        for item in items {
            guard let fingerprint = item.fingerprint, let count = counts[fingerprint], count > 1 else { continue }
            result[item.id] = count
        }
        duplicateCache = (key, result)
        return result
    }

    /// 与给定条目指纹相同的**其他**条目（不含自己）。右键「显示重复的另一份」用。
    /// 注意这里走 `items` 而不是 `displayItems`：副本可能被搜索/评分/隐藏筛掉，
    /// 角标的计数口径要与这里一致，否则会出现「标了 ×2 却找不到」。
    func duplicates(of item: MediaItem) -> [MediaItem] {
        guard let fingerprint = item.fingerprint else { return [] }
        return items.filter { $0.id != item.id && $0.fingerprint == fingerprint }
    }

    // MARK: - 打开 / 切换 / 关闭

    /// 打开一个文件夹（已存在则直接切过去）。
    func openFolder(_ url: URL) {
        openFolders([url])
    }

    /// 一次添加多个文件夹：已有的复用，新的追加并扫描，最后激活最后一个。
    func openFolders(_ urls: [URL]) {
        let normalized = urls.map { $0.standardizedFileURL.resolvingSymlinksInPath() }
        for url in normalized where !tabs.contains(where: { $0.id == url }) {
            tabs.append(Tab(id: url))
            watch(url)
            scan(tabID: url)
        }
        if let last = normalized.last {
            selectTab(last)
        }
    }

    /// 拖入若干文件：复制到临时缓存目录，建一个「时:分:秒」命名的临时标签。
    /// 1.2 秒内连续拖入（Finder/Dock 常把一个拖动拆成多次 open 事件）会**并入同一个集合**，
    /// 而不是每批文件建一个标签 —— 用户要的是「一次拖入 = 一个列表」。
    private var recentTempCollection: (id: URL, at: Date)?

    @discardableResult
    func openTemporaryCollection(_ files: [URL]) -> URL? {
        // 去重 + 只收图片/文档：一次拖入多个文件时，重复事件不会再出现重复条目
        var seen = Set<String>()
        let files = files.filter { url in
            guard FolderScanner.isMediaFile(url) else { return false }
            return seen.insert(url.standardizedFileURL.path).inserted
        }
        guard !files.isEmpty else { return nil }

        let fm = FileManager.default

        // 1) 刚拖过、且临时集合还在 → 追加进同一个集合
        if let recent = recentTempCollection,
           Date().timeIntervalSince(recent.at) < 1.2,
           let index = tabs.firstIndex(where: { $0.id == recent.id }) {
            let copied = copy(files, into: recent.id)
            appendItems(copied, to: index)
            tabs[index].isTemporary = true
            recentTempCollection = (recent.id, Date())
            selectTab(recent.id)
            return recent.id
        }

        // 2) 新建一个临时集合
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "zh_CN")
        stamp.dateFormat = "HH:mm:ss"
        let name = stamp.string(from: Date())

        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("Infini/Temp", isDirectory: true)
        let dir = base.appendingPathComponent(UUID().uuidString, isDirectory: true)
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        } catch {
            errorMessage = "创建临时集合失败：\(error.localizedDescription)"
            return nil
        }

        let copied = copy(files, into: dir)
        guard !copied.isEmpty else {
            try? fm.removeItem(at: dir)
            return nil
        }

        openFolders([dir])
        if let index = tabs.firstIndex(where: { $0.id == dir }) {
            tabs[index].displayName = name
            tabs[index].isTemporary = true
        }
        recentTempCollection = (dir, Date())
        return dir
    }

    /// 文件相对 tab 根目录的路径（用于「已保存到 …」提示）。
    /// 抽成静态函数：路径拼错会直接把用户引到错误目录，值得单独断言。
    nonisolated static func relativePath(of url: URL, in root: URL) -> String {
        let rootPath = root.standardizedFileURL.path
        let path = url.standardizedFileURL.path
        guard path.hasPrefix(rootPath + "/") else { return url.lastPathComponent }
        return String(path.dropFirst(rootPath.count + 1))
    }

    /// 把文件复制进临时集合目录；重名时覆盖，返回落地后的 URL。
    private func copy(_ files: [URL], into dir: URL) -> [URL] {
        let fm = FileManager.default
        var copied: [URL] = []
        for file in files {
            let dest = dir.appendingPathComponent(file.lastPathComponent)
            if fm.fileExists(atPath: dest.path) { try? fm.removeItem(at: dest) }
            do {
                try fm.copyItem(at: file, to: dest)
                copied.append(dest)
            } catch {
                errorMessage = "复制文件失败：\(file.lastPathComponent)"
            }
        }
        return copied
    }

    /// 追加条目到指定标签（不重扫整个目录）。
    private func appendItems(_ urls: [URL], to index: Int) {
        guard !urls.isEmpty, tabs.indices.contains(index) else { return }
        let root = tabs[index].id
        var items = tabs[index].items
        for url in urls where !items.contains(where: { $0.url == url }) {
            if let item = FolderScanner.readItem(url: url, root: root) { items.append(item) }
        }
        items.sort { a, b in
            if a.creationDate == b.creationDate {
                return a.url.lastPathComponent < b.url.lastPathComponent
            }
            return a.creationDate < b.creationDate
        }
        tabs[index].items = items
    }

    /// 临时集合的缓存目录（关闭标签时删除）
    func isTemporaryTab(_ url: URL) -> Bool {
        tabs.first { $0.id == url }?.isTemporary ?? false
    }

    func selectTab(_ url: URL) {
        guard tabs.contains(where: { $0.id == url }) else { return }
        activeTabID = url
        selectedItem = nil
        CanvasSelection.shared.clear()
    }

    func closeTab(_ url: URL) {
        guard let index = tabs.firstIndex(where: { $0.id == url }) else { return }
        watchers[url]?.stop()
        watchers[url] = nil
        tabs.remove(at: index)

        if activeTabID == url {
            let next = tabs.indices.contains(index) ? tabs[index].id : tabs.last?.id
            activeTabID = next
            selectedItem = nil
            CanvasSelection.shared.clear()
        }
    }

    // MARK: - 扫描

    private func scan(tabID: URL) {
        guard let index = tabs.firstIndex(where: { $0.id == tabID }) else { return }
        tabs[index].isLoading = true

        let scanned = Task.detached(priority: .userInitiated) {
            FolderScanner.scan(folder: tabID)
        }

        Task { @MainActor in
            guard let index = self.tabs.firstIndex(where: { $0.id == tabID }) else { return }
            self.tabs[index].items = await scanned.value
            self.tabs[index].isLoading = false
        }
    }

    /// 文件被移到废纸篓后：从所有 tab 的条目里移除，并收起指向它的预览。
    func handleDeletedFiles(_ urls: [URL]) {
        let set = Set(urls.map { $0.standardizedFileURL })
        for index in tabs.indices {
            tabs[index].items.removeAll { set.contains($0.url.standardizedFileURL) }
        }
        if let selected = selectedItem, set.contains(selected.url.standardizedFileURL) {
            selectedItem = nil
        }
    }

    /// 重新扫描当前标签。
    func reload() {
        guard let id = activeTabID else { return }
        scan(tabID: id)
    }

    /// 批量重扫（分屏时左右两个文件夹都刷）。
    func reload(tabIDs: Set<URL>) {
        for id in tabIDs where tabs.contains(where: { $0.id == id }) {
            scan(tabID: id)
        }
    }

    /// 是否正在扫描（刷新按钮的 loading 反馈）。
    var isReloading: Bool { tabs.contains { $0.isLoading } }

    /// 裁剪保存后：把新文件插入当前 tab（FolderWatcher 可能还没到），选中它，再后台重扫。
    func selectSavedFile(_ url: URL) {
        guard let id = activeTabID,
              let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        let normalized = url.standardizedFileURL
        // 保存位置提示：裁剪默认落在**原图同目录**，原图在二级目录时用户容易在顶层找不到
        AppUIState.shared.noteSavedFile(normalized,
                                        relativePath: Self.relativePath(of: normalized, in: id))

        if let item = tabs[index].items.first(where: { $0.url == normalized }) {
            selectedItem = item
            CanvasSelection.shared.selectOnly(item.id)
            return
        }
        guard let item = FolderScanner.readItem(url: normalized, root: id) else {
            reload()
            return
        }
        tabs[index].items.append(item)
        tabs[index].items.sort { a, b in
            if a.creationDate == b.creationDate {
                return a.url.lastPathComponent < b.url.lastPathComponent
            }
            return a.creationDate < b.creationDate
        }
        selectedItem = item
        CanvasSelection.shared.selectOnly(item.id)
        reload()
    }

    // MARK: - 实时监听

    private func watch(_ url: URL) {
        let watcher = FolderWatcher()
        watcher.onChange = { [weak self] paths in
            Task { @MainActor in
                self?.handleChange(tabID: url, paths: paths)
            }
        }
        watcher.start(watching: url)
        watchers[url] = watcher
    }

    /// 增量更新：按事件路径集合增删改条目，保持「创建时间 → 文件名」排序。
    func handleChange(tabID: URL, paths: Set<String>) {
        guard !paths.isEmpty,
              let index = tabs.firstIndex(where: { $0.id == tabID }) else { return }

        var newItems = tabs[index].items
        var added: [MediaItem] = []

        for path in paths {
            let url = URL(fileURLWithPath: path)
            guard FolderScanner.isMediaFile(url) else { continue }

            if FileManager.default.fileExists(atPath: path) {
                guard !newItems.contains(where: { $0.url == url }) else { continue }
                if let item = FolderScanner.readItem(url: url, root: tabID) {
                    added.append(item)
                }
            } else {
                newItems.removeAll { $0.url == url }
            }
        }

        if added.isEmpty {
            tabs[index].items = newItems
            return
        }
        newItems.append(contentsOf: added)
        newItems.sort { a, b in
            if a.creationDate == b.creationDate {
                return a.url.lastPathComponent < b.url.lastPathComponent
            }
            return a.creationDate < b.creationDate
        }
        tabs[index].items = newItems
    }

    // MARK: - 预览内切图

    /// 文档阅读态的左栏：当前筛选结果里的全部 Markdown。
    /// 这里**按文件名排序**（不是画布的新 → 旧）：读文档时人是「按名字找这一篇」，
    /// CAND-01…05 这类同系列也应该挨在一起；← → 也走这个顺序，所见即所切。
    /// 预览的范围：由 ContentView 写入「焦点屏当前可见的条目」。
    /// 分屏后左右两侧是不同的二级目录，预览的 ←/→ 不该跨到另一屏去。
    var previewScopeIDs: Set<URL>?

    /// 应用了预览范围的基础列表（未设置时就是 displayItems）。
    private var scopedDisplayItems: [MediaItem] {
        guard let ids = previewScopeIDs else { return displayItems }
        return displayItems.filter { ids.contains($0.id) }
    }

    var documentItems: [MediaItem] {
        scopedDisplayItems
            .filter { $0.kind == .markdown }
            .sorted {
                $0.url.lastPathComponent.localizedStandardCompare($1.url.lastPathComponent) == .orderedAscending
            }
    }

    /// 预览里的「上一篇 / 下一张」只在同类型之间走：
    /// 图片预览里按 → 不会突然跳进一篇文档、把构图从「看图」换成「阅读」。
    private var previewSiblings: [MediaItem] {
        guard let selected = selectedItem else { return [] }
        if selected.kind == .markdown { return documentItems }
        return scopedDisplayItems.filter { $0.kind == .image }
    }

    func selectPrevious() {
        let list = previewSiblings
        guard let selected = selectedItem,
              let index = list.firstIndex(of: selected),
              index > 0 else { return }
        selectedItem = list[index - 1]
    }

    func selectNext() {
        let list = previewSiblings
        guard let selected = selectedItem,
              let index = list.firstIndex(of: selected),
              index < list.count - 1 else { return }
        selectedItem = list[index + 1]
    }

    // MARK: - 预览左侧「同一时间段」列表

    /// 与给定条目同一小时段的全部条目（按原有时间顺序）。
    func sameHourGroup(as item: MediaItem) -> [MediaItem] {
        if grouping == .all {
            return displayItems
        }
        let formatter = grouping == .hour ? Self.hourKeyFormatter : Self.dayKeyFormatter
        let timeKey = formatter.string(from: item.creationDate)
        let folder = folderGrouping.folder(of: item)
        return displayItems.filter {
            folderGrouping.folder(of: $0) == folder
                && formatter.string(from: $0.creationDate) == timeKey
        }
    }

    /// 预览左栏标题：来源文件夹 + 时刻（与画布分组标题同一口径）。
    func groupLabel(for item: MediaItem) -> String {
        if grouping == .all {
            return "全部"
        }
        let time = hourTimeLabel(for: item)
        let folder = folderGrouping.folder(of: item)
        return folder.isEmpty ? time : GroupedCanvasView.folderDisplayName(folder) + " · " + time
    }

    /// 小时段的时刻标签（预览左侧列表用，窄栏里不会被截断）：如「18:00」。
    func hourTimeLabel(for item: MediaItem) -> String {
        if grouping == .day {
            let key = Self.dayKeyFormatter.string(from: item.creationDate)
            guard let date = Self.dayKeyFormatter.date(from: key) else { return key }
            return Self.dayLabelFormatter.string(from: date)
        }
        let key = Self.hourKeyFormatter.string(from: item.creationDate)
        guard let date = Self.hourKeyFormatter.date(from: key) else { return key }
        return Self.hourTimeFormatter.string(from: date)
    }

    private static let hourKeyFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy-MM-dd HH"
        return f
    }()

    private static let dayKeyFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private static let dayLabelFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M月d日"
        return f
    }()

    private static let hourTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "HH:mm"
        return f
    }()
}
