import Foundation
import Testing

@testable import ProjectKit

@Suite("Project engine")
struct EngineTests {
    static let claude = ModelChoice.api(.anthropic, "claude-opus-5-5")
    static let gemini = ModelChoice.api(.google, "gemini-3.1-pro")
    static let deepseek = ModelChoice.api(.openrouter, "deepseek/deepseek-v4.1")

    func makeEngine(clients: [ModelChoice: LLMClient], folder: String = temporaryFolder()) -> ProjectEngine {
        let settings = ProjectSettings(
            name: "Shop",
            instructions: "Branch from main.",
            folders: [folder],
            coordinatorModel: Self.claude,
            threadModel: Self.gemini,
            allowedThreadModels: [Self.deepseek]
        )
        return ProjectEngine(
            state: ProjectState(settings: settings),
            runtimes: ScriptedRuntimes(clients: Dictionary(uniqueKeysWithValues: clients.map { ($0.key.spec, $0.value) })),
            memory: MemoryStore(folder: folder + "/.memory")
        )
    }

    @Test("a Claude coordinator starts a DeepSeek thread, which reports back, and the coordinator tells the person")
    func roundTrip() async throws {
        let coordinator = ScriptedClient { request in
            if request.lastWake.contains("from=\"person\"") && !request.afterTool {
                return call("start_thread", ["title": "Fix login bug", "task": "Find and fix the login bug.", "model": "openrouter:deepseek/deepseek-v4.1"])
            }
            if request.lastResults.first?.hasPrefix("Started thread") == true {
                return call("post_message", ["text": "Started Fix login bug.", "update_type": "progress"])
            }
            if request.lastWake.contains("<relay from=\"thread\"") && !request.afterTool {
                return call("post_message", ["text": "Fix login bug is done: the token check was inverted.", "update_type": "result"])
            }
            return .assistant("")
        }
        let thread = ScriptedClient { request in
            if !request.afterTool {
                return call("update_checklist", ["text": "Fix login\n\n✱ Find the bug"])
            }
            if request.lastResults == ["Checklist updated."] {
                return call("post_message", ["text": "Fixed: the token check was inverted.", "update_type": "result"])
            }
            return .assistant("")
        }
        let engine = makeEngine(clients: [Self.claude: coordinator, Self.deepseek: thread])

        await engine.personSays("Login is broken, please fix it")
        await engine.waitUntilIdle()

        let state = await engine.state
        #expect(state.threads.count == 1)
        let started = try #require(state.threads.first)
        #expect(started.title == "Fix login bug")
        #expect(started.model == Self.deepseek)
        #expect(started.checklist == "Fix login\n\n✱ Find the bug")
        #expect(started.messages.last?.text == "Fixed: the token check was inverted.")
        #expect(started.messages.last?.author.model == Self.deepseek)
        #expect(await engine.threadState(started.id) == .idle)

        let chat = state.coordinator.messages.map { "\($0.author.kind.rawValue)/\($0.kind.rawValue): \($0.text)" }
        #expect(chat == [
            "person/text: Login is broken, please fix it",
            "coordinator/threadStarted: Fix login bug",
            "coordinator/text: Started Fix login bug.",
            "coordinator/text: Fix login bug is done: the token check was inverted.",
        ])

        // The thread was briefed as a thread and given the person's words.
        let first = try #require(thread.requests.first)
        #expect(first.system.contains("You are a thread"))
        #expect(first.system.contains("Branch from main."))
        #expect(first.lastWake.contains("Find and fix the login bug."))
        #expect(first.lastWake.contains("<cited from=\"person\""))
        #expect(first.tools.contains { $0.name == "run_command" })
        #expect(!first.tools.contains { $0.name == "start_thread" })

        // The coordinator was told which models it may pick.
        let brief = try #require(coordinator.requests.first?.system)
        #expect(brief.contains("google:gemini-3.1-pro"))
        #expect(brief.contains("openrouter:deepseek/deepseek-v4.1"))
        #expect(coordinator.requests.first?.tools.contains { $0.name == "write_file" } == false)

        // History is kept for the next turn.
        #expect(state.coordinator.transcript.count > 4)
        #expect(state.coordinator.usage.inputTokens > 0)
    }

    @Test("a model that answers in plain text still reaches the person")
    func plainText() async {
        let engine = makeEngine(clients: [Self.claude: ScriptedClient { _ in .assistant("Two threads are open.") }])
        await engine.personSays("What's going on?")
        await engine.waitUntilIdle()
        #expect(await engine.state.coordinator.messages.last?.text == "Two threads are open.")
    }

    @Test("the answer to a decision card wakes the conversation that asked")
    func decision() async throws {
        let coordinator = ScriptedClient { request in
            if request.lastWake.contains("<decision-answered") && !request.afterTool {
                return call("post_message", ["text": "Going with B.", "update_type": "progress"])
            }
            if request.lastWake.contains("from=\"person\"") && !request.afterTool {
                return call("request_decision", [
                    "question": "Which database?",
                    "options": [["label": "A", "consequence": "a"], ["label": "B", "consequence": "b"]],
                    "recommended": 1,
                ])
            }
            return .assistant("")
        }
        let engine = makeEngine(clients: [Self.claude: coordinator])
        await engine.personSays("Set up the database")
        await engine.waitUntilIdle()

        let card = try #require(await engine.state.coordinator.pendingDecision)
        #expect(card.decision?.recommended == 1)
        await engine.answer(decision: card.id, in: Conversation.coordinatorID, option: 1)
        await engine.waitUntilIdle()

        let messages = await engine.state.coordinator.messages
        #expect(messages.last?.text == "Going with B.")
        #expect(messages.first { $0.id == card.id }?.decision?.chosen == 1)
    }

    @Test("a thread that fails is waiting on you, and the coordinator hears about it")
    func failure() async throws {
        struct Broken: Error, CustomStringConvertible { var description: String { "model overloaded" } }
        let coordinator = ScriptedClient { request in
            if request.lastWake.contains("from=\"person\"") && !request.afterTool {
                return call("start_thread", ["title": "Write docs", "task": "Write the docs."])
            }
            if request.lastWake.contains("[failed]") && !request.afterTool {
                return call("post_message", ["text": "Write docs failed: model overloaded.", "update_type": "result"])
            }
            return .assistant("")
        }
        let thread = ScriptedClient { _ in throw Broken() }
        let engine = makeEngine(clients: [Self.claude: coordinator, Self.gemini: thread])
        await engine.personSays("Write the docs")
        await engine.waitUntilIdle()

        let state = await engine.state
        let docs = try #require(state.threads.first)
        #expect(docs.model == Self.gemini)
        #expect(docs.messages.last?.kind == .error)
        #expect(await engine.threadState(docs.id) == .waitingOnYou)
        #expect(state.coordinator.messages.last?.text == "Write docs failed: model overloaded.")
    }

    @Test("a model the engine can't run is refused at start_thread, so the coordinator can pick again")
    func unknownModel() async throws {
        let coordinator = ScriptedClient { request in
            if !request.afterTool { return call("start_thread", ["title": "X", "task": "Y", "model": "codex:gpt-6.2-sol"]) }
            return .assistant("")
        }
        let engine = makeEngine(clients: [Self.claude: coordinator])
        await engine.personSays("Do X")
        await engine.waitUntilIdle()
        #expect(await engine.state.threads.isEmpty)
        let result = try #require(coordinator.requests.last?.messages.last?.content.first)
        guard case .toolResult(_, let text, let isError) = result else {
            Issue.record("expected a tool result")
            return
        }
        #expect(isError)
        #expect(text.contains("no client"))
    }

    @Test("memory written by one turn is in the next turn's brief")
    func memory() async {
        let coordinator = ScriptedClient { request in
            if !request.afterTool && !request.system.contains("Uses Postgres") {
                return call("memory_write", ["path": "MEMORY.md", "content": "- Uses Postgres"])
            }
            return .assistant("Noted.")
        }
        let engine = makeEngine(clients: [Self.claude: coordinator])
        await engine.personSays("Remember we use Postgres")
        await engine.waitUntilIdle()
        await engine.personSays("Hi")
        await engine.waitUntilIdle()
        #expect(coordinator.requests.last?.system.contains("- Uses Postgres") == true)
    }

    @Test("projects save and load")
    func persistence() async throws {
        let folder = temporaryFolder()
        let store = ProjectStore(url: URL(fileURLWithPath: folder + "/project.json"))
        let settings = ProjectSettings(name: "Shop", coordinatorModel: Self.claude, threadModel: Self.gemini)
        let engine = ProjectEngine(
            state: ProjectState(settings: settings),
            runtimes: ScriptedRuntimes(clients: [Self.claude.spec: ScriptedClient { _ in .assistant("Hello.") }]),
            memory: MemoryStore(folder: folder + "/memory"),
            store: store
        )
        await engine.personSays("Hi")
        await engine.waitUntilIdle()
        let loaded = try store.load()
        #expect(loaded == (await engine.state))
        #expect(loaded.coordinator.messages.count == 2)
    }
}
