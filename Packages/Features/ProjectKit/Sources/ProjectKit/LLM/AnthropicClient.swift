import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Anthropic's Messages API.
public struct AnthropicClient: LLMClient {
    public var apiKey: String
    public var baseURL: URL
    public var transport: HTTPTransport

    public init(
        apiKey: String,
        baseURL: URL = URL(string: "https://api.anthropic.com/v1")!,
        transport: HTTPTransport = URLSessionTransport()
    ) {
        self.apiKey = apiKey
        self.baseURL = baseURL
        self.transport = transport
    }

    public func complete(_ request: LLMRequest) async throws -> LLMResponse {
        let json = try await transport.postJSON(
            baseURL.appendingPathComponent("messages"),
            headers: ["x-api-key": apiKey, "anthropic-version": "2023-06-01"],
            body: Self.body(for: request)
        )
        return try Self.response(from: json)
    }

    static func body(for request: LLMRequest) -> JSONValue {
        var body: [String: JSONValue] = [
            "model": .string(request.model),
            "max_tokens": .number(Double(request.maxTokens)),
            "messages": .array(request.messages.map(message)),
        ]
        if !request.system.isEmpty { body["system"] = .string(request.system) }
        if !request.tools.isEmpty {
            body["tools"] = .array(request.tools.map {
                ["name": .string($0.name), "description": .string($0.description), "input_schema": $0.inputSchema]
            })
        }
        if let effort = request.effort {
            body["output_config"] = ["effort": .string(effort.rawValue)]
        }
        return .object(body)
    }

    private static func message(_ message: LLMMessage) -> JSONValue {
        let blocks: [JSONValue] = message.content.map { block in
            switch block {
            case .text(let text):
                return ["type": "text", "text": .string(text)]
            case .toolUse(let id, let name, let input, _):
                return ["type": "tool_use", "id": .string(id), "name": .string(name), "input": input]
            case .toolResult(let id, let content, let isError):
                return ["type": "tool_result", "tool_use_id": .string(id), "content": .string(content), "is_error": .bool(isError)]
            }
        }
        return ["role": .string(message.role.rawValue), "content": .array(blocks)]
    }

    static func response(from json: JSONValue) throws -> LLMResponse {
        guard let content = json["content"]?.array else { throw LLMError.malformed("no content") }
        let blocks: [ContentBlock] = content.compactMap { block in
            switch block["type"]?.string {
            case "text":
                return .text(block["text"]?.string ?? "")
            case "tool_use":
                guard let id = block["id"]?.string, let name = block["name"]?.string else { return nil }
                return .toolUse(id: id, name: name, input: block["input"] ?? [:], opaque: nil)
            default:
                return nil
            }
        }
        let usage = Usage(
            inputTokens: json["usage"]?["input_tokens"]?.int ?? 0,
            outputTokens: json["usage"]?["output_tokens"]?.int ?? 0
        )
        return LLMResponse(message: LLMMessage(role: .assistant, content: blocks), usage: usage)
    }
}
