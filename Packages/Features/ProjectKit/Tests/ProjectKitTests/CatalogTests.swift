import Foundation
import Testing

@testable import ProjectKit

@Suite("Model catalog")
struct CatalogTests {
    @Test("OpenRouter's list carries tools support, context and prices per million")
    func openRouter() throws {
        let json = try #require(JSONValue.parse("""
        {"data":[
          {"id":"deepseek/deepseek-v4.1","name":"DeepSeek V4.1","context_length":128000,
           "pricing":{"prompt":"0.0000003","completion":"0.0000012"},"supported_parameters":["tools","temperature"]},
          {"id":"some/image-model","name":"Pictures","supported_parameters":["temperature"]}
        ]}
        """))
        let models = ModelCatalog.parseOpenRouter(json)
        #expect(models.count == 2)
        #expect(models[0].choice == .api(.openrouter, "deepseek/deepseek-v4.1"))
        #expect(models[0].supportsTools)
        #expect(models[0].contextLength == 128_000)
        #expect(models[0].inputPrice == 0.3)
        #expect(models[0].outputPrice == 1.2)
        #expect(!models[1].supportsTools)
    }

    @Test("OpenAI's list keeps chat models and drops the rest")
    func openAI() throws {
        let json = try #require(JSONValue.parse("""
        {"data":[{"id":"gpt-6.2-sol"},{"id":"text-embedding-3-large"},{"id":"o5"},{"id":"gpt-image-2"},{"id":"whisper-1"},{"id":"tts-2"}]}
        """))
        #expect(Set(ModelCatalog.parseOpenAI(json).map(\.choice.model)) == ["gpt-6.2-sol", "o5"])
    }

    @Test("xAI's list keeps Grok's chat models, not image or voice")
    func xai() throws {
        let json = try #require(JSONValue.parse(#"{"data":[{"id":"grok-4.7"},{"id":"grok-imagine-image-2.0"},{"id":"grok-voice-3.0"},{"id":"grok-4.3"}]}"#))
        let models = ModelCatalog.parseOpenAI(json, provider: .xai)
        #expect(Set(models.map(\.choice.model)) == ["grok-4.7", "grok-4.3"])
        #expect(models.allSatisfy { $0.choice.provider == .xai && $0.choice.runtime == .api })
    }

    @Test("Anthropic's and Gemini's lists")
    func anthropicAndGemini() throws {
        let anthropic = try #require(JSONValue.parse(#"{"data":[{"id":"claude-opus-5-5","display_name":"Claude Opus 5.5"}]}"#))
        #expect(ModelCatalog.parseAnthropic(anthropic).first?.name == "Claude Opus 5.5")

        let gemini = try #require(JSONValue.parse("""
        {"models":[
          {"name":"models/gemini-3.1-pro","displayName":"Gemini 3.1 Pro","inputTokenLimit":2000000,"supportedGenerationMethods":["generateContent"]},
          {"name":"models/text-embedding-005","supportedGenerationMethods":["embedContent"]}
        ]}
        """))
        let models = ModelCatalog.parseGemini(gemini)
        #expect(models.map(\.choice) == [.api(.google, "gemini-3.1-pro")])
        #expect(models.first?.contextLength == 2_000_000)
    }

    @Test("a live list replaces only that provider's API models")
    func replace() {
        var catalog = ModelCatalog()
        let cliCount = catalog.models.filter { $0.choice.runtime != .api }.count
        catalog.replace(.anthropic, with: [CatalogModel(choice: .api(.anthropic, "claude-new"), name: "New")])
        #expect(catalog.models.filter { $0.choice.runtime != .api }.count == cliCount)
        #expect(catalog.models.filter { $0.choice.provider == .anthropic && $0.choice.runtime == .api }.map(\.choice.model) == ["claude-new"])
    }

    @Test("search matches every word, and only models that can use tools")
    func search() {
        var catalog = ModelCatalog()
        catalog.replace(.openrouter, with: [
            CatalogModel(choice: .api(.openrouter, "deepseek/deepseek-v4.1"), name: "DeepSeek V4.1"),
            CatalogModel(choice: .api(.openrouter, "deepseek/janus"), name: "Janus", supportsTools: false),
        ])
        #expect(catalog.search("deepseek").map(\.choice.model) == ["deepseek/deepseek-v4.1"])
        #expect(catalog.search("codex sol").map(\.choice.spec) == ["codex:gpt-6.2-sol"])
    }

    @Test("fetching tolerates a provider that fails and skips one with no key")
    func fetch() async {
        let transport = FixedTransport { request in
            if request.url?.host == "openrouter.ai" {
                return (Data(#"{"data":[{"id":"x/y","supported_parameters":["tools"]}]}"#.utf8), 200)
            }
            return (Data("nope".utf8), 500)
        }
        let credentials = EnvironmentCredentials(environment: ["OPENAI_API_KEY": "k", "OPENCONVOY_LOCAL_URL": "http://127.0.0.1:9/v1"])
        let catalog = await CatalogFetcher(credentials: credentials, transport: transport).refresh(ModelCatalog())
        #expect(catalog.model(.api(.openrouter, "x/y")) != nil)
        #expect(catalog.failures[.openai] != nil)
        #expect(catalog.failures[.anthropic] == nil)
    }
}
