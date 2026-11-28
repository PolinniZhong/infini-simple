// 研究探针（v0.59 左右分屏）：量化「两块画布并排」对布局层的额外成本。
//
// 要回答的三个问题：
// 1. 现有 LayoutCache 是**单槽**（key + cached）。两块画布每帧各重算一次 body 时，
//    缓存会不会被对方顶掉、退化成每帧 O(n) 全量分组？
// 2. 如果给每个屏各自一份 LayoutCache（同一个类，两个实例），成本降到多少？
// 3. CanvasSurface.body 里除了 layout，还有一步**未缓存**的 `requiredWidth`（内部又分组一次），
//    它在大库上占多少？
//
// 纯计算探针：不建窗口、不渲染、不读图片像素，只跑真实的 GroupedCanvasView / LayoutCache 代码。
// 编译运行见 Scripts/measure_split_layout.sh（与工程真实源码一起 swiftc 编译，不走 SwiftPM）。
//
// 用法：split_layout_probe <图片文件夹> [合成条目数]

import AppKit
import Foundation

// MARK: - 计时

@MainActor
func measure(_ label: String, iterations: Int = 21, _ body: (Int) -> Void) -> Double {
    body(0)  // warmup：让缓存进入稳定态
    var samples: [Double] = []
    for i in 0..<iterations {
        let t0 = CFAbsoluteTimeGetCurrent()
        body(i)
        samples.append((CFAbsoluteTimeGetCurrent() - t0) * 1000)
    }
    samples.sort()
    let median = samples[samples.count / 2]
    let p95 = samples[min(samples.count - 1, Int(Double(samples.count) * 0.95))]
    let padded = label.padding(toLength: 50, withPad: " ", startingAt: 0)
    print(String(format: "%@ 中位 %7.3f ms   p95 %7.3f ms", padded, median, p95))
    return median
}

// MARK: - 探针主体

/// 一套布局参数（两块画布共用同一档缩放与宽度）。
struct LayoutParams {
    let grouping: CanvasGrouping = .day
    let scale: CGFloat = 0.5
    let width: CGFloat = 900        // 分屏后单屏宽度：窗口 1512 - 侧栏 140，再对半
    var vGap: CGFloat { 12 * scale }
    var groupBottom: CGFloat { 30 * scale }
    var pad: CGFloat { 12 * scale }
    var titleBlock: CGFloat { GroupedCanvasView.groupTitleBlock(scale) }

    /// 同一时刻、同一宽度下的行布局。
    @MainActor
    func layout(_ items: [MediaItem], in cache: LayoutCache, widthOverride: CGFloat? = nil) -> CanvasLayout {
        cache.layout(items: items, grouping: grouping, scale: scale,
                     width: widthOverride ?? width,
                     vGap: vGap, groupBottom: groupBottom, pad: pad, titleBlock: titleBlock)
    }

    /// `CanvasSurface.body` 一帧里做的两件事：取行布局（走缓存）+ 算内容宽度（**未缓存**）。
    @MainActor
    func bodyProxy(_ items: [MediaItem], in cache: LayoutCache) {
        _ = layout(items, in: cache)
        _ = GroupedCanvasView.requiredWidth(items: items, grouping: grouping, scale: scale, width: width)
    }
}

@MainActor
func run() {
    let argv = CommandLine.arguments
    guard argv.count >= 2 else {
        FileHandle.standardError.write(Data("usage: split_layout_probe <image-folder> [synthetic-count]\n".utf8))
        exit(2)
    }

    let folder = URL(fileURLWithPath: argv[1])
    let syntheticCount = argv.count >= 3 ? (Int(argv[2]) ?? 3000) : 3000

    let scanned = FolderScanner.scan(folder: folder)
    guard !scanned.isEmpty else {
        FileHandle.standardError.write(Data("no items in \(folder.path)\n".utf8))
        exit(3)
    }

    // 两块画布 = 两份不同的 items。真实场景是同一 tab 的两个二级目录，这里按下标奇偶切开。
    let realLeft = Array(scanned.enumerated().filter { $0.offset % 2 == 0 }.map(\.element))
    let realRight = Array(scanned.enumerated().filter { $0.offset % 2 == 1 }.map(\.element))

    // 合成：先按「一个 N 项 tab 切成两半」，再单独跑「两边各 N 项」的最坏情况。
    let halfLeft = syntheticItems(count: syntheticCount / 2, folderPrefix: "00_合成A", seed: 1)
    let halfRight = syntheticItems(count: syntheticCount / 2, folderPrefix: "01_合成B", seed: 2)
    let fullLeft = syntheticItems(count: syntheticCount, folderPrefix: "00_合成A", seed: 3)
    let fullRight = syntheticItems(count: syntheticCount, folderPrefix: "01_合成B", seed: 4)

    let p = LayoutParams()
    // 共享单槽：两块画布都打 LayoutCache.shared（现状）。各自持有：每屏一个实例（候选修复）。
    let shared = LayoutCache.shared

    print("库：\(folder.path)")
    print("真实条目 \(scanned.count) → 左 \(realLeft.count) / 右 \(realRight.count)｜合成 \(syntheticCount)（切半 \(syntheticCount/2)×2、最坏 \(syntheticCount)×2）")
    print("单屏宽 \(Int(p.width))pt · scale \(p.scale) · 按天分组")
    print("")

    func report(title: String, left: [MediaItem], right: [MediaItem]) {
        print("── \(title)（左 \(left.count) / 右 \(right.count)）──")
        let cacheA = LayoutCache()
        let cacheB = LayoutCache()

        _ = measure("① 布局命中（同一份 items 连续取）") { _ in _ = p.layout(left, in: shared) }
        _ = measure("② 布局未命中（每次强制新 key）") { i in
            // 注意 key 里是 Int(width)，步长必须 ≥1pt 才会真的换 key
            _ = p.layout(left, in: shared, widthOverride: p.width + CGFloat(i) * 2)
        }
        _ = measure("③ 两块画布·共享单槽交替（每次一块）") { i in
            _ = p.layout(i % 2 == 0 ? left : right, in: shared)
        }
        _ = measure("④ 两块画布·各自一份 LayoutCache（每次一块）") { i in
            _ = p.layout(i % 2 == 0 ? left : right, in: i % 2 == 0 ? cacheA : cacheB)
        }
        _ = measure("⑤ requiredWidth（未缓存，O(n)）") { _ in
            _ = GroupedCanvasView.requiredWidth(items: left, grouping: p.grouping, scale: p.scale, width: p.width)
        }
        _ = measure("⑥ body 代理·单块（layout + requiredWidth）") { _ in p.bodyProxy(left, in: shared) }
        // ⑦⑧ 是一整帧：两块画布各算一次 body（这才是分屏每帧的真实工作量）
        _ = measure("⑦ 一帧·两块共享单槽（2 次 body 代理）") { _ in
            p.bodyProxy(left, in: shared)
            p.bodyProxy(right, in: shared)
        }
        _ = measure("⑧ 一帧·两块各持缓存（2 次 body 代理）") { _ in
            p.bodyProxy(left, in: cacheA)
            p.bodyProxy(right, in: cacheB)
        }
        print("")
    }

    report(title: "真实库 63 项切半", left: realLeft, right: realRight)
    report(title: "合成 \(syntheticCount) 项切半", left: halfLeft, right: halfRight)
    report(title: "合成最坏：两边各 \(syntheticCount) 项", left: fullLeft, right: fullRight)

    print("读数口径：一块画布一帧 = ⑧ 里的一次 body 代理；两块都重算 = 一整轮 ⑦/⑧。")
    print("60fps 预算 16.7ms/帧，滚动时只允许一块画布重算（另一块必须零工作），这是设计红线。")
}

// MARK: - 合成条目

/// 只造布局需要的信息（时间 / 像素尺寸 / 相对目录），不碰磁盘。
func syntheticItems(count: Int, folderPrefix: String, seed: Int) -> [MediaItem] {
    var items: [MediaItem] = []
    let base = Date(timeIntervalSince1970: 1_770_000_000)
    for i in 0..<count {
        let url = URL(fileURLWithPath: "/tmp/infini-split-probe/\(folderPrefix)/img_\(i).png")
        let date = base.addingTimeInterval(Double(i) * 1800)   // 30 天、每小时约 2 张
        let w = CGFloat(1024 + (i % 5) * 256)
        let h = CGFloat(1536 - (i % 3) * 256)
        let sub = (i / 4) % 3 == 0 ? "\(folderPrefix)/子目录" : folderPrefix
        items.append(MediaItem(url: url, creationDate: date,
                               pixelSize: CGSize(width: w, height: h),
                               kind: .image,
                               tags: [],
                               fingerprint: "\(seed)-\(i)",
                               relativeFolder: sub))
    }
    return items
}

MainActor.assumeIsolated { run() }
