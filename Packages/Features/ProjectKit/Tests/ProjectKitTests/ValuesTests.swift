import Foundation
import Testing

@testable import ProjectKit

@Suite("Model choices and values")
struct ValuesTests {
    @Test("a spec names a CLI runtime or an API provider", arguments: [
        ("claude-code:claude-opus-5-5", Runtime.claudeCode, Provider.anthropic, "claude-opus-5-5"),
        ("claude:claude-haiku-5-5", .claudeCode, .anthropic, "claude-haiku-5-5"),
        ("codex:gpt-6.2-sol", .codex, .openai, "gpt-6.2-sol"),
        ("agy:gemini-4", .antigravity, .google, "gemini-4"),
        ("grok:grok-4.7", .grokBuild, .xai, "grok-4.7"),
        ("xai:grok-4.3", .api, .xai, "grok-4.3"),
        ("openrouter:deepseek/deepseek-v4.1", .api, .openrouter, "deepseek/deepseek-v4.1"),
        ("local:llama4:8b", .api, .local, "llama4:8b"),
    ])
    func parse(spec: String, runtime: Runtime, provider: Provider, model: String) throws {
        let choice = try #require(ModelChoice(spec: spec))
        #expect(choice.runtime == runtime)
        #expect(choice.provider == provider)
        #expect(choice.model == model)
        #expect(ModelChoice(spec: choice.spec) == choice)
    }

    @Test("an effort can follow the spec")
    func effort() throws {
        let choice = try #require(ModelChoice(spec: "codex:gpt-6.3-astra@high"))
        #expect(choice.model == "gpt-6.3-astra")
        #expect(choice.effort == .high)
    }

    @Test("nonsense is not a spec", arguments: ["", "gpt-6", "mystery:model", "openai:"])
    func invalid(spec: String) {
        #expect(ModelChoice(spec: spec) == nil)
    }

    @Test("JSON values round-trip, whole numbers stay whole")
    func json() throws {
        let value: JSONValue = ["a": 1, "b": [true, nil, "x"], "c": 1.5]
        let text = value.jsonText
        #expect(text == #"{"a":1,"b":[true,null,"x"],"c":1.5}"#)
        #expect(JSONValue.parse(text) == value)
    }

    @Test("a saved project missing newer fields still loads")
    func lenient() throws {
        let json = """
        {"settings":{"name":"Old","coordinatorModel":{"runtime":"claude-code","provider":"anthropic","model":"claude-opus-5-5"}},
         "coordinator":{"id":"coordinator","model":{"runtime":"api","provider":"openai","model":"gpt-6.2-sol"}}}
        """
        let state = try JSONDecoder().decode(ProjectState.self, from: Data(json.utf8))
        #expect(state.settings.name == "Old")
        #expect(state.settings.threadModel == state.settings.coordinatorModel)
        #expect(state.settings.maxRunningThreads == 4)
        #expect(state.threads.isEmpty)
        #expect(state.coordinator.messages.isEmpty)
    }

    @Test("thread state follows the last update, a pending question and resolution")
    func state() {
        let model = ModelChoice.api(.openai, "gpt-6.2-sol")
        var thread = Conversation(id: "t_1", title: "Fix login", model: model)
        #expect(thread.state(running: false) == .idle)
        #expect(thread.state(running: true) == .working)
        thread.messages.append(ChatMessage(author: Author(kind: .thread), text: "PR open", update: .ready))
        #expect(thread.state(running: false) == .ready)
        let decision = Decision(question: "Which?", options: [.init(label: "A", consequence: ""), .init(label: "B", consequence: "")], recommended: 0)
        thread.messages.append(ChatMessage(author: Author(kind: .thread), kind: .decision, text: "Which?", decision: decision))
        #expect(thread.state(running: false) == .waitingOnYou)
        thread.resolvedAt = Date()
        #expect(thread.state(running: false) == .resolved)
    }
}
