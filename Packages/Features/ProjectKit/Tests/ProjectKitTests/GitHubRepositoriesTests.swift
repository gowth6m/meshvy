import Foundation
import Testing

@testable import ProjectKit

@Suite("GitHub repositories")
struct GitHubRepositoriesTests {
    static let claude = ModelChoice.api(.anthropic, "claude-opus-5-5")

    @Test("owner/name comes out of what a person pastes", arguments: [
        ("acme/shop-web", "acme/shop-web"),
        ("  acme/shop-web  ", "acme/shop-web"),
        ("https://github.com/acme/shop-web", "acme/shop-web"),
        ("https://github.com/acme/shop-web.git", "acme/shop-web"),
        ("https://github.com/acme/shop-web/pull/12", "acme/shop-web"),
        ("github.com/acme/shop.web", "acme/shop.web"),
        ("git@github.com:acme/shop-web.git", "acme/shop-web"),
        ("ssh://git@github.com/acme/shop-web", "acme/shop-web"),
    ])
    func pasted(input: String, expected: String) {
        #expect(GitHubRepositories.fullName(from: input) == expected)
    }

    @Test("text that isn't a GitHub repository reads as none", arguments: [
        "shop", "acme/", "/shop", "https://gitlab.com/acme/shop", "git@gitlab.com:acme/shop.git",
        "acme shop/web", "../etc", "acme/../x", "",
    ])
    func notPasted(input: String) {
        #expect(GitHubRepositories.fullName(from: input) == nil)
    }

    @Test("a clone's folder maps back to its owner/name, and other folders don't")
    func folders() {
        let root = "/Users/ada/.openconvoy/repos"
        let folder = GitHubRepositories.folder(for: "acme/shop-web", root: root)
        #expect(folder == "/Users/ada/.openconvoy/repos/acme/shop-web")
        #expect(GitHubRepositories.fullName(ofFolder: folder, root: root) == "acme/shop-web")
        #expect(GitHubRepositories.fullName(ofFolder: "/Users/ada/code/shop-web", root: root) == nil)
        #expect(GitHubRepositories.fullName(ofFolder: root + "/acme", root: root) == nil)
        #expect(GitHubRepositories.fullName(ofFolder: root + "/acme/shop/src", root: root) == nil)
    }

    @Test("pages from gh api --paginate are read back to back, newest push first, without repeats")
    func parsePages() throws {
        let text = """
        [{"full_name":"acme/shop-web","description":"Store [beta] {x}","private":true,"fork":false,"archived":false,"default_branch":"main","pushed_at":"2026-12-30T10:00:00Z"},
         {"full_name":"ada/dotfiles","description":null,"private":false,"fork":true,"archived":false,"default_branch":"master","pushed_at":"2026-12-01T10:00:00Z"}][{"full_name":"acme/shop-api","description":"say \\"hi\\" ]","private":true,"default_branch":"main","pushed_at":"2026-12-31T09:00:00Z"},
         {"full_name":"ACME/shop-web","private":true,"pushed_at":"2026-12-30T10:00:00Z"}]
        """
        let repositories = try GitHubRepositories.parse(text)
        #expect(repositories.map(\.fullName) == ["acme/shop-api", "acme/shop-web", "ada/dotfiles"])
        #expect(repositories[0].description == "say \"hi\" ]")
        #expect(repositories[1].isPrivate)
        #expect(repositories[1].description == "Store [beta] {x}")
        #expect(repositories[2].isFork)
        #expect(repositories[2].defaultBranch == "master")
        #expect(repositories[2].owner == "ada")
        #expect(repositories[2].name == "dotfiles")
    }

    @Test("an empty account reads as no repositories")
    func parseEmpty() throws {
        #expect(try GitHubRepositories.parse("[]").isEmpty)
        #expect(try GitHubRepositories.parse("").isEmpty)
    }

    @Test("a repository added after the project started becomes the coordinator's folder")
    func coordinatorFollowsFolders() async {
        let settings = ProjectSettings(name: "Shop", coordinatorModel: Self.claude, threadModel: Self.claude)
        let engine = ProjectEngine(state: ProjectState(settings: settings), runtimes: ScriptedRuntimes(clients: [:]),
                                   memory: MemoryStore(folder: temporaryFolder() + "/.memory"))
        #expect(await engine.state.coordinator.folder == nil)

        var next = settings
        next.folders = ["/repos/acme/shop-web", "/repos/acme/shop-api"]
        await engine.update(settings: next)
        #expect(await engine.state.coordinator.folder == "/repos/acme/shop-web")

        // Adding another keeps the coordinator where it is.
        next.folders.insert("/repos/acme/mobile", at: 0)
        await engine.update(settings: next)
        #expect(await engine.state.coordinator.folder == "/repos/acme/shop-web")

        // Removing its folder moves it to the first one left.
        next.folders.removeAll { $0 == "/repos/acme/shop-web" }
        await engine.update(settings: next)
        #expect(await engine.state.coordinator.folder == "/repos/acme/mobile")
    }
}

@Suite("Sign in with GitHub")
struct GitHubSignInTests {
    @Test("gh wins when installed; the token is only for a Mac without it")
    func modes() {
        #expect(GitHubAccess.mode(gh: "/opt/homebrew/bin/gh", token: "t") == .cli("/opt/homebrew/bin/gh"))
        #expect(GitHubAccess.mode(gh: nil, token: "t") == .token("t"))
        #expect(GitHubAccess.mode(gh: nil, token: nil) == .none)
    }

    @Test("the device flow asks for a code with the client ID and scopes, and reads it back")
    func start() async throws {
        let transport = FixedTransport { _ in
            (Data(#"{"device_code":"dev123","user_code":"WDJB-MJHT","verification_uri":"https://github.com/login/device","expires_in":900,"interval":5}"#.utf8), 200)
        }
        let now = Date(timeIntervalSince1970: 1_000)
        let code = try await GitHubDeviceFlow.start(clientID: "Iv1.abc", transport: transport, now: now)
        #expect(code.userCode == "WDJB-MJHT")
        #expect(code.deviceCode == "dev123")
        #expect(code.verificationURL.absoluteString == "https://github.com/login/device")
        #expect(code.interval == 5)
        #expect(code.expiresAt == now.addingTimeInterval(900))
        let request = try #require(transport.requests.first)
        #expect(request.url?.absoluteString == "https://github.com/login/device/code")
        #expect(request.value(forHTTPHeaderField: "Accept") == "application/json")
        let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
        #expect(body == "client_id=Iv1.abc&scope=repo%20read%3Aorg")
    }

    @Test("polling reads a token, waiting, slowing down, and each way it can fail")
    func poll() {
        func parse(_ text: String) -> GitHubDeviceFlow.Poll { GitHubDeviceFlow.parse(Data(text.utf8)) }
        #expect(parse(#"{"access_token":"gho_x","token_type":"bearer","scope":"repo"}"#) == .token("gho_x"))
        #expect(parse(#"{"error":"authorization_pending"}"#) == .pending)
        #expect(parse(#"{"error":"slow_down","interval":10}"#) == .slowDown(10))
        if case .failed(let message) = parse(#"{"error":"access_denied"}"#) { #expect(message.contains("cancelled")) } else { Issue.record("not failed") }
        if case .failed(let message) = parse(#"{"error":"expired_token"}"#) { #expect(message.contains("expired")) } else { Issue.record("not failed") }
        if case .failed(let message) = parse(#"{"error":"device_flow_disabled"}"#) { #expect(message.contains("Enable Device Flow")) } else { Issue.record("not failed") }
    }

    @Test("git gets the token from its credential helper, from the environment, not the command line")
    func credentialHelper() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["git"] + GitHubAccess.gitArguments(["credential", "fill"])
        var environment = ProcessInfo.processInfo.environment
        environment[GitHubAccess.tokenVariable] = "gho_secret"
        environment["GIT_TERMINAL_PROMPT"] = "0"
        process.environment = environment
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = Pipe()
        try process.run()
        input.fileHandleForWriting.write(Data("protocol=https\nhost=github.com\npath=acme/shop.git\n\n".utf8))
        try input.fileHandleForWriting.close()
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        #expect(text.contains("username=x-access-token"))
        #expect(text.contains("password=gho_secret"))
        #expect(!(process.arguments ?? []).joined().contains("gho_secret"))
    }

    @Test("lists are read 100 at a time until a short page")
    func pages() async throws {
        let transport = FixedTransport { request in
            let page = request.url?.absoluteString.hasSuffix("&page=1") == true
            let items = page ? Array(repeating: #"{"full_name":"a/b"}"#, count: 100) : [#"{"full_name":"a/c"}"#]
            return (Data("[\(items.joined(separator: ","))]".utf8), 200)
        }
        let api = GitHubAPI(token: "t", transport: transport)
        let pages = try await api.pages("user/repos?sort=pushed")
        #expect(pages.count == 2)
        #expect(transport.requests.map { $0.url?.absoluteString ?? "" } == [
            "https://api.github.com/user/repos?sort=pushed&per_page=100&page=1",
            "https://api.github.com/user/repos?sort=pushed&per_page=100&page=2",
        ])
        #expect(transport.requests.first?.value(forHTTPHeaderField: "Authorization") == "Bearer t")
    }

    @Test("an expired token says to sign in again")
    func expired() async {
        let api = GitHubAPI(token: "t", transport: FixedTransport { _ in (Data(#"{"message":"Bad credentials"}"#.utf8), 401) })
        await #expect(throws: ToolInputError.self) { try await api.login() }
        #expect(GitHubAPI.failure(status: 401, data: Data()).message.contains("Sign in with GitHub again"))
    }

    @Test("a pull request, its checks and its reviews read from the REST API")
    func restPullRequest() throws {
        let pull = #"{"number":7,"html_url":"https://github.com/acme/shop/pull/7","title":"Fix login","state":"open","draft":false,"merged":false,"merged_at":null,"head":{"ref":"openconvoy/fix-login-k3j9","sha":"abc"},"base":{"ref":"main"},"additions":12,"deletions":3}"#
        let runs = GitHubRESTPullRequests.parseCheckRuns(Data(#"{"total_count":2,"check_runs":[{"name":"build","status":"completed","conclusion":"success","details_url":"https://x/1"},{"name":"test","status":"completed","conclusion":"failure","details_url":"https://x/2"}]}"#.utf8))
        let statuses = GitHubRESTPullRequests.parseStatuses(Data(#"{"state":"pending","statuses":[{"state":"pending","context":"vercel","target_url":"https://v"}]}"#.utf8))
        let pr = try GitHubRESTPullRequests.parse(Data(pull.utf8), checks: runs + statuses, folder: "/w")
        #expect(pr.number == 7)
        #expect(pr.state == .open)
        #expect(pr.branch == "openconvoy/fix-login-k3j9")
        #expect(pr.base == "main")
        #expect(pr.headSHA == "abc")
        #expect(pr.additions == 12 && pr.deletions == 3)
        #expect(pr.checks == .failing)
        #expect(pr.failedChecks == [PullRequest.FailedCheck(name: "test", url: "https://x/2")])

        let merged = pull.replacingOccurrences(of: #""merged":false"#, with: #""merged":true"#)
        #expect(try GitHubRESTPullRequests.parse(Data(merged.utf8), checks: [], folder: "/w").state == .merged)
        let pending = GitHubRESTPullRequests.parseCheckRuns(Data(#"{"check_runs":[{"name":"build","status":"in_progress","conclusion":null}]}"#.utf8))
        #expect(try GitHubRESTPullRequests.parse(Data(pull.utf8), checks: pending, folder: "/w").checks == .pending)

        let reviews = GitHubRESTPullRequests.parseReviews(Data(#"[{"id":1,"user":{"login":"ada"},"state":"CHANGES_REQUESTED","body":"Rename it","submitted_at":"2026-12-31T10:00:00Z"},{"id":2,"user":{"login":"bob"},"state":"PENDING","body":""}]"#.utf8))
        #expect(reviews.map(\.id) == ["review:1"])
        #expect(reviews.first?.state == "CHANGES_REQUESTED")
        let comments = GitHubRESTPullRequests.parseComments(Data(#"[{"id":9,"user":{"login":"ada"},"body":"LGTM","created_at":"2026-12-31T11:00:00Z","html_url":"https://c"}]"#.utf8))
        #expect(comments.first?.id == "comment:9")
        #expect(comments.first?.kind == .comment)
    }

    @Test("pull request links map to owner/name and number, and only github.com works")
    func references() throws {
        let (repository, number) = try GitHubRESTPullRequests.reference("https://github.com/acme/shop/pull/7")
        #expect(repository == "acme/shop" && number == 7)
        #expect(throws: ToolInputError.self) { try GitHubRESTPullRequests.reference("https://ghe.acme.com/acme/shop/pull/7") }
    }
}
