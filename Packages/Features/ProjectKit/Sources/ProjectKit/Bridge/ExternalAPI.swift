import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// OpenConvoy as an MCP server for other apps: Claude Desktop, Claude Code,
/// Cursor, Raycast or a script can list projects, start a thread, send it a
/// message and read where it stands.
///
/// It works like the project tools' bridge. The other app starts
/// `OpenConvoy mcp --external` as a stdio MCP server; that process holds no
/// state and forwards each call over one Unix socket to the running app,
/// which answers it here against every open project. The socket sits in the
/// same folder only this user can open, and the app only listens on it while
/// Settings ▸ Other apps ▸ "Let other apps start threads" is on.
/// See Docs/Architecture/0011-mcp-for-other-apps.md.
public struct ExternalAPI: Sendable {
    /// Every open project's engine, asked fresh for each call.
    public var engines: @Sendable () async -> [ProjectEngine]

    public init(engines: @escaping @Sendable () async -> [ProjectEngine]) {
        self.engines = engines
    }

    /// The app-wide socket, beside the per-project ones.
    public static func socketPath() -> String {
        "/tmp/openconvoy-\(getuid())/app.sock"
    }

    /// What the MCP process puts in `ToolBridge.Request.conversation`: the
    /// calling app's name, from its MCP `clientInfo`, after this prefix.
    public static let conversationPrefix = "external:"

    /// Said when the socket isn't there.
    public static let unreachable =
        "OpenConvoy isn't running, or \"Let other apps start threads\" is off in OpenConvoy's Settings > Other apps. Open OpenConvoy and turn it on, then try again."

    /// Starts answering other apps on the socket. Keep the server for as
    /// long as the setting is on; `stop()` it when it is turned off.
    public static func startServer(at path: String = socketPath(), api: ExternalAPI) throws -> ToolBridgeServer {
        let server = ToolBridgeServer(path: path) { request in await api.handle(request) }
        try server.start()
        return server
    }

    // MARK: - Tools

    public static let specs: [ToolSpec] = [
        ToolSpec(
            name: "list_projects",
            description: "List the person's OpenConvoy projects with their id, name, folders and how many threads are working or waiting on them.",
            inputSchema: Schema.object([:])
        ),
        ToolSpec(
            name: "list_threads",
            description: "List a project's threads with their id, title, status (Waiting on you, Ready for review, Working, Idle, Resolved), model and pull requests.",
            inputSchema: Schema.object([
                "project": Schema.string(projectHint),
                "include_resolved": Schema.boolean("Also list resolved threads. Default false."),
            ])
        ),
        ToolSpec(
            name: "start_thread",
            description: "Start an OpenConvoy thread for one piece of work. It runs in parallel in its own folder (a git worktree when the project's folder is a repository), on the project's thread model unless you name one, and treats the task as the person's own words. Returns the thread id; check on it with thread_status.",
            inputSchema: Schema.object([
                "project": Schema.string(projectHint),
                "task": Schema.string("What the thread should do, in full: the goal, what done looks like, and anything it can't find out by itself."),
                "title": Schema.string("Three to six words, leading with the verb of the goal, such as Fix Safari export button. Made from the task when left out."),
                "model": Schema.string("A model spec, runtime:model or provider:model, such as claude-code:claude-sonnet-5-5, codex:gpt-6.2-sol or openrouter:qwen/qwen3-coder. Default: the project's thread model."),
            ], required: ["task"])
        ),
        ToolSpec(
            name: "thread_status",
            description: "Read where a thread stands: its status, model, checklist, pull requests, the question it is waiting on if any, and its latest messages. Pass thread_id coordinator for the project chat.",
            inputSchema: Schema.object([
                "project": Schema.string(projectHint),
                "thread_id": Schema.string("The thread's id, from start_thread or list_threads, or coordinator."),
                "limit": Schema.integer("How many of the latest messages, newest last. Default 10."),
            ], required: ["thread_id"])
        ),
        ToolSpec(
            name: "message_thread",
            description: "Send a message to a thread, or to the project's coordinator with thread_id coordinator, as the person. It is queued if a turn is running and wakes the thread otherwise.",
            inputSchema: Schema.object([
                "project": Schema.string(projectHint),
                "thread_id": Schema.string("The thread's id, or coordinator."),
                "text": Schema.string("The message."),
            ], required: ["thread_id", "text"])
        ),
    ]

    static let projectHint = "The project's id or name, from list_projects. May be left out when there is only one project."

    static let instructions = """
        OpenConvoy runs AI coding work as projects: a coordinator chat plus threads that each do one piece of work on any model. \
        Use these tools to hand work to OpenConvoy and check on it. Call list_projects first, then start_thread; \
        poll thread_status rather than waiting, since a thread can take minutes to hours. \
        A thread that is Waiting on you needs the person: tell them, don't answer for them unless they asked you to.
        """

    // MARK: - Answering

    public func handle(_ request: ToolBridge.Request) async -> ToolOutput {
        let client = Self.client(from: request.conversation)
        do {
            switch request.name {
            case "list_projects": return try await listProjects()
            case "list_threads": return try await listThreads(request.input)
            case "start_thread": return try await startThread(request.input, client: client)
            case "thread_status": return try await threadStatus(request.input)
            case "message_thread": return try await messageThread(request.input, client: client)
            default: return .error("OpenConvoy has no tool \(request.name). Call tools/list.")
            }
        } catch {
            return .error(ProjectEngine.message(error))
        }
    }

    /// The calling app's name, or nil when it gave none.
    static func client(from conversation: String) -> String? {
        guard conversation.hasPrefix(conversationPrefix) else { return nil }
        let name = String(conversation.dropFirst(conversationPrefix.count)).trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? nil : name
    }

    private func listProjects() async throws -> ToolOutput {
        var lines: [String] = []
        for engine in await engines() {
            let state = await engine.state
            guard !state.isArchived else { continue }
            var counts: [ThreadState: Int] = [:]
            for thread in state.threads { counts[await engine.threadState(thread.id) ?? .idle, default: 0] += 1 }
            var parts = ["\(state.threads.count) thread\(state.threads.count == 1 ? "" : "s")"]
            if let n = counts[.waitingOnYou] { parts.append("\(n) waiting on you") }
            if let n = counts[.working] { parts.append("\(n) working") }
            if let n = counts[.ready] { parts.append("\(n) ready for review") }
            let folders = state.settings.folders.isEmpty ? "" : " · " + state.settings.folders.joined(separator: ", ")
            lines.append("\(state.id) \"\(state.settings.name)\": \(parts.joined(separator: ", "))\(folders)")
        }
        return ToolOutput(lines.isEmpty ? "No projects. The person can make one in OpenConvoy with File > New Project." : lines.joined(separator: "\n"))
    }

    private func listThreads(_ input: JSONValue) async throws -> ToolOutput {
        let engine = try await project(input)
        let state = await engine.state
        let includeResolved = input["include_resolved"]?.bool ?? false
        var lines: [String] = []
        for thread in state.threads.sorted(by: { $0.lastActivity > $1.lastActivity }) {
            let status = await engine.threadState(thread.id) ?? .idle
            if status == .resolved && !includeResolved { continue }
            let prs = thread.pullRequests.map { " · PR #\($0.number) \($0.state.title.lowercased())" }.joined()
            lines.append("\(thread.id) \"\(thread.title)\": \(status.title), \(thread.model.spec)\(prs)")
        }
        let name = state.settings.name
        return ToolOutput(lines.isEmpty ? "No threads in \"\(name)\" yet." : "Threads in \"\(name)\":\n" + lines.joined(separator: "\n"))
    }

    private func startThread(_ input: JSONValue, client: String?) async throws -> ToolOutput {
        let engine = try await project(input, forWork: true)
        let task: String = try input.required("task")
        var model: ModelChoice?
        if let spec = input["model"]?.string, !spec.isEmpty {
            guard let parsed = ModelChoice(spec: spec) else {
                throw ToolInputError("\(spec) is not a model spec. Use runtime:model or provider:model, such as codex:gpt-6.2-sol, or leave it out for the project's thread model.")
            }
            model = parsed
        }
        let id = try await engine.personStartsThread(task, title: input["title"]?.string, model: model)
        await engine.note(Self.via(client, "Started"), in: id)
        let state = await engine.state
        let thread = state.conversation(id)
        return ToolOutput("Started thread \(id) \"\(thread?.title ?? "")\" in \"\(state.settings.name)\" on \(thread?.model.spec ?? "the thread model"). Check on it with thread_status.")
    }

    private func threadStatus(_ input: JSONValue) async throws -> ToolOutput {
        let engine = try await project(input)
        let id: String = try input.required("thread_id")
        guard let text = await engine.statusReport(id, limit: max(1, input["limit"]?.int ?? 10)) else {
            throw ToolInputError("No thread \(id) in this project. Call list_threads.")
        }
        return ToolOutput(text)
    }

    private func messageThread(_ input: JSONValue, client: String?) async throws -> ToolOutput {
        let engine = try await project(input, forWork: true)
        let id: String = try input.required("thread_id")
        let text: String = try input.required("text")
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ToolInputError("The message is empty.") }
        let state = await engine.state
        guard let conversation = state.conversation(id) else {
            throw ToolInputError("No thread \(id) in \"\(state.settings.name)\". Call list_threads.")
        }
        let queued = await engine.isRunning(id)
        await engine.personSays(text, in: id)
        await engine.note(Self.via(client, "Sent"), in: id)
        let name = conversation.isCoordinator ? "the coordinator" : "\"\(conversation.title)\""
        return ToolOutput(queued ? "Queued for \(name); it reads it when its current turn ends." : "Sent to \(name).")
    }

    /// The note in the chat that says the last message came from another app.
    static func via(_ client: String?, _ verb: String) -> String {
        "\(verb) from \(client ?? "another app") through OpenConvoy's MCP server."
    }

    /// The project the input names: by id, or by name ignoring case, or the
    /// only one when it names none.
    private func project(_ input: JSONValue, forWork: Bool = false) async throws -> ProjectEngine {
        var open: [(engine: ProjectEngine, state: ProjectState)] = []
        for engine in await engines() { open.append((engine, await engine.state)) }
        let wanted = input["project"]?.string?.trimmingCharacters(in: .whitespaces) ?? ""
        let candidates: [(engine: ProjectEngine, state: ProjectState)]
        if wanted.isEmpty {
            candidates = open.filter { !$0.state.isArchived }
            guard candidates.count == 1 else {
                throw ToolInputError(candidates.isEmpty
                    ? "No projects. The person can make one in OpenConvoy with File > New Project."
                    : "Say which project: \(candidates.map { "\"\($0.state.settings.name)\"" }.joined(separator: ", ")).")
            }
        } else if let exact = open.first(where: { $0.state.id == wanted }) {
            candidates = [exact]
        } else {
            candidates = open.filter { $0.state.settings.name.caseInsensitiveCompare(wanted) == .orderedSame }
            guard !candidates.isEmpty else { throw ToolInputError("No project \(wanted). Call list_projects.") }
            guard candidates.count == 1 else {
                throw ToolInputError("More than one project is called \(wanted). Use its id: \(candidates.map(\.state.id).joined(separator: ", ")).")
            }
        }
        let found = candidates[0]
        if forWork && found.state.isArchived {
            throw ToolInputError("\"\(found.state.settings.name)\" is archived. The person can restore it from OpenConvoy's Projects page.")
        }
        return found.engine
    }
}

extension ProjectEngine {
    /// Where a conversation stands, for another app: nil when there is no
    /// such conversation.
    func statusReport(_ id: String, limit: Int) -> String? {
        guard let conversation = state.conversation(id) else { return nil }
        let status = conversation.isCoordinator
            ? (isRunning(id) ? "Working" : conversation.pendingDecision == nil ? "Idle" : "Waiting on you")
            : (threadState(id) ?? .idle).title
        var out = "\"\(conversation.title)\" (\(conversation.isCoordinator ? "project chat" : id)) in \"\(state.settings.name)\"\n"
        out += "Status: \(status) · \(conversation.model.spec)\n"
        if let folder = conversation.folder { out += "Folder: \(folder)\n" }
        for pr in conversation.pullRequests {
            out += "Pull request: #\(pr.number) \(pr.state.title.lowercased()) \(pr.url)\n"
        }
        if let checklist = conversation.checklist, !checklist.isEmpty { out += "Checklist:\n\(checklist)\n" }
        if let card = conversation.pendingDecision, let decision = card.decision {
            out += "Waiting on the person to answer: \(decision.question)\n"
            for (index, option) in decision.options.enumerated() {
                let mark = index == decision.recommended ? " (recommended)" : ""
                out += "  \(index + 1). \(option.label)\(mark): \(option.consequence)\n"
            }
        }
        let messages = conversation.messages.filter { $0.kind != .turnLog }.suffix(limit)
        out += messages.isEmpty ? "\nNo messages yet." : "\nLatest messages:\n" + messages.map { message in
            let who: String
            switch message.author.kind {
            case .person: who = "person"
            case .coordinator: who = "coordinator"
            case .thread: who = "thread"
            case .system: who = "openconvoy"
            }
            let kind = message.update.map { " [\($0.rawValue)]" } ?? ""
            return "\(who)\(kind): \(message.text)"
        }.joined(separator: "\n\n")
        return out
    }
}
