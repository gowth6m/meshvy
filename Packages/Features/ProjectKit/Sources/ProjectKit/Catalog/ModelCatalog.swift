import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// One model the person can pick.
public struct CatalogModel: Codable, Hashable, Identifiable, Sendable {
    public var choice: ModelChoice
    public var name: String
    public var contextLength: Int?
    /// Whether the model can call tools. A model that can't is never offered
    /// for a coordinator or thread: it could neither start threads nor edit
    /// a file.
    public var supportsTools: Bool
    /// US dollars per million input and output tokens, when known.
    public var inputPrice: Double?
    public var outputPrice: Double?

    public init(
        choice: ModelChoice,
        name: String,
        contextLength: Int? = nil,
        supportsTools: Bool = true,
        inputPrice: Double? = nil,
        outputPrice: Double? = nil
    ) {
        self.choice = choice
        self.name = name
        self.contextLength = contextLength
        self.supportsTools = supportsTools
        self.inputPrice = inputPrice
        self.outputPrice = outputPrice
    }

    public var id: String { choice.spec }
}

/// Every model Meshvy can run, merged from each provider's own list and the
/// models each CLI ships with.
public struct ModelCatalog: Hashable, Sendable {
    public var models: [CatalogModel]
    /// Providers whose list could not be fetched, and why.
    public var failures: [Provider: String]

    public init(models: [CatalogModel] = ModelCatalog.builtIn, failures: [Provider: String] = [:]) {
        self.models = models
        self.failures = failures
    }

    /// Models a coordinator or thread can run on.
    public var usable: [CatalogModel] { models.filter(\.supportsTools) }

    public func models(for runtime: Runtime) -> [CatalogModel] {
        usable.filter { $0.choice.runtime == runtime }
    }

    public func model(_ choice: ModelChoice) -> CatalogModel? {
        models.first { $0.choice.runtime == choice.runtime && $0.choice.provider == choice.provider && $0.choice.model == choice.model }
    }

    /// Case-insensitive search over id and name; every word must match.
    public func search(_ query: String) -> [CatalogModel] {
        let words = query.lowercased().split(separator: " ").map(String.init)
        guard !words.isEmpty else { return usable }
        return usable.filter { model in
            let haystack = "\(model.choice.spec) \(model.name) \(model.choice.runtime.displayName)".lowercased()
            return words.allSatisfy(haystack.contains)
        }
    }

    /// Replaces one provider's API models, keeping everything else.
    public mutating func replace(_ provider: Provider, with fetched: [CatalogModel]) {
        models.removeAll { $0.choice.runtime == .api && $0.choice.provider == provider }
        models.append(contentsOf: fetched)
        failures[provider] = nil
    }

    /// Replaces one ACP agent's models with the ones it reported, keeping
    /// its default entry. `agent` is the custom agent's id for `.acp`.
    public mutating func replaceACP(_ runtime: Runtime, agent: String? = nil, with offered: [(id: String, name: String)]) {
        let prefix = agent.map { "\($0)/" }
        func belongs(_ model: CatalogModel) -> Bool {
            guard model.choice.runtime == runtime else { return false }
            guard let prefix else { return true }
            return model.choice.model.hasPrefix(prefix)
        }
        guard !offered.isEmpty else { return }
        models.removeAll { belongs($0) && $0.choice.acpParts.model != nil }
        for entry in offered {
            let id = prefix.map { $0 + entry.id } ?? entry.id
            let choice = ModelChoice(runtime: runtime, provider: .for(runtime, model: id), model: id)
            if model(choice) == nil {
                models.append(CatalogModel(choice: choice, name: entry.name))
            }
        }
    }

    /// Adds a default entry for each custom ACP agent, and drops entries for
    /// agents that were removed.
    public mutating func setCustomACPAgents(_ agents: [ACPAgent]) {
        let ids = Set(agents.map(\.id))
        models.removeAll { $0.choice.runtime == .acp && !ids.contains($0.choice.acpParts.agent) }
        for agent in agents {
            let choice = ModelChoice(runtime: .acp, provider: .guess(model: agent.id), model: agent.id)
            if model(choice) == nil {
                models.append(CatalogModel(choice: choice, name: "\(agent.name) (its default model)"))
            }
        }
    }

    // MARK: Built in

    /// What each CLI offers out of the box (checked 2026-12-21: Codex's list at
    /// learn.chatgpt.com/docs/models, Antigravity's from Google's docs). `agy
    /// models` and `codex` report the live list for an account; this is only
    /// the starting point, and a starting list for each API.
    /// Live lists replace the API entries once fetched; the CLI entries stay,
    /// because a CLI's models come from its own sign-in, not an API key.
    public static let builtIn: [CatalogModel] = {
        func cli(_ runtime: Runtime, _ model: String, _ name: String, _ context: Int? = nil) -> CatalogModel {
            CatalogModel(
                choice: ModelChoice(runtime: runtime, provider: Provider.native(to: runtime)!, model: model),
                name: name,
                contextLength: context
            )
        }
        func acp(_ runtime: Runtime, _ model: String, _ name: String) -> CatalogModel {
            CatalogModel(choice: ModelChoice(runtime: runtime, provider: .for(runtime, model: model), model: model), name: name)
        }
        return [
            cli(.claudeCode, "claude-opus-5-5", "Claude Opus 5.5", 1_000_000),
            cli(.claudeCode, "claude-fable-5-2", "Claude Fable 5.2", 1_000_000),
            cli(.claudeCode, "claude-sonnet-5-5", "Claude Sonnet 5.5", 1_000_000),
            cli(.claudeCode, "claude-haiku-5-5", "Claude Haiku 5.5", 200_000),
            cli(.codex, "gpt-6.3-astra", "GPT-6.3 Astra"),
            cli(.codex, "gpt-6.2-sol", "GPT-6.2 Sol"),
            cli(.codex, "gpt-6-luna", "GPT-6 Luna"),
            cli(.antigravity, "gemini-4", "Gemini 4"),
            cli(.antigravity, "gemini-3.8-flash", "Gemini 3.8 Flash"),
            cli(.antigravity, "gemini-3.1-pro", "Gemini 3.1 Pro"),
            // xAI's own list, docs.x.ai, checked 2026-12-22.
            cli(.grokBuild, "grok-4.7", "Grok 4.7", 500_000),
            cli(.grokBuild, "grok-4.3", "Grok 4.3", 1_000_000),
            // ACP agents run their own default until Meshvy has asked them
            // for their list (`ACPRuntime.models`).
            acp(.kiro, "default", "Kiro (its default model)"),
            acp(.opencode, "default", "OpenCode (its default model)"),
            CatalogModel(choice: .api(.anthropic, "claude-opus-5-5"), name: "Claude Opus 5.5", contextLength: 1_000_000),
            CatalogModel(choice: .api(.anthropic, "claude-sonnet-5-5"), name: "Claude Sonnet 5.5", contextLength: 1_000_000),
            CatalogModel(choice: .api(.anthropic, "claude-haiku-5-5"), name: "Claude Haiku 5.5", contextLength: 200_000),
            CatalogModel(choice: .api(.openai, "gpt-6.2-sol"), name: "GPT-6.2 Sol"),
            CatalogModel(choice: .api(.google, "gemini-3.1-pro"), name: "Gemini 3.1 Pro"),
            CatalogModel(choice: .api(.xai, "grok-4.7"), name: "Grok 4.7", contextLength: 500_000, inputPrice: 2, outputPrice: 6),
            CatalogModel(choice: .api(.xai, "grok-4.3"), name: "Grok 4.3", contextLength: 1_000_000, inputPrice: 1.25, outputPrice: 2.5),
        ]
    }()
}

// MARK: - Parsing each provider's list

extension ModelCatalog {
    /// OpenRouter's `GET /api/v1/models`: the richest list, with context,
    /// prices and whether tools are supported.
    public static func parseOpenRouter(_ json: JSONValue) -> [CatalogModel] {
        (json["data"]?.array ?? []).compactMap { entry in
            guard let id = entry["id"]?.string else { return nil }
            let parameters = entry["supported_parameters"]?.array?.compactMap(\.string) ?? []
            // Prices are dollars per token, as strings.
            func perMillion(_ value: JSONValue?) -> Double? {
                value?.double.map { ($0 * 1_000_000 * 1000).rounded() / 1000 }
            }
            return CatalogModel(
                choice: .api(.openrouter, id),
                name: entry["name"]?.string ?? id,
                contextLength: entry["context_length"]?.int,
                supportsTools: parameters.contains("tools"),
                inputPrice: perMillion(entry["pricing"]?["prompt"]),
                outputPrice: perMillion(entry["pricing"]?["completion"])
            )
        }
    }

    /// OpenAI's `GET /v1/models` lists ids only, including embedding, audio
    /// and image models, so chat models are picked out by name. xAI's list
    /// has the same shape, with image and voice models beside Grok.
    public static func parseOpenAI(_ json: JSONValue, provider: Provider = .openai) -> [CatalogModel] {
        let excluded = ["embedding", "tts", "whisper", "dall-e", "image", "audio", "realtime",
                        "moderation", "transcribe", "search", "davinci", "babbage", "sora"]
        return (json["data"]?.array ?? []).compactMap { entry in
            guard let id = entry["id"]?.string else { return nil }
            let lower = id.lowercased()
            if provider == .openai {
                let chat = lower.hasPrefix("gpt-") || lower.hasPrefix("o") && lower.dropFirst().first?.isNumber == true
                    || lower.hasPrefix("codex") || lower.hasPrefix("chatgpt")
                guard chat, !excluded.contains(where: lower.contains) else { return nil }
            }
            if provider == .xai {
                guard lower.hasPrefix("grok"), !["imagine", "voice", "image", "vision"].contains(where: lower.contains) else { return nil }
            }
            return CatalogModel(choice: .api(provider, id), name: id)
        }.sorted { $0.choice.model > $1.choice.model }
    }

    /// Anthropic's `GET /v1/models`.
    public static func parseAnthropic(_ json: JSONValue) -> [CatalogModel] {
        (json["data"]?.array ?? []).compactMap { entry in
            guard let id = entry["id"]?.string else { return nil }
            return CatalogModel(
                choice: .api(.anthropic, id),
                name: entry["display_name"]?.string ?? id,
                contextLength: entry["max_input_tokens"]?.int
            )
        }
    }

    /// The Gemini API's `models.list`.
    public static func parseGemini(_ json: JSONValue) -> [CatalogModel] {
        (json["models"]?.array ?? []).compactMap { entry in
            guard let fullName = entry["name"]?.string else { return nil }
            let methods = entry["supportedGenerationMethods"]?.array?.compactMap(\.string) ?? []
            guard methods.contains("generateContent") else { return nil }
            let id = fullName.hasPrefix("models/") ? String(fullName.dropFirst(7)) : fullName
            guard id.hasPrefix("gemini") else { return nil }
            return CatalogModel(
                choice: .api(.google, id),
                name: entry["displayName"]?.string ?? id,
                contextLength: entry["inputTokenLimit"]?.int,
                supportsTools: !id.contains("image") && !id.contains("tts") && !id.contains("embedding")
            )
        }
    }
}

// MARK: - Fetching

/// API keys and where the local server is.
public protocol CredentialSource: Sendable {
    func apiKey(for provider: Provider) -> String?
    var localServerURL: URL { get }
}

/// Keys from the environment: `ANTHROPIC_API_KEY`, `OPENAI_API_KEY`,
/// `GEMINI_API_KEY` (or `GOOGLE_API_KEY`), `XAI_API_KEY`, `OPENROUTER_API_KEY`, and
/// `MESHVY_LOCAL_URL` for a local server.
public struct EnvironmentCredentials: CredentialSource {
    public var environment: [String: String]

    public init(environment: [String: String] = ProcessInfo.processInfo.environment) {
        self.environment = environment
    }

    public func apiKey(for provider: Provider) -> String? {
        let names: [String]
        switch provider {
        case .anthropic: names = ["ANTHROPIC_API_KEY"]
        case .openai: names = ["OPENAI_API_KEY"]
        case .google: names = ["GEMINI_API_KEY", "GOOGLE_API_KEY"]
        case .xai: names = ["XAI_API_KEY"]
        case .openrouter: names = ["OPENROUTER_API_KEY"]
        case .local: names = ["MESHVY_LOCAL_API_KEY"]
        }
        return names.lazy.compactMap { environment[$0] }.first { !$0.isEmpty }
    }

    public var localServerURL: URL {
        environment["MESHVY_LOCAL_URL"].flatMap(URL.init(string:)) ?? OpenAICompatibleClient.defaultLocalURL
    }
}

public struct CatalogFetcher: Sendable {
    public var credentials: CredentialSource
    public var transport: HTTPTransport

    public init(credentials: CredentialSource, transport: HTTPTransport = URLSessionTransport()) {
        self.credentials = credentials
        self.transport = transport
    }

    /// Refreshes every provider it can reach. OpenRouter's list needs no key,
    /// so the catalog always has the full set of models to browse; running
    /// one still needs a key.
    public func refresh(_ catalog: ModelCatalog) async -> ModelCatalog {
        var catalog = catalog
        await withTaskGroup(of: (Provider, Result<[CatalogModel], Error>?).self) { group in
            for provider in Provider.allCases {
                group.addTask { (provider, await self.fetch(provider)) }
            }
            for await (provider, result) in group {
                switch result {
                case .success(let models)?: catalog.replace(provider, with: models)
                case .failure(let error)?: catalog.failures[provider] = String(describing: error)
                case nil: break
                }
            }
        }
        return catalog
    }

    /// nil when there is nothing to fetch with (no key).
    func fetch(_ provider: Provider) async -> Result<[CatalogModel], Error>? {
        do {
            switch provider {
            case .openrouter:
                let json = try await transport.getJSON(URL(string: "https://openrouter.ai/api/v1/models")!)
                return .success(ModelCatalog.parseOpenRouter(json))
            case .openai:
                guard let key = credentials.apiKey(for: .openai) else { return nil }
                let json = try await transport.getJSON(
                    URL(string: "https://api.openai.com/v1/models")!, headers: ["Authorization": "Bearer \(key)"])
                return .success(ModelCatalog.parseOpenAI(json))
            case .anthropic:
                guard let key = credentials.apiKey(for: .anthropic) else { return nil }
                let json = try await transport.getJSON(
                    URL(string: "https://api.anthropic.com/v1/models?limit=100")!,
                    headers: ["x-api-key": key, "anthropic-version": "2023-06-01"])
                return .success(ModelCatalog.parseAnthropic(json))
            case .google:
                guard let key = credentials.apiKey(for: .google) else { return nil }
                let json = try await transport.getJSON(
                    URL(string: "https://generativelanguage.googleapis.com/v1beta/models?pageSize=1000")!,
                    headers: ["x-goog-api-key": key])
                return .success(ModelCatalog.parseGemini(json))
            case .xai:
                guard let key = credentials.apiKey(for: .xai) else { return nil }
                let json = try await transport.getJSON(
                    URL(string: "https://api.x.ai/v1/models")!, headers: ["Authorization": "Bearer \(key)"])
                return .success(ModelCatalog.parseOpenAI(json, provider: .xai))
            case .local:
                // A local server is optional; its absence is not a failure.
                guard let json = try? await transport.getJSON(credentials.localServerURL.appendingPathComponent("models")) else {
                    return nil
                }
                return .success(ModelCatalog.parseOpenAI(json, provider: .local))
            }
        } catch {
            return .failure(error)
        }
    }
}

// MARK: - ACP agents

extension CatalogFetcher {
    /// Asks each installed ACP agent (Kiro, OpenCode, and the person's own)
    /// for its models. Each one is started once with a throwaway session, so
    /// this is run when the app opens, not on every refresh.
    public func refreshACP(_ catalog: ModelCatalog, custom: [ACPAgent]) async -> ModelCatalog {
        var catalog = catalog
        catalog.setCustomACPAgents(custom)
        var agents: [(Runtime, ACPAgent, String?)] = Runtime.allCases.compactMap { runtime in
            ACPAgent.builtIn(for: runtime).map { (runtime, $0, nil) }
        }
        agents += custom.map { (.acp, $0, $0.id) }
        await withTaskGroup(of: (Runtime, String?, [(id: String, name: String)]).self) { group in
            for (runtime, agent, id) in agents {
                guard let path = agent.locate() else { continue }
                group.addTask { (runtime, id, await ACPRuntime.models(of: agent, executable: path)) }
            }
            for await (runtime, id, offered) in group {
                catalog.replaceACP(runtime, agent: id, with: offered)
            }
        }
        return catalog
    }
}
