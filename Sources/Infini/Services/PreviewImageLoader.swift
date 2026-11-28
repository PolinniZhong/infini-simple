import AppKit
import ImageIO

/// 预览大图加载器：在后台按「显示尺寸」降采样解码。
///
/// 为什么不能直接 `NSImage(contentsOf:)`：它只是懒加载，真正的解码发生在第一次绘制，
/// 也就是主线程首帧 —— 4000×3000 的图实测约 200ms，正好卡在「点开」那一下。
/// 这里用 `CGImageSource` 直接产出目标尺寸的位图（带 EXIF 方向），并缓存解码结果。
enum PreviewImageLoader {

    private static let cache: NSCache<NSURL, NSImage> = {
        let cache = NSCache<NSURL, NSImage>()
        cache.countLimit = 12
        cache.totalCostLimit = 320 * 1024 * 1024
        return cache
    }()

    /// - Parameter maxPixel: 目标最长边像素。窗口较长边 × 2 足够覆盖 100% 档在 Retina 上的显示。
    static func load(url: URL, maxPixel: CGFloat) -> NSImage? {
        if let cached = cache.object(forKey: url as NSURL) {
            return cached
        }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        let image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        cache.setObject(image, forKey: url as NSURL, cost: cg.width * cg.height * 4)
        return image
    }
}
