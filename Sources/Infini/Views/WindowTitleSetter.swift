import SwiftUI
import AppKit

/// 窗口外观配置：全高内容视图 + 透明标题栏 + 隐藏系统标题。
///
/// 目的：让左侧文件夹面板能顶到窗口最上沿（交通灯浮在面板上），和系统边栏应用一致。
/// 文件夹名改由工具栏里的文本项显示，所以这里把系统标题隐藏掉，避免与面板重叠。
struct WindowChromeConfigurator: NSViewRepresentable {
    var title: String = ""
    /// 是否把标题显示在标题栏里（右键工具栏那条）。单文件夹时显示；有侧栏时隐藏，避免压住侧栏头部。
    var showsTitle: Bool = true

    func makeNSView(context: Context) -> ChromeView {
        let view = ChromeView()
        view.desiredTitle = title
        view.showsTitle = showsTitle
        return view
    }

    func updateNSView(_ view: ChromeView, context: Context) {
        view.desiredTitle = title
        view.showsTitle = showsTitle
        view.apply()
    }
}

final class ChromeView: NSView {
    var desiredTitle: String = ""
    var showsTitle: Bool = true

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        apply()
    }

    func apply() {
        guard let window else { return }
        if !window.styleMask.contains(.fullSizeContentView) {
            window.styleMask.insert(.fullSizeContentView)
        }
        window.titlebarAppearsTransparent = true
        window.titleVisibility = showsTitle ? .visible : .hidden
        if !desiredTitle.isEmpty, window.title != desiredTitle {
            window.title = desiredTitle
        }
        window.isMovableByWindowBackground = false
    }
}
