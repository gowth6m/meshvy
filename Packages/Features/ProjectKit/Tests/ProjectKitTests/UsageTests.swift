import Foundation
import Testing

@testable import ProjectKit

@Suite("Usage pooled by lab")
struct UsageTests {
    static let now = Date(timeIntervalSince1970: 1_798_000_000)
    static let claudeCode = ModelChoice(runtime: .claudeCode, provider: .anthropic, model: "claude-opus-5-5")
    static let claudeAPI = ModelChoice.api(.anthropic, "claude-sonnet-5-5")
    static let routedClaude = ModelChoice.api(.openrouter, "anthropic/claude-haiku-5.5")
    static let codex = ModelChoice(runtime: .codex, provider: .openai, model: "gpt-6.2-sol")
    static let deepseek = ModelChoice.api(.openrouter, "deepseek/deepseek-v4.1")

    @Test("each way of reaching a lab counts toward that lab")
    func labs() {
        #expect(Lab(Self.claudeCode) == .anthropic)
        #expect(Lab(Self.claudeAPI) == .anthropic)
        #expect(Lab(Self.routedClaude) == .anthropic)
        #expect(Lab(.api(.openrouter, "x-ai/grok-4.7")) == .xai)
        #expect(Lab(Self.deepseek) == .other)
        #expect(Lab(.api(.local, "llama3:8b")) == .local)
        #expect(Billing(Self.claudeCode) == .subscription)
        #expect(Billing(Self.claudeAPI) == .api)
        #expect(Billing(Self.routedClaude) == .openRouter)
    }

    @Test("list prices: the longest matching id wins, dots and vendors don't matter, dates pick the price")
    func prices() throws {
        let opus = try #require(Pricing.price(for: Self.claudeCode))
        #expect(opus == ModelPrice(input: 4, output: 20, cacheWrite: 5, cacheRead: 0.2))
        #expect(Pricing.price(for: .api(.anthropic, "claude-opus-5-20260301"))?.input == 5)
        #expect(Pricing.price(for: .api(.anthropic, "claude-opus-4-1"))?.input == 15)
        #expect(Pricing.price(for: Self.routedClaude)?.input == 0.1)
        #expect(Pricing.price(for: Self.codex)?.cacheRead == 0.1)
        #expect(Pricing.price(for: .api(.local, "llama3:8b"))?.cost(Usage(inputTokens: 1_000_000)) == 0)
        #expect(Pricing.price(for: Self.deepseek) == nil)

        let flash = ModelChoice(runtime: .antigravity, provider: .google, model: "gemini-3.8-flash")
        let december = Date(timeIntervalSince1970: 1_798_000_000) // 2026-12-23
        let january = Date(timeIntervalSince1970: 1_799_000_000) // 2027-01-03
        #expect(Pricing.price(for: flash, on: december)?.input == 0.75)
        #expect(Pricing.price(for: flash, on: january)?.input == 1.5)

        // A model the table doesn't know uses the price the catalog fetched.
        let catalog = ModelCatalog(models: [CatalogModel(choice: Self.deepseek, name: "DeepSeek", inputPrice: 0.5, outputPrice: 2)])
        #expect(Pricing.price(for: Self.deepseek, catalog: catalog) == ModelPrice(input: 0.5, output: 2, cacheWrite: 0.5, cacheRead: 0.05))

        let usage = Usage(inputTokens: 1_000_000, outputTokens: 100_000, cacheWriteTokens: 200_000, cacheReadTokens: 10_000_000)
        #expect(abs(opus.cost(usage) - (4 + 2 + 1 + 2)) < 0.0001)
    }

    @Test("Claude Code's rate_limit_event and Codex's snapshot become limit windows")
    func limitParsing() throws {
        var turn = CLITurn()
        let line = #"{"type":"rate_limit_event","rate_limit_info":{"status":"allowed_warning","resetsAt":1798003600000,"rateLimitType":"five_hour","utilization":0.82},"session_id":"s1"}"#
        ClaudeCodeRuntime.read(JSONValue.parse(line)!, into: &turn) { _ in }
        let window = try #require(turn.limits.first)
        #expect(window.kind == "five_hour")
        #expect(window.label == "5-hour")
        #expect(window.utilization == 0.82)
        #expect(window.resetsAt == Date(timeIntervalSince1970: 1_798_003_600))
        #expect(window.status == "allowed_warning")

        // A later report of the same window replaces it.
        let again = #"{"type":"rate_limit_event","rate_limit_info":{"status":"rejected","resetsAt":1798003600,"rateLimitType":"five_hour","utilization":1.0}}"#
        ClaudeCodeRuntime.read(JSONValue.parse(again)!, into: &turn) { _ in }
        #expect(turn.limits.count == 1)
        #expect(turn.limits.first?.isRejected == true)

        var codex = CLITurn()
        let snapshot = #"{"type":"turn.completed","usage":{"input_tokens":10,"output_tokens":2},"rate_limits":{"primary":{"used_percent":42,"window_minutes":300,"resets_at":1798003600},"secondary":{"used_percent":7.5,"window_minutes":10080,"resets_in_seconds":3600}}}"#
        CodexRuntime.read(JSONValue.parse(snapshot)!, into: &codex) { _ in }
        #expect(codex.limits.map(\.kind) == ["five_hour", "seven_day"])
        #expect(codex.limits.first?.utilization == 0.42)
        #expect(codex.limits.last?.resetsAt != nil)
    }

    func entry(_ minutesAgo: Double, _ model: ModelChoice, project: String = "p1", usage: Usage? = nil,
               limits: [LimitWindow]? = nil, limitedUntil: Date? = nil) -> UsageEntry {
        UsageEntry(at: Self.now.addingTimeInterval(-minutesAgo * 60), project: project, conversation: "c", model: model,
                   usage: usage, limits: limits, limitedUntil: limitedUntil)
    }

    @Test("usage pools per lab across projects and runtimes; limits keep the latest live report")
    func report() throws {
        let million = Usage(inputTokens: 1_000_000)
        let entries = [
            entry(600, Self.claudeCode, project: "p1", usage: million),
            entry(60, Self.claudeCode, project: "p2", usage: million,
                  limits: [LimitWindow(kind: "five_hour", utilization: 0.4, resetsAt: Self.now.addingTimeInterval(3600))]),
            entry(30, Self.claudeAPI, project: "p1", usage: million),
            entry(20, Self.claudeCode, project: "p1",
                  limits: [LimitWindow(kind: "five_hour", utilization: 0.9, resetsAt: Self.now.addingTimeInterval(3600)),
                           LimitWindow(kind: "seven_day", utilization: 0.3, resetsAt: Self.now.addingTimeInterval(-60))]),
            entry(10, Self.claudeCode, limitedUntil: Self.now.addingTimeInterval(1800)),
            entry(5, Self.codex, usage: Usage(outputTokens: 1_000_000)),
            entry(5, Self.deepseek, usage: million),
        ]

        let labs = UsageReport.labs(from: entries, now: Self.now)
        #expect(labs.map(\.lab) == [.anthropic, .openai, .other])

        let anthropic = try #require(labs.first)
        #expect(anthropic.projects == ["p1", "p2"])
        #expect(anthropic.models.first?.choice == Self.claudeCode)
        #expect(anthropic.models.first?.turns == 2)
        #expect(anthropic.subscriptionTokens == 2_000_000)
        #expect(anthropic.apiTokens == 1_000_000)
        #expect(abs(anthropic.subscriptionValue - 8) < 0.0001)
        #expect(abs(anthropic.apiSpend - 2) < 0.0001)
        // The weekly window has reset; the 5-hour one is the latest report.
        #expect(anthropic.windows.map(\.kind) == ["five_hour"])
        #expect(anthropic.tightestWindow?.utilization == 0.9)
        #expect(anthropic.limitedUntil == Self.now.addingTimeInterval(1800))

        #expect(abs(labs[1].subscriptionValue - 10) < 0.0001)
        #expect(labs[2].unpricedTokens == 1_000_000)

        // A shorter period counts fewer tokens, but limits stay.
        let recent = UsageReport.labs(from: entries, since: Self.now.addingTimeInterval(-2 * 3600), now: Self.now)
        #expect(recent.first?.subscriptionTokens == 1_000_000)
        #expect(recent.first?.windows.count == 1)
    }

    @Test("the ledger appends one line per entry and reads them back")
    func ledger() throws {
        let folder = temporaryFolder()
        let ledger = UsageLedger(url: URL(fileURLWithPath: folder).appendingPathComponent("Usage/usage.jsonl"))
        ledger.append(entry(10, Self.claudeCode, usage: Usage(inputTokens: 5)))
        ledger.append(entry(1, Self.codex, limits: [LimitWindow(kind: "primary", utilization: 0.5)]))
        let read = ledger.entries()
        #expect(read.count == 2)
        #expect(read.first?.choice == Self.claudeCode)
        #expect(read.last?.limits?.first?.utilization == 0.5)
        #expect(ledger.entries(since: Self.now.addingTimeInterval(-300)).count == 1)
    }

    @Test("the engine logs each turn to the ledger and splits a conversation's usage by model")
    func engineLogs() async throws {
        let folder = temporaryFolder()
        let claude = ModelChoice.api(.anthropic, "claude-opus-5-5")
        var state = ProjectState(settings: ProjectSettings(name: "Shop", folders: [folder], coordinatorModel: claude, threadModel: claude))
        // Usage saved before it was split by model.
        state.coordinator.usage = Usage(inputTokens: 100)
        let engine = ProjectEngine(
            state: state,
            runtimes: ScriptedRuntimes(clients: [claude.spec: ScriptedClient { _ in .assistant("Hi.") }]),
            memory: MemoryStore(folder: folder + "/.memory")
        )
        let ledger = UsageLedger(url: URL(fileURLWithPath: folder).appendingPathComponent("usage.jsonl"))
        await engine.setLedger(ledger)
        await engine.personSays("Hello")
        await engine.waitUntilIdle()

        let logged = ledger.entries()
        #expect(logged.count == 1)
        #expect(logged.first?.usage == Usage(inputTokens: 10, outputTokens: 5))
        #expect(logged.first?.model == claude.spec)
        let coordinator = await engine.state.coordinator
        #expect(coordinator.usageByModel == [claude.spec: Usage(inputTokens: 110, outputTokens: 5)])

        let perLab = UsageReport.labs(for: await engine.state)
        #expect(perLab.first?.lab == .anthropic)
        #expect(perLab.first?.usage.total == 115)
    }
}
