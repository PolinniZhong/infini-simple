import SwiftUI
import AppKit

/// 审片全屏：独立无边框窗口盖住整块屏幕，方向键翻页、Esc 退出。
///
/// 为什么不用窗口内 overlay：`NSScrollView` 的画布 + 工具栏都在同一个窗口里，
/// 窗口内 overlay 只能盖住窗口内容；审片场景要的是「整屏无干扰」，所以单开一个无边框窗口。
@MainActor
final class ReviewModel: ObservableObject {
    let items: [MediaItem]
    @Published var index: Int

    init(items: [MediaItem], index: Int) {
        self.items = items
        self.index = max(0, min(index, items.count - 1))
    }

    var current: MediaItem? {
        guard items.indices.contains(index) else { return nil }
        return items[index]
    }

    func next() {
        guard index < items.count - 1 else { return }
        index += 1
    }

    func previous() {
        guard index > 0 else { return }
        index -= 1
    }
}

@MainActor
final class ReviewWindowController {
    static let shared = ReviewWindowController()

    private var window: NSWindow?
    private var model: ReviewModel?
    private var keyMonitor: Any?

    var isActive: Bool { window != nil }

    /// 从当前画布进入审片模式（从给定条目开始）。
    func show(items: [MediaItem], startAt item: MediaItem?) {
        guard !items.isEmpty else { return }
        close()

        let startIndex = item.flatMap { items.firstIndex(of: $0) } ?? 0
        let model = ReviewModel(items: items, index: startIndex)
        self.model = model

        let screen = NSScreen.main ?? NSScreen.screens.first!
        let window = NSWindow(
            contentRect: screen.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.level = .floating   // 盖在普通窗口之上，避免被其它 App 挡住
        window.isOpaque = true
        window.backgroundColor = .black
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.contentView = NSHostingView(rootView: ReviewView(model: model, onClose: { [weak self] in
            self?.close()
        }))
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        self.window = window
        NSApp.activate(ignoringOtherApps: true)

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.window != nil else { return event }
            switch event.keyCode {
            case 123: self.model?.previous(); return nil   // ←
            case 124: self.model?.next(); return nil       // →
            case 49:  self.model?.next(); return nil       // 空格 = 下一张
            case 53:  self.close(); return nil             // Esc
            default:  return event
            }
        }
    }

    func close() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        window?.orderOut(nil)
        window = nil
        model = nil
    }
}

/// 审片界面：黑底、单图、页码、文件名与快捷键提示。
struct ReviewView: View {
    @ObservedObject var model: ReviewModel
    let onClose: () -> Void

    @State private var image: NSImage?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .padding(36)
            } else {
                ProgressView().controlSize(.large)
            }

            VStack {
                HStack {
                    Spacer()
                    Text("\(model.index + 1) / \(model.items.count)")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.white.opacity(0.65))
                    Spacer()
                }
                .padding(.top, 18)

                Spacer()

                HStack {
                    Text(model.current?.url.lastPathComponent ?? "")
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.55))
                        .lineLimit(1)
                    Spacer()
                    Text("← → 切换 · Esc 退出")
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.35))
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 18)
            }
        }
        .task(id: model.index) {
            guard let item = model.current else { return }
            // 先清空再加载，避免翻页时短暂显示上一张
            image = nil
            let target: CGFloat = 3200
            let loaded = await Task.detached(priority: .userInitiated) {
                PreviewImageLoader.load(url: item.url, maxPixel: target)
            }.value
            guard model.current?.id == item.id else { return }
            image = loaded
        }
        .onTapGesture(count: 2) { onClose() }
    }
}
