import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The Chat Completions API, which OpenAI, OpenRouter, Ollama, LM Studio and
/// most other servers speak.
public struct OpenAICompatibleClient: LLMClient {
    public var apiKey: String?
    public var baseURL: URL
    public var flavor: Provider
    public var transport: HTTPTransport

    public init(apiKey: String?, baseURL: URL, flavor: Provider, transport: HTTPTransport = URLSessionTransport()) {
        self.apiKey = apiKey
        self.baseURL = baseURL
        self.flavor = flavor
        self.transport = transport
    }

    public static func openAI(apiKey: String, transport: HTTPTransport = URLSessionTransport()) -> Self {
        Self(apiKey: apiKey, baseURL: URL(string: "https://api.openai.com/v1")!, flavor: .openai, transport: transport)
    }

    public static func openRouter(apiKey: String, transport: HTTPTransport = URLSessionTransport()) -> Self {
        Self(apiKey: apiKey, baseURL: URL(string: "https://openrouter.ai/api/v1")!, flavor: .openrouter, transport: transport)
    }

    /// xAI's API speaks Chat Completions at its own address.
    public static func xAI(apiKey: String, transport: HTTPTransport = URLSessionTransport()) -> Self {
        Self(apiKey: apiKey, baseURL: URL(string: "https://api.x.ai/v1")!, flavor: .xai, transport: transport)
    }

    /// Ollama's default address. LM Studio listens on port 1234 instead.
    public static let defaultLocalURL = URL(string: "http://localhost:11434/v1")!

    public func complete(_ request: LLMRequest) async throws -> LLMResponse {
        var headers: [String: String] = [:]
        if let apiKey, !apiKey.isEmpty { headers["Authorization"] = "Bearer \(apiKey)" }
        if flavor == .openrouter {
            // OpenRouter shows these on its dashboard; they are optional.
            headers["HTTP-Referer"] = "https://github.com/gowth6m/openconvoy"
            headers["X-Title"] = "OpenConvoy"
        }
        let json = try await transport.postJSON(
            baseURL.appendingPathComponent("chat/completions"),
            headers: headers,
            body: Self.body(for: request, flavor: flavor)
        )
        return try Self.response(from: json)
    }

    static func body(for request: LLMRequest, flavor: Provider) -> JSONValue {
        var messages: [JSONValue] = []
        if !request.system.isEmpty {
            messages.append(["role": "system", "content": .string(request.system)])
        }
        for message in request.messages {
            messages.append(contentsOf: wire(message))
        }

        var body: [String: JSONValue] = [
            "model": .string(request.model),
            "messages": .array(messages),
        ]
        // OpenAI's reasoning models refuse `max_tokens`; everyone else still
        // expects it.
        body[flavor == .openai ? "max_completion_tokens" : "max_tokens"] = .number(Double(request.maxTokens))
        if !request.tools.isEmpty {
            body["tools"] = .array(request.tools.map {
                [
                    "type": "function",
                    "function": ["name": .string($0.name), "description": .string($0.description), "parameters": $0.inputSchema],
                ]
            })
        }
        if let effort = request.effort {
            switch flavor {
            case .openai:
                body["reasoning_effort"] = .string(effort == .max ? "high" : effort.rawValue)
            case .openrouter:
                body["reasoning"] = ["effort": .string(effort == .max ? "high" : effort.rawValue)]
            default:
                break
            }
        }
        return .object(body)
    }

    /// One neutral message can become several wire messages: tool results are
    /// each their own `tool` message.
    private static func wire(_ message: LLMMessage) -> [JSONValue] {
        switch message.role {
        case .assistant:
            var out: [String: JSONValue] = ["role": "assistant"]
            let text = message.text
            out["content"] = text.isEmpty ? .null : .string(text)
            let calls = message.toolUses
            if !calls.isEmpty {
                out["tool_calls"] = .array(calls.map {
                    [
                        "id": .string($0.id),
                        "type": "function",
                        "function": ["name": .string($0.name), "arguments": .string($0.input.jsonText)],
                    ]
                })
            }
            return [.object(out)]
        case .user:
            var out: [JSONValue] = []
            var text: [String] = []
            for block in message.content {
                switch block {
                case .text(let value): text.append(value)
                case .toolResult(let id, let content, let isError):
                    out.append(["role": "tool", "tool_call_id": .string(id), "content": .string(isError ? "Error: \(content)" : content)])
                case .toolUse: break
                }
            }
            if !text.isEmpty { out.append(["role": "user", "content": .string(text.joined(separator: "\n"))]) }
            return out
        }
    }

    static func response(from json: JSONValue) throws -> LLMResponse {
        guard let message = json["choices"]?[0]?["message"] else {
            if let error = json["error"]?["message"]?.string { throw LLMError.malformed(error) }
            throw LLMError.malformed("no choices")
        }
        var blocks: [ContentBlock] = []
        if let text = message["content"]?.string, !text.isEmpty { blocks.append(.text(text)) }
        for call in message["tool_calls"]?.array ?? [] {
            guard let name = call["function"]?["name"]?.string else { continue }
            let arguments = call["function"]?["arguments"]
            // Arguments arrive as JSON text; a few local servers send an object.
            let input = arguments?.string.flatMap(JSONValue.parse) ?? arguments?.object.map(JSONValue.object) ?? [:]
            blocks.append(.toolUse(id: call["id"]?.string ?? Identifier.make("call"), name: name, input: input, opaque: nil))
        }
        let usage = Usage.includingCache(
            input: json["usage"]?["prompt_tokens"]?.int ?? 0,
            output: json["usage"]?["completion_tokens"]?.int ?? 0,
            cached: json["usage"]?["prompt_tokens_details"]?["cached_tokens"]?.int ?? 0
        )
        return LLMResponse(message: LLMMessage(role: .assistant, content: blocks), usage: usage)
    }
}
