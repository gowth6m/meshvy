import AppKit
import Foundation
import Observation
import ProjectKit

/// One open project, as the views see it: the engine's state, copied onto
/// the main actor each time it changes.
@MainActor
@Observable
public final class ProjectHandle: Identifiable {
    public let id: String
    public private(set) var state: ProjectState
    /// Conversations with a turn running or queued.
    public fileprivate(set) var busy: Set<String> = []
    public private(set) var activities: [String: RuntimeActivity] = [:]
    /// Running turns: since when, and how many tools so far.
    public fileprivate(set) var progress: [String: TurnProgress] = [:]
    /// Conversations whose last turn failed and can run again.
    public fileprivate(set) var retryable: Set<String> = []
    /// The person's messages waiting for a turn, by conversation.
    public fileprivate(set) var queued: [String: Set<String>] = [:]

    let engine: ProjectEngine
    var bridge: ToolBridgeServer?
    private var listener: Task<Void, Never>?

    init(state: ProjectState, engine: ProjectEngine) {
        self.id = state.id
        self.state = state
        self.engine = engine
    }

    func listen() {
        listener?.cancel()
        let engine = self.engine
        listener = Task { [weak self] in
            let events = await engine.events()
            // A streaming turn sends many events a second. They are folded
            // into one pending "something changed", so the views redraw at
            // most about 30 times a second however fast the engine talks,
            // and never fall behind a backlog of stale events.
            let (ticks, tick) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
            let pump = Task {
                for await _ in events { tick.yield() }
                tick.finish()
            }
            defer { pump.cancel() }
            for await _ in ticks {
                guard let self else { return }
                await self.refresh()
                try? await Task.sleep(nanoseconds: Self.refreshInterval)
            }
        }
    }

    /// The least time between two redraws from engine events: about a frame
    /// at 30 fps.
    static let refreshInterval: UInt64 = 33_000_000

    /// Called after each refresh with the state before and after, so the
    /// app can notify about what changed.
    var onChange: (@MainActor (ProjectState, ProjectState, ProjectHandle) -> Void)?

    func refresh() async {
        // Each property is set only when it changed: an @Observable setter
        // redraws every view that read the property even when the value is
        // the same, and most events change one of these at most.
        let before = state
        let newState = await engine.state
        if newState != state { state = newState }
        let newBusy = await engine.busy()
        if newBusy != busy { busy = newBusy }
        let newActivities = await engine.activities()
        if newActivities != activities { activities = newActivities }
        let newProgress = await engine.progress()
        if newProgress != progress { progress = newProgress }
        let newRetryable = await engine.retryable()
        if newRetryable != retryable { retryable = newRetryable }
        let newQueued = await engine.queued()
        if newQueued != queued { queued = newQueued }
        let newResumesAt = await engine.resumesAt
        if newResumesAt != resumesAt { resumesAt = newResumesAt }
        let newSaveError = await engine.saveError
        if newSaveError != saveError {
            saveError = newSaveError
            if let newSaveError { onSaveError?(newSaveError) }
        }
        if before != state { onChange?(before, state, self) }
    }

    /// Conversations a usage limit stopped, and when each continues.
    public fileprivate(set) var resumesAt: [String: Date] = [:]

    /// Why the project's last save failed, until a save works again.
    public fileprivate(set) var saveError: String?
    /// Called when a save starts failing.
    var onSaveError: (@MainActor (String) -> Void)?

    /// The project's memory files on disk.
    public var memory: MemoryStore { engine.memoryStore }

    func close() {
        listener?.cancel()
        let engine = self.engine
        Task {
            await engine.stopWatchingPullRequests()
            await engine.stopScheduler()
        }
        bridge?.stop()
    }

    public var name: String { state.settings.name }

    public func conversation(_ id: String) -> Conversation? { state.conversation(id) }

    public func threadState(_ id: String) -> ThreadState {
        state.conversation(id)?.state(running: busy.contains(id)) ?? .idle
    }

    /// Threads grouped as the Overview shows them, most recent first.
    public var groups: [(state: ThreadState, threads: [Conversation])] {
        let grouped = Dictionary(grouping: state.threads) { threadState($0.id) }
        return ThreadState.allCases.compactMap { group in
            guard let threads = grouped[group], !threads.isEmpty else { return nil }
            return (group, threads.sorted { $0.lastActivity > $1.lastActivity })
        }
    }

    /// How many threads wait on the person, for the sidebar dot.
    public var waitingCount: Int {
        state.threads.filter { threadState($0.id) == .waitingOnYou }.count
            + (state.coordinator.pendingDecision == nil ? 0 : 1)
    }

    public var usage: Usage { state.usage }

    public var isArchived: Bool { state.isArchived }

    /// When anything last happened in the project: its chat or any thread.
    public var lastActivity: Date {
        ([state.coordinator] + state.threads).map(\.lastActivity).max() ?? state.coordinator.createdAt
    }
}

/// Where the person is in the window, for Back and Forward.
public struct WindowLocation: Hashable, Sendable {
    public var page: SidebarPage
    public var projectID: String?
    public var threadID: String?
}

/// What the window shows beside the sidebar.
public enum SidebarPage: String, Hashable, Sendable {
    /// The selected project's chat and threads.
    case project
    /// Every project, to browse or open one.
    case projects
}

/// Every project, the model catalog, and the keys: what the window shows.
@MainActor
@Observable
public final class ProjectsModel {
    public private(set) var projects: [ProjectHandle] = []
    public var selectedProjectID: String?
    /// The page beside the sidebar. Opening a project goes back to `.project`.
    public var page: SidebarPage = .project
    /// The thread open in the main column, in place of the project chat.
    public var openThreadID: String?
    /// Which tab the panel beside the project chat shows.
    public var panelTab: PanelTab = .threads
    /// Whether that panel is shown, and whether it fills the window.
    public var panelLayout: PanelLayout = .split
    /// Whether the panel's "Start a thread" popover is open (⌘T opens it).
    public var startingThread = false
    /// Pull requests whose Merge is in flight, by URL.
    public private(set) var merging: Set<String> = []
    /// The thread changes shown in the diff sheet, if it is open.
    public var diff: DiffRequest?
    public private(set) var catalog = ModelCatalog()
    public private(set) var refreshingCatalog = false
    public private(set) var installedRuntimes: Set<Runtime> = []
    public var lastError: String?

    public let credentials: KeychainCredentials
    let library: ProjectLibrary
    /// The OpenConvoy executable, which CLI agents start as `OpenConvoy mcp`.
    let executable: String
    private var cliRuntimes: [Runtime: AgentRuntime] = [:]
    let isDemo: Bool

    public init(
        library: ProjectLibrary = .standard,
        credentials: KeychainCredentials = KeychainCredentials(),
        executable: String = Bundle.main.executablePath ?? CommandLine.arguments[0],
        demo: Bool = false
    ) {
        self.library = library
        self.credentials = credentials
        self.executable = executable
        self.isDemo = demo
        if !demo {
            GitHubAccess.setTokenSource { [credentials] in credentials.githubToken() }
            if credentials.githubToken() != nil {
                githubLogin = UserDefaults.standard.string(forKey: KeychainCredentials.githubLoginKey) ?? "GitHub"
            }
        }
    }

    public var selected: ProjectHandle? {
        projects.first { $0.id == selectedProjectID } ?? active.first ?? projects.first
    }

    /// Projects in the list, oldest first.
    public var active: [ProjectHandle] { projects.filter { !$0.isArchived } }
    /// Projects in the list, most recently active first, for the sidebar.
    public var recents: [ProjectHandle] { active.sorted { $0.lastActivity > $1.lastActivity } }
    /// Projects the person archived, most recently archived first.
    public var archived: [ProjectHandle] {
        projects.filter(\.isArchived).sorted { ($0.state.archivedAt ?? .distantPast) > ($1.state.archivedAt ?? .distantPast) }
    }

    /// Every open engine, so coordinators can message each other's projects.
    let directory = EngineDirectory()
    let notifier = ProjectNotifier()

    // MARK: Loading

    /// Loads saved projects, carrying over 0.13's workspaces the first time.
    public func load() {
        installedRuntimes = Set(CLIRuntimes.installed(mcp: MCPLaunch(executable: executable, socket: "")).keys)
        let (loaded, problems) = library.loadReporting()
        var states = loaded
        if !problems.isEmpty {
            // Not opened, so nothing overwrites what is left of them.
            lastError = problems.map { "Could not open the project in \($0.folder): \($0.reason)" }.joined(separator: "\n")
                + "\nIts files are left as they are."
        }
        if states.isEmpty && problems.isEmpty {
            let (coordinator, thread) = defaultModels()
            let support = library.directory.deletingLastPathComponent()
            states = library.migrateWorkspaces(
                from: support.appendingPathComponent("workspaces.json"), coordinator: coordinator, thread: thread)
        }
        for state in states { open(state) }
        selectedProjectID = selectedProjectID ?? projects.first?.id
        refreshCatalog()
        if allowsOtherApps { startOtherApps() }
    }

    /// Shows projects that are not saved or run: for screenshots and previews.
    public func loadDemo(_ states: [ProjectState], busy: [String: Set<String>] = [:],
                         queued: [String: [String: Set<String>]] = [:]) {
        installedRuntimes = [.claudeCode, .codex, .antigravity]
        accounts = [.claude: .signedIn("Claude Max · you@example.com"), .openai: .signedIn("ChatGPT account"),
                    .gemini: .unknown, .grok: .notInstalled]
        gitHosts = [.github: .signedIn("you on github.com"), .gitlab: .signedOut]
        for state in states {
            let engine = ProjectEngine(state: state, runtimes: StandardRuntimes(credentials: credentials), memory: library.memory(state.id))
            let handle = ProjectHandle(state: state, engine: engine)
            directory.add(engine, id: state.id)
            handle.busy = busy[state.id] ?? []
            // A running turn a minute and a bit in, for the live line.
            handle.progress = Dictionary(uniqueKeysWithValues: handle.busy.map {
                ($0, TurnProgress(started: Date().addingTimeInterval(-74), steps: 5))
            })
            handle.queued = queued[state.id] ?? [:]
            projects.append(handle)
        }
        selectedProjectID = projects.first?.id
    }

    private func open(_ state: ProjectState) {
        let socket = ToolBridge.socketPath(project: state.id)
        let mcp = MCPLaunch(executable: executable, socket: socket)
        let runtimes = StandardRuntimes(credentials: credentials, cli: CLIRuntimes.installed(mcp: mcp), mcp: mcp)
        let engine = ProjectEngine(
            state: state,
            runtimes: runtimes,
            memory: library.memory(state.id),
            folders: WorktreeFolders(root: WorktreeFolders.root(forProject: state.id)),
            checkpoints: GitCheckpoints(),
            issues: IssueTrackers(credentials: credentials),
            store: library.store(state.id),
            attachments: library.attachments(state.id)
        )
        let handle = ProjectHandle(state: state, engine: engine)
        do {
            handle.bridge = try engine.startBridge(at: socket)
        } catch {
            lastError = "The project tools for CLI agents could not start: \(error)"
        }
        handle.onChange = { [weak self] before, after, handle in
            self?.notifier.changes(from: before, to: after, in: handle, model: self)
        }
        handle.onSaveError = { [weak self, weak handle] reason in
            self?.lastError = "Could not save \(handle?.name ?? "the project"): \(reason). OpenConvoy tries again at each change; until then, recent changes are not on disk."
        }
        directory.add(engine, id: state.id)
        let directory = self.directory
        let ledger = UsageLedger.beside(library)
        Task {
            await engine.setDirectory(directory)
            await engine.setLedger(ledger)
            // Turns left unfinished when OpenConvoy last quit.
            await engine.continueSavedTurns()
            await engine.startScheduler()
        }
        handle.listen()
        Task { await engine.startWatchingPullRequests() }
        projects.append(handle)
    }

    // MARK: Other apps

    static let otherAppsKey = "openconvoy.allowOtherApps"

    /// Settings ▸ Other apps: whether apps such as Claude Desktop or Cursor
    /// may list projects and start threads through `OpenConvoy mcp --external`.
    /// Off until the person turns it on.
    public private(set) var allowsOtherApps = UserDefaults.standard.bool(forKey: ProjectsModel.otherAppsKey)
    /// Why the server for other apps could not start, while it is on.
    public private(set) var otherAppsError: String?
    private var otherAppsServer: ToolBridgeServer?

    public func setAllowsOtherApps(_ allowed: Bool) {
        allowsOtherApps = allowed
        if !isDemo { UserDefaults.standard.set(allowed, forKey: Self.otherAppsKey) }
        if allowed { startOtherApps() } else { stopOtherApps() }
    }

    /// What another app runs to reach OpenConvoy: this binary and its arguments.
    public var otherAppsCommand: (command: String, arguments: [String]) {
        (executable, MCPServer.externalArguments)
    }

    private func startOtherApps() {
        guard !isDemo, otherAppsServer == nil else { return }
        let directory = self.directory
        do {
            otherAppsServer = try ExternalAPI.startServer(api: ExternalAPI { directory.all() })
            otherAppsError = nil
        } catch {
            otherAppsError = "OpenConvoy could not listen for other apps: \(error)"
        }
    }

    private func stopOtherApps() {
        otherAppsServer?.stop()
        otherAppsServer = nil
        otherAppsError = nil
    }

    /// Every project's turns, pooled, for Settings ▸ Usage. The demo makes
    /// up its own.
    public func usageEntries() -> [UsageEntry] {
        isDemo ? Demo.usageEntries() : UsageLedger.beside(library).entries()
    }

    public func refreshCatalog() {
        guard !refreshingCatalog, !isDemo else { return }
        refreshingCatalog = true
        let fetcher = CatalogFetcher(credentials: credentials)
        let current = catalog
        Task {
            let updated = await fetcher.refresh(current)
            self.catalog = updated
            self.refreshingCatalog = false
        }
    }

    // MARK: Models

    /// Whether a model can run here: its CLI is installed, or its key is set.
    public func isAvailable(_ choice: ModelChoice) -> Bool {
        switch choice.runtime {
        case .api: return choice.provider == .local || credentials.apiKey(for: choice.provider) != nil
        default: return installedRuntimes.contains(choice.runtime)
        }
    }

    /// The models new projects start with: the person's picks in Settings ▸
    /// Models, or else the built-in choice below.
    public func defaultModels() -> (ModelChoice, ModelChoice) {
        let built = builtInDefaultModels()
        return (defaultCoordinatorModel ?? built.0, defaultThreadModel ?? built.1)
    }

    /// Claude Code when it is installed, else the first API with a key.
    public func builtInDefaultModels() -> (ModelChoice, ModelChoice) {
        let claude = ModelChoice(runtime: .claudeCode, provider: .anthropic, model: "claude-opus-5-5")
        if installedRuntimes.contains(.claudeCode) || installedRuntimes.isEmpty && credentials.apiKey(for: .anthropic) == nil {
            return (claude, ModelChoice(runtime: .claudeCode, provider: .anthropic, model: "claude-sonnet-5-5"))
        }
        if installedRuntimes.contains(.codex) {
            return (.init(runtime: .codex, provider: .openai, model: "gpt-6.3-astra"), .init(runtime: .codex, provider: .openai, model: "gpt-6.2-sol"))
        }
        if credentials.apiKey(for: .anthropic) != nil {
            return (.api(.anthropic, "claude-opus-5-5"), .api(.anthropic, "claude-sonnet-5-5"))
        }
        return (claude, claude)
    }

    // MARK: Model preferences

    static let hiddenModelsKey = "openconvoy.hiddenModels"
    static let defaultCoordinatorKey = "openconvoy.defaultCoordinatorModel"
    static let defaultThreadKey = "openconvoy.defaultThreadModel"

    /// Models the person hid from the model picker, by spec.
    public private(set) var hiddenModels: Set<String> =
        Set(UserDefaults.standard.stringArray(forKey: ProjectsModel.hiddenModelsKey) ?? [])

    /// The coordinator model new projects start with, when the person picked one.
    public private(set) var defaultCoordinatorModel: ModelChoice? =
        UserDefaults.standard.string(forKey: ProjectsModel.defaultCoordinatorKey).flatMap(ModelChoice.init(spec:))
    /// The thread model new projects start with, when the person picked one.
    public private(set) var defaultThreadModel: ModelChoice? =
        UserDefaults.standard.string(forKey: ProjectsModel.defaultThreadKey).flatMap(ModelChoice.init(spec:))

    public func isHidden(_ choice: ModelChoice) -> Bool { hiddenModels.contains(choice.spec) }

    public func setHidden(_ hidden: Bool, _ choice: ModelChoice) {
        if hidden { hiddenModels.insert(choice.spec) } else { hiddenModels.remove(choice.spec) }
        guard !isDemo else { return }
        UserDefaults.standard.set(hiddenModels.sorted(), forKey: Self.hiddenModelsKey)
    }

    /// Picks the default for new projects; nil goes back to the built-in one.
    public func setDefaultModel(_ choice: ModelChoice?, coordinator: Bool) {
        if coordinator { defaultCoordinatorModel = choice } else { defaultThreadModel = choice }
        guard !isDemo else { return }
        let key = coordinator ? Self.defaultCoordinatorKey : Self.defaultThreadKey
        UserDefaults.standard.set(choice?.spec, forKey: key)
    }

    // MARK: Accounts

    /// Where each lab's subscription sign-in stands, through its own CLI.
    public private(set) var accounts: [AccountVendor: SignInState] = [:]
    /// Where `gh` and `glab` stand, for Settings ▸ Connections.
    public internal(set) var gitHosts: [GitHost: SignInState] = [:]
    /// Bumped when a Linear or Jira token changes, so views redraw.
    public internal(set) var trackersChanged = 0
    /// The person's GitHub repositories, for the repository picker.
    public internal(set) var githubRepositories: RepositoryList = .idle
    /// Repositories being cloned, or whose clone failed, by `owner/name`.
    public internal(set) var clones: [String: CloneState] = [:]
    /// Sign in with GitHub, for Macs without `gh`.
    public internal(set) var githubSignIn: GitHubSignInState = .idle
    /// The account signed in with GitHub in OpenConvoy, if any.
    public internal(set) var githubLogin: String?
    @ObservationIgnored var githubSignInTask: Task<Void, Never>?

    /// Looks for each CLI again and asks it whether it is signed in.
    public func refreshAccounts() {
        guard !isDemo else { return }
        installedRuntimes = Set(Runtime.allCases.filter { CLIRuntimes.locate($0) != nil })
        for vendor in AccountVendor.allCases {
            let path = CLIRuntimes.locate(vendor.runtime)
            if accounts[vendor] == nil { accounts[vendor] = .checking }
            Task {
                let state = await AccountStatus.check(vendor, executable: path)
                self.accounts[vendor] = state
            }
        }
    }

    /// Opens the CLI's own sign-in in Terminal. It finishes on the lab's page
    /// in the browser; OpenConvoy checks again when it is back in front.
    public func signIn(_ vendor: AccountVendor) {
        guard let path = CLIRuntimes.locate(vendor.runtime) else { return }
        do {
            try TerminalLauncher.run(path, vendor.signInArguments, title: "\(vendor.signInLabel)")
        } catch {
            lastError = "Could not open Terminal to sign in: \(error)"
        }
    }

    public func signOut(_ vendor: AccountVendor) {
        guard let path = CLIRuntimes.locate(vendor.runtime), let arguments = vendor.signOutArguments else { return }
        accounts[vendor] = .checking
        Task {
            _ = try? await ProcessStream.run(path, arguments, cwd: nil) { _ in }
            self.accounts[vendor] = await AccountStatus.check(vendor, executable: path)
        }
    }

    /// Bumped when a key changes, so views that show key status redraw.
    public private(set) var keysChanged = 0

    public func setKey(_ key: String?, for provider: Provider) {
        credentials.setKey(key, for: provider)
        keysChanged += 1
        refreshCatalog()
    }

    // MARK: Projects

    /// Makes a project and, when the person said what to work on, sends that
    /// to its coordinator as the first message.
    @discardableResult
    public func createProject(_ settings: ProjectSettings, firstMessage: String) -> String {
        let id = createProject(settings)
        if let project = projects.first(where: { $0.id == id }) {
            send(firstMessage, in: project, to: Conversation.coordinatorID)
        }
        return id
    }

    @discardableResult
    public func createProject(_ settings: ProjectSettings) -> String {
        let state = ProjectState(settings: settings)
        do {
            try library.save(state)
        } catch {
            lastError = "Could not save the project: \(error)"
        }
        open(state)
        show(project: state.id)
        return state.id
    }

    public func deleteProject(_ id: String) {
        guard let index = projects.firstIndex(where: { $0.id == id }) else { return }
        projects[index].close()
        directory.remove(id)
        projects.remove(at: index)
        try? library.delete(id)
        if selectedProjectID == id { selectedProjectID = active.first?.id ?? projects.first?.id }
        openThreadID = nil
    }

    /// Archives a project, or restores it to the list.
    public func setArchived(_ archived: Bool, project: ProjectHandle) {
        Task {
            await project.engine.setArchived(archived)
            await project.refresh()
            if archived, selectedProjectID == project.id || selectedProjectID == nil {
                selectedProjectID = active.first?.id ?? project.id
                openThreadID = nil
            }
        }
    }

    /// Opens a thread, or the project chat, from a notification.
    public func open(project id: String, thread: String?) {
        guard projects.contains(where: { $0.id == id }) else { return }
        show(project: id, thread: thread == Conversation.coordinatorID ? nil : thread)
    }

    // MARK: Back and forward

    public private(set) var backStack: [WindowLocation] = []
    public private(set) var forwardStack: [WindowLocation] = []
    @ObservationIgnored private var restoring = false

    /// Where the window is now.
    public var location: WindowLocation {
        WindowLocation(page: page, projectID: page == .project ? selected?.id : nil,
                       threadID: page == .project ? openThreadID : nil)
    }

    public var canGoBack: Bool { !backStack.isEmpty }
    public var canGoForward: Bool { !forwardStack.isEmpty }

    /// Called by the window whenever `location` changes, so the old place
    /// can be gone back to. Moves made by Back and Forward are not recorded.
    public func moved(from old: WindowLocation, to new: WindowLocation) {
        guard old != new else { return }
        if restoring { return }
        backStack.append(old)
        if backStack.count > 100 { backStack.removeFirst() }
        forwardStack.removeAll()
    }

    public func goBack() {
        guard let previous = backStack.popLast() else { return }
        forwardStack.append(location)
        go(to: previous)
    }

    public func goForward() {
        guard let next = forwardStack.popLast() else { return }
        backStack.append(location)
        go(to: next)
    }

    private func go(to location: WindowLocation) {
        restoring = true
        page = location.page
        if let id = location.projectID, projects.contains(where: { $0.id == id }) { selectedProjectID = id }
        openThreadID = location.threadID
        // The window's onChange runs after this returns; it must not record
        // this move, so the flag is cleared on the next turn of the run loop.
        DispatchQueue.main.async { [weak self] in self?.restoring = false }
    }

    /// Shows a project's page, with one of its threads open or none.
    public func show(project id: String, thread: String? = nil) {
        selectedProjectID = id
        openThreadID = thread
        page = .project
    }

    public func update(_ settings: ProjectSettings, in project: ProjectHandle) {
        Task {
            await project.engine.update(settings: settings)
            await project.refresh()
        }
    }

    /// Opens the next thread waiting on the person, across every project.
    public func openNextWaiting() {
        for project in projects {
            if let thread = project.state.threads.first(where: { project.threadState($0.id) == .waitingOnYou }),
               !(project.id == selected?.id && openThreadID == thread.id && page == .project) {
                show(project: project.id, thread: thread.id)
                return
            }
        }
    }

    // MARK: Conversations

    /// Sends a message, or queues it if a turn is running.
    public func send(_ text: String, attachments: [String] = [], in project: ProjectHandle, to conversation: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !attachments.isEmpty else { return }
        Task {
            await project.engine.personSays(trimmed, attachments: attachments, in: conversation)
            await project.refresh()
        }
    }

    public func answer(_ message: ChatMessage, option: Int, in project: ProjectHandle, conversation: String) {
        Task {
            await project.engine.answer(decision: message.id, in: conversation, option: option)
            await project.refresh()
        }
    }

    /// Takes a queued message back; `then` gets it, to edit, if it was still waiting.
    public func withdraw(_ messageID: String, in project: ProjectHandle, conversation: String,
                         then: @escaping @MainActor (ChatMessage) -> Void = { _ in }) {
        Task {
            let message = await project.engine.withdraw(messageID, in: conversation)
            await project.refresh()
            if let message { then(message) }
        }
    }

    /// Stops the turn; `then` gets the queued messages it took back.
    /// Sends an edited version of one of the person's earlier messages: the
    /// conversation goes back to just before it, and with `rollBackFiles`,
    /// so do the thread's files.
    public func editAndResend(_ messageID: String, text: String, rollBackFiles: Bool,
                              in project: ProjectHandle, conversation: String) {
        Task {
            do {
                try await project.engine.editAndResend(messageID, in: conversation, text: text, rollBackFiles: rollBackFiles)
            } catch {
                lastError = "Could not send the edited message: \(error.localizedDescription)"
            }
            await project.refresh()
        }
    }

    /// Runs a failed turn again.
    public func retry(_ conversation: String, in project: ProjectHandle) {
        Task {
            await project.engine.retry(conversation)
            await project.refresh()
        }
    }

    public func stop(_ conversation: String, in project: ProjectHandle,
                     then: @escaping @MainActor ([ChatMessage]) -> Void = { _ in }) {
        Task {
            let withdrawn = await project.engine.stop(conversation)
            await project.refresh()
            then(withdrawn)
        }
    }

    /// The person starts a thread from the panel's +, and it opens.
    public func startThread(_ task: String, planFirst: Bool? = nil, in project: ProjectHandle) {
        Task {
            do {
                let id = try await project.engine.personStartsThread(task, planFirst: planFirst)
                await project.refresh()
                panelTab = .threads
                openThreadID = id
            } catch {
                lastError = "Could not start the thread: \(error.localizedDescription)"
            }
        }
    }

    public func setModel(_ model: ModelChoice, for conversation: String, in project: ProjectHandle) {
        Task {
            if conversation == Conversation.coordinatorID {
                var settings = project.state.settings
                settings.coordinatorModel = model
                await project.engine.update(settings: settings)
            } else {
                await project.engine.setModel(model, for: conversation)
            }
            await project.refresh()
        }
    }

    /// Sets a thread's permission mode (nil follows the project), or the
    /// project's own from the project chat.
    public func setPermissionMode(_ mode: PermissionMode?, for conversation: String, in project: ProjectHandle) {
        Task {
            if conversation == Conversation.coordinatorID {
                var settings = project.state.settings
                settings.permissionMode = mode ?? settings.permissionMode
                await project.engine.update(settings: settings)
            } else {
                await project.engine.setPermissionMode(mode, for: conversation)
            }
            await project.refresh()
        }
    }

    // MARK: Pull requests

    /// Merges a thread's pull request on GitHub: the person's own Merge press.
    public func mergePullRequest(_ pullRequest: PullRequest, in thread: String, project: ProjectHandle) {
        guard !merging.contains(pullRequest.url) else { return }
        merging.insert(pullRequest.url)
        Task {
            await project.engine.mergePullRequest(pullRequest.url, in: thread)
            await project.refresh()
            merging.remove(pullRequest.url)
        }
    }

    /// Reads a thread's open pull requests again when it is opened, at most
    /// once a minute.
    public func refreshPullRequests(in thread: String, project: ProjectHandle) {
        let stale = project.conversation(thread)?.pullRequests.contains {
            $0.isOpen && Date().timeIntervalSince($0.updatedAt) > 60
        } ?? false
        guard stale else { return }
        Task {
            await project.engine.refreshPullRequests(in: thread)
            await project.refresh()
        }
    }

    /// Turns plan mode on or off for a thread. Off while a plan waits
    /// approves it.
    public func setPlanning(_ planning: Bool, for thread: String, in project: ProjectHandle) {
        Task {
            await project.engine.setPlanning(planning, for: thread)
            await project.refresh()
        }
    }

    public func setResolved(_ thread: String, _ resolved: Bool, in project: ProjectHandle) {
        Task {
            await project.engine.setResolved(thread, resolved)
            await project.refresh()
        }
    }
}

/// The tabs of the panel beside the project chat.
public enum PanelTab: String, CaseIterable, Sendable {
    case threads, context
}

/// How the panel beside the project chat is laid out.
public enum PanelLayout: String, Sendable {
    /// Beside the chat.
    case split
    /// Filling the project, with the chat hidden.
    case expanded
    /// Closed, with the chat filling the project.
    case hidden
}
