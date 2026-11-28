import Foundation

/// 一段行内文本及其样式（渲染层再翻译成 NSAttributedString）。
struct MarkdownInline: Hashable {
    var text: String = ""
    var bold = false
    var italic = false
    var code = false
    var strike = false
    /// 链接目标（`[文字](url)` 或 `<https://…>`）。
    var link: URL?
    /// 图片（`![alt](src)`）：`text` 存 alt，`link` 存解析后的地址。
    var isImage = false
}

/// 块级结构。只覆盖阅读 Markdown 真正需要的那些（不含 HTML 块、脚注、数学公式）。
enum MarkdownBlock {
    struct ListItem {
        /// 缩进层级，0 为顶层。
        var level: Int
        var ordered: Bool
        /// 任务列表：[ ] / [x]，非任务列表为 nil。
        var checked: Bool?
        var inline: [MarkdownInline]
    }

    case heading(level: Int, inline: [MarkdownInline])
    case paragraph([MarkdownInline])
    case code(language: String?, text: String)
    case list(items: [ListItem])
    case quote(inline: [MarkdownInline])
    case table(header: [[MarkdownInline]], rows: [[[MarkdownInline]]])
    case rule
    case image(alt: String, url: URL?)
}

enum MarkdownParser {

    /// 解析入口。`baseURL` 用来把相对路径图片解析成可读的文件 URL。
    static func parse(_ raw: String, baseURL: URL?) -> [MarkdownBlock] {
        let source = MarkdownPlainText.stripFrontMatter(raw)
        let lines = source.replacingOccurrences(of: "\r\n", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map(String.init)

        var blocks: [MarkdownBlock] = []
        var i = 0

        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.isEmpty { i += 1; continue }

            // 围栏代码块
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                let fence = String(trimmed.prefix(3))
                let language = trimmed.dropFirst(3).trimmingCharacters(in: .whitespaces)
                var body: [String] = []
                i += 1
                while i < lines.count, !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(fence) {
                    body.append(lines[i])
                    i += 1
                }
                if i < lines.count { i += 1 }   // 跳过收尾围栏
                blocks.append(.code(language: language.isEmpty ? nil : language,
                                    text: body.joined(separator: "\n")))
                continue
            }

            // 标题
            if let heading = headingMatch(trimmed) {
                blocks.append(.heading(level: heading.level, inline: inline(heading.text, baseURL: baseURL)))
                i += 1
                continue
            }

            // 水平线
            if isRule(trimmed) {
                blocks.append(.rule)
                i += 1
                continue
            }

            // 表格：当前行含竖线，下一行是分隔行
            if trimmed.contains("|"), i + 1 < lines.count, isTableSeparator(lines[i + 1]) {
                let header = cells(trimmed, baseURL: baseURL)
                var rows: [[[MarkdownInline]]] = []
                i += 2
                while i < lines.count {
                    let rowLine = lines[i].trimmingCharacters(in: .whitespaces)
                    guard rowLine.contains("|"), !isTableSeparator(rowLine) else { break }
                    rows.append(cells(rowLine, baseURL: baseURL))
                    i += 1
                }
                blocks.append(.table(header: header, rows: rows))
                continue
            }

            // 引用（连续以 > 开头的行合并）
            if trimmed.hasPrefix(">") {
                var quoteLines: [String] = []
                while i < lines.count {
                    let quoteLine = lines[i].trimmingCharacters(in: .whitespaces)
                    guard quoteLine.hasPrefix(">") else { break }
                    quoteLines.append(String(quoteLine.dropFirst()).trimmingCharacters(in: .whitespaces))
                    i += 1
                }
                // 去掉 callout 标记 `[!note]`
                let joined = quoteLines
                    .map { $0.replacingOccurrences(of: "^\\[![^\\]]+\\]\\s*", with: "", options: .regularExpression) }
                    .filter { !$0.isEmpty }
                    .joined(separator: " ")
                if !joined.isEmpty {
                    blocks.append(.quote(inline: self.inline(joined, baseURL: baseURL)))
                }
                continue
            }

            // 列表
            if listItem(trimmed) != nil {
                var items: [MarkdownBlock.ListItem] = []
                while i < lines.count {
                    let candidate = lines[i]
                    let candidateTrimmed = candidate.trimmingCharacters(in: .whitespaces)
                    guard let parsed = listItem(candidateTrimmed) else { break }
                    let indent = candidate.prefix { $0 == " " || $0 == "\t" }.count
                    let level = max(0, indent / 2)
                    var text = parsed.text
                    var checked: Bool? = nil
                    if let match = text.range(of: "^\\[([ xX])\\]\\s+", options: .regularExpression) {
                        checked = text[match].lowercased().contains("x")
                        text.removeSubrange(match)
                    }
                    items.append(.init(level: level, ordered: parsed.ordered, checked: checked,
                                       inline: inline(text, baseURL: baseURL)))
                    i += 1
                }
                blocks.append(.list(items: items))
                continue
            }

            // 独占一段的图片
            if let image = standaloneImage(trimmed, baseURL: baseURL) {
                blocks.append(image)
                i += 1
                continue
            }

            // 段落：连续非空行合并（行尾两个空格 = 硬换行）
            var paragraphLines: [String] = []
            while i < lines.count {
                let candidate = lines[i]
                let candidateTrimmed = candidate.trimmingCharacters(in: .whitespaces)
                if candidateTrimmed.isEmpty { break }
                if candidateTrimmed.hasPrefix("```") || candidateTrimmed.hasPrefix("~~~") { break }
                if headingMatch(candidateTrimmed) != nil { break }
                if candidateTrimmed.hasPrefix(">") { break }
                if listItem(candidateTrimmed) != nil { break }
                if isRule(candidateTrimmed) { break }
                if candidateTrimmed.contains("|"), i + 1 < lines.count, isTableSeparator(lines[i + 1]) { break }
                paragraphLines.append(candidateTrimmed)
                i += 1
            }
            if !paragraphLines.isEmpty {
                let joined = paragraphLines
                    .map { $0.hasSuffix("  ") ? $0 + "\u{2028}" : $0 }
                    .joined(separator: " ")
                blocks.append(.paragraph(inline(joined, baseURL: baseURL)))
            } else {
                i += 1
            }
        }

        return blocks
    }

    // MARK: - 行内解析

    static func inline(_ text: String, baseURL: URL?) -> [MarkdownInline] {
        var runs: [MarkdownInline] = []
        var plain = ""
        var index = text.startIndex

        func flush() {
            if !plain.isEmpty { runs.append(MarkdownInline(text: plain)); plain = "" }
        }

        func append(_ run: MarkdownInline) {
            flush()
            runs.append(run)
        }

        while index < text.endIndex {
            let char = text[index]

            // 转义
            if char == "\\" {
                let next = text.index(after: index)
                if next < text.endIndex, "\\`*_{}[]()#+-.!|~>".contains(text[next]) {
                    plain.append(text[next])
                    index = text.index(after: next)
                    continue
                }
            }

            // 行内代码
            if char == "`" {
                if let close = find("`", in: text, from: text.index(after: index)) {
                    var run = MarkdownInline(text: String(text[text.index(after: index)..<close]))
                    run.code = true
                    append(run)
                    index = text.index(after: close)
                    continue
                }
            }

            // 图片 ![alt](src)
            if char == "!", text.index(after: index) < text.endIndex, text[text.index(after: index)] == "[" {
                if let (alt, target, end) = link(at: text.index(after: index), in: text) {
                    var run = MarkdownInline(text: alt, link: resolve(target, baseURL: baseURL))
                    run.isImage = true
                    append(run)
                    index = end
                    continue
                }
            }

            // 链接 [text](url) 与 wiki 链接 [[note]]
            if char == "[" {
                if let (label, target, end) = link(at: index, in: text) {
                    var run = MarkdownInline(text: label, link: resolve(target, baseURL: baseURL))
                    run.bold = false
                    append(run)
                    index = end
                    continue
                }
                if let (label, end) = wikiLink(at: index, in: text) {
                    var run = MarkdownInline(text: label)
                    // Obsidian 风格的 [[笔记名]]：同目录能找得到就当成内部链接，点了直接跳过去
                    if let baseURL {
                        for candidate in [label + ".md", label] {
                            let target = baseURL.appendingPathComponent(candidate)
                            if FileManager.default.fileExists(atPath: target.path) {
                                run.link = target
                                break
                            }
                        }
                    }
                    append(run)
                    index = end
                    continue
                }
            }

            // 粗体 / 斜体 / 删除线
            if char == "*" || char == "_" || char == "~" {
                if let (delimiter, style) = emphasisDelimiter(text, at: index) {
                    let contentStart = text.index(index, offsetBy: delimiter.count)
                    if let close = find(delimiter, in: text, from: contentStart) {
                        let innerText = String(text[contentStart..<close])
                        var inner = inline(innerText, baseURL: baseURL)
                        for idx in inner.indices {
                            switch style {
                            case .bold: inner[idx].bold = true
                            case .italic: inner[idx].italic = true
                            case .strike: inner[idx].strike = true
                            }
                        }
                        flush()
                        runs.append(contentsOf: inner)
                        index = text.index(close, offsetBy: delimiter.count)
                        continue
                    }
                }
            }

            // 自动链接 <https://…>
            if char == "<" {
                if let close = find(">", in: text, from: text.index(after: index)) {
                    let inner = String(text[text.index(after: index)..<close])
                    if inner.hasPrefix("http://") || inner.hasPrefix("https://") {
                        var run = MarkdownInline(text: inner, link: URL(string: inner))
                        run.link = URL(string: inner)
                        append(run)
                        index = text.index(after: close)
                        continue
                    }
                }
            }

            plain.append(char)
            index = text.index(after: index)
        }

        flush()
        return runs
    }

    private enum EmphasisStyle { case bold, italic, strike }

    private static func emphasisDelimiter(_ text: String, at index: String.Index) -> (String, EmphasisStyle)? {
        let rest = text[index...]
        if rest.hasPrefix("**") || rest.hasPrefix("__") {
            return (String(rest.prefix(2)), .bold)
        }
        if rest.hasPrefix("~~") {
            return ("~~", .strike)
        }
        if rest.hasPrefix("*") || rest.hasPrefix("_") {
            // 列表符号 / 乘号不当作强调：后面紧跟空格就放弃
            let next = text.index(after: index)
            if next < text.endIndex, text[next].isWhitespace { return nil }
            return (String(text[index]), .italic)
        }
        return nil
    }

    private static func find(_ needle: String, in text: String, from start: String.Index) -> String.Index? {
        var cursor = start
        while cursor < text.endIndex {
            if text[cursor...].hasPrefix(needle) { return cursor }
            // 跳过转义的下一个字符
            if text[cursor] == "\\" {
                cursor = text.index(cursor, offsetBy: 2, limitedBy: text.endIndex) ?? text.endIndex
                continue
            }
            cursor = text.index(after: cursor)
        }
        return nil
    }

    /// 解析 `[label](target)`，从 `[` 的位置开始。返回（label, target, 结束后位置）。
    private static func link(at start: String.Index, in text: String) -> (String, String, String.Index)? {
        guard start < text.endIndex, text[start] == "[" else { return nil }
        guard let closeBracket = find("]", in: text, from: text.index(after: start)) else { return nil }
        let afterBracket = text.index(after: closeBracket)
        guard afterBracket < text.endIndex, text[afterBracket] == "(" else { return nil }
        guard let closeParen = find(")", in: text, from: text.index(after: afterBracket)) else { return nil }
        let label = String(text[text.index(after: start)..<closeBracket])
        var target = String(text[text.index(after: afterBracket)..<closeParen])
        // 去掉 title："path" "title"
        if let space = target.firstIndex(where: { $0 == " " || $0 == "\"" }) {
            target = String(target[..<space])
        }
        return (label, target, text.index(after: closeParen))
    }

    private static func wikiLink(at start: String.Index, in text: String) -> (String, String.Index)? {
        guard text[start...].hasPrefix("[[") else { return nil }
        let innerStart = text.index(start, offsetBy: 2)
        guard let close = find("]]", in: text, from: innerStart) else { return nil }
        let inner = String(text[innerStart..<close])
        let label = inner.split(separator: "|").last.map(String.init) ?? inner
        return (label.replacingOccurrences(of: ".md", with: ""), text.index(close, offsetBy: 2))
    }

    private static func resolve(_ target: String, baseURL: URL?) -> URL? {
        let trimmed = target.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://") || trimmed.hasPrefix("mailto:") {
            return URL(string: trimmed)
        }
        if trimmed.hasPrefix("#") { return nil }
        if trimmed.hasPrefix("file://") { return URL(string: trimmed) }
        let decoded = trimmed.removingPercentEncoding ?? trimmed
        guard let baseURL else { return URL(string: decoded) }
        return URL(fileURLWithPath: decoded, relativeTo: baseURL).standardizedFileURL
    }

    // MARK: - 行级判定

    private static func headingMatch(_ line: String) -> (level: Int, text: String)? {
        guard let match = line.range(of: "^#{1,6}\\s+", options: .regularExpression) else { return nil }
        let level = line[line.startIndex..<match.upperBound].filter { $0 == "#" }.count
        let text = String(line[match.upperBound...]).trimmingCharacters(in: .whitespaces)
        return (level, text.replacingOccurrences(of: "\\s+#+\\s*$", with: "", options: .regularExpression))
    }

    private static func isRule(_ line: String) -> Bool {
        let stripped = line.replacingOccurrences(of: " ", with: "")
        guard stripped.count >= 3 else { return false }
        return stripped.allSatisfy { $0 == "-" } || stripped.allSatisfy { $0 == "*" } || stripped.allSatisfy { $0 == "_" }
    }

    private static func isTableSeparator(_ line: String) -> Bool {
        let stripped = line.trimmingCharacters(in: .whitespaces)
        guard stripped.contains("-"), stripped.contains("|") || stripped.hasPrefix("-") else { return false }
        return stripped.removingAll { $0 == "|" || $0 == "-" || $0 == ":" || $0 == " " }.isEmpty
    }

    private static func cells(_ line: String, baseURL: URL?) -> [[MarkdownInline]] {
        var body = line.trimmingCharacters(in: .whitespaces)
        if body.hasPrefix("|") { body.removeFirst() }
        if body.hasSuffix("|") { body.removeLast() }
        return body.split(separator: "|", omittingEmptySubsequences: false)
            .map { inline(String($0).trimmingCharacters(in: .whitespaces), baseURL: baseURL) }
    }

    private static func listItem(_ line: String) -> (ordered: Bool, text: String)? {
        if let match = line.range(of: "^(\\s*)([-*+])\\s+", options: .regularExpression) {
            return (false, String(line[match.upperBound...]))
        }
        if let match = line.range(of: "^(\\s*)\\d+[.)]\\s+", options: .regularExpression) {
            return (true, String(line[match.upperBound...]))
        }
        return nil
    }

    private static func standaloneImage(_ line: String, baseURL: URL?) -> MarkdownBlock? {
        guard line.hasPrefix("!["), let (alt, target, end) = imageLink(line, baseURL: baseURL),
              end == line.endIndex else { return nil }
        return .image(alt: alt, url: target)
    }

    private static func imageLink(_ line: String, baseURL: URL?) -> (String, URL?, String.Index)? {
        guard line.hasPrefix("!["), let closeBracket = find("]", in: line, from: line.index(line.startIndex, offsetBy: 2)) else {
            return nil
        }
        let alt = String(line[line.index(line.startIndex, offsetBy: 2)..<closeBracket])
        let after = line.index(after: closeBracket)
        guard after < line.endIndex, line[after] == "(" else { return nil }
        guard let closeParen = find(")", in: line, from: line.index(after: after)) else { return nil }
        let target = String(line[line.index(after: after)..<closeParen])
        return (alt, resolve(target, baseURL: baseURL), line.index(after: closeParen))
    }
}

private extension String {
    func removingAll(where predicate: (Character) -> Bool) -> String {
        String(filter { !predicate($0) })
    }
}
