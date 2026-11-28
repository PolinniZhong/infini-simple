import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// 全分辨率原图 + 元数据。CGImage 跨线程时需要显式声明：我们只读它，不并发修改。
struct CropSource: @unchecked Sendable {
    let cgImage: CGImage
    let properties: [CFString: Any]

    var pixelSize: CGSize {
        CGSize(width: cgImage.width, height: cgImage.height)
    }
}

/// 像素级裁剪与 PNG 写入。原则：只裁不缩放，不经过 NSImage 绘制，不产生插值。
enum ImageCropper {

    /// 按原图全分辨率加载，并应用 EXIF 方向。
    /// 这里用 ImageIO 的 thumbnail API 但把 maxPixel 设成原图最长边：
    /// 超过原图尺寸不会放大，等于原图时就是原像素；同时 `CreateThumbnailWithTransform`
    /// 会把 EXIF orientation 应用到像素，后续裁剪坐标全部是「正立图」的坐标。
    static func loadFull(url: URL) -> CropSource? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let props = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]) ?? [:]
        let rawWidth = (props[kCGImagePropertyPixelWidth] as? Int) ?? 0
        let rawHeight = (props[kCGImagePropertyPixelHeight] as? Int) ?? 0
        guard rawWidth > 0, rawHeight > 0 else { return nil }

        let maxPixel = max(rawWidth, rawHeight)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        return CropSource(cgImage: cg, properties: props)
    }

    /// 只做 CGImage 子区域，不缩放、不重绘；rect 会先转成整数像素并钳制。
    static func crop(_ source: CropSource, rect: CGRect) -> CGImage? {
        let pixels = pixelRect(rect, in: source.pixelSize)
        guard pixels.width >= 1, pixels.height >= 1 else { return nil }
        return source.cgImage.cropping(to: pixels)
    }

    /// 输出整数像素 rect：四舍五入到最近的像素，且不超出原图。
    /// 与 UI 里 `Int(width.rounded())` 的显示口径一致，避免「输入 800、落盘 801」。
    static func pixelRect(_ rect: CGRect, in size: CGSize) -> CGRect {
        let width = max(1, size.width)
        let height = max(1, size.height)
        var x = round(rect.minX)
        var y = round(rect.minY)
        x = min(max(0, x), width - 1)
        y = min(max(0, y), height - 1)
        let w = max(1, min(round(rect.width), width - x))
        let h = max(1, min(round(rect.height), height - y))
        return CGRect(x: x, y: y, width: w, height: h)
    }

    /// 同目录、不覆盖原图：
    /// - 比例裁剪：`原名_4x5.png`（只加比例，不重复加尺寸）；
    /// - 自定义尺寸：`原名_crop_800x800.png`。
    /// 重名一律加 -1。
    static func outputURL(for sourceURL: URL, size: CGSize, aspectLabel: String? = nil) -> URL {
        let folder = sourceURL.deletingLastPathComponent()
        let base = sourceURL.deletingPathExtension().lastPathComponent
        var stem = base
        if let aspectLabel, !aspectLabel.isEmpty {
            // macOS 文件名里 ":" 会被 Finder 显示成 "/"，统一用 x：4:5 → 4x5。
            stem += "_" + aspectLabel.replacingOccurrences(of: ":", with: "x")
        } else {
            stem += "_crop_\(Int(size.width.rounded()))x\(Int(size.height.rounded()))"
        }
        var candidate = folder.appendingPathComponent("\(stem).png")
        var index = 1
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = folder.appendingPathComponent("\(stem)-\(index).png")
            index += 1
        }
        return candidate
    }

    /// PNG 写入（无损）。保留源元数据/ICC；方向设为 1，因为像素已经正立。
    static func writePNG(_ image: CGImage, to url: URL, source: CropSource?) -> Bool {
        guard let destination = CGImageDestinationCreateWithURL(
            url as CFURL, UTType.png.identifier as CFString, 1, nil
        ) else { return false }

        var properties: [CFString: Any] = source?.properties ?? [:]
        properties[kCGImagePropertyOrientation] = 1
        properties[kCGImagePropertyPixelWidth] = image.width
        properties[kCGImagePropertyPixelHeight] = image.height
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        return CGImageDestinationFinalize(destination)
    }
}
