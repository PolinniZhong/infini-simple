// 离屏渲染探针：用真实 GroupedCanvasView + NSScrollView 在指定缩放档位出图。
// 用途：在无法截屏（无屏幕录制权限）的环境里，客观验证「缩略图圆角是否真的渲染出来、半径是否等比、图片朝向是否正确」。
//
// 编译与运行见 Scripts/verify_rounding.sh（会与本工程的真实源码一起用 swiftc 编译，不走 SwiftPM）。
//
// 用法：render_probe <图片文件夹> <输出文件夹> [档位:0.5,1.0,2.0]
// 产物：<输出文件夹>/zoom-0.50.png 等，可直接用像素分析或肉眼检查。

import AppKit
import SwiftUI

let argv = CommandLine.arguments
guard argv.count >= 3 else {
    FileHandle.standardError.write(Data("usage: render_probe <image-folder> <out-dir> [zoom,zoom]\n".utf8))
    exit(2)
}

let folder = URL(fileURLWithPath: argv[1])
let outDir = URL(fileURLWithPath: argv[2])
try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

let zooms: [CGFloat] = argv.count >= 4
    ? argv[3].split(separator: ",").compactMap { part -> CGFloat? in
        guard let value = Double(part) else { return nil }
        return CGFloat(value)
    }
    : [0.5, 1.0, 2.0]

// AppKit 视图需要 NSApplication 存在才能拿到正确的 backingScaleFactor / 外观
let app = NSApplication.shared
app.setActivationPolicy(.accessory)

let items = FolderScanner.scan(folder: folder)
guard !items.isEmpty else {
    FileHandle.standardError.write(Data("no images found in \(folder.path)\n".utf8))
    exit(3)
}
print("items: \(items.count) → " + items.map { "\($0.url.lastPathComponent) px=\($0.pixelSize.map { "\(Int($0.width))x\(Int($0.height))" } ?? "nil")" }.joined(separator: ", "))

/// 让异步缩略图加载（ThumbnailCell 的 .task）跑完：泵主线程 RunLoop 直到条件满足或超时。
func pump(seconds: TimeInterval, until condition: @escaping () -> Bool) {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        if condition() { break }
        RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
    }
}

let contentW = GroupedCanvasView.logicalWidth
let contentH = GroupedCanvasView.contentHeight(for: items)
print(String(format: "content: %.0fx%.0f", contentW, contentH))

// 预热缩略图缓存：让 ThumbnailCell 的异步 .task 直接命中内存缓存，
// 避免探针在缩略图还没落地时截到 ProgressView 占位图。
for item in items {
    _ = ThumbnailEngine.thumbnail(for: item.url)
}
print("prewarmed thumbnails: \(items.count)")

// v0.59.0 起画布按屏持有状态：探针自己造一个 pane（单屏、scope = all）
let probePane = MainActor.assumeIsolated { CanvasPane(scope: .all) }

for zoom in zooms {
    // 每个档位独立实例，避免上一档的 magnification 状态干扰
    let radiusRatio = CanvasScrollViewRepresentable.cornerRadiusRatio(for: zoom)
    let hosting = NSHostingView(rootView: GroupedCanvasView(
        pane: probePane,
        viewport: probePane.viewport,
        pinStore: probePane.pin,
        items: items,
        onSelect: { _ in },
        radiusRatio: radiusRatio
    ))
    hosting.frame = NSRect(x: 0, y: 0, width: contentW, height: contentH)

    let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 1200, height: 800))
    scroll.allowsMagnification = true
    scroll.minMagnification = 0.25
    scroll.maxMagnification = 4.0
    scroll.drawsBackground = true
    scroll.backgroundColor = NSColor(calibratedRed: 0.05, green: 0.85, blue: 0.15, alpha: 1.0)  // 纯绿背景，便于像素分析区分透明圆角
    // NSClipView 默认自绘白色背景，会盖住 scrollView 的背景色；关掉它才能让透明圆角露出绿色
    scroll.contentView.drawsBackground = false
    scroll.documentView = hosting

    // 无窗口的 NSView 拿不到屏幕 backingScale，挂到隐藏窗口上以获得与真机一致的渲染环境
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 800),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.contentView = scroll
    window.appearance = NSAppearance(named: .aqua)
    window.orderBack(nil)
    hosting.layoutSubtreeIfNeeded()
    scroll.setMagnification(zoom, centeredAt: .zero)
    // magnification 会把视口停在内容中部，测量要求画面从内容左上角开始
    scroll.layoutSubtreeIfNeeded()
    scroll.contentView.setBoundsOrigin(.zero)
    scroll.reflectScrolledClipView(scroll.contentView)

    pump(seconds: 1.0) { false }
    hosting.layoutSubtreeIfNeeded()
    scroll.layoutSubtreeIfNeeded()
    scroll.contentView.setBoundsOrigin(.zero)
    scroll.reflectScrolledClipView(scroll.contentView)
    scroll.displayIfNeeded()

    guard let rep = scroll.bitmapImageRepForCachingDisplay(in: scroll.bounds) else {
        FileHandle.standardError.write(Data("bitmap rep failed at zoom \(zoom)\n".utf8))
        continue
    }
    // 先在位图上铺纯绿底：透明圆角透出的是这个颜色，像素分析才能稳定区分「圆角洞」与图片内容
    if let ctx = NSGraphicsContext(bitmapImageRep: rep) {
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        NSColor(calibratedRed: 0.05, green: 0.85, blue: 0.15, alpha: 1.0).setFill()
        NSRect(x: 0, y: 0, width: rep.pixelsWide, height: rep.pixelsHigh).fill()
        NSGraphicsContext.restoreGraphicsState()
    }
    scroll.cacheDisplay(in: scroll.bounds, to: rep)
    guard let png = rep.representation(using: .png, properties: [:]) else { continue }
    let out = outDir.appendingPathComponent(String(format: "zoom-%.2f.png", zoom))
    try? png.write(to: out)
    print("wrote \(out.path)  rep=\(rep.pixelsWide)x\(rep.pixelsHigh) mag=\(scroll.magnification)")
    window.orderOut(nil)
}

print("done")
