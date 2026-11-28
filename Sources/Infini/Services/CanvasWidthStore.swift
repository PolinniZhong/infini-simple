import SwiftUI

/// 画布视口宽度：用可观察对象下发，避免每次拖动侧栏都重建 NSHostingView（会掉帧/发虚）。
@MainActor
final class CanvasWidthStore: ObservableObject {
    @Published private(set) var viewportWidth: CGFloat = 800
    private var lastPublish = Date.distantPast

    init() {}

    /// 最多 30fps 发布一次，拖动侧栏时更稳。
    func update(viewport width: CGFloat) {
        let now = Date()
        guard abs(width - viewportWidth) > 0.5 else { return }
        guard now.timeIntervalSince(lastPublish) > 1.0 / 30.0 else { return }
        lastPublish = now
        viewportWidth = width
    }

    /// 拖动结束时强制对齐一次，保证最终尺寸正确。
    func snap(viewport width: CGFloat) {
        if abs(width - viewportWidth) > 0.5 { viewportWidth = width }
    }
}
