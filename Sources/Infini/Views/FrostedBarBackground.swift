import SwiftUI
import AppKit

/// 顶部文件夹标签条 / 图钉组共用的「毛玻璃白」底。
///
/// 材质负责模糊，brightness 把浅色下的灰底提亮，再压一层 35% 白（深色 45% 近黑）；
/// 空区接近纯白，下面的卡片滑过时仍透出一点颜色。
struct FrostedBarBackground: View {
    var body: some View {
        ZStack {
            Rectangle()
                .fill(.ultraThinMaterial)
                .brightness(0.10)
            Rectangle()
                .fill(barTint)
        }
    }

    private var barTint: Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return dark
                ? NSColor(calibratedWhite: 0.06, alpha: 0.45)
                : NSColor(calibratedWhite: 1.0, alpha: 0.35)
        })
    }
}
