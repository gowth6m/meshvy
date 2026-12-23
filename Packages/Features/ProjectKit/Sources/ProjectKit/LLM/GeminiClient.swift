import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Google's Gemini API (`generateContent`).
public struct GeminiClient: LLMClient {
    public var apiKey: String
    public var baseURL: URL
    public var transport: HTTPTransport

    public init(
        apiKey: String,
        baseURL: URL = URL(string: "https://generativelanguage.googleapis.com/v1beta")!,
        transport: HTTPTransport = URLSessionTransport()
    ) {
        self.apiKey = apiKey
        self.baseURL = baseURL
        self.transport = transport
    }

    public func complete(_ request: LLMRequest) async throws -> LLMResponse {
        let model = request.model.hasPrefix("models/") ? String(request.model.dropFirst(7)) : request.model
        let url = baseURL.appendingPathComponent("models/\(model):generateContent")
        let json = try await transport.postJSON(url, headers: ["x-goog-api-key": apiKey], body: Self.body(for: request))
        return try Self.response(from: json)
    }

    static func body(for request: LLMRequest) -> JSONValue {
        // Gemini answers a function call by name, not id, so remember which
        // name each call id had.
        var names: [String: String] = [:]
        for message in request.messages {
            for call in message.toolUses { names[call.id] = call.name }
        }

        let contents: [JSONValue] = request.messages.map { message in
            let parts: [JSONValue] = message.content.map { block in
                switch block {
                case .text(let text):
                    return ["text": .string(text)]
                case .toolUse(let id, let name, let input, let opaque):
                    var part: [String: JSONValue] = ["functionCall": ["id": .string(id), "name": .string(name), "args": input]]
                    // Gemini 3 and later refuse a function call sent back
                    // without the signature it came with.
                    if let signature = opaque?["thoughtSignature"] { part["thoughtSignature"] = signature }
                    return .object(part)
                case .toolResult(let id, let content, let isError):
                    return [
                        "functionResponse": [
                            "id": .string(id),
                            "name": .string(names[id] ?? "tool"),
                            "response": isError ? ["error": .string(content)] : ["content": .string(content)],
                        ],
                    ]
                }
            }
            return ["role": .string(message.role == .assistant ? "model" : "user"), "parts": .array(parts)]
        }

        var body: [String: JSONValue] = [
            "contents": .array(contents),
            "generationConfig": ["maxOutputTokens": .number(Double(request.maxTokens))],
        ]
        if !request.system.isEmpty {
            body["systemInstruction"] = ["parts": [["text": .string(request.system)]]]
        }
        if !request.tools.isEmpty {
            body["tools"] = [[
                "functionDeclarations": .array(request.tools.map {
                    ["name": .string($0.name), "description": .string($0.description), "parameters": $0.inputSchema]
                }),
            ]]
        }
        return .object(body)
    }

    static func response(from json: JSONValue) throws -> LLMResponse {
        guard let candidate = json["candidates"]?[0] else {
            let reason = json["promptFeedback"]?["blockReason"]?.string
            throw LLMError.malformed(reason.map { "blocked: \($0)" } ?? "no candidates")
        }
        var blocks: [ContentBlock] = []
        for part in candidate["content"]?["parts"]?.array ?? [] {
            if let call = part["functionCall"], let name = call["name"]?.string {
                let opaque: JSONValue? = part["thoughtSignature"].map { ["thoughtSignature": $0] }
                blocks.append(.toolUse(
                    id: call["id"]?.string ?? Identifier.make("call"),
                    name: name,
                    input: call["args"] ?? [:],
                    opaque: opaque
                ))
            } else if let text = part["text"]?.string, part["thought"]?.bool != true {
                blocks.append(.text(text))
            }
        }
        let usage = Usage.includingCache(
            input: json["usageMetadata"]?["promptTokenCount"]?.int ?? 0,
            output: json["usageMetadata"]?["candidatesTokenCount"]?.int ?? 0,
            cached: json["usageMetadata"]?["cachedContentTokenCount"]?.int ?? 0
        )
        return LLMResponse(message: LLMMessage(role: .assistant, content: blocks), usage: usage)
    }
}
