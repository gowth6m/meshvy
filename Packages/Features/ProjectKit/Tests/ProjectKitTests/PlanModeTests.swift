import Foundation
import Testing

@testable import ProjectKit

@Suite("Plan mode")
struct PlanModeTests {
    static let claude = ModelChoice.api(.anthropic, "claude-opus-5-5")
    static let gemini = ModelChoice.api(.google, "gemini-3.1-pro")

    func makeEngine(thread: LLMClient, planFirst: Bool = true, folder: String = temporaryFolder()) -> ProjectEngine {
        let settings = ProjectSettings(
            name: "Shop",
            folders: [folder],
            coordinatorModel: Self.claude,
            threadModel: Self.gemini,
            planFirst: planFirst
        )
        return ProjectEngine(
            state: ProjectState(settings: settings),
            runtimes: ScriptedRuntimes(clients: [
                Self.claude.spec: ScriptedClient { _ in .assistant("") },
                Self.gemini.spec: thread,
            ]),
            memory: MemoryStore(folder: folder + "/.memory")
        )
    }

    /// A thread that tries to write a file, then posts its plan; once
    /// approved it writes the file and reports.
    final class Planner: @unchecked Sendable {
        let folder: String
        private let lock = NSLock()
        private var _writeResults: [String] = []
        var writeResults: [String] { lock.withLock { _writeResults } }

        init(folder: String) { self.folder = folder }

        lazy var client = ScriptedClient { [unowned self] request in
            let results = request.lastResults
            if request.lastWake.contains("Approved your plan") || request.lastWake.contains("turned plan mode off") {
                if !request.afterTool { return call("write_file", ["path": "notes.txt", "content": "done"]) }
                if results.contains("Posted.") { return .assistant("") }
                return call("post_message", ["text": "Done.", "update_type": "result"])
            }
            if !request.afterTool { return call("write_file", ["path": "notes.txt", "content": "too early"]) }
            if let first = results.first, first.contains("Plan mode is on") {
                lock.withLock { _writeResults.append(first) }
                return call("submit_plan", ["plan": "1. Write notes.txt", "summary": "Write the notes"])
            }
            return .assistant("")
        }
    }

    @Test("a thread in plan mode can only look, posts its plan as a card, and changes files once it is approved")
    func approve() async throws {
        let folder = temporaryFolder()
        let planner = Planner(folder: folder)
        let engine = makeEngine(thread: planner.client, folder: folder)
        let id = try await engine.personStartsThread("Write the notes")
        await engine.waitUntilIdle()

        // The first turn saw only read tools, its write was refused, and the
        // plan is a card waiting on the person.
        let firstTools = Set(planner.client.requests.first?.tools.map(\.name) ?? [])
        #expect(firstTools.contains("read_file"))
        #expect(firstTools.contains("submit_plan"))
        #expect(!firstTools.contains("write_file"))
        #expect(!firstTools.contains("open_pull_request"))
        #expect(planner.client.requests.first?.system.contains("Plan mode is on") == true)
        #expect(planner.writeResults.first?.contains("Plan mode is on") == true)
        #expect(!FileManager.default.fileExists(atPath: folder + "/notes.txt"))

        var thread = try #require(await engine.state.conversation(id))
        #expect(thread.planning)
        let card = try #require(thread.pendingDecision)
        #expect(card.decision?.plan == "1. Write notes.txt")
        #expect(card.decision?.question == "Write the notes")
        #expect(card.decision?.options.map(\.label) == ["Approve", "Change"])
        #expect(await engine.threadState(id) == .waitingOnYou)

        await engine.answer(decision: card.id, in: id, option: 0)
        await engine.waitUntilIdle()

        thread = try #require(await engine.state.conversation(id))
        #expect(!thread.planning)
        #expect(thread.messages.last?.text == "Done.")
        #expect(FileManager.default.fileExists(atPath: folder + "/notes.txt"))
        let lastTools = Set(planner.client.requests.last?.tools.map(\.name) ?? [])
        #expect(lastTools.contains("write_file"))
    }

    @Test("Change keeps plan mode on and waits for the person to say what")
    func change() async throws {
        let folder = temporaryFolder()
        let planner = Planner(folder: folder)
        let engine = makeEngine(thread: planner.client, folder: folder)
        let id = try await engine.personStartsThread("Write the notes")
        await engine.waitUntilIdle()
        let card = try #require(await engine.state.conversation(id)?.pendingDecision)
        let turns = planner.client.requests.count

        await engine.answer(decision: card.id, in: id, option: 1)
        await engine.waitUntilIdle()

        let thread = try #require(await engine.state.conversation(id))
        #expect(thread.planning)
        #expect(thread.pendingDecision == nil)
        #expect(planner.client.requests.count == turns)
        #expect(thread.messages.last?.author.kind == .system)
    }

    @Test("writing back while a plan waits closes the card as Change")
    func writeBack() async throws {
        let folder = temporaryFolder()
        let planner = Planner(folder: folder)
        let engine = makeEngine(thread: planner.client, folder: folder)
        let id = try await engine.personStartsThread("Write the notes")
        await engine.waitUntilIdle()
        let card = try #require(await engine.state.conversation(id)?.pendingDecision)

        await engine.personSays("Use notes.md instead", in: id)
        await engine.waitUntilIdle()

        let thread = try #require(await engine.state.conversation(id))
        #expect(thread.messages.first { $0.id == card.id }?.decision?.chosen == 1)
        #expect(thread.planning)
    }

    @Test("turning plan mode off while a plan waits approves it")
    func turnOff() async throws {
        let folder = temporaryFolder()
        let planner = Planner(folder: folder)
        let engine = makeEngine(thread: planner.client, folder: folder)
        let id = try await engine.personStartsThread("Write the notes")
        await engine.waitUntilIdle()
        let card = try #require(await engine.state.conversation(id)?.pendingDecision)

        await engine.setPlanning(false, for: id)
        await engine.waitUntilIdle()

        let thread = try #require(await engine.state.conversation(id))
        #expect(!thread.planning)
        #expect(thread.messages.first { $0.id == card.id }?.decision?.chosen == 0)
        #expect(FileManager.default.fileExists(atPath: folder + "/notes.txt"))
    }

    @Test("threads follow the project setting unless the coordinator or person says otherwise")
    func defaults() async throws {
        let quiet = ScriptedClient { _ in .assistant("") }
        let off = makeEngine(thread: quiet, planFirst: false)
        let plain = try await off.personStartsThread("A")
        let planned = try await off.personStartsThread("B", planFirst: true)
        #expect(await off.state.conversation(plain)?.planning == false)
        #expect(await off.state.conversation(planned)?.planning == true)

        let on = makeEngine(thread: quiet, planFirst: true)
        _ = await on.handleTool("start_thread", ["title": "Fix typo", "task": "Fix it", "plan_first": false], from: Conversation.coordinatorID)
        _ = await on.handleTool("start_thread", ["title": "Big refactor", "task": "Do it"], from: Conversation.coordinatorID)
        let threads = await on.state.threads
        #expect(threads.first { $0.title == "Fix typo" }?.planning == false)
        #expect(threads.first { $0.title == "Big refactor" }?.planning == true)
        await on.waitUntilIdle()
        await off.waitUntilIdle()
    }

    @Test("pull requests are refused in plan mode")
    func noPullRequests() async throws {
        let engine = makeEngine(thread: ScriptedClient { _ in .assistant("") })
        let id = try await engine.personStartsThread("A")
        await engine.waitUntilIdle()
        let output = await engine.handleTool("open_pull_request", ["title": "x", "body": "y"], from: id)
        #expect(output.isError)
        #expect(output.text.contains("Plan mode is on"))
        let merge = await engine.handleTool("merge_pull_request", [:], from: id)
        #expect(merge.text.contains("Plan mode is on"))
    }

    @Test("plan mode settles from old saves as off")
    func decoding() throws {
        let json = #"{"id":"t_1","title":"Old","model":{"runtime":"api","provider":"anthropic","model":"claude-opus-5-5"}}"#
        let thread = try JSONDecoder().decode(Conversation.self, from: Data(json.utf8))
        #expect(!thread.planning)
        let settings = try JSONDecoder().decode(ProjectSettings.self, from: Data(#"{"name":"P"}"#.utf8))
        #expect(!settings.planFirst)
    }
}

@Suite("Plan mode in CLI runtimes")
struct PlanModeCLITests {
    let mcp = MCPLaunch(executable: "/Applications/OpenConvoy.app/Contents/MacOS/OpenConvoy", socket: "/tmp/openconvoy-501/p_1.sock")

    func context(_ model: String, folder: String? = nil) -> TurnContext {
        TurnContext(system: "BRIEF", history: [], input: "<message>hi</message>", tools: [], model: ModelChoice(spec: model)!,
                    folder: folder, conversationID: "t_abc", permissionMode: .fullAccess, planning: true)
    }

    @Test("each CLI gets its own read-only or plan mode, never its skip-permissions flag")
    func arguments() throws {
        let claude = try ClaudeCodeRuntime(executable: "/bin/claude", mcp: mcp).arguments(context("claude-code:claude-opus-5-5"))
        let mode = try #require(claude.firstIndex(of: "--permission-mode"))
        #expect(claude[mode + 1] == "plan")
        #expect(claude.contains("ExitPlanMode"))
        #expect(!claude.contains("bypassPermissions"))

        let codex = try CodexRuntime(executable: "/bin/codex", mcp: mcp).arguments(context("codex:gpt-6.2-sol"))
        let sandbox = try #require(codex.firstIndex(of: "--sandbox"))
        #expect(codex[sandbox + 1] == "read-only")

        let agy = try AntigravityRuntime(executable: "/bin/agy", mcp: mcp).arguments(context("agy:gemini-4", folder: temporaryFolder()))
        #expect(agy.contains("plan"))
        #expect(!agy.contains("--dangerously-skip-permissions"))

        let grok = try GrokBuildRuntime(executable: "/bin/grok", mcp: mcp).arguments(context("grok:grok-4.7", folder: temporaryFolder()))
        #expect(grok.contains("--tools"))
        #expect(!grok.contains("--always-approve"))
    }
}
