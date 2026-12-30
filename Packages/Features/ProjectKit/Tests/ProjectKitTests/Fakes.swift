import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@testable import ProjectKit

/// Answers every request with a closure, and remembers what it was sent.
final class FixedTransport: HTTPTransport, @unchecked Sendable {
    private let answer: @Sendable (URLRequest) -> (Data, Int)
    private let lock = NSLock()
    private var _requests: [URLRequest] = []

    init(_ answer: @escaping @Sendable (URLRequest) -> (Data, Int)) {
        self.answer = answer
    }

    var requests: [URLRequest] { lock.withLock { _requests } }

    func send(_ request: URLRequest) async throws -> (Data, Int) {
        lock.withLock { _requests.append(request) }
        return answer(request)
    }
}

/// A model that answers from a script: the closure sees the request and
/// returns the next assistant message.
final class ScriptedClient: LLMClient, @unchecked Sendable {
    private let script: @Sendable (LLMRequest) throws -> LLMMessage
    private let lock = NSLock()
    private var _requests: [LLMRequest] = []

    init(_ script: @escaping @Sendable (LLMRequest) throws -> LLMMessage) {
        self.script = script
    }

    var requests: [LLMRequest] { lock.withLock { _requests } }

    func complete(_ request: LLMRequest) async throws -> LLMResponse {
        lock.withLock { _requests.append(request) }
        return LLMResponse(message: try script(request), usage: Usage(inputTokens: 10, outputTokens: 5))
    }
}

/// Every model runs on the API runtime with the client for its spec.
struct ScriptedRuntimes: RuntimeFactory {
    var clients: [String: LLMClient]

    func runtime(for choice: ModelChoice) throws -> AgentRuntime {
        guard let client = clients[choice.spec] else { throw RuntimeError.notAvailable("no client for \(choice.spec)") }
        return APIRuntime(client: client, maxSteps: 10)
    }
}

func call(_ name: String, _ input: JSONValue, id: String = Identifier.make("call")) -> LLMMessage {
    LLMMessage(role: .assistant, content: [.toolUse(id: id, name: name, input: input, opaque: nil)])
}

extension LLMRequest {
    /// Whether the last message is tool results, so the model is mid-turn.
    var afterTool: Bool {
        messages.last?.content.contains { if case .toolResult = $0 { return true } else { return false } } ?? false
    }

    /// Tool results so far in this turn's last message.
    var lastResults: [String] {
        messages.last?.content.compactMap { if case .toolResult(_, let content, _) = $0 { return content } else { return nil } } ?? []
    }

    /// The user text of the newest wake.
    var lastWake: String {
        messages.last { $0.role == .user && !$0.text.isEmpty }?.text ?? ""
    }
}

func temporaryFolder() -> String {
    let path = NSTemporaryDirectory() + "openconvoy-tests-" + UUID().uuidString
    try? FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
    return path
}
