import SwiftUI

/// 工具栏用的放大镜：镜片更大、手柄更短（系统 `plus.magnifyingglass` 的手柄太长，
/// 镜片显得小）。`sign` 为 nil 时就是搜索用的普通放大镜。
struct MagnifierGlyph: View {
    var sign: String?
    var size: CGFloat = 15
    var color: Color = .primary

    var body: some View {
        ZStack {
            Circle()
                .strokeBorder(color, lineWidth: max(1, size * 0.09))
                .frame(width: size * 0.72, height: size * 0.72)
                .offset(x: -size * 0.10, y: -size * 0.10)

            Path { path in
                path.move(to: CGPoint(x: size * 0.62, y: size * 0.62))
                path.addLine(to: CGPoint(x: size * 0.84, y: size * 0.84))
            }
            .stroke(color, style: StrokeStyle(lineWidth: max(1, size * 0.09), lineCap: .round))

            if let sign {
                Image(systemName: sign)
                    .font(.system(size: size * 0.36, weight: .bold))
                    .foregroundStyle(color)
                    .offset(x: -size * 0.10, y: -size * 0.10)
            }
        }
        .frame(width: size, height: size)
    }
}
