import Foundation

/// What a model is told when it takes over a conversation from another one.
///
/// Switching within one runtime and provider (Claude Code on Opus to Claude
/// Code on Sonnet, say) keeps the session or transcript, so the new model
/// remembers everything and needs no summary. Switching across runtimes or
/// providers can't carry the old context over: a Codex session can't resume a
/// Claude one, and one provider's tool calls don't replay on another's API.
/// Then OpenConvoy writes a handoff from what it recorded itself, which every
/// runtime can read: the task, the conversation so far, the checklist, the
/// pull requests, and the folder to look at.
public enum Handoff {
    /// Whether moving from one model to the other loses the old context.
    public static func losesContext(from old: ModelChoice, to new: ModelChoice) -> Bool {
        old.runtime != new.runtime || old.provider != new.provider
    }

    /// The most a handoff carries, so it stays a fraction of any context.
    static let budget = 12_000
    static let perMessage = 1_200

    /// The handoff for `conversation`, written for a model that has seen
    /// none of it.
    public static func summary(
        of conversation: Conversation,
        from old: ModelChoice,
        to new: ModelChoice,
        parentTitle: String? = nil
    ) -> String {
        var head: [String] = []
        let who = conversation.isCoordinator ? "this project's coordinator" : "the thread \"\(conversation.title)\""
        head.append("You are taking over \(who) from \(old.label) (\(old.spec)). Its context did not carry over to \(new.label), so OpenConvoy wrote down what happened so far. Read it, then carry on from where it left off; don't start the work again.")

        if let task = conversation.task ?? firstTask(in: conversation), !task.isEmpty {
            let from = parentTitle.map { "the thread \"\($0)\"" } ?? "the coordinator"
            head.append("## The task\(conversation.isCoordinator ? "" : ", from \(from)")\n\(clip(task, 3_000))")
        }
        if let checklist = conversation.checklist, !checklist.isEmpty {
            head.append("## Checklist as last written\n\(checklist)")
        }
        if !conversation.pullRequests.isEmpty {
            head.append("## Pull requests\n" + conversation.pullRequests.map { "- \($0.summary)" }.joined(separator: "\n"))
        }
        if let folder = conversation.folder, !conversation.isCoordinator {
            head.append("## Folder\n\(folder)\nThe work so far is there. Look at `git status`, `git diff` and `git log` before changing anything.")
        }

        // The newest messages that fit, oldest first.
        let fixed = head.joined(separator: "\n\n").count
        var room = max(2_000, budget - fixed)
        var lines: [String] = []
        for message in conversation.messages.reversed() {
            guard let line = line(for: message, previous: old) else { continue }
            if line.count + 2 > room { break }
            room -= line.count + 2
            lines.insert(line, at: 0)
        }
        let shown = lines.count
        let total = conversation.messages.filter { line(for: $0, previous: old) != nil }.count
        var conversationPart = "## The conversation so far"
        if shown < total { conversationPart += " (the last \(shown) of \(total) entries)" }
        conversationPart += "\n" + (lines.isEmpty ? "Nothing yet." : lines.joined(separator: "\n\n"))

        // Keep the folder and checklist ahead of the chat: they are what the
        // new model needs first.
        return (head + [conversationPart]).joined(separator: "\n\n")
    }

    /// One chat entry as a line of the handoff, or nil to leave it out.
    static func line(for message: ChatMessage, previous: ModelChoice) -> String? {
        let text = clip(message.text, perMessage)
        switch message.kind {
        case .turnLog:
            guard !message.steps.isEmpty else { return nil }
            let steps = message.steps.suffix(12).map { "  - \($0.name) \(clip($0.summary, 160))" }.joined(separator: "\n")
            return "[tools] \(message.text):\n\(steps)"
        case .modelSwitch:
            return "[openconvoy] \(message.text)"
        case .compacted:
            // The summary the conversation was compacted to: everything
            // before it, in the old model's words.
            return "[summary of everything before this point] \(clip(message.text, 4_000))"
        case .threadStarted:
            return "[openconvoy] Started the thread \"\(message.text)\"\(message.threadID.map { " (\($0))" } ?? "")."
        case .decision:
            guard let decision = message.decision else { return nil }
            let options = decision.options.enumerated().map { "\($0.offset + 1). \($0.element.label)" }.joined(separator: " ")
            let answer = decision.chosen.map { "the person chose \"\(decision.options[$0].label)\"" } ?? "not answered yet"
            return "[card] \(decision.question) \(options) — \(answer)."
        case .error:
            return "[error] \(text)"
        case .relay:
            let who = message.author.kind == .coordinator ? "coordinator" : "thread \(message.author.threadID ?? message.threadID ?? "")"
            return "[\(who)] \(text)"
        case .text:
            switch message.author.kind {
            case .person:
                var out = "[person] \(text)"
                if !message.attachments.isEmpty { out += "\n  attached: " + message.attachments.joined(separator: ", ") }
                return out
            case .system:
                return "[openconvoy] \(text)"
            case .coordinator, .thread:
                let model = message.author.model.map { " (\($0.label))" } ?? ""
                let update = message.update.map { " [\($0.rawValue)]" } ?? ""
                return "[you\(model)\(update)] \(text)"
            }
        }
    }

    /// A thread's brief for one started before OpenConvoy kept it: the first
    /// user message of the transcript, which is the spawn wake.
    static func firstTask(in conversation: Conversation) -> String? {
        conversation.transcript.first { $0.role == .user }?.text
    }

    static func clip(_ text: String, _ limit: Int) -> String {
        guard text.count > limit else { return text }
        return String(text.prefix(limit)) + " […]"
    }
}
