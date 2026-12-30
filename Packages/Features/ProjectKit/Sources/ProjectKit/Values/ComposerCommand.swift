import Foundation

/// A slash command typed in the message box: `/fork`, `/compact`, `/stash`
/// or `/effort high`. Anything else that starts with a slash, such as a
/// path, is sent as an ordinary message.
public enum ComposerCommand: String, CaseIterable, Hashable, Sendable {
    /// Copies the thread into a new one that carries on from here.
    case fork
    /// Summarizes the conversation so far and starts the model afresh from
    /// the summary, to free up its context.
    case compact
    /// Puts the message being written aside, to come back to.
    case stash
    /// Sets how hard the model thinks: low, medium, high, max or default.
    case effort

    /// How it is typed, for the menu above the box.
    public var usage: String {
        switch self {
        case .fork: return "/fork [first message]"
        case .compact: return "/compact"
        case .stash: return "/stash"
        case .effort: return "/effort low | medium | high | max | default"
        }
    }

    public var summary: String {
        switch self {
        case .fork: return "Copy this thread into a new one and carry on there"
        case .compact: return "Summarize the conversation so far and continue from the summary"
        case .stash: return "Put this message aside to send later"
        case .effort: return "Set how hard the model thinks"
        }
    }

    public var systemImage: String {
        switch self {
        case .fork: return "arrow.triangle.branch"
        case .compact: return "rectangle.compress.vertical"
        case .stash: return "tray.and.arrow.down"
        case .effort: return "gauge.with.dots.needle.50percent"
        }
    }

    /// Only a thread can be forked; the project chat has one coordinator.
    public func isAvailable(inCoordinator: Bool) -> Bool {
        self != .fork || !inCoordinator
    }

    /// The command a draft spells, and what follows it. Nil for a draft
    /// that is not a known command.
    public static func parse(_ draft: String) -> (command: ComposerCommand, argument: String)? {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasPrefix("/") else { return nil }
        let body = text.dropFirst()
        let name = body.prefix { !$0.isWhitespace }
        guard let command = ComposerCommand(rawValue: name.lowercased()) else { return nil }
        let argument = body.dropFirst(name.count).trimmingCharacters(in: .whitespacesAndNewlines)
        return (command, argument)
    }

    /// The commands that start with what is typed so far, while the draft is
    /// a slash and one word: the menu shown above the box.
    public static func suggestions(for draft: String, inCoordinator: Bool) -> [ComposerCommand] {
        guard draft.hasPrefix("/"), !draft.contains(where: \.isWhitespace) else { return [] }
        let typed = draft.dropFirst().lowercased()
        return allCases.filter { $0.isAvailable(inCoordinator: inCoordinator) && $0.rawValue.hasPrefix(typed) }
    }
}

extension Effort {
    public var title: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }

    /// Parses `/effort`'s argument. `default`, `auto` and nothing clear it,
    /// which is returned as `.some(nil)`; a word that is no effort is nil.
    public static func parse(_ text: String) -> Effort?? {
        let word = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if ["", "default", "auto", "none"].contains(word) { return .some(nil) }
        if word == "xhigh" || word == "maximum" { return .some(.max) }
        if word == "med" { return .some(.medium) }
        guard let effort = Effort(rawValue: word) else { return nil }
        return .some(effort)
    }
}

extension ModelChoice {
    /// Whether OpenConvoy passes an effort on for this model. Grok Build and
    /// Gemini's API have no setting for it, and a local server ignores it.
    public var supportsEffort: Bool {
        switch runtime {
        case .claudeCode, .codex, .antigravity: return true
        case .grokBuild: return false
        case .api: return [.anthropic, .openai, .openrouter].contains(provider)
        }
    }

    public func with(effort: Effort?) -> ModelChoice {
        var copy = self
        copy.effort = effort
        return copy
    }
}
