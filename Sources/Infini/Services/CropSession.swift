import SwiftUI
import CoreGraphics

/// 一次裁剪会话：只持有「原图像素坐标」的裁剪框，显示层自己做坐标映射。
/// 保存时重新用全分辨率 CGImage 裁，不依赖预览的 2880px 降采样图。

/// 跨图复用的裁剪配方：归一化裁剪框 + 锁定比例。
/// 换到不同尺寸的图时按相对位置套用，再按比例/边界修正。
struct CropRecipe {
    let normalizedRect: CGRect
    let aspect: CGFloat?
    /// 比例预设的名字（"4:5"），只用于输出文件名；自定义像素尺寸时为 nil。
    let aspectLabel: String?
}

@MainActor
final class CropSession: ObservableObject {
    let sourceURL: URL

    @Published private(set) var pixelSize: CGSize
    @Published private(set) var isLoading = true
    @Published private(set) var isReady = false
    @Published private(set) var isSaving = false
    @Published private(set) var cropRect: CGRect
    @Published private(set) var lockedAspect: CGFloat?
    /// 比例预设计（"4:5"）。自由裁剪 / 像素尺寸预设时为 nil，不写进文件名。
    @Published private(set) var aspectLabel: String?
    @Published var errorMessage: String?

    private var source: CropSource?

    init(url: URL, pixelSize: CGSize) {
        self.sourceURL = url
        let safe = pixelSize.width >= 1 && pixelSize.height >= 1
            ? pixelSize
            : CGSize(width: 1, height: 1)
        self.pixelSize = safe
        self.cropRect = CGRect(origin: .zero, size: safe)
    }

    var recipe: CropRecipe {
        let w = max(1, pixelSize.width)
        let h = max(1, pixelSize.height)
        return CropRecipe(
            normalizedRect: CGRect(x: cropRect.minX / w,
                                   y: cropRect.minY / h,
                                   width: cropRect.width / w,
                                   height: cropRect.height / h),
            aspect: lockedAspect,
            aspectLabel: aspectLabel
        )
    }

    /// 套用另一张图上的裁剪配方；归一化位置不变，按比例/源图边界修正。
    func apply(_ recipe: CropRecipe) {
        lockedAspect = recipe.aspect
        aspectLabel = recipe.aspectLabel
        let r = recipe.normalizedRect
        let rect = CGRect(x: r.minX * pixelSize.width,
                          y: r.minY * pixelSize.height,
                          width: r.width * pixelSize.width,
                          height: r.height * pixelSize.height)
        setCrop(rect)
        if let aspect = recipe.aspect, aspect > 0 {
            applyAspect(aspect)
        }
    }

    var outputSize: CGSize {
        let r = ImageCropper.pixelRect(cropRect, in: pixelSize)
        return CGSize(width: max(1, r.width), height: max(1, r.height))
    }

    func load() async {
        guard source == nil else { return }
        isLoading = true
        let url = sourceURL
        let loaded = await Task.detached(priority: .userInitiated) {
            ImageCropper.loadFull(url: url)
        }.value

        guard let loaded else {
            isLoading = false
            errorMessage = "无法读取原图，裁剪不可用。"
            return
        }
        source = loaded

        // EXIF 方向可能让宽高互换；以实际正立像素为准。
        if loaded.pixelSize != pixelSize {
            pixelSize = loaded.pixelSize
            cropRect = CGRect(origin: .zero, size: pixelSize)
        }
        isLoading = false
        isReady = true
    }

    func reset() {
        cropRect = CGRect(origin: .zero, size: pixelSize)
    }

    func setCrop(_ rect: CGRect) {
        cropRect = CropGeometry.clamp(rect, in: CGRect(origin: .zero, size: pixelSize))
    }

    func normalizeCrop() {
        cropRect = ImageCropper.pixelRect(cropRect, in: pixelSize)
    }

    func setWidth(_ value: CGFloat) {
        let width = min(max(1, value), pixelSize.width)
        var height = cropRect.height
        if let aspect = lockedAspect, aspect > 0 {
            height = width / aspect
            if height > pixelSize.height {
                height = pixelSize.height
                return setWidth(pixelSize.height * aspect)
            }
        }
        let rect = CGRect(x: cropRect.midX - width / 2,
                          y: cropRect.midY - height / 2,
                          width: width, height: height)
        setCrop(rect)
    }

    func setHeight(_ value: CGFloat) {
        let height = min(max(1, value), pixelSize.height)
        var width = cropRect.width
        if let aspect = lockedAspect, aspect > 0 {
            width = height * aspect
            if width > pixelSize.width {
                return setHeight(pixelSize.width / aspect)
            }
        }
        let rect = CGRect(x: cropRect.midX - width / 2,
                          y: cropRect.midY - height / 2,
                          width: width, height: height)
        setCrop(rect)
    }

    /// nil = 自由；非空 = 锁定比例。
    func applyAspect(_ aspect: CGFloat?, label: String? = nil) {
        lockedAspect = aspect
        aspectLabel = aspect == nil ? nil : label
        guard let aspect, aspect > 0 else { return }
        var width = min(cropRect.width, pixelSize.width, pixelSize.height * aspect)
        var height = width / aspect
        if height > pixelSize.height {
            height = pixelSize.height
            width = height * aspect
        }
        let rect = CGRect(x: cropRect.midX - width / 2,
                          y: cropRect.midY - height / 2,
                          width: width, height: height)
        setCrop(rect)
    }

    func toggleAspectLock() {
        if lockedAspect != nil {
            lockedAspect = nil
            aspectLabel = nil
        } else if cropRect.height > 0 {
            lockedAspect = cropRect.width / cropRect.height
            aspectLabel = nil
        }
    }

    func nudge(dx: CGFloat, dy: CGFloat) {
        setCrop(cropRect.offsetBy(dx: dx, dy: dy))
    }

    /// 裁剪框旋转 90°：宽高互换。2:3 → 3:2，3:4 → 4:3。
    /// 注意这不是「2:3 → 3:4」；3:4 是另一个预设。
    func rotateCrop() {
        let old = cropRect
        let width = old.height
        let height = old.width
        if let aspect = lockedAspect, aspect > 0 {
            lockedAspect = 1 / aspect
        }
        if let label = aspectLabel {
            let parts = label.split(separator: ":")
            if parts.count == 2 { aspectLabel = "\(parts[1]):\(parts[0])" }
        }
        setCrop(CGRect(x: old.midX - width / 2,
                       y: old.midY - height / 2,
                       width: width, height: height))
    }

    /// 电商像素尺寸预设：按目标 W/H 设裁剪窗口；源图不足时等比 clamp。
    func applySize(width targetWidth: CGFloat, height targetHeight: CGFloat) {
        guard targetWidth > 0, targetHeight > 0 else { return }
        let ratio = targetWidth / targetHeight
        lockedAspect = ratio
        aspectLabel = nil
        var width = min(targetWidth, pixelSize.width)
        var height = width / ratio
        if height > pixelSize.height {
            height = pixelSize.height
            width = height * ratio
        }
        setCrop(CGRect(x: cropRect.midX - width / 2,
                       y: cropRect.midY - height / 2,
                       width: width, height: height))
    }

    func save() async -> URL? {
        guard let source else {
            errorMessage = "原图还没加载完。"
            return nil
        }
        let pixels = ImageCropper.pixelRect(cropRect, in: source.pixelSize)
        guard let cropped = ImageCropper.crop(source, rect: pixels) else {
            errorMessage = "裁剪失败：区域无效。"
            return nil
        }
        let url = ImageCropper.outputURL(for: sourceURL,
                                         size: CGSize(width: cropped.width, height: cropped.height),
                                         aspectLabel: aspectLabel)
        isSaving = true
        defer { isSaving = false }

        let output = CropSource(cgImage: cropped, properties: source.properties)
        let ok = await Task.detached(priority: .userInitiated) {
            ImageCropper.writePNG(output.cgImage, to: url, source: output)
        }.value

        guard ok else {
            errorMessage = "写入 PNG 失败，请检查文件夹权限。"
            return nil
        }
        return url
    }
}
