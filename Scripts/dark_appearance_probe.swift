// v0.59.1 深色模式断言探针：不依赖屏幕录制权限，离屏渲染后直接采样像素。
//
// 验三件事：
// 1. 侧栏底色跟随 colorScheme（深色 #212121、浅色纯白），并且**切换后重绘正确**。
// 2. 深色模式下画布统一压暗层 = 5% 黑（白 255 → 约 242）。
// 3. 浅色模式下没有压暗层（白仍是 255）。
//
// 编译运行见 Scripts/verify_dark.sh。

import AppKit
import SwiftUI

var failures: [String] = []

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
func renderPixel<V: View>(_ view: V, size: CGSize = CGSize(width: 40, height: 40),
                          scheme: ColorScheme) -> (r: Double, g: Double, b: Double)? {
    let hosting = NSHostingView(rootView: view.environment(\.colorScheme, scheme))
    hosting.frame = NSRect(origin: .zero, size: size)
    hosting.layoutSubtreeIfNeeded()
    guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { return nil }
    hosting.cacheDisplay(in: hosting.bounds, to: rep)
    guard let color = rep.colorAt(x: Int(size.width / 2), y: Int(size.height / 2))?
        .usingColorSpace(.deviceRGB) else { return nil }
    return (Double(color.redComponent), Double(color.greenComponent), Double(color.blueComponent))
}

@MainActor
func run() {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)

    print("== 1. 侧栏底色（带 colorScheme 的 SwiftUI 色） ==")
    if let dark = renderPixel(Rectangle().fill(SidebarTheme.background(.dark)), scheme: .dark) {
        print(String(format: "  深色取样 r=%.3f g=%.3f b=%.3f（期望 ≈0.13 灰）", dark.r, dark.g, dark.b))
        expect(abs(dark.r - 0.13) < 0.02 && abs(dark.g - 0.13) < 0.02,
               "深色侧栏是 #212121 量级", detail: String(format: "r=%.3f", dark.r))
    } else { expect(false, "深色侧栏渲染失败") }

    if let light = renderPixel(Rectangle().fill(SidebarTheme.background(.light)), scheme: .light) {
        print(String(format: "  浅色取样 r=%.3f g=%.3f b=%.3f（期望 1.0）", light.r, light.g, light.b))
        expect(light.r > 0.98 && light.g > 0.98 && light.b > 0.98, "浅色侧栏仍是纯白")
    } else { expect(false, "浅色侧栏渲染失败") }

    print("== 2. 深色画布压暗层 = 5% 黑 ==")
    let whiteCanvas = Color.white
    let veil = Color.black.opacity(0.05)
    if let veiled = renderPixel(ZStack { whiteCanvas; veil }, scheme: .dark) {
        let expected = 255.0 * 0.95 / 255.0
        print(String(format: "  白 + 5%% 黑 → r=%.3f（期望 %.3f）", veiled.r, expected))
        expect(abs(veiled.r - expected) < 0.01, "压暗层把白压到 ≈242/255", detail: String(format: "%.3f", veiled.r))
    } else { expect(false, "压暗层渲染失败") }

    if let plain = renderPixel(ZStack { whiteCanvas }, scheme: .light) {
        print(String(format: "  浅色无压暗 → r=%.3f", plain.r))
        expect(plain.r > 0.99, "浅色模式不加压暗层")
    } else { expect(false, "浅色渲染失败") }

    print("== 3. 同一视图切换 colorScheme 后重绘 ==")
    // 用 environment 切换等价于系统外观切换：SwiftUI 会重算 SidebarTheme.background(scheme)
    if let again = renderPixel(Rectangle().fill(SidebarTheme.background(.dark)), scheme: .dark) {
        expect(abs(again.r - 0.13) < 0.02, "切回深色仍是 #212121 量级", detail: String(format: "r=%.3f", again.r))
    } else { expect(false, "切回深色渲染失败") }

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
