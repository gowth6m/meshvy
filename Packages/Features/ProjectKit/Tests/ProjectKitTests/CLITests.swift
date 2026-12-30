import Foundation
import Testing

@testable import ProjectKit

@Suite("CLI runtimes and the tool bridge")
struct CLITests {
    let mcp = MCPLaunch(executable: "/Applications/OpenConvoy.app/Contents/MacOS/OpenConvoy", socket: "/tmp/openconvoy-501/p_1.sock")

    func context(session: String? = nil, model: ModelChoice, folder: String? = nil,
                 mode: PermissionMode = .fullAccess) -> TurnContext {
        TurnContext(system: "BRIEF", history: [], input: "<message>hi</message>", tools: [], model: model,
                    sessionID: session, folder: folder, conversationID: "t_abc", permissionMode: mode)
    }

    @Test("Claude Code: headless, the brief appended, OpenConvoy's MCP server allowed, resumed by session")
    func claudeArguments() throws {
        let runtime = ClaudeCodeRuntime(executable: "/bin/claude", mcp: mcp)
        let model = ModelChoice(spec: "claude-code:claude-opus-5-5@high")!
        let arguments = try runtime.arguments(context(session: "s-1", model: model))
        #expect(arguments.starts(with: ["-p", "<message>hi</message>", "--output-format", "stream-json", "--verbose"]))
        #expect(arguments.contains("--append-system-prompt"))
        #expect(arguments.suffix(4) == ["--effort", "high", "--resume", "s-1"])
        let config = try #require(arguments.firstIndex(of: "--mcp-config").map { JSONValue.parse(arguments[$0 + 1]) } ?? nil)
        #expect(config["mcpServers"]?["openconvoy"]?["args"] == ["mcp", "--socket", "/tmp/openconvoy-501/p_1.sock", "--conversation", "t_abc", "--role", "thread"])
    }

    @Test("Claude Code: reads the session, tool activity, the result and usage")
    func claudeEvents() {
        var turn = CLITurn()
        var tools: [String] = []
        let lines = [
            #"{"type":"system","subtype":"init","session_id":"s-9"}"#,
            #"{"type":"assistant","message":{"content":[{"type":"tool_use","name":"mcp__openconvoy__post_message","input":{"text":"Done"}}]}}"#,
            #"{"type":"result","subtype":"success","result":"All done.","session_id":"s-9","usage":{"input_tokens":40,"output_tokens":7}}"#,
        ]
        for line in lines {
            ClaudeCodeRuntime.read(JSONValue.parse(line)!, into: &turn) { if case .tool(let name, _) = $0 { tools.append(name) } }
        }
        #expect(turn.sessionID == "s-9")
        #expect(turn.lastText == "All done.")
        #expect(turn.finished)
        #expect(turn.usage == Usage(inputTokens: 40, outputTokens: 7))
        #expect(tools == ["post_message"])
    }

    @Test("Codex: options before resume, the MCP server as TOML overrides, the brief only on the first turn")
    func codexArguments() throws {
        let runtime = CodexRuntime(executable: "/bin/codex", mcp: mcp)
        let model = ModelChoice(spec: "codex:gpt-6.2-sol@max")!
        let first = try runtime.arguments(context(model: model))
        #expect(first.contains(#"mcp_servers.openconvoy.command="/Applications/OpenConvoy.app/Contents/MacOS/OpenConvoy""#))
        #expect(first.contains(#"model_reasoning_effort="xhigh""#))
        #expect(first.last?.contains("BRIEF") == true)
        #expect(!first.contains("resume"))

        let next = try runtime.arguments(context(session: "th-1", model: model))
        #expect(Array(next.suffix(3)) == ["resume", "th-1", "<message>hi</message>"])
    }

    @Test("Codex: reads the thread id, the last agent message, usage and failure")
    func codexEvents() {
        var turn = CLITurn()
        for line in [
            #"{"type":"thread.started","thread_id":"th-7"}"#,
            #"{"type":"item.completed","item":{"id":"i1","type":"agent_message","text":"Fixed it."}}"#,
            #"{"type":"turn.completed","usage":{"input_tokens":100,"cached_input_tokens":90,"output_tokens":12}}"#,
        ] {
            CodexRuntime.read(JSONValue.parse(line)!, into: &turn) { _ in }
        }
        #expect(turn.sessionID == "th-7")
        #expect(turn.lastText == "Fixed it.")
        #expect(turn.usage.outputTokens == 12)
        #expect(turn.error == nil)

        CodexRuntime.read(JSONValue.parse(#"{"type":"turn.failed","error":{"message":"quota"}}"#)!, into: &turn) { _ in }
        #expect(turn.error == "quota")
    }

    @Test("Antigravity: the MCP server goes into the folder's config, next to servers already there")
    func antigravityConfig() throws {
        let folder = temporaryFolder()
        try FileManager.default.createDirectory(atPath: folder + "/.agents", withIntermediateDirectories: true)
        try Data(#"{"mcpServers":{"mine":{"command":"x"}}}"#.utf8).write(to: URL(fileURLWithPath: folder + "/.agents/mcp_config.json"))
        let runtime = AntigravityRuntime(executable: "/bin/agy", mcp: mcp)
        let arguments = try runtime.arguments(context(model: ModelChoice(spec: "agy:gemini-4")!, folder: folder))
        #expect(arguments.contains("--dangerously-skip-permissions"))
        let config = try #require(JSONValue.parse(try Data(contentsOf: URL(fileURLWithPath: folder + "/.agents/mcp_config.json"))))
        #expect(config["mcpServers"]?["mine"] != nil)
        #expect(config["mcpServers"]?["openconvoy"]?["command"] == .string(mcp.executable))
    }

    @Test("Antigravity: streamed text, the conversation id and an error status")
    func antigravityEvents() {
        var turn = CLITurn()
        for line in [
            #"{"type":"init","session_id":"c-1","model":"gemini-4"}"#,
            #"{"type":"message","role":"assistant","content":"Hel","delta":true}"#,
            #"{"type":"message","role":"assistant","content":"lo","delta":true}"#,
            #"{"type":"result","status":"SUCCESS","usage":{"input_tokens":3,"output_tokens":2}}"#,
        ] {
            AntigravityRuntime.read(JSONValue.parse(line)!, into: &turn) { _ in }
        }
        #expect(turn.sessionID == "c-1")
        #expect(turn.lastText == "Hello")
        #expect(turn.finished)
        AntigravityRuntime.read(JSONValue.parse(#"{"status":"ERROR","error":{"message":"not signed in"}}"#)!, into: &turn) { _ in }
        #expect(turn.error == "not signed in")
    }

    @Test("Grok Build: headless with the brief as rules, the MCP server in the folder's config, resumed by session")
    func grokArguments() throws {
        let folder = temporaryFolder()
        try FileManager.default.createDirectory(atPath: folder + "/.grok", withIntermediateDirectories: true)
        try Data("[ui]\npermission_mode = \"ask\"\n\n[mcp_servers.openconvoy]\ncommand = \"old\"\nargs = []\n\n[mcp_servers.mine]\ncommand = \"x\"\n".utf8)
            .write(to: URL(fileURLWithPath: folder + "/.grok/config.toml"))
        let runtime = GrokBuildRuntime(executable: "/bin/grok", mcp: mcp)
        let arguments = try runtime.arguments(context(session: "s-9", model: ModelChoice(spec: "grok:grok-4.7")!, folder: folder))
        #expect(arguments.starts(with: ["-p", "<message>hi</message>", "--output-format", "streaming-json", "-m", "grok-4.7", "--rules", "BRIEF"]))
        #expect(arguments.contains("--always-approve"))
        #expect(Array(arguments.suffix(2)) == ["--resume", "s-9"])

        let config = String(decoding: try Data(contentsOf: URL(fileURLWithPath: folder + "/.grok/config.toml")), as: UTF8.self)
        #expect(config.contains("permission_mode = \"ask\""))
        #expect(config.contains("[mcp_servers.mine]"))
        #expect(!config.contains("\"old\""))
        #expect(config.components(separatedBy: "[mcp_servers.openconvoy]").count == 2)
        #expect(config.contains("command = \"\(mcp.executable)\""))
        #expect(config.contains("\"--conversation\""))
    }

    @Test("Grok Build: text after the last tool call, the session id and usage from the end event, errors")
    func grokEvents() {
        var turn = CLITurn()
        var tools: [String] = []
        for line in [
            #"{"type":"text","data":"Let me look. "}"#,
            #"{"type":"tool_call","data":{"title":"openconvoy__post_message","rawInput":{"text":"Started"}}}"#,
            #"{"type":"text","data":"Here's "}"#,
            #"{"type":"text","data":"a summary"}"#,
            #"{"type":"end","stopReason":"end_turn","sessionId":"abc123","usage":{"input_tokens":10,"output_tokens":4}}"#,
        ] {
            GrokBuildRuntime.read(JSONValue.parse(line)!, into: &turn) { if case .tool(let name, _) = $0 { tools.append(name) } }
        }
        #expect(tools == ["post_message"])
        #expect(turn.lastText == "Here's a summary")
        #expect(turn.sessionID == "abc123")
        #expect(turn.usage == Usage(inputTokens: 10, outputTokens: 4))
        #expect(turn.finished)
        GrokBuildRuntime.read(JSONValue.parse(#"{"type":"error","message":"not signed in"}"#)!, into: &turn) { _ in }
        #expect(turn.error == "not signed in")
    }

    @Test("a CLI turn runs the process and reads its stream")
    func runsTheProcess() async throws {
        let folder = temporaryFolder()
        let script = folder + "/fake-claude"
        try Data("""
        #!/bin/sh
        echo '{"type":"system","subtype":"init","session_id":"s-42"}'
        echo '{"type":"result","subtype":"success","result":"Hello from the CLI.","usage":{"input_tokens":1,"output_tokens":1}}'
        """.utf8).write(to: URL(fileURLWithPath: script))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script)

        let runtime = ClaudeCodeRuntime(executable: script, mcp: mcp)
        let result = try await runtime.runTurn(context(model: ModelChoice(spec: "claude:claude-haiku-5-5")!, folder: folder), tools: { _, _ in ToolOutput("") }, activity: { _ in })
        #expect(result.finalText == "Hello from the CLI.")
        #expect(result.sessionID == "s-42")
    }

    @Test("a CLI that fails says why")
    func failingProcess() async throws {
        let runtime = ClaudeCodeRuntime(executable: "/bin/sh", mcp: mcp)
        var context = context(model: ModelChoice(spec: "claude:x")!)
        context.input = "ignored"
        await #expect(throws: RuntimeError.self) {
            // `sh -p <file>` with a file that doesn't exist exits non-zero.
            _ = try await runtime.runTurn(context, tools: { _, _ in ToolOutput("") }, activity: { _ in })
        }
    }

    @Test("OpenConvoy mcp answers initialize, lists the role's tools and forwards calls")
    func mcpServer() throws {
        var server = MCPServer(socket: "/unused", conversation: "t_1", role: .thread)
        server.call = { request in ToolOutput("\(request.conversation) \(request.name) \(request.input["text"]?.string ?? "")") }

        let initialize = try #require(server.handle(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}"#))
        #expect(JSONValue.parse(initialize)?["result"]?["serverInfo"]?["name"] == "openconvoy")
        #expect(server.handle(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#) == nil)

        let list = try #require(server.handle(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#).flatMap(JSONValue.parse))
        let names = list["result"]?["tools"]?.array?.compactMap { $0["name"]?.string } ?? []
        #expect(names.contains("update_checklist"))
        #expect(!names.contains("start_thread"))

        let call = try #require(server.handle(#"{"jsonrpc":"2.0","id":"x","method":"tools/call","params":{"name":"post_message","arguments":{"text":"hi"}}}"#).flatMap(JSONValue.parse))
        #expect(call["id"] == "x")
        #expect(call["result"]?["content"]?[0]?["text"] == "t_1 post_message hi")

        let unknown = try #require(server.handle(#"{"jsonrpc":"2.0","id":3,"method":"resources/list"}"#).flatMap(JSONValue.parse))
        #expect(unknown["error"]?["code"] == -32601)

        #expect(MCPServer(arguments: ["OpenConvoy", "mcp", "--socket", "/s", "--conversation", "coordinator", "--role", "coordinator"])?.role == .coordinator)
        #expect(MCPServer(arguments: ["OpenConvoy"]) == nil)
    }

    @Test("a call over the socket reaches the engine and changes the project")
    func bridge() async throws {
        let folder = temporaryFolder()
        let engine = ProjectEngine(
            state: ProjectState(settings: ProjectSettings(name: "P", coordinatorModel: .api(.local, "m"), threadModel: .api(.local, "m"))),
            runtimes: ScriptedRuntimes(clients: [:]),
            memory: MemoryStore(folder: folder + "/memory")
        )
        let path = "/tmp/openconvoy-test-\(UUID().uuidString.prefix(8)).sock"
        let server = try engine.startBridge(at: path)
        defer { server.stop() }

        let output = await Task.detached {
            ToolBridge.call(socket: path, ToolBridge.Request(conversation: "coordinator", name: "post_message",
                                                             input: ["text": "Hello over the bridge", "update_type": "progress"]))
        }.value
        #expect(output == ToolOutput("Posted."))
        #expect(await engine.state.coordinator.messages.last?.text == "Hello over the bridge")

        let missing = await Task.detached {
            ToolBridge.call(socket: path + ".none", ToolBridge.Request(conversation: "c", name: "x", input: [:]))
        }.value
        #expect(missing.isError)
    }
}
