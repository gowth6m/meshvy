import Foundation
import ProjectKit

// What the phone reads and sends. Kept separate from ProjectKit's saved
// values so the wire format can stay small (no transcripts, no turn logs)
// and stable while the project file evolves.

struct Status: Codable, Sendable {
    var version: String
    var projects: Int
}

struct ProjectSummary: Codable, Sendable {
    var id: String
    var name: String
    var icon: String
    var archived: Bool
    /// Threads (and the project chat) waiting on the person.
    var waiting: Int
    var working: Int
    var lastActivity: Date
}

struct ProjectDetail: Codable, Sendable {
    var id: String
    var name: String
    var icon: String
    var goal: String
    /// The project chat first, then every thread.
    var conversations: [ConversationSummary]
}

struct ConversationSummary: Codable, Sendable {
    var id: String
    var title: String
    var isCoordinator: Bool
    var state: String
    var stateTitle: String
    var model: String
    var lastActivity: Date
    /// The newest thing an agent said, in plain text.
    var preview: String
    var hasDecision: Bool

    init(_ conversation: Conversation, state: ThreadState) {
        id = conversation.id
        title = conversation.isCoordinator ? "Project chat" : conversation.title
        isCoordinator = conversation.isCoordinator
        self.state = state.rawValue
        stateTitle = state.title
        model = conversation.model.label
        lastActivity = conversation.lastActivity
        let last = conversation.messages.last { $0.kind != .turnLog }
        preview = String(Markdown.plain(last?.decision?.question ?? last?.text ?? "").prefix(160))
        hasDecision = conversation.pendingDecision != nil
    }
}

struct ConversationDetail: Codable, Sendable {
    var summary: ConversationSummary
    var projectName: String
    var checklist: String?
    /// What a running turn is doing, when one is.
    var activity: String?
    var canRetry: Bool
    /// The last 200 messages, oldest first, without turn logs.
    var messages: [MessageView]
}

struct MessageView: Codable, Sendable {
    struct Option: Codable, Sendable {
        var label: String
        var consequence: String
    }

    struct Card: Codable, Sendable {
        var question: String
        var options: [Option]
        var recommended: Int
        var reason: String?
        var chosen: Int?
        /// Picking the first option merges a pull request.
        var merges: String?
    }

    var id: String
    var at: Date
    /// person, coordinator, thread or system.
    var author: String
    var authorLabel: String
    /// text, decision, threadStarted, relay or error.
    var kind: String
    var text: String
    var update: String?
    var decision: Card?
    var threadID: String?
    var queued: Bool

    init(_ message: ChatMessage, queued: Bool, threads: [Conversation]) {
        id = message.id
        at = message.at
        author = message.author.kind.rawValue
        switch message.author.kind {
        case .person: authorLabel = "You"
        case .coordinator: authorLabel = "Coordinator"
        case .system: authorLabel = "Meshvy"
        case .thread:
            authorLabel = threads.first { $0.id == message.author.threadID }?.title ?? "Thread"
        }
        kind = message.kind.rawValue
        text = message.text
        update = message.update?.rawValue
        decision = message.decision.map { card in
            Card(question: card.question,
                 options: card.options.map { Option(label: $0.label, consequence: $0.consequence) },
                 recommended: card.recommended, reason: card.reason, chosen: card.chosen, merges: card.merge?.url)
        }
        threadID = message.threadID
        self.queued = queued
    }
}

/// An unanswered question card, wherever it is: the phone's home screen.
struct DecisionCard: Codable, Sendable {
    var project: String
    var projectName: String
    var conversation: String
    var conversationTitle: String
    var message: String
    var at: Date
    var question: String
    var options: [MessageView.Option]
    var recommended: Int
    var reason: String?
    /// What the agent said around the card, so it can be answered without
    /// opening the thread.
    var context: String?
    var merges: String?

    init?(_ message: ChatMessage, in conversation: Conversation, project: ProjectState) {
        guard let card = message.decision, card.chosen == nil else { return nil }
        self.project = project.id
        projectName = project.settings.name
        self.conversation = conversation.id
        conversationTitle = conversation.isCoordinator ? "Project chat" : conversation.title
        self.message = message.id
        at = message.at
        question = card.question
        options = card.options.map { .init(label: $0.label, consequence: $0.consequence) }
        recommended = card.recommended
        reason = card.reason
        merges = card.merge?.url
        let index = conversation.messages.firstIndex { $0.id == message.id } ?? 0
        let before = conversation.messages[..<index].last { $0.author.kind != .person && $0.kind == .text }
        context = before.map { String(Markdown.plain($0.text).prefix(400)) }
    }
}

struct AnswerInput: Codable { var option: Int }
struct MessageInput: Codable { var text: String }
struct ThreadInput: Codable {
    var task: String
    var title: String?
}
