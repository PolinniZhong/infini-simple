import AppKit
import ImageIO
import CoreGraphics

/// 缩略图引擎：三级取用「内存 → 磁盘 → CGImageSource 生成」，再按「当前缩放档位」烘圆角。
///
/// 为什么不把圆角直接烘进磁盘缓存：
///   用户给的圆角是**按档位**的（25%→6px、50%→12px、100%→24px、150%/200%→32px），不是线性；
///   而 `clipShape` 在 NSScrollView magnification 下不生效（实测 150% 与 200% 的圆角洞面积仍在变大）。
///   因此磁盘只存**未倒角**的原图，显示时按档位在内存里裁一次（纯 CG 绘制，几毫秒）。
enum ThumbnailEngine {

    /// 默认圆角比例：12 / 300 = 4%。
    /// 25%→6px、50%→12px、100%→24px 都落在这条线性比例上。
    static let cornerRadiusRatio: CGFloat = 12.0 / 300.0

    /// 缩略图像素相对逻辑尺寸的倍率（@2x）。缓存、渲染、读取三处必须一致。
    static let renderScale: CGFloat = 2

    /// 已裁好圆角的变体缓存（key = url + 半径比例）。
    /// 25–100% 档共用同一比例，只有 150%/200% 两档会多出两个变体。
    /// 放大用的高清原始图缓存（key = url + 目标像素），只在 maxPixel > 基础档时使用。
    private static let largeCache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 120
        cache.totalCostLimit = 256 * 1024 * 1024
        return cache
    }()

    private static let variantCache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 800
        cache.totalCostLimit = 160 * 1024 * 1024
        return cache
    }()

    // MARK: - 对外：按档位取圆角缩略图

    /// 取缩略图并按 `radiusRatio`（圆角 / 图高）裁好四角。
    static func thumbnail(
        for url: URL,
        maxPixel: CGFloat = 320,
        radiusRatio: CGFloat = ThumbnailEngine.cornerRadiusRatio
    ) -> NSImage? {
        guard let raw = rawThumbnail(for: url, maxPixel: maxPixel) else { return nil }

        let key = "\(url.absoluteString)|\(Int(maxPixel))|\(Int((radiusRatio * 100_000).rounded()))" as NSString
        if let cached = variantCache.object(forKey: key) {
            return cached
        }
        guard let cg = raw.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return raw
        }
        let rounded = Self.rounded(cg, ratio: radiusRatio)
        let image = NSImage(cgImage: rounded, size: raw.size)
        variantCache.setObject(image, forKey: key, cost: rounded.width * rounded.height * 4)
        return image
    }

    // MARK: - 原始缩略图（未倒角）

    /// 未倒角缩略图：内存 → 磁盘 → 生成；都以 @2x 像素保存，逻辑尺寸为像素 / 2。
    static func rawThumbnail(for url: URL, maxPixel: CGFloat = 320) -> NSImage? {
        // 放大到超过基础档时，直接从原图解码到目标像素（读写固定尺寸缓存会拿到糊图）
        if maxPixel > 320 {
            let key = "\(url.absoluteString)|\(Int(maxPixel))" as NSString
            if let cached = largeCache.object(forKey: key) {
                return cached
            }
            if let image = decode(url: url, maxPixel: maxPixel) {
                largeCache.setObject(image, forKey: key, cost: Int(image.size.width * image.size.height * 4))
                return image
            }
            return nil
        }
        if let cached = ThumbnailCache.shared.image(for: url) {
            return cached
        }
        if let disk = DiskThumbnailCache.shared.image(for: url, maxPixel: maxPixel) {
            ThumbnailCache.shared.set(disk, for: url)
            return disk
        }
        guard let image = decode(url: url, maxPixel: maxPixel) else { return nil }
        ThumbnailCache.shared.set(image, for: url)
        if let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            DiskThumbnailCache.shared.store(cg, for: url, maxPixel: maxPixel)
        }
        return image
    }

    /// 从原图解码到「目标逻辑像素 × @2x」。
    private static func decode(url: URL, maxPixel: CGFloat) -> NSImage? {
        if FolderScanner.isMarkdownFile(url) {
            return MarkdownThumbnailRenderer.render(url: url, maxPixel: maxPixel)
        }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            // 目标像素 = 逻辑尺寸 × @2x，保证放大到 100% 档时不至于糊成一片
            kCGImageSourceThumbnailMaxPixelSize: maxPixel * renderScale,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        return NSImage(
            cgImage: cg,
            size: NSSize(width: CGFloat(cg.width) / renderScale, height: CGFloat(cg.height) / renderScale)
        )
    }

    /// 预热：把下一档的未倒角原图解到内存缓存（不返回给 UI，纯后台）。
    static func prefetch(_ url: URL, maxPixel: CGFloat) {
        guard maxPixel > 320 else { return }
        let key = "\(url.absoluteString)|\(Int(maxPixel))" as NSString
        if largeCache.object(forKey: key) != nil { return }
        if let image = decode(url: url, maxPixel: maxPixel) {
            largeCache.setObject(image, forKey: key, cost: Int(image.size.width * image.size.height * 4))
        }
    }

    // MARK: - 圆角裁切（纯 CoreGraphics，后台线程安全）

    /// 把圆角裁进像素，返回带透明四角的 CGImage。
    /// - Parameter ratio: 圆角半径 / 图片高度（例如 12/300 = 0.04）。
    /// - 不使用 NSGraphicsContext / lockFocus，因此可在后台线程调用。
    static func rounded(_ cg: CGImage, ratio: CGFloat = ThumbnailEngine.cornerRadiusRatio) -> CGImage {
        let pixelWidth = cg.width
        let pixelHeight = cg.height
        guard pixelWidth > 0, pixelHeight > 0 else { return cg }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let ctx = CGContext(
            data: nil,
            width: pixelWidth,
            height: pixelHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return cg
        }

        ctx.interpolationQuality = .high
        let rect = CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight)
        let radius = min(
            CGFloat(pixelHeight) * max(ratio, 0),
            CGFloat(min(pixelWidth, pixelHeight)) / 2
        )
        ctx.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
        ctx.clip()
        // 直接绘制：CGContext 的 draw(_:in:) 已按位图行序渲染，再翻转会得到 180° 倒图
        ctx.draw(cg, in: rect)
        return ctx.makeImage() ?? cg
    }
}


/// 空闲预热：画布静止一段时间后，为可见区预热下一档缩略图；
/// 有新的调度会取消上一次，避免与滚动抢资源。
actor ThumbnailPrefetcher {
    static let shared = ThumbnailPrefetcher()
    private var task: Task<Void, Never>?

    func schedule(_ jobs: [(URL, CGFloat)]) {
        task?.cancel()
        guard !jobs.isEmpty else { return }
        task = Task(priority: .background) {
            for (url, px) in jobs {
                if Task.isCancelled { return }
                ThumbnailEngine.prefetch(url, maxPixel: px)
                try? await Task.sleep(nanoseconds: 90_000_000)
            }
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
    }
}
