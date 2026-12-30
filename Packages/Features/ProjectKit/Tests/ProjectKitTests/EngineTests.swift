import Foundation
import Testing

@testable import ProjectKit
import ProcessKit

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

    @Test("a turn that used tools gets a log above its reply, leaving OpenConvoy's own tools out")
    func turnLog() async throws {
        let folder = temporaryFolder()
        try "hello".write(toFile: folder + "/README.md", atomically: true, encoding: .utf8)
        let coordinator = ScriptedClient { request in
            if !request.afterTool { return call("read_file", ["path": "README.md"]) }
            if request.lastResults.contains(where: { $0.contains("hello") }) { return call("post_message", ["text": "It says hello."]) }
            return .assistant("")
        }
        let engine = makeEngine(clients: [Self.claude: coordinator], folder: folder)
        await engine.personSays("What's in the readme?")
        await engine.waitUntilIdle()

        let messages = await engine.state.coordinator.messages
        #expect(messages.map(\.kind) == [.text, .turnLog, .text])
        let log = messages[1]
        #expect(log.steps.map(\.name) == ["read_file"])
        #expect(log.text == "Read 1 file")
        #expect(log.duration != nil)
        #expect(await engine.progress().isEmpty)
    }

    @Test("a failed turn can be retried with the same wakes")
    func retry() async throws {
        struct Broken: Error, CustomStringConvertible { var description: String { "model overloaded" } }
        let attempts = Counter()
        let coordinator = ScriptedClient { request in
            if attempts.next() == 1 { throw Broken() }
            #expect(request.lastWake.contains("Write the docs"))
            return .assistant("On it.")
        }
        let engine = makeEngine(clients: [Self.claude: coordinator])
        await engine.personSays("Write the docs")
        await engine.waitUntilIdle()
        #expect(await engine.retryable() == [Conversation.coordinatorID])

        await engine.retry(Conversation.coordinatorID)
        await engine.waitUntilIdle()
        let messages = await engine.state.coordinator.messages
        #expect(messages.map(\.kind) == [.text, .error, .text, .text])
        #expect(messages.last?.text == "On it.")
        #expect(await engine.retryable().isEmpty)
        #expect(await engine.state.coordinator.failed == false)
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

    @Test("a thread the person starts runs on the thread model with their task as their own words")
    func personStartsThread() async throws {
        let thread = ScriptedClient { request in
            if !request.afterTool { return call("post_message", ["text": "On it.", "update_type": "progress"]) }
            return .assistant("")
        }
        let engine = makeEngine(clients: [Self.claude: ScriptedClient { _ in .assistant("") }, Self.gemini: thread])
        let id = try await engine.personStartsThread("Write release notes for 2.0.\nKeep them short.")
        await engine.waitUntilIdle()

        let state = await engine.state
        let started = try #require(state.conversation(id))
        #expect(started.title == "Write release notes for 2.0")
        #expect(started.model == Self.gemini)
        #expect(started.messages.first?.author.kind == .person)
        #expect(started.messages.last?.text == "On it.")
        #expect(thread.requests.first?.lastWake.contains("from=\"person\" trust=\"principal\"") == true)
        #expect(state.coordinator.messages.last?.kind == .threadStarted)
        #expect(state.coordinator.messages.last?.threadID == id)
    }

    @Test("titles for person-started threads come from the task's first line, cut at a word")
    func threadTitles() {
        #expect(ProjectEngine.title(for: "Fix the login bug.") == "Fix the login bug")
        let long = ProjectEngine.title(for: "Look into why the checkout page takes four seconds to load on slow phones")
        #expect(long.hasSuffix("…"))
        #expect(long.count <= 49)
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

@Suite("Project library and worktrees")
struct LibraryTests {
    @Test("workspaces become projects once, with their repositories as folders")
    func migration() throws {
        let base = temporaryFolder()
        let repo = temporaryFolder()
        let file = URL(fileURLWithPath: base + "/workspaces.json")
        try Data("""
        {"version":1,"workspaces":[
          {"name":"Payments","root":"/nowhere","notes":"Use main.","repos":[{"name":"api","originPath":"\(repo)","worktreePath":"/x"}]},
          {"name":"Old","archivedAt":700000000,"repos":[]}
        ]}
        """.utf8).write(to: file)
        let library = ProjectLibrary(directory: URL(fileURLWithPath: base + "/Projects"))
        let model = ModelChoice(spec: "claude-code:claude-opus-5-5")!

        let projects = library.migrateWorkspaces(from: file, coordinator: model, thread: model)
        #expect(projects.map(\.settings.name) == ["Payments"])
        #expect(projects.first?.settings.folders == [repo])
        #expect(projects.first?.settings.instructions == "Use main.")
        #expect(library.load().map(\.id) == projects.map(\.id))
        #expect(library.migrateWorkspaces(from: file, coordinator: model, thread: model).isEmpty)
    }

    @Test("branch names are readable and unique per thread")
    func branch() {
        #expect(WorktreeFolders.branch(title: "Fix Safari export button!", id: "t_k3j9x2ab") == "openconvoy/fix-safari-export-button-k3j9")
        #expect(WorktreeFolders.branch(title: "???", id: "t_abcd") == "openconvoy/thread-abcd")
    }

    @Test("a thread in a git project gets its own worktree on its own branch")
    func worktree() async throws {
        let repo = temporaryFolder()
        for arguments in [["init", "-q", "-b", "main"], ["-c", "user.email=a@b", "-c", "user.name=a", "-c", "commit.gpgsign=false", "commit", "-q", "--allow-empty", "-m", "start"]] {
            #expect(await Shell.runAsync(Shell.gitPath, ["-C", repo] + arguments, cwd: nil).ok)
        }
        let plain = temporaryFolder()
        let provider = WorktreeFolders(root: temporaryFolder() + "/threads")
        let model = ModelChoice(spec: "claude:x")!

        let single = try await provider.folder(forThread: "t_1111", title: "Fix it", settings: ProjectSettings(name: "P", folders: [repo], coordinatorModel: model, threadModel: model))
        let path = try #require(single)
        let head = await Shell.runAsync(Shell.gitPath, ["-C", path, "branch", "--show-current"], cwd: nil)
        #expect(head.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "openconvoy/fix-it-1111")

        let none = try await provider.folder(forThread: "t_2222", title: "Docs", settings: ProjectSettings(name: "P", folders: [plain], coordinatorModel: model, threadModel: model))
        #expect(none == plain)
    }
}

final class Counter: @unchecked Sendable {
    private var value = 0
    private let lock = NSLock()
    func next() -> Int { lock.lock(); defer { lock.unlock() }; value += 1; return value }
}
