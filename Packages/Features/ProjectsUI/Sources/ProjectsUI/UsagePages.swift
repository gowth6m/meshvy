import DesignSystem
import ProjectKit
import SwiftUI

// MARK: - Settings ▸ Usage

/// Every project's usage pooled per lab: tokens, what they cost or would
/// have cost at API prices, and how full each subscription's windows are.
struct UsageDashboardPage: View {
    var model: ProjectsModel
    @State private var period: UsagePeriod = .week
    @State private var entries: [UsageEntry] = []
    @State private var now = Date()

    var body: some View {
        let labs = UsageReport.labs(from: entries, since: period.start(now: now), now: now, catalog: model.catalog)
        Page {
            PageHeader(title: "Usage",
                       subtitle: "Every project, pooled by lab. Threads on the same lab share one plan's limits, whichever project they're in.")

            HStack(alignment: .bottom) {
                Picker("Period", selection: $period) {
                    ForEach(UsagePeriod.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .pointingHandCursor()
                Spacer()
                Button {
                    reload()
                } label: {
                    Image(systemName: "arrow.clockwise").font(Theme.ui(12)).foregroundStyle(Theme.textSecondary)
                        .frame(width: 24, height: 24).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pointingHandCursor()
                .help("Refresh")
            }

            if labs.isEmpty {
                Text(entries.isEmpty
                     ? "Nothing yet. Usage shows here once a thread finishes a turn."
                     : "No turns in this period.")
                    .font(Theme.ui(12.5)).foregroundStyle(Theme.textTertiary)
                    .padding(.vertical, 20)
            } else {
                UsageTotals(labs: labs)
                ForEach(labs) { lab in
                    LabUsageCard(lab: lab, now: now)
                }
            }

            Text("Costs use each lab's list prices for the tokens the model reported. On a subscription they show what the same work would cost on the API, not what you pay. Long-prompt and batch rates are left out. Limits are what each CLI last reported: Claude Code reports its windows; other CLIs only say when a limit stops a turn.")
                .font(Theme.ui(11.5)).foregroundStyle(Theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .onAppear(perform: reload)
    }

    private func reload() {
        now = Date()
        entries = model.usageEntries()
    }
}

/// The three numbers across every lab.
private struct UsageTotals: View {
    var labs: [LabUsage]

    var body: some View {
        let tokens = labs.reduce(0) { $0 + $1.usage.total }
        let value = labs.reduce(0) { $0 + $1.subscriptionValue }
        let spend = labs.reduce(0) { $0 + $1.apiSpend }
        HStack(alignment: .top, spacing: 34) {
            stat(UsageFormat.compact(tokens), "Tokens")
            stat(Dollars.text(spend), "Spent on API keys")
            stat(Dollars.text(value), "Plan usage at API prices")
        }
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(Theme.ui(26, .regular)).foregroundStyle(Theme.textPrimary).monospacedDigit()
            Text(label).font(Theme.ui(12)).foregroundStyle(Theme.textTertiary)
        }
    }
}

/// One lab: its plan's windows, then each model it ran.
struct LabUsageCard: View {
    var lab: LabUsage
    var now: Date
    var showLimits = true
    /// Off where rows add up whole conversations rather than turns.
    var showTurns = true

    var body: some View {
        Panel(padding: 14) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Circle().fill(lab.lab.tint).frame(width: 8, height: 8)
                    Text(lab.lab.displayName).font(Theme.ui(13.5, .semibold)).foregroundStyle(Theme.textPrimary)
                    if lab.projects.count > 1 {
                        Text("\(lab.projects.count) projects").font(Theme.ui(11.5)).foregroundStyle(Theme.textTertiary)
                    }
                    Spacer()
                    if lab.estimatedTotal > 0 || lab.usage.total > 0 {
                        Text(costSummary).font(Theme.ui(12)).foregroundStyle(Theme.textSecondary).monospacedDigit()
                    }
                }

                if showLimits, let until = lab.limitedUntil {
                    HStack(spacing: 6) {
                        Image(systemName: "hourglass").font(Theme.ui(11))
                        Text("A limit stopped a turn. It lifts \(ResetTime.text(until, now: now)).")
                    }
                    .font(Theme.ui(12)).foregroundStyle(Theme.danger)
                }

                if showLimits && !lab.windows.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(lab.windows, id: \.kind) { window in
                            LimitMeter(window: window, now: now, plan: lab.lab.subscriptionName)
                        }
                    }
                }

                if !lab.models.isEmpty {
                    VStack(spacing: 0) {
                        ForEach(lab.models) { row in
                            HStack(spacing: 10) {
                                ModelBadge(model: row.choice)
                                Text(row.billing.displayName).font(Theme.ui(11.5)).foregroundStyle(Theme.textTertiary)
                                Spacer(minLength: 8)
                                if showTurns {
                                    Text(row.turns == 1 ? "1 turn" : "\(row.turns) turns")
                                        .foregroundStyle(Theme.textTertiary)
                                        .frame(width: 70, alignment: .trailing)
                                }
                                Text(UsageFormat.compact(row.usage.total)).frame(width: 64, alignment: .trailing)
                                Text(row.cost.map(Dollars.text) ?? "—")
                                    .foregroundStyle(row.billing == .subscription ? Theme.textSecondary : Theme.textPrimary)
                                    .frame(width: 72, alignment: .trailing)
                                    .help(row.billing == .subscription ? "What this would cost on the API" : "Spent")
                            }
                            .font(Theme.ui(12))
                            .foregroundStyle(Theme.textPrimary)
                            .monospacedDigit()
                            .frame(minHeight: 30)
                            .overlay(alignment: .top) { Rectangle().fill(Theme.hairline).frame(height: 0.5) }
                        }
                    }
                }
            }
        }
    }

    private var costSummary: String {
        var parts: [String] = []
        if lab.apiSpend > 0 { parts.append("\(Dollars.text(lab.apiSpend)) spent") }
        if lab.subscriptionValue > 0 { parts.append("\(Dollars.text(lab.subscriptionValue)) of plan use") }
        if parts.isEmpty { parts.append(UsageFormat.compact(lab.usage.total) + " tokens") }
        return parts.joined(separator: " · ")
    }
}

/// One subscription window as a bar: how full, and when it resets.
private struct LimitMeter: View {
    var window: LimitWindow
    var now: Date
    var plan: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text([plan, window.label].compactMap { $0 }.joined(separator: " · "))
                    .foregroundStyle(Theme.textSecondary)
                Spacer()
                Text(detail).foregroundStyle(Theme.textTertiary)
            }
            .font(Theme.ui(11.5))
            .monospacedDigit()
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.fill)
                    if let used = window.utilization, used > 0 {
                        Capsule().fill(color).frame(width: max(4, geometry.size.width * used))
                    }
                }
            }
            .frame(height: 6)
        }
    }

    private var color: Color {
        if window.isRejected || (window.utilization ?? 0) >= 0.9 { return Theme.danger }
        if window.status == "allowed_warning" || (window.utilization ?? 0) >= 0.7 { return Theme.busy }
        return Theme.clean
    }

    private var detail: String {
        var parts: [String] = []
        if let used = window.utilization { parts.append("\(Int((used * 100).rounded()))% used") }
        else if window.isRejected { parts.append("Limit reached") }
        if let reset = window.resetsAt { parts.append("resets \(ResetTime.text(reset, now: now))") }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Project settings ▸ Usage

/// One project's tokens per lab, with cost estimates.
struct ProjectLabUsage: View {
    var project: ProjectHandle
    var catalog: ModelCatalog

    var body: some View {
        let labs = UsageReport.labs(for: project.state, catalog: catalog)
        if !labs.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("By lab").font(Theme.ui(13)).foregroundStyle(Theme.textPrimary)
                    Spacer()
                    let total = labs.reduce(0) { $0 + $1.estimatedTotal }
                    if total > 0 {
                        Text("≈ \(Dollars.text(total)) at API prices").font(Theme.ui(12)).foregroundStyle(Theme.textSecondary)
                    }
                }
                ForEach(labs) { lab in
                    LabUsageCard(lab: lab, now: Date(), showLimits: false, showTurns: false)
                }
            }
            .padding(.top, 8)
        }
    }
}

// MARK: - Formatting

enum Dollars {
    /// $0.42, $12.30, $1,204.
    static func text(_ value: Double) -> String {
        if value == 0 { return "$0" }
        if value < 0.01 { return "<$0.01" }
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.currencyCode = "USD"
        formatter.locale = Locale(identifier: "en_US")
        formatter.maximumFractionDigits = value >= 1000 ? 0 : 2
        formatter.minimumFractionDigits = value >= 1000 ? 0 : 2
        return formatter.string(from: NSNumber(value: value)) ?? String(format: "$%.2f", value)
    }
}

enum ResetTime {
    /// "at 3:40 PM", "in 12 min", "on 2 Jan at 9:00 AM".
    static func text(_ date: Date, now: Date) -> String {
        let seconds = date.timeIntervalSince(now)
        if seconds <= 60 { return "now" }
        if seconds < 3600 { return "in \(Int(seconds / 60)) min" }
        let formatter = DateFormatter()
        formatter.timeStyle = .short
        if Calendar.current.isDate(date, inSameDayAs: now) {
            formatter.dateStyle = .none
            return "at \(formatter.string(from: date))"
        }
        formatter.setLocalizedDateFormatFromTemplate("EEE j:mm")
        return formatter.string(from: date)
    }
}

extension Lab {
    var tint: Color {
        switch self {
        case .anthropic: return Theme.labAnthropic
        case .openai: return Theme.labOpenAI
        case .google: return Theme.labGoogle
        case .local: return Theme.labLocal
        case .xai, .other: return Theme.labOther
        }
    }
}

// MARK: - Demo

extension Demo {
    /// A month of made-up turns across labs, with live limit windows, for
    /// Settings ▸ Usage in screenshots.
    public static func usageEntries(now: Date = Date()) -> [UsageEntry] {
        let opus = ModelChoice(runtime: .claudeCode, provider: .anthropic, model: "claude-opus-5-5")
        let sonnet = ModelChoice(runtime: .claudeCode, provider: .anthropic, model: "claude-sonnet-5-5")
        let haikuAPI = ModelChoice.api(.anthropic, "claude-haiku-5-5")
        let gpt = ModelChoice(runtime: .codex, provider: .openai, model: "gpt-6.3-astra")
        let gemini = ModelChoice.api(.google, "gemini-3.1-pro")
        let deepseek = ModelChoice.api(.openrouter, "deepseek/deepseek-v4.1")
        func ago(_ hours: Double) -> Date { now.addingTimeInterval(-hours * 3600) }
        func turn(_ hours: Double, _ model: ModelChoice, _ project: String, input: Int, output: Int, cached: Int) -> UsageEntry {
            UsageEntry(at: ago(hours), project: project, conversation: "c", model: model,
                       usage: Usage(inputTokens: input, outputTokens: output, cacheWriteTokens: input * 4, cacheReadTokens: cached))
        }

        var entries: [UsageEntry] = []
        for day in stride(from: 0.5, to: 30, by: 0.75) {
            entries.append(turn(day * 24, sonnet, "p-demo", input: 9_000, output: 21_000, cached: 1_400_000))
            if Int(day * 4) % 3 == 0 { entries.append(turn(day * 24 + 2, opus, "p-docs", input: 6_000, output: 14_000, cached: 900_000)) }
            if Int(day * 4) % 2 == 0 { entries.append(turn(day * 24 + 1, gpt, "p-demo", input: 30_000, output: 18_000, cached: 600_000)) }
            if Int(day * 4) % 5 == 0 { entries.append(turn(day * 24 + 3, gemini, "p-demo", input: 40_000, output: 9_000, cached: 200_000)) }
        }
        entries.append(turn(3, haikuAPI, "p-docs", input: 120_000, output: 30_000, cached: 2_000_000))
        entries.append(turn(30, deepseek, "p-docs", input: 210_000, output: 40_000, cached: 0))
        entries.append(UsageEntry(at: ago(0.2), project: "p-demo", conversation: "t-payments", model: sonnet, limits: [
            LimitWindow(kind: "five_hour", utilization: 0.64, resetsAt: now.addingTimeInterval(2.3 * 3600), status: "allowed"),
            LimitWindow(kind: "seven_day", utilization: 0.31, resetsAt: now.addingTimeInterval(4 * 86_400), status: "allowed"),
        ]))
        entries.append(UsageEntry(at: ago(0.5), project: "p-demo", conversation: "t-api", model: gpt, limits: [
            LimitWindow(kind: "five_hour", utilization: 0.88, resetsAt: now.addingTimeInterval(0.7 * 3600)),
            LimitWindow(kind: "seven_day", utilization: 0.46, resetsAt: now.addingTimeInterval(2 * 86_400)),
        ]))
        return entries.sorted { $0.at < $1.at }
    }
}
