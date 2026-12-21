import Foundation

/// How a CLI agent starts `meshvy mcp`.
public struct MCPLaunch: Sendable, Hashable {
    /// The Meshvy executable, which serves MCP when started with `mcp`.
    public var executable: String
    public var socket: String

    public init(executable: String, socket: String) {
        self.executable = executable
        self.socket = socket
    }

    public func arguments(for context: TurnContext) -> [String] {
        MCPServer.arguments(socket: socket, conversation: context.conversationID, coordinator: context.isCoordinator)
    }

    /// `{"mcpServers":{"meshvy":{...}}}`, the shape Claude Code and Antigravity read.
    public func config(for context: TurnContext) -> JSONValue {
        ["mcpServers": ["meshvy": ["command": .string(executable), "args": .array(arguments(for: context).map { .string($0) })]]]
    }
}

/// What a CLI turn has said so far.
struct CLITurn {
    var sessionID: String?
    var lastText = ""
    var usage = Usage()
    var error: String?
    var finished = false
}

/// The shared shape of the three CLI runtimes: build argv, run it, read one
/// JSON event per line.
protocol CLIRuntime: AgentRuntime {
    var executable: String { get }
    var mcp: MCPLaunch { get }
    var displayName: String { get }
    func arguments(_ context: TurnContext) throws -> [String]
    /// Updates the turn from one event line.
    static func read(_ event: JSONValue, into turn: inout CLITurn, activity: (RuntimeActivity) -> Void)
}

extension CLIRuntime {
    public var needsWorkspaceTools: Bool { false }

    public func runTurn(
        _ context: TurnContext,
        tools: @escaping ToolHandler,
        activity: @escaping @Sendable (RuntimeActivity) -> Void
    ) async throws -> TurnResult {
        let box = TurnBox()
        let exit = try await ProcessStream.run(executable, try arguments(context), cwd: context.folder) { line in
            guard let event = JSONValue.parse(line) else { return }
            box.update { Self.read(event, into: &$0, activity: activity) }
        }
        let turn = box.value
        if let error = turn.error {
            throw RuntimeError.notAvailable("\(displayName): \(error)")
        }
        if exit.status != 0 && !turn.finished {
            let detail = exit.stderr.trimmingCharacters(in: .whitespacesAndNewlines).suffix(600)
            throw RuntimeError.notAvailable("\(displayName) exited with status \(exit.status). \(detail)")
        }
        return TurnResult(finalText: turn.lastText, usage: turn.usage, sessionID: turn.sessionID ?? context.sessionID)
    }

    /// A CLI with no system prompt flag gets the brief with its first turn.
    func firstTurnInput(_ context: TurnContext) -> String {
        guard context.sessionID == nil else { return context.input }
        return "<instructions>\n\(context.system)\n</instructions>\n\nYour project tools are on the meshvy MCP server.\n\n\(context.input)"
    }
}

private final class TurnBox: @unchecked Sendable {
    private let lock = NSLock()
    private var turn = CLITurn()

    func update(_ change: (inout CLITurn) -> Void) {
        lock.lock()
        change(&turn)
        lock.unlock()
    }

    var value: CLITurn {
        lock.lock()
        defer { lock.unlock() }
        return turn
    }
}

// MARK: - Claude Code

/// `claude -p --output-format stream-json`, resumed with `--resume`.
public struct ClaudeCodeRuntime: CLIRuntime {
    public var executable: String
    public var mcp: MCPLaunch
    var displayName: String { "Claude Code" }

    public init(executable: String, mcp: MCPLaunch) {
        self.executable = executable
        self.mcp = mcp
    }

    public func arguments(_ context: TurnContext) throws -> [String] {
        var arguments = [
            "-p", context.input,
            "--output-format", "stream-json", "--verbose",
            "--model", context.model.model,
            "--append-system-prompt", context.system,
            "--mcp-config", mcp.config(for: context).jsonText,
            "--allowedTools", "mcp__meshvy",
            // Nobody is there to answer a permission prompt in a headless run.
            "--permission-mode", context.allowCommands ? "bypassPermissions" : "acceptEdits",
        ]
        if let effort = context.model.effort { arguments += ["--effort", effort.rawValue] }
        if let session = context.sessionID { arguments += ["--resume", session] }
        return arguments
    }

    static func read(_ event: JSONValue, into turn: inout CLITurn, activity: (RuntimeActivity) -> Void) {
        if let session = event["session_id"]?.string { turn.sessionID = session }
        switch event["type"]?.string {
        case "assistant":
            var text: [String] = []
            for block in event["message"]?["content"]?.array ?? [] {
                switch block["type"]?.string {
                case "text": text.append(block["text"]?.string ?? "")
                case "tool_use":
                    let name = (block["name"]?.string ?? "tool").replacingOccurrences(of: "mcp__meshvy__", with: "")
                    activity(.tool(name: name, summary: APIRuntime.summary(of: block["input"] ?? [:])))
                default: break
                }
            }
            if !text.isEmpty { turn.lastText = text.joined(separator: "\n") }
        case "result":
            turn.finished = true
            if let usage = event["usage"] {
                turn.usage = Usage(inputTokens: usage["input_tokens"]?.int ?? 0, outputTokens: usage["output_tokens"]?.int ?? 0)
            }
            if event["is_error"]?.bool == true || event["subtype"]?.string?.hasPrefix("error") == true {
                turn.error = event["result"]?.string ?? event["subtype"]?.string ?? "the turn failed"
            } else if let result = event["result"]?.string {
                turn.lastText = result
            }
        default:
            break
        }
    }
}

// MARK: - Codex

/// `codex exec --json`, resumed with `codex exec … resume <id>`.
public struct CodexRuntime: CLIRuntime {
    public var executable: String
    public var mcp: MCPLaunch
    var displayName: String { "Codex" }

    public init(executable: String, mcp: MCPLaunch) {
        self.executable = executable
        self.mcp = mcp
    }

    public func arguments(_ context: TurnContext) throws -> [String] {
        let args = JSONValue.array(mcp.arguments(for: context).map { .string($0) }).jsonText
        var arguments = [
            "exec", "--json", "--skip-git-repo-check",
            "--sandbox", context.allowCommands ? "workspace-write" : "read-only",
            "-m", context.model.model,
            // TOML values: a JSON string or array of strings is valid TOML.
            "-c", "mcp_servers.meshvy.command=\(JSONValue.string(mcp.executable).jsonText)",
            "-c", "mcp_servers.meshvy.args=\(args)",
        ]
        if let effort = context.model.effort {
            arguments += ["-c", "model_reasoning_effort=\"\(effort == .max ? "xhigh" : effort.rawValue)\""]
        }
        // Options go before `resume`.
        if let session = context.sessionID { arguments += ["resume", session] }
        arguments.append(firstTurnInput(context))
        return arguments
    }

    static func read(_ event: JSONValue, into turn: inout CLITurn, activity: (RuntimeActivity) -> Void) {
        switch event["type"]?.string {
        case "thread.started":
            turn.sessionID = event["thread_id"]?.string
        case "item.started":
            let item = event["item"] ?? [:]
            switch item["type"]?.string {
            case "command_execution": activity(.tool(name: "shell", summary: String((item["command"]?.string ?? "").prefix(80))))
            case "mcp_tool_call": activity(.tool(name: item["tool"]?.string ?? "tool", summary: ""))
            case "file_change": activity(.tool(name: "edit", summary: ""))
            case "reasoning": activity(.thinking)
            default: break
            }
        case "item.completed":
            if event["item"]?["type"]?.string == "agent_message", let text = event["item"]?["text"]?.string {
                turn.lastText = text
            }
        case "turn.completed":
            turn.finished = true
            let usage = event["usage"] ?? [:]
            turn.usage = turn.usage + Usage(inputTokens: usage["input_tokens"]?.int ?? 0, outputTokens: usage["output_tokens"]?.int ?? 0)
        case "turn.failed":
            turn.error = event["error"]?["message"]?.string ?? "the turn failed"
        case "error":
            // Codex reports retries as errors too; only a turn that never
            // completes counts as failed, which the exit status shows.
            break
        default:
            break
        }
    }
}

// MARK: - Antigravity

/// Google's `agy -p --output-format stream-json`, resumed with `--resume`.
///
/// Antigravity has no flag for an MCP config, so the project's server is
/// written into the folder's `.agents/mcp_config.json`, keeping any servers
/// already there.
public struct AntigravityRuntime: CLIRuntime {
    public var executable: String
    public var mcp: MCPLaunch
    var displayName: String { "Antigravity" }

    public init(executable: String, mcp: MCPLaunch) {
        self.executable = executable
        self.mcp = mcp
    }

    public func arguments(_ context: TurnContext) throws -> [String] {
        if let folder = context.folder { try installConfig(in: folder, context: context) }
        var arguments = ["-p", firstTurnInput(context), "--output-format", "stream-json", "--model", context.model.model]
        if let effort = context.model.effort { arguments += ["--effort", effort.rawValue] }
        arguments += context.allowCommands ? ["--dangerously-skip-permissions"] : ["--mode", "accept-edits"]
        if let session = context.sessionID { arguments += ["--resume", session] }
        return arguments
    }

    func installConfig(in folder: String, context: TurnContext) throws {
        let directory = (folder as NSString).appendingPathComponent(".agents")
        let path = (directory as NSString).appendingPathComponent("mcp_config.json")
        var config = FileManager.default.contents(atPath: path).flatMap(JSONValue.parse)?.object ?? [:]
        var servers = config["mcpServers"]?.object ?? [:]
        servers["meshvy"] = mcp.config(for: context)["mcpServers"]?["meshvy"]
        config["mcpServers"] = .object(servers)
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        try Data(JSONValue.object(config).jsonText.utf8).write(to: URL(fileURLWithPath: path))
    }

    /// Antigravity's events are read loosely: its stream format is not
    /// documented, so any event with a session id, assistant text, a tool
    /// name, usage or an error status is taken.
    static func read(_ event: JSONValue, into turn: inout CLITurn, activity: (RuntimeActivity) -> Void) {
        if let session = event["session_id"]?.string ?? event["conversation_id"]?.string { turn.sessionID = session }
        let type = event["type"]?.string ?? ""

        if type == "message" || type == "assistant", (event["role"]?.string ?? "assistant") == "assistant" {
            let text = event["content"]?.string ?? event["text"]?.string ?? ""
            if event["delta"]?.bool == true { turn.lastText += text } else if !text.isEmpty { turn.lastText = text }
        }
        if type == "tool_use" || type == "tool_call" {
            let name = (event["tool_name"]?.string ?? event["name"]?.string ?? "tool")
                .replacingOccurrences(of: "mcp__meshvy__", with: "")
            activity(.tool(name: name, summary: APIRuntime.summary(of: event["parameters"] ?? event["args"] ?? [:])))
        }
        if let response = event["response"]?.string, !response.isEmpty { turn.lastText = response }
        if let usage = event["usage"] ?? event["stats"]?["usage"] {
            turn.usage = Usage(inputTokens: usage["input_tokens"]?.int ?? 0, outputTokens: usage["output_tokens"]?.int ?? 0)
        }
        if type == "result" || event["status"] != nil {
            let status = (event["status"]?.string ?? "").uppercased()
            if ["ERROR", "INVALID", "CANCELED"].contains(status) {
                turn.error = event["error"]?["message"]?.string ?? event["error"]?.string ?? status.lowercased()
            } else if type == "result" || status == "SUCCESS" {
                turn.finished = true
            }
        }
    }
}

// MARK: - Finding the CLIs

public enum CLIRuntimes {
    /// The runtimes whose CLI is installed on this Mac.
    public static func installed(mcp: MCPLaunch) -> [Runtime: AgentRuntime] {
        var found: [Runtime: AgentRuntime] = [:]
        if let path = ProcessStream.locate("claude", extra: [NSHomeDirectory() + "/.claude/local/claude"]) {
            found[.claudeCode] = ClaudeCodeRuntime(executable: path, mcp: mcp)
        }
        if let path = ProcessStream.locate("codex") {
            found[.codex] = CodexRuntime(executable: path, mcp: mcp)
        }
        if let path = ProcessStream.locate("agy") {
            found[.antigravity] = AntigravityRuntime(executable: path, mcp: mcp)
        }
        return found
    }
}
