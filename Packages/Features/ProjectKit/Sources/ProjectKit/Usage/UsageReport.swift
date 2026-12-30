import Foundation

/// How far back the usage page looks.
public enum UsagePeriod: String, CaseIterable, Identifiable, Hashable, Sendable {
    case fiveHours, day, week, month, all

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .fiveHours: return "5 hours"
        case .day: return "24 hours"
        case .week: return "7 days"
        case .month: return "30 days"
        case .all: return "All"
        }
    }

    public func start(now: Date) -> Date? {
        switch self {
        case .fiveHours: return now.addingTimeInterval(-5 * 3600)
        case .day: return now.addingTimeInterval(-86_400)
        case .week: return now.addingTimeInterval(-7 * 86_400)
        case .month: return now.addingTimeInterval(-30 * 86_400)
        case .all: return nil
        }
    }
}

/// One model's share of a lab's usage.
public struct ModelUsage: Identifiable, Hashable, Sendable {
    public var choice: ModelChoice
    public var usage: Usage
    /// Dollars at list price; nil when no price is known.
    public var cost: Double?
    public var turns: Int

    public var id: String { choice.spec }
    public var billing: Billing { Billing(choice) }
}

/// Everything one lab was used for, pooled across projects, runtimes and
/// threads.
public struct LabUsage: Identifiable, Hashable, Sendable {
    public var lab: Lab
    /// Most tokens first.
    public var models: [ModelUsage]
    /// The lab's subscription windows as last reported, still running.
    public var windows: [LimitWindow]
    /// A turn on this lab's subscription stopped at a limit that hasn't lifted.
    public var limitedUntil: Date?
    public var projects: Set<String>

    public var id: Lab { lab }

    public var usage: Usage { models.reduce(Usage()) { $0 + $1.usage } }
    public var turns: Int { models.reduce(0) { $0 + $1.turns } }

    /// What turns on the person's plan would have cost on the API.
    public var subscriptionValue: Double { cost { $0 == .subscription } }
    /// Real spend on API keys and OpenRouter.
    public var apiSpend: Double { cost { $0 == .api || $0 == .openRouter } }
    public var estimatedTotal: Double { subscriptionValue + apiSpend }
    public var subscriptionTokens: Int { models.filter { $0.billing == .subscription }.reduce(0) { $0 + $1.usage.total } }
    public var apiTokens: Int { models.filter { $0.billing == .api || $0.billing == .openRouter }.reduce(0) { $0 + $1.usage.total } }
    /// Tokens on models with no known price, left out of the dollar figures.
    public var unpricedTokens: Int { models.filter { $0.cost == nil }.reduce(0) { $0 + $1.usage.total } }

    /// The fullest window, for a one-line summary.
    public var tightestWindow: LimitWindow? {
        windows.filter { $0.utilization != nil }.max { ($0.utilization ?? 0) < ($1.utilization ?? 0) }
    }

    private func cost(_ include: (Billing) -> Bool) -> Double {
        models.filter { include($0.billing) }.reduce(0) { $0 + ($1.cost ?? 0) }
    }
}

public enum UsageReport {
    /// Pools `entries` per lab. Tokens and costs count from `since`; limit
    /// windows and limit stops come from every entry, latest first, and are
    /// dropped once they have reset. Labs with nothing to show are left out.
    public static func labs(from entries: [UsageEntry], since: Date? = nil, now: Date = Date(),
                            catalog: ModelCatalog? = nil) -> [LabUsage] {
        var byModel: [String: ModelUsage] = [:]
        var projects: [Lab: Set<String>] = [:]
        var windows: [Lab: [String: (at: Date, window: LimitWindow)]] = [:]
        var limited: [Lab: Date] = [:]

        for entry in entries {
            guard let choice = entry.choice else { continue }
            let lab = Lab(choice)
            if let usage = entry.usage, since == nil || entry.at >= since! {
                let cost = Pricing.price(for: choice, catalog: catalog, on: entry.at)?.cost(usage)
                var row = byModel[choice.spec] ?? ModelUsage(choice: choice, usage: Usage(), cost: 0, turns: 0)
                row.usage = row.usage + usage
                row.cost = cost.flatMap { c in row.cost.map { $0 + c } }
                row.turns += 1
                byModel[choice.spec] = row
                projects[lab, default: []].insert(entry.project)
            }
            for window in entry.limits ?? [] {
                if let previous = windows[lab]?[window.kind], previous.at > entry.at { continue }
                windows[lab, default: [:]][window.kind] = (entry.at, window)
            }
            if let until = entry.limitedUntil, until > now, until > (limited[lab] ?? .distantPast) {
                limited[lab] = until
            }
        }

        let grouped = Dictionary(grouping: byModel.values) { Lab($0.choice) }
        return Lab.allCases.compactMap { lab in
            let models = (grouped[lab] ?? []).sorted { ($0.usage.total, $1.id) > ($1.usage.total, $0.id) }
            let live = (windows[lab] ?? [:]).values
                .filter { $0.window.resetsAt.map { $0 > now } ?? (now.timeIntervalSince($0.at) < 7 * 86_400) }
                .map(\.window)
                .sorted { order($0.kind) < order($1.kind) }
            guard !models.isEmpty || !live.isEmpty || limited[lab] != nil else { return nil }
            return LabUsage(lab: lab, models: models, windows: live, limitedUntil: limited[lab], projects: projects[lab] ?? [])
        }
    }

    /// One project's all-time usage per lab, from what each conversation
    /// recorded per model.
    public static func labs(for state: ProjectState, catalog: ModelCatalog? = nil, now: Date = Date()) -> [LabUsage] {
        let entries = ([state.coordinator] + state.threads).flatMap { conversation in
            conversation.usageByModelOrFallback.compactMap { spec, usage -> UsageEntry? in
                guard let choice = ModelChoice(spec: spec) else { return nil }
                return UsageEntry(at: now, project: state.id, conversation: conversation.id, model: choice, usage: usage)
            }
        }
        return labs(from: entries, now: now, catalog: catalog)
    }

    private static func order(_ kind: String) -> Int {
        ["five_hour", "primary", "seven_day", "secondary", "seven_day_opus", "seven_day_sonnet", "overage"]
            .firstIndex(of: kind) ?? 99
    }
}

extension Conversation {
    /// Usage per model spec. A conversation saved before OpenConvoy split usage
    /// by model counts all of it toward the model it runs on now.
    public var usageByModelOrFallback: [String: Usage] {
        if !usageByModel.isEmpty { return usageByModel }
        return usage.total > 0 ? [model.spec: usage] : [:]
    }
}
