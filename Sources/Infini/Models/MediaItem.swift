import Foundation
import CoreGraphics

/// 画布上的条目类型：图片，或可阅读的 Markdown 文档。
enum MediaKind: String, Hashable {
    case image
    case markdown

    init(url: URL) {
        self = FolderScanner.isMarkdownFile(url) ? .markdown : .image
    }

    var isImage: Bool { self == .image }
}

/// 顶部「类型」筛选：全部 / 只看图片 / 只看文档。
/// 与「收藏 / 今天 / 已选 / 候选篮」是两条正交的轴：那组筛范围，这组筛类型。
enum MediaKindFilter: String, CaseIterable, Identifiable {
    case all
    case images
    case documents

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "全部"
        case .images: return "图片"
        case .documents: return "文档"
        }
    }

    var symbol: String {
        switch self {
        case .all: return "square.grid.2x2"
        case .images: return "photo"
        case .documents: return "doc.text"
        }
    }

    func matches(_ kind: MediaKind) -> Bool {
        switch self {
        case .all: return true
        case .images: return kind == .image
        case .documents: return kind == .markdown
        }
    }
}

/// 画布上的一个条目（图片或 Markdown 文档）。
/// `url` 同时充当 Identifiable 的主键与 Hashable 依据。
struct MediaItem: Identifiable, Hashable {
    let id: URL
    let url: URL
    let creationDate: Date
    /// 图片：原图像素尺寸；Markdown：一张 A4 页面的逻辑尺寸（只定卡片比例，不参与解码）。
    var pixelSize: CGSize?
    var kind: MediaKind
    /// Markdown 的 front matter tags（用于标签分面）。
    var tags: [String] = []
    /// 疑似重复的指纹：图片用「字节数 + 像素尺寸」，文档用规范化标题。只做提示，不做去重。
    var fingerprint: String?
    /// 相对根文件夹的子目录（「00_豆包生成」或更深的「01_codex生成/00_Markdown文档」）；根目录下为空串。
    let relativeFolder: String
    /// 分组用的目录路径：**完整相对目录**（v0.63.0 起，原来是只取第一层）。
    /// 这样画布上的分组与 Finder 的目录结构一致：`_gpt/ring-set-s2-stride` 会单独成组，
    /// 不会和顶层图混在一起。在 init 里算一次，避免 3000 项滚动时每个 body 重复拼路径。
    let groupFolder: String
    /// 分组用的**一级目录**（根目录下为空串）。
    let groupFolderRoot: String

    init(url: URL, creationDate: Date, pixelSize: CGSize? = nil, kind: MediaKind? = nil,
         tags: [String] = [], fingerprint: String? = nil, relativeFolder: String = "") {
        self.id = url
        self.url = url
        self.creationDate = creationDate
        self.pixelSize = pixelSize
        self.kind = kind ?? MediaKind(url: url)
        self.tags = tags
        self.fingerprint = fingerprint
        self.relativeFolder = relativeFolder
        self.groupFolder = relativeFolder
        self.groupFolderRoot = relativeFolder.split(separator: "/").first.map(String.init) ?? ""
    }

    /// 这张图所在的**相对子目录链**（用于提示"它其实在子目录里"）。
    /// 根目录 / 只有一级目录 → nil；`00_x/_gpt/a` → `00_x/_gpt/a`。
    var nestedSubpath: String? {
        let parts = relativeFolder.split(separator: "/")
        guard parts.count > 1 else { return nil }
        return parts.joined(separator: "/")
    }

    /// Markdown 卡片按 A4 竖向比例排布：与图片共用「等高、宽 = 高 × 宽高比」的逻辑。
    static let markdownPageSize = CGSize(width: 595, height: 842)
}


extension Array where Element == MediaItem {
    /// 轻量指纹：数量 + 首尾 id。用于判断「是否需要重建画布的视图树」。
    /// 不逐项哈希（那是 O(n)，会在捏合时每帧都算）；增删与常见变更都能被捕捉到。
    /// 单张文件内容变化由缩略图缓存的源指纹（mtime + size）兜底。
    var signature: Int {
        var hasher = Hasher()
        hasher.combine(count)
        if let first { hasher.combine(first.id) }
        if let last { hasher.combine(last.id) }
        return hasher.finalize()
    }
}
