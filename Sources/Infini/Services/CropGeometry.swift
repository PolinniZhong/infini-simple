import CoreGraphics

/// 裁剪框的 8 个手柄。
enum CropHandle: String, CaseIterable, Identifiable {
    case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left

    var id: String { rawValue }

    var touchesLeft: Bool { self == .topLeft || self == .left || self == .bottomLeft }
    var touchesRight: Bool { self == .topRight || self == .right || self == .bottomRight }
    var touchesTop: Bool { self == .topLeft || self == .top || self == .topRight }
    var touchesBottom: Bool { self == .bottomLeft || self == .bottom || self == .bottomRight }
}

enum CropDragMode: Equatable {
    case none
    case move
    case handle(CropHandle)
    case new
}

/// 裁剪的纯数学：视口 fit、像素坐标映射、拖拽/缩放手柄、边界钳制。
/// 这一层不碰 SwiftUI / ImageIO，方便单独做像素级验证。
enum CropGeometry {

    /// 在可用区域里等比 fit 图片，居中。
    static func fittedRect(imageSize: CGSize, in available: CGSize, inset: CGFloat = 0) -> CGRect {
        let imageW = max(1, imageSize.width)
        let imageH = max(1, imageSize.height)
        let availableW = max(1, available.width - inset * 2)
        let availableH = max(1, available.height - inset * 2)
        let scale = min(availableW / imageW, availableH / imageH)
        let size = CGSize(width: imageW * scale, height: imageH * scale)
        return CGRect(
            x: (available.width - size.width) / 2,
            y: (available.height - size.height) / 2,
            width: size.width,
            height: size.height
        )
    }

    /// 原图像素 rect → 屏幕 rect。
    static func viewRect(crop: CGRect, imageRect: CGRect, imageSize: CGSize) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0 else { return .zero }
        let sx = imageRect.width / imageSize.width
        let sy = imageRect.height / imageSize.height
        return CGRect(
            x: imageRect.minX + crop.minX * sx,
            y: imageRect.minY + crop.minY * sy,
            width: crop.width * sx,
            height: crop.height * sy
        )
    }

    /// 屏幕 rect → 原图像素 rect。
    static func pixelRect(viewRect: CGRect, imageRect: CGRect, imageSize: CGSize) -> CGRect {
        guard imageRect.width > 0, imageRect.height > 0 else { return .zero }
        let sx = imageSize.width / imageRect.width
        let sy = imageSize.height / imageRect.height
        return CGRect(
            x: (viewRect.minX - imageRect.minX) * sx,
            y: (viewRect.minY - imageRect.minY) * sy,
            width: viewRect.width * sx,
            height: viewRect.height * sy
        )
    }

    /// 屏幕点 → 原图像素点。
    static func pixelPoint(_ point: CGPoint, imageRect: CGRect, imageSize: CGSize) -> CGPoint {
        guard imageRect.width > 0, imageRect.height > 0 else { return .zero }
        return CGPoint(
            x: (point.x - imageRect.minX) * imageSize.width / imageRect.width,
            y: (point.y - imageRect.minY) * imageSize.height / imageRect.height
        )
    }

    /// 保证裁剪框在图片内，且至少 minSize × minSize。
    static func clamp(_ rect: CGRect, in bounds: CGRect, minSize: CGFloat = 1) -> CGRect {
        let maxW = max(minSize, bounds.width)
        let maxH = max(minSize, bounds.height)
        let w = min(max(minSize, rect.width), maxW)
        let h = min(max(minSize, rect.height), maxH)
        let x = min(max(bounds.minX, rect.minX), bounds.maxX - w)
        let y = min(max(bounds.minY, rect.minY), bounds.maxY - h)
        return CGRect(x: x, y: y, width: w, height: h)
    }

    /// 落盘用的整数像素 rect：向外取整，再钳制。
    static func integral(_ rect: CGRect, in bounds: CGRect) -> CGRect {
        let minX = floor(rect.minX)
        let minY = floor(rect.minY)
        let maxX = ceil(rect.maxX)
        let maxY = ceil(rect.maxY)
        return clamp(CGRect(x: minX, y: minY, width: max(1, maxX - minX), height: max(1, maxY - minY)),
                     in: bounds)
    }

    /// 命中测试：角/边手柄优先，然后框内移动，最后框外新建。
    static func hitMode(at point: CGPoint, in box: CGRect, tolerance: CGFloat = 10) -> CropDragMode {
        let corners: [(CropHandle, CGPoint)] = [
            (.topLeft, CGPoint(x: box.minX, y: box.minY)),
            (.topRight, CGPoint(x: box.maxX, y: box.minY)),
            (.bottomRight, CGPoint(x: box.maxX, y: box.maxY)),
            (.bottomLeft, CGPoint(x: box.minX, y: box.maxY)),
        ]
        for (handle, corner) in corners {
            if abs(point.x - corner.x) <= tolerance, abs(point.y - corner.y) <= tolerance {
                return .handle(handle)
            }
        }
        if abs(point.x - box.minX) <= tolerance, point.y >= box.minY - tolerance, point.y <= box.maxY + tolerance {
            return .handle(.left)
        }
        if abs(point.x - box.maxX) <= tolerance, point.y >= box.minY - tolerance, point.y <= box.maxY + tolerance {
            return .handle(.right)
        }
        if abs(point.y - box.minY) <= tolerance, point.x >= box.minX - tolerance, point.x <= box.maxX + tolerance {
            return .handle(.top)
        }
        if abs(point.y - box.maxY) <= tolerance, point.x >= box.minX - tolerance, point.x <= box.maxX + tolerance {
            return .handle(.bottom)
        }
        if box.contains(point) { return .move }
        return .new
    }

    /// 拖手柄后的新 rect。aspect 非空时保持比例，锚点是对侧角/边。
    static func resized(_ rect: CGRect, handle: CropHandle, translation: CGSize,
                        in bounds: CGRect, aspect: CGFloat?) -> CGRect {
        var minX = rect.minX
        var maxX = rect.maxX
        var minY = rect.minY
        var maxY = rect.maxY

        if handle.touchesLeft { minX += translation.width }
        if handle.touchesRight { maxX += translation.width }
        if handle.touchesTop { minY += translation.height }
        if handle.touchesBottom { maxY += translation.height }

        if maxX - minX < 1 {
            if handle.touchesLeft { minX = maxX - 1 } else { maxX = minX + 1 }
        }
        if maxY - minY < 1 {
            if handle.touchesTop { minY = maxY - 1 } else { maxY = minY + 1 }
        }

        var result = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        guard let aspect, aspect > 0 else {
            return clamp(result, in: bounds)
        }

        let anchor = anchorPoint(for: handle, in: rect)
        if handle.touchesLeft || handle.touchesRight {
            var w = result.width
            var h = w / aspect
            if h > bounds.height { h = bounds.height; w = h * aspect }
            if w > bounds.width { w = bounds.width; h = w / aspect }

            let x = handle.touchesLeft ? anchor.x - w : anchor.x
            let y: CGFloat
            if handle.touchesTop {
                y = anchor.y - h
            } else if handle.touchesBottom {
                y = anchor.y
            } else {
                y = rect.midY - h / 2
            }
            result = CGRect(x: x, y: y, width: w, height: h)
        } else {
            var h = result.height
            var w = h * aspect
            if w > bounds.width { w = bounds.width; h = w / aspect }
            if h > bounds.height { h = bounds.height; w = h * aspect }

            let y = handle.touchesTop ? anchor.y - h : anchor.y
            let x = rect.midX - w / 2
            result = CGRect(x: x, y: y, width: w, height: h)
        }
        return clamp(result, in: bounds)
    }

    private static func anchorPoint(for handle: CropHandle, in rect: CGRect) -> CGPoint {
        let x: CGFloat
        if handle.touchesLeft {
            x = rect.maxX
        } else if handle.touchesRight {
            x = rect.minX
        } else {
            x = rect.midX
        }

        let y: CGFloat
        if handle.touchesTop {
            y = rect.maxY
        } else if handle.touchesBottom {
            y = rect.minY
        } else {
            y = rect.midY
        }
        return CGPoint(x: x, y: y)
    }
}
