import SwiftUI
import AppKit
import CoreText

/// 标注工具。
enum AnnotationTool: String, CaseIterable, Identifiable {
    case rect
    case arrow
    case number

    var id: String { rawValue }

    var title: String {
        switch self {
        case .rect: return "矩形"
        case .arrow: return "箭头"
        case .number: return "序号"
        }
    }

    var symbol: String {
        switch self {
        case .rect: return "rectangle"
        case .arrow: return "arrow.up.right"
        case .number: return "1.circle"
        }
    }
}

/// 一条标注。坐标统一用 0–1 的归一化值（相对图片），这样窗口缩放、导出原图都能复用。
struct Annotation: Identifiable, Equatable {
    let id = UUID()
    var tool: AnnotationTool
    var start: CGPoint
    var end: CGPoint
    var number: Int = 0
}

// MARK: - 画布上的绘制

struct AnnotationCanvas: View {
    let annotations: [Annotation]
    let draft: Annotation?
    let pixelSize: CGSize
    let tool: AnnotationTool
    /// 正在编辑时接收拖拽/点击（归一化坐标）。
    var onDrag: ((Annotation, Bool) -> Void)?

    private let accent = Color(red: 1.0, green: 0.23, blue: 0.19)

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            ZStack {
                ForEach(annotations) { annotation in
                    shape(annotation, in: size)
                }
                if let draft {
                    shape(draft, in: size)
                }
            }
            .frame(width: size.width, height: size.height)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { value in
                        guard let onDrag else { return }
                        let start = normalized(value.startLocation, in: size)
                        let current = normalized(value.location, in: size)
                        onDrag(Annotation(tool: currentToolPlaceholder, start: start, end: current), false)
                    }
                    .onEnded { value in
                        guard let onDrag else { return }
                        let start = normalized(value.startLocation, in: size)
                        let end = normalized(value.location, in: size)
                        onDrag(Annotation(tool: currentToolPlaceholder, start: start, end: end), true)
                    }
            )
            .simultaneousGesture(
                // 序号是「点一下」，不是拖拽
                SpatialTapGesture()
                    .onEnded { value in
                        guard tool == .number, let onDrag else { return }
                        let point = normalized(value.location, in: size)
                        onDrag(Annotation(tool: .number, start: point, end: point), true)
                    }
            )
        }
    }

    /// 拖拽时先给一个占位工具，真正的工具由外层在 onDrag 里按当前选择覆盖。
    private var currentToolPlaceholder: AnnotationTool { .rect }

    private func normalized(_ point: CGPoint, in size: CGSize) -> CGPoint {
        guard size.width > 0, size.height > 0 else { return .zero }
        return CGPoint(
            x: min(max(point.x / size.width, 0), 1),
            y: min(max(point.y / size.height, 0), 1)
        )
    }

    @ViewBuilder
    private func shape(_ annotation: Annotation, in size: CGSize) -> some View {
        let rect = CGRect(
            x: min(annotation.start.x, annotation.end.x) * size.width,
            y: min(annotation.start.y, annotation.end.y) * size.height,
            width: abs(annotation.end.x - annotation.start.x) * size.width,
            height: abs(annotation.end.y - annotation.start.y) * size.height
        )
        let lineWidth: CGFloat = 3

        switch annotation.tool {
        case .rect:
            Rectangle()
                .stroke(accent, lineWidth: lineWidth)
                .frame(width: max(rect.width, 2), height: max(rect.height, 2))
                .position(x: rect.midX, y: rect.midY)

        case .arrow:
            let start = CGPoint(x: annotation.start.x * size.width, y: annotation.start.y * size.height)
            let end = CGPoint(x: annotation.end.x * size.width, y: annotation.end.y * size.height)
            ArrowShape(start: start, end: end, lineWidth: lineWidth)
                .stroke(accent, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))

        case .number:
            let point = CGPoint(x: annotation.start.x * size.width, y: annotation.start.y * size.height)
            ZStack {
                Circle().fill(accent)
                Text("\(annotation.number)")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.white)
            }
            .frame(width: 22, height: 22)
            .position(point)
        }
    }
}

/// 箭头（线 + 两条箭头边）。
struct ArrowShape: Shape {
    var start: CGPoint
    var end: CGPoint
    var lineWidth: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: start)
        path.addLine(to: end)

        let angle = atan2(end.y - start.y, end.x - start.x)
        let head: CGFloat = max(10, lineWidth * 4)
        let spread: CGFloat = .pi / 7
        let left = CGPoint(x: end.x - head * cos(angle - spread), y: end.y - head * sin(angle - spread))
        let right = CGPoint(x: end.x - head * cos(angle + spread), y: end.y - head * sin(angle + spread))
        path.move(to: end)
        path.addLine(to: left)
        path.move(to: end)
        path.addLine(to: right)
        return path
    }
}

// MARK: - 导出：把标注画进原图

enum AnnotationRenderer {
    /// 按原图（最长边不超过 maxPixel）渲染标注，返回可发送的图片。
    static func render(url: URL, annotations: [Annotation], maxPixel: CGFloat = 3200) -> NSImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: maxPixel,
                  kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary) else { return nil }

        let width = CGFloat(cg.width)
        let height = CGFloat(cg.height)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let ctx = CGContext(
            data: nil,
            width: Int(width),
            height: Int(height),
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else { return nil }

        ctx.interpolationQuality = .high
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))

        let red = CGColor(red: 1.0, green: 0.23, blue: 0.19, alpha: 1)
        let lineWidth = max(3, width / 420)
        ctx.setStrokeColor(red)
        ctx.setFillColor(red)
        ctx.setLineWidth(lineWidth)
        ctx.setLineCap(.round)

        for annotation in annotations {
            // CoreText 画字会改图形状态（填充色等），每条标注都先存/取一次，避免串色
            ctx.saveGState()
            defer { ctx.restoreGState() }
            ctx.setStrokeColor(red)
            ctx.setFillColor(red)
            ctx.setLineWidth(lineWidth)
            ctx.setLineCap(.round)

            // 归一化 y 从上往下，CGContext 原点在左下，翻一下
            let x1 = annotation.start.x * width
            let y1 = (1 - annotation.start.y) * height
            let x2 = annotation.end.x * width
            let y2 = (1 - annotation.end.y) * height

            switch annotation.tool {
            case .rect:
                let rect = CGRect(x: min(x1, x2), y: min(y1, y2), width: abs(x2 - x1), height: abs(y2 - y1))
                ctx.stroke(rect)

            case .arrow:
                ctx.beginPath()
                ctx.move(to: CGPoint(x: x1, y: y1))
                ctx.addLine(to: CGPoint(x: x2, y: y2))
                let angle = atan2(y2 - y1, x2 - x1)
                let head = max(12, lineWidth * 4)
                let spread = CGFloat.pi / 7
                ctx.move(to: CGPoint(x: x2, y: y2))
                ctx.addLine(to: CGPoint(x: x2 - head * cos(angle - spread), y: y2 - head * sin(angle - spread)))
                ctx.move(to: CGPoint(x: x2, y: y2))
                ctx.addLine(to: CGPoint(x: x2 - head * cos(angle + spread), y: y2 - head * sin(angle + spread)))
                ctx.strokePath()

            case .number:
                let radius = max(14, width / 70)
                ctx.fillEllipse(in: CGRect(x: x1 - radius, y: y1 - radius, width: radius * 2, height: radius * 2))
                ctx.saveGState()
                drawNumber(annotation.number, at: CGPoint(x: x1, y: y1), radius: radius, in: ctx)
                ctx.restoreGState()
            }
        }

        guard let out = ctx.makeImage() else { return nil }
        return NSImage(cgImage: out, size: NSSize(width: width, height: height))
    }

    private static func drawNumber(_ number: Int, at center: CGPoint, radius: CGFloat, in ctx: CGContext) {
        let font = CTFontCreateWithName("SFPro-Bold" as CFString, radius * 1.15, nil)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: CGColor(gray: 1, alpha: 1)
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: "\(number)", attributes: attributes))
        let bounds = CTLineGetBoundsWithOptions(line, .useOpticalBounds)
        ctx.textMatrix = .identity
        ctx.textPosition = CGPoint(x: center.x - bounds.width / 2 - bounds.minX,
                                   y: center.y - bounds.height / 2 - bounds.minY)
        CTLineDraw(line, ctx)
    }
}
