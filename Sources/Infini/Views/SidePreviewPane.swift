import SwiftUI
import AppKit

/// 右边栏预览：读需求文档的同时，左边的画布还能继续看图。
///
/// 与「双击 = 全局阅读」的分工：
/// - 全局阅读（`DocumentReaderView`）盖住整个窗口，专注读一篇；
/// - 右边栏预览只占右侧一栏，画布保持可点、可滚、可框选——业务场景是
///   「一边看选角/需求文档，一边对照参考图」，两者不该互相打断。
///
/// 复用 `MarkdownReaderView` 的渲染/滚动/选字，但传 `capturesKeys: false`：
/// 不抢第一响应者、不装窗口级 ←/→/Esc 监听，画布的键盘导航照常。
struct SidePreviewPane: View {
    let item: MediaItem

    @EnvironmentObject var vm: LibraryViewModel
    @Environment(\.colorScheme) private var colorScheme

    var onClose: () -> Void
    var onExpand: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            header

            MarkdownReaderView(
                item: item,
                isDark: colorScheme == .dark,
                capturesKeys: false,
                compact: true,
                onClose: {},
                onPrevious: {},
                onNext: {},
                onOpenLocalFile: openLocal
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(paper)
    }

    // MARK: - 头部

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "doc.text")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 1) {
                Text(item.url.lastPathComponent)
                    .font(.system(size: 12.5, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(item.url.path)
                if !item.relativeFolder.isEmpty {
                    Text(item.relativeFolder)
                        .font(.system(size: 9.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
            }

            Spacer(minLength: 6)

            iconButton("arrow.up.left.and.arrow.down.right", help: "全屏阅读（双击文档也行）", action: onExpand)
            iconButton("xmark", help: "关闭右边栏预览", action: onClose)
        }
        .padding(.horizontal, 12)
        .frame(height: 40)
    }

    private func iconButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }

    // MARK: - 链接

    /// 文档里的站内相对链接：同一文件夹里找得到就在右栏换一篇，找不到交给系统。
    private func openLocal(_ url: URL) {
        if let target = vm.items.first(where: {
            $0.url.standardizedFileURL == url.standardizedFileURL
        }) {
            AppUIState.shared.sidePreviewItem = target
        } else {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - 颜色

    private var paper: Color {
        colorScheme == .dark
            ? Color(red: 0.11, green: 0.115, blue: 0.13)
            : .white
    }
}
