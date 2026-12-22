import Foundation
import Testing

@testable import ProjectKit

/// A client whose first answer waits until the test lets it go, so messages
/// can arrive while a turn is running.
final class GatedClient: LLMClient, @unchecked Sendable {
    private let lock = NSLock()
    private var gate: CheckedContinuation<Void, Never>?
    private var released = false
    private var calls = 0
    private(set) var inputs: [String] = []

    func release() {
        lock.withLock {
            released = true
            gate?.resume()
            gate = nil
        }
    }

    var started: Bool { lock.withLock { calls > 0 } }

    func complete(_ request: LLMRequest) async throws -> LLMResponse {
        let first: Bool = lock.withLock {
            calls += 1
            if case .text(let text)? = request.messages.last?.content.first { inputs.append(text) }
            return calls == 1
        }
        if first {
            await withCheckedContinuation { continuation in
                lock.withLock {
                    if released { continuation.resume() } else { gate = continuation }
                }
            }
        }
        return LLMResponse(message: .assistant("ok"), usage: Usage())
    }
}

@Suite("Queued messages and attachments")
struct QueueTests {
    static let claude = ModelChoice.api(.anthropic, "claude-opus-5-5")

    func engine(_ client: LLMClient, attachments: String? = nil, folder: String? = temporaryFolder()) -> ProjectEngine {
        let settings = ProjectSettings(
            name: "Shop", folders: folder.map { [$0] } ?? [], coordinatorModel: Self.claude, threadModel: Self.claude)
        return ProjectEngine(
            state: ProjectState(settings: settings),
            runtimes: ScriptedRuntimes(clients: [Self.claude.spec: client]),
            memory: MemoryStore(folder: temporaryFolder()),
            attachments: attachments
        )
    }

    func waitUntilStarted(_ client: GatedClient) async {
        for _ in 0..<200 where !client.started { try? await Task.sleep(nanoseconds: 10_000_000) }
    }

    @Test("messages sent during a turn wait, can be taken back, and go into the next turn together")
    func queue() async throws {
        let client = GatedClient()
        let engine = engine(client)
        await engine.personSays("first")
        await waitUntilStarted(client)

        await engine.personSays("second")
        await engine.personSays("third")
        await engine.personSays("fourth")
        let queued = await engine.queued()[Conversation.coordinatorID] ?? []
        #expect(queued.count == 3)

        let third = await engine.state.coordinator.messages.first { $0.text == "third" }
        let withdrawn = await engine.withdraw(try #require(third).id, in: Conversation.coordinatorID)
        #expect(withdrawn?.text == "third")
        #expect(await !engine.state.coordinator.messages.contains { $0.text == "third" })

        client.release()
        await engine.waitUntilIdle()
        #expect(await engine.queued().isEmpty)
        #expect(client.inputs.count == 2)
        let next = try #require(client.inputs.last)
        #expect(next.contains("second") && next.contains("fourth") && !next.contains("third"))
        #expect(next.range(of: "second")!.lowerBound < next.range(of: "fourth")!.lowerBound)
    }

    @Test("stopping a turn hands the queued messages back")
    func stopReturnsQueued() async {
        let client = GatedClient()
        let engine = engine(client)
        await engine.personSays("first")
        await waitUntilStarted(client)
        await engine.personSays("later")
        let back = await engine.stop(Conversation.coordinatorID)
        #expect(back.map(\.text) == ["later"])
        client.release()
        await engine.waitUntilIdle()
        #expect(await !engine.state.coordinator.messages.contains { $0.text == "later" })
    }

    @Test("attachments are kept, listed for the model, and readable without a folder")
    func attachments() async throws {
        let source = temporaryFolder() + "/notes.txt"
        try "the refund bug is in cart.ts".write(toFile: source, atomically: true, encoding: .utf8)
        let kept = temporaryFolder()

        let client = ScriptedClient { request in
            if request.messages.count == 1 {
                guard case .text(let text)? = request.messages.last?.content.first,
                      let line = text.split(separator: "\n").first(where: { $0.hasPrefix("- ") }) else {
                    return .assistant("no attachment")
                }
                return call("read_file", ["path": .string(String(line.dropFirst(2)))])
            }
            return .assistant("read it")
        }
        let engine = engine(client, attachments: kept, folder: nil)
        await engine.personSays("look at this", attachments: [source])
        await engine.waitUntilIdle()

        let message = try #require(await engine.state.coordinator.messages.first { $0.author.kind == .person })
        let path = try #require(message.attachments.first)
        #expect(path.hasPrefix(kept))
        #expect(FileManager.default.fileExists(atPath: path))
        let result = client.requests.last?.messages.last?.content.first
        guard case .toolResult(_, let output, let isError)? = result else {
            Issue.record("expected a tool result, got \(String(describing: result))")
            return
        }
        #expect(!isError)
        #expect(output.contains("cart.ts"))
    }
}
