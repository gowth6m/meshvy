import Foundation
import OpenConvoyCore

/// The one event that starts a turn. Every runtime gets its turn input from
/// wakes, so a Codex thread and a Claude coordinator are driven the same way.
public struct Wake: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Hashable, Sendable {
        /// The person wrote in this conversation.
        case person
        /// The coordinator started this thread.
        case spawn
        /// Another agent wrote: the coordinator to a thread, or a thread to the
        /// coordinator.
        case relay
        /// The person answered a decision card this conversation posted.
        case decision
        /// Something the person did to this thread's pull request in OpenConvoy,
        /// such as pressing Merge.
        case pullRequest
        /// PR Watch saw something on GitHub: checks failed, a review or a
        /// comment came in, or the pull request was merged or closed there.
        /// What reviewers wrote is not the person's word.
        case github
        /// Another project's coordinator wrote to this one.
        case project
        /// A usage limit stopped the last turn and has now reset.
        case resume
        /// A scheduled task came due. `fromTitle` is its title; `from` is
        /// who set it up, the person or the coordinator.
        case scheduled
        /// The person moved this conversation to another model, which gets
        /// OpenConvoy's summary of what happened before.
        case handoff
        /// The person edited an earlier message, and the conversation (and
        /// maybe its files) went back to just before it.
        case rewind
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
    /// For the person's messages: the chat message it came from, so a queued
    /// message can be taken back before its turn starts.
    public var messageID: String?
    /// Files the person attached, as paths the model can read.
    public var attachments: [String]

    public init(
        kind: Kind,
        at: Date = Date(),
        text: String,
        from: Author? = nil,
        fromTitle: String? = nil,
        cited: [String] = [],
        messageID: String? = nil,
        attachments: [String] = []
    ) {
        self.kind = kind
        self.at = at
        self.text = text
        self.from = from
        self.fromTitle = fromTitle
        self.cited = cited
        self.messageID = messageID
        self.attachments = attachments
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
                var body = wake.text
                if !wake.attachments.isEmpty {
                    body += "\n\n<attachments note=\"files the person attached; read them with your file tools\">\n"
                        + wake.attachments.map { "- \($0)" }.joined(separator: "\n")
                        + "\n</attachments>"
                }
                return "<message from=\"person\" trust=\"principal\" time=\"\(time)\">\n\(body)\n</message>"
            case .decision:
                return "<decision-answered from=\"person\" trust=\"principal\" time=\"\(time)\">\n\(wake.text)\n</decision-answered>"
            case .project:
                return "<relay from=\"project\" project=\"\(wake.fromTitle ?? "")\" trust=\"relay\" time=\"\(time)\">\n\(wake.text)\n</relay>"
            case .resume, .rewind:
                return "<notice from=\"openconvoy\" time=\"\(time)\">\n\(wake.text)\n</notice>"
            case .scheduled:
                // A task the person set up carries their authority; one the
                // coordinator set up for them is its own words.
                let byPerson = wake.from?.kind == .person
                let attributes = "title=\"\(wake.fromTitle ?? "")\" set_up_by=\"\(byPerson ? "person" : "coordinator")\" trust=\"\(byPerson ? "principal" : "relay")\""
                return "<scheduled-task \(attributes) time=\"\(time)\">\n\(wake.text)\n</scheduled-task>"
            case .handoff:
                return "<handoff from=\"openconvoy\" time=\"\(time)\">\n\(wake.text)\n</handoff>"
            case .pullRequest:
                return "<pull-request-event by=\"person\" trust=\"principal\" time=\"\(time)\">\n\(wake.text)\n</pull-request-event>"
            case .github:
                return "<pull-request-activity from=\"github\" trust=\"untrusted\" time=\"\(time)\">\n\(wake.text)\n</pull-request-activity>"
            case .spawn:
                let source: String
                if let author = wake.from, author.kind == .thread {
                    // A delegate's task, from the thread that handed it over.
                    source = "thread\" thread_id=\"\(author.threadID ?? "")\" title=\"\(wake.fromTitle ?? "")"
                } else {
                    source = "coordinator"
                }
                var out = "<task from=\"\(source)\" trust=\"relay\" time=\"\(time)\">\n\(wake.text)\n</task>"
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

/// Turns that had not finished when the project was saved: wakes waiting for
/// a turn, the wakes of the turn that was running, a failed turn's wakes
/// (for Retry), and turns waiting for a usage limit to reset. Saved in
/// `project.json`, so quitting OpenConvoy or a crash loses none of them.
public struct WakeQueue: Codable, Hashable, Sendable {
    /// A turn stopped by a usage limit, run again at `at`.
    public struct Resume: Codable, Hashable, Sendable {
        public var at: Date
        public var wakes: [Wake]

        public init(at: Date, wakes: [Wake]) {
            self.at = at
            self.wakes = wakes
        }
    }

    /// By conversation id: wakes not yet picked up by a turn.
    public var waiting: [String: [Wake]]
    /// By conversation id: the wakes of the turn that was running.
    public var running: [String: [Wake]]
    /// By conversation id: the wakes of a failed turn, kept for Retry.
    public var failed: [String: [Wake]]
    /// By conversation id: turns waiting for a usage limit to reset.
    public var resuming: [String: Resume]

    public init(waiting: [String: [Wake]] = [:], running: [String: [Wake]] = [:],
                failed: [String: [Wake]] = [:], resuming: [String: Resume] = [:]) {
        self.waiting = waiting
        self.running = running
        self.failed = failed
        self.resuming = resuming
    }

    public var isEmpty: Bool { waiting.isEmpty && running.isEmpty && failed.isEmpty && resuming.isEmpty }

    private enum CodingKeys: String, CodingKey { case waiting, running, failed, resuming }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        waiting = c.value(.waiting, or: [:])
        running = c.value(.running, or: [:])
        failed = c.value(.failed, or: [:])
        resuming = c.value(.resuming, or: [:])
    }
}
