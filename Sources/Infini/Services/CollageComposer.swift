import AppKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// 把多张图拼成一张「白底单行」：按传入顺序从左到右、等高、圆角、无序号。
///
/// 场景：挑完一批图后，按当前选中顺序拼成一张白底联系表，直接导出到本地或发给同事。
/// 全程 CoreGraphics，可在后台线程执行；不修改原文件。
///
/// 尺寸规则：
/// - 总宽上限按张数分档：1–3 张 4000px、4–5 张 8000px、6–9 张 15000px；
/// - **不设行高上限**，高度跟随所选图片的最高一张（清晰度优先；宽度上限仍会约束 6–9 张的超宽图）；
/// - 只有总宽超过该档上限时，才把整行等比缩小，保持单行等高。
///
/// 性能：先用 ImageIO 只读元数据算布局，再逐张解到「最终输出尺寸」并画完即释放；
/// 不读原图全分辨率，峰值只保留一张中间图。
enum CollageComposer {

    /// 一次最多拼 9 张，和右键菜单里的张数上限一致。
    static let maxImages = 9

    /// 仅用于元数据缺失时的兜底解码；正常路径不封顶行高。
    private static let metadataFallbackEdge: CGFloat = 4000

    private struct Entry {
        let url: URL
        let aspect: CGFloat       // 宽 / 高
        let pixelHeight: CGFloat  // 显示方向上的像素高
    }

    private struct Meta {
        let aspect: CGFloat
        let pixelHeight: CGFloat
    }

    /// 生成白底单行拼图。返回 nil 表示一张都读不出来。
    ///
    /// - Parameters:
    ///   - gap: 图与图之间的白缝，默认 40。
    ///   - padding: 四周白边，默认 40。
    ///   - cornerRadius: 图片圆角，默认 24。
    static func makeRow(
        urls: [URL],
        gap: CGFloat = 40,
        padding: CGFloat = 40,
        cornerRadius: CGFloat = 24
    ) -> CGImage? {
        let inputs: [Entry] = urls.prefix(maxImages).compactMap { url in
            guard let meta = imageMeta(of: url) else { return nil }
            return Entry(url: url, aspect: meta.aspect, pixelHeight: meta.pixelHeight)
        }
        guard !inputs.isEmpty else { return nil }

        let gap = max(0, gap)
        let padding = max(0, padding)
        // 高度跟着最高的一张走；不设固定行高，也不封顶（清晰度优先）。
        let baseHeight = max(1, inputs.map(\.pixelHeight).max() ?? 0)
        let naturalWidths = inputs.map { baseHeight * $0.aspect }
        let naturalWidth = padding * 2
            + naturalWidths.reduce(0, +)
            + gap * CGFloat(max(0, inputs.count - 1))

        // 只做上限，不把宽度当目标：没超上限时保留图片的自然高度。
        let widthCap = maxWidth(for: inputs.count)
        let scale = min(1, widthCap / max(1, naturalWidth))
        let finalRowHeight = (baseHeight * scale).rounded()
        let finalGap = gap * scale
        let finalPadding = padding * scale
        var finalWidths = naturalWidths.map { ($0 * scale).rounded() }
        var finalWidth = Int((finalPadding * 2
            + finalWidths.reduce(0, +)
            + finalGap * CGFloat(max(0, inputs.count - 1))).rounded(.up))
        // 逐项 rounded 后可能比上限多 1px：把溢出的 1px 从最后一张扣掉，保证「≤ 上限」严格成立。
        let capInt = Int(widthCap)
        if finalWidth > capInt, let last = finalWidths.indices.last {
            finalWidths[last] = max(1, finalWidths[last] - CGFloat(finalWidth - capInt))
            finalWidth = capInt
        }
        let finalHeight = Int((finalPadding * 2 + finalRowHeight).rounded(.up))
        let radius = min(cornerRadius * scale, finalRowHeight / 2)

        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.noneSkipLast.rawValue
            | CGBitmapInfo.byteOrder32Little.rawValue
        guard let ctx = CGContext(
            data: nil,
            width: max(1, finalWidth),
            height: max(1, finalHeight),
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else { return nil }

        ctx.interpolationQuality = .high
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: finalWidth, height: finalHeight))

        var x = finalPadding
        for (index, entry) in inputs.enumerated() {
            let width = finalWidths[index]
            let rect = CGRect(x: x, y: finalPadding, width: width, height: finalRowHeight)
            // 按最终输出尺寸取图：不再解原图全分辨率，也不做无意义的超大中间图。
            let targetLongEdge = max(finalRowHeight, width)
            autoreleasepool {
                guard let image = load(entry.url, maxPixel: targetLongEdge) else { return }
                ctx.saveGState()
                ctx.addPath(CGPath(roundedRect: rect,
                                   cornerWidth: radius,
                                   cornerHeight: radius,
                                   transform: nil))
                ctx.clip()
                ctx.draw(image, in: rect)
                ctx.restoreGState()
            }
            x += width + finalGap
        }

        return ctx.makeImage()
    }

    /// 总宽上限：1–3 张 4000、4–5 张 8000、6–9 张 15000。
    /// 3 和 5 落在两段交界，取更保守的小档。
    private static func maxWidth(for count: Int) -> CGFloat {
        switch count {
        case 1...3: return 4000
        case 4...5: return 8000
        default:    return 15000
        }
    }

    /// PNG 数据（复制到剪贴板用）。
    static func pngData(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }

    /// 把拼图写到本地：按扩展名选格式，PNG 无损、JPEG 0.95（几乎无损，仍然比 PNG 小很多）。
    static func write(_ image: CGImage, to url: URL) throws {
        if url.pathExtension.lowercased() == "png" {
            try writePNG(image, to: url)
        } else {
            try writeJPEG(image, to: url)
        }
    }

    /// 把拼图写成 PNG 文件（导出到本地用）。
    static func writePNG(_ image: CGImage, to url: URL) throws {
        guard let destination = CGImageDestinationCreateWithURL(
            url as CFURL,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            throw CollageError.writeFailed
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw CollageError.writeFailed
        }
    }

    /// 把拼图写成 JPEG 文件（默认导出格式：比 PNG 小很多）。
    static func writeJPEG(_ image: CGImage, to url: URL) throws {
        guard let destination = CGImageDestinationCreateWithURL(
            url as CFURL,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            throw CollageError.writeFailed
        }
        let properties: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: 0.95
        ]
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw CollageError.writeFailed
        }
    }

    /// 只读元数据算宽高（不解码）；元数据缺失时才退回一次小图解码。
    private static func imageMeta(of url: URL) -> Meta? {
        if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
           let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] {
            let pixelWidth = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue ?? 0
            let pixelHeight = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue ?? 0
            let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
            // 5–8 表示 EXIF 旋转 90°/270°，显示宽高要对调。
            let rotated = (5...8).contains(orientation)
            let width = rotated ? pixelHeight : pixelWidth
            let height = rotated ? pixelWidth : pixelHeight
            if width > 0, height > 0 {
                return Meta(aspect: CGFloat(width / height), pixelHeight: CGFloat(height))
            }
        }
        guard let image = load(url, maxPixel: metadataFallbackEdge), image.height > 0 else { return nil }
        return Meta(aspect: CGFloat(image.width) / CGFloat(image.height),
                    pixelHeight: CGFloat(image.height))
    }

    private static func load(_ url: URL, maxPixel: CGFloat) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, maxPixel),
            // 一次性拼图不需要 ImageIO 把解码结果再缓存一份；省内存。
            kCGImageSourceShouldCache: false
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}

enum CollageError: LocalizedError {
    case writeFailed

    var errorDescription: String? {
        switch self {
        case .writeFailed: return "拼图写入失败"
        }
    }
}
