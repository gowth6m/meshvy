import Foundation

/// How much a thread may do without asking the person first. Set for a whole
/// project, and changeable for one thread.
public enum PermissionMode: String, Codable, Hashable, Sendable, CaseIterable, Comparable {
    /// Reading is free; every edit and command waits for the person's OK.
    case supervised
    /// Edits in the thread's folder go ahead; commands and anything else ask.
    case acceptEdits
    /// Nothing asks. The model can do whatever its tools allow.
    case fullAccess

    /// New projects start here: edits flow, commands ask.
    public static let `default`: PermissionMode = .acceptEdits

    public var title: String {
        switch self {
        case .supervised: return "Supervised"
        case .acceptEdits: return "Auto-accept edits"
        case .fullAccess: return "Full access"
        }
    }

    /// For tight spots such as the message box.
    public var shortTitle: String {
        self == .acceptEdits ? "Auto-accept" : title
    }

    public var symbol: String {
        switch self {
        case .supervised: return "hand.raised"
        case .acceptEdits: return "pencil.and.outline"
        case .fullAccess: return "exclamationmark.shield"
        }
    }

    public var detail: String {
        switch self {
        case .supervised: return "Asks before every edit and command."
        case .acceptEdits: return "Edits files on its own. Asks before commands."
        case .fullAccess: return "Never asks. Edits and runs anything."
        }
    }

    /// Whether a tool of `kind` may run without asking.
    public func allows(_ kind: ToolKind) -> Bool {
        switch (self, kind) {
        case (.fullAccess, _), (_, .read): return true
        case (.acceptEdits, .edit): return true
        default: return false
        }
    }

    /// The least mode that lets `kind` run without asking.
    public static func allowing(_ kind: ToolKind) -> PermissionMode {
        switch kind {
        case .read: return .supervised
        case .edit: return .acceptEdits
        case .command, .other: return .fullAccess
        }
    }

    /// What the mode means for a runtime that can't hand its prompts to
    /// OpenConvoy, for the picker to say. Nil when approvals come as cards.
    public func limits(for runtime: Runtime) -> String? {
        switch (runtime, self) {
        case (_, .fullAccess), (.api, _), (.claudeCode, _): return nil
        case (.codex, .supervised): return "Codex can't ask here, so it runs read-only."
        case (.codex, .acceptEdits): return "Codex can't ask here, so it edits and runs commands inside its sandbox, without network."
        case (.antigravity, _): return "Antigravity can't ask here, so it accepts edits and skips anything that needs approval."
        case (.grokBuild, _): return "Grok Build can't ask here, so anything that needs approval is skipped."
        }
    }

    public static func < (lhs: PermissionMode, rhs: PermissionMode) -> Bool {
        allCases.firstIndex(of: lhs)! < allCases.firstIndex(of: rhs)!
    }
}

/// What a tool does, as far as permissions care.
public enum ToolKind: String, Codable, Hashable, Sendable {
    case read, edit, command, other

    /// Classifies a tool by the name a runtime gives it: OpenConvoy's own
    /// `run_command`, Claude Code's `Bash` and `Edit`, and so on.
    public init(tool name: String) {
        let bare = name.components(separatedBy: "__").last ?? name
        switch TurnStep(name: bare, summary: "").group {
        case .read, .search: self = .read
        case .edit: self = .edit
        case .command: self = .command
        case .web, .other: self = bare.lowercased() == "todowrite" ? .read : .other
        }
    }

    public var verb: String {
        switch self {
        case .read: return "read"
        case .edit: return "edit"
        case .command: return "run"
        case .other: return "use"
        }
    }
}

/// A thread's request to use a tool its permission mode doesn't allow, shown
/// as a decision card. Only the person's pick lets it run.
public struct ToolApproval: Codable, Hashable, Sendable {
    /// The tool as the runtime named it.
    public var tool: String
    public var kind: ToolKind
    /// What it runs on: the command line, the path, the URL.
    public var summary: String
    /// More to look at before answering: the edit, the start of a new file.
    public var detail: String?
    /// The turn ended before the person answered, so the answer no longer
    /// reaches anyone.
    public var expired: Bool

    public init(tool: String, kind: ToolKind, summary: String, detail: String? = nil, expired: Bool = false) {
        self.tool = tool
        self.kind = kind
        self.summary = summary
        self.detail = detail
        self.expired = expired
    }

    private enum CodingKeys: String, CodingKey { case tool, kind, summary, detail, expired }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tool = c.value(.tool, or: "tool")
        kind = c.value(.kind, or: .other)
        summary = c.value(.summary, or: "")
        detail = c.optional(String.self, .detail)
        expired = c.value(.expired, or: false)
    }

    /// The options of an approval card, in this order.
    public enum Answer: Int, Sendable { case allow = 0, allowAlways = 1, deny = 2 }

    /// Builds the request from a tool call's name and input.
    public static func make(tool name: String, input: JSONValue) -> ToolApproval {
        let bare = (name.components(separatedBy: "__").last ?? name)
        let kind = ToolKind(tool: bare)
        var summary = ""
        for key in ["command", "file_path", "path", "notebook_path", "url", "query", "pattern"] {
            if let value = input[key]?.string, !value.isEmpty { summary = value; break }
        }
        var detail: String?
        if let old = input["old_text"]?.string ?? input["old_string"]?.string,
           let new = input["new_text"]?.string ?? input["new_string"]?.string {
            detail = Self.diff(old, new)
        } else if let content = input["content"]?.string {
            detail = Self.clip(content)
        } else if let edits = input["edits"]?.array {
            detail = edits.compactMap { edit -> String? in
                guard let old = edit["old_string"]?.string, let new = edit["new_string"]?.string else { return nil }
                return Self.diff(old, new)
            }.joined(separator: "\n…\n")
        }
        if summary.isEmpty, detail == nil, let object = input.object, !object.isEmpty {
            detail = Self.clip(input.jsonText)
        }
        return ToolApproval(tool: bare, kind: kind, summary: String(summary.prefix(400)), detail: detail)
    }

    /// The question on the card.
    public var question: String {
        switch kind {
        case .command: return "Allow this command?"
        case .edit: return summary.isEmpty ? "Allow this edit?" : "Allow editing \((summary as NSString).lastPathComponent)?"
        case .read: return "Allow reading \(summary)?"
        case .other: return "Allow \(tool)?"
        }
    }

    /// The card the person answers.
    public func decision(mode: PermissionMode) -> Decision {
        let always = PermissionMode.allowing(kind)
        return Decision(
            question: question,
            options: [
                .init(label: "Allow", consequence: "Runs this one time."),
                .init(label: "Allow and switch to \(always.title)",
                      consequence: "Runs it, and this thread stops asking for \(kind == .edit ? "edits" : "anything")."),
                .init(label: "Deny", consequence: "The thread is told no and finds another way."),
            ],
            recommended: 0,
            approval: self
        )
    }

    static func diff(_ old: String, _ new: String) -> String {
        let minus = old.components(separatedBy: "\n").map { "- " + $0 }
        let plus = new.components(separatedBy: "\n").map { "+ " + $0 }
        return clip((minus + plus).joined(separator: "\n"))
    }

    static func clip(_ text: String, lines: Int = 40, characters: Int = 3000) -> String {
        var all = text.components(separatedBy: "\n")
        var cut = false
        if all.count > lines { all = Array(all.prefix(lines)); cut = true }
        var out = all.joined(separator: "\n")
        if out.count > characters { out = String(out.prefix(characters)); cut = true }
        return cut ? out + "\n…" : out
    }
}
