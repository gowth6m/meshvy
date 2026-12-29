import Foundation

/// How a coordinator or thread is run.
public enum Runtime: String, Codable, CaseIterable, Hashable, Sendable {
    /// Anthropic's `claude` CLI, headless, on the person's own sign-in.
    case claudeCode = "claude-code"
    /// OpenAI's `codex` CLI, headless, on the person's own sign-in.
    case codex
    /// Google's Antigravity CLI (`agy`), which replaced Gemini CLI for
    /// individual accounts in June 2026.
    case antigravity
    /// xAI's Grok Build CLI (`grok`), headless, on a SuperGrok or X Premium+
    /// sign-in.
    case grokBuild = "grok-build"
    /// Amazon's Kiro CLI (`kiro-cli acp`), through the Agent Client Protocol.
    case kiro
    /// OpenCode (`opencode acp`), through the Agent Client Protocol. Its
    /// models are `provider/model`, from whichever providers it is signed in to.
    case opencode
    /// Any other agent that speaks the Agent Client Protocol, added in
    /// Settings ▸ Models. The model is `<agent id>` or `<agent id>/<model>`.
    case acp
    /// Meshvy's own agent loop over a model API. Reaches every model in the
    /// catalog, and needs that provider's API key.
    case api

    public var displayName: String {
        switch self {
        case .claudeCode: return "Claude Code"
        case .codex: return "Codex"
        case .antigravity: return "Antigravity"
        case .grokBuild: return "Grok Build"
        case .kiro: return "Kiro"
        case .opencode: return "OpenCode"
        case .acp: return "ACP agent"
        case .api: return "API"
        }
    }

    /// Whether this runtime is driven over the Agent Client Protocol.
    public var isACP: Bool {
        switch self {
        case .kiro, .opencode, .acp: return true
        default: return false
        }
    }
}

/// Who serves the model.
public enum Provider: String, Codable, CaseIterable, Hashable, Sendable {
    case anthropic
    case openai
    case google
    /// xAI's API, for Grok.
    case xai
    /// One key, hundreds of models from every lab.
    case openrouter
    /// An OpenAI-compatible server on this Mac, such as Ollama or LM Studio.
    case local

    public var displayName: String {
        switch self {
        case .anthropic: return "Anthropic"
        case .openai: return "OpenAI"
        case .google: return "Google"
        case .xai: return "xAI"
        case .openrouter: return "OpenRouter"
        case .local: return "Local"
        }
    }

    /// The provider a CLI runtime's models come from.
    public static func native(to runtime: Runtime) -> Provider? {
        switch runtime {
        case .claudeCode: return .anthropic
        case .codex: return .openai
        case .antigravity: return .google
        case .grokBuild: return .xai
        // Kiro's models are Anthropic's.
        case .kiro: return .anthropic
        case .opencode, .acp, .api: return nil
        }
    }

    /// The lab a model id most likely comes from, for an agent that serves
    /// models from many (OpenCode, other ACP agents). Only used for labels and
    /// colours; nothing is sent to this provider.
    public static func guess(model: String) -> Provider {
        let id = model.lowercased()
        let name = id.split(separator: "/").last.map(String.init) ?? id
        if id.hasPrefix("anthropic/") || name.contains("claude") { return .anthropic }
        if id.hasPrefix("openai/") || name.hasPrefix("gpt") || name.hasPrefix("o3") || name.hasPrefix("o4") { return .openai }
        if id.hasPrefix("google/") || name.contains("gemini") { return .google }
        if id.hasPrefix("xai/") || name.contains("grok") { return .xai }
        if id.hasPrefix("ollama/") || id.hasPrefix("lmstudio/") { return .local }
        return .openrouter
    }

    /// The provider recorded for a model run by `runtime`.
    public static func `for`(_ runtime: Runtime, model: String) -> Provider {
        native(to: runtime) ?? guess(model: model)
    }
}

/// How hard the model should think, where the model supports it.
public enum Effort: String, Codable, CaseIterable, Hashable, Sendable {
    case low, medium, high, max
}

/// A runtime, a provider and a model: everything needed to run one
/// coordinator or thread.
public struct ModelChoice: Codable, Hashable, Sendable {
    public var runtime: Runtime
    public var provider: Provider
    /// The provider's own id for the model, such as `claude-opus-5-5`,
    /// `gpt-6.2-sol` or `deepseek/deepseek-v4.1` on OpenRouter.
    public var model: String
    public var effort: Effort?

    public init(runtime: Runtime, provider: Provider, model: String, effort: Effort? = nil) {
        self.runtime = runtime
        self.provider = provider
        self.model = model
        self.effort = effort
    }

    public static func api(_ provider: Provider, _ model: String, effort: Effort? = nil) -> ModelChoice {
        ModelChoice(runtime: .api, provider: provider, model: model, effort: effort)
    }

    /// A short, stable text form: `runtime:model` for a CLI, `provider:model`
    /// for the API. This is what the coordinator writes when it picks a model
    /// for a thread, and what the person types in a model field.
    ///
    ///     claude-code:claude-opus-5-5
    ///     codex:gpt-6.2-sol
    ///     antigravity:gemini-4
    ///     grok-build:grok-4.7
    ///     kiro:claude-sonnet-5-5
    ///     opencode:anthropic/claude-sonnet-5-5
    ///     acp:my-agent/some-model
    ///     openrouter:deepseek/deepseek-v4.1
    ///     anthropic:claude-sonnet-5-5
    public var spec: String {
        switch runtime {
        case .api: return "\(provider.rawValue):\(model)"
        default: return "\(runtime.rawValue):\(model)"
        }
    }

    /// Parses `spec`. `agy`, `claude`, `grok` and `kiro-cli` are accepted as short names, and an
    /// effort can follow after `@`: `codex:gpt-6.2-sol@high`.
    public init?(spec raw: String) {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var effort: Effort?
        if let at = text.lastIndex(of: "@"), let parsed = Effort(rawValue: String(text[text.index(after: at)...]).lowercased()) {
            effort = parsed
            text = String(text[..<at])
        }
        guard let colon = text.firstIndex(of: ":") else { return nil }
        let head = text[..<colon].lowercased()
        let model = String(text[text.index(after: colon)...])
        guard !model.isEmpty else { return nil }

        switch head {
        case "claude-code", "claude", "claudecode":
            self.init(runtime: .claudeCode, provider: .anthropic, model: model, effort: effort)
        case "codex":
            self.init(runtime: .codex, provider: .openai, model: model, effort: effort)
        case "antigravity", "agy":
            self.init(runtime: .antigravity, provider: .google, model: model, effort: effort)
        case "grok-build", "grok", "grokbuild":
            self.init(runtime: .grokBuild, provider: .xai, model: model, effort: effort)
        case "kiro", "kiro-cli":
            self.init(runtime: .kiro, provider: .anthropic, model: model, effort: effort)
        case "opencode":
            self.init(runtime: .opencode, provider: .guess(model: model), model: model, effort: effort)
        case "acp":
            self.init(runtime: .acp, provider: .guess(model: model), model: model, effort: effort)
        default:
            guard let provider = Provider(rawValue: head) else { return nil }
            self.init(runtime: .api, provider: provider, model: model, effort: effort)
        }
    }

    /// What the UI shows on a badge: `Claude Code · claude-opus-5-5`.
    public var label: String {
        switch runtime {
        case .api: return "\(provider.displayName) · \(model)"
        default: return "\(runtime.displayName) · \(model)"
        }
    }
}
