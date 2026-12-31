import Foundation
import ProcessKit

/// Pull requests through `git` and the GitHub CLI (`gh`), signed in as the
/// person, or, on a Mac without `gh`, through GitHub's API with the token
/// from Sign in with GitHub. OpenConvoy never force-pushes, never pushes the base branch, and only
/// merges when the person asks, by the button or on a decision card.
public struct GitHubPullRequests: PullRequestService {
    public init() {}

    static let fields = "number,url,title,state,isDraft,headRefName,headRefOid,baseRefName,statusCheckRollup,additions,deletions"

    /// The REST service on a Mac without `gh` where the person signed in
    /// with GitHub; nil when `gh` is installed.
    private var rest: GitHubRESTPullRequests? {
        if case .token(let token) = GitHubAccess.mode() { return GitHubRESTPullRequests(api: GitHubAPI(token: token)) }
        return nil
    }

    public func open(folder: String, title: String, body: String, base: String?, draft: Bool) async throws -> PullRequest {
        if let rest { return try await rest.open(folder: folder, title: title, body: body, base: base, draft: draft) }
        let gh = try Self.gh()
        let branch = try await git(["rev-parse", "--abbrev-ref", "HEAD"], in: folder)
        guard branch != "HEAD" else { throw ToolInputError("The checkout is not on a branch.") }

        let target: String
        if let base, !base.isEmpty {
            target = base
        } else {
            target = try await defaultBranch(gh: gh, folder: folder)
        }
        guard branch != target, !["main", "master"].contains(branch) else {
            throw ToolInputError("\(branch) is the base branch. Commit on a branch of your own, then open the pull request from it.")
        }
        let dirty = try await git(["status", "--porcelain"], in: folder)
        if !dirty.isEmpty {
            throw ToolInputError("There are uncommitted changes. Commit them (or discard them) first:\n\(dirty)")
        }
        let ahead = try await git(["rev-list", "--count", "origin/\(target)..HEAD"], in: folder, allowFailure: true)
        if ahead == "0" {
            throw ToolInputError("\(branch) has no commits that aren't on \(target) yet, so there is nothing to review.")
        }

        // A plain push: it fails rather than overwrite anything on GitHub.
        _ = try await git(["push", "-u", "origin", "\(branch):\(branch)"], in: folder, timeout: 180)

        if let existing = try? await view(branch, gh: gh, folder: folder), existing.isOpen {
            return existing
        }
        var arguments = ["pr", "create", "--head", branch, "--base", target, "--title", title, "--body", body]
        if draft { arguments.append("--draft") }
        let url = try await run(gh, arguments, in: folder, timeout: 60)
        return try await view(url.components(separatedBy: "\n").last ?? url, gh: gh, folder: folder)
    }

    public func status(of pullRequest: PullRequest) async throws -> PullRequest {
        if let rest { return try await rest.status(of: pullRequest) }
        return try await view(pullRequest.url, gh: try Self.gh(), folder: pullRequest.folder)
    }

    public func merge(_ pullRequest: PullRequest, method: MergeMethod) async throws -> PullRequest {
        if let rest { return try await rest.merge(pullRequest, method: method) }
        let gh = try Self.gh()
        // No --delete-branch: the thread's worktree still has it checked out.
        _ = try await run(gh, ["pr", "merge", pullRequest.url, "--\(method.rawValue)"], in: pullRequest.folder, timeout: 120)
        return try await view(pullRequest.url, gh: gh, folder: pullRequest.folder)
    }

    public func feedback(on pullRequest: PullRequest) async throws -> [PullRequestFeedback] {
        if let rest { return try await rest.feedback(on: pullRequest) }
        let gh = try Self.gh()
        let json = try await run(gh, ["pr", "view", pullRequest.url, "--json", "reviews,comments"], in: pullRequest.folder, timeout: 30)
        var out = try Self.parseFeedback(Data(json.utf8))
        // Line comments aren't in `gh pr view`; the REST API has them.
        if let (host, path) = Self.apiPath(pullRequest.url, "comments?per_page=100") {
            var arguments = ["api", path]
            if host != "github.com" { arguments += ["--hostname", host] }
            if let lines = try? await run(gh, arguments, in: pullRequest.folder, timeout: 30) {
                out += (try? Self.parseLineComments(Data(lines.utf8))) ?? []
            }
        }
        return out.sorted { ($0.at ?? .distantPast) < ($1.at ?? .distantPast) }
    }

    // MARK: Reading

    private func view(_ reference: String, gh: String, folder: String) async throws -> PullRequest {
        let json = try await run(gh, ["pr", "view", reference, "--json", Self.fields], in: folder, timeout: 30)
        return try Self.parse(Data(json.utf8), folder: folder)
    }

    private func defaultBranch(gh: String, folder: String) async throws -> String {
        if let name = try? await run(gh, ["repo", "view", "--json", "defaultBranchRef", "-q", ".defaultBranchRef.name"], in: folder, timeout: 30),
           !name.isEmpty {
            return name
        }
        let head = try await git(["symbolic-ref", "--short", "refs/remotes/origin/HEAD"], in: folder)
        return head.hasPrefix("origin/") ? String(head.dropFirst("origin/".count)) : head
    }

    struct Fields: Decodable {
        struct Check: Decodable {
            var status: String?
            var conclusion: String?
            var state: String?
            /// Check runs have a name and details link; commit statuses a
            /// context and target link.
            var name: String?
            var context: String?
            var detailsUrl: String?
            var targetUrl: String?
        }

        var number: Int
        var url: String
        var title: String
        var state: String
        var isDraft: Bool?
        var headRefName: String
        var headRefOid: String?
        var baseRefName: String
        var statusCheckRollup: [Check]?
        var additions: Int?
        var deletions: Int?
    }

    /// Reads `gh pr view --json` output.
    static func parse(_ data: Data, folder: String, now: Date = Date()) throws -> PullRequest {
        let fields: Fields
        do {
            fields = try JSONDecoder().decode(Fields.self, from: data)
        } catch {
            throw ToolInputError("Could not read the pull request from gh: \(String(decoding: data, as: UTF8.self))")
        }
        let state: PullRequest.State
        switch fields.state.uppercased() {
        case "MERGED": state = .merged
        case "CLOSED": state = .closed
        default: state = fields.isDraft == true ? .draft : .open
        }
        return PullRequest(
            url: fields.url,
            number: fields.number,
            title: fields.title,
            branch: fields.headRefName,
            base: fields.baseRefName,
            state: state,
            checks: checks(fields.statusCheckRollup ?? []),
            folder: folder,
            updatedAt: now,
            additions: fields.additions ?? 0,
            deletions: fields.deletions ?? 0,
            headSHA: fields.headRefOid ?? "",
            failedChecks: failedChecks(fields.statusCheckRollup ?? [])
        )
    }

    static let failedResults: Set<String> = ["FAILURE", "ERROR", "TIMED_OUT", "CANCELLED", "ACTION_REQUIRED", "STARTUP_FAILURE"]

    static func failedChecks(_ rollup: [Fields.Check]) -> [PullRequest.FailedCheck] {
        rollup.compactMap { check in
            guard failedResults.contains((check.conclusion ?? check.state ?? "").uppercased()) else { return nil }
            let link = check.detailsUrl ?? check.targetUrl
            return PullRequest.FailedCheck(name: check.name ?? check.context ?? "A check",
                                           url: (link?.isEmpty ?? true) ? nil : link)
        }
    }

    struct Login: Decodable { var login: String? }

    struct FeedbackFields: Decodable {
        struct Review: Decodable {
            var id: String?
            var author: Login?
            var body: String?
            var state: String?
            var submittedAt: String?
        }
        struct Comment: Decodable {
            var id: String?
            var author: Login?
            var body: String?
            var createdAt: String?
            var url: String?
        }
        var reviews: [Review]?
        var comments: [Comment]?
    }

    struct LineComment: Decodable {
        var id: Int
        var user: Login?
        var body: String?
        var path: String?
        var line: Int?
        var original_line: Int?
        var html_url: String?
        var created_at: String?
    }

    /// Reads `gh pr view --json reviews,comments` output.
    static func parseFeedback(_ data: Data) throws -> [PullRequestFeedback] {
        let fields = try JSONDecoder().decode(FeedbackFields.self, from: data)
        var out: [PullRequestFeedback] = []
        for (index, review) in (fields.reviews ?? []).enumerated() {
            // Pending reviews aren't submitted, so nobody else can see them yet.
            guard (review.state ?? "").uppercased() != "PENDING" else { continue }
            out.append(PullRequestFeedback(
                id: "review:\(review.id ?? "\(index)-\(review.submittedAt ?? "")")", kind: .review,
                author: review.author?.login ?? "someone", state: review.state?.uppercased(),
                body: review.body ?? "", at: date(review.submittedAt)))
        }
        for (index, comment) in (fields.comments ?? []).enumerated() {
            out.append(PullRequestFeedback(
                id: "comment:\(comment.id ?? comment.url ?? "\(index)-\(comment.createdAt ?? "")")", kind: .comment,
                author: comment.author?.login ?? "someone", body: comment.body ?? "",
                url: comment.url, at: date(comment.createdAt)))
        }
        return out
    }

    /// Reads `gh api repos/…/pulls/N/comments` output.
    static func parseLineComments(_ data: Data) throws -> [PullRequestFeedback] {
        try JSONDecoder().decode([LineComment].self, from: data).map { comment in
            PullRequestFeedback(
                id: "line:\(comment.id)", kind: .line, author: comment.user?.login ?? "someone",
                body: comment.body ?? "", path: comment.path, line: comment.line ?? comment.original_line,
                url: comment.html_url, at: date(comment.created_at))
        }
    }

    /// `https://github.com/acme/shop/pull/7` → (`github.com`, `repos/acme/shop/pulls/7/<rest>`).
    static func apiPath(_ url: String, _ rest: String) -> (host: String, path: String)? {
        guard let parsed = URL(string: url), let host = parsed.host else { return nil }
        let parts = parsed.path.split(separator: "/").map(String.init)
        guard parts.count >= 4, parts[2] == "pull", Int(parts[3]) != nil else { return nil }
        return (host, "repos/\(parts[0])/\(parts[1])/pulls/\(parts[3])/\(rest)")
    }

    static func date(_ string: String?) -> Date? {
        guard let string else { return nil }
        return ISO8601DateFormatter().date(from: string)
    }

    /// Check runs report status and conclusion; commit statuses report state.
    static func checks(_ rollup: [Fields.Check]) -> PullRequest.Checks {
        guard !rollup.isEmpty else { return .none }
        let failed = failedResults
        var pending = false
        for check in rollup {
            let result = (check.conclusion ?? check.state ?? "").uppercased()
            if failed.contains(result) { return .failing }
            if let status = check.status, status.uppercased() != "COMPLETED" { pending = true }
            if ["PENDING", "EXPECTED"].contains(result) { pending = true }
        }
        return pending ? .pending : .passing
    }

    // MARK: Processes

    static func gh() throws -> String {
        guard let path = ProcessStream.locate("gh") else {
            throw ToolInputError("OpenConvoy isn't connected to GitHub. Sign in with GitHub under Settings ▸ Connections, or install the GitHub CLI (brew install gh) and run gh auth login.")
        }
        return path
    }

    /// An app started from Finder has a short PATH; gh needs git, and git
    /// needs gh as its credential helper.
    static var environment: [String: String] {
        var environment = ProcessInfo.processInfo.environment
        let extra = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]
        let path = (environment["PATH"] ?? "").split(separator: ":").map(String.init)
        environment["PATH"] = (path + extra.filter { !path.contains($0) }).joined(separator: ":")
        environment["GIT_TERMINAL_PROMPT"] = "0"
        environment["GH_PROMPT_DISABLED"] = "1"
        environment["GH_NO_UPDATE_NOTIFIER"] = "1"
        environment["NO_COLOR"] = "1"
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
            if name == "gh" && detail.contains("auth login") {
                throw ToolInputError("The GitHub CLI isn't signed in. Run gh auth login in Terminal, then try again.")
            }
            throw ToolInputError("\(name) \(arguments.prefix(2).joined(separator: " ")) failed: \(detail)")
        }
        return result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
