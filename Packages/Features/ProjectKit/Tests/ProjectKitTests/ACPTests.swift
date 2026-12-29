import Foundation
import Testing

@testable import ProjectKit

/// An ACP agent in memory: answers each request from a script, which can
/// also send notifications first. Answers go out on a serial queue, in order.
final class FakeACPAgent: @unchecked Sendable {
    typealias Script = @Sendable (_ method: String, _ params: JSONValue, _ agent: FakeACPAgent) -> JSONValue?

    private let lock = NSLock()
    private var _requests: [(method: String, params: JSONValue)] = []
    private var _replies: [JSONValue] = []
    private let queue = DispatchQueue(label: "fake-acp")
    private let script: Script
    private(set) var connection: ACPConnection!

    init(_ script: @escaping Script) {
        self.script = script
        connection = ACPConnection { [unowned self] line in self.heard(line) }
    }

    var requests: [(method: String, params: JSONValue)] { lock.withLock { _requests } }
    var methods: [String] { requests.map(\.method) }
    func params(_ method: String) -> JSONValue? { requests.last { $0.method == method }?.params }
    /// What Meshvy answered the agent's own requests with.
    var replies: [JSONValue] { lock.withLock { _replies } }

    /// Sends a `session/update` before the answer.
    func update(_ update: JSONValue) {
        send(["jsonrpc": "2.0", "method": "session/update", "params": ["sessionId": "s1", "update": update]])
    }

    func send(_ message: JSONValue) {
        let line = message.jsonText
        queue.async { self.connection.receive(line) }
    }

    private func heard(_ line: String) {
        guard let message = JSONValue.parse(line) else { return }
        guard let method = message["method"]?.string else {
            lock.withLock { _replies.append(message) }
            return
        }
        let params = message["params"] ?? .null
        lock.withLock { _requests.append((method, params)) }
        guard let id = message["id"] else { return }
        if let result = script(method, params, self) {
            if let code = result["__error"]?.int {
                send(["jsonrpc": "2.0", "id": id, "error": ["code": .number(Double(code)), "message": result["message"] ?? "failed"]])
            } else {
                send(["jsonrpc": "2.0", "id": id, "result": result])
            }
        }
    }

    static func error(_ code: Int, _ message: String) -> JSONValue {
        ["__error": .number(Double(code)), "message": .string(message)]
    }
}

@Suite("ACP runtime")
struct ACPTests {
    let mcp = MCPLaunch(executable: "/Applications/Meshvy.app/Contents/MacOS/Meshvy", socket: "/tmp/meshvy-501/p_1.sock")

    func context(_ spec: String, session: String? = nil, allowCommands: Bool = true) -> TurnContext {
        TurnContext(system: "BRIEF", history: [], input: "<message>hi</message>", tools: [], model: ModelChoice(spec: spec)!,
                    sessionID: session, folder: "/tmp/work", conversationID: "t_abc", allowCommands: allowCommands)
    }

    static let modelOption: JSONValue = [
        "id": "model", "name": "Model", "category": "model", "type": "select", "currentValue": "auto",
        "options": [["value": "auto", "name": "Auto"], ["value": "claude-sonnet-5-5", "name": "Claude Sonnet 5.5"]],
    ]
    static let effortOption: JSONValue = [
        "id": "effort", "name": "Effort", "category": "thought_level", "type": "select", "currentValue": "medium",
        "options": [["value": "low", "name": "Low"], ["value": "medium", "name": "Medium"], ["value": "xhigh", "name": "Extra high"]],
    ]

    @Test("Model specs for Kiro, OpenCode and custom ACP agents")
    func specs() throws {
        let kiro = try #require(ModelChoice(spec: "kiro:claude-sonnet-5-5"))
        #expect(kiro.runtime == .kiro && kiro.provider == .anthropic && kiro.runtime.isACP)
        #expect(kiro.spec == "kiro:claude-sonnet-5-5")

        let opencode = try #require(ModelChoice(spec: "opencode:openai/gpt-6.2-sol@high"))
        #expect(opencode.runtime == .opencode && opencode.provider == .openai && opencode.effort == .high)
        #expect(opencode.acpParts.model == "openai/gpt-6.2-sol")

        let custom = try #require(ModelChoice(spec: "acp:my-agent/gemini-4"))
        #expect(custom.runtime == .acp && custom.provider == .google)
        #expect(custom.acpParts.agent == "my-agent" && custom.acpParts.model == "gemini-4")
        #expect(ModelChoice(spec: "acp:my-agent")!.acpParts.model == nil)
        #expect(ModelChoice(spec: "opencode:default")!.acpParts.model == nil)
        #expect(ACPAgent.slug("My Fancy Agent!") == "my-fancy-agent")
    }

    @Test("A new session: brief as the system prompt, Meshvy's MCP server, model and effort set, the answer read")
    func newSession() async throws {
        let agent = FakeACPAgent { method, params, agent in
            switch method {
            case "initialize":
                return ["protocolVersion": 1, "agentCapabilities": ["loadSession": true, "sessionCapabilities": ["systemPrompt": [:]]]]
            case "session/new":
                return ["sessionId": "s1", "configOptions": [ACPTests.modelOption, ACPTests.effortOption]]
            case "session/set_config_option":
                return ["configOptions": []]
            case "session/prompt":
                agent.update(["sessionUpdate": "agent_message_chunk", "content": ["type": "text", "text": "Let me post."]])
                agent.update(["sessionUpdate": "tool_call", "toolCallId": "t1", "title": "mcp__meshvy__post_message",
                              "kind": "other", "rawInput": ["text": "Done"]])
                agent.update(["sessionUpdate": "tool_call_update", "toolCallId": "t1", "status": "completed"])
                agent.update(["sessionUpdate": "agent_thought_chunk", "content": ["type": "text", "text": "hmm"]])
                agent.update(["sessionUpdate": "agent_message_chunk", "content": ["type": "text", "text": "All "]])
                agent.update(["sessionUpdate": "agent_message_chunk", "content": ["type": "text", "text": "done."]])
                return ["stopReason": "end_turn", "usage": ["totalTokens": 50, "inputTokens": 40, "outputTokens": 10]]
            default:
                return FakeACPAgent.error(ACPError.methodNotFound, "no")
            }
        }
        let tools = ToolLog()
        let result = try await ACPRuntime.drive(agent.connection, agent: .kiro, mcp: mcp,
                                                context: context("kiro:claude-sonnet-5-5@max"), activity: tools.record)

        #expect(agent.methods == ["initialize", "session/new", "session/set_config_option", "session/set_config_option", "session/prompt"])
        let new = try #require(agent.params("session/new"))
        #expect(new["cwd"] == "/tmp/work")
        #expect(new["systemPrompt"]?["content"]?[0]?["text"] == "BRIEF")
        #expect(new["_meta"]?["kiro"]?["modelId"] == "claude-sonnet-5-5")
        #expect(new["mcpServers"]?[0]?["name"] == "meshvy")
        #expect(new["mcpServers"]?[0]?["args"] == ["mcp", "--socket", "/tmp/meshvy-501/p_1.sock", "--conversation", "t_abc", "--role", "thread"])
        let configs = agent.requests.filter { $0.method == "session/set_config_option" }.map(\.params)
        #expect(configs.map { $0["value"] } == ["claude-sonnet-5-5", "xhigh"])
        // The brief went in as the system prompt, so the prompt is just the wake.
        #expect(agent.params("session/prompt")?["prompt"]?[0]?["text"] == "<message>hi</message>")

        #expect(result.finalText == "All done.")
        #expect(result.sessionID == "s1")
        #expect(result.usage == Usage(inputTokens: 40, outputTokens: 10))
        #expect(tools.names == ["post_message", "thinking"])
    }

    @Test("A later turn loads the session, ignores the replay, and doesn't send the brief again")
    func loadedSession() async throws {
        let agent = FakeACPAgent { method, _, agent in
            switch method {
            case "initialize": return ["protocolVersion": 1, "agentCapabilities": ["loadSession": true]]
            case "session/load":
                agent.update(["sessionUpdate": "agent_message_chunk", "content": ["type": "text", "text": "OLD"]])
                return [:]
            case "session/prompt":
                agent.update(["sessionUpdate": "agent_message_chunk", "content": ["type": "text", "text": "New."]])
                return ["stopReason": "end_turn"]
            default: return FakeACPAgent.error(ACPError.methodNotFound, "no")
            }
        }
        let result = try await ACPRuntime.drive(agent.connection, agent: .opencode, mcp: mcp,
                                                context: context("opencode:default", session: "s0"), activity: { _ in })
        #expect(agent.methods == ["initialize", "session/load", "session/prompt"])
        #expect(agent.params("session/load")?["sessionId"] == "s0")
        #expect(agent.params("session/prompt")?["prompt"]?[0]?["text"] == "<message>hi</message>")
        #expect(result.finalText == "New.")
        #expect(result.sessionID == "s0")
    }

    @Test("A lost session starts again with the brief in the first prompt; set_model is the fallback for the model")
    func lostSession() async throws {
        let agent = FakeACPAgent { method, _, _ in
            switch method {
            case "initialize": return ["protocolVersion": 1, "agentCapabilities": ["sessionCapabilities": ["resume": [:]]]]
            case "session/resume": return FakeACPAgent.error(-32002, "session not found")
            case "session/new": return ["sessionId": "s2"]
            case "session/set_model": return FakeACPAgent.error(ACPError.methodNotFound, "Method not found")
            case "session/prompt": return ["stopReason": "end_turn"]
            default: return FakeACPAgent.error(ACPError.methodNotFound, "no")
            }
        }
        let result = try await ACPRuntime.drive(agent.connection, agent: .opencode, mcp: mcp,
                                                context: context("opencode:anthropic/claude-sonnet-5-5", session: "gone"), activity: { _ in })
        #expect(agent.methods == ["initialize", "session/resume", "session/new", "session/set_model", "session/prompt"])
        #expect(agent.params("session/new")?["systemPrompt"] == nil)
        #expect(agent.params("session/new")?["_meta"] == nil)
        #expect(agent.params("session/set_model")?["modelId"] == "anthropic/claude-sonnet-5-5")
        let prompt = agent.params("session/prompt")?["prompt"]?[0]?["text"]?.string ?? ""
        #expect(prompt.hasPrefix("<instructions>\nBRIEF\n</instructions>"))
        #expect(prompt.hasSuffix("<message>hi</message>"))
        #expect(result.sessionID == "s2")
    }

    @Test("A custom agent: the model after the agent id is what's asked for")
    func customAgentModel() async throws {
        let agent = FakeACPAgent { method, _, _ in
            switch method {
            case "initialize": return ["protocolVersion": 1]
            case "session/new": return ["sessionId": "s1", "configOptions": [ACPTests.modelOption]]
            case "session/set_config_option": return ["configOptions": []]
            case "session/prompt": return ["stopReason": "end_turn"]
            default: return FakeACPAgent.error(ACPError.methodNotFound, "no")
            }
        }
        let mine = ACPAgent(id: "my-agent", name: "Mine", command: "/usr/local/bin/mine")
        _ = try await ACPRuntime.drive(agent.connection, agent: mine, mcp: mcp,
                                       context: context("acp:my-agent/claude-sonnet-5-5"), activity: { _ in })
        #expect(agent.params("session/set_config_option")?["value"] == "claude-sonnet-5-5")
    }

    @Test("Sign-in, refusal and version errors say what to do")
    func errors() async throws {
        let signIn = FakeACPAgent { method, _, _ in
            method == "initialize" ? ["protocolVersion": 1] : FakeACPAgent.error(ACPError.authRequired, "Authentication required")
        }
        await #expect(throws: RuntimeError.notAvailable("Kiro needs you to sign in. Sign in with `kiro-cli login` in Terminal. (Authentication required)")) {
            try await ACPRuntime.drive(signIn.connection, agent: .kiro, mcp: mcp, context: context("kiro:default"), activity: { _ in })
        }

        let refuses = FakeACPAgent { method, _, _ in
            switch method {
            case "initialize": return ["protocolVersion": 1]
            case "session/new": return ["sessionId": "s1"]
            default: return ["stopReason": "refusal"]
            }
        }
        await #expect(throws: RuntimeError.notAvailable("OpenCode refused to continue this turn.")) {
            try await ACPRuntime.drive(refuses.connection, agent: .opencode, mcp: mcp, context: context("opencode:default"), activity: { _ in })
        }

        let newer = FakeACPAgent { _, _, _ in ["protocolVersion": 2] }
        await #expect(throws: RuntimeError.notAvailable("OpenCode speaks ACP version 2; Meshvy speaks version 1.")) {
            try await ACPRuntime.drive(newer.connection, agent: .opencode, mcp: mcp, context: context("opencode:default"), activity: { _ in })
        }
    }

    @Test("Permission requests: allowed once, except commands when the project doesn't allow them")
    func permissions() async throws {
        let options: JSONValue = [
            ["optionId": "yes", "name": "Allow", "kind": "allow_once"],
            ["optionId": "always", "name": "Always", "kind": "allow_always"],
            ["optionId": "no", "name": "Reject", "kind": "reject_once"],
        ]
        func answer(_ kind: String, allow: Bool) -> JSONValue {
            ACPRuntime.answerPermission(["options": options, "toolCall": ["toolCallId": "t", "kind": .string(kind)]], allowCommands: allow)
        }
        #expect(answer("execute", allow: true) == ["outcome": ["outcome": "selected", "optionId": "yes"]])
        #expect(answer("edit", allow: false) == ["outcome": ["outcome": "selected", "optionId": "yes"]])
        #expect(answer("execute", allow: false) == ["outcome": ["outcome": "selected", "optionId": "no"]])
        #expect(ACPRuntime.answerPermission(["options": [], "toolCall": [:]], allowCommands: true) == ["outcome": ["outcome": "cancelled"]])

        // Through the connection: the agent asks mid-turn and gets an answer.
        let agent = FakeACPAgent { method, _, agent in
            switch method {
            case "initialize": return ["protocolVersion": 1]
            case "session/new": return ["sessionId": "s1"]
            case "session/prompt":
                agent.send(["jsonrpc": "2.0", "id": "perm-1", "method": "session/request_permission",
                            "params": ["sessionId": "s1", "options": options, "toolCall": ["toolCallId": "t", "kind": "execute"]]])
                agent.send(["jsonrpc": "2.0", "id": "fs-1", "method": "fs/read_text_file", "params": ["sessionId": "s1", "path": "/etc/hosts"]])
                return nil
            default: return FakeACPAgent.error(ACPError.methodNotFound, "no")
            }
        }
        let task = Task {
            try await ACPRuntime.drive(agent.connection, agent: .opencode, mcp: mcp,
                                       context: context("opencode:default", allowCommands: false), activity: { _ in })
        }
        for _ in 0..<200 where agent.replies.count < 2 { try await Task.sleep(nanoseconds: 10_000_000) }
        let replies = agent.replies
        #expect(replies.first { $0["id"] == "perm-1" }?["result"]?["outcome"]?["optionId"] == "no")
        #expect(replies.first { $0["id"] == "fs-1" }?["error"]?["code"] == .number(Double(ACPError.methodNotFound)))
        agent.connection.close("done")
        _ = try? await task.value
    }

    @Test("Tool names lose Meshvy's MCP prefix")
    func toolNames() {
        #expect(ACPRuntime.toolName("mcp__meshvy__start_thread") == "start_thread")
        #expect(ACPRuntime.toolName("meshvy_post_message") == "post_message")
        #expect(ACPRuntime.toolName("Read file") == "Read file")
    }

    @Test("A real process: JSON-RPC over the agent's stdin and stdout", .enabled(if: FileManager.default.isExecutableFile(atPath: "/usr/bin/python3")))
    func process() async throws {
        let script = #"""
        import json, sys
        for line in sys.stdin:
            msg = json.loads(line)
            method, mid = msg.get("method"), msg.get("id")
            def reply(result):
                print(json.dumps({"jsonrpc": "2.0", "id": mid, "result": result}), flush=True)
            if method == "initialize":
                reply({"protocolVersion": 1, "agentCapabilities": {}})
            elif method == "session/new":
                reply({"sessionId": "p1"})
            elif method == "session/prompt":
                text = msg["params"]["prompt"][0]["text"]
                upd = {"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": "echo:" + text[-21:]}}
                print(json.dumps({"jsonrpc": "2.0", "method": "session/update", "params": {"sessionId": "p1", "update": upd}}), flush=True)
                reply({"stopReason": "end_turn"})
        """#
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("meshvy-acp-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appendingPathComponent("agent.py").path
        try Data(script.utf8).write(to: URL(fileURLWithPath: path))

        let agent = ACPAgent(id: "echo", name: "Echo", command: "/usr/bin/python3", arguments: ["-u", path])
        let runtime = ACPRuntime(agent: agent, executable: "/usr/bin/python3", mcp: mcp)
        var turn = context("acp:echo")
        turn.folder = folder.path
        let result = try await runtime.runTurn(turn, tools: { _, _ in ToolOutput("") }, activity: { _ in })
        #expect(result.finalText == "echo:<message>hi</message>")
        #expect(result.sessionID == "p1")
    }

    @Test("A custom agent that isn't set up says so")
    func unknownAgent() throws {
        let registry = ACPAgentRegistry([ACPAgent(id: "gone", name: "Gone", command: "/nonexistent/agent")])
        let runtimes = StandardRuntimes(credentials: EnvironmentCredentials(environment: [:]), mcp: mcp, acpAgents: registry)
        #expect(throws: RuntimeError.notAvailable("There is no ACP agent \"nope\". Add it in Settings ▸ Models.")) {
            _ = try runtimes.runtime(for: ModelChoice(spec: "acp:nope/x")!)
        }
        #expect(throws: RuntimeError.notAvailable("Gone's command /nonexistent/agent was not found on this Mac.")) {
            _ = try runtimes.runtime(for: ModelChoice(spec: "acp:gone")!)
        }
    }

    @Test("The catalog lists each agent's models once it has asked, keeping its default")
    func catalog() {
        var catalog = ModelCatalog()
        #expect(catalog.models(for: .kiro).map(\.choice.spec) == ["kiro:default"])
        catalog.replaceACP(.opencode, with: [("anthropic/claude-sonnet-5-5", "Claude Sonnet 5.5"), ("openai/gpt-6.2-sol", "GPT-6.2 Sol")])
        #expect(catalog.models(for: .opencode).map(\.choice.spec) == ["opencode:default", "opencode:anthropic/claude-sonnet-5-5", "opencode:openai/gpt-6.2-sol"])
        #expect(catalog.models(for: .opencode)[2].choice.provider == .openai)
        catalog.replaceACP(.opencode, with: [("openai/gpt-6.2-sol", "GPT-6.2 Sol")])
        #expect(catalog.models(for: .opencode).count == 2)

        catalog.setCustomACPAgents([ACPAgent(id: "mine", name: "Mine", command: "mine")])
        catalog.replaceACP(.acp, agent: "mine", with: [("fast", "Fast")])
        #expect(catalog.models(for: .acp).map(\.choice.spec) == ["acp:mine", "acp:mine/fast"])
        #expect(catalog.model(ModelChoice(spec: "acp:mine/fast")!) != nil)
        catalog.setCustomACPAgents([])
        #expect(catalog.models(for: .acp).isEmpty)
    }
}

/// Collects the activity a turn reports.
final class ToolLog: @unchecked Sendable {
    private let lock = NSLock()
    private var _names: [String] = []
    var names: [String] { lock.withLock { _names } }

    var record: @Sendable (RuntimeActivity) -> Void {
        { [self] activity in
            lock.withLock {
                switch activity {
                case .thinking: _names.append("thinking")
                case .tool(let name, _): _names.append(name)
                }
            }
        }
    }
}
