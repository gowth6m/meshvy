import Foundation
import ProcessKit

/// Merge requests through `git` and the GitLab CLI (`glab`), signed in as the
/// person, on gitlab.com or a self-hosted GitLab. The same rules as GitHub:
/// never force-push, never push the base branch, merge only when the person
/// asks.
public struct GitLabMergeRequests: PullRequestService {
    public init() {}

    public func open(folder: String, title: String, body: String, base: String?, draft: Bool) async throws -> PullRequest {
        let glab = try Self.glab()
        let branch = try await git(["rev-parse", "--abbrev-ref", "HEAD"], in: folder)
        guard branch != "HEAD" else { throw ToolInputError("The checkout is not on a branch.") }

        let target: String
        if let base, !base.isEmpty {
            target = base
        } else {
            target = try await defaultBranch(glab: glab, folder: folder)
        }
        guard branch != target, !["main", "master"].contains(branch) else {
            throw ToolInputError("\(branch) is the base branch. Commit on a branch of your own, then open the merge request from it.")
        }
        let dirty = try await git(["status", "--porcelain"], in: folder)
        if !dirty.isEmpty {
            throw ToolInputError("There are uncommitted changes. Commit them (or discard them) first:\n\(dirty)")
        }
        let ahead = try await git(["rev-list", "--count", "origin/\(target)..HEAD"], in: folder, allowFailure: true)
        if ahead == "0" {
            throw ToolInputError("\(branch) has no commits that aren't on \(target) yet, so there is nothing to review.")
        }

        // A plain push: it fails rather than overwrite anything on GitLab.
        _ = try await git(["push", "-u", "origin", "\(branch):\(branch)"], in: folder, timeout: 180)

        if let existing = try? await openRequest(for: branch, glab: glab, folder: folder) {
            return try await view(existing, repository: nil, glab: glab, folder: folder)
        }
        var arguments = ["mr", "create", "--source-branch", branch, "--target-branch", target,
                         "--title", title, "--description", body, "--yes", "--no-editor"]
        if draft { arguments.append("--draft") }
        let output = try await run(glab, arguments, in: folder, timeout: 90)
        guard let url = Self.requestURL(in: output), let number = Self.number(of: url) else {
            throw ToolInputError("glab didn't say which merge request it opened: \(output)")
        }
        return try await view(number, repository: Self.repository(of: url), glab: glab, folder: folder)
    }

    public func status(of pullRequest: PullRequest) async throws -> PullRequest {
        try await view(pullRequest.number, repository: Self.repository(of: pullRequest.url),
                       glab: try Self.glab(), folder: pullRequest.folder)
    }

    public func merge(_ pullRequest: PullRequest, method: MergeMethod) async throws -> PullRequest {
        let glab = try Self.glab()
        var arguments = ["mr", "merge", String(pullRequest.number), "--yes"]
        switch method {
        case .squash: arguments.append("--squash")
        case .rebase: arguments.append("--rebase")
        case .merge: break
        }
        if let repository = Self.repository(of: pullRequest.url) { arguments += ["--repo", repository] }
        // No --remove-source-branch: the thread's worktree still has it
        // checked out. glab sets auto-merge while a pipeline runs, which is
        // the same "merges once checks pass" GitHub's merge queue gives.
        _ = try await run(glab, arguments, in: pullRequest.folder, timeout: 120)
        return try await status(of: pullRequest)
    }

    // MARK: Reading

    private func view(_ number: Int, repository: String?, glab: String, folder: String) async throws -> PullRequest {
        var arguments = ["mr", "view", String(number), "--output", "json"]
        if let repository { arguments += ["--repo", repository] }
        let json = try await run(glab, arguments, in: folder, timeout: 30)
        return try Self.parse(Data(json.utf8), folder: folder)
    }

    /// The open merge request from `branch`, if there is one.
    private func openRequest(for branch: String, glab: String, folder: String) async throws -> Int? {
        let json = try await run(glab, ["mr", "list", "--source-branch", branch, "--output", "json"], in: folder, timeout: 30)
        guard let list = JSONValue.parse(json)?.array else { return nil }
        return list.first { ($0["state"]?.string ?? "opened") == "opened" }?["iid"]?.int
    }

    private func defaultBranch(glab: String, folder: String) async throws -> String {
        if let json = try? await run(glab, ["repo", "view", "--output", "json"], in: folder, timeout: 30),
           let name = JSONValue.parse(json)?["default_branch"]?.string, !name.isEmpty {
            return name
        }
        let head = try await git(["symbolic-ref", "--short", "refs/remotes/origin/HEAD"], in: folder)
        return head.hasPrefix("origin/") ? String(head.dropFirst("origin/".count)) : head
    }

    /// Reads `glab mr view --output json`, which is GitLab's merge request
    /// object from its REST API.
    static func parse(_ data: Data, folder: String, now: Date = Date()) throws -> PullRequest {
        guard let json = JSONValue.parse(data), let number = json["iid"]?.int, let url = json["web_url"]?.string else {
            throw ToolInputError("Could not read the merge request from glab: \(String(decoding: data, as: UTF8.self))")
        }
        let state: PullRequest.State
        switch (json["state"]?.string ?? "opened").lowercased() {
        case "merged": state = .merged
        case "closed", "locked": state = .closed
        default:
            let draft = json["draft"]?.bool ?? json["work_in_progress"]?.bool ?? false
            state = draft ? .draft : .open
        }
        let pipeline = json["head_pipeline"]?["status"]?.string ?? json["pipeline"]?["status"]?.string
        return PullRequest(
            url: url,
            number: number,
            title: json["title"]?.string ?? "",
            branch: json["source_branch"]?.string ?? "",
            base: json["target_branch"]?.string ?? "",
            state: state,
            checks: checks(pipeline),
            folder: folder,
            updatedAt: now
        )
    }

    /// A GitLab pipeline status as OpenConvoy's checks.
    static func checks(_ status: String?) -> PullRequest.Checks {
        guard let status = status?.lowercased(), !status.isEmpty else { return .none }
        switch status {
        case "success": return .passing
        case "failed", "canceled", "cancelled": return .failing
        case "skipped", "manual": return .none
        default: return .pending // created, waiting_for_resource, preparing, pending, running, scheduled
        }
    }

    /// The merge request page in glab's output, which also prints progress.
    static func requestURL(in output: String) -> String? {
        output.split(whereSeparator: \.isWhitespace).map(String.init)
            .last { $0.hasPrefix("http") && $0.contains("/-/merge_requests/") }
    }

    /// `https://gitlab.com/group/repo/-/merge_requests/12` → 12.
    static func number(of url: String) -> Int? {
        url.components(separatedBy: "/-/merge_requests/").last
            .flatMap { Int($0.prefix { $0.isNumber }) }
    }

    /// `https://gitlab.com/group/repo/-/merge_requests/12` → the project's
    /// page, which `glab --repo` accepts, so a self-hosted server resolves too.
    static func repository(of url: String) -> String? {
        let parts = url.components(separatedBy: "/-/merge_requests/")
        return parts.count == 2 ? parts[0] : nil
    }

    // MARK: Processes

    static func glab() throws -> String {
        guard let path = ProcessStream.locate("glab") else {
            throw ToolInputError("The GitLab CLI isn't installed. Install it (brew install glab) and sign in with glab auth login to open merge requests from OpenConvoy.")
        }
        return path
    }

    static var environment: [String: String] {
        var environment = GitHubPullRequests.environment
        environment["GLAB_NO_PROMPT"] = "1"
        environment["GLAB_CHECK_UPDATE"] = "false"
        return environment
    }

    private func git(_ arguments: [String], in folder: String, timeout: TimeInterval = 30, allowFailure: Bool = false) async throws -> String {
        do {
            return try await run(Shell.gitPath, arguments, in: folder, timeout: timeout)
        } catch where allowFailure {
            return ""
        }
    }

    private func run(_ executable: String, _ arguments: [String], in folder: String, timeout: TimeInterval) async throws -> String {
        let result = await Shell.runAsync(executable, arguments, cwd: folder, timeout: timeout, environment: Self.environment)
        guard result.ok else {
            let name = (executable as NSString).lastPathComponent
            let detail = (result.stderr.isEmpty ? result.stdout : result.stderr).trimmingCharacters(in: .whitespacesAndNewlines)
            if result.timedOut { throw ToolInputError("\(name) \(arguments.first ?? "") timed out.") }
            if name == "glab" && (detail.contains("auth login") || detail.contains("401")) {
                throw ToolInputError("The GitLab CLI isn't signed in. Run glab auth login in Terminal, then try again.")
            }
            throw ToolInputError("\(name) \(arguments.prefix(2).joined(separator: " ")) failed: \(detail)")
        }
        return result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Opens, reads and merges on whichever host a checkout's `origin` points
/// at: GitHub through `gh`, GitLab through `glab`.
public struct HostedPullRequests: PullRequestService {
    var github: PullRequestService
    var gitlab: PullRequestService
    /// Tells a self-hosted server apart when its name doesn't: true when
    /// `glab` is signed in to that host.
    var glabKnows: @Sendable (String) async -> Bool

    public init(
        github: PullRequestService = GitHubPullRequests(),
        gitlab: PullRequestService = GitLabMergeRequests(),
        glabKnows: @escaping @Sendable (String) async -> Bool = HostedPullRequests.glabSignedIn
    ) {
        self.github = github
        self.gitlab = gitlab
        self.glabKnows = glabKnows
    }

    public func open(folder: String, title: String, body: String, base: String?, draft: Bool) async throws -> PullRequest {
        let host = await Self.host(of: folder, glabKnows: glabKnows)
        return try await service(host).open(folder: folder, title: title, body: body, base: base, draft: draft)
    }

    public func status(of pullRequest: PullRequest) async throws -> PullRequest {
        try await service(pullRequest.host).status(of: pullRequest)
    }

    public func merge(_ pullRequest: PullRequest, method: MergeMethod) async throws -> PullRequest {
        try await service(pullRequest.host).merge(pullRequest, method: method)
    }

    public func feedback(on pullRequest: PullRequest) async throws -> [PullRequestFeedback] {
        try await service(pullRequest.host).feedback(on: pullRequest)
    }

    private func service(_ host: GitHost) -> PullRequestService {
        host == .gitlab ? gitlab : github
    }

    /// The host of the checkout's `origin`. GitHub when it can't tell, since
    /// `gh` also serves GitHub Enterprise.
    public static func host(of folder: String, glabKnows: @Sendable (String) async -> Bool = glabSignedIn) async -> GitHost {
        let result = await Shell.runAsync(Shell.gitPath, ["remote", "get-url", "origin"], cwd: folder, timeout: 15)
        let remote = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return await host(ofRemote: remote, glabKnows: glabKnows)
    }

    static func host(ofRemote remote: String, glabKnows: @Sendable (String) async -> Bool) async -> GitHost {
        if let guess = GitHost.guess(remote: remote) { return guess }
        guard let name = GitHost.hostname(ofRemote: remote) else { return .github }
        return await glabKnows(name) ? .gitlab : .github
    }

    /// Whether `glab` is signed in to `hostname`.
    public static let glabSignedIn: @Sendable (String) async -> Bool = { hostname in
        guard let glab = ProcessStream.locate("glab") else { return false }
        let result = await Shell.runAsync(glab, ["auth", "status", "--hostname", hostname], cwd: nil, timeout: 15,
                                          environment: GitLabMergeRequests.environment)
        return result.ok
    }
}
