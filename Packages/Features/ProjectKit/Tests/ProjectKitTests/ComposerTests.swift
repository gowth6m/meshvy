import Foundation
import Testing

@testable import ProjectKit

@Suite("Composer commands")
struct ComposerCommandTests {
    @Test("a slash and a known word is a command; anything else is a message")
    func parse() throws {
        let fork = try #require(ComposerCommand.parse("/fork  try the other approach "))
        #expect(fork.command == .fork)
        #expect(fork.argument == "try the other approach")
        #expect(ComposerCommand.parse("/COMPACT")?.command == .compact)
        #expect(ComposerCommand.parse("/effort high")?.argument == "high")
        #expect(ComposerCommand.parse("/usr/local/bin is missing") == nil)
        #expect(ComposerCommand.parse("please /fork") == nil)
        #expect(ComposerCommand.parse("/forked") == nil)
    }

    @Test("the menu lists matching commands while one word is typed, and no fork in the project chat")
    func suggestions() {
        #expect(ComposerCommand.suggestions(for: "/", inCoordinator: false) == ComposerCommand.allCases)
        #expect(ComposerCommand.suggestions(for: "/", inCoordinator: true) == [.compact, .stash, .effort])
        #expect(ComposerCommand.suggestions(for: "/co", inCoordinator: false) == [.compact])
        #expect(ComposerCommand.suggestions(for: "/compact now", inCoordinator: false).isEmpty)
        #expect(ComposerCommand.suggestions(for: "hello", inCoordinator: false).isEmpty)
    }

    @Test("efforts parse, and default clears")
    func effort() {
        #expect(Effort.parse("High") == .some(.high))
        #expect(Effort.parse("xhigh") == .some(.max))
        #expect(Effort.parse("default") == .some(nil))
        #expect(Effort.parse("") == .some(nil))
        #expect(Effort.parse("turbo") == nil)
        #expect(Effort.high.title == "High")
    }

    @Test("effort is offered where OpenConvoy passes it on")
    func supportsEffort() {
        #expect(ModelChoice(runtime: .claudeCode, provider: .anthropic, model: "claude-opus-5-5").supportsEffort)
        #expect(ModelChoice(runtime: .codex, provider: .openai, model: "gpt-6.2-sol").supportsEffort)
        #expect(!ModelChoice(runtime: .grokBuild, provider: .xai, model: "grok-4.7").supportsEffort)
        #expect(ModelChoice.api(.openrouter, "x/y").supportsEffort)
        #expect(!ModelChoice.api(.google, "gemini-3.1-pro").supportsEffort)
        #expect(!ModelChoice.api(.local, "llama").supportsEffort)
        #expect(ModelChoice.api(.anthropic, "claude-opus-5-5").with(effort: .low).effort == .low)
    }
}

@Suite("Fork and compact")
struct ForkCompactTests {
    static let claude = ModelChoice.api(.anthropic, "claude-opus-5-5")

    func makeEngine(_ client: LLMClient, folder: String = temporaryFolder()) -> ProjectEngine {
        let settings = ProjectSettings(name: "Shop", folders: [folder], coordinatorModel: Self.claude, threadModel: Self.claude)
        return ProjectEngine(
            state: ProjectState(settings: settings),
            runtimes: ScriptedRuntimes(clients: [Self.claude.spec: client]),
            memory: MemoryStore(folder: folder + "/.memory")
        )
    }

    /// A thread with one exchange behind it.
    func threadWithHistory(_ engine: ProjectEngine) async throws -> String {
        let id = try await engine.personStartsThread("Fix the login bug")
        await engine.waitUntilIdle()
        return id
    }

    @Test("a fork copies the chat and history, opens on the same model, and tells its first turn where it came from")
    func fork() async throws {
        let client = ScriptedClient { request in
            .assistant(request.lastWake.contains("<fork") ? "Carrying on in the fork." : "Looking at it.")
        }
        let engine = makeEngine(client)
        let source = try await threadWithHistory(engine)

        let forkID = try await engine.fork(source, message: "Try the other approach")
        await engine.waitUntilIdle()

        let state = await engine.state
        let original = try #require(state.conversation(source))
        let fork = try #require(state.conversation(forkID))
        #expect(fork.title == "Fix the login bug (fork)")
        #expect(fork.model == original.model)
        #expect(Array(fork.messages.prefix(original.messages.count)).map(\.text) == original.messages.map(\.text))
        #expect(fork.messages.contains { $0.author.kind == .system && $0.text == "Forked from Fix the login bug." })
        #expect(fork.messages.last?.text == "Carrying on in the fork.")
        #expect(fork.carriedContext == nil)
        // The API history came along, and the fork note came once, first.
        let first = try #require(client.requests.last { $0.lastWake.contains("Try the other approach") })
        #expect(first.messages.count == original.transcript.count + 1)
        #expect(first.lastWake.contains("Try the other approach"))
        #expect(first.lastWake.contains("You have the conversation so far in your history."))
        // The original is untouched, and the project chat shows the fork.
        #expect(original.messages.last?.text == "Looking at it.")
        #expect(state.coordinator.messages.contains { $0.kind == .threadStarted && $0.threadID == forkID })
    }

    @Test("the project chat can't be forked")
    func noCoordinatorFork() async {
        let engine = makeEngine(ScriptedClient { _ in .assistant("ok") })
        await #expect(throws: (any Error).self) { try await engine.fork(Conversation.coordinatorID) }
    }

    @Test("fork titles count up")
    func titles() {
        #expect(ProjectEngine.forkTitle("Fix", taken: []) == "Fix (fork)")
        #expect(ProjectEngine.forkTitle("Fix", taken: ["Fix (fork)"]) == "Fix (fork 2)")
        #expect(ProjectEngine.forkTitle("Fix (fork)", taken: ["Fix (fork)"]) == "Fix (fork 2)")
    }

    @Test("a CLI fork gets the chat as text, since a session can't be shared")
    func historyText() {
        var source = Conversation(id: "t_1", title: "Fix", model: Self.claude, folder: "/a")
        source.messages = [
            ChatMessage(author: .person, text: "Fix login"),
            ChatMessage(author: Author(kind: .thread, threadID: "t_1"), text: "Done."),
        ]
        let context = ProjectEngine.forkContext(of: source, folder: "/b", includeHistory: true)
        #expect(context.contains("[person] Fix login"))
        #expect(context.contains("[you] Done."))
        #expect(context.contains("Your folder, /b, is new"))
        #expect(context.contains("The original worked in /a"))
    }

    @Test("compact replaces the history with the model's summary, and the next turn starts from it")
    func compact() async throws {
        let client = ScriptedClient { request in
            if request.lastWake.contains("<compact>") {
                #expect(request.tools.isEmpty)
                return .assistant("Goal: fix login. Done: found the inverted check.")
            }
            return .assistant("Looking at it.")
        }
        let engine = makeEngine(client)
        let id = try await threadWithHistory(engine)
        #expect(await engine.state.conversation(id)?.transcript.isEmpty == false)

        try await engine.compact(id)
        await engine.waitUntilIdle()

        var thread = try #require(await engine.state.conversation(id))
        #expect(thread.transcript.isEmpty)
        #expect(thread.messages.last?.kind == .compacted)
        #expect(thread.messages.last?.text == "Goal: fix login. Done: found the inverted check.")
        #expect(thread.carriedContext?.contains("found the inverted check") == true)

        await engine.personSays("Now open a PR", in: id)
        await engine.waitUntilIdle()
        let next = try #require(client.requests.last { $0.lastWake.contains("Now open a PR") })
        #expect(next.messages.count == 1)
        #expect(next.lastWake.contains("found the inverted check"))
        #expect(next.lastWake.contains("Now open a PR"))
        thread = try #require(await engine.state.conversation(id))
        #expect(thread.carriedContext == nil)
    }

    @Test("a summary posted with post_message is kept, not posted, and other tools are refused")
    func compactCapturesPost() async throws {
        let client = ScriptedClient { request in
            guard request.lastWake.contains("<compact>") else { return .assistant("Looking at it.") }
            if !request.afterTool { return call("list_files", ["path": "."]) }
            if request.lastResults.first?.hasPrefix("Not now") == true {
                return call("post_message", ["text": "The summary.", "update_type": "progress"])
            }
            return .assistant("")
        }
        let engine = makeEngine(client)
        let id = try await threadWithHistory(engine)
        let before = await engine.state.conversation(id)?.messages.count ?? 0

        try await engine.compact(id)
        await engine.waitUntilIdle()

        let thread = try #require(await engine.state.conversation(id))
        #expect(thread.messages.count == before + 1)
        #expect(thread.messages.last?.kind == .compacted)
        #expect(thread.messages.last?.text == "The summary.")
    }

    @Test("nothing to compact before the first turn")
    func nothingToCompact() async throws {
        let engine = makeEngine(ScriptedClient { _ in .assistant("ok") })
        await #expect(throws: (any Error).self) { try await engine.compact(Conversation.coordinatorID) }
    }
}
