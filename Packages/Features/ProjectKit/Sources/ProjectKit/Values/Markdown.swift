import Foundation

/// The block structure of a model's reply: what OpenConvoy draws as paragraphs,
/// headings, lists, quotes, code blocks and tables. Inline styles (bold,
/// code spans, links) stay in each block's text, for the view to style.
public enum MarkdownBlock: Hashable, Sendable {
    case paragraph(String)
    case heading(level: Int, text: String)
    /// One list item. `ordinal` is its number in a numbered list, nil for a
    /// bullet. `depth` counts indents, from 0.
    case listItem(ordinal: Int?, depth: Int, text: String, checked: Bool?)
    case quote(String)
    case code(language: String?, code: String)
    case table(header: [String], rows: [[String]])
    case rule
}

public enum Markdown {
    /// Splits text into blocks. Unknown syntax stays as paragraph text.
    public static func blocks(_ text: String) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        var paragraph: [String] = []
        var quote: [String] = []
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var index = 0

        func flushParagraph() {
            if !paragraph.isEmpty { blocks.append(.paragraph(paragraph.joined(separator: "\n"))) }
            paragraph = []
        }
        func flushQuote() {
            if !quote.isEmpty { blocks.append(.quote(quote.joined(separator: "\n"))) }
            quote = []
        }
        func flush() { flushParagraph(); flushQuote() }

        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            // Fenced code: ``` or ~~~, closed by the same fence or the end.
            if let fence = fenceMarker(trimmed) {
                flush()
                let language = String(trimmed.dropFirst(fence.count)).trimmingCharacters(in: .whitespaces)
                var code: [String] = []
                index += 1
                while index < lines.count, !lines[index].trimmingCharacters(in: .whitespaces).hasPrefix(fence) {
                    code.append(lines[index])
                    index += 1
                }
                index += 1
                blocks.append(.code(language: language.isEmpty ? nil : language, code: code.joined(separator: "\n")))
                continue
            }

            if trimmed.isEmpty {
                flush()
                index += 1
                continue
            }

            if let heading = heading(trimmed) {
                flush()
                blocks.append(heading)
                index += 1
                continue
            }

            if isRule(trimmed) {
                flush()
                blocks.append(.rule)
                index += 1
                continue
            }

            if trimmed.hasPrefix(">") {
                flushParagraph()
                var body = trimmed.dropFirst()
                if body.hasPrefix(" ") { body = body.dropFirst() }
                quote.append(String(body))
                index += 1
                continue
            }
            flushQuote()

            if let item = listItem(line) {
                flushParagraph()
                blocks.append(item)
                index += 1
                // Lines indented under an item, without a marker, continue it.
                while index < lines.count {
                    let next = lines[index]
                    let nextTrimmed = next.trimmingCharacters(in: .whitespaces)
                    guard !nextTrimmed.isEmpty, next.hasPrefix(" ") || next.hasPrefix("\t"),
                          listItem(next) == nil, fenceMarker(nextTrimmed) == nil,
                          case let .listItem(ordinal, depth, text, checked)? = blocks.last else { break }
                    blocks[blocks.count - 1] = .listItem(ordinal: ordinal, depth: depth, text: text + "\n" + nextTrimmed, checked: checked)
                    index += 1
                }
                continue
            }

            // A table: a row of cells, then a |---|---| line.
            if trimmed.contains("|"), index + 1 < lines.count, isTableDivider(lines[index + 1]) {
                flush()
                let header = cells(trimmed)
                var rows: [[String]] = []
                index += 2
                while index < lines.count {
                    let row = lines[index].trimmingCharacters(in: .whitespaces)
                    guard row.contains("|"), !row.isEmpty else { break }
                    rows.append(cells(row))
                    index += 1
                }
                blocks.append(.table(header: header, rows: rows))
                continue
            }

            paragraph.append(line.trimmingCharacters(in: .whitespaces))
            index += 1
        }
        flush()
        return blocks
    }

    /// The words without the markup, on one line: for previews, notifications
    /// and search, where styles can't be drawn.
    public static func plain(_ text: String) -> String {
        let parts = blocks(text).map { block -> String in
            switch block {
            case .paragraph(let text), .quote(let text), .heading(_, let text): return inline(text)
            case .listItem(_, _, let text, _): return inline(text)
            case .code(_, let code): return code
            case .table(let header, let rows): return ([header] + rows).map { $0.map(inline).joined(separator: " · ") }.joined(separator: " ")
            case .rule: return ""
            }
        }
        return parts
            .joined(separator: " ")
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    /// Inline markup taken out: **bold**, *em*, `code`, ~~strike~~, [text](url).
    public static func inline(_ text: String) -> String {
        var out = ""
        var chars = Substring(text)
        while let c = chars.first {
            if c == "\\", chars.count > 1 {
                out.append(chars[chars.index(after: chars.startIndex)])
                chars = chars.dropFirst(2)
            } else if c == "[", let close = chars.firstIndex(of: "]"),
                      chars[chars.index(after: close)...].hasPrefix("("),
                      let end = chars[close...].firstIndex(of: ")") {
                out += inline(String(chars[chars.index(after: chars.startIndex)..<close]))
                chars = chars[chars.index(after: end)...]
            } else if c == "`" {
                let run = chars.prefix { $0 == "`" }
                let rest = chars.dropFirst(run.count)
                if let range = rest.range(of: String(run)) {
                    out += rest[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
                    chars = rest[range.upperBound...]
                } else {
                    out += run
                    chars = rest
                }
            } else if c == "*" || c == "_" || c == "~" {
                // Emphasis markers drop out; a lone * between words stays.
                let run = chars.prefix { $0 == c }
                let before = out.last
                let after = chars.dropFirst(run.count).first
                func open(_ c: Character?) -> Bool { c == nil || c!.isWhitespace || c!.isPunctuation }
                let flanked = open(before) != open(after)
                if flanked || run.count > 1 && c != "_" { chars = chars.dropFirst(run.count) } else {
                    out += run
                    chars = chars.dropFirst(run.count)
                }
            } else {
                out.append(c)
                chars = chars.dropFirst()
            }
        }
        return out
    }

    // MARK: - Lines

    private static func fenceMarker(_ trimmed: String) -> String? {
        for fence in ["```", "~~~"] where trimmed.hasPrefix(fence) {
            let run = trimmed.prefix { $0 == fence.first }
            return String(run)
        }
        return nil
    }

    private static func heading(_ trimmed: String) -> MarkdownBlock? {
        let hashes = trimmed.prefix { $0 == "#" }
        guard (1...6).contains(hashes.count) else { return nil }
        let rest = trimmed.dropFirst(hashes.count)
        guard rest.isEmpty || rest.hasPrefix(" ") else { return nil }
        var text = rest.trimmingCharacters(in: .whitespaces)
        while text.hasSuffix("#") { text.removeLast() }
        return .heading(level: hashes.count, text: text.trimmingCharacters(in: .whitespaces))
    }

    private static func isRule(_ trimmed: String) -> Bool {
        let compact = trimmed.replacingOccurrences(of: " ", with: "")
        guard compact.count >= 3, let first = compact.first, "-*_".contains(first) else { return false }
        return compact.allSatisfy { $0 == first }
    }

    private static func listItem(_ line: String) -> MarkdownBlock? {
        let indent = line.prefix { $0 == " " || $0 == "\t" }
        let width = indent.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
        let depth = min(width / 2, 4)
        let body = line.dropFirst(indent.count)
        var ordinal: Int?
        var rest: Substring
        if let marker = body.first, "-*+".contains(marker), body.dropFirst().first == " " {
            rest = body.dropFirst(2)
        } else {
            let digits = body.prefix { $0.isNumber }
            let after = body.dropFirst(digits.count)
            guard !digits.isEmpty, digits.count <= 9, let dot = after.first, dot == "." || dot == ")",
                  after.dropFirst().first == " " else { return nil }
            ordinal = Int(digits)
            rest = after.dropFirst(2)
        }
        var checked: Bool?
        if rest.hasPrefix("[ ] ") { checked = false; rest = rest.dropFirst(4) }
        else if rest.hasPrefix("[x] ") || rest.hasPrefix("[X] ") { checked = true; rest = rest.dropFirst(4) }
        return .listItem(ordinal: ordinal, depth: depth, text: rest.trimmingCharacters(in: .whitespaces), checked: checked)
    }

    private static func isTableDivider(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.contains("-"), trimmed.contains("|") || trimmed.hasPrefix("-") else { return false }
        return trimmed.allSatisfy { "|-: ".contains($0) }
    }

    private static func cells(_ row: String) -> [String] {
        var trimmed = row.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("|") { trimmed.removeFirst() }
        if trimmed.hasSuffix("|") { trimmed.removeLast() }
        return trimmed.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
    }
}
