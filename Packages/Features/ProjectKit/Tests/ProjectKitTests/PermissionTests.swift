import Foundation
import Testing

@testable import ProjectKit

@Suite("Permission modes and approval cards")
struct PermissionTests {
    static let claude = ModelChoice.api(.anthropic, "claude-opus-5-5")
    static let gemini = ModelChoice.api(.google, "gemini-3.1-pro")

    func makeEngine(thread: LLMClient, mode: PermissionMode, folder: String = temporaryFolder()) -> ProjectEngine {
        let settings = ProjectSettings(name: "Shop", folders: [folder], coordinatorModel: Self.claude,
                                       threadModel: Self.gemini, permissionMode: mode)
        return ProjectEngine(
            state: ProjectState(settings: settings),
            runtimes: ScriptedRuntimes(clients: [Self.gemini.spec: thread,
                                                 Self.claude.spec: ScriptedClient { _ in .assistant("") }]),
            memory: MemoryStore(folder: folder + "/.memory")
        )
    }

    /// Waits for a card to go up in a thread while its turn runs.
    func approvalCard(_ engine: ProjectEngine, in id: String) async throws -> ChatMessage {
        for _ in 0..<400 {
            if let card = await engine.state.conversation(id)?.pendingApproval { return card }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        throw CancellationError()
    }

    /// A thread that writes a file, then runs `echo approved`, then reports
    /// what the command said.
    func editThenCommand() -> ScriptedClient {
        ScriptedClient { request in
            if !request.afterTool { return call("write_file", ["path": "a.txt", "content": "hi"]) }
            if request.lastResults.first?.hasPrefix("Wrote") == true {
                return call("run_command", ["command": "echo approved"])
            }
            if let result = request.lastResults.first, !result.hasPrefix("Posted") {
                return call("post_message", ["text": .string("Command said: \(result)"), "update_type": "result"])
            }
            return .assistant("")
        }
    }

    // MARK: Values

    @Test("old projects keep what they did; new projects auto-accept edits")
    func migration() throws {
        func decode(_ json: String) throws -> ProjectSettings {
            try JSONDecoder().decode(ProjectSettings.self, from: Data(json.utf8))
        }
        #expect(try decode(#"{"name":"A"}"#).permissionMode == .fullAccess)
        #expect(try decode(#"{"name":"A","allowCommands":false}"#).permissionMode == .acceptEdits)
        #expect(try decode(#"{"name":"A","allowCommands":true,"permissionMode":"supervised"}"#).permissionMode == .supervised)
        #expect(ProjectSettings(name: "New", coordinatorModel: Self.claude, threadModel: Self.claude).permissionMode == .acceptEdits)

        let saved = try JSONEncoder().encode(ProjectSettings(name: "S", coordinatorModel: Self.claude,
                                                            threadModel: Self.claude, permissionMode: .supervised))
        #expect(try JSONDecoder().decode(ProjectSettings.self, from: saved).permissionMode == .supervised)
    }

    @Test("tools are sorted into reads, edits and commands for every runtime's names")
    func kinds() {
        #expect(ToolKind(tool: "read_file") == .read)
        #expect(ToolKind(tool: "Grep") == .read)
        #expect(ToolKind(tool: "Edit") == .edit)
        #expect(ToolKind(tool: "write_file") == .edit)
        #expect(ToolKind(tool: "Bash") == .command)
        #expect(ToolKind(tool: "run_command") == .command)
        #expect(ToolKind(tool: "WebFetch") == .other)

        #expect(PermissionMode.supervised.allows(.read))
        #expect(!PermissionMode.supervised.allows(.edit))
        #expect(PermissionMode.acceptEdits.allows(.edit))
        #expect(!PermissionMode.acceptEdits.allows(.command))
        #expect(!PermissionMode.acceptEdits.allows(.other))
        #expect(PermissionMode.fullAccess.allows(.command))
    }

    @Test("an approval card shows the command, or the edit as a diff")
    func cards() {
        let command = ToolApproval.make(tool: "Bash", input: ["command": "rm -rf build"])
        #expect(command.kind == .command)
        #expect(command.summary == "rm -rf build")
        #expect(command.question == "Allow this command?")

        let edit = ToolApproval.make(tool: "Edit", input: ["file_path": "/repo/App.swift", "old_string": "a", "new_string": "b"])
        #expect(edit.question == "Allow editing App.swift?")
        #expect(edit.detail == "- a\n+ b")

        let decision = command.decision(mode: .acceptEdits)
        #expect(decision.options.map(\.label) == ["Allow", "Allow and switch to Full access", "Deny"])
        #expect(decision.approval == command)
    }

    // MARK: API threads

    @Test("auto-accept edits: the edit runs, the command waits on a card until the person allows it")
    func allowOnce() async throws {
        let engine = makeEngine(thread: editThenCommand(), mode: .acceptEdits)
        let id = try await engine.personStartsThread("Make a.txt and echo")

        let card = try await approvalCard(engine, in: id)
        #expect(card.decision?.approval?.summary == "echo approved")
        #expect(await engine.threadState(id) == .waitingOnYou)
        #expect(await engine.isRunning(id))

        await engine.answer(decision: card.id, in: id, option: ToolApproval.Answer.allow.rawValue)
        await engine.waitUntilIdle()

        let thread = try #require(await engine.state.conversation(id))
        #expect(thread.messages.last?.text.contains("approved") == true)
        #expect(thread.messages.first { $0.id == card.id }?.decision?.chosen == 0)
        #expect(thread.permissionMode == nil)
        #expect(await engine.threadState(id) == .idle)
    }

    @Test("a denied command comes back to the model as an error, and the turn goes on")
    func deny() async throws {
        let engine = makeEngine(thread: editThenCommand(), mode: .acceptEdits)
        let id = try await engine.personStartsThread("Make a.txt and echo")
        let card = try await approvalCard(engine, in: id)
        await engine.answer(decision: card.id, in: id, option: ToolApproval.Answer.deny.rawValue)
        await engine.waitUntilIdle()
        let last = await engine.state.conversation(id)?.messages.last?.text ?? ""
        #expect(last.contains("denied"))
        #expect(!last.contains("approved\n"))
    }

    @Test("supervised asks for the edit too; Allow and switch raises the thread's own mode")
    func allowAlways() async throws {
        let engine = makeEngine(thread: editThenCommand(), mode: .supervised)
        let id = try await engine.personStartsThread("Make a.txt and echo")

        let edit = try await approvalCard(engine, in: id)
        #expect(edit.decision?.approval?.kind == .edit)
        await engine.answer(decision: edit.id, in: id, option: ToolApproval.Answer.allowAlways.rawValue)
        #expect(await engine.state.conversation(id)?.permissionMode == .acceptEdits)

        // The command still asks: Auto-accept edits doesn't cover it.
        let command = try await approvalCard(engine, in: id)
        #expect(command.decision?.approval?.kind == .command)
        // Switching the thread to Full access lets the waiting command go.
        await engine.setPermissionMode(.fullAccess, for: id)
        await engine.waitUntilIdle()

        let thread = try #require(await engine.state.conversation(id))
        #expect(thread.messages.first { $0.id == command.id }?.decision?.chosen == 0)
        #expect(thread.messages.last?.text.contains("approved") == true)
        // The project keeps its own mode.
        #expect(await engine.state.settings.permissionMode == .supervised)
    }

    @Test("full access never asks")
    func fullAccess() async throws {
        let engine = makeEngine(thread: editThenCommand(), mode: .fullAccess)
        let id = try await engine.personStartsThread("Make a.txt and echo")
        await engine.waitUntilIdle()
        let thread = try #require(await engine.state.conversation(id))
        #expect(!thread.messages.contains { $0.decision?.approval != nil })
        #expect(thread.messages.last?.text.contains("approved") == true)
    }

    @Test("stopping a turn that waits on a card ends it, and the card says it expired")
    func stopWhileWaiting() async throws {
        let engine = makeEngine(thread: editThenCommand(), mode: .acceptEdits)
        let id = try await engine.personStartsThread("Make a.txt and echo")
        let card = try await approvalCard(engine, in: id)
        await engine.stop(id)
        await engine.waitUntilIdle()
        let thread = try #require(await engine.state.conversation(id))
        let decision = try #require(thread.messages.first { $0.id == card.id }?.decision)
        #expect(decision.approval?.expired == true)
        #expect(thread.pendingDecision == nil)
        #expect(await engine.threadState(id) != .waitingOnYou)
    }

    @Test("approval cards left from an earlier run are expired when the project opens")
    func expiredOnLoad() {
        var state = ProjectState(settings: ProjectSettings(name: "A", coordinatorModel: Self.claude, threadModel: Self.claude))
        let approval = ToolApproval.make(tool: "Bash", input: ["command": "ls"])
        state.coordinator.messages.append(ChatMessage(author: .system, kind: .decision, text: "?",
                                                      decision: approval.decision(mode: .supervised)))
        let loaded = ProjectEngine.expiringApprovals(state, keep: [])
        #expect(loaded.coordinator.pendingDecision == nil)
        #expect(loaded.coordinator.messages.last?.decision?.approval?.expired == true)
    }

    // MARK: Claude Code's prompt tool

    @Test("Claude Code's permission prompts: allowed kinds pass at once, others wait and can be denied")
    func promptTool() async throws {
        let engine = makeEngine(thread: ScriptedClient { _ in .assistant("") }, mode: .acceptEdits)
        let id = Conversation.coordinatorID

        let edit = await engine.handleTool(MCPServer.permissionTool,
                                           ["tool_name": "Edit", "input": ["file_path": "a.swift"]], from: id)
        #expect(JSONValue.parse(edit.text)?["behavior"] == "allow")
        #expect(JSONValue.parse(edit.text)?["updatedInput"]?["file_path"] == "a.swift")

        async let answer = engine.handleTool(MCPServer.permissionTool,
                                             ["tool_name": "Bash", "input": ["command": "make"]], from: id)
        let card = try await approvalCard(engine, in: id)
        #expect(card.decision?.approval?.summary == "make")
        await engine.answer(decision: card.id, in: id, option: ToolApproval.Answer.deny.rawValue)
        let result = await answer
        #expect(JSONValue.parse(result.text)?["behavior"] == "deny")
        #expect(!result.isError)
    }

    // MARK: CLI flags

    func context(_ mode: PermissionMode) -> TurnContext {
        TurnContext(system: "B", history: [], input: "hi", tools: [], model: Self.claude, conversationID: "t_1",
                    permissionMode: mode)
    }

    let mcp = MCPLaunch(executable: "/Applications/OpenConvoy.app/Contents/MacOS/OpenConvoy", socket: "/tmp/m.sock")

    @Test("each mode maps onto Claude Code's and Codex's own flags")
    func cliFlags() throws {
        let claude = ClaudeCodeRuntime(executable: "/bin/claude", mcp: mcp)
        let full = try claude.arguments(context(.fullAccess))
        #expect(full.contains("bypassPermissions"))
        #expect(!full.contains("--permission-prompt-tool"))
        let edits = try claude.arguments(context(.acceptEdits))
        #expect(edits.contains("acceptEdits"))
        #expect(edits.contains("mcp__openconvoy__permission_prompt"))
        let supervised = try claude.arguments(context(.supervised))
        #expect(supervised[supervised.firstIndex(of: "--permission-mode")! + 1] == "default")
        let config = try #require(JSONValue.parse(edits[edits.firstIndex(of: "--mcp-config")! + 1]))
        #expect(config["mcpServers"]?["openconvoy"]?["timeout"]?.int == MCPServer.approvalTimeout * 1000)

        let codex = CodexRuntime(executable: "/bin/codex", mcp: mcp)
        #expect(try codex.arguments(context(.supervised)).contains("read-only"))
        #expect(try codex.arguments(context(.acceptEdits)).contains("workspace-write"))
        #expect(try codex.arguments(context(.fullAccess)).contains("sandbox_workspace_write.network_access=true"))
    }

    @Test("the MCP server lists the prompt tool for Claude Code")
    func mcpListsPromptTool() {
        var server = MCPServer(socket: "/tmp/none.sock", conversation: "t_1", role: .thread)
        server.call = { _ in ToolOutput("{}") }
        let reply = server.handle(#"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#) ?? ""
        #expect(reply.contains("permission_prompt"))
    }
}
