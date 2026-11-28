import SwiftUI
import AppKit

/// Markdown 阅读视图：正文滚动、选字、捏合缩放、⌘F 查找。
///
/// 为什么不用 SwiftUI 的 Text：需要文本选择、查找、以及和图片预览同一套
/// 「捏合缩放 / 双击复位」手感，NSScrollView 的 magnification 是现成的。
struct MarkdownReaderView: NSViewRepresentable {
    let item: MediaItem
    let isDark: Bool
    /// 阅读器默认接管窗口级 ←/→/Esc 与焦点；右边栏预览不能抢画布的键盘，传 false。
    var capturesKeys: Bool = true
    /// 窄栏（右边栏）版式：左右/上下留白收紧。
    var compact: Bool = false
    var onClose: () -> Void
    var onPrevious: () -> Void
    var onNext: () -> Void
    var onOpenLocalFile: (URL) -> Void

    func makeNSView(context: Context) -> MarkdownScrollView {
        let view = MarkdownScrollView()
        view.capturesKeys = capturesKeys
        view.compact = compact
        view.onClose = onClose
        view.onPrevious = onPrevious
        view.onNext = onNext
        view.onOpenLocalFile = onOpenLocalFile
        view.load(item: item, isDark: isDark)
        return view
    }

    func updateNSView(_ view: MarkdownScrollView, context: Context) {
        view.capturesKeys = capturesKeys
        view.compact = compact
        view.onClose = onClose
        view.onPrevious = onPrevious
        view.onNext = onNext
        view.onOpenLocalFile = onOpenLocalFile
        view.load(item: item, isDark: isDark)
    }
}

/// 阅读容器：正文直接铺满右栏，没有「卡片」边界（不描边、不投影、不裁圆角）。
final class MarkdownScrollView: NSScrollView, NSTextViewDelegate {

    var onClose: (() -> Void)?
    var onPrevious: (() -> Void)?
    var onNext: (() -> Void)?
    var onOpenLocalFile: ((URL) -> Void)?

    /// 是否接管窗口级键盘（阅读态为 true，右边栏为 false）。
    var capturesKeys = true {
        didSet { allowsMagnification = capturesKeys }
    }
    /// 窄栏版式（右边栏预览）。
    var compact = false {
        didSet { needsLayout = true }
    }

    private let textView = MarkdownTextView()
    private var loadedItemID: URL?
    private var loadedDark: Bool?
    private var keyMonitor: Any?
    private var theme = MarkdownRenderer.Theme.make(for: nil)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configure()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configure()
    }

    private func configure() {
        drawsBackground = true
        backgroundColor = theme.page
        borderType = .noBorder
        hasVerticalScroller = true
        autohidesScrollers = true
        scrollerStyle = .overlay
        allowsMagnification = capturesKeys
        minMagnification = 0.6
        maxMagnification = 3.0

        textView.host = self
        textView.delegate = self
        documentView = textView
        contentView.postsBoundsChangedNotifications = true
    }

    override func layout() {
        super.layout()
        // 正文列宽封顶 720pt：宽窗口下不会变成一行 100 个字的报纸排版
        let horizontalInset = max(compact ? 22 : 48, (bounds.width - 720) / 2)
        let verticalInset: CGFloat = compact ? 26 : 56
        if abs(textView.textContainerInset.width - horizontalInset) > 0.5
            || abs(textView.textContainerInset.height - verticalInset) > 0.5 {
            textView.textContainerInset = NSSize(width: horizontalInset, height: verticalInset)
        }
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.frame.size.width = bounds.width
    }

    func load(item: MediaItem, isDark: Bool) {
        let theme = MarkdownRenderer.Theme.make(for: isDark ? NSAppearance(named: .darkAqua) : NSAppearance(named: .aqua))
        let appearanceChanged = loadedDark != isDark
        self.theme = theme
        backgroundColor = theme.page

        guard loadedItemID != item.id || appearanceChanged else { return }
        loadedItemID = item.id
        loadedDark = isDark

        let content = (try? String(contentsOf: item.url, encoding: .utf8)) ?? ""
        let width = max(compact ? 300 : 480, min(720, bounds.width - (compact ? 44 : 88)))
        let attributed = NSMutableAttributedString(attributedString: MarkdownRenderer.attributed(
            markdown: content,
            baseURL: item.url.deletingLastPathComponent(),
            theme: theme,
            contentWidth: width
        ))
        // 正文末尾留一口气，滚动到底不贴着窗口边
        attributed.append(NSAttributedString(string: "\n", attributes: [
            .font: NSFont.systemFont(ofSize: compact ? 20 : 32)
        ]))

        textView.textStorage?.setAttributedString(attributed)
        textView.linkTextAttributes = [
            .foregroundColor: theme.accent,
            .underlineStyle: 0
        ]
        // 切文档 / 改外观后回到顶部、缩回复位：和图片预览「切图即复位」保持一致
        magnification = 1
        contentView.scroll(to: .zero)
        reflectScrolledClipView(contentView)
    }

    // 让阅读区一出现就拿到键盘焦点（←→ 切文档、Esc 关闭、⌘F 查找）。
    // SwiftUI 的布局/焦点可能晚一帧落地，所以延后一帧再抢回来。
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
        guard window != nil else { return }
        // 右边栏：不抢第一响应者，也不装窗口级键盘监听（画布的方向键/空格还要用）
        guard capturesKeys else { return }

        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window else { return }
            window.makeFirstResponder(self.textView)
        }

        // 兜底：不论焦点在阅读区还是预览层，← → / Esc 都必须一致地生效。
        // 带修饰键的按键（⇧ 选字、⌘F 查找、⌘± 缩放）不拦，留给系统与文本视图。
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === self.window else { return event }
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            guard flags.isEmpty, [123, 124, 53].contains(event.keyCode) else { return event }
            // 查找栏 / 其他输入框里：方向键与 Esc 都归输入框自己（移动光标、关查找栏）
            if let responder = self.window?.firstResponder as? NSTextView,
               responder !== self.textView, responder.isFieldEditor {
                return event
            }
            // 查找栏打开时，Esc 先关查找栏
            if event.keyCode == 53,
               let responder = self.window?.firstResponder as? NSTextView,
               responder !== self.textView {
                return event
            }
            switch event.keyCode {
            case 123: self.previous()
            case 124: self.next()
            default: self.close()
            }
            return nil
        }
    }

    deinit {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
    }

    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        if let url = link as? URL {
            if url.isFileURL, url.pathExtension.lowercased() == "md" {
                openLocal(url)
                return true
            }
            NSWorkspace.shared.open(url)
            return true
        }
        return false
    }

    /// 双击纸面空白处 = 缩放复位（文字上双击仍然是选词，和系统一致）。
    override func mouseDown(with event: NSEvent) {
        guard capturesKeys, event.clickCount == 2 else {
            super.mouseDown(with: event)
            return
        }
        let point = textView.convert(event.locationInWindow, from: nil)
        let used = textView.layoutManager?.usedRect(for: textView.textContainer ?? NSTextContainer()).size ?? .zero
        if point.y > used.height + 40 {
            magnification = 1
        } else {
            super.mouseDown(with: event)
        }
    }

    func close() { onClose?() }
    func previous() { onPrevious?() }
    func next() { onNext?() }
    func openLocal(_ url: URL) { onOpenLocalFile?(url) }

    func zoom(by delta: CGFloat) {
        let target = magnification + delta
        magnification = max(minMagnification, min(maxMagnification, target))
    }

    func resetZoom() {
        magnification = 1
    }

    func showFindBar() {
        let item = NSMenuItem()
        item.tag = NSTextFinder.Action.showFindInterface.rawValue
        textView.performTextFinderAction(item)
    }
}

/// 阅读用的文本视图：接管 ←→ / Esc / ⌘F / ⌘±0，其余交回系统（选字、滚动、链接）。
final class MarkdownTextView: NSTextView {

    weak var host: MarkdownScrollView?

    override func keyDown(with event: NSEvent) {
        guard let host, host.capturesKeys else { super.keyDown(with: event); return }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

        // Esc：有关闭回调就用它，保证和图片预览同一个出口
        if event.keyCode == 53 {
            host.close()
            return
        }

        // ⌘F 查找 / ⌘0 复位 / ⌘+ ⌘- 缩放
        if flags.contains(.command) {
            switch event.charactersIgnoringModifiers {
            case "f":
                host.showFindBar()
                return
            case "0":
                host.resetZoom()
                return
            case "+", "=":
                host.zoom(by: 0.1)
                return
            case "-":
                host.zoom(by: -0.1)
                return
            default:
                break
            }
        }

        // 不带修饰键的 ←→：切上一篇/下一篇（和图片预览同一个语义）
        if flags.isEmpty {
            switch event.keyCode {
            case 123:
                host.previous()
                return
            case 124:
                host.next()
                return
            default:
                break
            }
        }

        super.keyDown(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        guard host?.capturesKeys == true else { super.cancelOperation(sender); return }
        host?.close()
    }

    /// 点链接：本地 Markdown 交给画布跳转，其余交系统打开。
    override func clicked(onLink link: Any, at charIndex: Int) {
        if let url = link as? URL {
            if url.isFileURL, url.pathExtension.lowercased() == "md" {
                host?.openLocal(url)
                return
            }
            NSWorkspace.shared.open(url)
        }
    }
}
