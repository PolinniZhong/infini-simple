import Foundation
import ImageIO
import CoreGraphics

/// 目录扫描：遍历文件夹内的图片与 Markdown 文档，读取创建时间（图片另读像素尺寸），
/// 按「创建时间 → 文件名」排序（旧到新）。
enum FolderScanner {

    static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "heic", "heif", "tif", "tiff", "webp", "gif"
    ]

    /// 可阅读的 Markdown 后缀：`.md` 为主，`.markdown` 是少数编辑器/导出会用的写法。
    static let markdownExtensions: Set<String> = ["md", "markdown"]

    static func isImageFile(_ url: URL) -> Bool {
        imageExtensions.contains(url.pathExtension.lowercased())
    }

    static func isMarkdownFile(_ url: URL) -> Bool {
        markdownExtensions.contains(url.pathExtension.lowercased())
    }

    /// 画布条目：图片或 Markdown。
    static func isMediaFile(_ url: URL) -> Bool {
        isImageFile(url) || isMarkdownFile(url)
    }

    /// 递归扫描：子文件夹里的图片/文档也收进来，并记下相对根目录的路径。
    /// 深度上限 6；跳过隐藏目录、符号链接目录与常见产物目录（.git / node_modules / .build …）。
    static func scan(folder: URL) -> [MediaItem] {
        let pairs = collect(in: folder, root: folder, depth: 0)
        let urls = pairs.map(\.url)
        var items: [MediaItem] = []
        let lock = NSLock()

        DispatchQueue.concurrentPerform(iterations: urls.count) { i in
            let url = urls[i]
            let values = try? url.resourceValues(forKeys: [.creationDateKey, .fileSizeKey])
            let creation = values?.creationDate ?? .distantPast
            let kind = MediaKind(url: url)
            // 文档没有像素尺寸：给一张 A4 页面比例，排布时按「文档卡片」计算宽度。
            let size = kind.isImage ? readPixelSize(url: url) : MediaItem.markdownPageSize
            let tags = kind.isImage ? [] : readTags(url: url)
            let folder = pairs[i].relativeFolder
            let item = MediaItem(url: url, creationDate: creation, pixelSize: size, kind: kind,
                                 tags: tags,
                                 fingerprint: fingerprint(kind: kind, url: url, relativeFolder: folder,
                                                          byteSize: values?.fileSize, pixelSize: size),
                                 relativeFolder: folder)
            lock.lock()
            items.append(item)
            lock.unlock()
        }

        items.sort { a, b in
            if a.creationDate == b.creationDate {
                return a.url.lastPathComponent < b.url.lastPathComponent
            }
            return a.creationDate < b.creationDate
        }
        return items
    }

    /// 递归收集媒体文件（广度优先的深度优先递归，保持目录顺序）。
    private static func collect(in folder: URL, root: URL, depth: Int,
                                maxDepth: Int = 6) -> [(url: URL, relativeFolder: String)] {
        guard depth <= maxDepth else { return [] }
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        var result: [(URL, String)] = []
        var subfolders: [URL] = []
        for entry in entries {
            let values = try? entry.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            if values?.isSymbolicLink == true { continue }
            if values?.isDirectory == true {
                if skipFolderNames.contains(entry.lastPathComponent.lowercased()) { continue }
                subfolders.append(entry)
            } else if isMediaFile(entry) {
                result.append((entry, relativeFolder(for: entry, root: root)))
            }
        }
        for sub in subfolders {
            result.append(contentsOf: collect(in: sub, root: root, depth: depth + 1, maxDepth: maxDepth))
        }
        return result
    }

    /// 不该递归进去的目录（构建产物 / 依赖 / 书签库等）。
    private static let skipFolderNames: Set<String> = [
        ".git", "node_modules", ".build", "deriveddata", "dist", "build", "out",
        "coverage", ".next", ".venv", "venv", "__pycache__", ".pm", ".swiftpm"
    ]

    /// 文件相对根目录的子目录路径（根目录本身返回空串）。
    static func relativeFolder(for url: URL, root: URL) -> String {
        let rootPath = root.standardizedFileURL.path
        let dir = url.deletingLastPathComponent().standardizedFileURL.path
        guard dir.hasPrefix(rootPath) else { return "" }
        var relative = String(dir.dropFirst(rootPath.count))
        while relative.hasPrefix("/") { relative.removeFirst() }
        return relative
    }

    /// 读取单个文件的条目（供增量扫描使用）；非图片/文档或读取失败返回 nil。
    static func readItem(url: URL, root: URL? = nil) -> MediaItem? {
        guard isMediaFile(url) else { return nil }
        let values = try? url.resourceValues(forKeys: [.creationDateKey, .fileSizeKey])
        guard let creation = values?.creationDate else { return nil }
        let kind = MediaKind(url: url)
        let size = kind.isImage ? readPixelSize(url: url) : MediaItem.markdownPageSize
        let tags = kind.isImage ? [] : readTags(url: url)
        let folder = root.map { relativeFolder(for: url, root: $0) } ?? ""
        return MediaItem(url: url, creationDate: creation, pixelSize: size, kind: kind,
                         tags: tags,
                         fingerprint: fingerprint(kind: kind, url: url, relativeFolder: folder,
                                                  byteSize: values?.fileSize, pixelSize: size),
                         relativeFolder: folder)
    }

    /// 读 front matter 里的 tags（只读前 4 KB）。
    static func readTags(url: URL) -> [String] {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 4096), !data.isEmpty,
              let text = String(data: data, encoding: .utf8) else { return [] }
        return MarkdownPlainText.frontMatterTags(text)
    }

    /// 疑似重复的指纹：图片＝字节数 + 像素尺寸；文档＝首个 tag 或规范化文件名。
    private static func fingerprint(kind: MediaKind, url: URL, relativeFolder: String,
                                    byteSize: Int?, pixelSize: CGSize?) -> String? {
        switch kind {
        case .image:
            guard let byteSize, let pixelSize else { return nil }
            return "img:\(byteSize):\(Int(pixelSize.width))x\(Int(pixelSize.height))"
        case .markdown:
            // 同名不同文件夹是常态（每个项目一个 00_索引.md），只有同一目录下同名才算疑似重复
            let base = url.deletingPathExtension().lastPathComponent
            return "md:" + relativeFolder.lowercased() + "/" + base.lowercased()
        }
    }

    /// 通过 ImageIO 读取图片像素尺寸，失败返回 nil。
    static func readPixelSize(url: URL) -> CGSize? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int
        else { return nil }
        return CGSize(width: w, height: h)
    }
}
