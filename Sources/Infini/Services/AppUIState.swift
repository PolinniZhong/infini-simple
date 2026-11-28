import SwiftUI
import AppKit

/// 菜单栏 / 工具栏共用的一点点 UI 状态（独立出来，`Commands` 里也能触发）。
@MainActor
final class AppUIState: ObservableObject {
    static let shared = AppUIState()

    @Published var showFolderPicker = false
    /// 快捷键一览面板
    @Published var showShortcuts = false
    /// 递增即触发一次「适合窗口」。
    @Published var fitRequest = 0
    /// 递增即把焦点放到搜索框（⌘F）。
    @Published var searchFocusToken = 0
    /// 搜索命中的那一条：画布会滚过去并闪一下高亮（「搜索即定位」）。
    @Published var searchHitURL: URL?
    @Published var searchHitToken = 0
    /// 右边栏预览的文档（nil = 关闭）。与全局预览 `vm.selectedItem` 相互独立：
    /// 右栏开着文档时，画布仍可选图、双击仍进全局预览。
    @Published var sidePreviewItem: MediaItem?
    /// 预览内正在裁剪：根层据此隐藏选中操作条，避免和裁剪控制条叠在一起。
    @Published var isCropping = false
    /// 预览内正在标注：根层据此隐藏选中操作条，避免和标注工具条叠在一起。
    @Published var isAnnotating = false
    /// 选中条「裁剪」按钮请求：预览加载后自动进入裁剪；消费后置 nil。
    @Published var pendingCropURL: URL?
    /// 预览左侧缩略图栏宽度；根层选中操作条据此在预览主区域居中。
    @Published var previewRailWidth: CGFloat = 0

    /// 递增即切到「只看收藏」。
    @Published var favoritesOnlyToken = 0
    /// 递增即清除筛选（显示全部）。
    @Published var showAllToken = 0
    /// 最近一次删除到废纸篓的文件名（用于「已移到废纸篓 · 撤销」提示）
    @Published var lastTrashedNames: String = ""
    /// 递增即弹一次删除提示
    @Published var trashedToastToken = 0

    func recordTrash(_ names: [String], systemTrash: Bool = true) {
        let base = names.count == 1 ? names[0] : "已删除 \(names.count) 个文件"
        lastTrashedNames = systemTrash ? base : "\(base)（已移到 Infini 回收站）"
        trashedToastToken &+= 1
    }

    /// 最近一次保存的裁剪/导出文件（用于「已保存到 …」提示）
    @Published var lastSavedFileURL: URL?
    /// 相对当前 tab 根目录的路径，如 `_gpt/ring-wide-c1-lace/xxx_crop_1220x1525.png`
    @Published var lastSavedRelativePath: String = ""
    /// 递增即弹一次保存提示
    @Published var savedFileToastToken = 0

    func noteSavedFile(_ url: URL, relativePath: String) {
        lastSavedFileURL = url
        lastSavedRelativePath = relativePath
        savedFileToastToken &+= 1
    }

    /// 最近一次隐藏的图片（用于 toast 撤销）
    @Published var lastHiddenURLs: [URL] = []
    @Published var lastHiddenNames: String = ""
    /// 递增即弹出「已隐藏 · 撤销」
    @Published var hiddenToastToken = 0
    /// 右键菜单触发的临时视图 / 候选篮 / 缩放（每次 +1 生效）
    @Published var onlySelectedToken = 0
    @Published var onlyTrayToken = 0
    @Published var zoomToSelectionToken = 0

    /// 搜索命中：滚动到这条 + 触发高亮动画。
    func markSearchHit(_ url: URL) {
        searchHitURL = url
        searchHitToken &+= 1
    }

    func recordHidden(_ items: [MediaItem]) {
        lastHiddenURLs = items.map(\.url)
        lastHiddenNames = items.count == 1
            ? items[0].url.lastPathComponent
            : "已隐藏 \(items.count) 张"
        hiddenToastToken += 1
    }

    private init() {}
}

/// 缩放入口：唯一真源是**焦点屏**的 CanvasScaleStore。
/// 分屏后 ⌘± / 工具栏只改焦点屏，另一屏的档位不动。
@MainActor
enum CanvasZoom {
    static var current: CGFloat? { CanvasPanes.shared.focused.scale.scale }

    static func set(_ value: CGFloat) {
        CanvasPanes.shared.focused.scale.set(value)
    }

    static func step(_ factor: CGFloat) {
        guard let current else { return }
        set(current * factor)
    }
}


extension Notification.Name {

}


/// 文件名在画布上的显示方式。
enum FileNameDisplay: String, CaseIterable, Identifiable {
    case hover
    case always
    case off

    var id: String { rawValue }

    var title: String {
        switch self {
        case .hover:  return "悬停时显示"
        case .always: return "始终显示"
        case .off:    return "不显示"
        }
    }
}
