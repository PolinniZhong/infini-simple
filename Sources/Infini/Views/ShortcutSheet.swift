import SwiftUI

/// 快捷键一览：把「现在能按什么」一次性摆出来，不用背、也不靠翻文档。
struct ShortcutSheet: View {
    @Environment(\.dismiss) private var dismiss

    private struct Item: Identifiable {
        let id = UUID()
        let title: String
        let keys: [[String]]      // 每个元素是一组按键（多个组合 = 备选）
        let note: String?
    }

    private struct Section: Identifiable {
        let id = UUID()
        let title: String
        let items: [Item]
    }

    private let sections: [Section] = [
        Section(title: "浏览与预览", items: [
            Item(title: "打开预览", keys: [["双击"]], note: nil),
            Item(title: "开 / 关预览", keys: [["空格"]], note: nil),
            Item(title: "预览内上一张 / 下一张", keys: [["←"], ["→"]], note: "裁剪中也生效"),
            Item(title: "关闭预览 / 取消选中", keys: [["Esc"]], note: nil),
            Item(title: "审片全屏", keys: [["F"]], note: "或工具栏「幻灯片」"),
            Item(title: "裁剪中微调", keys: [["⌥", "方向键"]], note: "方向键本身用于切图")
        ]),
        Section(title: "选择", items: [
            Item(title: "选中单张", keys: [["单击"]], note: nil),
            Item(title: "加选 / 取消", keys: [["⌘", "单击"]], note: nil),
            Item(title: "范围选中", keys: [["⇧", "单击"]], note: nil),
            Item(title: "全选", keys: [["⌘", "A"]], note: nil),
            Item(title: "框选", keys: [["拖拽空白处"]], note: nil),
            Item(title: "清空选中", keys: [["点空白"]], note: nil)
        ]),
        Section(title: "复制与导出", items: [
            Item(title: "复制图片", keys: [["⌘", "C"]], note: nil),
            Item(title: "复制路径", keys: [["⇧", "⌘", "C"]], note: "或「复制 ▾」"),
            Item(title: "复制文件名", keys: [["⌥", "⌘", "C"]], note: nil),
            Item(title: "导出到文件夹", keys: [["⇧", "⌘", "E"]], note: nil),
            Item(title: "分享", keys: [["⇧", "⌘", "S"]], note: nil),
            Item(title: "拼成一张图", keys: [["菜单", "图片"]], note: "选中 ≥2 张")
        ]),
        Section(title: "评分", items: [
            Item(title: "打 1–5 星", keys: [["1"], ["2"], ["3"], ["4"], ["5"]], note: "也可点缩略图星条"),
            Item(title: "清除评分", keys: [["0"]], note: nil),
            Item(title: "按评分筛选", keys: [["工具栏", "漏斗"]], note: nil)
        ]),
        Section(title: "缩放", items: [
            Item(title: "放大 / 缩小", keys: [["⌘", "="], ["⌘", "-"]], note: nil),
            Item(title: "实际大小", keys: [["⌘", "0"]], note: nil),
            Item(title: "适合窗口", keys: [["⌘", "9"]], note: nil),
            Item(title: "连续缩放", keys: [["双指捏合"]], note: nil)
        ]),
        Section(title: "文件夹", items: [
            Item(title: "添加文件夹", keys: [["⌘", "O"]], note: nil),
            Item(title: "切换文件夹", keys: [["点左侧标签"]], note: "多选文件夹时出现")
        ]),
        Section(title: "分屏", items: [
            Item(title: "在右侧分屏打开", keys: [["右键", "文件夹标签"]], note: "本版中线不可拖"),
            Item(title: "切换焦点屏", keys: [["点画布"]], note: "缩放/快捷键/操作条只作用于焦点屏"),
            Item(title: "退出左右分屏", keys: [["⌥", "⌘", "\\"]], note: "或点屏标题右侧 ×")
        ]),
        Section(title: "标注", items: [
            Item(title: "进入标注", keys: [["A"]], note: "预览内按 A（铅笔按钮已移除）"),
            Item(title: "矩形 / 箭头 / 序号", keys: [["标注工具条"]], note: nil),
            Item(title: "复制标注图", keys: [["标注工具条"]], note: nil)
        ])
    ]

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "keyboard")
                    .foregroundStyle(.secondary)
                Text("键盘快捷键")
                    .font(.system(size: 14, weight: .semibold))
                Spacer()
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .help("关闭（Esc）")
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    ForEach(sections) { section in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(section.title)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.secondary)
                            ForEach(section.items) { item in
                                row(item)
                            }
                        }
                    }
                }
                .padding(18)
            }

            Divider()

            HStack(spacing: 6) {
                Image(systemName: "menubar.arrow.up.rectangle")
                    .font(.system(size: 10))
                Text("菜单栏「图片」「评分」里也能看到这些命令")
                    .font(.system(size: 11))
                Spacer()
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
        }
        .frame(width: 560, height: 620)
    }

    private func row(_ item: Item) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(item.title)
                .font(.system(size: 12))
                .frame(width: 190, alignment: .leading)

            HStack(spacing: 6) {
                ForEach(Array(item.keys.enumerated()), id: \.offset) { index, combo in
                    if index > 0 {
                        Text("或")
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                    }
                    HStack(spacing: 3) {
                        ForEach(combo, id: \.self) { key in
                            Text(key)
                                .font(.system(size: 11, weight: .medium))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(
                                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                                        .fill(Color.primary.opacity(0.08))
                                )
                        }
                    }
                }
            }
            .fixedSize()

            if let note = item.note {
                Text(note)
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
    }
}
