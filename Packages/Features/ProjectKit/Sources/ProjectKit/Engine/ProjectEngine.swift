import Foundation

/// Gives a new thread its folder. The default shares the project's first
/// folder; the app supplies one that cuts a git worktree per thread.
public protocol ThreadFolderProvider: Sendable {
    func folder(forThread id: String, title: String, settings: ProjectSettings) async throws -> String?
}

public struct SharedFolder: ThreadFolderProvider {
    public init() {}
    public func folder(forThread id: String, title: String, settings: ProjectSettings) async throws -> String? {
        settings.folders.first
    }
}

/// The person's other projects, for coordinators that message each other.
/// The app supplies it; an engine without one can't reach other projects.
public protocol ProjectDirectory: Sendable {
    /// Projects this one may message: every other one that allows it.
    func peers(of id: String) async -> [(id: String, name: String)]
    /// Hands a note to another project's coordinator. False when that
    /// project is gone or doesn't take messages.
    func deliver(_ text: String, from id: String, fromName: String, to target: String) async -> Bool
}

/// What changed, for the UI.
public enum EngineEvent: Hashable, Sendable {
    /// A conversation's messages, state or settings changed.
    case changed(String)
    /// What a running turn is doing now; nil when it stopped.
    case activity(String, RuntimeActivity?)
}

/// Runs one project: the coordinator, its threads, and the wakes between
/// them. Every model, whatever its runtime, is driven through here, and every
/// project tool lands here.
public actor ProjectEngine {
    public internal(set) var state: ProjectState

    private let runtimes: RuntimeFactory
    private let memory: MemoryStore
    private let folders: ThreadFolderProvider
    private let pullRequests: PullRequestService
    private let checkpoints: CheckpointService
    private let diffs: DiffService
    private let issues: IssueService
    private let store: ProjectStore?
    let clock: @Sendable () -> Date

    /// Wakes waiting for a conversation's next turn.
    var pending: [String: [Wake]] = [:]
    private var running: [String: Task<Void, Never>] = [:]
    /// The running turn's wakes, saved so a turn cut off by quitting
    /// OpenConvoy can run again when the project next opens.
    private var runningWakes: [String: [Wake]] = [:]
    /// Turns cut off when the project was last closed; see `continueSavedTurns`.
    private var interrupted: [String: [Wake]] = [:]
    /// Conversations that already answered the person this turn.
    private var replied: Set<String> = []
    /// Where attached files are copied, so every runtime can read them and
    /// they outlive the originals. Nil keeps the paths as given.
    private let attachmentsFolder: String?
    private var currentActivity: [String: RuntimeActivity] = [:]
    private var observers: [UUID: AsyncStream<EngineEvent>.Continuation] = [:]
    private var idleWaiters: [CheckedContinuation<Void, Never>] = []
    private var directory: ProjectDirectory?
    /// Where every turn's tokens and limits are logged, pooled across
    /// projects. Nil logs nothing.
    private var ledger: UsageLedger?
    /// The running turn's tool calls, and when and where in the chat it began.
    private var turnSteps: [String: StepLog] = [:]
    private var turnStarts: [String: (at: Date, index: Int)] = [:]
    /// What the running turn changed in its folder, once it has ended.
    private var turnChanges: [String: TurnChanges] = [:]
    /// A failed turn's wakes, kept so the person can retry it.
    private var failedWakes: [String: [Wake]] = [:]
    /// Turns stopped by a usage limit, waiting for it to reset.
    private var resumes: [String: Task<Void, Never>] = [:]
    /// When each waiting conversation runs again.
    public private(set) var resumesAt: [String: Date] = [:]
    /// Why the last save failed; nil once a save works again. Each later
    /// save tries again, so nothing is lost once the cause (a full disk,
    /// say) is fixed while OpenConvoy is still open.
    public private(set) var saveError: String?
    /// The wakes each of those turns runs with.
    private var resumeWakes: [String: [Wake]] = [:]
    /// Wakes the coordinator when scheduled tasks come due; see Schedules.swift.
    var scheduler: Task<Void, Never>?
    /// The calendar schedules are read in: the Mac's local time.
    var scheduleCalendar: Calendar = .current
    /// Runs openconvoy.json's setup and the person's Test, Lint and Run buttons.
    public nonisolated let actionRunner = ActionRunner()
    /// Tools waiting for the person's OK, by the approval card's message id.
    private var approvals: [String: (conversation: String, answer: CheckedContinuation<ToolApproval.Answer, Never>)] = [:]
    /// Conversations going back to a checkpoint; no turn starts meanwhile.
    private var rewinding: Set<String> = []
    /// PR Watch's polling loop, while the app runs it.
    private var watcher: Task<Void, Never>?
    /// Conversations being compacted, and the summary posted so far.
    private var compacting: [String: String] = [:]

    public init(
        state: ProjectState,
        runtimes: RuntimeFactory,
        memory: MemoryStore,
        folders: ThreadFolderProvider = SharedFolder(),
        pullRequests: PullRequestService = HostedPullRequests(),
        checkpoints: CheckpointService = NoCheckpoints(),
        diffs: DiffService = GitDiffs(),
        issues: IssueService = IssueTrackers(),
        store: ProjectStore? = nil,
        attachments: String? = nil,
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.attachmentsFolder = attachments
        // Approval cards left from a run that ended can no longer let
        // anything run.
        var state = Self.expiringApprovals(state, keep: [])
        // Turns that hadn't finished when the project was last saved. They
        // start once the app calls continueSavedTurns().
        let saved = state.wakes
        state.wakes = WakeQueue()
        let exists = { (id: String) in state.conversation(id) != nil }
        self.pending = saved.waiting.filter { exists($0.key) && !$0.value.isEmpty }
        self.interrupted = saved.running.filter { exists($0.key) && !$0.value.isEmpty }
        self.failedWakes = saved.failed.filter { exists($0.key) && !$0.value.isEmpty }
        self.resumeWakes = saved.resuming.filter { exists($0.key) }.mapValues(\.wakes)
        self.resumesAt = saved.resuming.filter { exists($0.key) }.mapValues(\.at)
        self.state = state
        self.runtimes = runtimes
        self.memory = memory
        self.folders = folders
        self.pullRequests = pullRequests
        self.checkpoints = checkpoints
        self.diffs = diffs
        self.issues = issues
        self.store = store
        self.clock = clock
    }

    /// The project's memory files, for the settings window to list and edit.
    public nonisolated var memoryStore: MemoryStore { memory }

    public func setDirectory(_ directory: ProjectDirectory?) {
        self.directory = directory
    }

    public func setLedger(_ ledger: UsageLedger?) {
        self.ledger = ledger
    }

    // MARK: - Observing

    public func events() -> AsyncStream<EngineEvent> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<EngineEvent>.makeStream()
        observers[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeObserver(id) }
        }
        return stream
    }

    private func removeObserver(_ id: UUID) { observers[id] = nil }

    private func emit(_ event: EngineEvent) {
        for observer in observers.values { observer.yield(event) }
    }

    public func isRunning(_ id: String) -> Bool { running[id] != nil }

    /// Conversations with a turn running or waiting to run.
    public func busy() -> Set<String> {
        Set(running.keys).union(pending.filter { !$0.value.isEmpty }.keys)
    }

    public func activities() -> [String: RuntimeActivity] { currentActivity }

    public func activity(_ id: String) -> RuntimeActivity? { currentActivity[id] }

    /// For each running turn: when it began and how many tools it has used.
    public func progress() -> [String: TurnProgress] {
        turnStarts.reduce(into: [:]) { out, entry in
            out[entry.key] = TurnProgress(started: entry.value.at, steps: turnSteps[entry.key]?.steps.count ?? 0)
        }
    }

    /// Conversations whose last turn failed and can be run again.
    public func retryable() -> Set<String> { Set(failedWakes.keys) }

    /// Runs a failed turn again, with the same wakes. The error stays in
    /// the chat, so what happened is still there to read.
    public func retry(_ id: String) {
        guard let wakes = failedWakes.removeValue(forKey: id), state.conversation(id) != nil else { return }
        cancelResume(id)
        state.update(id) { $0.failed = false }
        note("Trying again.", in: id)
        pending[id, default: []].insert(contentsOf: wakes, at: 0)
        startIfPossible(id)
        save()
    }

    public func threadState(_ id: String) -> ThreadState? {
        state.conversation(id)?.state(running: running[id] != nil || pending[id]?.isEmpty == false)
    }

    /// Threads grouped the way the Overview shows them.
    public func overview() -> [(ThreadState, [Conversation])] {
        let grouped = Dictionary(grouping: state.threads) { threadState($0.id) ?? .idle }
        return ThreadState.allCases.compactMap { group in
            guard let threads = grouped[group], !threads.isEmpty else { return nil }
            return (group, threads.sorted { $0.lastActivity > $1.lastActivity })
        }
    }

    /// Returns once no turn is running or waiting.
    public func waitUntilIdle() async {
        if running.isEmpty && pending.values.allSatisfy(\.isEmpty) { return }
        await withCheckedContinuation { idleWaiters.append($0) }
    }

    // MARK: - The tool bridge

    /// Starts serving the project tools to CLI agents on a Unix socket. Keep
    /// the returned server for as long as the project is open.
    public nonisolated func startBridge(at path: String) throws -> ToolBridgeServer {
        let server = ToolBridgeServer(path: path) { [weak self] request in
            guard let self else { return .error("The project is closed.") }
            return await self.handleTool(request.name, request.input, from: request.conversation)
        }
        try server.start()
        return server
    }

    // MARK: - The person

    /// The person writes in the project chat or in a thread. While a turn is
    /// running the message waits, shown as queued, and goes into the next
    /// turn with anything else that arrived meanwhile, as in Claude.
    public func personSays(_ text: String, attachments: [String] = [], in id: String = Conversation.coordinatorID) {
        guard state.conversation(id) != nil else { return }
        let now = clock()
        let messageID = Identifier.make("m")
        let files = keep(attachments, for: messageID)
        state.update(id) {
            // Writing back while a plan waits asks for changes to it: the
            // card closes as "Change" and the thread revises from the message.
            if let index = $0.messages.lastIndex(where: { $0.decision?.isPlan == true && $0.decision?.chosen == nil }) {
                $0.messages[index].decision?.chosen = Self.changePlanOption
            }
            $0.messages.append(ChatMessage(id: messageID, at: now, author: .person, text: text, attachments: files))
            $0.resolvedAt = nil
            $0.failed = false
        }
        changed(id)
        deliver(Wake(kind: .person, at: now, text: text, messageID: messageID, attachments: files), to: id)
    }

    /// The person starts a thread themselves, from the Threads panel's +:
    /// it runs on the project's thread model and the task is their first
    /// message, so the thread treats it as the person's own words.
    @discardableResult
    public func personStartsThread(_ task: String, title: String? = nil, model: ModelChoice? = nil,
                                   planFirst: Bool? = nil) async throws -> String {
        var task = task.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !task.isEmpty else { throw ToolInputError("Say what the thread should do.") }
        let model = model ?? state.settings.threadModel
        _ = try runtimes.runtime(for: model)

        // A Linear or Jira link (or a key) on its own starts the thread from
        // that issue: its text becomes the task.
        var issue: Issue?
        if let reference = IssueReference.parse(task),
           reference.source != nil || !issues.connected().isEmpty {
            let found = try await issues.issue(task)
            issue = found
            task = Self.task(from: found)
        }
        let title = title.flatMap { $0.isEmpty ? nil : $0 } ?? issue.map { Self.title(for: $0.title) } ?? Self.title(for: task)

        let id = Identifier.make("t")
        let folder = try await folders.folder(forThread: id, title: title, settings: state.settings)
        let now = clock()
        state.threads.append(Conversation(id: id, title: title, model: model, createdAt: now, folder: folder, task: task,
                                          planning: planFirst ?? state.settings.planFirst, issue: issue?.link))
        state.update(Conversation.coordinatorID) {
            $0.messages.append(ChatMessage(at: now, author: .person, kind: .threadStarted, text: title, threadID: id))
        }
        setUpWorktree(id)
        changed(Conversation.coordinatorID)
        personSays(task, in: id)
        return id
    }

    /// A short title from a task's first line, for threads the person starts.
    static func title(for task: String) -> String {
        let line = task.split(whereSeparator: \.isNewline).first.map(String.init) ?? task
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        guard trimmed.count > 48 else { return trimmed }
        let cut = trimmed.prefix(48)
        let words = cut.split(separator: " ").dropLast()
        return (words.isEmpty ? String(cut) : words.joined(separator: " ")) + "…"
    }

    /// The person's messages in each conversation still waiting for a turn.
    public func queued() -> [String: Set<String>] {
        pending.compactMapValues { wakes in
            let ids = Set(wakes.compactMap(\.messageID))
            return ids.isEmpty ? nil : ids
        }
    }

    /// Takes back a queued message before its turn starts, so it can be
    /// edited. Returns it, or nil once it has been picked up.
    @discardableResult
    public func withdraw(_ messageID: String, in id: String) -> ChatMessage? {
        guard let index = pending[id]?.firstIndex(where: { $0.messageID == messageID }) else { return nil }
        pending[id]?.remove(at: index)
        if pending[id]?.isEmpty == true { pending[id] = nil }
        let message = state.conversation(id)?.messages.first { $0.id == messageID }
        state.update(id) { $0.messages.removeAll { $0.id == messageID } }
        save()
        changed(id)
        return message
    }

    // MARK: - Checkpoints

    /// The person edits one of their earlier messages and sends it again.
    /// The conversation goes back to just before the turn that answered it:
    /// later messages leave the chat, the model's history is cut back, and
    /// with `rollBackFiles`, a thread's files go back to how they were then.
    /// Returns whether the files went back.
    @discardableResult
    public func editAndResend(_ messageID: String, in id: String, text: String, rollBackFiles: Bool = true) async throws -> Bool {
        guard let conversation = state.conversation(id),
              let original = conversation.messages.first(where: { $0.id == messageID }),
              original.author.kind == .person, original.kind == .text else {
            throw ToolInputError("That message is no longer in the chat.")
        }
        guard running[id] == nil, pending[id]?.isEmpty ?? true, !rewinding.contains(id) else {
            throw ToolInputError("Stop the turn first, then edit the message.")
        }
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || !original.attachments.isEmpty else {
            throw ToolInputError("Write something to send.")
        }

        rewinding.insert(id)
        defer {
            rewinding.remove(id)
            startIfPossible(id)
            save()
        }
        let checkpoint = conversation.checkpoint(for: messageID)
        var restored = false
        if rollBackFiles, let checkpoint, checkpoint.hasFiles {
            // Nothing in the chat changes unless the files went back.
            try await checkpoints.restore(checkpoint.snapshots)
            restored = true
        }
        if let checkpoint {
            let later = (state.conversation(id)?.checkpoints ?? []).filter { $0.turn >= checkpoint.turn }
            await checkpoints.discard(later.flatMap(\.snapshots))
        }

        guard let current = state.conversation(id),
              let index = current.messages.firstIndex(where: { $0.id == messageID }) else {
            throw ToolInputError("That message is no longer in the chat.")
        }
        let kept = Array(current.messages[..<index])
        // Other messages the same turn answered, sent before this one, go
        // again with it; they stay in the chat as they are.
        let alongside: [ChatMessage] = (checkpoint?.messageIDs ?? [])
            .prefix { $0 != messageID }
            .compactMap { earlier in kept.first { $0.id == earlier } }
        // The API runtime's history can be cut back to the checkpoint. A CLI
        // session can't be, so it starts again with the chat retold.
        // A /compact after the message replaced the history the checkpoint
        // counted, so that history is retold instead.
        let compactedSince = current.messages[index...].contains { $0.kind == .compacted }
        let cutsTranscript = checkpoint != nil && current.runtimeSessionID == nil && !compactedSince
        let recap = cutsTranscript ? nil : Self.recap(kept.filter { !alongside.contains($0) })

        cancelResume(id)
        failedWakes[id] = nil
        let now = clock()
        let resent = ChatMessage(id: Identifier.make("m"), at: now, author: .person, text: text, attachments: original.attachments)
        state.update(id) {
            $0.messages = kept + [resent]
            if let checkpoint, cutsTranscript {
                $0.transcript = Array($0.transcript.prefix(checkpoint.transcriptCount))
            } else {
                $0.transcript = []
                $0.runtimeSessionID = nil
            }
            if compactedSince { $0.carriedContext = nil }
            if let checkpoint {
                $0.checkpoints.removeAll { $0.turn >= checkpoint.turn }
            }
            $0.failed = false
            $0.resolvedAt = nil
        }
        save()
        changed(id)

        var notice = "The person edited one of their earlier messages. The conversation went back to just before it: what came after is gone from the chat"
        if restored {
            notice += ", and the files in your folder are back as they were then (commits made since then that weren't pushed were undone too)"
        } else if let checkpoint, checkpoint.hasFiles {
            notice += ". The person chose to keep the files as they are now, so changes you made after that point are still there"
        }
        notice += ". Answer the edited message as the latest one."
        if let recap { notice += "\n\nYour earlier session couldn't be taken back, so here is the chat up to that point:\n" + recap }

        var wakes = [Wake(kind: .rewind, at: now, text: notice)]
        wakes += alongside.map { Wake(kind: .person, at: $0.at, text: $0.text, messageID: $0.id, attachments: $0.attachments) }
        wakes.append(Wake(kind: .person, at: now, text: text, messageID: resent.id, attachments: resent.attachments))
        pending[id, default: []].append(contentsOf: wakes)
        return restored
    }

    /// Notes where the conversation stands as a turn begins, with a snapshot
    /// of the files when the conversation has a worktree of its own.
    private func checkpoint(_ id: String, _ wakes: [Wake]) async {
        guard let conversation = state.conversation(id) else { return }
        let turn = (conversation.checkpoints.last?.turn ?? 0) + 1
        var checkpoint = TurnCheckpoint(
            turn: turn,
            at: clock(),
            messageIDs: wakes.compactMap(\.messageID),
            transcriptCount: conversation.transcript.count,
            sessionID: conversation.runtimeSessionID
        )
        if let folder = ownFolder(of: conversation) {
            // A failed snapshot only means this turn's files can't go back.
            checkpoint.snapshots = (try? await checkpoints.capture(folder: folder, conversation: id, turn: turn)) ?? []
        }
        state.update(id) { $0.checkpoints.append(checkpoint) }
    }

    /// A thread's folder when it is its own, not one of the project's
    /// folders that the person and other threads share.
    private func ownFolder(of conversation: Conversation) -> String? {
        guard !conversation.isCoordinator, let folder = conversation.folder else { return nil }
        let standard = { (path: String) in URL(fileURLWithPath: path).standardizedFileURL.path }
        let shared = Set(state.settings.folders.map(standard))
        return shared.contains(standard(folder)) ? nil : folder
    }

    /// The chat so far, retold for a model whose session started over.
    static func recap(_ messages: [ChatMessage], limit: Int = 24_000) -> String? {
        var lines: [String] = []
        for message in messages where message.kind == .text || message.kind == .relay {
            let text = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let who: String
            switch message.author.kind {
            case .person: who = "person"
            case .system: who = "note"
            default: who = "you"
            }
            let body = text.count > 2_000 ? String(text.prefix(2_000)) + " […]" : text
            lines.append("<\(who)>\n\(body)\n</\(who)>")
        }
        guard !lines.isEmpty else { return nil }
        // The newest part matters most, so the oldest goes first when long.
        var total = 0
        var kept: [String] = []
        for line in lines.reversed() {
            total += line.count
            if total > limit && !kept.isEmpty { break }
            kept.insert(line, at: 0)
        }
        let cut = kept.count < lines.count ? "(earlier messages left out)\n" : ""
        return "<earlier-chat>\n" + cut + kept.joined(separator: "\n") + "\n</earlier-chat>"
    }

    /// Copies attachments into the attachments folder, under the message.
    private func keep(_ paths: [String], for messageID: String) -> [String] {
        guard let folder = attachmentsFolder, !paths.isEmpty else { return paths }
        let destination = (folder as NSString).appendingPathComponent(messageID)
        try? FileManager.default.createDirectory(atPath: destination, withIntermediateDirectories: true)
        return paths.map { path in
            let target = (destination as NSString).appendingPathComponent((path as NSString).lastPathComponent)
            do {
                try FileManager.default.copyItem(atPath: path, toPath: target)
                return target
            } catch {
                return path
            }
        }
    }

    /// The person picks an option on a decision card. On a merge card, the
    /// first option merges the pull request before the thread hears back.
    public func answer(decision messageID: String, in id: String, option: Int) async {
        guard let message = state.conversation(id)?.messages.first(where: { $0.id == messageID }),
              var decision = message.decision, decision.chosen == nil,
              decision.options.indices.contains(option) else { return }
        decision.chosen = option
        if decision.approval != nil {
            return answerApproval(messageID, in: id, decision: decision)
        }
        state.update(id) { conversation in
            if let index = conversation.messages.firstIndex(where: { $0.id == messageID }) {
                conversation.messages[index].decision = decision
            }
        }
        changed(id)
        if decision.isPlan {
            return answerPlan(option: option, in: id)
        }
        let label = decision.options[option].label
        var text = "Chose \"\(label)\" on \"\(decision.question)\"."
        if let ask = decision.merge, option == 0 {
            text += " " + (await merge(ask.url, method: ask.method, in: id))
        }
        deliver(Wake(kind: .decision, at: clock(), text: text), to: id)
    }

    // MARK: - Plan mode

    static let approvePlanOption = 0
    static let changePlanOption = 1

    /// The person approves a plan, which ends plan mode and lets the thread
    /// start, or asks for changes, which waits for them to say what.
    private func answerPlan(option: Int, in id: String) {
        guard option == Self.approvePlanOption else {
            note("Tell the thread what to change. It stays in plan mode and posts a new plan.", in: id)
            save()
            return
        }
        let wasPlanning = state.conversation(id)?.planning ?? false
        state.update(id) { $0.planning = false }
        save()
        changed(id)
        let text = wasPlanning
            ? "Approved your plan. Plan mode is off: you can now change files, run commands, commit and open a pull request. Carry out the plan."
            : "Approved your plan. Carry it out."
        deliver(Wake(kind: .decision, at: clock(), text: text), to: id)
    }

    /// The person turns plan mode on or off for a thread. Turning it off
    /// while a plan waits approves that plan; otherwise it takes effect from
    /// the thread's next turn.
    public func setPlanning(_ planning: Bool, for id: String) async {
        guard let thread = state.conversation(id), !thread.isCoordinator, thread.planning != planning else { return }
        if !planning, let card = thread.messages.last(where: { $0.decision?.isPlan == true && $0.decision?.chosen == nil }) {
            await answer(decision: card.id, in: id, option: Self.approvePlanOption)
            return
        }
        state.update(id) { $0.planning = planning }
        note(planning
             ? "Plan mode is on. The thread posts a plan for you to approve before it changes anything."
             : "Plan mode is off. The thread can change files from its next turn.", in: id)
        save()
        if !planning, isRunning(id) == false, pending[id]?.isEmpty ?? true {
            // Tell an idle thread it may go ahead, so it doesn't sit waiting
            // for an approval that is no longer needed.
            if thread.messages.contains(where: { $0.author.kind == .thread }) {
                deliver(Wake(kind: .decision, at: clock(), text: "The person turned plan mode off. You can now change files, run commands, commit and open a pull request. Go ahead with the work."), to: id)
            }
        }
    }

    private func submitPlan(_ input: JSONValue, in conversation: Conversation) throws -> ToolOutput {
        let plan: String = try input.required("plan")
        guard !plan.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ToolInputError("Write the plan.") }
        let summary = input["summary"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let decision = Decision(
            question: summary.isEmpty ? "Approve this plan?" : summary,
            options: [
                .init(label: "Approve", consequence: conversation.planning
                      ? "Ends plan mode, and the thread starts the work as planned."
                      : "The thread starts the work as planned."),
                .init(label: "Change", consequence: "The thread keeps planning. Tell it what to change in the message box."),
            ],
            recommended: Self.approvePlanOption,
            plan: plan
        )
        let now = clock()
        let author = author(for: conversation.id)
        state.update(conversation.id) {
            // A new plan replaces one still waiting.
            for index in $0.messages.indices where $0.messages[index].decision?.isPlan == true && $0.messages[index].decision?.chosen == nil {
                $0.messages[index].decision?.chosen = Self.changePlanOption
            }
            $0.messages.append(ChatMessage(at: now, author: author, kind: .decision, text: decision.question, update: .needsYou, decision: decision))
        }
        replied.insert(conversation.id)
        changed(conversation.id)

        // The coordinator hears that the thread waits on the person.
        deliver(Wake(
            kind: .relay, at: now,
            text: "[needs_you] Posted a plan for the person to approve: \(decision.question)",
            from: author, fromTitle: conversation.title
        ), to: Conversation.coordinatorID)
        return ToolOutput("The plan card is posted. End your turn now and change nothing; the person's answer arrives as a new turn.")
    }

    /// Tools that only look, which plan mode keeps.
    static let readOnlyWorkspaceTools: Set<String> = ["read_file", "list_files", "search"]

    // MARK: - Diffs

    /// The newest turn in a thread that changed its files.
    public func latestChangedTurn(in id: String) -> ChatMessage? {
        state.conversation(id)?.messages.last { $0.changes != nil }
    }

    /// The changes a thread's diff view shows. For `.turn`, the turn logged
    /// as `turn`, or the newest one that changed anything. The branch is
    /// compared with its pull request's base, or the default branch.
    public func diff(_ scope: DiffScope, in id: String, turn messageID: String? = nil) async throws -> [FileDiff] {
        guard let conversation = state.conversation(id), let folder = conversation.folder else {
            throw ToolInputError("This thread has no folder, so there are no changes to show.")
        }
        var changes: TurnChanges?
        if scope == .turn {
            let message = messageID.flatMap { messageID in conversation.messages.first { $0.id == messageID } }
                ?? latestChangedTurn(in: id)
            changes = message?.changes
            guard changes != nil else { return [] }
        }
        let base = (conversation.pullRequests.last { $0.isOpen } ?? conversation.pullRequests.last)?.base
        return try await diffs.diff(scope, folder: folder, turn: changes, base: base)
    }

    /// The person sends the comments they left on a diff. They reach the
    /// thread as the person's own message, like anything they type.
    public func personComments(_ comments: [DiffComment], scope: DiffScope, note: String = "", in id: String) {
        guard !comments.isEmpty || !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let text = comments.isEmpty ? note : DiffComment.message(comments, scope: scope, note: note)
        personSays(text, in: id)
    }

    // MARK: - Pull requests

    /// The person presses Merge on a thread's pull request. The outcome shows
    /// in the thread, and the thread is woken to wrap up.
    public func mergePullRequest(_ url: String, in id: String, method: MergeMethod = .squash) async {
        let outcome = await merge(url, method: method, in: id)
        note(outcome, in: id)
        save()
        deliver(Wake(kind: .pullRequest, at: clock(), text: "The person pressed Merge in OpenConvoy. \(outcome)"), to: id)
    }

    /// Reads the state and checks of a thread's open pull requests again.
    public func refreshPullRequests(in id: String) async {
        guard let open = state.conversation(id)?.pullRequests.filter(\.isOpen), !open.isEmpty else { return }
        // With PR Watch on, a read is a watch: what it finds wakes the thread
        // rather than slipping past the next poll.
        if state.settings.watchPullRequests && !state.isArchived && id != Conversation.coordinatorID {
            return await watch(id)
        }
        for pullRequest in open {
            if let fresh = try? await pullRequests.status(of: pullRequest) { record(fresh, in: id) }
        }
        save()
    }

    /// Merges and records the result; returns a line saying what happened.
    private func merge(_ url: String, method: MergeMethod, in id: String) async -> String {
        guard let pullRequest = state.conversation(id)?.pullRequests.first(where: { $0.url == url }) else {
            return "That pull request isn't one of this thread's."
        }
        guard pullRequest.isOpen else { return "\(pullRequest.host.requestNoun.capitalizedFirst) \(pullRequest.reference) is already \(pullRequest.state.title.lowercased())." }
        do {
            let merged = try await pullRequests.merge(pullRequest, method: method)
            record(merged, in: id)
            return merged.state == .merged
                ? "Merged \(merged.host.requestNoun) \(merged.reference) into \(merged.base)."
                : "Asked \(merged.host.displayName) to merge \(merged.reference); it is \(merged.state.title.lowercased()) for now (it may be waiting on checks or a merge queue)."
        } catch {
            return "Could not merge \(pullRequest.reference): \(Self.message(error))"
        }
    }

    private func record(_ pullRequest: PullRequest, in id: String) {
        state.update(id) { conversation in
            if let index = conversation.pullRequests.firstIndex(where: { $0.url == pullRequest.url }) {
                var pullRequest = pullRequest
                // A plain status read doesn't know what PR Watch has passed on.
                if pullRequest.watch == nil { pullRequest.watch = conversation.pullRequests[index].watch }
                conversation.pullRequests[index] = pullRequest
            } else {
                conversation.pullRequests.append(pullRequest)
            }
        }
        changed(id)
    }

    // MARK: - PR Watch

    /// Starts watching the threads' open pull requests on GitHub, every
    /// `interval` seconds, while the project's settings allow it.
    public func startWatchingPullRequests(every interval: TimeInterval = 90) {
        watcher?.cancel()
        watcher = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(max(5, interval) * 1_000_000_000))
                guard !Task.isCancelled, let self else { return }
                await self.watchPullRequests()
            }
        }
    }

    public func stopWatchingPullRequests() {
        watcher?.cancel()
        watcher = nil
    }

    /// One look at every thread's open pull requests. A thread is woken when
    /// checks fail on its latest push, when someone reviews or comments, or
    /// when the pull request is merged or closed on GitHub.
    public func watchPullRequests() async {
        guard state.settings.watchPullRequests, !state.isArchived else { return }
        for thread in state.threads where thread.pullRequests.contains(where: \.isOpen) {
            await watch(thread.id)
        }
    }

    private func watch(_ id: String) async {
        let open = state.conversation(id)?.pullRequests.filter(\.isOpen) ?? []
        var headlines: [String] = []
        var wakes: [String] = []
        for read in open {
            guard let fresh = try? await pullRequests.status(of: read) else { continue }
            let feedback = fresh.isOpen ? ((try? await pullRequests.feedback(on: fresh)) ?? []) : []
            // Read again after the awaits: a turn may have pushed meanwhile.
            guard let stored = state.conversation(id)?.pullRequests.first(where: { $0.url == read.url }) else { continue }
            let report = PullRequestWatch.report(stored: stored, fresh: fresh, feedback: feedback)
            record(report.pullRequest, in: id)
            headlines += report.headlines
            if let wake = report.wake { wakes.append(wake) }
        }
        save()
        guard !wakes.isEmpty, state.settings.watchPullRequests else { return }
        if state.conversation(id)?.resolvedAt != nil {
            state.update(id) { $0.resolvedAt = nil }
        }
        note("PR Watch: " + headlines.joined(separator: " "), in: id)
        save()
        deliver(Wake(kind: .github, at: clock(), text: wakes.joined(separator: "\n\n")), to: id)
    }

    static func message(_ error: Error) -> String {
        (error as? ToolInputError)?.message ?? String(describing: error)
    }

    /// Stops a running turn. The person's queued messages are taken back and
    /// returned, so the app can put them back in the message box, as Claude
    /// does; other waiting wakes are dropped. Wakes that arrive later start a
    /// new turn.
    @discardableResult
    public func stop(_ id: String) -> [ChatMessage] {
        cancelResume(id)
        let withdrawn = (pending[id] ?? []).compactMap(\.messageID).compactMap { withdraw($0, in: id) }
        pending[id] = nil
        running[id]?.cancel()
        expireApprovals(in: id)
        save()
        return withdrawn
    }

    /// The person resolves or reopens a thread from its menu.
    public func setResolved(_ id: String, _ resolved: Bool) {
        let now = clock()
        state.update(id) { $0.resolvedAt = resolved ? now : nil }
        // A resolved thread's dev server has no one watching it.
        if resolved { actionRunner.stopAll(in: id) }
        save()
        changed(id)
    }

    public func update(settings: ProjectSettings) {
        if !settings.continueAfterLimits {
            for id in Array(resumes.keys) { cancelResume(id) }
        }
        // The coordinator's model changes like a thread's, with a handoff
        // when its context can't move across.
        setModel(settings.coordinatorModel, for: Conversation.coordinatorID)
        state.settings = settings
        state.coordinator.model = settings.coordinatorModel
        state.coordinator.title = settings.name
        moveCoordinatorFolder(to: settings.folders)
        allowWaitingApprovals()
        save()
        changed(Conversation.coordinatorID)
    }

    /// The coordinator works in the project's first folder. A project that
    /// had none, or lost the one the coordinator was in, moves it to the
    /// first folder there is now, so a repository added later is one it can
    /// read. A CLI session is tied to the folder it started in, so one that
    /// moves starts from a summary instead.
    private func moveCoordinatorFolder(to folders: [String]) {
        let current = state.coordinator.folder
        if let current, folders.contains(current) { return }
        let next = folders.first
        guard next != current else { return }
        state.coordinator.folder = next
        if state.coordinator.runtimeSessionID != nil {
            state.coordinator.handoffFrom = state.coordinator.handoffFrom ?? state.coordinator.model
            state.coordinator.runtimeSessionID = nil
        }
    }

    /// Archives or restores the project. An archived project keeps what is
    /// waiting but starts no turn until it is restored.
    public func setArchived(_ archived: Bool) {
        state.archivedAt = archived ? (state.archivedAt ?? clock()) : nil
        save()
        changed(Conversation.coordinatorID)
        if !archived {
            for id in Array(pending.keys) { startIfPossible(id) }
        }
    }

    // MARK: - Other projects

    /// A note from another project's coordinator. False when this project
    /// doesn't take messages from other projects.
    @discardableResult
    public func receive(fromProject name: String, _ text: String) -> Bool {
        guard state.settings.crossProjectMessages, !state.isArchived else { return false }
        let now = clock()
        state.update(Conversation.coordinatorID) {
            $0.messages.append(ChatMessage(at: now, author: .system, kind: .relay, text: "From the project \"\(name)\": \(text)"))
        }
        changed(Conversation.coordinatorID)
        deliver(Wake(kind: .project, at: now, text: text, fromTitle: name), to: Conversation.coordinatorID)
        return true
    }

    private func messageProject(_ input: JSONValue) async throws -> ToolOutput {
        guard state.settings.crossProjectMessages else {
            throw ToolInputError("Messaging other projects is off in this project's settings. The person can turn it on under Project settings > General.")
        }
        guard let directory else { throw ToolInputError("Other projects can't be reached from here.") }
        let target: String = try input.required("project_id")
        let text: String = try input.required("text")
        let peers = await directory.peers(of: state.id)
        guard let peer = peers.first(where: { $0.id == target || $0.name == target }) else {
            throw ToolInputError("No project \(target) takes messages. Call list_projects.")
        }
        guard await directory.deliver(text, from: state.id, fromName: state.settings.name, to: peer.id) else {
            throw ToolInputError("\(peer.name) doesn't take messages from other projects.")
        }
        note("Sent a note to the project \"\(peer.name)\".", in: Conversation.coordinatorID)
        return ToolOutput("Sent to \(peer.name).")
    }

    private func listProjects() async throws -> ToolOutput {
        guard state.settings.crossProjectMessages else {
            throw ToolInputError("Messaging other projects is off in this project's settings.")
        }
        let peers = await directory?.peers(of: state.id) ?? []
        guard !peers.isEmpty else { return ToolOutput("No other project takes messages.") }
        return ToolOutput(peers.map { "\($0.id) \"\($0.name)\"" }.joined(separator: "\n"))
    }

    // MARK: - Usage limits

    /// Runs the turn's wakes again once the limit resets.
    private func scheduleResume(_ id: String, at date: Date, wakes: [Wake]) {
        cancelResume(id)
        resumesAt[id] = date
        resumeWakes[id] = wakes
        let delay = max(1, date.timeIntervalSince(clock()))
        resumes[id] = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await self?.resume(id, wakes: wakes)
        }
    }

    private func resume(_ id: String, wakes: [Wake]) {
        resumes[id] = nil
        resumesAt[id] = nil
        resumeWakes[id] = nil
        guard state.conversation(id) != nil else { return }
        state.update(id) { $0.failed = false }
        note("Usage limits have reset. Continuing.", in: id)
        let notice = Wake(kind: .resume, at: clock(), text: "Your last turn stopped at a usage limit, which has now reset. Carry on where you left off.")
        pending[id, default: []].insert(contentsOf: wakes + [notice], at: 0)
        startIfPossible(id)
        save()
    }

    private func cancelResume(_ id: String) {
        resumes[id]?.cancel()
        resumes[id] = nil
        resumesAt[id] = nil
        resumeWakes[id] = nil
    }

    /// Moves a conversation to another model from its next turn. A turn
    /// that is running finishes on the old model.
    ///
    /// Within one runtime and provider the session or transcript carries
    /// over, so the new model remembers everything. Across them it can't: a
    /// different runtime can't resume another's session or replay another
    /// provider's tool calls. Then the old context is dropped and the next
    /// turn opens with a handoff summary written from the chat.
    public func setModel(_ model: ModelChoice, for id: String) {
        guard let conversation = state.conversation(id), conversation.model != model else { return }
        let old = conversation.model
        let loses = Handoff.losesContext(from: old, to: model)
        let hasContext = running[id] != nil || !conversation.transcript.isEmpty
            || conversation.runtimeSessionID != nil || conversation.handoffFrom != nil
            || conversation.messages.contains { $0.author.kind != .person }
        state.update(id) {
            if loses {
                $0.task = $0.task ?? Handoff.firstTask(in: $0)
                if hasContext { $0.handoffFrom = $0.handoffFrom ?? old }
                $0.runtimeSessionID = nil
                $0.transcript = []
            }
            $0.model = model
        }
        let how: String
        if !hasContext {
            how = ""
        } else if loses {
            how = " It starts from a summary of this \(id == Conversation.coordinatorID ? "chat" : "thread")."
        } else {
            how = " It keeps the conversation so far."
        }
        let now = clock()
        state.update(id) {
            $0.messages.append(ChatMessage(at: now, author: .system, kind: .modelSwitch,
                                           text: "Switched from \(old.label) to \(model.label).\(how)"))
        }
        save()
        changed(id)
    }

    /// The handoff wake for a conversation's next turn, when it moved to a
    /// model that lost the old context. Clears the mark, and shows the
    /// summary under the switch note so the person can read what was handed
    /// over.
    private func takeHandoff(_ id: String) -> Wake? {
        guard let conversation = state.conversation(id), let from = conversation.handoffFrom else { return nil }
        let parentTitle = conversation.parentID.flatMap { state.conversation($0)?.title }
        let summary = Handoff.summary(of: conversation, from: from, to: conversation.model, parentTitle: parentTitle)
        state.update(id) { conversation in
            conversation.handoffFrom = nil
            if let index = conversation.messages.lastIndex(where: { $0.kind == .modelSwitch }) {
                conversation.messages[index].detail = summary
            }
        }
        return Wake(kind: .handoff, at: clock(), text: summary)
    }

    // MARK: - Fork and compact

    /// The person's `/fork`: a new thread with this thread's chat, model and
    /// checklist, that carries on from here while the original stays as it
    /// is. Its model is given the history once, before its first wake. A
    /// first message, when given, is sent to the fork at once.
    @discardableResult
    public func fork(_ id: String, message: String? = nil) async throws -> String {
        guard id != Conversation.coordinatorID, let source = state.conversation(id) else {
            throw ToolInputError("Only a thread can be forked.")
        }
        _ = try runtimes.runtime(for: source.model)
        let title = Self.forkTitle(source.title, taken: Set(state.threads.map(\.title)))
        let newID = Identifier.make("t")
        let folder = try await folders.folder(forThread: newID, title: title, settings: state.settings)
        let now = clock()

        var fork = Conversation(id: newID, title: title, model: source.model, createdAt: now, folder: folder)
        // An open question stays with the original: answering it in two
        // places would wake two threads.
        fork.messages = source.messages.filter { !($0.kind == .decision && $0.decision?.chosen == nil) }
        fork.messages.append(ChatMessage(at: now, author: .system, text: "Forked from \(source.title)."))
        fork.checklist = source.checklist
        // The API runtime can take the history as it is; a CLI's session
        // can't be shared, so its model reads the chat instead.
        let copiesTranscript = source.model.runtime == .api && !source.transcript.isEmpty
        if copiesTranscript { fork.transcript = source.transcript }
        fork.carriedContext = Self.forkContext(of: source, folder: folder, includeHistory: !copiesTranscript)
        state.threads.append(fork)
        state.update(Conversation.coordinatorID) {
            $0.messages.append(ChatMessage(at: now, author: .person, kind: .threadStarted, text: title, threadID: newID))
        }
        save()
        changed(Conversation.coordinatorID)
        changed(newID)
        if let message = message?.trimmingCharacters(in: .whitespacesAndNewlines), !message.isEmpty {
            personSays(message, in: newID)
        }
        return newID
    }

    /// "Fix login (fork)", then "Fix login (fork 2)".
    static func forkTitle(_ title: String, taken: Set<String>) -> String {
        var base = title
        if let range = base.range(of: #" \(fork( \d+)?\)$"#, options: .regularExpression) {
            base.removeSubrange(range)
        }
        var candidate = "\(base) (fork)"
        var n = 2
        while taken.contains(candidate) {
            candidate = "\(base) (fork \(n))"
            n += 1
        }
        return candidate
    }

    /// What a fork's first turn is told about where it came from.
    static func forkContext(of source: Conversation, folder: String?, includeHistory: Bool) -> String {
        var lines = ["<fork from=\"\(source.title)\">",
                     "The person forked the thread \"\(source.title)\" into this one. You carry on from where it was; the original thread stays as it is and may keep working on its own."]
        if let folder, folder != source.folder {
            var line = "Your folder, \(folder), is new and does not have the original thread's uncommitted changes."
            if let old = source.folder { line += " The original worked in \(old), which you may read." }
            lines.append(line)
        }
        if includeHistory {
            lines.append("The conversation so far, as the person saw it:")
            lines.append("<history>\n\(history(of: source))\n</history>")
        } else {
            lines.append("You have the conversation so far in your history.")
        }
        lines.append("</fork>")
        return lines.joined(separator: "\n")
    }

    /// The chat as text, newest last, cut from the front to stay short.
    static func history(of conversation: Conversation, limit: Int = 60_000) -> String {
        var entries: [String] = []
        for message in conversation.messages {
            let text = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
            switch message.kind {
            case .text:
                guard !text.isEmpty || !message.attachments.isEmpty else { continue }
                let who: String
                switch message.author.kind {
                case .person: who = "person"
                case .system: who = "openconvoy"
                default: who = "you"
                }
                var entry = "[\(who)] \(text)"
                if !message.attachments.isEmpty { entry += "\n(attached: \(message.attachments.joined(separator: ", ")))" }
                entries.append(entry)
            case .relay:
                let who = message.author.kind == .coordinator ? "coordinator" : "you, to the coordinator"
                entries.append("[\(who)] \(text)")
            case .decision:
                guard let decision = message.decision else { continue }
                var entry = "[you asked] \(decision.question)"
                if let chosen = decision.chosen, decision.options.indices.contains(chosen) {
                    entry += "\n[person chose] \(decision.options[chosen].label)"
                }
                entries.append(entry)
            case .turnLog:
                if !message.steps.isEmpty {
                    entries.append("[you worked] " + message.steps.map { "\($0.name) \($0.summary)" }.joined(separator: "; "))
                }
            case .compacted:
                entries.append("[summary of everything before this point]\n\(text)")
            case .modelSwitch:
                entries.append("[openconvoy] \(text)")
            case .error:
                entries.append("[error] \(text)")
            case .threadStarted:
                continue
            }
        }
        var out = entries.joined(separator: "\n\n")
        if out.count > limit {
            out = "[earlier messages left out]\n\n" + String(out.suffix(limit))
        }
        return out
    }

    /// The person's `/compact`: the model writes a summary of the work so
    /// far in its own session, then its history and session are dropped
    /// and its next turn starts from the summary. Frees the context of a
    /// long thread on any runtime.
    public func compact(_ id: String) throws {
        guard let conversation = state.conversation(id) else { return }
        guard running[id] == nil else {
            throw ToolInputError("Wait for this turn to end, or stop it, before compacting.")
        }
        guard conversation.runtimeSessionID != nil || !conversation.transcript.isEmpty else {
            throw ToolInputError("There is nothing to compact yet.")
        }
        _ = try runtimes.runtime(for: conversation.model)
        compacting[id] = ""
        running[id] = Task { await self.compactTurn(id) }
        changed(id)
    }

    static let compactPrompt = """
        <compact>
        The person asked to compact this conversation. Write a summary that you \
        will continue from in place of the conversation so far: the goal, what \
        the person asked for and decided, what is done, files and branches \
        involved, pull requests, open questions, and the next steps. Be \
        specific and complete but brief. Do not call any tool or change \
        anything: answer with the summary alone, as plain text.
        </compact>
        """

    private func compactTurn(_ id: String) async {
        guard let conversation = state.conversation(id) else {
            compacting[id] = nil
            return finish(id)
        }
        do {
            let runtime = try runtimes.runtime(for: conversation.model)
            var input = Self.compactPrompt
            if let carried = conversation.carriedContext { input = carried + "\n\n" + input }
            let context = TurnContext(
                system: brief(for: conversation),
                history: conversation.transcript,
                input: input,
                tools: [],
                model: conversation.model,
                sessionID: conversation.runtimeSessionID,
                folder: conversation.folder,
                conversationID: id,
                permissionMode: .supervised
            )
            let result = try await runtime.runTurn(
                context,
                tools: { [weak self] name, input in
                    guard let self else { return .error("The project closed.") }
                    return await self.handleTool(name, input, from: id)
                },
                activity: { [weak self] activity in Task { await self?.setActivity(id, activity) } }
            )
            let posted = compacting[id] ?? ""
            let summary = (posted.isEmpty ? result.finalText : posted).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !summary.isEmpty else { throw ToolInputError("The model wrote no summary, so nothing was compacted.") }
            let now = clock()
            state.update(id) {
                $0.transcript = []
                $0.runtimeSessionID = nil
                $0.carriedContext = "<summary>\nThe conversation so far was compacted at the person's request. Your summary of it:\n\n\(summary)\n</summary>"
                $0.usage = $0.usage + result.usage
                $0.messages.append(ChatMessage(at: now, author: .system, kind: .compacted, text: summary))
            }
        } catch is CancellationError {
            note("Stopped compacting.", in: id)
        } catch {
            let now = clock()
            let reason = Self.message(error)
            state.update(id) {
                $0.messages.append(ChatMessage(at: now, author: .system, kind: .error, text: "Could not compact: \(reason)"))
            }
        }
        compacting[id] = nil
        finish(id)
    }

    /// While compacting, the summary is the only thing the model may hand
    /// over: a post_message is kept as the summary, and nothing else runs.
    private func compactingTool(_ name: String, _ input: JSONValue, from id: String) -> ToolOutput {
        let bare = name.components(separatedBy: "__").last ?? name
        if bare == "post_message", let text = input["text"]?.string {
            compacting[id] = text
            return ToolOutput("Kept as the summary. End your turn now.")
        }
        return .error("Not now: answer with the summary alone, as plain text.")
    }

    // MARK: - Turns

    func deliver(_ wake: Wake, to id: String) {
        pending[id, default: []].append(wake)
        startIfPossible(id)
        // Saved even when the turn can't start yet (a turn is running, or
        // too many threads are), so a quit doesn't lose the wake.
        if pending[id]?.isEmpty == false { save() }
    }

    private var runningThreads: Int {
        running.keys.filter { $0 != Conversation.coordinatorID }.count
    }

    func startIfPossible(_ id: String) {
        guard running[id] == nil, !rewinding.contains(id), !state.isArchived, let wakes = pending[id], !wakes.isEmpty else { return }
        // A new worktree's setup commands finish before its first turn.
        if actionRunner.isSettingUp(id) { return }
        if id != Conversation.coordinatorID && runningThreads >= max(1, state.settings.maxRunningThreads) { return }
        pending[id] = nil
        replied.remove(id)
        failedWakes[id] = nil
        runningWakes[id] = wakes
        turnSteps[id] = StepLog()
        turnStarts[id] = (clock(), state.conversation(id)?.messages.count ?? 0)
        running[id] = Task { await self.turn(id, wakes) }
        save()
        changed(id)
    }

    private func turn(_ id: String, _ wakes: [Wake]) async {
        await checkpoint(id, wakes)
        var wakes = wakes
        if let handoff = takeHandoff(id) {
            wakes.insert(handoff, at: 0)
            // handoffFrom is cleared now, so a rerun after a quit needs the
            // summary from here.
            runningWakes[id] = wakes
        }
        guard let conversation = state.conversation(id) else { return finish(id) }
        let model = conversation.model
        // Threads change files; the folder before and after the turn is
        // what its diff shows.
        let watched = conversation.isCoordinator ? nil : conversation.folder
        let before: FolderSnapshot? = if let watched { await diffs.snapshot(folder: watched) } else { nil }
        do {
            // A repository added from the picker that isn't cloned yet:
            // clone it before anything runs in it.
            if let folder = conversation.folder, let fullName = GitHubRepositories.fullName(ofFolder: folder),
               !FileManager.default.fileExists(atPath: folder) {
                try await GitHubRepositories.clone(fullName)
            }
            let runtime = try runtimes.runtime(for: conversation.model)
            var input = Wake.render(wakes)
            if let carried = conversation.carriedContext { input = carried + "\n\n" + input }
            let context = TurnContext(
                system: brief(for: conversation),
                history: conversation.transcript,
                input: input,
                tools: tools(for: conversation, runtime: runtime),
                model: conversation.model,
                sessionID: conversation.runtimeSessionID,
                folder: conversation.folder,
                conversationID: id,
                permissionMode: state.permissionMode(for: id),
                isDelegate: conversation.isDelegate,
                planning: conversation.planning && !conversation.isCoordinator
            )
            let result = try await runtime.runTurn(
                context,
                tools: { [weak self] name, input in
                    guard let self else { return .error("The project closed.") }
                    return await self.handleTool(name, input, from: id)
                },
                activity: { [weak self, steps = turnSteps[id]] activity in
                    // Kept at once, so no step is lost if the turn ends
                    // before the actor catches up.
                    if case let .tool(name, summary) = activity, !Self.isProjectTool(name) {
                        steps?.append(TurnStep(name: name, summary: summary))
                    }
                    Task { await self?.setActivity(id, activity) }
                }
            )
            let spec = conversation.model.spec
            state.update(id) {
                // If the person moved the conversation to a model that can't
                // use this turn's context while it ran, the handoff covers it.
                if !Handoff.losesContext(from: model, to: $0.model) {
                    $0.transcript += result.newMessages
                    $0.runtimeSessionID = result.sessionID ?? $0.runtimeSessionID
                }
                if $0.usageByModel.isEmpty && $0.usage.total > 0 {
                    // Usage from before it was split by model.
                    $0.usageByModel[$0.model.spec] = $0.usage
                }
                $0.usage = $0.usage + result.usage
                $0.usageByModel[spec] = ($0.usageByModel[spec] ?? Usage()) + result.usage
                $0.carriedContext = nil
                $0.failed = false
            }
            if result.usage.total > 0 || !result.limits.isEmpty {
                ledger?.append(UsageEntry(at: clock(), project: state.id, conversation: id, model: conversation.model,
                                          usage: result.usage, limits: result.limits.isEmpty ? nil : result.limits))
            }
            // A model that answered in plain text instead of calling
            // post_message still reaches the person.
            let text = result.finalText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !replied.contains(id), !text.isEmpty {
                post(text, update: id == Conversation.coordinatorID ? nil : .result, from: id)
            }
        } catch is CancellationError {
            note("Stopped.", in: id)
        } catch {
            fail(id, String(describing: error), wakes: wakes)
        }
        if let watched, let before, !before.isEmpty {
            let changed = before.changes(to: await diffs.snapshot(folder: watched))
            if !changed.isEmpty {
                turnChanges[id] = TurnChanges(repositories: changed, stat: await diffs.stat(of: changed, folder: watched))
            }
        }
        finish(id)
    }

    private func finish(_ id: String) {
        expireApprovals(in: id)
        logTurn(id)
        running[id] = nil
        runningWakes[id] = nil
        currentActivity[id] = nil
        emit(.activity(id, nil))
        save()
        changed(id)
        startIfPossible(id)
        for other in pending.keys where other != id { startIfPossible(other) }
        if running.isEmpty && pending.values.allSatisfy(\.isEmpty) {
            let waiters = idleWaiters
            idleWaiters = []
            waiters.forEach { $0.resume() }
        }
    }

    private func setActivity(_ id: String, _ activity: RuntimeActivity) {
        guard running[id] != nil else { return }
        currentActivity[id] = activity
        emit(.activity(id, activity))
    }

    /// OpenConvoy's own tools (post_message, checklist, …) show as what they
    /// do in the chat, so the turn log leaves them out. CLIs name them
    /// mcp__openconvoy__post_message.
    private static let projectToolNames: Set<String> = Set(
        (ProjectTools.specs(for: .coordinator) + ProjectTools.specs(for: .thread)).map(\.name)
    )

    static func isProjectTool(_ name: String) -> Bool {
        let bare = name.components(separatedBy: "__").last ?? name
        return projectToolNames.contains(bare) || projectToolNames.contains(name)
    }

    /// Adds the finished turn's log above what the turn posted.
    private func logTurn(_ id: String) {
        let steps = turnSteps.removeValue(forKey: id)?.steps ?? []
        let changes = turnChanges.removeValue(forKey: id)
        guard let start = turnStarts.removeValue(forKey: id), !steps.isEmpty || changes != nil else { return }
        let duration = clock().timeIntervalSince(start.at)
        let log = ChatMessage(at: start.at, author: .system, kind: .turnLog,
                              text: TurnStep.summary(steps), steps: steps, duration: duration, changes: changes)
        state.update(id) {
            $0.messages.insert(log, at: min(start.index, $0.messages.count))
        }
    }

    private func brief(for conversation: Conversation) -> String {
        let context = Briefs.Context(
            settings: state.settings,
            memoryIndex: memory.indexText,
            threads: state.threads.filter { $0.resolvedAt == nil }.map {
                ($0.id, $0.title + ($0.parentID.map { " (delegate of \($0))" } ?? ""), threadState($0.id) ?? .idle, $0.model)
            },
            now: clock(),
            schedules: state.schedules,
            calendar: scheduleCalendar
        )
        if conversation.isCoordinator { return Briefs.coordinator(context) + Briefs.issues(issues.connected()) }
        let parent = conversation.parentID.map { state.conversation($0)?.title ?? $0 }
        return Briefs.thread(context, title: conversation.title, folder: conversation.folder, model: conversation.model,
                             permissionMode: state.permissionMode(for: conversation.id),
                             planning: conversation.planning, parent: parent)
            + Briefs.issue(conversation.issue)
    }

    private func tools(for conversation: Conversation, runtime: AgentRuntime) -> [ToolSpec] {
        var specs = ProjectTools.specs(for: conversation.isCoordinator ? .coordinator : conversation.isDelegate ? .delegate : .thread)
        if runtime.needsWorkspaceTools, let workspace = workspace(for: conversation) {
            // The coordinator may look, to answer quick questions, but not
            // change anything: changes belong to threads. Without a folder,
            // only the attachments can be read.
            let readOnly: Set<String> = ["read_file", "list_files"]
            let writable = conversation.folder != nil && !conversation.isCoordinator && !conversation.planning
            specs += workspace.specs().filter { writable || readOnly.contains($0.name) || (conversation.folder != nil && $0.name == "search") }
        }
        if conversation.planning {
            // Nothing to push or merge until the plan is approved.
            specs.removeAll { ["open_pull_request", "merge_pull_request"].contains($0.name) }
        }
        return specs
    }

    // MARK: - Tools

    /// File tools for a conversation: its folder, plus the attachments to
    /// read. With no folder, the attachments folder alone.
    private func workspace(for conversation: Conversation) -> WorkspaceTools? {
        let readable = attachmentsFolder.map { [$0] } ?? []
        guard let root = conversation.folder ?? attachmentsFolder else { return nil }
        // Commands are offered in every mode; the mode decides whether one
        // waits for the person's OK.
        return WorkspaceTools(root: root, allowCommands: true, readable: readable)
    }

    func handleTool(_ name: String, _ input: JSONValue, from id: String) async -> ToolOutput {
        guard let conversation = state.conversation(id) else { return .error("This conversation is gone.") }
        if compacting[id] != nil { return compactingTool(name, input, from: id) }
        if WorkspaceTools.names.contains(name) {
            guard let workspace = workspace(for: conversation) else { return .error("You have no folder.") }
            if conversation.folder == nil && !["read_file", "list_files"].contains(name) {
                return .error("You have no folder; you can only read attachments.")
            }
            if conversation.isCoordinator && !["read_file", "list_files", "search"].contains(name) {
                return .error("The coordinator can't change files. Start a thread for that.")
            }
            if conversation.planning && !Self.readOnlyWorkspaceTools.contains(name) {
                return .error(Self.planModeRefusal)
            }
            if await approve(name, input, in: id) == .deny {
                return .error("The person denied this \(ToolKind(tool: name) == .command ? "command" : "change"). Don't retry it as it is: find another way, or ask them.")
            }
            return await workspace.execute(name, input)
        }

        if name == MCPServer.permissionTool {
            // Claude Code asking whether one of its own tools may run.
            let tool = input["tool_name"]?.string ?? "tool"
            let toolInput = input["input"] ?? [:]
            if await approve(tool, toolInput, in: id) == .deny {
                return ToolOutput(JSONValue.object([
                    "behavior": "deny",
                    "message": "The person denied this in OpenConvoy. Don't retry it as it is: find another way, or ask them.",
                ]).jsonText)
            }
            return ToolOutput(JSONValue.object(["behavior": "allow", "updatedInput": toolInput]).jsonText)
        }

        do {
            switch name {
            case "post_message":
                let text: String = try input.required("text")
                post(text, update: input["update_type"]?.string.flatMap(UpdateType.init(rawValue:)), from: id)
                return ToolOutput("Posted.")

            case "request_decision":
                return try requestDecision(input, from: id)

            case "no_reply_needed":
                replied.insert(id)
                return ToolOutput("OK.")

            case "memory_list":
                let files = memory.list()
                return ToolOutput(files.isEmpty ? "No memory files yet." : files.joined(separator: "\n"))

            case "memory_read":
                let path: String = try input.required("path")
                let text = try memory.read(path)
                return ToolOutput(text + "\n\n[version \(MemoryStore.version(of: text)): pass it to memory_write as if_version]")

            case "memory_write":
                let path: String = try input.required("path")
                try memory.write(path, try input.required("content"), ifVersion: input["if_version"]?.string)
                await memory.recordHistory("\(conversation.isCoordinator ? "Coordinator" : conversation.title) wrote \(path)")
                return ToolOutput("Saved.")

            case "list_threads":
                guard !state.threads.isEmpty else { return ToolOutput("No threads yet.") }
                return ToolOutput(state.threads.map { thread in
                    let prs = thread.pullRequests.map { " · PR \($0.reference) \($0.state.title.lowercased())" }.joined()
                    let issue = thread.issue.map { " · issue \($0.key)" } ?? ""
                    let delegate = thread.parentID.map { " · delegate of \($0)" } ?? ""
                    return "\(thread.id) \"\(thread.title)\": \((threadState(thread.id) ?? .idle).title), \(thread.model.spec)\(delegate)\(prs)\(issue)"
                }.joined(separator: "\n"))

            case "read_thread":
                return try readThread(input)

            case "read_issue":
                let issue = try await issues.issue(try input.required("issue"))
                return ToolOutput(issue.brief)

            case "list_issues" where conversation.isCoordinator:
                return try await listIssues(input)

            case "start_thread" where conversation.isCoordinator:
                return try await startThread(input)

            case "message_thread" where conversation.isCoordinator:
                return try messageThread(input)

            case "message_thread" where !conversation.isDelegate:
                return try messageDelegate(input, from: conversation)

            case "delegate" where !conversation.isCoordinator && !conversation.isDelegate:
                return try delegate(input, from: conversation)

            case "list_projects" where conversation.isCoordinator:
                return try await listProjects()

            case "message_project" where conversation.isCoordinator:
                return try await messageProject(input)

            case "update_checklist" where !conversation.isCoordinator:
                let text: String = try input.required("text")
                state.update(id) { $0.checklist = text }
                changed(id)
                return ToolOutput("Checklist updated.")

            case "rename_thread" where !conversation.isCoordinator:
                let title: String = try input.required("title")
                state.update(id) { $0.title = title }
                changed(id)
                return ToolOutput("Renamed.")

            case "resolve_thread" where !conversation.isCoordinator:
                let resolved = input["resolved"]?.bool ?? true
                let now = clock()
                state.update(id) { $0.resolvedAt = resolved ? now : nil }
                changed(id)
                return ToolOutput(resolved ? "Resolved." : "Reopened.")

            case "submit_plan" where !conversation.isCoordinator:
                return try submitPlan(input, in: conversation)

            case "open_pull_request" where conversation.planning, "merge_pull_request" where conversation.planning:
                return .error(Self.planModeRefusal)

            case "open_pull_request" where !conversation.isCoordinator && !conversation.isDelegate:
                return try await openPullRequest(input, in: conversation)

            case "pull_request_status" where !conversation.isCoordinator:
                await refreshPullRequests(in: id)
                let all = state.conversation(id)?.pullRequests ?? []
                return ToolOutput(all.isEmpty ? "You haven't opened a pull request." : all.map(\.summary).joined(separator: "\n"))

            case "merge_pull_request" where !conversation.isCoordinator && !conversation.isDelegate:
                return try askToMerge(input, in: conversation)

            case "message_coordinator" where !conversation.isCoordinator:
                let text: String = try input.required("text")
                let author = Author(kind: .thread, threadID: id, model: conversation.model)
                let now = clock()
                // A delegate's coordinator is the thread that delegated to it.
                let target = reportTarget(for: conversation)
                state.update(target) {
                    $0.messages.append(ChatMessage(at: now, author: author, kind: .relay, text: text, threadID: id))
                }
                changed(target)
                deliver(Wake(kind: .relay, at: now, text: text, from: author, fromTitle: conversation.title), to: target)
                return ToolOutput(target == Conversation.coordinatorID ? "Sent to the coordinator." : "Sent to the thread that delegated to you.")

            default:
                if conversation.isCoordinator, let output = try scheduleTool(name, input) { return output }
                return .error("\(name) is not one of your tools.")
            }
        } catch let error as ToolInputError {
            return .error(error.message)
        } catch {
            return .error(String(describing: error))
        }
    }

    static let planModeRefusal = "Plan mode is on: you can read and search, but not change anything yet. Call submit_plan with your plan and wait for the person to approve it."

    // MARK: - Permissions

    /// Changes one conversation's permission mode; nil follows the project.
    /// A waiting tool the new mode allows goes ahead.
    public func setPermissionMode(_ mode: PermissionMode?, for id: String) {
        state.update(id) { $0.permissionMode = mode }
        allowWaitingApprovals()
        save()
        changed(id)
    }

    /// Whether a tool may run: at once if the conversation's mode allows it,
    /// otherwise once the person answers its approval card.
    private func approve(_ tool: String, _ input: JSONValue, in id: String) async -> ToolApproval.Answer {
        let approval = ToolApproval.make(tool: tool, input: input)
        let mode = state.permissionMode(for: id)
        if mode.allows(approval.kind) { return .allow }
        let now = clock()
        // No update type: the card keeps the thread waiting only while it
        // is open, and an expired one leaves the thread as it was.
        let message = ChatMessage(at: now, author: author(for: id), kind: .decision, text: approval.question,
                                  decision: approval.decision(mode: mode))
        state.update(id) { $0.messages.append(message) }
        save()
        changed(id)
        return await withCheckedContinuation { continuation in
            approvals[message.id] = (id, continuation)
        }
    }

    /// The person answered an approval card: the waiting tool hears back
    /// within the same turn, so no wake is sent.
    private func answerApproval(_ messageID: String, in id: String, decision: Decision) {
        var decision = decision
        let waiting = approvals.removeValue(forKey: messageID)
        if waiting == nil { decision.approval?.expired = true }
        let answer = ToolApproval.Answer(rawValue: decision.chosen ?? 2) ?? .deny
        state.update(id) { conversation in
            if let index = conversation.messages.firstIndex(where: { $0.id == messageID }) {
                conversation.messages[index].decision = decision
            }
        }
        if answer == .allowAlways, waiting != nil, let kind = decision.approval?.kind {
            let mode = max(state.permissionMode(for: id), PermissionMode.allowing(kind))
            state.update(id) { $0.permissionMode = mode }
            allowWaitingApprovals()
        }
        save()
        changed(id)
        waiting?.answer.resume(returning: answer)
    }

    /// Lets go every waiting tool that its conversation's mode now allows.
    private func allowWaitingApprovals() {
        for (messageID, waiting) in approvals {
            guard let message = state.conversation(waiting.conversation)?.messages.first(where: { $0.id == messageID }),
                  var decision = message.decision, let approval = decision.approval, decision.chosen == nil,
                  state.permissionMode(for: waiting.conversation).allows(approval.kind) else { continue }
            decision.chosen = ToolApproval.Answer.allow.rawValue
            answerApproval(messageID, in: waiting.conversation, decision: decision)
        }
    }

    /// The turn ended or was stopped: tools still waiting are denied, and
    /// their cards say the answer came too late.
    private func expireApprovals(in id: String) {
        let waiting = approvals.filter { $0.value.conversation == id }
        for (messageID, _) in waiting { approvals[messageID] = nil }
        state = Self.expiringApprovals(state, keep: Set(approvals.keys))
        for (_, item) in waiting { item.answer.resume(returning: .deny) }
    }

    /// `state` with every unanswered approval card not in `keep` marked
    /// expired, so nothing shows as waiting on the person for it.
    static func expiringApprovals(_ state: ProjectState, keep: Set<String>) -> ProjectState {
        var state = state
        for id in [Conversation.coordinatorID] + state.threads.map(\.id) {
            state.update(id) { conversation in
                for index in conversation.messages.indices {
                    let message = conversation.messages[index]
                    guard message.decision?.approval != nil, message.decision?.chosen == nil,
                          !keep.contains(message.id) else { continue }
                    conversation.messages[index].decision?.approval?.expired = true
                    conversation.messages[index].decision?.chosen = ToolApproval.Answer.deny.rawValue
                }
            }
        }
        return state
    }

    private func author(for id: String) -> Author {
        let model = state.conversation(id)?.model
        return id == Conversation.coordinatorID
            ? Author(kind: .coordinator, model: model)
            : Author(kind: .thread, threadID: id, model: model)
    }

    private func post(_ text: String, update: UpdateType?, from id: String) {
        let now = clock()
        let author = author(for: id)
        state.update(id) {
            $0.messages.append(ChatMessage(at: now, author: author, text: text, update: update))
        }
        replied.insert(id)
        changed(id)

        // A thread's results, hand-offs and blockers reach the coordinator, as
        // in Claude projects; a delegate's reach the thread that delegated to
        // it, where the person sees them too. Progress notes stay in the
        // thread.
        if id != Conversation.coordinatorID, let update, update != .progress,
           let thread = state.conversation(id) {
            let target = reportTarget(for: thread)
            if target != Conversation.coordinatorID {
                // No update type on the copy: the delegate's status isn't
                // its parent's.
                state.update(target) {
                    $0.messages.append(ChatMessage(at: now, author: author, kind: .relay, text: text, threadID: id))
                }
                changed(target)
            }
            deliver(Wake(
                kind: .relay,
                at: now,
                text: "[\(update.rawValue)] \(text)",
                from: author,
                fromTitle: thread.title
            ), to: target)
        }
    }

    /// Where a thread reports: the coordinator, or for a delegate the thread
    /// that delegated to it, while that thread still exists.
    private func reportTarget(for thread: Conversation) -> String {
        guard let parent = thread.parentID, state.conversation(parent) != nil else { return Conversation.coordinatorID }
        return parent
    }

    private func requestDecision(_ input: JSONValue, from id: String) throws -> ToolOutput {
        let question: String = try input.required("question")
        let options: [Decision.Option] = (input["options"]?.array ?? []).compactMap {
            guard let label = $0["label"]?.string else { return nil }
            return Decision.Option(label: label, consequence: $0["consequence"]?.string ?? "")
        }
        guard (2...4).contains(options.count) else { throw ToolInputError("Give 2 to 4 options.") }
        let recommended = min(max(0, input["recommended"]?.int ?? 0), options.count - 1)
        let decision = Decision(question: question, options: options, recommended: recommended, reason: input["reason"]?.string)
        let now = clock()
        let author = author(for: id)
        state.update(id) {
            $0.messages.append(ChatMessage(at: now, author: author, kind: .decision, text: question, update: .needsYou, decision: decision))
        }
        replied.insert(id)
        changed(id)
        return ToolOutput("The card is posted. The answer arrives as a new turn; keep working on the recommended option meanwhile unless it can't be undone.")
    }

    private func readThread(_ input: JSONValue) throws -> ToolOutput {
        let threadID: String = try input.required("thread_id")
        guard let thread = state.threads.first(where: { $0.id == threadID }) else {
            throw ToolInputError("No thread \(threadID).")
        }
        let limit = max(1, input["limit"]?.int ?? 20)
        let lines = thread.messages.suffix(limit).map { message -> String in
            let who: String
            switch message.author.kind {
            case .person: who = "person"
            case .coordinator: who = "coordinator"
            case .thread: who = "thread"
            case .system: who = "openconvoy"
            }
            let kind = message.update.map { " [\($0.rawValue)]" } ?? ""
            return "\(who)\(kind): \(message.text)"
        }
        var out = "\"\(thread.title)\" (\((threadState(threadID) ?? .idle).title), \(thread.model.spec))\n"
        if let checklist = thread.checklist { out += "Checklist:\n\(checklist)\n" }
        out += lines.isEmpty ? "No messages yet." : lines.joined(separator: "\n\n")
        return ToolOutput(out)
    }

    private func startThread(_ input: JSONValue) async throws -> ToolOutput {
        let title: String = try input.required("title")
        var task: String = try input.required("task")
        var issue: Issue?
        if let reference = input["issue"]?.string, !reference.isEmpty {
            // Fetched before the thread exists, so a bad key fails here where
            // the coordinator can fix it.
            let found = try await issues.issue(reference)
            issue = found
            task += "\n\n# The issue\n" + found.brief
        }
        var model = state.settings.threadModel
        if let spec = input["model"]?.string, !spec.isEmpty {
            model = try parseModel(spec)
        }
        // Fail here, where the coordinator can pick another model, rather
        // than in the thread's first turn.
        _ = try runtimes.runtime(for: model)

        let id = Identifier.make("t")
        let folder = try await folders.folder(forThread: id, title: title, settings: state.settings)
        let now = clock()
        let planning = input["plan_first"]?.bool ?? state.settings.planFirst
        state.threads.append(Conversation(id: id, title: title, model: model, createdAt: now, folder: folder, task: task,
                                          planning: planning, issue: issue?.link))
        setUpWorktree(id)

        let coordinatorAuthor = author(for: Conversation.coordinatorID)
        state.update(Conversation.coordinatorID) {
            $0.messages.append(ChatMessage(at: now, author: coordinatorAuthor, kind: .threadStarted, text: title, threadID: id))
        }
        changed(Conversation.coordinatorID)
        changed(id)

        let lastPerson = state.coordinator.messages.last { $0.author.kind == .person }?.text
        deliver(Wake(kind: .spawn, at: now, text: task, from: coordinatorAuthor, cited: lastPerson.map { [$0] } ?? []), to: id)
        return ToolOutput("Started thread \(id) \"\(title)\" on \(model.spec)" + (issue.map { " for \($0.key)" } ?? "")
            + (planning ? ", in plan mode: it posts a plan for the person to approve before changing anything" : "") + ".")
    }

    // MARK: - Issues

    private func listIssues(_ input: JSONValue) async throws -> ToolOutput {
        let source = input["tracker"]?.string.flatMap { IssueSource(rawValue: $0.lowercased()) }
        let found = try await issues.list(source, query: input["query"]?.string, limit: input["limit"]?.int ?? 20)
        guard !found.isEmpty else { return ToolOutput("No open issues found.") }
        // Say which already have a thread, so the coordinator doesn't start a second.
        let owners = Dictionary(state.threads.compactMap { thread in thread.issue.map { ($0.key, thread.id) } },
                                uniquingKeysWith: { first, _ in first })
        return ToolOutput(found.map { issue in
            "[\(issue.source.displayName)] \(issue.line)" + (owners[issue.key].map { " · thread \($0)" } ?? "")
        }.joined(separator: "\n"))
    }

    /// A thread's first message when the person starts it from an issue.
    static func task(from issue: Issue) -> String {
        "Work on this \(issue.source.displayName) issue.\n\n" + issue.brief
    }

    private func openPullRequest(_ input: JSONValue, in conversation: Conversation) async throws -> ToolOutput {
        guard let root = conversation.folder else { throw ToolInputError("You have no folder, so there is no branch to open a pull request from.") }
        let title: String = try input.required("title")
        let body = input["body"]?.string ?? ""
        let folder = try Self.checkout(in: root, repository: input["repository"]?.string)
        let opened = try await pullRequests.open(
            folder: folder, title: title, body: body,
            base: input["base"]?.string, draft: input["draft"]?.bool ?? false)
        var watched = opened
        if !conversation.pullRequests.contains(where: { $0.url == opened.url }) {
            // New: everything after this is news for PR Watch.
            watched.watch = watched.watch ?? PullRequest.WatchMark()
        }
        record(watched, in: conversation.id)
        save()
        return ToolOutput("Pushed \(opened.branch) and opened \(opened.summary). It shows on your thread; link it in your reply.")
    }

    /// The git checkout to push: the thread's folder, or the named repository
    /// inside it when the project has several.
    static func checkout(in root: String, repository: String?) throws -> String {
        let files = FileManager.default
        if let repository, !repository.isEmpty {
            let name = (repository as NSString).lastPathComponent
            let path = (root as NSString).appendingPathComponent(name)
            guard files.fileExists(atPath: path + "/.git") else { throw ToolInputError("\(name) is not a repository in your folder.") }
            return path
        }
        if files.fileExists(atPath: root + "/.git") { return root }
        let repositories = ((try? files.contentsOfDirectory(atPath: root)) ?? [])
            .filter { files.fileExists(atPath: (root as NSString).appendingPathComponent($0) + "/.git") }
            .sorted()
        if repositories.count == 1 { return (root as NSString).appendingPathComponent(repositories[0]) }
        guard !repositories.isEmpty else { throw ToolInputError("Your folder isn't a git repository.") }
        throw ToolInputError("Your folder holds several repositories (\(repositories.joined(separator: ", "))). Name one in repository.")
    }

    /// Puts a merge card in front of the person. Only their pick merges.
    private func askToMerge(_ input: JSONValue, in conversation: Conversation) throws -> ToolOutput {
        let open = conversation.pullRequests.filter(\.isOpen)
        let pullRequest: PullRequest
        if let number = input["number"]?.int {
            guard let match = conversation.pullRequests.first(where: { $0.number == number }) else {
                throw ToolInputError("#\(number) isn't one of your pull requests.")
            }
            guard match.isOpen else { throw ToolInputError("#\(number) is already \(match.state.title.lowercased()).") }
            pullRequest = match
        } else if open.count == 1 {
            pullRequest = open[0]
        } else {
            throw ToolInputError(open.isEmpty ? "You have no open pull request." : "Name the pull request to merge in number.")
        }
        let method = input["method"]?.string.flatMap(MergeMethod.init(rawValue:)) ?? .squash
        let verb = method == .merge ? "Merges" : method == .rebase ? "Rebases and merges" : "Squash-merges"
        let decision = Decision(
            question: "Merge \(pullRequest.host.requestNoun) \(pullRequest.reference) into \(pullRequest.base)?",
            options: [
                .init(label: "Merge", consequence: "\(verb) \"\(pullRequest.title)\" into \(pullRequest.base) on \(pullRequest.host.displayName) now."),
                .init(label: "Not yet", consequence: "Leaves the \(pullRequest.host.requestNoun) open, and the thread hears you want to wait."),
            ],
            recommended: 0,
            reason: input["reason"]?.string ?? "\(pullRequest.checks.title).",
            merge: MergeAsk(url: pullRequest.url, method: method)
        )
        let now = clock()
        let author = author(for: conversation.id)
        state.update(conversation.id) {
            $0.messages.append(ChatMessage(at: now, author: author, kind: .decision, text: decision.question, update: .ready, decision: decision))
        }
        replied.insert(conversation.id)
        changed(conversation.id)
        return ToolOutput("The merge card is posted. OpenConvoy merges only if the person picks Merge, and the answer arrives as a new turn.")
    }

    private func messageThread(_ input: JSONValue) throws -> ToolOutput {
        let threadID: String = try input.required("thread_id")
        let text: String = try input.required("text")
        guard state.threads.contains(where: { $0.id == threadID }) else { throw ToolInputError("No thread \(threadID).") }
        var switched = ""
        if let spec = input["model"]?.string, !spec.isEmpty {
            let model = try parseModel(spec)
            setModel(model, for: threadID)
            switched = " Moved it to \(model.spec) first."
        }
        let now = clock()
        let author = author(for: Conversation.coordinatorID)
        state.update(threadID) {
            $0.messages.append(ChatMessage(at: now, author: author, kind: .relay, text: text))
            $0.resolvedAt = nil
        }
        changed(threadID)
        deliver(Wake(kind: .relay, at: now, text: text, from: author), to: threadID)
        return ToolOutput("Sent.\(switched)")
    }

    /// A model spec from a tool call, checked that it can run here, so the
    /// caller hears now rather than in the next thread's first turn.
    private func parseModel(_ spec: String) throws -> ModelChoice {
        guard let model = ModelChoice(spec: spec) else {
            throw ToolInputError("\(spec) is not a model spec. Use runtime:model or provider:model, such as codex:gpt-6.2-sol.")
        }
        _ = try runtimes.runtime(for: model)
        return model
    }

    // MARK: - Delegates

    /// A thread hands a sub-task to another model. The delegate is a thread
    /// of its own, so the person can watch and steer it, but it works in the
    /// delegating thread's folder and reports to that thread, not the
    /// coordinator. Its result arrives there as a new turn.
    private func delegate(_ input: JSONValue, from parent: Conversation) throws -> ToolOutput {
        let task: String = try input.required("task")
        let spec = input["model"]?.string ?? ""
        let model = spec.isEmpty ? state.settings.threadModel : try parseModel(spec)
        if spec.isEmpty { _ = try runtimes.runtime(for: model) }
        let given = input["title"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let title = given.isEmpty ? Self.title(for: task) : given
        let busy = state.threads.filter { $0.parentID == parent.id && threadState($0.id) == .working }.count
        guard busy < Self.maxDelegatesAtOnce else {
            throw ToolInputError("You already have \(busy) delegates working. Wait for one to report back.")
        }

        let id = Identifier.make("t")
        let now = clock()
        state.threads.append(Conversation(id: id, title: title, model: model, createdAt: now,
                                          folder: parent.folder, permissionMode: parent.permissionMode,
                                          task: task, parentID: parent.id))
        let author = author(for: parent.id)
        state.update(parent.id) {
            $0.messages.append(ChatMessage(at: now, author: author, kind: .threadStarted, text: title, threadID: id))
        }
        changed(parent.id)
        changed(id)
        deliver(Wake(kind: .spawn, at: now, text: task, from: author, fromTitle: parent.title), to: id)
        return ToolOutput("Started delegate \(id) \"\(title)\" on \(model.spec), working in your folder. Its result arrives as a relay in a later turn. Carry on with other work, avoiding the files it is changing, or end your turn to wait. Follow up with message_thread.")
    }

    static let maxDelegatesAtOnce = 3

    /// A thread follows up with one of its own delegates.
    private func messageDelegate(_ input: JSONValue, from parent: Conversation) throws -> ToolOutput {
        let threadID: String = try input.required("thread_id")
        let text: String = try input.required("text")
        guard let child = state.threads.first(where: { $0.id == threadID }), child.parentID == parent.id else {
            throw ToolInputError("\(threadID) is not one of your delegates. Message the coordinator with message_coordinator instead.")
        }
        let now = clock()
        let author = author(for: parent.id)
        state.update(threadID) {
            $0.messages.append(ChatMessage(at: now, author: author, kind: .relay, text: text))
            $0.resolvedAt = nil
        }
        changed(threadID)
        deliver(Wake(kind: .relay, at: now, text: text, from: author, fromTitle: parent.title), to: threadID)
        return ToolOutput("Sent to \(child.title).")
    }

    // MARK: - Notes and failures

    func note(_ text: String, in id: String) {
        let now = clock()
        state.update(id) { $0.messages.append(ChatMessage(at: now, author: .system, text: text)) }
        changed(id)
    }

    private func fail(_ id: String, _ reason: String, wakes: [Wake] = []) {
        let now = clock()
        state.update(id) {
            $0.messages.append(ChatMessage(at: now, author: .system, kind: .error, text: reason))
            $0.failed = true
        }
        if !wakes.isEmpty { failedWakes[id] = wakes }
        changed(id)
        let limitReset = UsageLimit.reset(in: reason, now: now)
        if let limitReset, let model = state.conversation(id)?.model {
            ledger?.append(UsageEntry(at: now, project: state.id, conversation: id, model: model, limitedUntil: limitReset))
        }
        if state.settings.continueAfterLimits, let reset = limitReset {
            scheduleResume(id, at: reset, wakes: wakes)
            let formatter = DateFormatter()
            formatter.timeStyle = .short
            formatter.dateStyle = Calendar.current.isDate(reset, inSameDayAs: now) ? .none : .short
            note("A usage limit stopped this turn. OpenConvoy continues it at \(formatter.string(from: reset)).", in: id)
            // The coordinator needn't step in: the thread picks up by itself.
            return
        }
        if id != Conversation.coordinatorID, let thread = state.conversation(id) {
            deliver(Wake(
                kind: .relay,
                at: now,
                text: "[failed] The thread's turn failed: \(reason)",
                from: Author(kind: .thread, threadID: id, model: thread.model),
                fromTitle: thread.title
            ), to: reportTarget(for: thread))
        }
    }

    func changed(_ id: String) { emit(.changed(id)) }

    func save() {
        guard let store else { return }
        var saved = state
        saved.wakes = savedWakes()
        do {
            try store.save(saved)
            if saveError != nil {
                saveError = nil
                changed(Conversation.coordinatorID)
            }
        } catch {
            let reason = String(describing: error)
            if reason != saveError {
                saveError = reason
                changed(Conversation.coordinatorID)
            }
        }
    }

    /// Every turn not yet finished, as `project.json` keeps it.
    func savedWakes() -> WakeQueue {
        let nonEmpty = { (wakes: [String: [Wake]]) in wakes.filter { !$0.value.isEmpty } }
        // Cut-off turns not yet continued are still owed.
        var running = interrupted
        running.merge(runningWakes) { _, current in current }
        var resuming: [String: WakeQueue.Resume] = [:]
        for (id, at) in resumesAt {
            if let wakes = resumeWakes[id] { resuming[id] = WakeQueue.Resume(at: at, wakes: wakes) }
        }
        return WakeQueue(waiting: nonEmpty(pending), running: nonEmpty(running),
                         failed: nonEmpty(failedWakes), resuming: resuming)
    }

    // MARK: - After a relaunch

    /// Picks up the turns that hadn't finished when the project was last
    /// closed. A turn that was running goes again, first, with a notice
    /// that it may have been partly done; messages that were waiting follow
    /// as usual; a turn waiting on a usage limit is scheduled again. A
    /// failed turn keeps its Retry. The app calls this once it opens a
    /// project.
    public func continueSavedTurns() {
        let now = clock()
        for (id, wakes) in interrupted {
            let notice = Wake(kind: .resume, at: now, text: "OpenConvoy closed while your last turn was running, so it stopped part way. It may have done some of the work already: check what is done (files, commits, messages you posted) before doing it again, then carry on.")
            pending[id, default: []].insert(contentsOf: wakes + [notice], at: 0)
            note("OpenConvoy closed during this turn. Continuing.", in: id)
        }
        interrupted = [:]
        for (id, at) in resumesAt where resumes[id] == nil {
            if let wakes = resumeWakes[id] { scheduleResume(id, at: at, wakes: wakes) }
        }
        save()
        for id in Array(pending.keys) { startIfPossible(id) }
    }
}

/// A turn's tool calls, written from the runtime's callback.
final class StepLog: @unchecked Sendable {
    private let lock = NSLock()
    private var _steps: [TurnStep] = []

    var steps: [TurnStep] { lock.withLock { _steps } }

    func append(_ step: TurnStep) { lock.withLock { _steps.append(step) } }
}
