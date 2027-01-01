import Foundation
import Testing

@testable import ProjectKit

@Suite("Unfinished turns are saved and picked up after a relaunch")
struct SavedTurnsTests {
    static let claude = ModelChoice.api(.anthropic, "claude-opus-5-5")
    static let coordinator = Conversation.coordinatorID

    func engine(_ state: ProjectState, _ client: LLMClient, store: ProjectStore) -> ProjectEngine {
        ProjectEngine(
            state: state,
            runtimes: ScriptedRuntimes(clients: [Self.claude.spec: client]),
            memory: MemoryStore(folder: temporaryFolder()),
            store: store
        )
    }

    func newProject() -> ProjectState {
        ProjectState(settings: ProjectSettings(name: "Shop", coordinatorModel: Self.claude, threadModel: Self.claude))
    }

    func newStore() -> ProjectStore {
        ProjectStore(url: URL(fileURLWithPath: temporaryFolder() + "/project.json"))
    }

    @Test("a running turn and queued messages are saved, and run again together after a relaunch")
    func runningAndQueued() async throws {
        let store = newStore()
        let gated = GatedClient()
        let before = engine(newProject(), gated, store: store)
        await before.personSays("first")
        for _ in 0..<200 where !gated.started { try? await Task.sleep(nanoseconds: 10_000_000) }
        await before.personSays("second")

        // What a quit right now leaves on disk.
        let saved = try store.load()
        #expect(saved.wakes.running[Self.coordinator]?.map(\.text) == ["first"])
        #expect(saved.wakes.waiting[Self.coordinator]?.map(\.text) == ["second"])

        let client = ScriptedClient { _ in .assistant("Done.") }
        let after = engine(saved, client, store: store)
        #expect(await after.queued()[Self.coordinator]?.count == 1)
        #expect(await after.state.wakes.isEmpty)
        await after.continueSavedTurns()
        await after.waitUntilIdle()

        #expect(client.requests.count == 1)
        let input = client.requests.first?.lastWake ?? ""
        #expect(input.contains("first"))
        #expect(input.contains("OpenConvoy closed while your last turn was running"))
        #expect(input.contains("second"))
        #expect(input.range(of: "first")!.lowerBound < input.range(of: "second")!.lowerBound)
        #expect(await after.state.coordinator.messages.contains { $0.text == "OpenConvoy closed during this turn. Continuing." })
        #expect(try store.load().wakes.isEmpty)
        gated.release()
    }

    @Test("a failed turn can still be retried after a relaunch")
    func failedKeepsRetry() async throws {
        let store = newStore()
        let broken = ScriptedClient { _ in throw RuntimeError.notAvailable("the network is down") }
        let before = engine(newProject(), broken, store: store)
        await before.personSays("Hello")
        await before.waitUntilIdle()
        #expect(await before.retryable() == [Self.coordinator])

        let client = ScriptedClient { _ in .assistant("Hi.") }
        let after = engine(try store.load(), client, store: store)
        #expect(await after.retryable() == [Self.coordinator])
        await after.continueSavedTurns()
        #expect(client.requests.isEmpty)
        await after.retry(Self.coordinator)
        await after.waitUntilIdle()
        #expect(client.requests.first?.lastWake.contains("Hello") == true)
        #expect(await after.retryable().isEmpty)
    }

    @Test("a turn waiting for a usage limit to reset is scheduled again after a relaunch")
    func usageLimitResume() async throws {
        let store = newStore()
        let limited = ScriptedClient { _ in throw RuntimeError.notAvailable("usage limit reached, try again in 3 hours") }
        let before = engine(newProject(), limited, store: store)
        await before.personSays("Hello")
        await before.waitUntilIdle()
        let at = try #require(await before.resumesAt[Self.coordinator])
        let saved = try store.load()
        #expect(saved.wakes.resuming[Self.coordinator]?.at == at)
        #expect(saved.wakes.resuming[Self.coordinator]?.wakes.map(\.text) == ["Hello"])

        let after = engine(saved, limited, store: store)
        await after.continueSavedTurns()
        #expect(await after.resumesAt[Self.coordinator] == at)
        await after.stop(Self.coordinator)
        #expect(try store.load().wakes.resuming.isEmpty)
    }

    @Test("wakes for a conversation that is gone are dropped")
    func droppedForMissingThreads() async throws {
        var state = newProject()
        state.wakes = WakeQueue(waiting: ["t-gone": [Wake(kind: .person, text: "hi")]])
        let after = engine(state, ScriptedClient { _ in .assistant("") }, store: newStore())
        #expect(await after.queued().isEmpty)
        #expect(await after.savedWakes().isEmpty)
    }

    @Test("a project.json saved without wakes still loads")
    func loadsWithoutWakes() throws {
        let data = try JSONEncoder().encode(newProject())
        var object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["wakes"] != nil)
        object["wakes"] = nil
        let stripped = try JSONSerialization.data(withJSONObject: object)
        let loaded = try JSONDecoder().decode(ProjectState.self, from: stripped)
        #expect(loaded.wakes.isEmpty)
    }
}
