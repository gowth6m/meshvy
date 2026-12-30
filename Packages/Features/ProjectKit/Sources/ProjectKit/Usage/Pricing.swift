import Foundation

/// The AI lab behind a model, whichever way it is reached. Usage and limits
/// are pooled per lab: a Claude Code thread, an Anthropic API thread and an
/// OpenRouter thread on a Claude model all count toward Anthropic.
public enum Lab: String, Codable, CaseIterable, Hashable, Sendable, Identifiable {
    case anthropic, openai, google, xai
    /// Any other lab, reached through OpenRouter (DeepSeek, Mistral, Qwen...).
    case other
    /// A model served on this Mac.
    case local

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .anthropic: return "Anthropic"
        case .openai: return "OpenAI"
        case .google: return "Google"
        case .xai: return "xAI"
        case .other: return "Other labs"
        case .local: return "Local"
        }
    }

    /// What the lab's subscription is called, for the limits line.
    public var subscriptionName: String? {
        switch self {
        case .anthropic: return "Claude plan"
        case .openai: return "ChatGPT plan"
        case .google: return "Google AI plan"
        case .xai: return "SuperGrok plan"
        case .other, .local: return nil
        }
    }

    public init(_ choice: ModelChoice) {
        switch choice.provider {
        case .anthropic: self = .anthropic
        case .openai: self = .openai
        case .google: self = .google
        case .xai: self = .xai
        case .local: self = .local
        case .openrouter:
            // OpenRouter ids are `vendor/model`.
            let vendor = choice.model.split(separator: "/").first.map { $0.lowercased() } ?? ""
            switch vendor {
            case "anthropic": self = .anthropic
            case "openai": self = .openai
            case "google": self = .google
            case "x-ai", "xai": self = .xai
            default: self = .other
            }
        }
    }
}

/// Who pays for a turn.
public enum Billing: String, Codable, CaseIterable, Hashable, Sendable {
    /// The person's own plan, through the lab's CLI. Costs are what the same
    /// tokens would cost on the API; the real limit is the plan's.
    case subscription
    /// OpenConvoy's agent loop on the lab's API key: costs are real spend.
    case api
    /// Through OpenRouter's key: real spend.
    case openRouter
    /// A local server: free.
    case local

    public init(_ choice: ModelChoice) {
        switch (choice.runtime, choice.provider) {
        case (.api, .openrouter): self = .openRouter
        case (.api, .local): self = .local
        case (.api, _): self = .api
        default: self = .subscription
        }
    }

    public var displayName: String {
        switch self {
        case .subscription: return "Subscription"
        case .api: return "API key"
        case .openRouter: return "OpenRouter"
        case .local: return "Local"
        }
    }
}

/// US dollars per million tokens.
public struct ModelPrice: Codable, Hashable, Sendable {
    public var input: Double
    public var output: Double
    public var cacheWrite: Double
    public var cacheRead: Double

    public init(input: Double, output: Double, cacheWrite: Double? = nil, cacheRead: Double? = nil) {
        self.input = input
        self.output = output
        self.cacheWrite = cacheWrite ?? input
        self.cacheRead = cacheRead ?? input
    }

    /// What `usage` costs at this price, in dollars.
    public func cost(_ usage: Usage) -> Double {
        (Double(usage.inputTokens) * input
            + Double(usage.outputTokens) * output
            + Double(usage.cacheWriteTokens) * cacheWrite
            + Double(usage.cacheReadTokens) * cacheRead) / 1_000_000
    }
}

/// List prices for the models OpenConvoy ships with, for cost estimates. Base
/// rates only: long-prompt tiers, batch and priority rates are left out.
public enum Pricing {
    struct Entry {
        var key: String
        var price: ModelPrice
        /// When this price starts; the latest one in force wins.
        var since: Date?
    }

    private static func day(_ text: String) -> Date {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withFullDate]
        return formatter.date(from: text)!
    }

    /// Checked 2026-12-29 on each lab's pricing page: platform.claude.com,
    /// developers.openai.com/api/docs/pricing, ai.google.dev/pricing, and
    /// docs.x.ai (via the catalog). Keys are model ids with dots as dashes;
    /// the longest key that starts an id wins, so dated ids match too.
    static let table: [Entry] = [
        Entry(key: "claude-fable-5-2", price: ModelPrice(input: 8, output: 40, cacheWrite: 10, cacheRead: 0.2)),
        Entry(key: "claude-mythos-5-2", price: ModelPrice(input: 8, output: 40, cacheWrite: 10, cacheRead: 0.2)),
        Entry(key: "claude-fable-5-1", price: ModelPrice(input: 10, output: 50, cacheWrite: 12.5, cacheRead: 0.25)),
        Entry(key: "claude-fable-5", price: ModelPrice(input: 10, output: 50, cacheWrite: 12.5, cacheRead: 1)),
        Entry(key: "claude-opus-5-6", price: ModelPrice(input: 4, output: 20, cacheWrite: 5, cacheRead: 0.2)),
        Entry(key: "claude-opus-5-5", price: ModelPrice(input: 4, output: 20, cacheWrite: 5, cacheRead: 0.2)),
        Entry(key: "claude-opus-5", price: ModelPrice(input: 5, output: 25, cacheWrite: 6.25, cacheRead: 0.5)),
        Entry(key: "claude-opus-4-1", price: ModelPrice(input: 15, output: 75, cacheWrite: 18.75, cacheRead: 1.5)),
        Entry(key: "claude-opus-4", price: ModelPrice(input: 5, output: 25, cacheWrite: 6.25, cacheRead: 0.5)),
        Entry(key: "claude-sonnet-5-6", price: ModelPrice(input: 2, output: 10, cacheWrite: 2.5, cacheRead: 0.1)),
        Entry(key: "claude-sonnet-5-5", price: ModelPrice(input: 2, output: 10, cacheWrite: 2.5, cacheRead: 0.1)),
        Entry(key: "claude-sonnet-5", price: ModelPrice(input: 2, output: 10, cacheWrite: 2.5, cacheRead: 0.2)),
        Entry(key: "claude-sonnet-4", price: ModelPrice(input: 3, output: 15, cacheWrite: 3.75, cacheRead: 0.3)),
        Entry(key: "claude-haiku-5-5", price: ModelPrice(input: 0.1, output: 0.5, cacheWrite: 0.125, cacheRead: 0.01)),
        Entry(key: "claude-haiku-4-5", price: ModelPrice(input: 1, output: 5, cacheWrite: 1.25, cacheRead: 0.1)),
        Entry(key: "gpt-6-3-astra", price: ModelPrice(input: 8, output: 40, cacheRead: 0.4)),
        Entry(key: "gpt-6-2-sol", price: ModelPrice(input: 2, output: 10, cacheRead: 0.1)),
        Entry(key: "gpt-6-1-terra", price: ModelPrice(input: 1, output: 5, cacheRead: 0.05)),
        Entry(key: "gpt-6-luna", price: ModelPrice(input: 0.1, output: 0.5, cacheRead: 0.01)),
        Entry(key: "gemini-3-8-flash", price: ModelPrice(input: 0.75, output: 3.75, cacheRead: 0.075)),
        Entry(key: "gemini-3-8-flash", price: ModelPrice(input: 1.5, output: 7.5, cacheRead: 0.15), since: day("2027-01-01")),
        Entry(key: "gemini-3-1-pro", price: ModelPrice(input: 2, output: 12, cacheRead: 0.2)),
        Entry(key: "grok-4-7", price: ModelPrice(input: 2, output: 6)),
        Entry(key: "grok-4-3", price: ModelPrice(input: 1.25, output: 2.5)),
    ]

    /// `anthropic/claude-opus-5.5` and `claude-opus-5-5` both become
    /// `claude-opus-5-5`.
    static func key(_ model: String) -> String {
        let bare = model.split(separator: "/").last.map(String.init) ?? model
        return bare.lowercased().replacingOccurrences(of: ".", with: "-")
    }

    /// The list price of `choice` on `date`: from the table, else the price
    /// the catalog fetched (OpenRouter lists one for every model). Nil when
    /// neither knows; a local model costs nothing.
    public static func price(for choice: ModelChoice, catalog: ModelCatalog? = nil, on date: Date = Date()) -> ModelPrice? {
        if choice.provider == .local { return ModelPrice(input: 0, output: 0) }
        let id = key(choice.model)
        let matches = table.filter { id == $0.key || id.hasPrefix($0.key + "-") }
        if let longest = matches.map(\.key.count).max() {
            let best = matches.filter { $0.key.count == longest && ($0.since ?? .distantPast) <= date }
                .max { ($0.since ?? .distantPast) < ($1.since ?? .distantPast) }
            if let best { return best.price }
        }
        if let listed = catalog?.model(choice), let input = listed.inputPrice, let output = listed.outputPrice {
            return ModelPrice(input: input, output: output, cacheRead: input / 10)
        }
        return nil
    }
}
