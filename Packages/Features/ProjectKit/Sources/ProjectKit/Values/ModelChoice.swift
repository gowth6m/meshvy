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
    /// OpenConvoy's own agent loop over a model API. Reaches every model in the
    /// catalog, and needs that provider's API key.
    case api

    public var displayName: String {
        switch self {
        case .claudeCode: return "Claude Code"
        case .codex: return "Codex"
        case .antigravity: return "Antigravity"
        case .grokBuild: return "Grok Build"
        case .api: return "API"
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
        case .api: return nil
        }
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
    ///     openrouter:deepseek/deepseek-v4.1
    ///     anthropic:claude-sonnet-5-5
    public var spec: String {
        switch runtime {
        case .api: return "\(provider.rawValue):\(model)"
        default: return "\(runtime.rawValue):\(model)"
        }
    }

    /// Parses `spec`. `agy`, `claude` and `grok` are accepted as short names, and an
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
