import SwiftUI
import AppKit

@main
struct InfiniApp: App {
    @NSApplicationDelegateAdaptor(InfiniAppDelegate.self) private var appDelegate
    @StateObject private var vm = LibraryViewModel()

    init() {
        // 旧名数据迁移必须在任何 store 初始化之前
        Migration.runIfNeeded()
        // swift run / 裸二进制场景下将进程以前台 App 呈现，确保窗口可见。
        // 但**自动化运行一律不 activate**：抢前台焦点会打断用户正在做的事。
        NSApplication.shared.setActivationPolicy(.regular)
        if !Self.isAutomationRun {
            NSApplication.shared.activate(ignoringOtherApps: true)
        }
        // 自动化取证：INFINI_FORCE_DARK=1 强制深色，用来验阅读页的对比度
        let env = ProcessInfo.processInfo.environment
        if env["INFINI_FORCE_DARK"] == "1" {
            NSApplication.shared.appearance = NSAppearance(named: .darkAqua)
        } else if let appearance = env["INFINI_APPEARANCE"] {
            NSApplication.shared.appearance = NSAppearance(named: appearance == "dark" ? .darkAqua : .aqua)
        }
    }

    /// 是否由自动化钩子启动（任一 INFINI_* / CV_* 变量存在即视为自动化）。
    /// 自动化运行时：不激活 App、不把窗口提到前台，避免抢用户光标与键盘焦点。
    static var isAutomationRun: Bool {
        ProcessInfo.processInfo.environment.keys.contains { key in
            key.hasPrefix("INFINI_") || key.hasPrefix("CV_")
        }
    }

    /// 启动时要打开的文件夹：
    /// - 环境变量 `CANVASVIEWER_FOLDER`（多个用 `:` 分隔，便于自动化验收与快捷脚本）
    /// - 命令行目录参数：`open -a Infini --args /a /b`
    private var launchFolders: [URL] {
        var result: [URL] = []
        func append(_ path: String) {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory),
                  isDirectory.boolValue else { return }
            let url = URL(fileURLWithPath: path)
            if !result.contains(url) { result.append(url) }
        }
        if let env = ProcessInfo.processInfo.environment["CANVASVIEWER_FOLDER"] {
            for part in env.split(separator: ":") { append(String(part)) }
        }
        for argument in CommandLine.arguments.dropFirst() { append(argument) }
        return result
    }

    var body: some Scene {
        Window("Infini", id: "main") {
            ContentView()
                .environmentObject(vm)
                .onAppear {
                    if vm.tabs.isEmpty, !launchFolders.isEmpty {
                        vm.openFolders(launchFolders)
                    }
                    // 自动化验收：CV_DROP_FILE_LIST=/tmp/list.txt（每行一个 UTF-8 路径）
                    if vm.tabs.isEmpty,
                       let listPath = ProcessInfo.processInfo.environment["CV_DROP_FILE_LIST"],
                       let text = try? String(contentsOfFile: listPath, encoding: .utf8) {
                        let files = text.split(separator: "\n")
                            .map { URL(fileURLWithPath: String($0)) }
                            .filter { FileManager.default.fileExists(atPath: $0.path) }
                        if !files.isEmpty { vm.openTemporaryCollection(files) }
                    }
                }
        }
        .defaultSize(width: 1200, height: 800)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("添加文件夹…") { AppUIState.shared.showFolderPicker = true }
                    .keyboardShortcut("o", modifiers: .command)
            }

            CommandGroup(after: .textEditing) {
                Button("搜索图片") { AppUIState.shared.searchFocusToken += 1 }
                    .keyboardShortcut("f", modifiers: .command)
            }

            CommandGroup(after: .pasteboard) {
                Divider()
                Button("复制图片") {
                    CanvasController.copyImages(CanvasController.shared.selectionItems())
                }
                .keyboardShortcut("c", modifiers: .command)

                Button("复制路径") {
                    CanvasController.copyPaths(CanvasController.shared.selectionItems())
                }
                .keyboardShortcut("c", modifiers: [.command, .shift])

                Button("复制文件名") {
                    CanvasController.copyNames(CanvasController.shared.selectionItems())
                }
                .keyboardShortcut("c", modifiers: [.command, .option])

                Divider()
                Button("分享…") {
                    CanvasController.share(CanvasController.shared.selectionItems())
                }
                .keyboardShortcut("s", modifiers: [.command, .shift])

                Button("导出到文件夹…") {
                    CanvasController.export(CanvasController.shared.selectionItems())
                }
                .keyboardShortcut("e", modifiers: [.command, .shift])
            }

            CommandMenu("图片") {
                Button("打开预览") {
                    if let target = CanvasController.shared.previewTarget {
                        CanvasController.shared.openPreview(target)
                    }
                }
                .keyboardShortcut("y", modifiers: .command)

                Button("审片全屏") {
                    let items = CanvasController.shared.items
                    guard !items.isEmpty else { return }
                    let start = CanvasController.shared.previewTarget ?? items.first
                    ReviewWindowController.shared.show(items: items, startAt: start)
                }
                .keyboardShortcut("f", modifiers: [.command, .shift])

                Divider()
                Button("适合窗口") { AppUIState.shared.fitRequest += 1 }
                    .keyboardShortcut("9", modifiers: .command)
                Button("放大") { CanvasZoom.step(1.25) }
                    .keyboardShortcut("=", modifiers: .command)
                Button("缩小") { CanvasZoom.step(0.8) }
                    .keyboardShortcut("-", modifiers: .command)
                Button("实际大小") { CanvasZoom.set(1.0) }
                    .keyboardShortcut("0", modifiers: .command)

                Divider()
                Button("隐藏选中") {
                    let items = CanvasController.shared.selectionItems()
                    guard !items.isEmpty else { return }
                    CanvasController.shared.setHidden(true, for: items)
                }
                .keyboardShortcut(.delete, modifiers: [])

                Button("全选") { CanvasController.shared.selectAllVisible() }
                    .keyboardShortcut("a", modifiers: .command)
                Button("取消选择") { CanvasSelection.shared.clear() }

                Divider()
                Button("退出左右分屏") { CanvasPanes.shared.exitSplit() }
                    .keyboardShortcut("\\", modifiers: [.command, .option])

                Divider()
                Button("拼成一张图…") {
                    CanvasController.exportCollage(CanvasController.shared.selectionItems())
                }
                Button("复制拼图") {
                    CanvasController.copyCollage(CanvasController.shared.selectionItems())
                }
            }

            CommandGroup(replacing: .help) {
                Button("键盘快捷键…") { AppUIState.shared.showShortcuts = true }
                    .keyboardShortcut("/", modifiers: .command)
            }

            CommandMenu("收藏") {
                Button("收藏") { setFavorite(true) }
                    .keyboardShortcut("d", modifiers: .command)
                Button("取消收藏") { setFavorite(false) }
                    .keyboardShortcut("d", modifiers: [.command, .shift])
                Divider()
                Button("只看收藏") { AppUIState.shared.favoritesOnlyToken += 1 }
                Button("显示全部") { AppUIState.shared.showAllToken += 1 }
            }
        }
    }

    private func setFavorite(_ on: Bool) {
        let urls = CanvasController.shared.selectionItems().map(\.url)
        guard !urls.isEmpty else { return }
        RatingStore.shared.set(on ? 1 : 0, for: urls)
    }
}
