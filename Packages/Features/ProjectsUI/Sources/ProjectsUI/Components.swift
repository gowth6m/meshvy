import DesignSystem
import ProjectKit
import SwiftUI

/// Which model wrote something, or runs something: a small capsule with the
/// model's name, as Claude shows it ("Claude Opus 5.5"), not its id.
struct ModelBadge: View {
    var model: ModelChoice
    var compact = false

    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(Self.tint(model)).frame(width: 6, height: 6)
            Text(Self.name(model))
                .font(Theme.ui(compact ? 10.5 : 11, .medium))
                .lineLimit(1)
            if !compact, let via = Self.via(model) {
                Text(via).font(Theme.ui(10)).foregroundStyle(Theme.textTertiary).lineLimit(1)
            }
        }
        .foregroundStyle(Theme.textSecondary)
        .padding(.horizontal, 7)
        .padding(.vertical, 2.5)
        .background(Capsule().fill(Theme.fillSubtle))
        .help("\(model.label)\n\(model.spec)")
    }

    /// The catalog's name for a model, else its id made readable.
    static func name(_ model: ModelChoice) -> String {
        if let known = ModelCatalog.builtIn.first(where: { $0.choice.model == model.model }) {
            return known.name
        }
        let id = model.model.split(separator: "/").last.map(String.init) ?? model.model
        return id.split(separator: "-").map { part in
            part.first.map { String($0).uppercased() + part.dropFirst() } ?? ""
        }.joined(separator: " ")
    }

    /// How it runs, when that is not the lab's own CLI: "API", "OpenRouter".
    static func via(_ model: ModelChoice) -> String? {
        guard model.runtime == .api else { return nil }
        switch model.provider {
        case .openrouter: return "via OpenRouter"
        case .local: return "local"
        default: return "API"
        }
    }

    /// One colour per lab, so a mixed project reads at a glance.
    static func tint(_ model: ModelChoice) -> Color {
        let id = model.model.lowercased()
        if model.provider == .anthropic || id.contains("claude") { return Theme.labAnthropic }
        if model.provider == .openai || id.hasPrefix("gpt") || id.hasPrefix("openai/") { return Theme.labOpenAI }
        if model.provider == .google || id.contains("gemini") { return Theme.labGoogle }
        if model.provider == .local { return Theme.labLocal }
        return Theme.labOther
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
    var progress: TurnProgress? = nil
    var running: Bool

    var body: some View {
        if running {
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text(label).font(Theme.ui(11.5)).foregroundStyle(Theme.textSecondary).lineLimit(1)
                if let progress {
                    // How long and how much, so a long turn reads as busy, not stuck.
                    TimelineView(.periodic(from: progress.started, by: 1)) { context in
                        Text(Self.meta(progress, now: context.date))
                            .font(Theme.ui(11).monospacedDigit())
                            .foregroundStyle(Theme.textTertiary)
                            .lineLimit(1)
                    }
                }
            }
        }
    }

    static func meta(_ progress: TurnProgress, now: Date) -> String {
        let seconds = Int(max(0, now.timeIntervalSince(progress.started)))
        let time = seconds < 60 ? "\(seconds)s" : "\(seconds / 60)m \(seconds % 60)s"
        guard progress.steps > 0 else { return "· \(time)" }
        return "· \(progress.steps) \(progress.steps == 1 ? "step" : "steps") · \(time)"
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
        case "read_file", "Read", "read_many_files": return "Reading"
        case "write_file", "edit_file", "edit", "Edit", "Write", "MultiEdit", "apply_patch", "replace": return "Editing"
        case "list_files", "LS", "list_directory": return "Looking around"
        case "search", "Grep", "Glob", "search_file_content": return "Searching"
        case "run_command", "shell", "Bash", "run_shell_command": return "Running"
        case "WebFetch", "web_fetch": return "Reading the web"
        case "WebSearch", "web_search", "google_web_search": return "Searching the web"
        case "start_thread": return "Starting a thread"
        case "message_thread": return "Messaging a thread"
        case "post_message": return "Writing"
        case "update_checklist": return "Updating the checklist"
        case "memory_write": return "Saving to memory"
        case "open_pull_request": return "Opening a pull request"
        case "pull_request_status": return "Checking the pull request"
        case "merge_pull_request": return "Asking to merge"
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

    /// How long ago, in a few characters: now, 5m, 3h, 2d, 4w, 6mo.
    var shortAge: String { shortAge(now: Date()) }

    func shortAge(now: Date) -> String {
        let seconds = max(0, now.timeIntervalSince(self))
        switch seconds {
        case ..<60: return "now"
        case ..<3600: return "\(Int(seconds / 60))m"
        case ..<86_400: return "\(Int(seconds / 3600))h"
        case ..<(86_400 * 7): return "\(Int(seconds / 86_400))d"
        case ..<(86_400 * 30): return "\(Int(seconds / (86_400 * 7)))w"
        case ..<(86_400 * 365): return "\(Int(seconds / (86_400 * 30)))mo"
        default: return "\(Int(seconds / (86_400 * 365)))y"
        }
    }
}
