import SwiftUI
import AppKit

/// 文档阅读态：左边是「这一批文档」的名字列表，右边是整高的 Markdown 正文。
///
/// 为什么不再复用 `ImagePreviewOverlay`：那套构图（抓画布快照做模糊底 / 80% 宽带投影的纸 /
/// 同小时段缩略图栏）是「把一个物体举到眼前」的语法，适合看一张图；
/// 读文档要的是稳定平面、整高正文、按名字找篇目。依据见 `docs/research/document-reader-layout.md`。
///
/// 复用的只有阅读能力本身（`MarkdownScrollView`：滚动 / 选字 / ⌘F / 缩放），外壳是新的。
struct DocumentReaderView: View {
    @EnvironmentObject var vm: LibraryViewModel
    @Environment(\.colorScheme) private var colorScheme

    @State private var hoveredID: URL?

    /// 左栏宽度：够放 20 来个中文字符的文件名，又不至于把正文挤到 700 以下。
    private let listWidth: CGFloat = 236

    private var documents: [MediaItem] { vm.documentItems }

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle()
                .fill(separator)
                .frame(height: 1)

            HStack(spacing: 0) {
                listPane
                Rectangle()
                    .fill(separator)
                    .frame(width: 1)
                contentPane
            }
        }
        .background(paper)
        .onExitCommand { vm.selectedItem = nil }
        // 兜底：焦点不在正文里时（例如刚点完列表）方向键也要能切篇
        .onKeyPress(.leftArrow) {
            vm.selectPrevious()
            return .handled
        }
        .onKeyPress(.rightArrow) {
            vm.selectNext()
            return .handled
        }
    }

    // MARK: - 头部

    private var header: some View {
        HStack(spacing: 12) {
            Button {
                vm.selectedItem = nil
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 10.5, weight: .semibold))
                    Text("返回")
                        .font(.system(size: 12, weight: .medium))
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 9)
                .frame(height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.primary.opacity(0.05))
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("返回画布（Esc）")

            Rectangle()
                .fill(separator)
                .frame(width: 1, height: 18)

            if let item = vm.selectedItem {
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.url.lastPathComponent)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(item.url.path)
                    if !item.relativeFolder.isEmpty {
                        Text(item.relativeFolder)
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.head)
                    }
                }
            }

            Spacer(minLength: 8)

            if let item = vm.selectedItem, !documents.isEmpty,
               let index = documents.firstIndex(of: item) {
                Text("\(index + 1) / \(documents.count)")
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .help("这一批共 \(documents.count) 篇；← → 切篇")
            }

            Button {
                if let item = vm.selectedItem {
                    NSWorkspace.shared.activateFileViewerSelecting([item.url])
                }
            } label: {
                Image(systemName: "folder")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("在访达中显示")
            .accessibilityLabel("在访达中显示")
        }
        .padding(.horizontal, 14)
        .frame(height: 48)
        .background(paper)
    }

    // MARK: - 左栏：文件名列表

    private var listPane: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("文档 · \(documents.count)")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
                .padding(.top, 14)
                .padding(.bottom, 6)

            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        ForEach(documents) { doc in
                            row(doc)
                                .id(doc.id)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.bottom, 16)
                }
                .onAppear { scrollToSelection(proxy, animated: false) }
                .onChange(of: vm.selectedItem?.id) { _, _ in
                    scrollToSelection(proxy, animated: true)
                }
            }
        }
        .frame(width: listWidth)
        .background(sidebarTint)
    }

    private func row(_ doc: MediaItem) -> some View {
        let isSelected = vm.selectedItem == doc
        let isHovered = hoveredID == doc.id

        return Text(doc.url.lastPathComponent)
            .font(.system(size: 12.5, weight: isSelected ? .medium : .regular))
            .foregroundStyle(isSelected ? Color.accentColor : Color.primary.opacity(0.88))
            .lineLimit(1)
            .truncationMode(.middle)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 9)
            .frame(height: 30)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isSelected
                          ? Color.accentColor.opacity(colorScheme == .dark ? 0.20 : 0.14)
                          : (isHovered ? Color.primary.opacity(0.05) : Color.clear))
            )
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active: hoveredID = doc.id
                case .ended: if hoveredID == doc.id { hoveredID = nil }
                }
            }
            .onTapGesture { vm.selectedItem = doc }
            .help(doc.url.path)
            .contextMenu {
                Button("在访达中显示") {
                    NSWorkspace.shared.activateFileViewerSelecting([doc.url])
                }
                Button("用默认应用打开") {
                    NSWorkspace.shared.open(doc.url)
                }
                Divider()
                Button("复制路径") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(doc.url.path, forType: .string)
                }
            }
    }

    private func scrollToSelection(_ proxy: ScrollViewProxy, animated: Bool) {
        guard let id = vm.selectedItem?.id else { return }
        if animated {
            withAnimation(.easeOut(duration: 0.18)) {
                proxy.scrollTo(id, anchor: .center)
            }
        } else {
            proxy.scrollTo(id, anchor: .center)
        }
    }

    // MARK: - 右栏：正文

    @ViewBuilder
    private var contentPane: some View {
        if let item = vm.selectedItem {
            MarkdownReaderView(
                item: item,
                isDark: colorScheme == .dark,
                onClose: { vm.selectedItem = nil },
                onPrevious: { vm.selectPrevious() },
                onNext: { vm.selectNext() },
                onOpenLocalFile: { openLocalDocument($0) }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(paper)
        } else {
            Color.clear
        }
    }

    /// 点文档里的相对链接：同一批文档里能找到就跳过去（顺着链接读），找不到交给系统。
    private func openLocalDocument(_ url: URL) {
        if let target = vm.displayItems.first(where: {
            $0.url.standardizedFileURL == url.standardizedFileURL
        }) {
            vm.selectedItem = target
        } else {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - 颜色

    /// 正文纸面：浅色纯白，深色用与 MarkdownRenderer 一致的纸色。
    private var paper: Color {
        colorScheme == .dark
            ? Color(red: 0.11, green: 0.115, blue: 0.13)
            : .white
    }

    /// 左栏底色：比正文深一档，形成「目录 / 正文」两个平面，但不抢眼。
    private var sidebarTint: Color {
        colorScheme == .dark
            ? Color(red: 0.072, green: 0.075, blue: 0.086)
            : Color(red: 0.965, green: 0.965, blue: 0.965)
    }

    private var separator: Color {
        Color.primary.opacity(0.08)
    }
}
