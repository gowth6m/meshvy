import Foundation
import Testing

@testable import ProjectKit

/// GitHub as a script: the test sets what the next read returns.
final class ScriptedGitHub: PullRequestService, @unchecked Sendable {
    private let lock = NSLock()
    private var _checks: PullRequest.Checks = .pending
    private var _state: PullRequest.State = .open
    private var _head = "aaaa1111"
    private var _failed: [PullRequest.FailedCheck] = []
    private var _feedback: [PullRequestFeedback] = []
    private var _reads = 0

    var reads: Int { lock.withLock { _reads } }

    func set(checks: PullRequest.Checks? = nil, state: PullRequest.State? = nil, head: String? = nil,
             failed: [PullRequest.FailedCheck]? = nil) {
        lock.withLock {
            if let checks { _checks = checks }
            if let state { _state = state }
            if let head { _head = head }
            if let failed { _failed = failed }
        }
    }

    func add(_ item: PullRequestFeedback) { lock.withLock { _feedback.append(item) } }

    private func current(_ base: PullRequest) -> PullRequest {
        lock.withLock {
            var out = base
            out.checks = _checks
            out.state = _state
            out.headSHA = _head
            out.failedChecks = _checks == .failing ? _failed : []
            out.watch = nil
            return out
        }
    }

    func open(folder: String, title: String, body: String, base: String?, draft: Bool) async throws -> PullRequest {
        current(PullRequest(url: "https://github.com/acme/shop/pull/7", number: 7, title: title,
                            branch: "openconvoy/fix-login-1111", base: "main", state: .open, folder: folder))
    }

    func status(of pullRequest: PullRequest) async throws -> PullRequest {
        lock.withLock { _reads += 1 }
        return current(pullRequest)
    }

    func merge(_ pullRequest: PullRequest, method: MergeMethod) async throws -> PullRequest { pullRequest }

    func feedback(on pullRequest: PullRequest) async throws -> [PullRequestFeedback] { lock.withLock { _feedback } }
}

@Suite("PR Watch")
struct PullRequestWatchTests {
    static let model = ModelChoice.api(.anthropic, "claude-opus-5-5")

    /// Opens a pull request when asked; answers any GitHub wake with a reply.
    static func thread() -> ScriptedClient {
        ScriptedClient { request in
            if request.lastWake.contains("<pull-request-activity") {
                return request.afterTool ? .assistant("") : call("post_message", ["text": "On it.", "update_type": "progress"])
            }
            if !request.afterTool { return call("open_pull_request", ["title": "fix: login", "body": "b"]) }
            return .assistant("")
        }
    }

    func makeEngine(_ github: ScriptedGitHub, client: ScriptedClient, watch: Bool = true) -> ProjectEngine {
        let folder = temporaryFolder()
        try? FileManager.default.createDirectory(atPath: folder + "/.git", withIntermediateDirectories: true)
        var state = ProjectState(settings: ProjectSettings(name: "Shop", folders: [folder], coordinatorModel: Self.model,
                                                           threadModel: Self.model, watchPullRequests: watch))
        state.threads.append(Conversation(id: "t_1111", title: "Fix login", model: Self.model, folder: folder))
        return ProjectEngine(state: state, runtimes: ScriptedRuntimes(clients: [Self.model.spec: client]),
                             memory: MemoryStore(folder: temporaryFolder()), pullRequests: github)
    }

    func githubWakes(_ client: ScriptedClient) -> [String] {
        client.requests.filter { !$0.afterTool }.map(\.lastWake).filter { $0.contains("<pull-request-activity") }
    }

    @Test("failed checks wake the thread once per push, with the failing checks named")
    func failedChecks() async throws {
        let github = ScriptedGitHub()
        let client = Self.thread()
        let engine = makeEngine(github, client: client)
        await engine.personSays("Open a PR", in: "t_1111")
        await engine.waitUntilIdle()

        await engine.watchPullRequests()
        await engine.waitUntilIdle()
        #expect(githubWakes(client).isEmpty)

        github.set(checks: .failing, failed: [.init(name: "build", url: "https://github.com/acme/shop/actions/runs/9")])
        await engine.watchPullRequests()
        await engine.waitUntilIdle()
        let wakes = githubWakes(client)
        #expect(wakes.count == 1)
        #expect(wakes.first?.contains("trust=\"untrusted\"") == true)
        #expect(wakes.first?.contains("- build: https://github.com/acme/shop/actions/runs/9") == true)
        let note = try #require(await engine.state.conversation("t_1111")?.messages.first { $0.text.hasPrefix("PR Watch:") })
        #expect(note.text == "PR Watch: Checks failed on #7: build.")

        // Same commit, still failing: nothing new.
        await engine.watchPullRequests()
        await engine.waitUntilIdle()
        #expect(githubWakes(client).count == 1)

        // A new push that fails again is news.
        github.set(head: "bbbb2222")
        await engine.watchPullRequests()
        await engine.waitUntilIdle()
        #expect(githubWakes(client).count == 2)
    }

    @Test("reviews and comments wake the thread; bot chatter and old comments don't")
    func reviews() async throws {
        let github = ScriptedGitHub()
        let client = Self.thread()
        let engine = makeEngine(github, client: client)
        await engine.personSays("Open a PR", in: "t_1111")
        await engine.waitUntilIdle()

        github.add(PullRequestFeedback(id: "comment:1", kind: .comment, author: "vercel[bot]", body: "Preview ready"))
        github.add(PullRequestFeedback(id: "review:1", kind: .review, author: "sam", state: "COMMENTED", body: ""))
        await engine.watchPullRequests()
        await engine.waitUntilIdle()
        #expect(githubWakes(client).isEmpty)

        github.add(PullRequestFeedback(id: "review:2", kind: .review, author: "sam", state: "CHANGES_REQUESTED", body: "Please add a test."))
        github.add(PullRequestFeedback(id: "line:5", kind: .line, author: "sam", body: "Off by one?", path: "Sources/Login.swift", line: 42))
        await engine.watchPullRequests()
        await engine.waitUntilIdle()
        let wake = try #require(githubWakes(client).first)
        #expect(wake.contains("sam requested changes:\n> Please add a test."))
        #expect(wake.contains("sam commented on Sources/Login.swift line 42:\n> Off by one?"))
        #expect(!wake.contains("Preview ready"))
        let messages = try #require(await engine.state.conversation("t_1111")?.messages)
        #expect(messages.contains { $0.text == "PR Watch: Changes requested on #7 by sam." })

        await engine.watchPullRequests()
        await engine.waitUntilIdle()
        #expect(githubWakes(client).count == 1)
    }

    @Test("a merge on GitHub wakes the thread, and the resolved thread reopens for news")
    func mergedElsewhere() async throws {
        let github = ScriptedGitHub()
        let client = Self.thread()
        let engine = makeEngine(github, client: client)
        await engine.personSays("Open a PR", in: "t_1111")
        await engine.waitUntilIdle()
        await engine.setResolved("t_1111", true)

        github.set(state: .merged)
        await engine.watchPullRequests()
        await engine.waitUntilIdle()
        #expect(githubWakes(client).first?.contains("was merged on GitHub") == true)
        #expect(await engine.state.conversation("t_1111")?.resolvedAt == nil)

        // Merged pull requests aren't read again.
        let reads = github.reads
        await engine.watchPullRequests()
        #expect(github.reads == reads)
    }

    @Test("with PR Watch off, nothing is read and nothing wakes")
    func off() async throws {
        let github = ScriptedGitHub()
        let client = Self.thread()
        let engine = makeEngine(github, client: client, watch: false)
        await engine.personSays("Open a PR", in: "t_1111")
        await engine.waitUntilIdle()
        github.set(checks: .failing)
        await engine.watchPullRequests()
        await engine.waitUntilIdle()
        #expect(github.reads == 0)
        #expect(githubWakes(client).isEmpty)
    }

    @Test("a pull request from before PR Watch starts from what is there now")
    func baseline() {
        let stored = PullRequest(url: "u", number: 3, title: "t", branch: "b", base: "main", state: .open, folder: "/f")
        var fresh = stored
        fresh.checks = .failing
        fresh.headSHA = "cccc"
        let old = [PullRequestFeedback(id: "comment:9", kind: .comment, author: "sam", body: "old")]
        let report = PullRequestWatch.report(stored: stored, fresh: fresh, feedback: old)
        #expect(report.wake == nil)
        #expect(report.pullRequest.watch == PullRequest.WatchMark(seen: ["comment:9"], reportedFailure: "cccc"))
    }

    @Test("a plain status read keeps PR Watch's mark")
    func statusKeepsMark() async throws {
        let github = ScriptedGitHub()
        let engine = makeEngine(github, client: Self.thread(), watch: false)
        await engine.personSays("Open a PR", in: "t_1111")
        await engine.waitUntilIdle()
        #expect(await engine.state.conversation("t_1111")?.pullRequests.first?.watch == PullRequest.WatchMark())
        await engine.refreshPullRequests(in: "t_1111")
        #expect(await engine.state.conversation("t_1111")?.pullRequests.first?.watch == PullRequest.WatchMark())
    }

    @Test("gh's reviews, comments and line comments are read")
    func parseFeedback() throws {
        let view = """
        {"reviews":[{"id":"PRR_1","author":{"login":"sam"},"body":"LGTM","state":"APPROVED","submittedAt":"2026-12-29T10:00:00Z"},
                    {"id":"PRR_2","author":{"login":"sam"},"body":"","state":"PENDING"}],
         "comments":[{"id":"IC_1","author":{"login":"kim"},"body":"Why?","createdAt":"2026-12-29T11:00:00Z","url":"https://x/1"}]}
        """
        let items = try GitHubPullRequests.parseFeedback(Data(view.utf8))
        #expect(items.map(\.id) == ["review:PRR_1", "comment:IC_1"])
        #expect(items[0].state == "APPROVED")
        #expect(items[0].at != nil)

        let lines = """
        [{"id":55,"user":{"login":"sam"},"body":"nit","path":"a.swift","line":null,"original_line":7,"html_url":"https://x/55","created_at":"2026-12-29T12:00:00Z"}]
        """
        let line = try #require(try GitHubPullRequests.parseLineComments(Data(lines.utf8)).first)
        #expect(line.id == "line:55")
        #expect(line.line == 7)

        let path = try #require(GitHubPullRequests.apiPath("https://github.com/acme/shop/pull/7", "comments"))
        #expect(path.host == "github.com")
        #expect(path.path == "repos/acme/shop/pulls/7/comments")
        #expect(GitHubPullRequests.apiPath("https://github.com/acme/shop", "comments") == nil)

        let rollup = """
        {"number":1,"url":"u","title":"t","state":"OPEN","headRefName":"b","headRefOid":"abc","baseRefName":"main",
         "statusCheckRollup":[{"name":"build","status":"COMPLETED","conclusion":"FAILURE","detailsUrl":"https://ci/1"},
                              {"context":"lint","state":"ERROR","targetUrl":""}]}
        """
        let pullRequest = try GitHubPullRequests.parse(Data(rollup.utf8), folder: "/f")
        #expect(pullRequest.headSHA == "abc")
        #expect(pullRequest.failedChecks == [.init(name: "build", url: "https://ci/1"), .init(name: "lint")])
    }
}
