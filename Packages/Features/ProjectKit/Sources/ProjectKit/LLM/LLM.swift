import Foundation
import OpenConvoyCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// One block of a model message. Provider-neutral: each client translates to
/// and from its own wire format.
public enum ContentBlock: Codable, Hashable, Sendable {
    case text(String)
    /// The model asks for a tool. `opaque` carries provider data that must be
    /// sent back unchanged with the call, such as Gemini's thought signature.
    case toolUse(id: String, name: String, input: JSONValue, opaque: JSONValue?)
    case toolResult(id: String, content: String, isError: Bool)

    private enum CodingKeys: String, CodingKey { case type, text, id, name, input, opaque, content, isError }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .type) {
        case "tool_use":
            self = .toolUse(
                id: try c.decode(String.self, forKey: .id),
                name: try c.decode(String.self, forKey: .name),
                input: c.value(.input, or: JSONValue.object([:])),
                opaque: c.optional(JSONValue.self, .opaque)
            )
        case "tool_result":
            self = .toolResult(
                id: try c.decode(String.self, forKey: .id),
                content: c.value(.content, or: ""),
                isError: c.value(.isError, or: false)
            )
        default:
            self = .text(c.value(.text, or: ""))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .text(let text):
            try c.encode("text", forKey: .type)
            try c.encode(text, forKey: .text)
        case .toolUse(let id, let name, let input, let opaque):
            try c.encode("tool_use", forKey: .type)
            try c.encode(id, forKey: .id)
            try c.encode(name, forKey: .name)
            try c.encode(input, forKey: .input)
            try c.encodeIfPresent(opaque, forKey: .opaque)
        case .toolResult(let id, let content, let isError):
            try c.encode("tool_result", forKey: .type)
            try c.encode(id, forKey: .id)
            try c.encode(content, forKey: .content)
            if isError { try c.encode(true, forKey: .isError) }
        }
    }
}

public struct LLMMessage: Codable, Hashable, Sendable {
    public enum Role: String, Codable, Sendable { case user, assistant }

    public var role: Role
    public var content: [ContentBlock]

    public init(role: Role, content: [ContentBlock]) {
        self.role = role
        self.content = content
    }

    public static func user(_ text: String) -> LLMMessage { LLMMessage(role: .user, content: [.text(text)]) }
    public static func assistant(_ text: String) -> LLMMessage { LLMMessage(role: .assistant, content: [.text(text)]) }

    /// All the text blocks, joined.
    public var text: String {
        content.compactMap { if case .text(let text) = $0 { return text } else { return nil } }
            .joined(separator: "\n")
    }

    public var toolUses: [(id: String, name: String, input: JSONValue)] {
        content.compactMap {
            if case .toolUse(let id, let name, let input, _) = $0 { return (id, name, input) }
            return nil
        }
    }
}

/// A tool the model may call.
public struct ToolSpec: Hashable, Sendable {
    public var name: String
    public var description: String
    public var inputSchema: JSONValue

    public init(name: String, description: String, inputSchema: JSONValue) {
        self.name = name
        self.description = description
        self.inputSchema = inputSchema
    }
}

/// Tokens a turn used.
public struct Usage: Codable, Hashable, Sendable {
    /// Input tokens read fresh, not from the prompt cache.
    public var inputTokens: Int
    public var outputTokens: Int
    /// Input tokens written to the prompt cache.
    public var cacheWriteTokens: Int
    /// Input tokens read back from the prompt cache.
    public var cacheReadTokens: Int

    public init(inputTokens: Int = 0, outputTokens: Int = 0, cacheWriteTokens: Int = 0, cacheReadTokens: Int = 0) {
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.cacheWriteTokens = cacheWriteTokens
        self.cacheReadTokens = cacheReadTokens
    }

    /// Every token, cached or not.
    public var total: Int { inputTokens + outputTokens + cacheWriteTokens + cacheReadTokens }

    public static func + (lhs: Usage, rhs: Usage) -> Usage {
        Usage(
            inputTokens: lhs.inputTokens + rhs.inputTokens,
            outputTokens: lhs.outputTokens + rhs.outputTokens,
            cacheWriteTokens: lhs.cacheWriteTokens + rhs.cacheWriteTokens,
            cacheReadTokens: lhs.cacheReadTokens + rhs.cacheReadTokens
        )
    }

    /// Usage as Anthropic reports it, from the API or Claude Code: input
    /// tokens exclude the cache.
    public static func anthropic(_ value: JSONValue?) -> Usage {
        Usage(
            inputTokens: value?["input_tokens"]?.int ?? 0,
            outputTokens: value?["output_tokens"]?.int ?? 0,
            cacheWriteTokens: value?["cache_creation_input_tokens"]?.int ?? 0,
            cacheReadTokens: value?["cache_read_input_tokens"]?.int ?? 0
        )
    }

    /// Usage where input includes the cached part, as OpenAI and Gemini
    /// report it: the cached part is moved out of input.
    public static func includingCache(input: Int, output: Int, cached: Int) -> Usage {
        let cached = min(max(cached, 0), input)
        return Usage(inputTokens: input - cached, outputTokens: output, cacheReadTokens: cached)
    }

    private enum CodingKeys: String, CodingKey { case inputTokens, outputTokens, cacheWriteTokens, cacheReadTokens }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        inputTokens = c.value(.inputTokens, or: 0)
        outputTokens = c.value(.outputTokens, or: 0)
        cacheWriteTokens = c.value(.cacheWriteTokens, or: 0)
        cacheReadTokens = c.value(.cacheReadTokens, or: 0)
    }
}

public struct LLMRequest: Sendable {
    public var model: String
    public var system: String
    public var messages: [LLMMessage]
    public var tools: [ToolSpec]
    public var maxTokens: Int
    public var effort: Effort?

    public init(
        model: String,
        system: String,
        messages: [LLMMessage],
        tools: [ToolSpec] = [],
        maxTokens: Int = 16_000,
        effort: Effort? = nil
    ) {
        self.model = model
        self.system = system
        self.messages = messages
        self.tools = tools
        self.maxTokens = maxTokens
        self.effort = effort
    }
}

public struct LLMResponse: Sendable {
    public var message: LLMMessage
    public var usage: Usage

    public init(message: LLMMessage, usage: Usage) {
        self.message = message
        self.usage = usage
    }
}

/// One model API.
public protocol LLMClient: Sendable {
    func complete(_ request: LLMRequest) async throws -> LLMResponse
}

public enum LLMError: Error, Equatable, CustomStringConvertible {
    case missingKey(Provider)
    case http(status: Int, body: String)
    case malformed(String)

    public var description: String {
        switch self {
        case .missingKey(let provider): return "No \(provider.displayName) API key. Add one in Settings > Accounts."
        case .http(let status, let body): return "The model API answered \(status): \(body.prefix(400))"
        case .malformed(let what): return "Could not read the model's answer: \(what)"
        }
    }
}

// MARK: - HTTP

/// Sends one HTTP request. A protocol so tests can answer from fixtures.
public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, Int)
}

public struct URLSessionTransport: HTTPTransport {
    public init() {}

    public func send(_ request: URLRequest) async throws -> (Data, Int) {
        try await withCheckedThrowingContinuation { continuation in
            URLSession.shared.dataTask(with: request) { data, response, error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                    continuation.resume(returning: (data ?? Data(), status))
                }
            }.resume()
        }
    }
}

extension HTTPTransport {
    /// POSTs `body` as JSON and returns the JSON answer, throwing on a non-2xx.
    func postJSON(_ url: URL, headers: [String: String], body: JSONValue, timeout: TimeInterval = 600) async throws -> JSONValue {
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        request.httpBody = Data(body.jsonText.utf8)
        return try await decode(send(request))
    }

    func getJSON(_ url: URL, headers: [String: String] = [:]) async throws -> JSONValue {
        var request = URLRequest(url: url, timeoutInterval: 30)
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        return try await decode(send(request))
    }

    private func decode(_ answer: (Data, Int)) throws -> JSONValue {
        let (data, status) = answer
        guard (200..<300).contains(status) else {
            throw LLMError.http(status: status, body: String(decoding: data, as: UTF8.self))
        }
        guard let json = JSONValue.parse(data) else { throw LLMError.malformed("not JSON") }
        return json
    }
}
