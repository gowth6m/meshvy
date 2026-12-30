import Foundation
import Testing

@testable import ProjectKit

@Suite("Model switches and delegates")
struct HandoffTests {
    static let opus = ModelChoice.api(.anthropic, "claude-opus-5-5")
    static let sonnet = ModelChoice.api(.anthropic, "claude-sonnet-5-6")
    static let gemini = ModelChoice.api(.google, "gemini-3.1-pro")
    static let deepseek = ModelChoice.api(.openrouter, "deepseek/deepseek-v4.1")

    func makeEngine(clients: [ModelChoice: LLMClient]) -> ProjectEngine {
        let folder = temporaryFolder()
        let settings = ProjectSettings(
            name: "Shop",
            folders: [folder],
            coordinatorModel: Self.opus,
            threadModel: Self.gemini,
            allowedThreadModels: [Self.deepseek, Self.sonnet]
        )
        var all = clients
        // A coordinator that only listens, unless the test gives its own.
        if all[Self.opus] == nil { all[Self.opus] = ScriptedClient { _ in call("no_reply_needed", [:]) } }
        return ProjectEngine(
            state: ProjectState(settings: settings),
            runtimes: ScriptedRuntimes(clients: Dictionary(uniqueKeysWithValues: all.map { ($0.key.spec, $0.value) })),
            memory: MemoryStore(folder: folder + "/.memory")
        )
    }

    /// A thread model that posts one line per turn and then stops.
    static func poster(_ text: String) -> ScriptedClient {
        ScriptedClient { request in
            request.afterTool ? .assistant("") : call("post_message", ["text": .string(text), "update_type": "progress"])
        }
    }

    @Test("moving a thread to another provider drops its context and opens the next turn with a handoff")
    func acrossProviders() async throws {
        let gemini = Self.poster("Found the bug in Token.swift; the expiry check is inverted.")
        let deepseek = Self.poster("Fixed it.")
        let engine = makeEngine(clients: [Self.gemini: gemini, Self.deepseek: deepseek])

        let id = try await engine.personStartsThread("Fix the login bug in the auth module")
        await engine.waitUntilIdle()
        #expect(await engine.state.conversation(id)?.transcript.isEmpty == false)

        await engine.setModel(Self.deepseek, for: id)
        let switched = try #require(await engine.state.conversation(id))
        #expect(switched.model == Self.deepseek)
        #expect(switched.transcript.isEmpty)
        #expect(switched.handoffFrom == Self.gemini)
        #expect(switched.task == "Fix the login bug in the auth module")
        let note = try #require(switched.messages.last)
        #expect(note.kind == .modelSwitch)
        #expect(note.text.hasPrefix("Switched from"))
        #expect(note.text.contains("summary"))

        await engine.personSays("Go ahead and fix it", in: id)
        await engine.waitUntilIdle()

        let first = try #require(deepseek.requests.first)
        // It starts fresh: no history from the other provider, and the handoff
        // comes before the person's new message.
        #expect(first.messages.count == 1)
        let input = first.lastWake
        #expect(input.hasPrefix("<handoff from=\"openconvoy\""))
        #expect(input.contains("Fix the login bug in the auth module"))
        #expect(input.contains("the expiry check is inverted"))
        #expect(input.contains("Folder"))
        #expect(input.contains("Go ahead and fix it"))
        let range = try #require(input.range(of: "</handoff>"))
        #expect(input[range.upperBound...].contains("Go ahead and fix it"))

        let after = try #require(await engine.state.conversation(id))
        #expect(after.handoffFrom == nil)
        #expect(after.messages.first { $0.kind == .modelSwitch }?.detail?.contains("expiry check") == true)
        #expect(after.messages.last?.text == "Fixed it.")
        #expect(after.messages.last?.author.model == Self.deepseek)
    }

    @Test("moving within one provider keeps the transcript and needs no handoff")
    func withinProvider() async throws {
        let opus = ScriptedClient { request in
            request.afterTool ? .assistant("") : call("post_message", ["text": "Planned.", "update_type": "progress"])
        }
        let sonnet = Self.poster("Done.")
        let engine = makeEngine(clients: [Self.opus: opus, Self.sonnet: sonnet])
        let id = try await engine.personStartsThread("Plan the refactor", model: Self.opus)
        await engine.waitUntilIdle()
        let before = await engine.state.conversation(id)?.transcript.count ?? 0

        await engine.setModel(Self.sonnet, for: id)
        let switched = try #require(await engine.state.conversation(id))
        #expect(switched.transcript.count == before)
        #expect(switched.handoffFrom == nil)
        #expect(switched.messages.last?.text.contains("keeps the conversation") == true)

        await engine.personSays("Now do it", in: id)
        await engine.waitUntilIdle()
        let first = try #require(sonnet.requests.first)
        #expect(first.messages.count == before + 1)
        #expect(!first.lastWake.contains("<handoff"))
    }

    @Test("a thread that never ran switches without a handoff")
    func beforeFirstTurn() async throws {
        let engine = makeEngine(clients: [Self.gemini: Self.poster("Hi."), Self.deepseek: Self.poster("Hi.")])
        // Archived, so the thread's first turn waits.
        await engine.setArchived(true)
        let id = try await engine.personStartsThread("Draft the release notes")
        await engine.setModel(Self.deepseek, for: id)
        let conversation = try #require(await engine.state.conversation(id))
        #expect(conversation.handoffFrom == nil)
        #expect(conversation.messages.last?.text == "Switched from \(Self.gemini.label) to \(Self.deepseek.label).")
    }

    @Test("the coordinator's model changes the same way from settings")
    func coordinatorSwitch() async throws {
        let opus = ScriptedClient { request in
            request.afterTool ? .assistant("") : call("post_message", ["text": "Hello.", "update_type": "progress"])
        }
        let gemini = ScriptedClient { request in
            request.afterTool ? .assistant("") : call("no_reply_needed", [:])
        }
        let engine = makeEngine(clients: [Self.opus: opus, Self.gemini: gemini])
        await engine.personSays("Hi")
        await engine.waitUntilIdle()

        var settings = await engine.state.settings
        settings.coordinatorModel = Self.gemini
        await engine.update(settings: settings)
        let coordinator = await engine.state.coordinator
        #expect(coordinator.model == Self.gemini)
        #expect(coordinator.transcript.isEmpty)
        #expect(coordinator.handoffFrom == Self.opus)

        await engine.personSays("Still there?")
        await engine.waitUntilIdle()
        let input = try #require(gemini.requests.first?.lastWake)
        #expect(input.contains("this project's coordinator"))
        #expect(input.contains("Hello."))
    }

    @Test("a thread delegates a sub-task to another model, and the result comes back to it, not the coordinator")
    func delegateRoundTrip() async throws {
        let coordinator = ScriptedClient { _ in call("no_reply_needed", [:]) }
        let parent = ScriptedClient { request in
            if request.lastWake.contains("<relay from=\"thread\"") && !request.afterTool {
                return call("post_message", ["text": "Tests are in; all green.", "update_type": "result"])
            }
            if request.lastWake.contains("from=\"person\"") && !request.afterTool {
                return call("delegate", ["task": "Write unit tests for Parser.swift.", "model": "openrouter:deepseek/deepseek-v4.1", "title": "Write parser tests"])
            }
            if request.lastResults.first?.hasPrefix("Started delegate") == true {
                return call("post_message", ["text": "Handed the tests to DeepSeek.", "update_type": "progress"])
            }
            return .assistant("")
        }
        let child = ScriptedClient { request in
            request.afterTool ? .assistant("") : call("post_message", ["text": "Wrote 12 tests in ParserTests.swift; they pass.", "update_type": "result"])
        }
        let engine = makeEngine(clients: [Self.opus: coordinator, Self.gemini: parent, Self.deepseek: child])

        let parentID = try await engine.personStartsThread("Harden the parser")
        await engine.waitUntilIdle()

        let state = await engine.state
        let delegate = try #require(state.threads.first { $0.parentID == parentID })
        let parentThread = try #require(state.conversation(parentID))
        #expect(delegate.title == "Write parser tests")
        #expect(delegate.model == Self.deepseek)
        #expect(delegate.folder == parentThread.folder)
        #expect(delegate.task == "Write unit tests for Parser.swift.")

        // The delegate was briefed as one, with the trimmed tool set.
        let brief = try #require(child.requests.first)
        #expect(brief.system.contains("You are a delegate"))
        #expect(brief.system.contains("Harden the parser"))
        #expect(brief.lastWake.contains("<task from=\"thread\" thread_id=\"\(parentID)\""))
        let names = Set(brief.tools.map(\.name))
        #expect(names.contains("post_message"))
        #expect(!names.contains("delegate"))
        #expect(!names.contains("open_pull_request"))

        // The parent saw the chip, the delegate's result, and finished.
        let chat = parentThread.messages.map { "\($0.kind.rawValue): \($0.text)" }
        #expect(chat.contains("threadStarted: Write parser tests"))
        #expect(chat.contains("relay: Wrote 12 tests in ParserTests.swift; they pass."))
        #expect(parentThread.messages.last?.text == "Tests are in; all green.")

        // The parent's brief offered delegating; the coordinator heard only
        // from the parent, never from the delegate.
        #expect(parent.requests.first?.system.contains("openrouter:deepseek/deepseek-v4.1") == true)
        let toCoordinator = coordinator.requests.map(\.lastWake).joined()
        #expect(toCoordinator.contains("Tests are in; all green."))
        #expect(!toCoordinator.contains("Wrote 12 tests"))
    }

    @Test("a delegate can't delegate, open a pull request, or message another thread")
    func delegateLimits() async throws {
        let parent = ScriptedClient { request in
            if !request.afterTool, request.lastWake.contains("from=\"person\"") {
                return call("delegate", ["task": "Look around.", "model": "openrouter:deepseek/deepseek-v4.1"])
            }
            return request.afterTool ? .assistant("") : call("no_reply_needed", [:])
        }
        let child = ScriptedClient { request in
            request.afterTool ? .assistant("") : call("no_reply_needed", [:])
        }
        let engine = makeEngine(clients: [Self.gemini: parent, Self.deepseek: child])
        let parentID = try await engine.personStartsThread("Explore")
        await engine.waitUntilIdle()
        let childID = try #require(await engine.state.threads.first { $0.parentID == parentID }?.id)

        for (name, input) in [
            ("delegate", ["task": "More."] as JSONValue),
            ("open_pull_request", ["title": "x", "body": "y"]),
            ("message_thread", ["thread_id": .string(parentID), "text": "hi"]),
        ] {
            let output = await engine.handleTool(name, input, from: childID)
            #expect(output.isError, "\(name) should be refused")
        }
        // A thread can only follow up with its own delegates.
        let stranger = try await engine.personStartsThread("Something else")
        let refused = await engine.handleTool("message_thread", ["thread_id": .string(stranger), "text": "hi"], from: parentID)
        #expect(refused.isError)
        let sent = await engine.handleTool("message_thread", ["thread_id": .string(childID), "text": "Also check the README."], from: parentID)
        #expect(!sent.isError)
    }

    @Test("the coordinator can move a thread to another model while messaging it")
    func coordinatorMovesThread() async throws {
        let engine = makeEngine(clients: [Self.gemini: Self.poster("On it."), Self.deepseek: Self.poster("Picked it up.")])
        let id = try await engine.personStartsThread("Tidy the docs")
        await engine.waitUntilIdle()
        let output = await engine.handleTool("message_thread", ["thread_id": .string(id), "text": "Carry on.", "model": "openrouter:deepseek/deepseek-v4.1"], from: Conversation.coordinatorID)
        #expect(output.text.contains("Moved it to"))
        await engine.waitUntilIdle()
        let thread = try #require(await engine.state.conversation(id))
        #expect(thread.model == Self.deepseek)
        #expect(thread.messages.last?.text == "Picked it up.")
        let bad = await engine.handleTool("message_thread", ["thread_id": .string(id), "text": "x", "model": "nonsense"], from: Conversation.coordinatorID)
        #expect(bad.isError)
    }

    @Test("a handoff keeps to its budget, newest entries first")
    func budget() {
        var conversation = Conversation(id: "t_1", title: "Long", model: Self.gemini, task: "Do the long thing")
        for index in 0..<400 {
            conversation.messages.append(ChatMessage(author: .person, text: "message \(index) " + String(repeating: "x", count: 200)))
        }
        let summary = Handoff.summary(of: conversation, from: Self.gemini, to: Self.deepseek)
        #expect(summary.count < Handoff.budget + 500)
        #expect(summary.contains("message 399"))
        #expect(!summary.contains("message 0 "))
        #expect(summary.contains("Do the long thing"))
        #expect(summary.contains("of 400 entries"))
    }

    @Test("old saves without the new fields still load")
    func decoding() throws {
        let json = #"{"id":"t_1","title":"Old","model":{"runtime":"api","provider":"google","model":"gemini-3.1-pro"}}"#
        let conversation = try JSONDecoder().decode(Conversation.self, from: Data(json.utf8))
        #expect(conversation.parentID == nil)
        #expect(conversation.handoffFrom == nil)
        #expect(conversation.task == nil)
        #expect(!conversation.isDelegate)
    }
}
