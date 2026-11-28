import SwiftUI
import AppKit

/// 画布 / 列表两种视图。
enum MediaViewMode: String, CaseIterable, Identifiable {
    case canvas
    case list

    var id: String { rawValue }

    var title: String {
        switch self {
        case .canvas: return "画布"
        case .list: return "列表"
        }
    }

    var symbol: String {
        switch self {
        case .canvas: return "square.grid.2x2"
        case .list: return "list.bullet"
        }
    }
}

/// 列表视图：文档与图片按同一套筛选结果排成一行行，像 Finder 的列表 / OneNote 的页面列表。
///
/// 为什么要有它：画布上的文档卡片再清楚，也只是「认出来」；当你已经知道要找哪一篇时，
/// 需要的是**按名字找**——标题、类型、时间一列排开，比在画布上扫要快。
/// 两种视图共用 `canvasItems`、`CanvasSelection`、`CanvasController.handleClick`，行为完全一致。
struct MediaListView: View {
    let items: [MediaItem]

    @ObservedObject private var selection = CanvasSelection.shared
    @State private var hovered: URL?

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                LazyVStack(spacing: 0) {
                    header
                    ForEach(items) { item in
                        row(item)
                            .id(item.id)
                    }
                }
                .padding(.bottom, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onChange(of: selection.anchorItemID) { _, newValue in
                guard let newValue else { return }
                withAnimation(.easeOut(duration: 0.18)) {
                    proxy.scrollTo(newValue, anchor: .center)
                }
            }
        }
        .background(Color(nsColor: .textBackgroundColor).opacity(0.35))
    }

    private var header: some View {
        HStack(spacing: 10) {
            Text("名称")
                .frame(maxWidth: .infinity, alignment: .leading)
            Text("类型").frame(width: 22)
            Text("修改时间").frame(width: 96, alignment: .trailing)
        }
        .font(.system(size: 10.5, weight: .medium))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 20)
        .frame(height: 24)
        .background(Color.primary.opacity(0.03))
    }

    // MARK: - 行

    private func row(_ item: MediaItem) -> some View {
        let isSelected = selection.isSelected(item.id)
        let isHovered = hovered == item.id

        return HStack(spacing: 10) {
            MediaRowThumb(item: item)
                .frame(width: 24, height: 28)
                .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))

            Text(item.url.lastPathComponent)
                .font(.system(size: 12, weight: isSelected ? .medium : .regular))
                .lineLimit(1)
                .truncationMode(.middle)
                .foregroundStyle(isSelected ? Color.white : Color.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(subtitle(item))

            Image(systemName: item.kind == .markdown ? "doc.text" : "photo")
                .font(.system(size: 10.5))
                .foregroundStyle(isSelected ? Color.white.opacity(0.8) : Color.secondary)
                .frame(width: 22)

            Text(Self.relativeDate(item.creationDate))
                .font(.system(size: 10.5))
                .monospacedDigit()
                .foregroundStyle(isSelected ? Color.white.opacity(0.85) : Color.secondary)
                .frame(width: 96, alignment: .trailing)
        }
        .padding(.horizontal, 14)
        .frame(height: 34)
        .background(rowBackground(isSelected: isSelected, isHovered: isHovered))
        .contentShape(Rectangle())
        .onContinuousHover { phase in
            switch phase {
            case .active: hovered = item.id
            case .ended: if hovered == item.id { hovered = nil }
            }
        }
        .onTapGesture {
            let clickCount = NSApp.currentEvent?.clickCount ?? 1
            CanvasController.shared.handleClick(item, modifiers: [], openPreview: clickCount >= 2)
        }
        .highPriorityGesture(
            TapGesture().modifiers(.command).onEnded {
                CanvasController.shared.handleClick(item, modifiers: .command)
            }
        )
        .highPriorityGesture(
            TapGesture().modifiers(.shift).onEnded {
                CanvasController.shared.handleClick(item, modifiers: .shift)
            }
        )
        .contextMenu {
            Button("预览") { CanvasController.shared.openPreview(item) }
            if item.kind == .markdown {
                Button("在右边栏预览") { AppUIState.shared.sidePreviewItem = item }
            }
            Divider()
            Button("复制路径") { CanvasController.copyPaths([item]) }
            Button("在访达中显示") { CanvasController.reveal([item]) }
        }
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Color.primary.opacity(isSelected ? 0 : 0.06))
                .frame(height: 1)
                .padding(.leading, 48)
        }
    }

    private func rowBackground(isSelected: Bool, isHovered: Bool) -> some View {
        RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(isSelected ? Color.accentColor : (isHovered ? Color.primary.opacity(0.05) : Color.clear))
            .padding(.horizontal, 6)
    }

    private func subtitle(_ item: MediaItem) -> String {
        switch item.kind {
        case .markdown:
            return "Markdown 文档"
        case .image:
            if let size = item.pixelSize, size.width > 0, size.height > 0 {
                return "图片 · \(Int(size.width)) × \(Int(size.height))"
            }
            return "图片"
        }
    }

    /// 「今天 15:32 / 昨天 09:10 / 3 天前 / 2026-10-01」——列表里时间只用来定位，不需要精确到秒。
    static func relativeDate(_ date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return "今天 " + timeFormatter.string(from: date) }
        if calendar.isDateInYesterday(date) { return "昨天 " + timeFormatter.string(from: date) }
        let days = calendar.dateComponents(
            [.day],
            from: calendar.startOfDay(for: date),
            to: calendar.startOfDay(for: Date())
        ).day ?? 0
        if days > 0 && days < 7 { return "\(days) 天前" }
        return dateFormatter.string(from: date)
    }

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "HH:mm"
        return f
    }()

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }()
}

/// 行首小缩略图：复用画布的三级缓存（文档同样是那张「纸」）。
private struct MediaRowThumb: View {
    let item: MediaItem
    @State private var image: NSImage?
    @State private var tint: NSColor?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(tint.map(Color.init(nsColor:)) ?? Color.primary.opacity(0.06))
            if item.kind == .markdown {
                // 24pt 宽的缩略图里塞一整页纸只剩灰点，文档改用「MD」小牌更好认
                Text("MD")
                    .font(.system(size: 7.5, weight: .bold))
                    .foregroundStyle(.secondary)
            } else if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
            }
        }
        .task(id: item.id) {
            if item.kind == .markdown {
                // 和封面卡同一个纸色，列表与画布对得上
                tint = await Task.detached(priority: .utility) {
                    DocTint.resolve(url: item.url).background
                }.value
                return
            }
            image = await ThumbnailLoadQueue.shared.load(url: item.url, maxPixel: 320, ratio: 0.06)
        }
    }
}
