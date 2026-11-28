// v0.60.1 断言探针：条目"在哪个子目录"的判定与相对路径计算。
//
// 背景：裁剪默认保存到**原图同目录**；原图在二级目录（如 `_gpt/ring-wide-c1-lace/`）时，
// 文件其实写进去了，但用户只在顶层看，就会以为"两张图丢了"。
// 这里把两个用于提示的函数钉死，防止以后改坏。
//
// 编译运行见 Scripts/verify_item_paths.sh。

import Foundation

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

func item(relativeFolder: String) -> MediaItem {
    MediaItem(url: URL(fileURLWithPath: "/tmp/root/\(relativeFolder)/x.png"),
              creationDate: Date(), pixelSize: CGSize(width: 10, height: 10),
              kind: .image, relativeFolder: relativeFolder)
}

print("== 1. nestedSubpath（画布提示用） ==")
expect(item(relativeFolder: "").nestedSubpath == nil, "根目录 → nil")
expect(item(relativeFolder: "00_跑步角色1").nestedSubpath == nil, "一级目录 → nil")
expect(item(relativeFolder: "00_跑步角色1/_gpt").nestedSubpath == "00_跑步角色1/_gpt",
       "二级目录 → 去掉首层后的链", detail: item(relativeFolder: "00_跑步角色1/_gpt").nestedSubpath ?? "nil")
expect(item(relativeFolder: "_gpt/ring-wide-c1-lace").nestedSubpath == "_gpt/ring-wide-c1-lace",
       "深层目录 → 完整子目录链")

print("== 2. LibraryViewModel.relativePath（保存提示用） ==")
let root = URL(fileURLWithPath: "${INFINI_DEMO_IMAGES:-$HOME/Pictures}")
let top = root.appendingPathComponent("00_跑步角色1_街道_gpt-2-5/A_12_v1_上坡跑_街道_crop_824x1030.png")
let nested = root.appendingPathComponent("00_跑步角色1_街道_gpt-2-5/_gpt/ring-wide-c1-lace/a_crop_1220x1525.png")
let outside = URL(fileURLWithPath: "/tmp/elsewhere/a.png")

expect(LibraryViewModel.relativePath(of: top, in: root) == "00_跑步角色1_街道_gpt-2-5/A_12_v1_上坡跑_街道_crop_824x1030.png",
       "顶层文件 → 相对路径", detail: LibraryViewModel.relativePath(of: top, in: root))
expect(LibraryViewModel.relativePath(of: nested, in: root) == "00_跑步角色1_街道_gpt-2-5/_gpt/ring-wide-c1-lace/a_crop_1220x1525.png",
       "二级目录文件 → 完整相对路径", detail: LibraryViewModel.relativePath(of: nested, in: root))
expect(LibraryViewModel.relativePath(of: outside, in: root) == "a.png",
       "根目录之外 → 只给文件名", detail: LibraryViewModel.relativePath(of: outside, in: root))

print("== 3. 裁剪输出必须与原图同目录（用户明确要求） ==")
// 顶层原图
let topSource = URL(fileURLWithPath: "/tmp/infini-demo/00_跑步角色1/A_12_v1.png")
let topOut = ImageCropper.outputURL(for: topSource, size: CGSize(width: 824, height: 1030))
expect(topOut.deletingLastPathComponent().path == topSource.deletingLastPathComponent().path,
       "顶层原图 → 裁剪落在同一目录", detail: topOut.path)
expect(topOut.lastPathComponent == "A_12_v1_crop_824x1030.png",
       "文件名 = 原名_crop_WxH.png", detail: topOut.lastPathComponent)
// 二级目录原图
let nestedSource = URL(fileURLWithPath: "/tmp/infini-demo/00_跑步角色1/_gpt/ring-wide-c1-lace/r-31ff58.png")
let nestedOut = ImageCropper.outputURL(for: nestedSource, size: CGSize(width: 1220, height: 1525))
expect(nestedOut.deletingLastPathComponent().path == nestedSource.deletingLastPathComponent().path,
       "二级目录原图 → 裁剪仍在原图同目录（不搬到顶层）", detail: nestedOut.path)
expect(nestedOut.lastPathComponent == "r-31ff58_crop_1220x1525.png",
       "二级目录裁剪文件名同样带尺寸", detail: nestedOut.lastPathComponent)

print("== 4. 分组按完整相对目录（v0.63.0） ==")
func item(_ folder: String, _ name: String, _ date: Date) -> MediaItem {
    MediaItem(url: URL(fileURLWithPath: "/tmp/g/\(folder)/\(name).png"),
              creationDate: date, pixelSize: CGSize(width: 10, height: 10),
              kind: .image, relativeFolder: folder)
}
let day = Date(timeIntervalSince1970: 1_770_000_000)
let mixed = [item("00_A", "a1", day), item("00_A/_gpt/batch1", "b1", day), item("00_A/_gpt/batch2", "c1", day)]
let groups = GroupedCanvasView.makeGroups(mixed, grouping: .day, scale: 0.5, width: 800)
let folders = groups.map { GroupedCanvasView.folderOf($0.id) }
expect(groups.count == 3, "三个目录 → 三个组（不再合并到一级目录）", detail: "\(groups.count)")
expect(folders.contains("00_A") && folders.contains("00_A/_gpt/batch1") && folders.contains("00_A/_gpt/batch2"),
       "组 id 保留完整相对目录", detail: folders.joined(separator: " | "))
expect(GroupedCanvasView.folderDisplayName("00_A") == "00_A", "一级目录显示原名")
expect(GroupedCanvasView.folderDisplayName("00_A/_gpt/batch1") == "_gpt/batch1",
       "二级目录显示末两级", detail: GroupedCanvasView.folderDisplayName("00_A/_gpt/batch1"))
expect(GroupedCanvasView.folderDisplayName("00_A/_gpt/batch1/deep") == "batch1/deep",
       "更深目录仍只显示末两级")
expect(groups.allSatisfy { $0.title.contains("·") }, "组标题 = 目录 · 时间")

print("")
if failures.isEmpty {
    print("✅ 全部通过（0 个失败）")
    exit(0)
} else {
    print("❌ 失败 \(failures.count) 项：")
    for f in failures { print("   - \(f)") }
    exit(1)
}
