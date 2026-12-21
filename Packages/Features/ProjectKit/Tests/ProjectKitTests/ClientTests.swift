import Foundation
import Testing

@testable import ProjectKit

@Suite("Model API clients")
struct ClientTests {
    let tools = [ToolSpec(name: "post_message", description: "Say it", inputSchema: Schema.object(["text": Schema.string("t")], required: ["text"]))]

    /// A turn that called a tool and got its result.
    var history: [LLMMessage] {
        [
            .user("hello"),
            LLMMessage(role: .assistant, content: [
                .text("Looking."),
                .toolUse(id: "c1", name: "post_message", input: ["text": "hi"], opaque: ["thoughtSignature": "sig=="]),
            ]),
            LLMMessage(role: .user, content: [.toolResult(id: "c1", content: "Posted.", isError: false)]),
        ]
    }

    @Test("Anthropic: system, tools, tool_use and tool_result blocks, effort")
    func anthropicBody() {
        let body = AnthropicClient.body(for: LLMRequest(model: "claude-opus-5-5", system: "brief", messages: history, tools: tools, effort: .high))
        #expect(body["system"] == "brief")
        #expect(body["tools"]?[0]?["input_schema"]?["type"] == "object")
        #expect(body["messages"]?[1]?["content"]?[1]?["type"] == "tool_use")
        #expect(body["messages"]?[2]?["content"]?[0]?["tool_use_id"] == "c1")
        #expect(body["output_config"]?["effort"] == "high")
    }

    @Test("Anthropic: reads text, tool calls and usage")
    func anthropicResponse() throws {
        let json = try #require(JSONValue.parse("""
        {"content":[{"type":"text","text":"On it."},{"type":"tool_use","id":"tu_1","name":"post_message","input":{"text":"x"}}],
         "usage":{"input_tokens":12,"output_tokens":3}}
        """))
        let response = try AnthropicClient.response(from: json)
        #expect(response.message.text == "On it.")
        #expect(response.message.toolUses.first?.name == "post_message")
        #expect(response.usage == Usage(inputTokens: 12, outputTokens: 3))
    }

    @Test("Chat Completions: system first, tool calls as JSON text, each result its own tool message")
    func openAIBody() {
        let body = OpenAICompatibleClient.body(for: LLMRequest(model: "gpt-6.2-sol", system: "brief", messages: history, tools: tools, effort: .low), flavor: .openai)
        let messages = body["messages"]?.array ?? []
        #expect(messages.map { $0["role"]?.string } == ["system", "user", "assistant", "tool"])
        #expect(messages[2]["tool_calls"]?[0]?["function"]?["arguments"] == #"{"text":"hi"}"#)
        #expect(messages[3]["tool_call_id"] == "c1")
        #expect(body["max_completion_tokens"] != nil)
        #expect(body["reasoning_effort"] == "low")
        #expect(body["tools"]?[0]?["function"]?["parameters"]?["type"] == "object")

        let router = OpenAICompatibleClient.body(for: LLMRequest(model: "x/y", system: "", messages: history, effort: .high), flavor: .openrouter)
        #expect(router["max_tokens"] != nil)
        #expect(router["reasoning"]?["effort"] == "high")
        #expect(router["messages"]?[0]?["role"] == "user")
    }

    @Test("Chat Completions: reads tool calls whose arguments are text")
    func openAIResponse() throws {
        let json = try #require(JSONValue.parse("""
        {"choices":[{"message":{"content":null,"tool_calls":[{"id":"call_9","type":"function","function":{"name":"start_thread","arguments":"{\\"title\\":\\"Fix it\\"}"}}]}}],
         "usage":{"prompt_tokens":7,"completion_tokens":2}}
        """))
        let response = try OpenAICompatibleClient.response(from: json)
        #expect(response.message.toolUses.first?.id == "call_9")
        #expect(response.message.toolUses.first?.input["title"] == "Fix it")
        #expect(response.usage.inputTokens == 7)
    }

    @Test("Gemini: model role, function responses by name, thought signatures sent back")
    func geminiBody() {
        let body = GeminiClient.body(for: LLMRequest(model: "gemini-3.1-pro", system: "brief", messages: history, tools: tools))
        #expect(body["systemInstruction"]?["parts"]?[0]?["text"] == "brief")
        #expect(body["contents"]?[1]?["role"] == "model")
        #expect(body["contents"]?[1]?["parts"]?[1]?["thoughtSignature"] == "sig==")
        #expect(body["contents"]?[2]?["parts"]?[0]?["functionResponse"]?["name"] == "post_message")
        #expect(body["tools"]?[0]?["functionDeclarations"]?[0]?["name"] == "post_message")
    }

    @Test("Gemini: reads function calls with their signature, skips thoughts")
    func geminiResponse() throws {
        let json = try #require(JSONValue.parse("""
        {"candidates":[{"content":{"role":"model","parts":[
          {"text":"thinking...","thought":true},
          {"functionCall":{"name":"list_threads","args":{}},"thoughtSignature":"abc"},
          {"text":"Done."}]}}],
         "usageMetadata":{"promptTokenCount":5,"candidatesTokenCount":4}}
        """))
        let response = try GeminiClient.response(from: json)
        #expect(response.message.text == "Done.")
        guard case .toolUse(_, let name, _, let opaque) = response.message.content[0] else {
            Issue.record("expected a tool call first")
            return
        }
        #expect(name == "list_threads")
        #expect(opaque?["thoughtSignature"] == "abc")
    }

    @Test("a non-2xx answer becomes an error with the body")
    func httpError() async {
        let transport = FixedTransport { _ in (Data(#"{"error":"bad key"}"#.utf8), 401) }
        let client = OpenAICompatibleClient.openRouter(apiKey: "k", transport: transport)
        await #expect(throws: LLMError.http(status: 401, body: #"{"error":"bad key"}"#)) {
            _ = try await client.complete(LLMRequest(model: "x", system: "", messages: [.user("hi")]))
        }
        #expect(transport.requests.first?.value(forHTTPHeaderField: "Authorization") == "Bearer k")
    }

    @Test("the right client and key for each provider")
    func factory() throws {
        let runtimes = StandardRuntimes(credentials: EnvironmentCredentials(environment: ["GEMINI_API_KEY": "g"]))
        #expect(try runtimes.client(for: .google) is GeminiClient)
        #expect(try runtimes.client(for: .local) is OpenAICompatibleClient)
        #expect(throws: LLMError.missingKey(.openai)) { try runtimes.client(for: .openai) }
        #expect(throws: RuntimeError.self) { try runtimes.runtime(for: ModelChoice(spec: "codex:gpt-6.2-sol")!) }
    }
}
