import AppKit

/// 文档封面的「纸色」：用低饱和淡色区分文档，文字保持近黑（90% 不透明度）。
///
/// 分配规则：优先用 front matter 里第一个 `tag` 做稳定哈希 → 同一个标签永远同一个颜色；
/// 没有标签就退到文件名。这样「按标签/项目扫视」时颜色天然成组，而不是随机花屏。
/// 取色与对比度的依据见 `docs/research/cover-card-color.md`。
struct DocTint {
    /// 纸面底色（淡）
    let background: NSColor

    /// 描边：淡色卡与画布底色（#F6F6F6）只差 1.1 左右，边界靠 1px rgba(0,0,0,.06) 承担
    var border: NSColor {
        NSColor(calibratedWhite: 0, alpha: 0.06)
    }

    /// 角标底色：同色系再深一点（8%），保证 MD 字样在淡色上也看得清
    var badge: NSColor {
        background.blended(withFraction: 0.08, of: .black) ?? background
    }

    /// 近黑文字：90% 不透明度，压在淡色纸上对比度 10.96–11.73:1（AAA）
    static let ink = NSColor(calibratedWhite: 0.102, alpha: 0.90)
    /// 次级文字（描述）：略浅，对比度仍在 7:1 以上
    static let inkSecondary = NSColor(calibratedWhite: 0.27, alpha: 0.90)

    /// 8 个淡色（L* ≈ 93–94、色相间隔 40–50°）：v0.35 起在 v0.34 的色板上提亮并略增彩度，
    /// 与 #1A1A1A@90% 的对比度升到 11:1 以上，仍远高于 AAA。
    /// 刻意不用"蓝=冷静"这类色相语义——实证只支持很窄的结论，颜色在这里只是分组线索。
    static let palettes: [DocTint] = [
        DocTint(background: hex(0xFBE3E1)), // 玫瑰
        DocTint(background: hex(0xFCE8D6)), // 杏
        DocTint(background: hex(0xFAF2CF)), // 黄
        DocTint(background: hex(0xDFF2D8)), // 绿
        DocTint(background: hex(0xD6F1EE)), // 青
        DocTint(background: hex(0xDEEAFA)), // 蓝
        DocTint(background: hex(0xEAE1F7)), // 紫
        DocTint(background: hex(0xF0F0EC)), // 中性
    ]

    /// 解析某份文档的纸色（带缓存：列表与画布共用同一结果）。
    static func resolve(url: URL) -> DocTint {
        let key = url.absoluteString as NSString
        if let cached = cache.object(forKey: key) { return palettes[cached.intValue] }

        let seed = colorSeed(url: url)
        let index = abs(stableHash(seed)) % palettes.count
        cache.setObject(NSNumber(value: index), forKey: key)
        return palettes[index]
    }

    /// 颜色种子：front matter 的第一个 tag 优先，否则用文件名。
    private static func colorSeed(url: URL) -> String {
        if let handle = try? FileHandle(forReadingFrom: url) {
            defer { try? handle.close() }
            if let data = try? handle.read(upToCount: 4 * 1024), !data.isEmpty,
               let text = String(data: data, encoding: .utf8),
               let tag = MarkdownPlainText.frontMatterTags(text).first {
                return "tag:" + tag.lowercased()
            }
        }
        return "file:" + url.deletingPathExtension().lastPathComponent.lowercased()
    }

    /// FNV-1a + murmur3 雪崩混合：跨次启动稳定（不能用 Swift 的 Hasher，它每次进程随机加盐）。
    /// 不加雪崩时，中文短串的低位会聚集（实测三个不同 tag 都落到同一个桶）。
    private static func stableHash(_ string: String) -> Int {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in string.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01B3
        }
        hash ^= hash >> 33
        hash = hash &* 0xff51_afd7_ed55_8ccd
        hash ^= hash >> 33
        hash = hash &* 0xc4ce_b9fe_1a85_ec53
        hash ^= hash >> 33
        return Int(truncatingIfNeeded: hash)
    }

    private static let cache: NSCache<NSString, NSNumber> = {
        let cache = NSCache<NSString, NSNumber>()
        cache.countLimit = 4096
        return cache
    }()

    private static func hex(_ value: UInt32) -> NSColor {
        NSColor(
            calibratedRed: CGFloat((value >> 16) & 0xFF) / 255,
            green: CGFloat((value >> 8) & 0xFF) / 255,
            blue: CGFloat(value & 0xFF) / 255,
            alpha: 1
        )
    }
}
