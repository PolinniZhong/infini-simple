import AppKit

/// 自动化取证钩子（正常使用不触发，全部由环境变量开启）。
///
/// 为什么需要它：本机屏幕录制授权不稳定，`screencapture` 会返回全黑或
/// `could not create image from window`。窗口内容用 App 自己的 `cacheDisplay` 抓，
/// 不走系统截屏权限，和预览层抓模糊底图是同一套机制。
///
/// - `INFINI_SNAPSHOT=<path.png>`：延时把窗口内容抓成 PNG。
/// - `INFINI_SNAPSHOT_DELAY=<秒>`：抓图延时，默认 2.6s。
/// - `INFINI_SNAPSHOT_QUIT=1`：写完截图后退出，方便脚本串行跑深浅两版。
@MainActor
enum WindowAutomation {
    /// 自动化删除测试的一次性闸门（避免重试循环把整个目录删空）
    static var didAutoTrash = false

    static func install() {
        let env = ProcessInfo.processInfo.environment
        guard let snapshotPath = env["INFINI_SNAPSHOT"] else { return }

        let delay = Double(env["INFINI_SNAPSHOT_DELAY"] ?? "") ?? 2.6
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            guard let window = mainWindow() else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                capture(window: window, to: snapshotPath)
                if env["INFINI_SNAPSHOT_QUIT"] == "1" {
                    NSApp.terminate(nil)
                }
            }
        }
    }

    private static func mainWindow() -> NSWindow? {
        NSApp.windows.first { $0.isVisible && $0.canBecomeMain && $0.contentView != nil }
    }

    private static func capture(window: NSWindow, to path: String) {
        guard let view = window.contentView else { return }
        view.layoutSubtreeIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds),
              rep.pixelsWide > 0, rep.pixelsHigh > 0 else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        guard let data = rep.representation(using: .png, properties: [:]) else { return }
        let url = URL(fileURLWithPath: path)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        try? data.write(to: url)
    }
}
