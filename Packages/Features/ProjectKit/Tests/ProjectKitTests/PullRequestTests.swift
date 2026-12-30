import Foundation
import Testing

@testable import ProjectKit

/// Stands in for GitHub: opens numbered pull requests and merges on request.
final class FakePullRequests: PullRequestService, @unchecked Sendable {
    private let lock = NSLock()
    private var _opened: [(folder: String, title: String, base: String?)] = []
    private var _merged: [(url: String, method: MergeMethod)] = []

    var opened: [(folder: String, title: String, base: String?)] { lock.withLock { _opened } }
    var merged: [(url: String, method: MergeMethod)] { lock.withLock { _merged } }

    func open(folder: String, title: String, body: String, base: String?, draft: Bool) async throws -> PullRequest {
        lock.withLock { _opened.append((folder, title, base)) }
        return PullRequest(url: "https://github.com/acme/shop/pull/7", number: 7, title: title,
                           branch: "openconvoy/fix-login-1111", base: base ?? "main",
                           state: draft ? .draft : .open, checks: .passing, folder: folder)
    }

    func status(of pullRequest: PullRequest) async throws -> PullRequest { pullRequest }

    func merge(_ pullRequest: PullRequest, method: MergeMethod) async throws -> PullRequest {
        lock.withLock { _merged.append((pullRequest.url, method)) }
        var merged = pullRequest
        merged.state = .merged
        return merged
    }
}

@Suite("Pull requests")
struct PullRequestTests {
    static let model = ModelChoice.api(.anthropic, "claude-opus-5-5")

    /// A project with one thread working in a git checkout.
    func makeEngine(thread client: LLMClient, service: FakePullRequests) -> (ProjectEngine, String) {
        let folder = temporaryFolder()
        try? FileManager.default.createDirectory(atPath: folder + "/.git", withIntermediateDirectories: true)
        var state = ProjectState(settings: ProjectSettings(name: "Shop", folders: [folder], coordinatorModel: Self.model, threadModel: Self.model))
        state.threads.append(Conversation(id: "t_1111", title: "Fix login", model: Self.model, folder: folder))
        let engine = ProjectEngine(
            state: state,
            runtimes: ScriptedRuntimes(clients: [Self.model.spec: client]),
            memory: MemoryStore(folder: temporaryFolder()),
            pullRequests: service
        )
        return (engine, folder)
    }

    /// Opens a pull request when asked, then asks to merge it.
    static func thread() -> ScriptedClient {
        ScriptedClient { request in
            if request.lastWake.contains("<decision-answered") || request.lastWake.contains("<pull-request-event") {
                return request.afterTool ? .assistant("") : call("post_message", ["text": "Wrapped up.", "update_type": "result"])
            }
            if !request.afterTool {
                return call("open_pull_request", ["title": "fix: login", "body": "Fixes the token check."])
            }
            if request.lastResults.first?.hasPrefix("Pushed") == true {
                return call("merge_pull_request", [:])
            }
            return .assistant("")
        }
    }

    @Test("a thread opens a pull request, and only the person's Merge pick merges it")
    func openAndMerge() async throws {
        let service = FakePullRequests()
        let client = Self.thread()
        let (engine, folder) = makeEngine(thread: client, service: service)

        await engine.personSays("Open a PR", in: "t_1111")
        await engine.waitUntilIdle()

        #expect(service.opened.map(\.folder) == [folder])
        var thread = try #require(await engine.state.conversation("t_1111"))
        #expect(thread.pullRequests.map(\.number) == [7])
        #expect(thread.pullRequests.first?.state == .open)
        #expect(service.merged.isEmpty)

        let card = try #require(thread.pendingDecision)
        #expect(card.decision?.question == "Merge pull request #7 into main?")
        #expect(card.decision?.merge?.url == "https://github.com/acme/shop/pull/7")
        #expect(await engine.threadState("t_1111") == .waitingOnYou)

        await engine.answer(decision: card.id, in: "t_1111", option: 0)
        await engine.waitUntilIdle()

        #expect(service.merged.map(\.method) == [.squash])
        thread = try #require(await engine.state.conversation("t_1111"))
        #expect(thread.pullRequests.first?.state == .merged)
        #expect(thread.messages.last?.text == "Wrapped up.")
        #expect(client.requests.contains { $0.lastWake.contains("Merged pull request #7 into main.") })
    }

    @Test("Not yet on the merge card leaves the pull request open")
    func notYet() async throws {
        let service = FakePullRequests()
        let (engine, _) = makeEngine(thread: Self.thread(), service: service)
        await engine.personSays("Open a PR", in: "t_1111")
        await engine.waitUntilIdle()

        let card = try #require(await engine.state.conversation("t_1111")?.pendingDecision)
        await engine.answer(decision: card.id, in: "t_1111", option: 1)
        await engine.waitUntilIdle()

        #expect(service.merged.isEmpty)
        #expect(await engine.state.conversation("t_1111")?.pullRequests.first?.state == .open)
    }

    @Test("Merge pressed in the app merges, notes it, and wakes the thread")
    func mergeButton() async throws {
        let service = FakePullRequests()
        let client = Self.thread()
        let (engine, _) = makeEngine(thread: client, service: service)
        await engine.personSays("Open a PR", in: "t_1111")
        await engine.waitUntilIdle()

        await engine.mergePullRequest("https://github.com/acme/shop/pull/7", in: "t_1111")
        await engine.waitUntilIdle()

        #expect(service.merged.count == 1)
        let messages = try #require(await engine.state.conversation("t_1111")?.messages)
        #expect(messages.contains { $0.author.kind == .system && $0.text == "Merged pull request #7 into main." })
        #expect(client.requests.contains { $0.lastWake.contains("<pull-request-event by=\"person\"") })

        // A second press changes nothing.
        await engine.mergePullRequest("https://github.com/acme/shop/pull/7", in: "t_1111")
        await engine.waitUntilIdle()
        #expect(service.merged.count == 1)
    }

    @Test("the coordinator has no pull request tools, and sees each thread's pull requests")
    func coordinator() async throws {
        let (engine, _) = makeEngine(thread: Self.thread(), service: FakePullRequests())
        let refused = await engine.handleTool("open_pull_request", ["title": "x", "body": "y"], from: Conversation.coordinatorID)
        #expect(refused.isError)
        #expect(!ProjectTools.specs(for: .coordinator).contains { $0.name.contains("pull_request") })

        await engine.personSays("Open a PR", in: "t_1111")
        await engine.waitUntilIdle()
        let list = await engine.handleTool("list_threads", [:], from: Conversation.coordinatorID)
        #expect(list.text.contains("PR #7 open"))
    }

    @Test("a folder with several repositories needs one named")
    func checkout() throws {
        let root = temporaryFolder()
        for name in ["api", "web"] {
            try FileManager.default.createDirectory(atPath: "\(root)/\(name)/.git", withIntermediateDirectories: true)
        }
        #expect(throws: ToolInputError.self) { try ProjectEngine.checkout(in: root, repository: nil) }
        #expect(try ProjectEngine.checkout(in: root, repository: "web") == root + "/web")
        #expect(throws: ToolInputError.self) { try ProjectEngine.checkout(in: root, repository: "docs") }
    }

    @Test("gh's JSON is read into state and a summary of the checks")
    func parse() throws {
        let json = """
        {"number":12,"url":"https://github.com/acme/shop/pull/12","title":"fix: login","state":"OPEN","isDraft":false,
         "headRefName":"openconvoy/fix-login-1111","baseRefName":"main",
         "statusCheckRollup":[{"__typename":"CheckRun","status":"COMPLETED","conclusion":"SUCCESS"},
                              {"__typename":"StatusContext","state":"PENDING"}]}
        """
        let pullRequest = try GitHubPullRequests.parse(Data(json.utf8), folder: "/tmp/x")
        #expect(pullRequest.number == 12)
        #expect(pullRequest.state == .open)
        #expect(pullRequest.checks == .pending)
        #expect(pullRequest.branch == "openconvoy/fix-login-1111")

        typealias Check = GitHubPullRequests.Fields.Check
        #expect(GitHubPullRequests.checks([]) == .none)
        #expect(GitHubPullRequests.checks([Check(status: "COMPLETED", conclusion: "SUCCESS")]) == .passing)
        #expect(GitHubPullRequests.checks([Check(status: "IN_PROGRESS"), Check(status: "COMPLETED", conclusion: "FAILURE")]) == .failing)

        let merged = try GitHubPullRequests.parse(Data(json.replacingOccurrences(of: "\"OPEN\"", with: "\"MERGED\"").utf8), folder: "/tmp/x")
        #expect(merged.state == .merged)
    }

    @Test("old saved threads without pull requests still load")
    func decoding() throws {
        let thread = Conversation(id: "t_1", title: "T", model: Self.model)
        var object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(thread)) as! [String: Any]
        object["pullRequests"] = nil
        let decoded = try JSONDecoder().decode(Conversation.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(decoded.pullRequests.isEmpty)
    }
}
