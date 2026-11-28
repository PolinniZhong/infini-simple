import SwiftUI
import AppKit
import CoreGraphics

/// 直接盖在「当前预览图」上的裁剪层：不换背景、不另起黑屏。
/// 所有坐标都是图片局部坐标（0…显示宽高），再按原图像素比例换算。
struct CropOverlayView: View {
    @ObservedObject var session: CropSession

    @State private var dragStart: CGPoint?
    @State private var dragStartCrop: CGRect?
    @State private var dragMode: CropDragMode = .none
    /// 拖动中的本地裁剪框：不每帧写回 CropSession，避免 W/H/状态条整页重排。
    @State private var liveCrop: CGRect?

    /// 裁剪手柄用的高亮蓝：系统 accent 的饱和度/亮度各 +25%，和黑色边框拉开。
    private var handleColor: Color {
        guard let base = NSColor.controlAccentColor.usingColorSpace(.sRGB) else {
            return Color(nsColor: .systemBlue)
        }
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 1
        base.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        return Color(nsColor: NSColor(hue: h,
                                     saturation: min(1, s * 1.25),
                                     brightness: min(1, b * 1.25),
                                     alpha: 1))
    }

    var body: some View {
        GeometryReader { proxy in
            let imageRect = CGRect(origin: .zero, size: proxy.size)
            let shownCrop = liveCrop ?? session.cropRect
            let box = CropGeometry.viewRect(crop: shownCrop,
                                            imageRect: imageRect,
                                            imageSize: session.pixelSize)
            ZStack(alignment: .topLeading) {
                // 图片外压暗（只在图片范围内；预览本身的模糊底不动）
                Path { path in
                    path.addRect(imageRect)
                    path.addRect(box)
                }
                .fill(Color.black.opacity(0.55), style: FillStyle(eoFill: true))
                .allowsHitTesting(false)

                // 黑底 + 白线：亮图/暗图都能看见裁剪框。
                Rectangle()
                    .strokeBorder(Color.black.opacity(0.45), lineWidth: 3)
                    .frame(width: box.width, height: box.height)
                    .position(x: box.midX, y: box.midY)
                    .allowsHitTesting(false)
                Rectangle()
                    .strokeBorder(Color.white.opacity(0.95), lineWidth: 1.2)
                    .frame(width: box.width, height: box.height)
                    .position(x: box.midX, y: box.midY)
                    .allowsHitTesting(false)

                Path { path in
                    for index in 1...2 {
                        let x = box.minX + box.width * CGFloat(index) / 3
                        path.move(to: CGPoint(x: x, y: box.minY))
                        path.addLine(to: CGPoint(x: x, y: box.maxY))
                        let y = box.minY + box.height * CGFloat(index) / 3
                        path.move(to: CGPoint(x: box.minX, y: y))
                        path.addLine(to: CGPoint(x: box.maxX, y: y))
                    }
                }
                .stroke(Color.white.opacity(0.35), lineWidth: 0.5)
                .allowsHitTesting(false)

                // 四角：L 形直角；四边中点：沿边方向的长方形。
                Path { path in
                    let len: CGFloat = 14
                    // topLeft
                    path.move(to: CGPoint(x: box.minX, y: box.minY + len))
                    path.addLine(to: CGPoint(x: box.minX, y: box.minY))
                    path.addLine(to: CGPoint(x: box.minX + len, y: box.minY))
                    // topRight
                    path.move(to: CGPoint(x: box.maxX - len, y: box.minY))
                    path.addLine(to: CGPoint(x: box.maxX, y: box.minY))
                    path.addLine(to: CGPoint(x: box.maxX, y: box.minY + len))
                    // bottomRight
                    path.move(to: CGPoint(x: box.maxX, y: box.maxY - len))
                    path.addLine(to: CGPoint(x: box.maxX, y: box.maxY))
                    path.addLine(to: CGPoint(x: box.maxX - len, y: box.maxY))
                    // bottomLeft
                    path.move(to: CGPoint(x: box.minX + len, y: box.maxY))
                    path.addLine(to: CGPoint(x: box.minX, y: box.maxY))
                    path.addLine(to: CGPoint(x: box.minX, y: box.maxY - len))
                }
                .stroke(handleColor,
                        style: StrokeStyle(lineWidth: 3, lineCap: .square, lineJoin: .miter))
                .shadow(color: .black.opacity(0.3), radius: 1, y: 0.5)
                .allowsHitTesting(false)

                ForEach([CropHandle.top, .bottom, .left, .right]) { handle in
                    let horizontal = handle == .top || handle == .bottom
                    Rectangle()
                        .fill(handleColor)
                        .frame(width: horizontal ? 14 : 4,
                               height: horizontal ? 4 : 14)
                        .position(handlePoint(handle, in: box))
                        .shadow(color: .black.opacity(0.25), radius: 1, y: 0.5)
                        .allowsHitTesting(false)
                }

                Rectangle()
                    .fill(Color.clear)
                    .contentShape(Rectangle())
                    .frame(width: imageRect.width, height: imageRect.height)
                    .gesture(dragGesture(imageRect: imageRect))
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
    }

    private func handlePoint(_ handle: CropHandle, in box: CGRect) -> CGPoint {
        switch handle {
        case .topLeft: return CGPoint(x: box.minX, y: box.minY)
        case .top: return CGPoint(x: box.midX, y: box.minY)
        case .topRight: return CGPoint(x: box.maxX, y: box.minY)
        case .right: return CGPoint(x: box.maxX, y: box.midY)
        case .bottomRight: return CGPoint(x: box.maxX, y: box.maxY)
        case .bottom: return CGPoint(x: box.midX, y: box.maxY)
        case .bottomLeft: return CGPoint(x: box.minX, y: box.maxY)
        case .left: return CGPoint(x: box.minX, y: box.midY)
        }
    }

    private func dragGesture(imageRect: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 1)
            .onChanged { value in
                let bounds = CGRect(origin: .zero, size: session.pixelSize)
                if dragStart == nil {
                    dragStart = value.startLocation
                    dragStartCrop = session.cropRect
                    liveCrop = session.cropRect
                    let box = CropGeometry.viewRect(crop: session.cropRect,
                                                    imageRect: imageRect,
                                                    imageSize: session.pixelSize)
                    dragMode = CropGeometry.hitMode(at: value.startLocation, in: box)
                }
                guard let startCrop = dragStartCrop, let start = dragStart else { return }

                let scaleX = session.pixelSize.width / max(1, imageRect.width)
                let scaleY = session.pixelSize.height / max(1, imageRect.height)
                let translation = CGSize(width: value.translation.width * scaleX,
                                         height: value.translation.height * scaleY)

                switch dragMode {
                case .move:
                    liveCrop = CropGeometry.clamp(
                        startCrop.offsetBy(dx: translation.width, dy: translation.height),
                        in: bounds)
                case .handle(let handle):
                    liveCrop = CropGeometry.resized(startCrop, handle: handle,
                                                    translation: translation,
                                                    in: bounds,
                                                    aspect: session.lockedAspect)
                case .new:
                    // 单击（不是拖）不重置裁剪框。
                    guard abs(value.translation.width) >= 3 || abs(value.translation.height) >= 3 else { return }
                    let startPixel = CropGeometry.pixelPoint(start, imageRect: imageRect,
                                                             imageSize: session.pixelSize)
                    let currentPixel = CropGeometry.pixelPoint(value.location, imageRect: imageRect,
                                                               imageSize: session.pixelSize)
                    let rect = CGRect(x: min(startPixel.x, currentPixel.x),
                                      y: min(startPixel.y, currentPixel.y),
                                      width: abs(currentPixel.x - startPixel.x),
                                      height: abs(currentPixel.y - startPixel.y))
                    liveCrop = CropGeometry.clamp(rect, in: bounds, minSize: 8)
                case .none:
                    break
                }
            }
            .onEnded { _ in
                if let liveCrop {
                    session.setCrop(liveCrop)
                    session.normalizeCrop()
                }
                self.liveCrop = nil
                dragStart = nil
                dragStartCrop = nil
                dragMode = .none
            }
    }
}

/// 裁剪控制条：贴在当前预览图底部，不再另起全屏黑底。
struct CropControlBar: View {
    @ObservedObject var session: CropSession
    /// 当前预览显示宽 / 原图像素宽；只用于状态说明，不参与裁剪计算。
    let previewScale: CGFloat
    let isBatchCrop: Bool
    /// 当前 tab 根目录：用来显示「保存到哪个目录」，二级目录时要明确标出
    var rootFolder: URL?
    let onCancel: () -> Void
    let onSaved: (URL) -> Void

    /// 输出目录相对当前 tab 的路径描述。
    private var destination: (text: String, help: String, isNested: Bool) {
        guard let rootFolder else {
            return ("保存到原图同目录", session.sourceURL.deletingLastPathComponent().path, false)
        }
        let relative = LibraryViewModel.relativePath(of: session.sourceURL, in: rootFolder)
        let dir = (relative as NSString).deletingLastPathComponent
        let depth = dir.split(separator: "/").count
        if depth == 0 {
            return ("保存到根目录", session.sourceURL.deletingLastPathComponent().path, false)
        }
        if depth == 1 {
            return ("保存到：\(dir)/", session.sourceURL.deletingLastPathComponent().path, false)
        }
        return ("保存到子目录：\(dir)/", session.sourceURL.deletingLastPathComponent().path, true)
    }

    @State private var isSaving = false
    @State private var errorMessage: String?
    @State private var didAutoSave = false

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                Button("重置") { session.reset() }
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.75))
                    .help("恢复整张原图")

                sizeField(label: "W", value: widthBinding)
                Text("×").foregroundStyle(.white.opacity(0.5))
                sizeField(label: "H", value: heightBinding)

                Button {
                    session.toggleAspectLock()
                } label: {
                    Image(systemName: session.lockedAspect == nil ? "lock.open" : "lock.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.85))
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .help(session.lockedAspect == nil ? "锁定当前比例" : "解除比例锁定")

                Button {
                    session.rotateCrop()
                } label: {
                    Image(systemName: "rotate.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.85))
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .help("旋转裁剪框（宽高互换；2:3 → 3:2）")

                Divider().frame(height: 16).overlay(Color.white.opacity(0.18)).padding(.horizontal, 1)

                presetButton("原始", ratio: session.pixelSize.width / max(1, session.pixelSize.height))
                presetButton("1:1", ratio: 1)
                presetButton("4:5", ratio: 4.0 / 5.0)
                presetButton("3:4", ratio: 3.0 / 4.0)
                presetButton("2:3", ratio: 2.0 / 3.0)
                presetButton("9:16", ratio: 9.0 / 16.0)

                Menu {
                    ForEach(CropSizePreset.all) { preset in
                        Button("\(preset.title) · \(preset.width)×\(preset.height)") {
                            session.applySize(width: CGFloat(preset.width), height: CGFloat(preset.height))
                        }
                    }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "shippingbox")
                        Text("电商")
                    }
                    .font(.system(size: 11.5, weight: .regular))
                    .foregroundStyle(.white.opacity(0.75))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .tint(.white)
                .fixedSize()
                .help("Amazon 主图 / A+ 常用像素尺寸；源图不足时按最大可用尺寸")

                // 不再用弹性 Spacer：控制条按内容收窄，右侧不留一大块空区。
                Color.clear.frame(width: 8, height: 1)

                HStack(spacing: 16) {
                    Button("取消", action: onCancel)
                        .buttonStyle(.plain)
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.8))
                        .help("取消裁剪（Esc）")

                    Button {
                        save()
                    } label: {
                        Group {
                            if isSaving {
                                ProgressView().controlSize(.small)
                            } else {
                                Text("保存")
                                    .font(.system(size: 12, weight: .semibold))
                            }
                        }
                        .frame(width: 64, height: 30)
                        .foregroundStyle(.white)
                        .background(
                            Color.accentColor.opacity(session.isReady ? 1 : 0.45),
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                        )
                        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .disabled(!session.isReady || isSaving)
                    .keyboardShortcut("s", modifiers: .command)
                    .help(isBatchCrop ? "保存当前图，连续裁剪不退出（⌘S）" : "保存为同目录 PNG（⌘S）")
                }
            }

            Text((isBatchCrop ? "连续裁剪 · " : "") + "\(Int((previewScale * 100).rounded()))%  ·  \(Int(session.pixelSize.width.rounded()))×\(Int(session.pixelSize.height.rounded())) → \(Int(session.outputSize.width.rounded()))×\(Int(session.outputSize.height.rounded()))  ·  PNG 无损")
                .font(.system(size: 10.5))
                .foregroundStyle(.white.opacity(0.62))
                .monospacedDigit()

            // 保存落点：裁剪存「原图同目录」，原图在二级目录时必须当场说清楚，
            // 否则用户会去顶层文件夹找（v0.61.1 起连续三次的同一类误会）。
            HStack(spacing: 4) {
                Image(systemName: destination.isNested ? "exclamationmark.folder" : "folder")
                    .font(.system(size: 9))
                Text(destination.text)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
            .font(.system(size: 10))
            .foregroundStyle(destination.isNested ? Color.orange.opacity(0.95) : Color.white.opacity(0.5))
            .help(destination.help)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 12)
        .frame(maxWidth: 760)
        .background(
            ZStack {
                VisualEffectBackground(material: .hudWindow, blending: .withinWindow)
                Color.black.opacity(0.82)
            }
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.38), radius: 18, y: 6)
        .alert("裁剪失败", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("好", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
        .task(id: session.isReady) {
            if ProcessInfo.processInfo.environment["INFINI_CROP_AUTOSAVE"] == "1",
               session.isReady, !didAutoSave {
                didAutoSave = true
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                save()
            }
        }
    }

    private func sizeField(label: String, value: Binding<Int>) -> some View {
        HStack(spacing: 5) {
            Text(label)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.65))
            TextField("", value: value, format: .number)
                .textFieldStyle(.plain)
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(.white)
                .multilineTextAlignment(.trailing)
                .frame(width: 54)
        }
        .padding(.horizontal, 7)
        .frame(width: 84, height: 28)
        .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.8)
        )
    }

    private func presetButton(_ title: String, ratio: CGFloat) -> some View {
        let active = session.lockedAspect.map { abs($0 - ratio) < 0.005 } ?? false
        return Button(title) {
            session.applyAspect(ratio, label: title == "原始" ? nil : title)
        }
        .buttonStyle(.plain)
        .font(.system(size: 11.5, weight: .regular))
        .foregroundStyle(active ? Color.accentColor : .white.opacity(0.72))
        .padding(.horizontal, 3)
        .padding(.vertical, 2)
    }

    private var widthBinding: Binding<Int> {
        Binding(
            get: { max(1, Int(session.cropRect.width.rounded())) },
            set: { session.setWidth(CGFloat($0)) }
        )
    }

    private var heightBinding: Binding<Int> {
        Binding(
            get: { max(1, Int(session.cropRect.height.rounded())) },
            set: { session.setHeight(CGFloat($0)) }
        )
    }

    private func save() {
        guard !isSaving else { return }
        NSApp.keyWindow?.makeFirstResponder(nil)
        isSaving = true
        Task {
            if let url = await session.save() {
                onSaved(url)
            } else {
                errorMessage = session.errorMessage ?? "保存失败。"
                isSaving = false
            }
        }
    }
}


/// 电商像素预设。注意：W/H 是原图裁剪窗口，源图不足时 clamp，不做放大。
private struct CropSizePreset: Identifiable {
    let id: String
    let title: String
    let width: Int
    let height: Int

    static let all: [CropSizePreset] = [
        .init(id: "amazon-main", title: "Amazon 主图", width: 1600, height: 1600),
        .init(id: "aplus-970-600", title: "A+ 头图", width: 970, height: 600),
        .init(id: "aplus-970-300", title: "A+ 横幅", width: 970, height: 300),
        .init(id: "aplus-300-300", title: "A+ 方图", width: 300, height: 300),
        .init(id: "aplus-300-400", title: "A+ 竖图", width: 300, height: 400),
        .init(id: "aplus-150-300", title: "A+ 对比列", width: 150, height: 300),
    ]
}
