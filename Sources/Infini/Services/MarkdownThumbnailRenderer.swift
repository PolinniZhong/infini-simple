import AppKit
import CoreText
import CoreGraphics

/// Markdown 卡片的缩略图：把文档画成一张「标题优先」的纸面。
///
/// 为什么要按档位改构图（v0.31.0）：
///   50% 档卡片只有 150pt 高，原来的「小标题 + 多行正文」缩下去只剩一页灰字，
///   用户认不出是哪篇。现在按缩略图档位做两级：
///   - 小档（≤320px，50% 缩放）：**只画标题 + MD 角标 + 文件名**，标题约占卡片高度的 8%；
///   - 大档（≥640px）：标题 + 分隔线 + 正文前几行 + 文件名。
///   这与 Heptabase「低缩放只留标题」的做法一致（见 docs/research/markdown-reading-paradigm.md §3）。
///
/// 为什么不用 QuickLook：系统对 `.md` 的 QuickLook 只渲染源码（实测见
/// `docs/research/document-preview.md`），没有排版；这里用 CoreText 画，
/// 纯 CG/CoreText、后台线程安全，和 `ThumbnailEngine` 的圆角烘焙链路一致。
enum MarkdownThumbnailRenderer {

    /// A4 竖向比例（595 / 842），与 `MediaItem.markdownPageSize` 同一个口径。
    static let pageAspect: CGFloat = 595.0 / 842.0

    static func render(url: URL, maxPixel: CGFloat) -> NSImage? {
        guard let raw = readText(url) else { return nil }
        let preview = MarkdownPlainText.preview(raw, maxLines: 40)
        let fileName = url.deletingPathExtension().lastPathComponent
        let title = preview.title == "未命名文档" ? fileName : preview.title

        let pixelHeight = (maxPixel * ThumbnailEngine.renderScale).rounded()
        let pixelWidth = (pixelHeight * pageAspect).rounded()
        guard pixelHeight >= 16, pixelWidth >= 16 else { return nil }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let ctx = CGContext(
            data: nil,
            width: Int(pixelWidth),
            height: Int(pixelHeight),
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else { return nil }

        let page = CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight)
        // 纸色：按标签/文件名的稳定哈希取淡色，文档一多也能靠颜色分组
        let tint = DocTint.resolve(url: url)
        ctx.setFillColor(tint.background.cgColor)
        ctx.fill(page)

        // 纸张描边：同色系深一档，多张卡片贴在一起时边界不糊
        ctx.setStrokeColor(tint.border.cgColor)
        ctx.setLineWidth(ThumbnailEngine.renderScale)
        ctx.stroke(page.insetBy(dx: 0.5, dy: 0.5))

        let h = pixelHeight
        let insetX = (pixelWidth * 0.095).rounded()
        let contentWidth = pixelWidth - insetX * 2
        guard contentWidth > 8 else { return nil }

        // 固定版式：所有卡片用同一套绝对坐标，标题长短不再让内容上下漂移
        //   - MD 角标：左上，顶栏内
        //   - 标题：顶边固定 10% 处，最多 4 行，字号固定（不再逐档缩小）
        //   - 描述：标题「四行的底边」再下移 15% 处固定，最多 2 行
        // 这样即使标题只有一行，描述也停在同一个位置；四行时两者仍留 15% 的间隔，不会重叠。
        let titleTopRatio: CGFloat = 0.20        // 标题顶边：卡片高度的 20%（v0.35 下移 10%）
        let titleSize = h * 0.0835                // 标题字号：8.35% 卡高（再减 4px@2x）
        let titleLineHeight = titleSize * 1.16
        let titleMaxLines: CGFloat = 4
        let descTopRatio: CGFloat = 0.71          // 描述顶边：固定 71%（v0.35 下移 5%；四行标题底边 58.7%）
        let descSize = h * 0.0515
        let descLineHeight = descSize * 1.45

        let pillHeight = max(h * 0.032, 10)
        let pillWidth = min(contentWidth * 0.42, pillHeight * 3.0)
        let pill = CGRect(x: insetX, y: page.maxY - h * 0.045 - pillHeight,
                          width: pillWidth, height: pillHeight)
        ctx.setFillColor(tint.badge.cgColor)
        ctx.addPath(CGPath(roundedRect: pill, cornerWidth: pillHeight / 2,
                           cornerHeight: pillHeight / 2, transform: nil))
        ctx.fillPath()
        drawCentered("MD", font: font(size: pillHeight * 0.56, bold: true),
                     color: DocTint.inkSecondary.cgColor,
                     rect: pill, context: ctx)

        let summary = coverSummary(preview)
        let titleTopY = page.maxY - h * titleTopRatio
        drawWrapped(
            title,
            font: font(size: titleSize, bold: true),
            color: DocTint.ink.cgColor,
            lineHeight: titleLineHeight,
            maxLines: Int(titleMaxLines),
            x: insetX,
            top: titleTopY,
            width: contentWidth,
            context: ctx
        )

        // 描述：固定 66% 处（与标题行数无关），最多两行
        let descTopY = page.maxY - h * descTopRatio
        if !summary.isEmpty {
            drawWrapped(
                summary,
                font: font(size: descSize, bold: false),
                color: DocTint.inkSecondary.cgColor,
                lineHeight: descLineHeight,
                maxLines: 2,
                x: insetX,
                top: descTopY,
                width: contentWidth,
                context: ctx
            )
        }

        guard let cg = ctx.makeImage() else { return nil }
        return NSImage(
            cgImage: cg,
            size: NSSize(width: CGFloat(cg.width) / ThumbnailEngine.renderScale,
                         height: CGFloat(cg.height) / ThumbnailEngine.renderScale)
        )
    }

    private static func measureLine(_ text: String, font: CTFont) -> CGFloat {
        let string = NSAttributedString(string: text, attributes: [.font: font])
        return CGFloat(CTLineGetTypographicBounds(CTLineCreateWithAttributedString(string), nil, nil, nil))
    }

    /// 封面概要：正文第一段的第一句，截到一行能放下的长度（书封面上的副标题）。
    private static func coverSummary(_ preview: (title: String, headings: [String], lines: [String])) -> String {
        guard let first = preview.lines.first else { return "" }
        var text = first
        for separator in ["。", "？", "！", "；", ". "] {
            if let range = text.range(of: separator) {
                let sentence = String(text[..<range.upperBound])
                if sentence.count >= 6 { text = sentence; break }
            }
        }
        if text.count > 46 {
            var cut = String(text.prefix(46))
            // 不要在「——」「·」这类连接符后面断，读起来像句子没说完
            cut = cut.replacingOccurrences(of: "[—－·\\-]+$", with: "", options: .regularExpression)
            text = cut + "…"
        }
        return text
    }

    // MARK: - 绘制

    private static func font(size: CGFloat, bold: Bool) -> CTFont {
        let base = CTFontCreateUIFontForLanguage(.system, size, nil)
            ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
        guard bold else { return base }
        return CTFontCreateCopyWithSymbolicTraits(base, size, nil, .boldTrait, .boldTrait) ?? base
    }

    private static func attributed(_ text: String, font: CTFont, color: CGColor,
                                   lineHeight: CGFloat, alignment: CTTextAlignment) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.alignment = alignment == .center ? .center : .left
        style.minimumLineHeight = lineHeight
        style.maximumLineHeight = lineHeight
        style.lineBreakMode = .byWordWrapping
        return NSAttributedString(string: text, attributes: [
            .font: font,
            .foregroundColor: NSColor(cgColor: color) ?? .black,
            .paragraphStyle: style
        ])
    }

    /// 量一段文字在给定宽度、行高下需要多少高度（用于标题自适应）。
    private static func measureHeight(_ text: String, font: CTFont,
                                      width: CGFloat, lineHeight: CGFloat) -> CGFloat {
        guard !text.isEmpty else { return 0 }
        let string = attributed(text, font: font, color: CGColor(gray: 0, alpha: 1),
                                lineHeight: lineHeight, alignment: .left)
        let framesetter = CTFramesetterCreateWithAttributedString(string)
        return CTFramesetterSuggestFrameSizeWithConstraints(
            framesetter, CFRange(location: 0, length: 0), nil,
            CGSize(width: width, height: .greatestFiniteMagnitude), nil
        ).height
    }

    /// 画一段可换行的文字（从 `top` 往下），返回实际占用的高度。
    @discardableResult
    private static func drawParagraph(_ text: String, font: CTFont, color: CGColor,
                                      lineHeight: CGFloat, rect: CGRect, top: CGFloat,
                                      context: CGContext) -> CGFloat {
        guard !text.isEmpty else { return 0 }
        let string = attributed(text, font: font, color: color, lineHeight: lineHeight, alignment: .left)
        let framesetter = CTFramesetterCreateWithAttributedString(string)
        let suggested = CTFramesetterSuggestFrameSizeWithConstraints(
            framesetter, CFRange(location: 0, length: 0), nil,
            CGSize(width: rect.width, height: .greatestFiniteMagnitude), nil
        )
        var fittedLines = max(1, floor(min(suggested.height, rect.height) / lineHeight))
        // 内容被截断时少画一行，避免最后一行只剩上半截
        if suggested.height > rect.height + 0.5 {
            fittedLines = max(1, fittedLines - 1)
        }
        let height = min(suggested.height, fittedLines * lineHeight)
        let frameRect = CGRect(x: rect.minX, y: top - height, width: rect.width, height: height)
        let path = CGPath(rect: frameRect, transform: nil)
        var frame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0), path, nil)

        // 放不下就截断并补「…」：CoreText 自己不会加省略号，直接画会半句话戛然而止
        let visible = CTFrameGetVisibleStringRange(frame)
        let total = string.length
        if visible.length < total {
            let ns = string.string as NSString
            let keep = max(0, min(visible.length, total) - 2)
            let cut = ns.substring(to: keep).trimmingCharacters(in: .whitespacesAndNewlines)
            let truncated = attributed(cut + "…", font: font, color: color,
                                       lineHeight: lineHeight, alignment: .left)
            let retrySetter = CTFramesetterCreateWithAttributedString(truncated)
            frame = CTFramesetterCreateFrame(retrySetter, CFRange(location: 0, length: 0), path, nil)
        }

        CTFrameDraw(frame, context)
        return height
    }

    /// 逐字换行（中文按字断，英文按字符近似）：固定版式要求行数和位置完全可预测，
    /// 不依赖 CTFrame 的裁剪行为（实测 CTFrame 在固定高度下会少画一行）。
    private static func drawWrapped(_ text: String, font: CTFont, color: CGColor,
                                    lineHeight: CGFloat, maxLines: Int,
                                    x: CGFloat, top: CGFloat, width: CGFloat,
                                    context: CGContext) {
        guard !text.isEmpty, maxLines > 0 else { return }
        let characters = Array(text)
        var lines: [String] = []
        var current = ""

        for character in characters {
            let candidate = current + String(character)
            if measureLine(candidate, font: font) > width, !current.isEmpty {
                lines.append(current)
                current = String(character)
                if lines.count == maxLines { break }
            } else {
                current = candidate
            }
        }
        if lines.count < maxLines, !current.isEmpty { lines.append(current) }

        let drawnCount = lines.reduce(0) { $0 + $1.count }
        if drawnCount < characters.count, var last = lines.last {
            while measureLine(last + "…", font: font) > width, !last.isEmpty { last.removeLast() }
            lines[lines.count - 1] = last + "…"
        }

        let ascent = CTFontGetAscent(font)
        var cursor = top
        for line in lines {
            let string = NSAttributedString(string: line, attributes: [
                .font: font,
                .foregroundColor: NSColor(cgColor: color) ?? .black
            ])
            context.saveGState()
            context.setFillColor(color)
            context.textPosition = CGPoint(x: x, y: cursor - ascent)
            CTLineDraw(CTLineCreateWithAttributedString(string), context)
            context.restoreGState()
            cursor -= lineHeight
        }
    }

    /// 单行、超宽截断。
    private static func drawTruncated(_ text: String, font: CTFont, color: CGColor,
                                      x: CGFloat, baseline: CGFloat, maxWidth: CGFloat,
                                      context: CGContext) {
        guard !text.isEmpty else { return }
        let string = NSAttributedString(string: text, attributes: [
            .font: font,
            .foregroundColor: NSColor(cgColor: color) ?? .black
        ])
        var line = CTLineCreateWithAttributedString(string)
        if CTLineGetTypographicBounds(line, nil, nil, nil) > Double(maxWidth) {
            let ellipsis = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: [
                .font: font,
                .foregroundColor: NSColor(cgColor: color) ?? .black
            ]))
            if let truncated = CTLineCreateTruncatedLine(line, Double(maxWidth), .end, ellipsis) {
                line = truncated
            }
        }
        context.saveGState()
        context.setFillColor(color)
        context.textPosition = CGPoint(x: x, y: baseline)
        CTLineDraw(line, context)
        context.restoreGState()
    }

    /// 在矩形里居中画一行（用于 MD 胶囊）。
    private static func drawCentered(_ text: String, font: CTFont, color: CGColor,
                                     rect: CGRect, context: CGContext) {
        let string = NSAttributedString(string: text, attributes: [
            .font: font,
            .foregroundColor: NSColor(cgColor: color) ?? .black
        ])
        let line = CTLineCreateWithAttributedString(string)
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        _ = CTLineGetTypographicBounds(line, &ascent, &descent, nil)
        let width = CTLineGetTypographicBounds(line, nil, nil, nil)
        context.saveGState()
        context.textPosition = CGPoint(x: rect.midX - CGFloat(width) / 2,
                                       y: rect.midY - (ascent - descent) / 2)
        CTLineDraw(line, context)
        context.restoreGState()
    }

    // MARK: - 读文件

    static func readText(_ url: URL) -> String? {
        // 卡片只需要开头几行：限读 64 KB，避免把超大笔记整个读进内存
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let data = (try? handle.read(upToCount: 64 * 1024)) ?? Data()
        guard !data.isEmpty else { return "" }
        return String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .isoLatin1)
    }
}

/// 从 Markdown 源码里抽「标题 + 正文前几行」的纯文本，用于卡片缩略图。
/// 只做展示用的粗抽取，真正的排版由 `MarkdownRenderer` 负责。
enum MarkdownPlainText {

    static func preview(_ raw: String, maxLines: Int) -> (title: String, headings: [String], lines: [String]) {
        let source = stripFrontMatter(raw)
        var title: String?
        var headings: [String] = []
        var lines: [String] = []

        for rawLine in source.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(rawLine).trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }

            // 表格分隔行、水平线、围栏行：不是正文
            if line.allSatisfy({ $0 == "-" || $0 == "|" || $0 == ":" || $0 == " " }) { continue }
            if line.hasPrefix("```") || line.hasPrefix("~~~") { continue }

            var text = line
            // 标题
            if let match = text.range(of: "^#{1,6}\\s+", options: .regularExpression) {
                let heading = String(text[match.upperBound...])
                let level = text.distance(from: text.startIndex, to: match.upperBound)
                text = heading
                if title == nil, level <= 2 {
                    title = cleanInline(heading)
                    continue
                }
                if level == 2 || level == 3 {
                    let cleaned = cleanInline(heading)
                    if !cleaned.isEmpty, headings.count < 6 { headings.append(cleaned) }
                    continue
                }
            }
            // 列表 / 引用 / 任务框
            text = text.replacingOccurrences(of: "^(\\s*)([-*+]|\\d+\\.)\\s+(\\[[ xX]\\]\\s+)?",
                                             with: "", options: .regularExpression)
            text = text.replacingOccurrences(of: "^(\\s*)>\\s?", with: "", options: .regularExpression)
            // 表格行不进卡片摘要（一行行单元格拼起来只会变成噪音）
            if text.hasPrefix("|") { continue }
            text = cleanInline(text)
            guard !text.isEmpty else { continue }
            lines.append(text)
            if lines.count >= maxLines { break }
        }

        let fallbackTitle = title?.isEmpty == false ? title! : "未命名文档"
        return (fallbackTitle, headings, lines)
    }

    /// 去掉行内标记：图片/链接取可读文本、去掉强调与行内代码的反引号、去掉裸 HTML。
    static func cleanInline(_ input: String) -> String {
        var text = input
        text = text.replacingOccurrences(of: "!\\[([^\\]]*)\\]\\([^)]*\\)", with: "$1", options: .regularExpression)
        text = text.replacingOccurrences(of: "\\[([^\\]]+)\\]\\([^)]*\\)", with: "$1", options: .regularExpression)
        text = text.replacingOccurrences(of: "\\[\\[([^\\]|]+)(\\|[^\\]]+)?\\]\\]", with: "$1", options: .regularExpression)
        text = text.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: "(\\*\\*|__|~~|`)", with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: "(?<!\\*)\\*(?!\\*)", with: "", options: .regularExpression)
        return text.trimmingCharacters(in: .whitespaces)
    }

    /// 从 front matter 里取 tags（支持 `tags: [a, b]` 与 `tags:\n  - a` 两种写法）。
    static func frontMatterTags(_ raw: String) -> [String] {
        let lines = raw.split(separator: "\n", omittingEmptySubsequences: false)
        guard let first = lines.first, first.trimmingCharacters(in: .whitespaces) == "---" else { return [] }
        var inTags = false
        var tags: [String] = []
        for (index, line) in lines.enumerated() where index > 0 {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed == "---" { break }
            if trimmed.hasPrefix("tags:") || trimmed.hasPrefix("tag:") {
                inTags = true
                let inline = trimmed.split(separator: ":", maxSplits: 1).last.map(String.init) ?? ""
                let cleaned = inline.trimmingCharacters(in: CharacterSet(charactersIn: " []"))
                if !cleaned.isEmpty {
                    tags.append(contentsOf: cleaned.split(separator: ",").map {
                        $0.trimmingCharacters(in: CharacterSet(charactersIn: " \"\""))
                    })
                }
                continue
            }
            if inTags {
                if trimmed.hasPrefix("- ") {
                    tags.append(trimmed.dropFirst(2).trimmingCharacters(in: CharacterSet(charactersIn: " \"\"")))
                } else if !trimmed.isEmpty {
                    inTags = false
                }
            }
        }
        return tags.filter { !$0.isEmpty }
    }

    /// 去掉 YAML front matter（Obsidian 笔记常见），避免卡片第一屏全是元数据。
    static func stripFrontMatter(_ raw: String) -> String {
        let lines = raw.split(separator: "\n", omittingEmptySubsequences: false)
        guard let first = lines.first, first.trimmingCharacters(in: .whitespaces) == "---" else {
            return raw
        }
        for (index, line) in lines.enumerated() where index > 0 {
            if line.trimmingCharacters(in: .whitespaces) == "---" {
                return lines[(index + 1)...].joined(separator: "\n")
            }
        }
        return raw
    }
}
