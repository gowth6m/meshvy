import Foundation

/// Runs a turn on any agent that speaks the Agent Client Protocol
/// (agentclientprotocol.com, protocol version 1): Kiro, OpenCode, and any
/// command the person adds.
///
/// Each turn starts the agent, `initialize`s, opens the session (new, or
/// resumed or loaded by id), sets the model, sends one `session/prompt` and
/// reads `session/update` notifications until the prompt is answered. The
/// project's tools reach the agent as the `meshvy` MCP server, passed in
/// `mcpServers`, so no config file is written into the folder. The brief goes
/// in as the session's system prompt where the agent supports one, and with
/// the first prompt otherwise.
///
/// Nobody is there to answer an agent's permission request, so Meshvy answers
/// it: allowed, except running commands when the project doesn't allow them.
public struct ACPRuntime: AgentRuntime {
    public var agent: ACPAgent
    public var executable: String
    public var mcp: MCPLaunch

    public init(agent: ACPAgent, executable: String, mcp: MCPLaunch) {
        self.agent = agent
        self.executable = executable
        self.mcp = mcp
    }

    public var needsWorkspaceTools: Bool { false }

    public func runTurn(
        _ context: TurnContext,
        tools: @escaping ToolHandler,
        activity: @escaping @Sendable (RuntimeActivity) -> Void
    ) async throws -> TurnResult {
        let child: ACPProcess
        do {
            child = try ACPProcess.start(executable, agent.arguments, cwd: context.folder, environment: agent.environment)
        } catch {
            throw RuntimeError.notAvailable("\(agent.name) could not start: \(error.localizedDescription)")
        }
        defer { child.stop() }
        return try await withTaskCancellationHandler {
            do {
                return try await Self.drive(child.connection, agent: agent, mcp: mcp, context: context, activity: activity)
            } catch {
                if Task.isCancelled { throw CancellationError() }
                throw error
            }
        } onCancel: {
            child.stop()
        }
    }

    /// The model to ask the agent for, or nil for its own default.
    static func agentModel(_ model: String) -> String? {
        let trimmed = model.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty || trimmed == "default" ? nil : trimmed
    }

    // MARK: The turn

    /// One turn over an open connection. Separate from the process so tests
    /// can run it against a fake agent.
    static func drive(
        _ connection: ACPConnection,
        agent: ACPAgent,
        mcp: MCPLaunch,
        context: TurnContext,
        activity: @escaping @Sendable (RuntimeActivity) -> Void
    ) async throws -> TurnResult {
        let state = ACPTurnState()
        let allowCommands = context.allowCommands
        connection.handle(
            notifications: { method, params in
                guard method == "session/update" else { return }
                state.update { Self.read(params["update"] ?? .null, into: &$0, activity: activity) }
            },
            requests: { method, params in
                switch method {
                case "session/request_permission":
                    return .success(Self.answerPermission(params, allowCommands: allowCommands))
                default:
                    return .failure(.remote(code: ACPError.methodNotFound, message: "Meshvy does not handle \(method)"))
                }
            }
        )

        func call(_ method: String, _ params: JSONValue) async throws -> JSONValue {
            do {
                return try await connection.request(method, params)
            } catch let error as ACPError {
                throw Self.explain(error, method: method, agent: agent)
            }
        }

        // 1. Agree on the protocol.
        let initialized = try await call("initialize", [
            "protocolVersion": 1,
            "clientCapabilities": [
                "fs": ["readTextFile": false, "writeTextFile": false],
                "terminal": false,
            ],
            "clientInfo": ["name": "meshvy", "title": "Meshvy", "version": .string(Self.clientVersion)],
        ])
        if let version = initialized["protocolVersion"]?.int, version != 1 {
            throw RuntimeError.notAvailable("\(agent.name) speaks ACP version \(version); Meshvy speaks version 1.")
        }
        let capabilities = initialized["agentCapabilities"] ?? [:]
        let sessions = capabilities["sessionCapabilities"] ?? [:]
        let takesSystemPrompt = Self.present(sessions["systemPrompt"])
        let canResume = Self.present(sessions["resume"])
        let canLoad = capabilities["loadSession"]?.bool == true

        // 2. Open the session.
        let cwd = context.folder ?? NSHomeDirectory()
        let servers: JSONValue = [[
            "name": "meshvy",
            "command": .string(mcp.executable),
            "args": .array(mcp.arguments(for: context).map { .string($0) }),
            "env": [],
        ]]
        let wanted = context.model.runtime == .acp ? context.model.acpParts.model : agentModel(context.model.model)

        var sessionID: String?
        var options = JSONValue.array([])
        var isNew = false
        if let previous = context.sessionID, canResume || canLoad {
            do {
                let opened: JSONValue
                if canResume {
                    opened = try await call("session/resume", ["sessionId": .string(previous), "cwd": .string(cwd), "mcpServers": servers])
                } else {
                    // Loading replays the history as updates; they are not this turn's.
                    state.update { $0.replaying = true }
                    defer { state.update { $0.replaying = false } }
                    opened = try await call("session/load", ["sessionId": .string(previous), "cwd": .string(cwd), "mcpServers": servers])
                }
                sessionID = previous
                options = opened["configOptions"] ?? []
            } catch {
                // The agent lost the session (or never kept it): start again,
                // with the brief, rather than fail the thread.
                sessionID = nil
            }
        }
        if sessionID == nil {
            var params: [String: JSONValue] = ["cwd": .string(cwd), "mcpServers": servers]
            if takesSystemPrompt {
                params["systemPrompt"] = ["mode": "append", "content": [["type": "text", "text": .string(context.system)]]]
            }
            if agent.id == ACPAgent.kiro.id, let wanted {
                // Kiro reads the starting model from here (kiro.dev/docs/cli/acp).
                params["_meta"] = ["kiro": ["modelId": .string(wanted)]]
            }
            let created = try await call("session/new", .object(params))
            guard let id = created["sessionId"]?.string else {
                throw RuntimeError.notAvailable("\(agent.name) did not return a session id.")
            }
            sessionID = id
            options = created["configOptions"] ?? []
            isNew = true
        }
        let session = sessionID!

        // 3. The model and effort, through the session's config options, or
        // the older `session/set_model` when there is no model option.
        if let wanted {
            if let option = Self.option(in: options, category: "model", id: "model") {
                if option["currentValue"]?.string != wanted {
                    _ = try await call("session/set_config_option", [
                        "sessionId": .string(session), "configId": option["id"] ?? "model", "value": .string(wanted),
                    ])
                }
            } else {
                do {
                    _ = try await connection.request("session/set_model", ["sessionId": .string(session), "modelId": .string(wanted)])
                } catch let error as ACPError where !error.isMethodNotFound {
                    throw Self.explain(error, method: "session/set_model", agent: agent)
                } catch {
                    // The agent has no way to pick a model: it runs its default.
                }
            }
        }
        if let effort = context.model.effort,
           let option = Self.option(in: options, category: "thought_level", id: "effort"),
           let value = Self.effortValue(effort, in: option),
           option["currentValue"]?.string != value {
            // Effort is a nicety: a refusal doesn't stop the turn.
            _ = try? await connection.request("session/set_config_option", [
                "sessionId": .string(session), "configId": option["id"] ?? "effort", "value": .string(value),
            ])
        }

        // 4. The prompt.
        let text = isNew && !takesSystemPrompt
            ? "<instructions>\n\(context.system)\n</instructions>\n\nYour project tools are on the meshvy MCP server.\n\n\(context.input)"
            : context.input
        let answer = try await call("session/prompt", [
            "sessionId": .string(session),
            "prompt": [["type": "text", "text": .string(text)]],
        ])

        let turn = state.value
        switch answer["stopReason"]?.string {
        case "cancelled":
            throw CancellationError()
        case "refusal":
            throw RuntimeError.notAvailable("\(agent.name) refused to continue this turn.")
        default:
            break
        }
        let usage = answer["usage"].flatMap(Self.usage) ?? turn.usage
        return TurnResult(finalText: turn.text, usage: usage, sessionID: session)
    }

    // MARK: Reading updates

    /// Updates the turn from one `session/update`. Text is kept from the last
    /// tool call on, so the final answer is what the turn ends with.
    static func read(_ update: JSONValue, into turn: inout ACPTurn, activity: (RuntimeActivity) -> Void) {
        guard !turn.replaying else { return }
        switch update["sessionUpdate"]?.string {
        case "agent_message_chunk":
            if update["content"]?["type"]?.string == "text" {
                turn.text += update["content"]?["text"]?.string ?? ""
            }
        case "agent_message":
            // ACP v2's whole message, should an agent send one.
            if let text = update["content"]?["text"]?.string ?? update["text"]?.string { turn.text = text }
        case "agent_thought_chunk", "agent_thought":
            activity(.thinking)
        case "tool_call":
            turn.toolCalls.insert(update["toolCallId"]?.string ?? UUID().uuidString)
            Self.reportTool(update, into: &turn, activity: activity)
        case "tool_call_update":
            // v1 sends `tool_call` first; v2 creates a call with its first update.
            let id = update["toolCallId"]?.string ?? ""
            if !turn.toolCalls.contains(id), update["title"]?.string != nil {
                turn.toolCalls.insert(id)
                Self.reportTool(update, into: &turn, activity: activity)
            }
        case "usage_update":
            if let usage = update["cumulativeUsage"].flatMap(Self.usage) { turn.usage = usage }
        default:
            break
        }
    }

    private static func reportTool(_ update: JSONValue, into turn: inout ACPTurn, activity: (RuntimeActivity) -> Void) {
        turn.text = ""
        let raw = update["name"]?.string ?? update["title"]?.string ?? update["kind"]?.string ?? "tool"
        activity(.tool(name: toolName(raw), summary: APIRuntime.summary(of: update["rawInput"] ?? [:])))
    }

    /// `mcp__meshvy__post_message`, `meshvy_post_message` → `post_message`.
    static func toolName(_ raw: String) -> String {
        for prefix in ["mcp__meshvy__", "meshvy__", "meshvy_", "meshvy/", "meshvy."] where raw.hasPrefix(prefix) {
            return String(raw.dropFirst(prefix.count))
        }
        return raw
    }

    // MARK: Answering the agent

    /// Picks an option for a `session/request_permission`: allow once, unless
    /// it is a command and the project doesn't allow commands.
    static func answerPermission(_ params: JSONValue, allowCommands: Bool) -> JSONValue {
        let options = params["options"]?.array ?? []
        let kind = params["toolCall"]?["kind"]?.string
        let allow = allowCommands || kind != "execute"
        let order = allow ? ["allow_once", "allow_always"] : ["reject_once", "reject_always"]
        for wanted in order {
            if let option = options.first(where: { $0["kind"]?.string == wanted }), let id = option["optionId"] {
                return ["outcome": ["outcome": "selected", "optionId": id]]
            }
        }
        return ["outcome": ["outcome": "cancelled"]]
    }

    // MARK: Helpers

    static let clientVersion: String =
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "dev"

    /// A capability is on when it is present as anything but null or false.
    static func present(_ value: JSONValue?) -> Bool {
        guard let value else { return false }
        return value != .null && value != .bool(false)
    }

    /// The config option of a category (or, failing that, with an id).
    static func option(in options: JSONValue, category: String, id: String) -> JSONValue? {
        let all = options.array ?? []
        return all.first { $0["category"]?.string == category } ?? all.first { $0["id"]?.string == id }
    }

    /// Every value a select option offers, grouped or not.
    static func values(of option: JSONValue) -> [(value: String, name: String)] {
        (option["options"]?.array ?? []).flatMap { entry -> [(value: String, name: String)] in
            if let group = entry["options"]?.array {
                return group.compactMap { item in item["value"]?.string.map { ($0, item["name"]?.string ?? $0) } }
            }
            return entry["value"]?.string.map { [($0, entry["name"]?.string ?? $0)] } ?? []
        }
    }

    /// The option value for an effort: the same word, or the nearest one.
    static func effortValue(_ effort: Effort, in option: JSONValue) -> String? {
        let offered = values(of: option).map(\.value)
        let candidates: [String]
        switch effort {
        case .low: candidates = ["low", "minimal"]
        case .medium: candidates = ["medium", "default"]
        case .high: candidates = ["high"]
        case .max: candidates = ["max", "xhigh", "maximum", "high"]
        }
        return candidates.lazy.compactMap { word in offered.first { $0.lowercased() == word } }.first
    }

    static func usage(_ value: JSONValue) -> Usage? {
        let input = value["inputTokens"]?.int ?? value["input_tokens"]?.int
        let output = value["outputTokens"]?.int ?? value["output_tokens"]?.int
        guard input != nil || output != nil else { return nil }
        return Usage(
            inputTokens: input ?? 0,
            outputTokens: output ?? 0,
            cacheWriteTokens: value["cachedWriteTokens"]?.int ?? 0,
            cacheReadTokens: value["cachedReadTokens"]?.int ?? 0
        )
    }

    /// An ACP error as something the person can act on.
    static func explain(_ error: ACPError, method: String, agent: ACPAgent) -> RuntimeError {
        switch error {
        case .remote(let code, let message) where code == ACPError.authRequired || message.lowercased().contains("auth"):
            let how = agent.signInArguments.map { " Sign in with `\(agent.command) \($0.joined(separator: " "))` in Terminal." } ?? ""
            return .notAvailable("\(agent.name) needs you to sign in.\(how) (\(message))")
        case .remote(_, let message):
            return .notAvailable("\(agent.name) (\(method)): \(message)")
        case .closed(let why):
            return .notAvailable("\(agent.name) \(why)")
        }
    }
}

/// What an ACP turn has said so far.
struct ACPTurn {
    var text = ""
    var usage = Usage()
    var toolCalls: Set<String> = []
    /// While a loaded session replays its history.
    var replaying = false
}

final class ACPTurnState: @unchecked Sendable {
    private let lock = NSLock()
    private var turn = ACPTurn()

    func update(_ change: (inout ACPTurn) -> Void) {
        lock.lock()
        change(&turn)
        lock.unlock()
    }

    var value: ACPTurn {
        lock.lock()
        defer { lock.unlock() }
        return turn
    }
}

// MARK: - Finding models

extension ACPRuntime {
    /// Asks the agent which models it offers, by opening a throwaway session
    /// and reading its model option. Empty when the agent doesn't say.
    public static func models(of agent: ACPAgent, executable: String) async -> [(id: String, name: String)] {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("meshvy-acp-\(agent.id)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        guard let child = try? ACPProcess.start(executable, agent.arguments, cwd: folder.path, environment: agent.environment) else {
            return []
        }
        defer { child.stop() }
        return await withTaskGroup(of: [(id: String, name: String)].self) { group in
            group.addTask { (try? await Self.listModels(child.connection, cwd: folder.path)) ?? [] }
            group.addTask {
                // An agent that hangs (waiting on a sign-in, say) is given up on.
                try? await Task.sleep(nanoseconds: 20_000_000_000)
                return []
            }
            let first = await group.next() ?? []
            group.cancelAll()
            child.stop()
            return first
        }
    }

    static func listModels(_ connection: ACPConnection, cwd: String) async throws -> [(id: String, name: String)] {
        let initialized = try await connection.request("initialize", [
            "protocolVersion": 1,
            "clientCapabilities": ["fs": ["readTextFile": false, "writeTextFile": false], "terminal": false],
            "clientInfo": ["name": "meshvy", "title": "Meshvy", "version": .string(clientVersion)],
        ])
        let created = try await connection.request("session/new", ["cwd": .string(cwd), "mcpServers": []])
        if let id = created["sessionId"], present(initialized["agentCapabilities"]?["sessionCapabilities"]?["close"]) {
            _ = try? await connection.request("session/close", ["sessionId": id])
        }
        if let option = option(in: created["configOptions"] ?? [], category: "model", id: "model") {
            return values(of: option).map { (id: $0.value, name: $0.name) }
        }
        // The older, unstable `models` state some agents still send.
        return (created["models"]?["availableModels"]?.array ?? []).compactMap { model in
            model["modelId"]?.string.map { (id: $0, name: model["name"]?.string ?? $0) }
        }
    }
}
