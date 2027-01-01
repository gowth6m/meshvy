import Foundation
import OpenConvoyCore

/// Standing settings of a project: what every coordinator and thread turn
/// starts from.
public struct ProjectSettings: Codable, Hashable, Sendable {
    public var name: String
    /// An SF Symbol shown beside the name.
    public var icon: String
    /// What the project set out to do: its initial goal.
    public var goal: String
    /// Rules every turn is given, like Claude projects' instructions.
    public var instructions: String
    /// Folders the project works in, usually repository checkouts.
    public var folders: [String]
    /// Files every turn is pointed at, such as a spec or a brief.
    public var contextFiles: [String]
    public var coordinatorModel: ModelChoice
    /// What a new thread runs on unless a task asks for something else.
    public var threadModel: ModelChoice
    /// Models the coordinator may pick for a thread by itself. Empty means
    /// only `threadModel` unless the person names one.
    public var allowedThreadModels: [ModelChoice]
    /// Most threads that may run a turn at the same time.
    public var maxRunningThreads: Int
    /// What threads may do without asking the person. A thread can be set
    /// apart from this with `Conversation.permissionMode`.
    public var permissionMode: PermissionMode
    /// Whether a turn stopped by a usage limit runs again once it resets.
    public var continueAfterLimits: Bool
    /// Whether this project's coordinator and other projects' may message
    /// each other. Both ends must allow it.
    public var crossProjectMessages: Bool
    /// PR Watch: whether a thread is woken on its own when its pull
    /// request's checks fail, a review or comment comes in, or it is merged
    /// or closed on GitHub.
    public var watchPullRequests: Bool
    /// Whether new threads start in plan mode: they read and explore, post
    /// a plan for the person to approve, and change nothing until then.
    public var planFirst: Bool
    public var notifications: NotificationSettings

    public static let instructionsLimit = 32_768
    public static let goalLimit = 8_000
    public static let defaultIcon = "folder"

    public init(
        name: String,
        icon: String = ProjectSettings.defaultIcon,
        goal: String = "",
        instructions: String = "",
        folders: [String] = [],
        contextFiles: [String] = [],
        coordinatorModel: ModelChoice,
        threadModel: ModelChoice,
        allowedThreadModels: [ModelChoice] = [],
        maxRunningThreads: Int = 4,
        permissionMode: PermissionMode = .default,
        continueAfterLimits: Bool = true,
        crossProjectMessages: Bool = false,
        watchPullRequests: Bool = true,
        planFirst: Bool = false,
        notifications: NotificationSettings = NotificationSettings()
    ) {
        self.name = name
        self.icon = icon
        self.goal = goal
        self.instructions = instructions
        self.folders = folders
        self.contextFiles = contextFiles
        self.coordinatorModel = coordinatorModel
        self.threadModel = threadModel
        self.allowedThreadModels = allowedThreadModels
        self.maxRunningThreads = maxRunningThreads
        self.permissionMode = permissionMode
        self.continueAfterLimits = continueAfterLimits
        self.crossProjectMessages = crossProjectMessages
        self.watchPullRequests = watchPullRequests
        self.planFirst = planFirst
        self.notifications = notifications
    }

    private enum CodingKeys: String, CodingKey {
        case name, icon, goal, instructions, folders, contextFiles, coordinatorModel, threadModel
        case allowedThreadModels, maxRunningThreads, permissionMode, continueAfterLimits, crossProjectMessages
        case planFirst, notifications, watchPullRequests
    }

    /// Keys only read from projects saved by older versions.
    private enum LegacyKeys: String, CodingKey { case allowCommands }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let fallback = ModelChoice(runtime: .claudeCode, provider: .anthropic, model: "claude-opus-5-5")
        name = c.value(.name, or: "Project")
        icon = c.value(.icon, or: ProjectSettings.defaultIcon)
        goal = c.value(.goal, or: "")
        instructions = c.value(.instructions, or: "")
        folders = c.value(.folders, or: [])
        contextFiles = c.value(.contextFiles, or: [])
        coordinatorModel = c.value(.coordinatorModel, or: fallback)
        threadModel = c.value(.threadModel, or: coordinatorModel)
        allowedThreadModels = c.value(.allowedThreadModels, or: [])
        maxRunningThreads = c.value(.maxRunningThreads, or: 4)
        // Before permission modes, threads ran with permissions bypassed
        // unless commands were turned off. A saved project keeps doing what
        // it did until the person picks a mode.
        let old = try decoder.container(keyedBy: LegacyKeys.self)
        let legacy: PermissionMode = old.value(.allowCommands, or: true) ? .fullAccess : .acceptEdits
        permissionMode = c.value(.permissionMode, or: legacy)
        continueAfterLimits = c.value(.continueAfterLimits, or: true)
        crossProjectMessages = c.value(.crossProjectMessages, or: false)
        watchPullRequests = c.value(.watchPullRequests, or: true)
        planFirst = c.value(.planFirst, or: false)
        notifications = c.value(.notifications, or: NotificationSettings())
    }
}

/// Which moments in a project post a macOS notification.
public struct NotificationSettings: Codable, Hashable, Sendable {
    /// A thread asks a question, is blocked on the person, or fails.
    public var needsYou: Bool
    /// A thread is done and waits for the person's go-ahead.
    public var ready: Bool
    /// A thread posts a result.
    public var finished: Bool
    /// The coordinator replies in the project chat.
    public var coordinatorReplies: Bool
    /// Only while OpenConvoy is not the frontmost app.
    public var onlyInBackground: Bool

    public init(needsYou: Bool = true, ready: Bool = true, finished: Bool = false,
                coordinatorReplies: Bool = false, onlyInBackground: Bool = true) {
        self.needsYou = needsYou
        self.ready = ready
        self.finished = finished
        self.coordinatorReplies = coordinatorReplies
        self.onlyInBackground = onlyInBackground
    }

    private enum CodingKeys: String, CodingKey { case needsYou, ready, finished, coordinatorReplies, onlyInBackground }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        needsYou = c.value(.needsYou, or: true)
        ready = c.value(.ready, or: true)
        finished = c.value(.finished, or: false)
        coordinatorReplies = c.value(.coordinatorReplies, or: false)
        onlyInBackground = c.value(.onlyInBackground, or: true)
    }
}

/// Who wrote a message.
public struct Author: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable {
        /// The person using OpenConvoy.
        case person
        case coordinator
        case thread
        /// OpenConvoy itself: errors, notices.
        case system
    }

    public var kind: Kind
    /// The thread, when `kind` is `.thread`.
    public var threadID: String?
    /// The model that wrote it, for agents.
    public var model: ModelChoice?

    public init(kind: Kind, threadID: String? = nil, model: ModelChoice? = nil) {
        self.kind = kind
        self.threadID = threadID
        self.model = model
    }

    public static let person = Author(kind: .person)
    public static let system = Author(kind: .system)
}

/// What kind of update an agent message is, as in Claude projects. It is what
/// decides where a thread sits in the Overview.
public enum UpdateType: String, Codable, Hashable, Sendable, CaseIterable {
    /// Work is still going.
    case progress
    /// The work finished or failed.
    case result
    /// Done, waiting only for the person's go-ahead.
    case ready
    /// Can't go on until the person answers.
    case needsYou = "needs_you"
}

/// A multiple-choice question for the person, with one option recommended.
public struct Decision: Codable, Hashable, Sendable {
    public struct Option: Codable, Hashable, Sendable {
        public var label: String
        public var consequence: String
        public init(label: String, consequence: String) {
            self.label = label
            self.consequence = consequence
        }
    }

    public var question: String
    public var options: [Option]
    public var recommended: Int
    public var reason: String?
    /// The option the person picked, once they have.
    public var chosen: Int?
    /// Set on the card OpenConvoy itself puts up when a thread asks to merge a
    /// pull request: picking the first option merges it.
    public var merge: MergeAsk?
    /// Set on the card OpenConvoy puts up when a thread wants a tool its
    /// permission mode doesn't allow. The tool waits for the person's pick.
    public var approval: ToolApproval?
    /// Set on a plan card: the plan a thread asks the person to approve, in
    /// Markdown. Picking the first option approves it and ends plan mode.
    public var plan: String?

    public init(question: String, options: [Option], recommended: Int, reason: String? = nil, chosen: Int? = nil,
                merge: MergeAsk? = nil, approval: ToolApproval? = nil, plan: String? = nil) {
        self.question = question
        self.options = options
        self.recommended = recommended
        self.reason = reason
        self.chosen = chosen
        self.merge = merge
        self.approval = approval
        self.plan = plan
    }

    public var isPlan: Bool { plan != nil }
}

/// A thread's request to merge one of its pull requests.
public struct MergeAsk: Codable, Hashable, Sendable {
    public var url: String
    public var method: MergeMethod

    public init(url: String, method: MergeMethod) {
        self.url = url
        self.method = method
    }
}

/// One entry in a conversation as the person sees it.
public struct ChatMessage: Codable, Hashable, Identifiable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case text
        case decision
        /// "Started thread …", shown as a chip in the project chat.
        case threadStarted
        /// A note between agents, shown small: coordinator to thread, or
        /// thread to coordinator.
        case relay
        case error
        /// What a turn did with its tools ("Ran 3 commands, edited 2
        /// files"), shown folded above the turn's reply.
        case turnLog
        /// The person moved the conversation to another model. `text` says
        /// from what to what; `detail` holds the handoff summary the new
        /// model is given, shown folded.
        case modelSwitch
        /// The person compacted the conversation: `text` is the summary the
        /// next turn starts from, shown folded.
        case compacted
    }

    public var id: String
    public var at: Date
    public var author: Author
    public var kind: Kind
    public var text: String
    public var update: UpdateType?
    public var decision: Decision?
    /// For `.threadStarted` and `.relay`: the thread it is about.
    public var threadID: String?
    /// For the person's messages: the files they attached.
    public var attachments: [String]
    /// For `.turnLog`: each tool call, in order, and how long the turn took.
    public var steps: [TurnStep]
    public var duration: TimeInterval?
    /// For `.modelSwitch`: the handoff summary, when one was written.
    public var detail: String?
    /// For `.turnLog`: what the turn changed in the thread's folder, so its
    /// diff can be opened later.
    public var changes: TurnChanges?

    public init(
        id: String = Identifier.make("m"),
        at: Date = Date(),
        author: Author,
        kind: Kind = .text,
        text: String,
        update: UpdateType? = nil,
        decision: Decision? = nil,
        threadID: String? = nil,
        attachments: [String] = [],
        steps: [TurnStep] = [],
        duration: TimeInterval? = nil,
        changes: TurnChanges? = nil,
        detail: String? = nil
    ) {
        self.id = id
        self.at = at
        self.author = author
        self.kind = kind
        self.text = text
        self.update = update
        self.decision = decision
        self.threadID = threadID
        self.attachments = attachments
        self.steps = steps
        self.duration = duration
        self.changes = changes
        self.detail = detail
    }

    private enum CodingKeys: String, CodingKey {
        case id, at, author, kind, text, update, decision, threadID, attachments, steps, duration, changes, detail
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.value(.id, or: Identifier.make("m"))
        at = c.value(.at, or: Date(timeIntervalSince1970: 0))
        author = c.value(.author, or: .system)
        kind = c.value(.kind, or: .text)
        text = c.value(.text, or: "")
        update = c.optional(UpdateType.self, .update)
        decision = c.optional(Decision.self, .decision)
        threadID = c.optional(String.self, .threadID)
        attachments = c.value(.attachments, or: [])
        steps = c.value(.steps, or: [])
        duration = c.optional(TimeInterval.self, .duration)
        detail = c.optional(String.self, .detail)
        changes = c.optional(TurnChanges.self, .changes)
    }
}

/// One tool call in a turn, as the turn log lists it.
public struct TurnStep: Codable, Hashable, Sendable {
    public enum Group: String, Sendable, CaseIterable {
        case command, edit, read, search, web, other
    }

    /// The tool's name as the runtime gave it: "run_command", "Bash", "Edit".
    public var name: String
    /// What it was called on: a command, a path, a query.
    public var summary: String

    public init(name: String, summary: String) {
        self.name = name
        self.summary = summary
    }

    public var group: Group {
        switch name.lowercased() {
        case "run_command", "shell", "bash", "command_execution", "exec", "local_shell_call", "run_shell_command":
            return .command
        case "write_file", "edit_file", "edit", "write", "multiedit", "apply_patch", "file_change", "replace", "notebookedit":
            return .edit
        case "read_file", "read", "list_files", "ls", "list_directory", "read_many_files":
            return .read
        case "search", "grep", "glob", "search_file_content", "find":
            return .search
        case "webfetch", "websearch", "web_fetch", "web_search", "google_web_search":
            return .web
        default:
            return .other
        }
    }

    /// "Ran 3 commands, edited 2 files", for the folded log's one line.
    public static func summary(_ steps: [TurnStep]) -> String {
        var counts: [Group: Int] = [:]
        for step in steps { counts[step.group, default: 0] += 1 }
        func n(_ count: Int, _ one: String, _ many: String) -> String { "\(count) \(count == 1 ? one : many)" }
        var parts: [String] = []
        if let c = counts[.command] { parts.append("ran " + n(c, "command", "commands")) }
        if let c = counts[.edit] { parts.append("edited " + n(c, "file", "files")) }
        if let c = counts[.read] { parts.append("read " + n(c, "file", "files")) }
        if let c = counts[.search] { parts.append(n(c, "search", "searches")) }
        if let c = counts[.web] { parts.append("looked up " + n(c, "page", "pages")) }
        if let c = counts[.other] { parts.append("used " + n(c, "tool", "tools")) }
        guard var text = parts.first.map({ _ in parts.joined(separator: ", ") }) else { return "Worked" }
        text = text.prefix(1).uppercased() + text.dropFirst()
        return text
    }
}

/// Where a thread stands, derived and never stored. Mirrors the groups of the
/// Overview pane in Claude projects.
public enum ThreadState: String, Codable, Hashable, Sendable, CaseIterable {
    /// Asked a question, posted `needs_you`, or failed.
    case waitingOnYou
    /// Finished and waiting for the person's go-ahead.
    case ready
    case working
    case idle
    case resolved

    public var title: String {
        switch self {
        case .waitingOnYou: return "Needs you"
        case .ready: return "Ready for review"
        case .working: return "Working"
        case .idle: return "Done"
        case .resolved: return "Resolved"
        }
    }
}

/// The coordinator or one thread: a chat the person sees, plus what the model
/// has seen so far.
public struct Conversation: Codable, Hashable, Identifiable, Sendable {
    public static let coordinatorID = "coordinator"

    public var id: String
    public var title: String
    public var model: ModelChoice
    public var createdAt: Date
    public var messages: [ChatMessage]
    /// The model-facing history for the API runtime. CLI runtimes keep their
    /// own and leave this empty.
    public var transcript: [LLMMessage]
    /// A CLI runtime's session id, so the next turn resumes it.
    public var runtimeSessionID: String?
    /// The progress checklist, as the agent last wrote it.
    public var checklist: String?
    /// The folder this conversation works in. Threads get their own.
    public var folder: String?
    public var resolvedAt: Date?
    /// The last turn ended in an error.
    public var failed: Bool
    public var usage: Usage
    /// The same tokens split by the model that used them, keyed by
    /// `ModelChoice.spec`, so usage can be pooled per lab.
    public var usageByModel: [String: Usage]
    /// Pull requests this thread opened, oldest first.
    public var pullRequests: [PullRequest]
    /// The brief the thread was started with, kept so a model that takes
    /// over the thread later can be told what it is for.
    public var task: String?
    /// For a delegate: the thread that handed it its sub-task. It reports
    /// to that thread instead of the coordinator.
    public var parentID: String?
    /// Set when the person moved the conversation to a model that can't
    /// pick up the old one's context: the model that had it. The next turn
    /// starts with a handoff summary written from the chat, then clears it.
    public var handoffFrom: ModelChoice?
    /// This thread's own permission mode. Nil follows the project's.
    public var permissionMode: PermissionMode?
    /// Where each turn began, oldest first, so an earlier message can be
    /// edited and the conversation (and its files) taken back to it.
    public var checkpoints: [TurnCheckpoint]
    /// Plan mode: the thread may read and explore but change nothing until
    /// the person approves its plan.
    public var planning: Bool
    /// What the next turn is told before its wake, once: the summary after
    /// /compact, or the copied history after /fork. Cleared when a turn
    /// succeeds, by which time the model's own history holds it.
    public var carriedContext: String?
    /// The Linear or Jira issue the thread was started from.
    public var issue: IssueLink?

    public init(
        id: String,
        title: String,
        model: ModelChoice,
        createdAt: Date = Date(),
        messages: [ChatMessage] = [],
        transcript: [LLMMessage] = [],
        runtimeSessionID: String? = nil,
        checklist: String? = nil,
        folder: String? = nil,
        resolvedAt: Date? = nil,
        failed: Bool = false,
        usage: Usage = Usage(),
        usageByModel: [String: Usage] = [:],
        pullRequests: [PullRequest] = [],
        permissionMode: PermissionMode? = nil,
        carriedContext: String? = nil,
        checkpoints: [TurnCheckpoint] = [],
        task: String? = nil,
        parentID: String? = nil,
        handoffFrom: ModelChoice? = nil,
        planning: Bool = false,
        issue: IssueLink? = nil
    ) {
        self.id = id
        self.title = title
        self.model = model
        self.createdAt = createdAt
        self.messages = messages
        self.transcript = transcript
        self.runtimeSessionID = runtimeSessionID
        self.checklist = checklist
        self.folder = folder
        self.resolvedAt = resolvedAt
        self.failed = failed
        self.usage = usage
        self.usageByModel = usageByModel
        self.pullRequests = pullRequests
        self.task = task
        self.parentID = parentID
        self.handoffFrom = handoffFrom
        self.permissionMode = permissionMode
        self.checkpoints = checkpoints
        self.carriedContext = carriedContext
        self.planning = planning
        self.issue = issue
    }

    public var isCoordinator: Bool { id == Conversation.coordinatorID }

    /// A thread another thread started with `delegate`.
    public var isDelegate: Bool { parentID != nil }

    /// The open question the person has not answered, if any.
    public var pendingDecision: ChatMessage? {
        messages.last { $0.kind == .decision && $0.decision?.chosen == nil }
    }

    /// The tool waiting for the person's OK, if any.
    public var pendingApproval: ChatMessage? {
        guard let message = pendingDecision, message.decision?.approval != nil else { return nil }
        return message
    }

    /// The last update type an agent gave.
    public var lastUpdate: UpdateType? {
        messages.last { $0.author.kind != .person && $0.update != nil }?.update
    }

    public var lastActivity: Date { messages.last?.at ?? createdAt }

    /// The checkpoint of the turn that answered one of the person's messages.
    public func checkpoint(for messageID: String) -> TurnCheckpoint? {
        checkpoints.last { $0.messageIDs.contains(messageID) }
    }

    /// Where this thread stands, given whether a turn is running now.
    public func state(running: Bool) -> ThreadState {
        if resolvedAt != nil { return .resolved }
        // A tool waiting for the person's OK holds the turn open: it is
        // running, but it can't go on without them.
        if pendingDecision?.decision?.approval != nil { return .waitingOnYou }
        if running { return .working }
        if failed || pendingDecision != nil { return .waitingOnYou }
        switch lastUpdate {
        case .needsYou: return .waitingOnYou
        case .ready: return .ready
        default: return .idle
        }
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, model, createdAt, messages, transcript, runtimeSessionID
        case checklist, folder, resolvedAt, failed, usage, usageByModel, pullRequests, permissionMode, carriedContext, checkpoints, planning
        case issue
        case task, parentID, handoffFrom
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.value(.id, or: Identifier.make("t"))
        title = c.value(.title, or: "Thread")
        model = try c.decode(ModelChoice.self, forKey: .model)
        createdAt = c.value(.createdAt, or: Date(timeIntervalSince1970: 0))
        messages = c.value(.messages, or: [])
        transcript = c.value(.transcript, or: [])
        runtimeSessionID = c.optional(String.self, .runtimeSessionID)
        checklist = c.optional(String.self, .checklist)
        folder = c.optional(String.self, .folder)
        resolvedAt = c.optional(Date.self, .resolvedAt)
        failed = c.value(.failed, or: false)
        usage = c.value(.usage, or: Usage())
        usageByModel = c.value(.usageByModel, or: [:])
        pullRequests = c.value(.pullRequests, or: [])
        task = c.optional(String.self, .task)
        parentID = c.optional(String.self, .parentID)
        handoffFrom = c.optional(ModelChoice.self, .handoffFrom)
        permissionMode = c.optional(PermissionMode.self, .permissionMode)
        checkpoints = c.value(.checkpoints, or: [])
        carriedContext = c.optional(String.self, .carriedContext)
        planning = c.value(.planning, or: false)
        issue = c.optional(IssueLink.self, .issue)
    }
}

/// Everything about one project that is saved.
public struct ProjectState: Codable, Hashable, Sendable {
    public var id: String
    public var settings: ProjectSettings
    public var coordinator: Conversation
    public var threads: [Conversation]
    /// When the person archived the project: it moves out of the project
    /// list and starts no turns until it is restored.
    public var archivedAt: Date?
    /// Prompts the coordinator is woken with on a schedule.
    public var schedules: [ScheduledTask]
    /// Turns that had not finished when the project was saved. The engine
    /// takes them over when it opens the project and fills this in again
    /// each time it saves, so it is empty while a project is open.
    public var wakes: WakeQueue

    public init(id: String = Identifier.make("p"), settings: ProjectSettings, threads: [Conversation] = [],
                schedules: [ScheduledTask] = []) {
        self.id = id
        self.settings = settings
        self.coordinator = Conversation(
            id: Conversation.coordinatorID,
            title: settings.name,
            model: settings.coordinatorModel,
            folder: settings.folders.first
        )
        self.threads = threads
        self.schedules = schedules
        self.wakes = WakeQueue()
    }

    public func conversation(_ id: String) -> Conversation? {
        id == Conversation.coordinatorID ? coordinator : threads.first { $0.id == id }
    }

    /// Applies `change` to the conversation with `id`, if there is one.
    public mutating func update(_ id: String, _ change: (inout Conversation) -> Void) {
        if id == Conversation.coordinatorID {
            change(&coordinator)
        } else if let index = threads.firstIndex(where: { $0.id == id }) {
            change(&threads[index])
        }
    }

    public var isArchived: Bool { archivedAt != nil }

    /// The mode a conversation runs in: its own, or else the project's.
    public func permissionMode(for id: String) -> PermissionMode {
        conversation(id)?.permissionMode ?? settings.permissionMode
    }

    /// Every conversation's token use added up.
    public var usage: Usage { threads.reduce(coordinator.usage) { $0 + $1.usage } }

    private enum CodingKeys: String, CodingKey { case id, settings, coordinator, threads, archivedAt, schedules, wakes }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.value(.id, or: Identifier.make("p"))
        settings = try c.decode(ProjectSettings.self, forKey: .settings)
        coordinator = try c.decode(Conversation.self, forKey: .coordinator)
        threads = c.value(.threads, or: [])
        archivedAt = c.optional(Date.self, .archivedAt)
        schedules = c.value(.schedules, or: [])
        wakes = c.value(.wakes, or: WakeQueue())
    }
}

/// Short random ids: `t_k3j9x2`.
public enum Identifier {
    private static let alphabet = Array("abcdefghijkmnpqrstuvwxyz23456789")

    public static func make(_ prefix: String, length: Int = 8) -> String {
        var generator = SystemRandomNumberGenerator()
        let body = String((0..<length).map { _ in alphabet.randomElement(using: &generator)! })
        return "\(prefix)_\(body)"
    }
}
