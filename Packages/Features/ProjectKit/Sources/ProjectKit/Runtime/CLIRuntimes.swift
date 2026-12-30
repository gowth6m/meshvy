import Foundation

/// How a CLI agent starts `OpenConvoy mcp`.
public struct MCPLaunch: Sendable, Hashable {
    /// The OpenConvoy executable, which serves MCP when started with `mcp`.
    public var executable: String
    public var socket: String

    public init(executable: String, socket: String) {
        self.executable = executable
        self.socket = socket
    }

    public func arguments(for context: TurnContext) -> [String] {
        MCPServer.arguments(socket: socket, conversation: context.conversationID, coordinator: context.isCoordinator, delegate: context.isDelegate)
    }

    /// `{"mcpServers":{"openconvoy":{...}}}`, the shape Claude Code and Antigravity read.
    /// The long timeout lets a tool wait for the person's approval, which can
    /// take hours, without the CLI giving up on it.
    public func config(for context: TurnContext) -> JSONValue {
        ["mcpServers": ["openconvoy": [
            "command": .string(executable),
            "args": .array(arguments(for: context).map { .string($0) }),
            "timeout": .number(Double(MCPServer.approvalTimeout * 1000)),
        ]]]
    }
}

/// What a CLI turn has said so far.
struct CLITurn {
    var sessionID: String?
    var lastText = ""
    var usage = Usage()
    var error: String?
    var finished = false
    /// Limit windows reported so far, the latest for each kind.
    var limits: [LimitWindow] = []

    mutating func report(_ windows: [LimitWindow]) {
        for window in windows {
            limits.removeAll { $0.kind == window.kind }
            limits.append(window)
        }
    }
}

/// The shared shape of the CLI runtimes: build argv, run it, read one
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
        return TurnResult(finalText: turn.lastText, usage: turn.usage, sessionID: turn.sessionID ?? context.sessionID,
                          limits: turn.limits)
    }

    /// A CLI with no system prompt flag gets the brief with its first turn.
    func firstTurnInput(_ context: TurnContext) -> String {
        guard context.sessionID == nil else { return context.input }
        return "<instructions>\n\(context.system)\n</instructions>\n\nYour project tools are on the openconvoy MCP server.\n\n\(context.input)"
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
            "--allowedTools", "mcp__openconvoy",
        ]
        if context.planning {
            // Claude Code's own plan mode blocks edits; the plan goes to the
            // person through submit_plan, not ExitPlanMode, which has nobody
            // to answer it in a headless run.
            arguments += ["--permission-mode", "plan", "--disallowedTools", "ExitPlanMode"]
        } else {
            switch context.permissionMode {
            case .fullAccess:
                arguments += ["--permission-mode", "bypassPermissions"]
            case .acceptEdits, .supervised:
                // A headless run has no one at a terminal: its permission
                // prompts go to OpenConvoy, which puts each up as an approval card.
                arguments += [
                    "--permission-mode", context.permissionMode == .acceptEdits ? "acceptEdits" : "default",
                    "--permission-prompt-tool", "mcp__openconvoy__\(MCPServer.permissionTool)",
                ]
            }
        }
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
                    let name = (block["name"]?.string ?? "tool").replacingOccurrences(of: "mcp__openconvoy__", with: "")
                    activity(.tool(name: name, summary: APIRuntime.summary(of: block["input"] ?? [:])))
                default: break
                }
            }
            if !text.isEmpty { turn.lastText = text.joined(separator: "\n") }
        case "rate_limit_event":
            if let window = LimitWindow.claude(event["rate_limit_info"]) { turn.report([window]) }
        case "result":
            turn.finished = true
            if let usage = event["usage"] {
                turn.usage = Usage.anthropic(usage)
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
            "--sandbox", context.permissionMode != .supervised && !context.planning ? "workspace-write" : "read-only",
            "-m", context.model.model,
            // TOML values: a JSON string or array of strings is valid TOML.
            "-c", "mcp_servers.openconvoy.command=\(JSONValue.string(mcp.executable).jsonText)",
            "-c", "mcp_servers.openconvoy.args=\(args)",
        ]
        if context.permissionMode == .fullAccess {
            // `codex exec` never asks, so modes map onto its sandbox: Full
            // access also lets commands reach the network.
            arguments += ["-c", "sandbox_workspace_write.network_access=true"]
        }
        if let effort = context.model.effort {
            arguments += ["-c", "model_reasoning_effort=\"\(effort == .max ? "xhigh" : effort.rawValue)\""]
        }
        // Options go before `resume`.
        if let session = context.sessionID { arguments += ["resume", session] }
        arguments.append(firstTurnInput(context))
        return arguments
    }

    static func read(_ event: JSONValue, into turn: inout CLITurn, activity: (RuntimeActivity) -> Void) {
        // Not in `codex exec --json`'s documented events, but Codex's own
        // protocol carries a snapshot this shape; read it wherever it shows.
        if let snapshot = event["rate_limits"] ?? event["info"]?["rate_limits"] {
            turn.report(LimitWindow.codex(snapshot))
        }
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
            turn.usage = turn.usage + Usage.includingCache(
                input: usage["input_tokens"]?.int ?? 0,
                output: usage["output_tokens"]?.int ?? 0,
                cached: usage["cached_input_tokens"]?.int ?? 0
            )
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
        if context.planning {
            // Antigravity's plan mode; without the skip flag, edits wait for
            // an approval nobody gives in a headless run.
            arguments += ["--mode", "plan"]
        } else {
            arguments += context.permissionMode == .fullAccess ? ["--dangerously-skip-permissions"] : ["--mode", "accept-edits"]
        }
        if let session = context.sessionID { arguments += ["--resume", session] }
        return arguments
    }

    func installConfig(in folder: String, context: TurnContext) throws {
        let directory = (folder as NSString).appendingPathComponent(".agents")
        let path = (directory as NSString).appendingPathComponent("mcp_config.json")
        var config = FileManager.default.contents(atPath: path).flatMap(JSONValue.parse)?.object ?? [:]
        var servers = config["mcpServers"]?.object ?? [:]
        servers["openconvoy"] = mcp.config(for: context)["mcpServers"]?["openconvoy"]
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
                .replacingOccurrences(of: "mcp__openconvoy__", with: "")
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

// MARK: - Grok Build

/// xAI's `grok -p --output-format streaming-json`, resumed with `--resume`.
///
/// The brief goes in with `--rules`. Grok Build has no flag for an MCP
/// config, but reads `.grok/config.toml` from the folder up to the git root,
/// so the project's server is written there, keeping the rest of the file.
public struct GrokBuildRuntime: CLIRuntime {
    public var executable: String
    public var mcp: MCPLaunch
    var displayName: String { "Grok Build" }

    public init(executable: String, mcp: MCPLaunch) {
        self.executable = executable
        self.mcp = mcp
    }

    public func arguments(_ context: TurnContext) throws -> [String] {
        if let folder = context.folder { try installConfig(in: folder, context: context) }
        var arguments = [
            "-p", context.input,
            "--output-format", "streaming-json",
            "-m", context.model.model,
            "--rules", context.system,
            "--no-auto-update",
        ]
        if let folder = context.folder { arguments += ["--cwd", folder] }
        if context.planning {
            // Grok Build has no plan mode flag: allow only its read-only
            // tools. The project's MCP tools stay available.
            arguments += ["--tools", GrokBuildRuntime.readOnlyTools]
        } else if context.permissionMode == .fullAccess {
            arguments.append("--always-approve")
        }
        if let session = context.sessionID { arguments += ["--resume", session] }
        return arguments
    }

    /// Grok Build's built-in tools that only look, for plan mode.
    static let readOnlyTools = "read_file,grep,list_dir"

    func installConfig(in folder: String, context: TurnContext) throws {
        let directory = (folder as NSString).appendingPathComponent(".grok")
        let path = (directory as NSString).appendingPathComponent("config.toml")
        let existing = FileManager.default.contents(atPath: path).map { String(decoding: $0, as: UTF8.self) } ?? ""
        let updated = Self.config(existing, server: mcp.config(for: context)["mcpServers"]?["openconvoy"] ?? [:])
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        try Data(updated.utf8).write(to: URL(fileURLWithPath: path))
    }

    /// `existing` with its `[mcp_servers.openconvoy]` table (or the old
    /// `[mcp_servers.meshvy]` one) replaced by `server`,
    /// or the table added at the end. Everything else is kept as written.
    static func config(_ existing: String, server: JSONValue) -> String {
        let header = "[mcp_servers.openconvoy]"
        var kept: [String] = []
        var inside = false
        for line in existing.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            // The table from before the rename goes too.
            if trimmed.hasPrefix("[") { inside = trimmed == header || trimmed == "[mcp_servers.meshvy]" }
            if !inside { kept.append(line) }
        }
        while kept.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { kept.removeLast() }
        // A JSON string or array of strings is valid TOML.
        let table = [
            header,
            "command = \(server["command"].map { $0.jsonText } ?? "\"\"")",
            "args = \(server["args"].map { $0.jsonText } ?? "[]")",
        ]
        return ((kept.isEmpty ? [] : kept + [""]) + table).joined(separator: "\n") + "\n"
    }

    /// The stream is one JSON object per line with a `type`: `text` chunks,
    /// `tool_call`, `usage`, `error`, and `end` last, carrying the session id.
    /// Text is kept from the last tool call on, so the final answer is what
    /// the turn ends with.
    static func read(_ event: JSONValue, into turn: inout CLITurn, activity: (RuntimeActivity) -> Void) {
        if let session = event["sessionId"]?.string ?? event["session_id"]?.string { turn.sessionID = session }
        switch event["type"]?.string {
        case "text":
            turn.lastText += event["data"]?.string ?? event["text"]?.string ?? ""
        case "thought":
            activity(.thinking)
        case "tool_call":
            turn.lastText = ""
            let data = event["data"] ?? event
            let name = (data["title"]?.string ?? data["name"]?.string ?? data["kind"]?.string ?? "tool")
                .replacingOccurrences(of: "openconvoy__", with: "")
            activity(.tool(name: name, summary: APIRuntime.summary(of: data["rawInput"] ?? data["input"] ?? [:])))
        case "usage":
            turn.usage = Self.usage(event["data"] ?? event) ?? turn.usage
        case "error":
            turn.error = event["message"]?.string ?? event["data"]?["message"]?.string ?? event["data"]?.string ?? "the turn failed"
        case "end":
            turn.finished = true
            if let usage = event["usage"].flatMap(Self.usage) { turn.usage = usage }
            if let stop = event["stopReason"]?.string, ["error", "refusal"].contains(stop), turn.error == nil {
                turn.error = "the turn stopped: \(stop)"
            }
        default:
            break
        }
    }

    static func usage(_ value: JSONValue) -> Usage? {
        let input = value["input_tokens"]?.int ?? value["inputTokens"]?.int ?? value["prompt_tokens"]?.int
        let output = value["output_tokens"]?.int ?? value["outputTokens"]?.int ?? value["completion_tokens"]?.int
        guard input != nil || output != nil else { return nil }
        return Usage(inputTokens: input ?? 0, outputTokens: output ?? 0)
    }
}

// MARK: - Finding the CLIs

public enum CLIRuntimes {
    /// Where a CLI runtime's command is on this Mac, if it is installed.
    public static func locate(_ runtime: Runtime) -> String? {
        let home = NSHomeDirectory()
        switch runtime {
        case .claudeCode: return ProcessStream.locate("claude", extra: [home + "/.claude/local/claude"])
        case .codex: return ProcessStream.locate("codex")
        case .antigravity: return ProcessStream.locate("agy")
        case .grokBuild: return ProcessStream.locate("grok", extra: [home + "/.grok/bin/grok"])
        case .api: return nil
        }
    }

    /// The runtimes whose CLI is installed on this Mac.
    public static func installed(mcp: MCPLaunch) -> [Runtime: AgentRuntime] {
        var found: [Runtime: AgentRuntime] = [:]
        for runtime in Runtime.allCases {
            guard let path = locate(runtime) else { continue }
            switch runtime {
            case .claudeCode: found[runtime] = ClaudeCodeRuntime(executable: path, mcp: mcp)
            case .codex: found[runtime] = CodexRuntime(executable: path, mcp: mcp)
            case .antigravity: found[runtime] = AntigravityRuntime(executable: path, mcp: mcp)
            case .grokBuild: found[runtime] = GrokBuildRuntime(executable: path, mcp: mcp)
            case .api: break
            }
        }
        return found
    }
}
