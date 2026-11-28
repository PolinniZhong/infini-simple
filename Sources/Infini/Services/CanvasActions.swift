import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// 画布上的「操作层」：点击选中、剪贴板、导出、分享、拼图。
///
/// 这些都是 Eagle 右键菜单里最值钱的部分（`docs/eagle-review.md`），
/// 我们把它变成「不打断浏览」的一次右键：复制图片 / 复制路径 / 导出 / 分享。
@MainActor
final class CanvasController {
    static let shared = CanvasController()

    /// 由 ContentView 注入（画布内容在独立 NSHostingView 里，拿不到 EnvironmentObject）。
    weak var viewModel: LibraryViewModel?

    /// 焦点屏的选中集：分屏后所有"当前选中"动作只作用于焦点屏。
    private var selection: CanvasSelection { CanvasPanes.shared.focused.selection }

    var items: [MediaItem] { viewModel?.items ?? [] }

    /// 当前画布实际展示的条目（由 ContentView 注入）。
    /// ⇧ 区间与拼图只在这个范围内工作：筛选/候选篮/只看已选里看不见的条目不会被偷偷带进来。
    private(set) var visibleItems: [MediaItem] = []
    /// 与 visibleItems 同步的 id 集合；拼图菜单/动作直接用，避免每个 cell 都重建 3000 个 URL 的 Set。
    private(set) var visibleItemIDs: Set<URL> = []

    /// ContentView 每次画布范围变化时调用，数组与 Set 一次更新。
    func setVisibleItems(_ items: [MediaItem]) {
        visibleItems = items
        visibleItemIDs = Set(items.map(\.id))
    }

    /// 全选：只选当前画布里看得见的条目（筛选/候选篮里不会把画面外的也选上）。
    func selectAllVisible(in pane: CanvasPane? = nil) {
        let target = pane ?? CanvasPanes.shared.focused
        CanvasPanes.shared.focus(target)
        // 全选只作用于这一屏实际展示的条目（分屏后两侧目录不同）
        let scope = target.items.isEmpty ? items : target.items
        guard !scope.isEmpty else { return }
        target.selection.selectAll(scope)
    }

    // MARK: - 点击

    /// 单击 = 只选择；双击才预览（`openPreview: true`）。
    /// 单击/⌘点击/⇧点击。
    /// `pane` 由单元格传入：先把它变成焦点屏，选中写进**那一屏**的选中集；
    /// ⇧ 区间的作用域也用它自己的可见条目（分屏后两屏范围不同）。
    func handleClick(_ item: MediaItem, modifiers: NSEvent.ModifierFlags,
                     openPreview: Bool = false, in pane: CanvasPane? = nil) {
        let target = pane ?? CanvasPanes.shared.focused
        CanvasPanes.shared.focus(target)
        let selection = target.selection
        if modifiers.contains(.command) {
            selection.toggle(item.id)
        } else if modifiers.contains(.shift) {
            let scope = target.items.isEmpty ? items : target.items
            selection.extend(to: item.id, within: scope)
        } else {
            selection.selectOnly(item.id)
        }
        if openPreview { self.openPreview(item) }
    }

    func openPreview(_ item: MediaItem, in pane: CanvasPane? = nil) {
        let target = pane ?? CanvasPanes.shared.focused
        CanvasPanes.shared.focus(target)
        // 打开预览时把选中收敛到这一张，避免「左栏高亮」和「大图」不一致
        target.selection.selectOnly(item.id)
        viewModel?.selectedItem = item
    }

    /// 隐藏 / 取消隐藏一组图片：
    /// 隐藏时同时把它们从选中集移除，并关掉基于它的预览，避免「选中/预览还挂在一张看不见的图上」。
    /// 收藏 / 取消收藏（右键与操作条共用），带一步撤销。
    func setFavorite(_ on: Bool, for items: [MediaItem], in pane: CanvasPane? = nil) {
        _ = pane
        guard !items.isEmpty else { return }
        let urls = items.map(\.url)
        let previous = urls.map { RatingStore.shared.rating(for: $0) }
        RatingStore.shared.set(on ? 1 : 0, for: urls)
        UndoCenter.shared.push(.init(label: on ? "收藏" : "取消收藏") {
            for (url, value) in zip(urls, previous) {
                RatingStore.shared.set(value, for: [url])
            }
        })
    }

    func setHidden(_ hidden: Bool, for items: [MediaItem], in pane: CanvasPane? = nil) {
        guard !items.isEmpty else { return }
        let pane = pane ?? CanvasPanes.shared.focused
        HiddenStore.shared.setHidden(hidden, urls: items.map(\.url))
        guard hidden else { return }
        // 记一笔，供「撤销」提示与 ⌘Z 使用
        AppUIState.shared.recordHidden(items)
        let urls = items.map(\.url)
        UndoCenter.shared.push(.init(label: "隐藏") {
            HiddenStore.shared.setHidden(false, urls: urls)
        })
        for item in items {
            pane.selection.remove(item.id)
            if viewModel?.selectedItem?.id == item.id {
                viewModel?.selectedItem = nil
            }
        }
    }

    /// 与某条目指纹相同的其他文件（角标 ×N 的同一套口径）。
    func duplicates(of item: MediaItem) -> [MediaItem] {
        viewModel?.duplicates(of: item) ?? []
    }

    /// 「显示重复的另一份」：把整组重复一起选中并切到「只看已选」，
    /// 让两份（或多份）并排出现，而不是盲目滚到看不见的另一处。
    /// 这样文件名、路径、画面都能当场对照；Esc 退出临时视图。
    func showDuplicates(of item: MediaItem) {
        let group = [item] + duplicates(of: item)
        guard group.count > 1 else { return }
        let ids = Set(group.map(\.id))
        // 按画布顺序选中（导出 / 拼图 / ⇧ 区间都依赖这个顺序）
        let ordered = items.filter { ids.contains($0.id) }.map(\.id)
        selection.set(ordered)
        AppUIState.shared.onlySelectedToken &+= 1
    }

    /// 空格预览的目标：优先「最后点击的那张」，没有锚点才退回选中集第一张。
    var previewTarget: MediaItem? {
        let targets = selectionItems()
        if let anchor = selection.anchorItemID,
           let match = targets.first(where: { $0.id == anchor }) {
            return match
        }
        return targets.first
    }

    /// 当前选中项（按选中顺序）。右键当项未选中时会先选中它。
    func selectionItems(ensuring item: MediaItem? = nil, in pane: CanvasPane? = nil) -> [MediaItem] {
        let target = pane ?? CanvasPanes.shared.focused
        if let item { target.selection.ensureSelected(item.id) }
        let byID = viewModel?.itemsByID ?? [:]
        return target.selection.orderedIDs.compactMap { byID[$0] }
    }

    /// 拼图真正要用的条目：只取「当前画布里看得见 + 当前选中 + 图片」。
    /// 这样在候选篮/筛选/只看已选里选中 6 张时，不会把范围外仍留在选中集里的 3 张也拼进去。
    func collageItems(_ items: [MediaItem]) -> [MediaItem] {
        let scoped = visibleItemIDs.isEmpty ? items : items.filter { visibleItemIDs.contains($0.id) }
        return scoped.filter { $0.kind == .image }
    }

    // MARK: - 删除（移到废纸篓）

    /// 删除（移到废纸篓，可恢复），并从当前 tab 移除；可指定删除后的下一张预览。
    ///
    /// 先试系统废纸篓（`FileManager.trashItem`）。本机实测在没有「完全磁盘访问」时，
    /// 系统会拒绝写入 `~/.Trash`（"You do not have permission to move the file to the trash"，
    /// `NSWorkspace.recycle` 与 `trashItem` 都一样）。这时退到 **App 自己的回收站**：
    /// `~/Library/Application Support/Infini/Trash/<uuid>/<文件名>`，
    /// 同样支持一步撤销，启动时清理 30 天前的残留。
    func trash(_ items: [MediaItem], nextSelection: MediaItem? = nil) {
        guard !items.isEmpty else { return }
        let urls = items.map(\.url)
        Self.trashLog("call urls=\(urls.map(\.lastPathComponent))")
        Task { @MainActor in
            let outcomes = await Task.detached(priority: .userInitiated) {
                urls.map { Self.moveToTrash($0) }
            }.value
            let moved = outcomes.filter { $0.trashed != $0.original }
            Self.trashLog("moved=\(moved.count)/\(outcomes.count) system=\(moved.filter(\.systemTrash).count)")
            guard !moved.isEmpty else {
                self.viewModel?.errorMessage = "删除失败：没有权限移动这些文件。"
                return
            }
            self.viewModel?.handleDeletedFiles(urls)
            for item in items { CanvasSelection.shared.remove(item.id) }
            if let ids = self.viewModel?.items.map(\.id) {
                TrayStore.shared.prune(valid: Set(ids))
            }
            AppUIState.shared.recordTrash(moved.map { $0.original.lastPathComponent },
                                          systemTrash: moved.allSatisfy(\.systemTrash))
            UndoCenter.shared.push(.init(label: "删除图片") { [weak self] in
                for outcome in moved {
                    guard !FileManager.default.fileExists(atPath: outcome.original.path) else { continue }
                    try? FileManager.default.createDirectory(at: outcome.original.deletingLastPathComponent(),
                                                             withIntermediateDirectories: true)
                    try? FileManager.default.moveItem(at: outcome.trashed, to: outcome.original)
                }
                self?.viewModel?.reload()
            })
            if let nextSelection, nextSelection.id != items.first?.id {
                self.viewModel?.selectedItem = nextSelection
            } else {
                self.viewModel?.selectedItem = nil
            }
        }
    }

    /// 一次删除的落地结果。
    struct TrashOutcome: Sendable {
        let original: URL
        let trashed: URL
        /// true = 系统废纸篓；false = App 回收站（系统未授权时）
        let systemTrash: Bool
    }

    /// 单个文件：先系统废纸篓，失败退到 App 回收站。
    nonisolated static func moveToTrash(_ url: URL) -> TrashOutcome {
        var resulting: NSURL?
        do {
            try FileManager.default.trashItem(at: url, resultingItemURL: &resulting)
            return TrashOutcome(original: url,
                                trashed: (resulting as URL?) ?? url,
                                systemTrash: true)
        } catch {
            trashLog("trashItem failed: \(error.localizedDescription)")
            let dir = appTrashDirectory().appendingPathComponent(UUID().uuidString, isDirectory: true)
            let dest = dir.appendingPathComponent(url.lastPathComponent)
            do {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                try FileManager.default.moveItem(at: url, to: dest)
                return TrashOutcome(original: url, trashed: dest, systemTrash: false)
            } catch {
                trashLog("appTrash move failed: \(error.localizedDescription) → \(dest.path)")
                return TrashOutcome(original: url, trashed: url, systemTrash: false)
            }
        }
    }

    /// App 自带回收站目录。
    /// `INFINI_TRASH_DIR` 仅供自动化测试覆盖（沙箱环境写不了 `~/Library`）。
    nonisolated static func appTrashDirectory() -> URL {
        if let override = ProcessInfo.processInfo.environment["INFINI_TRASH_DIR"] {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return base.appendingPathComponent("Infini/Trash", isDirectory: true)
    }

    /// 清理 App 回收站里超过 30 天的残留（启动时调用）。
    nonisolated static func purgeAppTrash(olderThan days: Int = 30) {
        let fm = FileManager.default
        let cutoff = Date().addingTimeInterval(-Double(days) * 86_400)
        guard let entries = try? fm.contentsOfDirectory(at: appTrashDirectory(),
                                                        includingPropertiesForKeys: [.contentModificationDateKey])
        else { return }
        for entry in entries {
            let date = (try? entry.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate ?? .distantPast
            if date < cutoff { try? fm.removeItem(at: entry) }
        }
    }

    /// 取证日志：INFINI_TRASH_LOG=<path> 时把删除流程的关键节点追加写入该文件。
    nonisolated static func trashLog(_ message: String) {
        guard let path = ProcessInfo.processInfo.environment["INFINI_TRASH_LOG"] else { return }
        let line = "\(Date().timeIntervalSince1970) \(message)\n"
        if let handle = FileHandle(forWritingAtPath: path) {
            handle.seekToEndOfFile()
            handle.write(Data(line.utf8))
            try? handle.close()
        } else {
            try? line.write(toFile: path, atomically: true, encoding: .utf8)
        }
    }

    // MARK: - 剪贴板    // MARK: - 剪贴板

    /// 复制图片：同时放 TIFF 与文件 URL。
    /// - 聊天工具（微信/飞书）多半取 TIFF，粘贴出来是图片；
    /// - 文本编辑器/终端取 fileURL，得到文件引用。
    static func copyImages(_ items: [MediaItem]) {
        guard !items.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()

        if items.count == 1 {
            let item = NSPasteboardItem()
            if let image = NSImage(contentsOf: items[0].url),
               let tiff = image.tiffRepresentation {
                item.setData(tiff, forType: .tiff)
            }
            item.setString(items[0].url.absoluteString, forType: .fileURL)
            pasteboard.writeObjects([item])
        } else {
            pasteboard.writeObjects(items.map { $0.url as NSURL })
        }
    }

    static func copyPaths(_ items: [MediaItem]) {
        guard !items.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(items.map(\.url.path).joined(separator: "\n"), forType: .string)
    }

    static func copyNames(_ items: [MediaItem]) {
        guard !items.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(items.map { $0.url.lastPathComponent }.joined(separator: "\n"), forType: .string)
    }

    static func reveal(_ items: [MediaItem]) {
        NSWorkspace.shared.activateFileViewerSelecting(items.map(\.url))
    }

    // MARK: - 导出

    /// 选一个目标文件夹，把选中文件复制过去；重名自动加 -1、-2。
    static func export(_ items: [MediaItem]) {
        guard !items.isEmpty else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "导出到此处"
        panel.message = "选择导出目标文件夹（\(items.count) 个文件）"

        guard panel.runModal() == .OK, let directory = panel.url else { return }

        var failures: [String] = []
        for item in items {
            let destination = uniqueDestination(for: item.url.lastPathComponent, in: directory)
            do {
                try FileManager.default.copyItem(at: item.url, to: destination)
            } catch {
                failures.append(item.url.lastPathComponent)
            }
        }
        if !failures.isEmpty {
            let alert = NSAlert()
            alert.messageText = "有 \(failures.count) 个文件导出失败"
            alert.informativeText = failures.prefix(5).joined(separator: "\n")
            alert.runModal()
        } else {
            NSWorkspace.shared.activateFileViewerSelecting([directory])
        }
    }

    private static func uniqueDestination(for filename: String, in directory: URL) -> URL {
        let base = (filename as NSString).deletingPathExtension
        let ext = (filename as NSString).pathExtension
        var candidate = directory.appendingPathComponent(filename)
        var index = 1
        while FileManager.default.fileExists(atPath: candidate.path) {
            let name = ext.isEmpty ? "\(base)-\(index)" : "\(base)-\(index).\(ext)"
            candidate = directory.appendingPathComponent(name)
            index += 1
        }
        return candidate
    }

    // MARK: - 分享

    static func share(_ items: [MediaItem]) {
        guard !items.isEmpty,
              let window = NSApp.keyWindow,
              let contentView = window.contentView else { return }

        let screenPoint = NSEvent.mouseLocation
        let windowPoint = window.convertPoint(fromScreen: screenPoint)
        let viewPoint = contentView.convert(windowPoint, from: nil)
        let anchor = NSRect(x: viewPoint.x, y: viewPoint.y, width: 1, height: 1)

        let picker = NSSharingServicePicker(items: items.map(\.url))
        picker.show(relativeTo: anchor, of: contentView, preferredEdge: .minY)
    }

    // MARK: - 拼图

    /// 复制拼图到剪贴板（白底单行，保留给贴进聊天窗口的用法）。
    static func copyCollage(_ items: [MediaItem]) {
        let targets = CanvasController.shared.collageItems(items)
        guard targets.count >= 2 else { return }
        let urls = targets.prefix(CollageComposer.maxImages).map(\.url)
        Task.detached(priority: .userInitiated) {
            guard let image = CollageComposer.makeRow(urls: urls) else { return }
            let nsImage = NSImage(cgImage: image,
                                  size: NSSize(width: CGFloat(image.width),
                                               height: CGFloat(image.height)))
            let tiff = nsImage.tiffRepresentation
            let png = CollageComposer.pngData(image)
            await MainActor.run {
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()
                let item = NSPasteboardItem()
                if let tiff {
                    item.setData(tiff, forType: .tiff)
                }
                if let png {
                    item.setData(png, forType: .png)
                }
                pasteboard.writeObjects([item])
            }
        }
    }

    /// 导出拼图到本地：白底单行、按当前选中顺序；保存面板选位置，JPEG/PNG 落盘后在访达里显示。
    static func exportCollage(_ items: [MediaItem]) {
        let targets = CanvasController.shared.collageItems(items)
        guard targets.count >= 2 else { return }
        let urls = targets.prefix(CollageComposer.maxImages).map(\.url)

        let panel = NSSavePanel()
        panel.title = "导出拼图"
        panel.prompt = "导出"
        panel.message = "白底单行 · 按当前选中顺序 · \(urls.count) 张 · JPEG / PNG"
        panel.nameFieldStringValue = collageFileName(count: urls.count)
        panel.allowedContentTypes = [.jpeg, .png]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        guard panel.runModal() == .OK, let destination = panel.url else { return }

        Task.detached(priority: .userInitiated) {
            let failure: String?
            if let image = CollageComposer.makeRow(urls: urls) {
                do {
                    try CollageComposer.write(image, to: destination)
                    failure = nil
                } catch {
                    failure = error.localizedDescription
                }
            } else {
                failure = "没有可用的图片"
            }
            await MainActor.run {
                if let failure {
                    let alert = NSAlert()
                    alert.messageText = "拼图导出失败"
                    alert.informativeText = failure
                    alert.runModal()
                } else {
                    NSWorkspace.shared.activateFileViewerSelecting([destination])
                }
            }
        }
    }

    private static func collageFileName(count: Int) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return "拼图-\(count)张-\(formatter.string(from: Date())).jpg"
    }
}

extension NSImage {
    /// PNG 数据（拼图进剪贴板时用）。
    var pngData: Data? {
        guard let tiff = tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }
}
