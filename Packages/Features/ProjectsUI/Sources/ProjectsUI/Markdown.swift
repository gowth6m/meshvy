import AppKit
import DesignSystem
import ProjectKit
import SwiftUI

/// Markdown as the person reads it, as in Claude: paragraphs, headings,
/// lists, quotes, tables and code blocks with a Copy button. Inline styles
/// (bold, `code`, links) come from AttributedString.
struct MarkdownText: View {
    var text: String

    var body: some View {
        let blocks = MarkdownCache.blocks(text)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
                MarkdownBlockView(block: block)
                    .padding(.top, index == 0 ? 0 : Self.gap(before: block, after: blocks[index - 1]))
            }
        }
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
    }

    /// Items of one list sit close; everything else gets a paragraph's gap.
    static func gap(before block: MarkdownBlock, after previous: MarkdownBlock) -> CGFloat {
        switch (previous, block) {
        case (.listItem, .listItem): return 4
        case (_, .heading): return 14
        default: return 9
        }
    }

    static func attributed(_ text: String) -> AttributedString {
        MarkdownCache.attributed(text)
    }
}

/// Parsed markdown, kept so a redraw does not parse every visible message
/// again. A view's body runs on every change it reads and on every resize
/// step, and parsing (above all `AttributedString(markdown:)`) costs far more
/// than drawing. NSCache drops entries when the system is short of memory.
enum MarkdownCache {
    private final class Box<Value>: NSObject {
        let value: Value
        init(_ value: Value) { self.value = value }
    }

    private static let blockCache: NSCache<NSString, Box<[MarkdownBlock]>> = {
        let cache = NSCache<NSString, Box<[MarkdownBlock]>>()
        cache.countLimit = 500
        return cache
    }()

    private static let inlineCache: NSCache<NSString, Box<AttributedString>> = {
        let cache = NSCache<NSString, Box<AttributedString>>()
        cache.countLimit = 3000
        return cache
    }()

    static func blocks(_ text: String) -> [MarkdownBlock] {
        let key = text as NSString
        if let hit = blockCache.object(forKey: key) { return hit.value }
        let blocks = Markdown.blocks(text)
        blockCache.setObject(Box(blocks), forKey: key)
        return blocks
    }

    private static let plainCache: NSCache<NSString, NSString> = {
        let cache = NSCache<NSString, NSString>()
        cache.countLimit = 500
        return cache
    }()

    /// `Markdown.plain`, for previews redrawn in lists.
    static func plain(_ text: String) -> String {
        let key = text as NSString
        if let hit = plainCache.object(forKey: key) { return hit as String }
        let plain = Markdown.plain(text)
        plainCache.setObject(plain as NSString, forKey: key)
        return plain
    }

    static func attributed(_ text: String) -> AttributedString {
        let key = text as NSString
        if let hit = inlineCache.object(forKey: key) { return hit.value }
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        let parsed = (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
        inlineCache.setObject(Box(parsed), forKey: key)
        return parsed
    }
}

private struct MarkdownBlockView: View {
    var block: MarkdownBlock

    var body: some View {
        switch block {
        case .paragraph(let text):
            Inline(text: text)
        case .heading(let level, let text):
            Inline(text: text, font: Theme.ui(level == 1 ? 17 : level == 2 ? 15 : 13.5, .semibold))
        case .listItem(let ordinal, let depth, let text, let checked):
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                if let checked {
                    Image(systemName: checked ? "checkmark.square.fill" : "square")
                        .font(Theme.ui(12)).foregroundStyle(checked ? Theme.accent : Theme.textTertiary)
                } else if let ordinal {
                    Text("\(ordinal).").font(Theme.ui(13).monospacedDigit()).foregroundStyle(Theme.textSecondary)
                        .frame(minWidth: Theme.scaled(14), alignment: .trailing)
                } else {
                    Text(depth == 0 ? "•" : "◦").font(Theme.ui(13)).foregroundStyle(Theme.textSecondary)
                        .frame(width: Theme.scaled(10))
                }
                Inline(text: text)
            }
            .padding(.leading, CGFloat(depth) * 18 + 2)
        case .quote(let text):
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 1.5).fill(Theme.hairlineStrong).frame(width: 3)
                Inline(text: text, color: Theme.textSecondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        case .code(let language, let code):
            CodeBlock(language: language, code: code)
        case .table(let header, let rows):
            MarkdownTable(header: header, rows: rows)
        case .rule:
            Rectangle().fill(Theme.hairline).frame(height: 1).padding(.vertical, 4)
        }
    }
}

private struct Inline: View {
    var text: String
    var font: Font = Theme.ui(13)
    var color: Color = Theme.textPrimary

    var body: some View {
        Text(MarkdownText.attributed(text))
            .font(font)
            .foregroundStyle(color)
            .lineSpacing(3)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A fenced block: the language and a Copy button on top, the code beneath,
/// scrolling sideways rather than wrapping.
struct CodeBlock: View {
    var language: String?
    var code: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(language ?? "code").font(Theme.ui(10.5, .medium)).foregroundStyle(Theme.textTertiary)
                Spacer()
                CopyButton(text: code, label: true)
            }
            .padding(.leading, 12)
            .padding(.trailing, 6)
            .padding(.vertical, 4)
            Rectangle().fill(Theme.hairline).frame(height: 1)
            ScrollView(.horizontal, showsIndicators: false) {
                Text(code)
                    .font(Theme.mono(12))
                    .foregroundStyle(Theme.textPrimary)
                    .lineSpacing(2)
                    .textSelection(.enabled)
                    .fixedSize()
                    .padding(12)
            }
        }
        .background(RoundedRectangle(cornerRadius: 10).fill(Theme.surfaceSunken))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.hairline))
    }
}

private struct MarkdownTable: View {
    var header: [String]
    var rows: [[String]]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                GridRow { cells(header, bold: true) }
                    .background(Theme.fillSubtle)
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    Divider().overlay(Theme.hairline)
                    GridRow { cells(row, bold: false) }
                }
            }
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.hairline))
            .clipShape(RoundedRectangle(cornerRadius: 8))
        }
    }

    @ViewBuilder
    private func cells(_ values: [String], bold: Bool) -> some View {
        ForEach(0..<max(header.count, values.count), id: \.self) { column in
            Inline(text: column < values.count ? values[column] : "",
                   font: Theme.ui(12.5, bold ? .semibold : .regular))
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
        }
    }
}

/// Copies text, and says so for a moment.
struct CopyButton: View {
    var text: String
    /// Show "Copy" beside the icon, as on code blocks.
    var label = false
    @State private var copied = false

    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            copied = true
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                copied = false
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                if label { Text(copied ? "Copied" : "Copy") }
            }
            .font(Theme.ui(10.5, .medium))
            .foregroundStyle(copied ? Theme.accent : Theme.textSecondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(HoverFillStyle())
        .pointingHandCursor()
        .help(copied ? "Copied" : "Copy")
    }
}

/// A plain button that gets a soft fill under the pointer.
struct HoverFillStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        HoverFill(configuration: configuration)
    }

    private struct HoverFill: View {
        var configuration: Configuration
        @State private var hovering = false

        var body: some View {
            configuration.label
                .background(RoundedRectangle(cornerRadius: 6).fill(configuration.isPressed ? Theme.fillStrong : hovering ? Theme.fill : .clear))
                .onHover { hovering = $0 }
        }
    }
}
