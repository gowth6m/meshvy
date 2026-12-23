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
    public private(set) var state: ProjectState

    private let runtimes: RuntimeFactory
    private let memory: MemoryStore
    private let folders: ThreadFolderProvider
    private let pullRequests: PullRequestService
    private let store: ProjectStore?
    private let clock: @Sendable () -> Date

    /// Wakes waiting for a conversation's next turn.
    private var pending: [String: [Wake]] = [:]
    private var running: [String: Task<Void, Never>] = [:]
    /// Conversations that already answered the person this turn.
    private var replied: Set<String> = []
    /// Where attached files are copied, so every runtime can read them and
    /// they outlive the originals. Nil keeps the paths as given.
    private let attachmentsFolder: String?
    private var currentActivity: [String: RuntimeActivity] = [:]
    private var observers: [UUID: AsyncStream<EngineEvent>.Continuation] = [:]
    private var idleWaiters: [CheckedContinuation<Void, Never>] = []

    public init(
        state: ProjectState,
        runtimes: RuntimeFactory,
        memory: MemoryStore,
        folders: ThreadFolderProvider = SharedFolder(),
        pullRequests: PullRequestService = GitHubPullRequests(),
        store: ProjectStore? = nil,
        attachments: String? = nil,
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.attachmentsFolder = attachments
        self.state = state
        self.runtimes = runtimes
        self.memory = memory
        self.folders = folders
        self.pullRequests = pullRequests
        self.store = store
        self.clock = clock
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
            $0.messages.append(ChatMessage(id: messageID, at: now, author: .person, text: text, attachments: files))
            $0.resolvedAt = nil
            $0.failed = false
        }
        changed(id)
        deliver(Wake(kind: .person, at: now, text: text, messageID: messageID, attachments: files), to: id)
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
        state.update(id) { conversation in
            if let index = conversation.messages.firstIndex(where: { $0.id == messageID }) {
                conversation.messages[index].decision = decision
            }
        }
        changed(id)
        let label = decision.options[option].label
        var text = "Chose \"\(label)\" on \"\(decision.question)\"."
        if let ask = decision.merge, option == 0 {
            text += " " + (await merge(ask.url, method: ask.method, in: id))
        }
        deliver(Wake(kind: .decision, at: clock(), text: text), to: id)
    }

    // MARK: - Pull requests

    /// The person presses Merge on a thread's pull request. The outcome shows
    /// in the thread, and the thread is woken to wrap up.
    public func mergePullRequest(_ url: String, in id: String, method: MergeMethod = .squash) async {
        let outcome = await merge(url, method: method, in: id)
        note(outcome, in: id)
        save()
        deliver(Wake(kind: .pullRequest, at: clock(), text: "The person pressed Merge in Meshvy. \(outcome)"), to: id)
    }

    /// Reads the state and checks of a thread's open pull requests again.
    public func refreshPullRequests(in id: String) async {
        guard let open = state.conversation(id)?.pullRequests.filter(\.isOpen), !open.isEmpty else { return }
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
        guard pullRequest.isOpen else { return "Pull request #\(pullRequest.number) is already \(pullRequest.state.title.lowercased())." }
        do {
            let merged = try await pullRequests.merge(pullRequest, method: method)
            record(merged, in: id)
            return merged.state == .merged
                ? "Merged pull request #\(merged.number) into \(merged.base)."
                : "Asked GitHub to merge #\(merged.number); it is \(merged.state.title.lowercased()) for now (it may be waiting on checks or a merge queue)."
        } catch {
            return "Could not merge #\(pullRequest.number): \(Self.message(error))"
        }
    }

    private func record(_ pullRequest: PullRequest, in id: String) {
        state.update(id) { conversation in
            if let index = conversation.pullRequests.firstIndex(where: { $0.url == pullRequest.url }) {
                conversation.pullRequests[index] = pullRequest
            } else {
                conversation.pullRequests.append(pullRequest)
            }
        }
        changed(id)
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
        let withdrawn = (pending[id] ?? []).compactMap(\.messageID).compactMap { withdraw($0, in: id) }
        pending[id] = nil
        running[id]?.cancel()
        return withdrawn
    }

    /// The person resolves or reopens a thread from its menu.
    public func setResolved(_ id: String, _ resolved: Bool) {
        let now = clock()
        state.update(id) { $0.resolvedAt = resolved ? now : nil }
        save()
        changed(id)
    }

    public func update(settings: ProjectSettings) {
        state.settings = settings
        state.coordinator.model = settings.coordinatorModel
        state.coordinator.title = settings.name
        save()
        changed(Conversation.coordinatorID)
    }

    /// Changes the model a thread runs on from its next turn.
    public func setModel(_ model: ModelChoice, for id: String) {
        state.update(id) {
            if $0.model.runtime != model.runtime || $0.model.provider != model.provider {
                // A different runtime can't resume another's session or read
                // another provider's history format.
                $0.runtimeSessionID = nil
            }
            $0.model = model
        }
        save()
        changed(id)
    }

    // MARK: - Turns

    private func deliver(_ wake: Wake, to id: String) {
        pending[id, default: []].append(wake)
        startIfPossible(id)
    }

    private var runningThreads: Int {
        running.keys.filter { $0 != Conversation.coordinatorID }.count
    }

    private func startIfPossible(_ id: String) {
        guard running[id] == nil, let wakes = pending[id], !wakes.isEmpty else { return }
        if id != Conversation.coordinatorID && runningThreads >= max(1, state.settings.maxRunningThreads) { return }
        pending[id] = nil
        replied.remove(id)
        running[id] = Task { await self.turn(id, wakes) }
        changed(id)
    }

    private func turn(_ id: String, _ wakes: [Wake]) async {
        guard let conversation = state.conversation(id) else { return finish(id) }
        do {
            let runtime = try runtimes.runtime(for: conversation.model)
            let context = TurnContext(
                system: brief(for: conversation),
                history: conversation.transcript,
                input: Wake.render(wakes),
                tools: tools(for: conversation, runtime: runtime),
                model: conversation.model,
                sessionID: conversation.runtimeSessionID,
                folder: conversation.folder,
                conversationID: id,
                allowCommands: state.settings.allowCommands
            )
            let result = try await runtime.runTurn(
                context,
                tools: { [weak self] name, input in
                    guard let self else { return .error("The project closed.") }
                    return await self.handleTool(name, input, from: id)
                },
                activity: { [weak self] activity in
                    Task { await self?.setActivity(id, activity) }
                }
            )
            state.update(id) {
                $0.transcript += result.newMessages
                $0.usage = $0.usage + result.usage
                $0.runtimeSessionID = result.sessionID ?? $0.runtimeSessionID
                $0.failed = false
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
            fail(id, String(describing: error))
        }
        finish(id)
    }

    private func finish(_ id: String) {
        running[id] = nil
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

    private func brief(for conversation: Conversation) -> String {
        let context = Briefs.Context(
            settings: state.settings,
            memoryIndex: memory.indexText,
            threads: state.threads.filter { $0.resolvedAt == nil }.map {
                ($0.id, $0.title, threadState($0.id) ?? .idle, $0.model)
            },
            now: clock()
        )
        if conversation.isCoordinator { return Briefs.coordinator(context) }
        return Briefs.thread(context, title: conversation.title, folder: conversation.folder, model: conversation.model)
    }

    private func tools(for conversation: Conversation, runtime: AgentRuntime) -> [ToolSpec] {
        var specs = ProjectTools.specs(for: conversation.isCoordinator ? .coordinator : .thread)
        if runtime.needsWorkspaceTools, let workspace = workspace(for: conversation) {
            // The coordinator may look, to answer quick questions, but not
            // change anything: changes belong to threads. Without a folder,
            // only the attachments can be read.
            let readOnly: Set<String> = ["read_file", "list_files"]
            let writable = conversation.folder != nil && !conversation.isCoordinator
            specs += workspace.specs().filter { writable || readOnly.contains($0.name) || (conversation.folder != nil && $0.name == "search") }
        }
        return specs
    }

    // MARK: - Tools

    /// File tools for a conversation: its folder, plus the attachments to
    /// read. With no folder, the attachments folder alone.
    private func workspace(for conversation: Conversation) -> WorkspaceTools? {
        let readable = attachmentsFolder.map { [$0] } ?? []
        guard let root = conversation.folder ?? attachmentsFolder else { return nil }
        return WorkspaceTools(root: root, allowCommands: state.settings.allowCommands, readable: readable)
    }

    func handleTool(_ name: String, _ input: JSONValue, from id: String) async -> ToolOutput {
        guard let conversation = state.conversation(id) else { return .error("This conversation is gone.") }
        if WorkspaceTools.names.contains(name) {
            guard let workspace = workspace(for: conversation) else { return .error("You have no folder.") }
            if conversation.folder == nil && !["read_file", "list_files"].contains(name) {
                return .error("You have no folder; you can only read attachments.")
            }
            if conversation.isCoordinator && !["read_file", "list_files", "search"].contains(name) {
                return .error("The coordinator can't change files. Start a thread for that.")
            }
            return await workspace.execute(name, input)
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
                return ToolOutput(try memory.read(try input.required("path")))

            case "memory_write":
                try memory.write(try input.required("path"), try input.required("content"))
                return ToolOutput("Saved.")

            case "list_threads":
                guard !state.threads.isEmpty else { return ToolOutput("No threads yet.") }
                return ToolOutput(state.threads.map { thread in
                    let prs = thread.pullRequests.map { " · PR #\($0.number) \($0.state.title.lowercased())" }.joined()
                    return "\(thread.id) \"\(thread.title)\": \((threadState(thread.id) ?? .idle).title), \(thread.model.spec)\(prs)"
                }.joined(separator: "\n"))

            case "read_thread":
                return try readThread(input)

            case "start_thread" where conversation.isCoordinator:
                return try await startThread(input)

            case "message_thread" where conversation.isCoordinator:
                return try messageThread(input)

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

            case "open_pull_request" where !conversation.isCoordinator:
                return try await openPullRequest(input, in: conversation)

            case "pull_request_status" where !conversation.isCoordinator:
                await refreshPullRequests(in: id)
                let all = state.conversation(id)?.pullRequests ?? []
                return ToolOutput(all.isEmpty ? "You haven't opened a pull request." : all.map(\.summary).joined(separator: "\n"))

            case "merge_pull_request" where !conversation.isCoordinator:
                return try askToMerge(input, in: conversation)

            case "message_coordinator" where !conversation.isCoordinator:
                let text: String = try input.required("text")
                let author = Author(kind: .thread, threadID: id, model: conversation.model)
                let now = clock()
                state.update(Conversation.coordinatorID) {
                    $0.messages.append(ChatMessage(at: now, author: author, kind: .relay, text: text, threadID: id))
                }
                changed(Conversation.coordinatorID)
                deliver(Wake(kind: .relay, at: now, text: text, from: author, fromTitle: conversation.title), to: Conversation.coordinatorID)
                return ToolOutput("Sent to the coordinator.")

            default:
                return .error("\(name) is not one of your tools.")
            }
        } catch let error as ToolInputError {
            return .error(error.message)
        } catch {
            return .error(String(describing: error))
        }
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
        // in Claude projects. Progress notes stay in the thread.
        if id != Conversation.coordinatorID, let update, update != .progress,
           let thread = state.conversation(id) {
            deliver(Wake(
                kind: .relay,
                at: now,
                text: "[\(update.rawValue)] \(text)",
                from: author,
                fromTitle: thread.title
            ), to: Conversation.coordinatorID)
        }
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
            case .system: who = "meshvy"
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
        let task: String = try input.required("task")
        var model = state.settings.threadModel
        if let spec = input["model"]?.string, !spec.isEmpty {
            guard let parsed = ModelChoice(spec: spec) else {
                throw ToolInputError("\(spec) is not a model spec. Use runtime:model or provider:model, such as codex:gpt-6.2-sol.")
            }
            model = parsed
        }
        // Fail here, where the coordinator can pick another model, rather
        // than in the thread's first turn.
        _ = try runtimes.runtime(for: model)

        let id = Identifier.make("t")
        let folder = try await folders.folder(forThread: id, title: title, settings: state.settings)
        let now = clock()
        state.threads.append(Conversation(id: id, title: title, model: model, createdAt: now, folder: folder))

        let coordinatorAuthor = author(for: Conversation.coordinatorID)
        state.update(Conversation.coordinatorID) {
            $0.messages.append(ChatMessage(at: now, author: coordinatorAuthor, kind: .threadStarted, text: title, threadID: id))
        }
        changed(Conversation.coordinatorID)
        changed(id)

        let lastPerson = state.coordinator.messages.last { $0.author.kind == .person }?.text
        deliver(Wake(kind: .spawn, at: now, text: task, from: coordinatorAuthor, cited: lastPerson.map { [$0] } ?? []), to: id)
        return ToolOutput("Started thread \(id) \"\(title)\" on \(model.spec).")
    }

    private func openPullRequest(_ input: JSONValue, in conversation: Conversation) async throws -> ToolOutput {
        guard let root = conversation.folder else { throw ToolInputError("You have no folder, so there is no branch to open a pull request from.") }
        let title: String = try input.required("title")
        let body = input["body"]?.string ?? ""
        let folder = try Self.checkout(in: root, repository: input["repository"]?.string)
        let opened = try await pullRequests.open(
            folder: folder, title: title, body: body,
            base: input["base"]?.string, draft: input["draft"]?.bool ?? false)
        record(opened, in: conversation.id)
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
            question: "Merge pull request #\(pullRequest.number) into \(pullRequest.base)?",
            options: [
                .init(label: "Merge", consequence: "\(verb) \"\(pullRequest.title)\" into \(pullRequest.base) on GitHub now."),
                .init(label: "Not yet", consequence: "Leaves the pull request open, and the thread hears you want to wait."),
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
        return ToolOutput("The merge card is posted. Meshvy merges only if the person picks Merge, and the answer arrives as a new turn.")
    }

    private func messageThread(_ input: JSONValue) throws -> ToolOutput {
        let threadID: String = try input.required("thread_id")
        let text: String = try input.required("text")
        guard state.threads.contains(where: { $0.id == threadID }) else { throw ToolInputError("No thread \(threadID).") }
        let now = clock()
        let author = author(for: Conversation.coordinatorID)
        state.update(threadID) {
            $0.messages.append(ChatMessage(at: now, author: author, kind: .relay, text: text))
            $0.resolvedAt = nil
        }
        changed(threadID)
        deliver(Wake(kind: .relay, at: now, text: text, from: author), to: threadID)
        return ToolOutput("Sent.")
    }

    // MARK: - Notes and failures

    private func note(_ text: String, in id: String) {
        let now = clock()
        state.update(id) { $0.messages.append(ChatMessage(at: now, author: .system, text: text)) }
        changed(id)
    }

    private func fail(_ id: String, _ reason: String) {
        let now = clock()
        state.update(id) {
            $0.messages.append(ChatMessage(at: now, author: .system, kind: .error, text: reason))
            $0.failed = true
        }
        changed(id)
        if id != Conversation.coordinatorID, let thread = state.conversation(id) {
            deliver(Wake(
                kind: .relay,
                at: now,
                text: "[failed] The thread's turn failed: \(reason)",
                from: Author(kind: .thread, threadID: id, model: thread.model),
                fromTitle: thread.title
            ), to: Conversation.coordinatorID)
        }
    }

    private func changed(_ id: String) { emit(.changed(id)) }

    private func save() {
        try? store?.save(state)
    }
}

/// Saves a project as one JSON file.
public struct ProjectStore: Sendable {
    public var url: URL

    public init(url: URL) {
        self.url = url
    }

    public func save(_ state: ProjectState) throws {
        // Dates stay in the default form, seconds as a double: ISO 8601 drops
        // the fractions that order two messages sent in the same second.
        let encoder = JSONEncoder()
        let data = try encoder.encode(state)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    public func load() throws -> ProjectState {
        return try JSONDecoder().decode(ProjectState.self, from: Data(contentsOf: url))
    }
}
