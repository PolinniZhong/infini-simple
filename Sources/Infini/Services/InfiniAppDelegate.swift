import AppKit

/// 处理 Finder 的「打开方式」与拖到 Dock 图标上的文件。
final class InfiniAppDelegate: NSObject, NSApplicationDelegate {
    func application(_ application: NSApplication, open urls: [URL]) {
        let images = urls.filter { Self.isImage($0) }
        let folders = urls.filter { Self.isFolder($0) }

        Task { @MainActor in
            var targets: [URL] = []
            if !folders.isEmpty { targets.append(contentsOf: folders) }
            if !images.isEmpty { targets.append(contentsOf: images) }
            OpenRequestCenter.shared.enqueue(targets)
        }
    }

    /// 双击文档（Finder 里 Infini 被当成默认/选定应用时）
    func application(_ sender: NSApplication, openFile filename: String) -> Bool {
        let url = URL(fileURLWithPath: filename)
        Task { @MainActor in OpenRequestCenter.shared.enqueue([url]) }
        return true
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // 自动化钩子：窗口深色外观 / 窗口内容快照（不依赖屏幕录制权限）
        WindowAutomation.install()

        // 自动化取证：多显示器下窗口可能被恢复到一块截不到图的屏幕上，这个开关把窗口拉回主屏中央
        guard ProcessInfo.processInfo.environment["INFINI_WINDOW_ON_MAIN"] == "1" else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            // 取坐标原点所在的那块屏（全屏截图覆盖的就是它），而不是「当前主屏」
            guard let screen = NSScreen.screens.first(where: { $0.frame.origin == .zero }) ?? NSScreen.main,
                  let window = NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain })
            else { return }
            let visible = screen.visibleFrame
            let size = window.frame.size
            let origin = NSPoint(x: visible.midX - size.width / 2,
                                 y: visible.midY - size.height / 2)
            window.setFrame(NSRect(origin: origin, size: size), display: true)
            // 只显示窗口，不抢焦点：makeKey 会打断用户当前输入
            window.orderFrontRegardless()
            if ProcessInfo.processInfo.environment["INFINI_ACTIVATE"] == "1" {
                window.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
            }
        }
    }

    /// 关闭唯一窗口后，点 Dock 图标要能把它叫回来
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            sender.windows.first { $0.canBecomeMain }?.makeKeyAndOrderFront(nil)
        }
        return true
    }

    static func isImage(_ url: URL) -> Bool {
        if let type = try? url.resourceValues(forKeys: [.contentTypeKey]).contentType {
            return type.conforms(to: .image)
        }
        return ["png", "jpg", "jpeg", "heic", "tiff", "tif", "webp", "gif"]
            .contains(url.pathExtension.lowercased())
    }

    static func isFolder(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
    }
}
