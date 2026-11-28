import AppKit

/// 把 Markdown 块级结构翻译成可以在 NSTextView 里读的 NSAttributedString。
///
/// 范围（V1）：标题、段落、粗体/斜体/删除线/行内代码、链接、图片、有序/无序/任务列表、
/// 引用、围栏代码块、GFM 表格、水平线。不做 HTML 块、脚注、数学公式、脚注。
enum MarkdownRenderer {

    struct Theme {
        var text: NSColor
        var secondary: NSColor
        var accent: NSColor
        var codeBackground: NSColor
        var codeText: NSColor
        var quoteBar: NSColor
        var border: NSColor
        var headerBackground: NSColor
        var page: NSColor

        static func make(for appearance: NSAppearance?) -> Theme {
            let dark = appearance?.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            if dark {
                return Theme(
                    text: NSColor(calibratedRed: 0.90, green: 0.91, blue: 0.93, alpha: 1),
                    secondary: NSColor(calibratedRed: 0.62, green: 0.65, blue: 0.70, alpha: 1),
                    accent: NSColor(calibratedRed: 0.36, green: 0.64, blue: 1.0, alpha: 1),
                    codeBackground: NSColor(calibratedRed: 0.16, green: 0.17, blue: 0.20, alpha: 1),
                    codeText: NSColor(calibratedRed: 0.84, green: 0.86, blue: 0.90, alpha: 1),
                    quoteBar: NSColor(calibratedRed: 0.30, green: 0.33, blue: 0.38, alpha: 1),
                    border: NSColor(calibratedRed: 0.24, green: 0.26, blue: 0.30, alpha: 1),
                    headerBackground: NSColor(calibratedRed: 0.14, green: 0.15, blue: 0.17, alpha: 1),
                    page: NSColor(calibratedRed: 0.11, green: 0.115, blue: 0.13, alpha: 1)
                )
            }
            return Theme(
                text: NSColor(calibratedRed: 0.12, green: 0.13, blue: 0.15, alpha: 1),
                secondary: NSColor(calibratedRed: 0.36, green: 0.39, blue: 0.43, alpha: 1),
                accent: NSColor(calibratedRed: 0.05, green: 0.45, blue: 0.92, alpha: 1),
                codeBackground: NSColor(calibratedRed: 0.955, green: 0.960, blue: 0.968, alpha: 1),
                codeText: NSColor(calibratedRed: 0.16, green: 0.18, blue: 0.22, alpha: 1),
                quoteBar: NSColor(calibratedRed: 0.80, green: 0.83, blue: 0.86, alpha: 1),
                border: NSColor(calibratedRed: 0.84, green: 0.86, blue: 0.89, alpha: 1),
                headerBackground: NSColor(calibratedRed: 0.965, green: 0.972, blue: 0.980, alpha: 1),
                page: .white
            )
        }
    }

    /// - Parameters:
    ///   - baseURL: 文档所在目录，用来解析相对路径图片。
    ///   - contentWidth: 正文可用宽度（图片按它等比缩小）。
    static func attributed(markdown: String,
                           baseURL: URL?,
                           theme: Theme,
                           contentWidth: CGFloat) -> NSAttributedString {
        let blocks = MarkdownParser.parse(markdown, baseURL: baseURL)
        let output = NSMutableAttributedString()
        let body = NSFont.systemFont(ofSize: 14.5)

        for block in blocks {
            switch block {
            case .heading(let level, let inline):
                let size: CGFloat = [25, 20, 17, 15.5, 14.5, 14.5][min(max(level, 1), 6) - 1]
                let font = NSFont.systemFont(ofSize: size, weight: level <= 2 ? .bold : .semibold)
                let paragraph = paragraphStyle(before: level == 1 ? 4 : 20, after: level <= 2 ? 10 : 6)
                let piece = inlineString(inline, theme: theme, baseFont: font, baseColor: theme.text)
                piece.addAttribute(.paragraphStyle, value: paragraph,
                                   range: NSRange(location: 0, length: piece.length))
                piece.append(NSAttributedString(string: "\n", attributes: [.paragraphStyle: paragraph]))
                output.append(piece)

            case .paragraph(let inline):
                let paragraph = paragraphStyle(before: 0, after: 12)
                let piece = inlineString(inline, theme: theme, baseFont: body, baseColor: theme.text)
                piece.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: piece.length))
                piece.append(NSAttributedString(string: "\n", attributes: [.paragraphStyle: paragraph]))
                output.append(piece)

            case .code(let language, let text):
                if let language, !language.isEmpty {
                    let caption = NSMutableAttributedString(string: language + "\n", attributes: [
                        .font: NSFont.monospacedSystemFont(ofSize: 10.5, weight: .medium),
                        .foregroundColor: theme.secondary,
                        .paragraphStyle: codeParagraph(before: 14, after: 0)
                    ])
                    output.append(caption)
                }
                var code = "\n" + (text.isEmpty ? " " : text)
                if !code.hasSuffix("\n") { code += "\n" }
                let attributed = NSMutableAttributedString(string: code, attributes: [
                    .font: NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular),
                    .foregroundColor: theme.codeText,
                    .backgroundColor: theme.codeBackground,
                    .paragraphStyle: codeParagraph(before: language == nil ? 14 : 0,
                                                   after: 14)
                ])
                output.append(attributed)

            case .list(let items):
                var counters: [Int: Int] = [:]
                for (index, item) in items.enumerated() {
                    let level = min(item.level, 4)
                    var prefix: String
                    if let checked = item.checked {
                        prefix = checked ? "☑\t" : "☐\t"
                    } else if item.ordered {
                        let next = (counters[level] ?? 0) + 1
                        counters[level] = next
                        prefix = "\(next).\t"
                    } else {
                        prefix = level > 0 ? "◦\t" : "•\t"
                    }
                    let indent = CGFloat(20 + level * 18)
                    let paragraph = NSMutableParagraphStyle()
                    paragraph.firstLineHeadIndent = indent
                    paragraph.headIndent = indent + 22
                    paragraph.tabStops = [NSTextTab(textAlignment: .left, location: indent + 22)]
                    paragraph.paragraphSpacing = 5
                    paragraph.lineHeightMultiple = 1.22

                    let piece = inlineString(item.inline, theme: theme, baseFont: body, baseColor: theme.text)
                    let line = NSMutableAttributedString(string: prefix, attributes: [
                        .font: NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular),
                        .foregroundColor: item.checked == true ? theme.accent : theme.secondary
                    ])
                    line.append(piece)
                    line.addAttribute(.paragraphStyle, value: paragraph,
                                      range: NSRange(location: 0, length: line.length))
                    line.append(NSAttributedString(string: "\n", attributes: [.paragraphStyle: paragraph]))
                    output.append(line)
                    if index == items.count - 1 {
                        output.append(NSAttributedString(string: "\n", attributes: [
                            .font: NSFont.systemFont(ofSize: 4),
                            .paragraphStyle: paragraphStyle(before: 0, after: 4)
                        ]))
                    }
                }

            case .quote(let inline):
                let paragraph = NSMutableParagraphStyle()
                paragraph.firstLineHeadIndent = 14
                paragraph.headIndent = 30
                paragraph.paragraphSpacing = 10
                paragraph.lineHeightMultiple = 1.28
                let piece = inlineString(inline, theme: theme, baseFont: body, baseColor: theme.secondary)
                let bar = NSMutableAttributedString(string: "▍  ", attributes: [
                    .font: NSFont.systemFont(ofSize: 13),
                    .foregroundColor: theme.quoteBar
                ])
                bar.append(piece)
                bar.addAttributes([.paragraphStyle: paragraph, .obliqueness: 0.06],
                                  range: NSRange(location: 0, length: bar.length))
                output.append(bar)
                output.append(NSAttributedString(string: "\n", attributes: [
                    .font: NSFont.systemFont(ofSize: 6),
                    .paragraphStyle: paragraphStyle(before: 0, after: 6)
                ]))

            case .table(let header, let rows):
                output.append(table(header: header, rows: rows, theme: theme, body: body))

            case .rule:
                let attachment = NSTextAttachment()
                let ruleImage = NSImage(size: NSSize(width: max(1, contentWidth), height: 1))
                ruleImage.lockFocus()
                theme.border.setFill()
                NSRect(x: 0, y: 0, width: max(1, contentWidth), height: 1).fill()
                ruleImage.unlockFocus()
                attachment.image = ruleImage
                attachment.bounds = CGRect(x: 0, y: 0, width: max(1, contentWidth), height: 1)
                let ruleStyle = paragraphStyle(before: 18, after: 18)
                let line = NSMutableAttributedString(attachment: attachment)
                line.addAttribute(.paragraphStyle, value: ruleStyle,
                                  range: NSRange(location: 0, length: line.length))
                line.append(NSAttributedString(string: "\n", attributes: [.paragraphStyle: ruleStyle]))
                output.append(line)

            case .image(let alt, let url):
                output.append(imageBlock(alt: alt, url: url, theme: theme,
                                         contentWidth: contentWidth))

            }
        }

        return output
    }

    // MARK: - 行内 → 富文本

    private static func inlineString(_ runs: [MarkdownInline],
                                     theme: Theme,
                                     baseFont: NSFont,
                                     baseColor: NSColor) -> NSMutableAttributedString {
        let result = NSMutableAttributedString()
        for run in runs {
            let attributes = inlineAttributes(run, theme: theme, baseFont: baseFont, baseColor: baseColor)
            result.append(NSAttributedString(string: run.text, attributes: attributes))
        }
        return result
    }

    private static func inlineAttributes(_ run: MarkdownInline,
                                         theme: Theme,
                                         baseFont: NSFont,
                                         baseColor: NSColor) -> [NSAttributedString.Key: Any] {
        var font = baseFont
        var color = baseColor
        var attributes: [NSAttributedString.Key: Any] = [:]

        if run.code {
            font = NSFont.monospacedSystemFont(ofSize: max(11, baseFont.pointSize - 1.5),
                                               weight: run.bold ? .semibold : .regular)
            color = theme.codeText
            attributes[.backgroundColor] = theme.codeBackground
        } else if run.bold {
            font = NSFont.systemFont(ofSize: baseFont.pointSize, weight: .semibold)
        }

        if run.strike {
            attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
            attributes[.strikethroughColor] = theme.secondary
        }

        if let link = run.link {
            color = theme.accent
            attributes[.link] = link
            // 站内笔记链接不画下划线（像 Obsidian 的 wikilink），外部链接保留下划线以便区分
            let isLocalNote = link.isFileURL && link.pathExtension.lowercased() == "md"
            if !isLocalNote {
                attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
                attributes[.underlineColor] = theme.accent.withAlphaComponent(0.4)
            }
        }

        if run.italic {
            attributes[.obliqueness] = 0.16
        }

        attributes[.font] = font
        attributes[.foregroundColor] = color
        return attributes
    }

    // MARK: - 表格

    private static func table(header: [[MarkdownInline]],
                              rows: [[[MarkdownInline]]],
                              theme: Theme,
                              body: NSFont) -> NSAttributedString {
        let columns = max(header.count, rows.map(\.count).max() ?? 0)
        guard columns > 0 else { return NSAttributedString() }

        let table = NSTextTable()
        table.numberOfColumns = columns
        table.layoutAlgorithm = .automaticLayoutAlgorithm
        table.collapsesBorders = true
        table.hidesEmptyCells = false

        let result = NSMutableAttributedString()

        func cellText(_ inline: [MarkdownInline], header isHeader: Bool) -> NSAttributedString {
            let font = isHeader ? NSFont.systemFont(ofSize: 13, weight: .semibold) : NSFont.systemFont(ofSize: 13)
            let piece = inlineString(inline, theme: theme, baseFont: font, baseColor: theme.text)
            if piece.length == 0 { return NSAttributedString(string: " ") }
            return piece
        }

        func appendRow(_ cells: [[MarkdownInline]], rowIndex: Int, isHeader: Bool) {
            for column in 0..<columns {
                let run = cells.indices.contains(column) ? cells[column] : []
                let block = NSTextTableBlock(table: table, startingRow: rowIndex, rowSpan: 1,
                                             startingColumn: column, columnSpan: 1)
                block.setBorderColor(theme.border)
                block.setWidth(0.5, type: .absoluteValueType, for: .border)
                block.setWidth(9, type: .absoluteValueType, for: .padding)
                if isHeader {
                    block.backgroundColor = theme.headerBackground
                }

                let paragraph = NSMutableParagraphStyle()
                paragraph.textBlocks = [block]
                paragraph.lineHeightMultiple = 1.18

                let piece = NSMutableAttributedString(attributedString: cellText(run, header: isHeader))
                piece.addAttribute(.paragraphStyle, value: paragraph,
                                   range: NSRange(location: 0, length: piece.length))
                result.append(piece)
                result.append(NSAttributedString(string: "\n", attributes: [.paragraphStyle: paragraph]))
            }
        }

        appendRow(header, rowIndex: 0, isHeader: true)
        for (index, row) in rows.enumerated() {
            appendRow(row, rowIndex: index + 1, isHeader: false)
        }

        result.append(NSAttributedString(string: "\n", attributes: [
            .font: NSFont.systemFont(ofSize: 6),
            .paragraphStyle: paragraphStyle(before: 0, after: 8)
        ]))
        return result
    }

    // MARK: - 图片

    private static func imageBlock(alt: String,
                                   url: URL?,
                                   theme: Theme,
                                   contentWidth: CGFloat) -> NSAttributedString {
        guard let url, let image = NSImage(contentsOf: url), image.size.width > 0 else {
            let placeholder = NSMutableAttributedString(string: alt.isEmpty ? "（图片缺失）" : "（图片缺失：\(alt)）", attributes: [
                .font: NSFont.systemFont(ofSize: 12.5),
                .foregroundColor: theme.secondary,
                .paragraphStyle: paragraphStyle(before: 8, after: 12)
            ])
            return placeholder
        }

        let maxWidth = max(80, contentWidth)
        let scale = min(1, maxWidth / image.size.width)
        let size = NSSize(width: (image.size.width * scale).rounded(), height: (image.size.height * scale).rounded())

        let attachment = NSTextAttachment()
        attachment.image = image
        attachment.bounds = CGRect(x: 0, y: 0, width: size.width, height: size.height)

        let imageStyle = paragraphStyle(before: 10, after: alt.isEmpty ? 12 : 2)
        let result = NSMutableAttributedString(attachment: attachment)
        result.addAttribute(.paragraphStyle, value: imageStyle,
                            range: NSRange(location: 0, length: result.length))
        result.append(NSAttributedString(string: "\n", attributes: [.paragraphStyle: imageStyle]))
        if !alt.isEmpty {
            let caption = NSMutableAttributedString(string: "\n" + alt, attributes: [
                .font: NSFont.systemFont(ofSize: 11.5),
                .foregroundColor: theme.secondary,
                .paragraphStyle: paragraphStyle(before: 0, after: 14)
            ])
            result.append(caption)
        }
        return result
    }

    // MARK: - 段落样式

    private static func paragraphStyle(before: CGFloat, after: CGFloat) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.paragraphSpacingBefore = before
        style.paragraphSpacing = after
        style.lineHeightMultiple = 1.28
        style.lineBreakMode = .byWordWrapping
        return style
    }

    private static func codeParagraph(before: CGFloat, after: CGFloat) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.firstLineHeadIndent = 14
        style.headIndent = 14
        style.tailIndent = -14
        style.paragraphSpacingBefore = before
        style.paragraphSpacing = after
        style.lineSpacing = 2
        return style
    }
}
