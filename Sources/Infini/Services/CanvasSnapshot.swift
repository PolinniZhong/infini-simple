import AppKit
import CoreImage

/// 预览层的「背景模糊」底图。
///
/// 为什么不用 `NSVisualEffectView`：在本 App 的 SwiftUI 叠层里，它采样不到下层画布，
/// 会退化成一块不透明的灰 —— 而需求是「背后的画布被虚化、颜色透上来」。
/// 这里改成：抓一张画布可见区域的快照 → CoreImage 均匀高斯模糊 → 降饱和度 50%，
/// 再在预览层里以半透明填充压一层底色（浅色 #F6F6F6 30%），得到与设计稿一致的“透明模糊”。
///
/// 性能要点（实测）：
///   - 2x 抓图 + 主线程模糊 ≈ 254ms，肉眼就是「点开卡一下」；
///   - 改为 1x 抓图（像素少 4 倍）+ 模糊放后台线程，主线程只剩 ~20ms；
///   - 1x 图在屏幕上被放大 2 倍显示，模糊半径按同样比例减半以保持观感一致。
final class CanvasSnapshot {
    static let shared = CanvasSnapshot()

    /// 焦点屏的滚动视图（分屏后由 CanvasPane 持有；预览的模糊底图只取当前操作的那一屏）。
    @MainActor var scrollView: NSScrollView? { CanvasPanes.shared.focused.scrollView }

    private let context = CIContext(options: [.useSoftwareRenderer: false])

    /// 抓画布可见区域。`scale = 1` 表示按 1x 抓（预览底图足够，且快约 4 倍）。
    @MainActor
    func capture(scale: CGFloat = 1) -> (image: NSImage, scale: CGFloat)? {
        guard let scroll = scrollView,
              scroll.bounds.width > 1, scroll.bounds.height > 1 else { return nil }

        let pixelWidth = max(1, Int(scroll.bounds.width * scale))
        let pixelHeight = max(1, Int(scroll.bounds.height * scale))
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixelWidth,
            pixelsHigh: pixelHeight,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { return nil }

        rep.size = scroll.bounds.size
        scroll.cacheDisplay(in: scroll.bounds, to: rep)

        let image = NSImage(size: scroll.bounds.size)
        image.addRepresentation(rep)
        return (image, scale)
    }

    /// 均匀高斯模糊 + 降低饱和度。纯 CoreImage，可在后台线程调用。
    /// - Parameters:
    ///   - captureScale: 抓图倍率（1 = 1x）。
    ///   - blurRadius: 2x 基准下的半径；内部按 `captureScale` 折算。
    ///   - saturation: 饱和度，0.5 = 设计稿里的 50。
    func blurredBackdrop(
        _ image: NSImage,
        captureScale: CGFloat,
        blurRadius: CGFloat = CanvasSnapshot.defaultBlurRadius,
        saturation: CGFloat = 0.5
    ) -> NSImage? {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let input = CIImage(cgImage: cg)
        let extent = input.extent

        let radius = max(0, blurRadius) * (captureScale / 2)

        let blurred = input
            .clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: radius])
            .cropped(to: extent)

        let desaturated = blurred.applyingFilter("CIColorControls", parameters: [
            kCIInputSaturationKey: saturation
        ])

        guard let output = context.createCGImage(desaturated, from: extent) else { return nil }
        return NSImage(cgImage: output, size: image.size)
    }

    /// 高斯模糊半径（2x 基准）。初始 36 ≈ 18pt 观感；
    /// 用户反馈「模糊太大」，按要求减 90% → 3.6。
    /// 想临时微调可不重编译：
    ///   `defaults write com.canvasviewer.app backdropBlurRadius -float 12`
    static let defaultBlurRadius: CGFloat = 3.6
}
