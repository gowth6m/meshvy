import Foundation
import Testing

@testable import ProjectKit

@Suite("Project settings")
struct ProjectSettingsTests {
    static let claude = ModelChoice.api(.anthropic, "claude-opus-5-5")

    @Test("settings saved before icons, context files and notifications still load, with defaults")
    func oldSettingsLoad() throws {
        let json = #"{"name":"Shop","goal":"Ship it","coordinatorModel":{"runtime":"api","provider":"anthropic","model":"claude-opus-5-5"}}"#
        let settings = try JSONDecoder().decode(ProjectSettings.self, from: Data(json.utf8))
        #expect(settings.name == "Shop")
        #expect(settings.icon == ProjectSettings.defaultIcon)
        #expect(settings.contextFiles.isEmpty)
        #expect(settings.continueAfterLimits)
        #expect(!settings.crossProjectMessages)
        #expect(settings.notifications == NotificationSettings())
    }

    @Test("a project saved before archiving and cache counts loads unarchived")
    func oldStateLoads() throws {
        var state = ProjectState(settings: ProjectSettings(name: "Shop", coordinatorModel: Self.claude, threadModel: Self.claude))
        state.coordinator.usage = Usage(inputTokens: 3, outputTokens: 4, cacheWriteTokens: 5, cacheReadTokens: 6)
        let data = try JSONEncoder().encode(state)
        let loaded = try JSONDecoder().decode(ProjectState.self, from: data)
        #expect(!loaded.isArchived)
        #expect(loaded.usage.total == 18)

        let old = try JSONDecoder().decode(Usage.self, from: Data(#"{"inputTokens":7,"outputTokens":2}"#.utf8))
        #expect(old == Usage(inputTokens: 7, outputTokens: 2))
    }

    @Test("usage reads cache tokens the way each provider reports them")
    func cacheUsage() {
        let anthropic = Usage.anthropic(["input_tokens": 10, "output_tokens": 20, "cache_creation_input_tokens": 30, "cache_read_input_tokens": 40])
        #expect(anthropic == Usage(inputTokens: 10, outputTokens: 20, cacheWriteTokens: 30, cacheReadTokens: 40))
        let openai = Usage.includingCache(input: 100, output: 5, cached: 80)
        #expect(openai == Usage(inputTokens: 20, outputTokens: 5, cacheReadTokens: 80))
    }

    @Test("usage limit errors are recognised, with their reset time when they give one")
    func usageLimits() throws {
        let now = Date(timeIntervalSince1970: 1_767_000_000)
        #expect(UsageLimit.reset(in: "file not found", now: now) == nil)
        #expect(UsageLimit.reset(in: "Claude AI usage limit reached|1767003600", now: now)
            == Date(timeIntervalSince1970: 1_767_003_630))
        let codex = try #require(UsageLimit.reset(in: "You've hit your usage limit. Try again in 2 hours 5 minutes.", now: now))
        let expected: TimeInterval = 7530
        #expect(codex.timeIntervalSince(now) == expected)
        let plain = try #require(UsageLimit.reset(in: "429 Too Many Requests", now: now))
        #expect(plain.timeIntervalSince(now) == UsageLimit.fallbackWait)
    }

    @Test("memory summaries come from front matter, else the first line")
    func memorySummaries() throws {
        #expect(MemoryStore.summary(of: "---\nname: a\ndescription: When to read this\n---\nBody") == "When to read this")
        #expect(MemoryStore.summary(of: "\n# Decisions\n- one") == "Decisions")

        let store = MemoryStore(folder: temporaryFolder())
        try store.write("notes.md", "Some notes")
        try store.write("MEMORY.md", "- notes.md")
        #expect(store.entries().map(\.name) == ["MEMORY.md", "notes.md"])
        try store.delete("notes.md")
        #expect(store.list() == ["MEMORY.md"])
    }

    @Test("an archived project holds the person's message until it is restored")
    func archive() async throws {
        let coordinator = ScriptedClient { request in
            request.afterTool ? .assistant("") : call("post_message", ["text": "Hi.", "update_type": "result"])
        }
        let engine = ProjectEngine(
            state: ProjectState(settings: ProjectSettings(name: "Shop", coordinatorModel: Self.claude, threadModel: Self.claude)),
            runtimes: ScriptedRuntimes(clients: [Self.claude.spec: coordinator]),
            memory: MemoryStore(folder: temporaryFolder())
        )
        await engine.setArchived(true)
        await engine.personSays("Hello")
        #expect(coordinator.requests.isEmpty)
        #expect(await engine.busy().contains(Conversation.coordinatorID))

        await engine.setArchived(false)
        await engine.waitUntilIdle()
        #expect(coordinator.requests.count >= 1)
        #expect(await engine.state.coordinator.messages.last?.text == "Hi.")
    }

    @Test("a turn stopped by a usage limit is scheduled to continue, and Stop calls that off")
    func continuesAfterLimit() async throws {
        let client = ScriptedClient { _ in throw RuntimeError.notAvailable("usage limit reached, try again in 3 hours") }
        let engine = ProjectEngine(
            state: ProjectState(settings: ProjectSettings(name: "Shop", coordinatorModel: Self.claude, threadModel: Self.claude)),
            runtimes: ScriptedRuntimes(clients: [Self.claude.spec: client]),
            memory: MemoryStore(folder: temporaryFolder())
        )
        await engine.personSays("Hello")
        await engine.waitUntilIdle()
        let at = try #require(await engine.resumesAt[Conversation.coordinatorID])
        #expect(at.timeIntervalSinceNow > 2.9 * 3600)
        #expect(await engine.state.coordinator.messages.last?.text.contains("continues it at") == true)

        await engine.stop(Conversation.coordinatorID)
        #expect(await engine.resumesAt.isEmpty)
    }

    @Test("coordinators message each other only when both projects allow it")
    func crossProject() async throws {
        let receiver = ScriptedClient { request in
            request.afterTool ? .assistant("") : call("no_reply_needed", [:])
        }
        let other = ProjectEngine(
            state: ProjectState(id: "p-other", settings: ProjectSettings(
                name: "Website", coordinatorModel: Self.claude, threadModel: Self.claude, crossProjectMessages: true)),
            runtimes: ScriptedRuntimes(clients: [Self.claude.spec: receiver]),
            memory: MemoryStore(folder: temporaryFolder())
        )
        let sender = ScriptedClient { request in
            if !request.afterTool { return call("message_project", ["project_id": "p-other", "text": "The API ships Friday."]) }
            return .assistant("")
        }
        var settings = ProjectSettings(name: "API", coordinatorModel: Self.claude, threadModel: Self.claude)
        let engine = ProjectEngine(
            state: ProjectState(id: "p-api", settings: settings),
            runtimes: ScriptedRuntimes(clients: [Self.claude.spec: sender]),
            memory: MemoryStore(folder: temporaryFolder())
        )
        await engine.setDirectory(TwoProjects(other: other))

        await engine.personSays("Tell the website team")
        await engine.waitUntilIdle()
        #expect(sender.requests.last?.lastResults.first?.contains("off in this project's settings") == true)

        settings.crossProjectMessages = true
        await engine.update(settings: settings)
        await engine.personSays("Tell the website team")
        await engine.waitUntilIdle()
        await other.waitUntilIdle()
        #expect(sender.requests.last?.lastResults.first == "Sent to Website.")
        #expect(receiver.requests.first?.lastWake.contains(#"<relay from="project" project="API""#) == true)
    }
}

private struct TwoProjects: ProjectDirectory {
    var other: ProjectEngine

    func peers(of id: String) async -> [(id: String, name: String)] {
        let state = await other.state
        return state.settings.crossProjectMessages ? [(state.id, state.settings.name)] : []
    }

    func deliver(_ text: String, from id: String, fromName: String, to target: String) async -> Bool {
        await other.receive(fromProject: fromName, text)
    }
}
