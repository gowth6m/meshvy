import DesignSystem
import ProjectKit
import SwiftUI

/// Markdown as the person reads it: inline styles, links, line breaks kept.
struct MarkdownText: View {
    var text: String

    var body: some View {
        Text(Self.attributed(text))
            .font(Theme.ui(13))
            .foregroundStyle(Theme.textPrimary)
            .lineSpacing(3)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }

    static func attributed(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }
}

/// Which model wrote something, or runs something: a small capsule.
struct ModelBadge: View {
    var model: ModelChoice
    var compact = false

    var body: some View {
        HStack(spacing: 4) {
            Circle().fill(Self.tint(model)).frame(width: 6, height: 6)
            Text(compact ? model.model : model.label)
                .font(Theme.ui(10.5, .medium))
                .lineLimit(1)
        }
        .foregroundStyle(Theme.textSecondary)
        .padding(.horizontal, 7)
        .padding(.vertical, 2.5)
        .background(Capsule().fill(Theme.fillSubtle))
        .overlay(Capsule().stroke(Theme.hairline, lineWidth: 0.5))
        .help(model.spec)
    }

    /// One colour per lab, so a mixed project reads at a glance.
    static func tint(_ model: ModelChoice) -> Color {
        let id = model.model.lowercased()
        if model.provider == .anthropic || id.contains("claude") { return Color(hex: Theme.NightOwl.orange) }
        if model.provider == .openai || id.hasPrefix("gpt") || id.hasPrefix("openai/") { return Color(hex: Theme.NightOwl.green) }
        if model.provider == .google || id.contains("gemini") { return Color(hex: Theme.NightOwl.blue) }
        if model.provider == .local { return Color(hex: Theme.NightOwl.muted) }
        return Color(hex: Theme.NightOwl.purple)
    }
}

/// Where a thread stands, as a coloured dot.
struct StateDot: View {
    var state: ThreadState

    var body: some View {
        Circle().fill(Self.color(state)).frame(width: 7, height: 7)
    }

    static func color(_ state: ThreadState) -> Color {
        switch state {
        case .waitingOnYou: return Theme.needsYou
        case .ready: return Theme.accent
        case .working: return Theme.busy
        case .idle: return Theme.idle
        case .resolved: return Theme.ended
        }
    }
}

/// A rounded panel surface.
struct Panel<Content: View>: View {
    var padding: CGFloat = 12
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(padding)
            .background(RoundedRectangle(cornerRadius: 10).fill(Theme.surface))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.hairline, lineWidth: 0.5))
    }
}

/// What a running turn is doing, in a few words.
struct ActivityLine: View {
    var activity: RuntimeActivity?
    var running: Bool

    var body: some View {
        if running {
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text(label).font(Theme.ui(11.5)).foregroundStyle(Theme.textSecondary).lineLimit(1)
            }
        }
    }

    private var label: String {
        switch activity {
        case .tool(let name, let summary)?:
            return summary.isEmpty ? Self.verb(name) : "\(Self.verb(name)): \(summary)"
        default:
            return "Thinking…"
        }
    }

    static func verb(_ tool: String) -> String {
        switch tool {
        case "read_file": return "Reading"
        case "write_file", "edit_file", "edit": return "Editing"
        case "list_files": return "Looking around"
        case "search": return "Searching"
        case "run_command", "shell": return "Running"
        case "start_thread": return "Starting a thread"
        case "message_thread": return "Messaging a thread"
        case "post_message": return "Writing"
        case "update_checklist": return "Updating the checklist"
        case "memory_write": return "Saving to memory"
        default: return tool.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }
}

extension Date {
    var shortTime: String {
        let formatter = DateFormatter()
        formatter.dateStyle = Calendar.current.isDateInToday(self) ? .none : .short
        formatter.timeStyle = .short
        return formatter.string(from: self)
    }
}
