import SwiftUI

/// 画布缩放：与宽度同理，用可观察对象下发，避免每次捏合都重建 NSHostingView。
@MainActor
final class CanvasScaleStore: ObservableObject {
    @Published private(set) var scale: CGFloat = 0.5

    init() {}

    func update(_ value: CGFloat) {
        if abs(value - scale) > 0.0005 { scale = value }
    }

    /// 直接设定档位（工具栏/⌘±/适合窗口都走这里，钳制在 25%–400%）。
    func set(_ value: CGFloat) {
        update(max(0.25, min(4.0, value)))
    }
}
