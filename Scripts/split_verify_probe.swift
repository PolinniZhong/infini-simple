// v0.59.0 左右分屏的**断言探针**（不是研究探针）：跑真实源码，验证三件事。
//
// 1. 状态隔离：两屏的滚动视口 / 缩放 / 选中 / 图钉互不影响。
// 2. 焦点语义：全局门面（CanvasSelection.shared 等）指向焦点屏。
// 3. 布局成本：两块画布各自持有 LayoutCache，交替重算一帧 < 1ms（3000 项切半）。
//
// 编译运行见 Scripts/verify_split.sh。任何一条不满足 → 退出码 1。

import AppKit
import Foundation

// MARK: - 断言框架

var failures: [String] = []

@MainActor
func expect(_ condition: Bool, _ label: String, detail: @autoclosure () -> String = "") {
    if condition {
        print("  ✅ \(label)")
    } else {
        let extra = detail()
        print("  ❌ \(label)\(extra.isEmpty ? "" : " — \(extra)")")
        failures.append(label)
    }
}

@MainActor
func measureMedian(_ iterations: Int = 15, _ body: () -> Void) -> Double {
    body()
    var samples: [Double] = []
    for _ in 0..<iterations {
        let t0 = CFAbsoluteTimeGetCurrent()
        body()
        samples.append((CFAbsoluteTimeGetCurrent() - t0) * 1000)
    }
    samples.sort()
    return samples[samples.count / 2]
}

// MARK: - 合成条目（只造布局需要的信息）

func syntheticItems(count: Int, prefix: String) -> [MediaItem] {
    let base = Date(timeIntervalSince1970: 1_770_000_000)
    return (0..<count).map { i -> MediaItem in
        let w: CGFloat = 1024 + CGFloat((i % 5) * 256)
        let h: CGFloat = 1536 - CGFloat((i % 3) * 256)
        let url = URL(fileURLWithPath: "/tmp/infini-split-verify/\(prefix)/img_\(i).png")
        let date = base.addingTimeInterval(Double(i) * 1800)
        return MediaItem(url: url, creationDate: date, pixelSize: CGSize(width: w, height: h),
                         kind: .image, relativeFolder: prefix)
    }
}

// MARK: - 主体

@MainActor
func run() {
    let panes = CanvasPanes.shared
    print("== 1. 进入分屏 ==")
    panes.enterSplit(left: .folder("00_A"), right: .folder("01_B"))
    expect(panes.isSplit, "进入分屏后 isSplit = true")
    expect(panes.panes.count == 2, "屏数 = 2", detail: "实际 \(panes.panes.count)")
    guard let left = panes.left, let right = panes.right else {
        print("❌ 左右屏缺失"); exit(1)
    }
    expect(left.id != right.id, "左右是不同的 CanvasPane 实例")
    expect(panes.focused.id == left.id, "默认焦点在左屏")

    print("== 2. 滚动视口隔离 ==")
    left.viewport.update(top: 960, height: 800)
    expect(left.viewport.top == 960, "左屏视口更新生效", detail: "\(left.viewport.top)")
    expect(right.viewport.top == 0, "右屏视口不受影响", detail: "\(right.viewport.top)")

    print("== 3. 缩放隔离 ==")
    left.scale.set(1.5)
    expect(abs(left.scale.scale - 1.5) < 0.0001, "左屏缩放 = 150%", detail: "\(left.scale.scale)")
    expect(abs(right.scale.scale - 0.5) < 0.0001, "右屏缩放保持 50%", detail: "\(right.scale.scale)")

    print("== 4. 选中隔离 ==")
    let a1 = URL(fileURLWithPath: "/tmp/infini-split-verify/00_A/a1.png")
    left.selection.selectOnly(a1)
    expect(left.selection.count == 1, "左屏选中 1")
    expect(right.selection.isEmpty, "右屏选中仍为空", detail: "\(right.selection.count)")

    print("== 5. 图钉隔离 ==")
    left.pin.toggle("00_A|2026-10-27")
    expect(left.pin.pinnedGroupID != nil, "左屏钉住一组")
    expect(right.pin.pinnedGroupID == nil, "右屏没有图钉")

    print("== 6. 焦点语义（全局门面） ==")
    expect(CanvasSelection.shared.count == 1, "CanvasSelection.shared 指向左屏选中")
    expect(abs(CanvasZoom.current! - 1.5) < 0.0001, "CanvasZoom.current = 焦点屏 150%")
    panes.focus(right)
    expect(CanvasSelection.shared.isEmpty, "切到右屏后全局选中为空")
    expect(abs(CanvasZoom.current! - 0.5) < 0.0001, "切到右屏后 CanvasZoom = 50%")
    CanvasZoom.set(1.0)
    expect(abs(right.scale.scale - 1.0) < 0.0001, "⌘0 只改右屏", detail: "\(right.scale.scale)")
    expect(abs(left.scale.scale - 1.5) < 0.0001, "左屏缩放不受影响", detail: "\(left.scale.scale)")

    print("== 7. 布局成本（两块画布各持缓存） ==")
    let leftItems = syntheticItems(count: 1500, prefix: "00_A")
    let rightItems = syntheticItems(count: 1500, prefix: "01_B")
    let scale: CGFloat = 0.5
    let width: CGFloat = 686
    func layout(_ items: [MediaItem], _ cache: LayoutCache) -> CanvasLayout {
        cache.layout(items: items, grouping: .day, scale: scale, width: width,
                     vGap: 12 * scale, groupBottom: 30 * scale, pad: 12 * scale,
                     titleBlock: GroupedCanvasView.groupTitleBlock(scale))
    }
    // 预热：让各自的缓存先建立
    _ = layout(leftItems, left.layout)
    _ = layout(rightItems, right.layout)
    let oneFrame = measureMedian {
        // 一帧里两块画布各算一次 body：布局命中 + docWidth 同一次循环里带出
        _ = layout(leftItems, left.layout)
        _ = layout(rightItems, right.layout)
    }
    print(String(format: "  两块画布一帧（1500×2，命中路径）中位 %.3f ms", oneFrame))
    expect(oneFrame < 1.0, "一帧布局 < 1ms", detail: String(format: "%.3f ms", oneFrame))
    // 顺带确认 docWidth 已经不是 0（说明并入了布局结果）
    let probe = layout(leftItems, left.layout)
    expect(probe.docWidth > 0, "CanvasLayout.docWidth 有值", detail: "\(probe.docWidth)")

    print("== 8. 退出分屏 ==")
    panes.exitSplit()
    expect(!panes.isSplit, "退出后 isSplit = false")
    expect(panes.panes.count == 1, "屏数回到 1")
    expect(panes.focused.scope == .all, "单屏 scope = all")

    print("")
    if failures.isEmpty {
        print("✅ 全部通过（\(failures.count) 个失败）")
        exit(0)
    } else {
        print("❌ 失败 \(failures.count) 项：")
        for f in failures { print("   - \(f)") }
        exit(1)
    }
}

MainActor.assumeIsolated { run() }
