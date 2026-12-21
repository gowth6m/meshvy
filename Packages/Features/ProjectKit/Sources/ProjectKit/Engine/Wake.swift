import Foundation

/// The one event that starts a turn. Every runtime gets its turn input from
/// wakes, so a Codex thread and a Claude coordinator are driven the same way.
public struct Wake: Hashable, Sendable {
    public enum Kind: String, Hashable, Sendable {
        /// The person wrote in this conversation.
        case person
        /// The coordinator started this thread.
        case spawn
        /// Another agent wrote: the coordinator to a thread, or a thread to the
        /// coordinator.
        case relay
        /// The person answered a decision card this conversation posted.
        case decision
    }

    public var kind: Kind
    public var at: Date
    public var text: String
    /// For relays and spawns: who sent it.
    public var from: Author?
    /// The sending thread's title, for relays from a thread.
    public var fromTitle: String?
    /// The person's own words, copied along, when a relay carries them.
    public var cited: [String]

    public init(kind: Kind, at: Date = Date(), text: String, from: Author? = nil, fromTitle: String? = nil, cited: [String] = []) {
        self.kind = kind
        self.at = at
        self.text = text
        self.from = from
        self.fromTitle = fromTitle
        self.cited = cited
    }

    /// The wakes of one turn as the model's input. Tagged so the model can
    /// tell the person's words from another agent's, which is what lets only
    /// the person approve something that can't be undone.
    public static func render(_ wakes: [Wake]) -> String {
        let formatter = ISO8601DateFormatter()
        return wakes.map { wake in
            let time = formatter.string(from: wake.at)
            switch wake.kind {
            case .person:
                return "<message from=\"person\" trust=\"principal\" time=\"\(time)\">\n\(wake.text)\n</message>"
            case .decision:
                return "<decision-answered from=\"person\" trust=\"principal\" time=\"\(time)\">\n\(wake.text)\n</decision-answered>"
            case .spawn:
                var out = "<task from=\"coordinator\" trust=\"relay\" time=\"\(time)\">\n\(wake.text)\n</task>"
                for words in wake.cited {
                    out += "\n<cited from=\"person\" trust=\"principal\">\n\(words)\n</cited>"
                }
                return out
            case .relay:
                let source: String
                if let author = wake.from, author.kind == .thread {
                    source = "thread\" thread_id=\"\(author.threadID ?? "")\" title=\"\(wake.fromTitle ?? "")"
                } else {
                    source = "coordinator"
                }
                var out = "<relay from=\"\(source)\" trust=\"relay\" time=\"\(time)\">\n\(wake.text)\n</relay>"
                for words in wake.cited {
                    out += "\n<cited from=\"person\" trust=\"principal\">\n\(words)\n</cited>"
                }
                return out
            }
        }.joined(separator: "\n\n")
    }
}
