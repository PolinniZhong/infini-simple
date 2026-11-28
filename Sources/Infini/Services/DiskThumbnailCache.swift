import AppKit
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// 缩略图磁盘缓存：缩略图以 PNG 落盘到 Caches 目录，二次打开秒开。
/// 失效策略：缓存 key 编码「源文件修改时间 + 文件大小 + 目标尺寸 + 绘制版本」，任一变化即自然失效。
/// 绘制版本用于淘汰旧绘制算法产出的图（例如圆角规则变化后，旧图不能继续冒充新图）。
final class DiskThumbnailCache {
    static let shared = DiskThumbnailCache()

    /// 绘制算法版本：改圆角/缩放/朝向/格式时必须 +1，避免旧缓存掩盖新效果。
    /// v3：修正缩略图 180° 倒置（v2 缓存的图是倒的，必须整体作废）。
    /// v4：圆角比例 8/300 → 12/300。
    /// v5：磁盘改为存**未倒角**原图，圆角按缩放档位在内存里裁（v4 存的是已倒角图，必须作废）。
    private static let renderVersion = "v10"

    private let directory: URL
    private let fileManager = FileManager.default
    private static let maxAgeDays: TimeInterval = 7 * 24 * 3600

    private init() {
        let caches = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first!
        directory = caches.appendingPathComponent("Infini/thumbnails", isDirectory: true)
        try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        Self.cleanupStaleFiles(in: directory, olderThan: Self.maxAgeDays)
    }

    /// 读取磁盘缓存中的缩略图；不存在或源文件已变化返回 nil。
    /// 用 ImageIO 解码而非 NSImage(contentsOf:)，以便把逻辑尺寸还原成 @2x 缩略图的 1/2。
    func image(for url: URL, maxPixel: CGFloat) -> NSImage? {
        let file = directory.appendingPathComponent(key(for: url, maxPixel: maxPixel))
        guard fileManager.fileExists(atPath: file.path) else { return nil }
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
              let cg = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let scale = ThumbnailEngine.renderScale
        return NSImage(
            cgImage: cg,
            size: NSSize(width: CGFloat(cg.width) / scale, height: CGFloat(cg.height) / scale)
        )
    }

    /// 写入缩略图到磁盘缓存（编码走 ImageIO，线程安全，不需要 AppKit 绘图上下文）。
    func store(_ cgImage: CGImage, for url: URL, maxPixel: CGFloat) {
        let file = directory.appendingPathComponent(key(for: url, maxPixel: maxPixel))
        guard let destination = CGImageDestinationCreateWithURL(
            file as CFURL,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else { return }
        CGImageDestinationAddImage(destination, cgImage, nil)
        CGImageDestinationFinalize(destination)
    }

    /// 缓存 key：URL 的 SHA256 + 源文件指纹 + 目标尺寸 + 绘制版本。
    private func key(for url: URL, maxPixel: CGFloat) -> String {
        let digest = SHA256.hash(data: Data(url.absoluteString.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        let source = sourceStamp(for: url)
        return "\(hex)-\(source)-\(Int(maxPixel))-\(Self.renderVersion).png"
    }

    /// 源文件指纹：修改时间 + 文件大小，变化则缓存自然失效。
    private func sourceStamp(for url: URL) -> String {
        let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        let mod = values?.contentModificationDate?.timeIntervalSince1970 ?? 0
        let size = values?.fileSize ?? 0
        return "\(Int(mod))-\(size)"
    }

    /// 清理超过 N 天的旧缓存文件，防止磁盘无限增长。
    private static func cleanupStaleFiles(in dir: URL, olderThan maxAge: TimeInterval) {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        let cutoff = Date().addingTimeInterval(-maxAge)
        for file in files where file.pathExtension == "png" {
            let mod = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            if mod < cutoff {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }
}
