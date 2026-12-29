import Foundation
import ProjectKit

/// Runs every project in a library without a window: the same engines,
/// runtimes, worktrees and tool bridges the app opens, so a Mac mini or a
/// VPS can keep threads going while the person is away from their desk.
public actor ServeHost {
    public struct Project: Sendable {
        public let id: String
        public let engine: ProjectEngine
    }

    public let library: ProjectLibrary
    private var projects: [String: Project] = [:]
    private var order: [String] = []
    private var bridges: [String: ToolBridgeServer] = [:]
    private var listeners: [String: Task<Void, Never>] = [:]
    private var subscribers: [UUID: AsyncStream<ServeEvent>.Continuation] = [:]
    private var lastStates: [String: ProjectState] = [:]
    private let directory = HostDirectory()
    /// Told about moments that need the person, for push notifications.
    private var alertHandler: (@Sendable (ServeAlert) -> Void)?

    public init(library: ProjectLibrary) {
        self.library = library
    }

    /// Opens every saved project with real runtimes. `executable` is the
    /// binary CLI agents start as `… mcp` to reach the project tools.
    public func openAll(credentials: CredentialSource, executable: String) -> [String] {
        var problems: [String] = []
        for state in library.load() {
            let socket = ToolBridge.socketPath(project: state.id)
            let mcp = MCPLaunch(executable: executable, socket: socket)
            let runtimes = StandardRuntimes(credentials: credentials, cli: CLIRuntimes.installed(mcp: mcp), mcp: mcp)
            let engine = ProjectEngine(
                state: state,
                runtimes: runtimes,
                memory: library.memory(state.id),
                folders: WorktreeFolders(root: WorktreeFolders.root(forProject: state.id)),
                store: library.store(state.id),
                attachments: library.attachments(state.id)
            )
            do {
                bridges[state.id] = try engine.startBridge(at: socket)
            } catch {
                problems.append("\(state.settings.name): the project tools for CLI agents could not start (\(error)).")
            }
            add(engine, state: state)
        }
        return problems
    }

    /// Adds an engine that is already set up; tests use this directly.
    public func add(_ engine: ProjectEngine, state: ProjectState) {
        projects[state.id] = Project(id: state.id, engine: engine)
        order.append(state.id)
        lastStates[state.id] = state
        directory.add(engine, id: state.id)
        let directory = self.directory
        let id = state.id
        listeners[id] = Task { [weak self] in
            await engine.setDirectory(directory)
            for await event in await engine.events() {
                await self?.engineEvent(event, project: id)
            }
        }
    }

    public func onAlert(_ handler: @escaping @Sendable (ServeAlert) -> Void) {
        alertHandler = handler
    }

    public func project(_ id: String) -> Project? { projects[id] }

    /// Projects in the order they were made.
    public func all() -> [Project] { order.compactMap { projects[$0] } }

    // MARK: Events

    /// Every change in any project, for the phone's live updates.
    public func events() -> AsyncStream<ServeEvent> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<ServeEvent>.makeStream(bufferingPolicy: .bufferingNewest(256))
        subscribers[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.unsubscribe(id) }
        }
        return stream
    }

    public var subscriberCount: Int { subscribers.count }

    private func unsubscribe(_ id: UUID) { subscribers[id] = nil }

    private func engineEvent(_ event: EngineEvent, project id: String) async {
        guard case .changed(let conversation) = event, let engine = projects[id]?.engine else { return }
        let after = await engine.state
        if let before = lastStates[id], let handler = alertHandler {
            for alert in ServeAlert.changes(from: before, to: after) { handler(alert) }
        }
        lastStates[id] = after
        for subscriber in subscribers.values {
            subscriber.yield(ServeEvent(project: id, conversation: conversation))
        }
    }

    /// Stops every running turn and closes the bridges, for a clean exit.
    public func shutdown() async {
        for project in projects.values {
            let state = await project.engine.state
            for id in [Conversation.coordinatorID] + state.threads.map(\.id) {
                _ = await project.engine.stop(id)
            }
        }
        bridges.values.forEach { $0.stop() }
        bridges = [:]
        listeners.values.forEach { $0.cancel() }
        subscribers.values.forEach { $0.finish() }
    }
}

/// A conversation changed.
public struct ServeEvent: Codable, Hashable, Sendable {
    public var project: String
    public var conversation: String
}

/// Something new that needs the person, or that they asked to hear about.
public struct ServeAlert: Hashable, Sendable {
    public var project: String
    public var conversation: String
    public var title: String
    public var body: String
    /// A question card, rather than a plain update.
    public var isDecision: Bool

    /// What the desktop's notifications would have said about this change,
    /// following each project's notification settings. Background-only is
    /// moot here: nobody is at the server.
    public static func changes(from before: ProjectState, to after: ProjectState) -> [ServeAlert] {
        guard !after.isArchived else { return [] }
        let prefs = after.settings.notifications
        var alerts: [ServeAlert] = []
        for conversation in [after.coordinator] + after.threads {
            let old = conversation.isCoordinator ? before.coordinator : before.threads.first { $0.id == conversation.id }
            let fresh = conversation.messages.dropFirst(old?.messages.count ?? 0)
            guard let latest = fresh.last(where: { $0.author.kind != .person && $0.kind != .turnLog }) else { continue }
            let title = conversation.isCoordinator ? after.settings.name : "\(after.settings.name) · \(conversation.title)"
            let needsYou = latest.kind == .decision || latest.kind == .error || latest.update == .needsYou
            let body = latest.kind == .decision
                ? (latest.decision?.question ?? latest.text)
                : (latest.kind == .error ? "Stopped: \(latest.text)" : Markdown.plain(latest.text))
            let wanted: Bool
            if conversation.isCoordinator {
                wanted = (prefs.needsYou && latest.kind == .decision)
                    || (prefs.coordinatorReplies && latest.author.kind == .coordinator && latest.kind == .text)
            } else {
                wanted = (prefs.needsYou && needsYou) || (prefs.ready && latest.update == .ready)
                    || (prefs.finished && latest.update == .result)
            }
            if wanted {
                alerts.append(ServeAlert(project: after.id, conversation: conversation.id, title: title,
                                         body: String(body.prefix(300)), isDecision: latest.kind == .decision))
            }
        }
        return alerts
    }
}

/// Every open engine, so coordinators can still message each other's
/// projects when nobody is at the Mac.
final class HostDirectory: ProjectDirectory, @unchecked Sendable {
    private let lock = NSLock()
    private var engines: [String: ProjectEngine] = [:]

    func add(_ engine: ProjectEngine, id: String) { lock.withLock { engines[id] = engine } }

    func peers(of id: String) async -> [(id: String, name: String)] {
        let others = lock.withLock { engines.filter { $0.key != id } }
        var peers: [(id: String, name: String)] = []
        for engine in others.values {
            let state = await engine.state
            if state.settings.crossProjectMessages && !state.isArchived { peers.append((state.id, state.settings.name)) }
        }
        return peers.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    func deliver(_ text: String, from id: String, fromName: String, to target: String) async -> Bool {
        guard target != id, let engine = lock.withLock({ engines[target] }) else { return false }
        return await engine.receive(fromProject: fromName, text)
    }
}
