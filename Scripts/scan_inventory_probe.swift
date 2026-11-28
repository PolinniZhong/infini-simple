// 扫描一致性探针：Infini 的扫描结果必须与磁盘逐条一致。
//
// 背景：连续三次被报「Infini 里有、文件夹里没有」。前两次已证明是**二级子目录**里的文件
// （画布按一级目录分组，看起来和顶层图在一起）。这个探针把「有没有幻影条目 / 有没有漏扫」
// 变成可重复的断言，避免再把"找不到"误判成"文件丢了"。
//
// 编译运行见 Scripts/verify_scan.sh。

import Foundation

let root = URL(fileURLWithPath: CommandLine.arguments[1]).standardizedFileURL
let scanned = FolderScanner.scan(folder: root)
let scannedPaths = Set(scanned.map { $0.url.standardizedFileURL.path })

var disk: [String] = []
let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey]
if let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys,
                                                   options: [.skipsHiddenFiles]) {
    for case let url as URL in enumerator {
        let values = try? url.resourceValues(forKeys: Set(keys))
        if values?.isDirectory == true { continue }
        if FolderScanner.isMediaFile(url) { disk.append(url.standardizedFileURL.path) }
    }
}

let diskSet = Set(disk)
let phantoms = scannedPaths.subtracting(diskSet)
let missing = diskSet.subtracting(scannedPaths)

print("扫描条目: \(scanned.count)   磁盘媒体文件: \(disk.count)")
print("幻影条目（Infini 有 / 磁盘没有）: \(phantoms.count)")
for path in phantoms.sorted() { print("  ✗ \(path)") }
print("漏扫条目（磁盘有 / Infini 没有）: \(missing.count)")
for path in missing.sorted() { print("  + \(path)") }

print("\n裁剪文件落点：")
for item in scanned.filter({ $0.url.lastPathComponent.contains("_crop_") })
    .sorted(by: { $0.url.path < $1.url.path }) {
    let relative = item.url.path.replacingOccurrences(of: root.path + "/", with: "")
    print("  \(relative)   (relativeFolder=\(item.relativeFolder))")
}

exit(phantoms.isEmpty && missing.isEmpty ? 0 : 1)
