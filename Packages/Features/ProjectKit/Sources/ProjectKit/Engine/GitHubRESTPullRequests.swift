import Foundation
import ProcessKit

/// Pull requests through GitHub's REST API and plain `git`, with the token
/// from Sign in with GitHub: what `GitHubPullRequests` uses on a Mac without
/// `gh`. The same rules hold: never a force-push, never a push to the base
/// branch, and a merge only when the person asks.
struct GitHubRESTPullRequests: PullRequestService {
    var api: GitHubAPI

    func open(folder: String, title: String, body: String, base: String?, draft: Bool) async throws -> PullRequest {
        let repository = try await Self.repository(of: folder)
        let branch = try await git(["rev-parse", "--abbrev-ref", "HEAD"], in: folder)
        guard branch != "HEAD" else { throw ToolInputError("The checkout is not on a branch.") }

        let target: String
        if let base, !base.isEmpty {
            target = base
        } else {
            let data = try await api.get("repos/\(repository)")
            target = JSONValue.parse(data)?["default_branch"]?.string ?? "main"
        }
        guard branch != target, !["main", "master"].contains(branch) else {
            throw ToolInputError("\(branch) is the base branch. Commit on a branch of your own, then open the pull request from it.")
        }
        let dirty = try await git(["status", "--porcelain"], in: folder)
        if !dirty.isEmpty {
            throw ToolInputError("There are uncommitted changes. Commit them (or discard them) first:\n\(dirty)")
        }
        let ahead = (try? await git(["rev-list", "--count", "origin/\(target)..HEAD"], in: folder)) ?? ""
        if ahead == "0" {
            throw ToolInputError("\(branch) has no commits that aren't on \(target) yet, so there is nothing to review.")
        }

        // A plain push: it fails rather than overwrite anything on GitHub.
        _ = try await git(["push", "-u", "origin", "\(branch):\(branch)"], in: folder, timeout: 180)

        let owner = repository.split(separator: "/").first.map(String.init) ?? ""
        let open = try await api.get("repos/\(repository)/pulls?state=open&head=\(owner):\(branch)")
        if let number = JSONValue.parse(open)?.array?.first?["number"]?.int {
            return try await read(repository: repository, number: number, folder: folder)
        }
        let created = try await api.request("POST", "repos/\(repository)/pulls", body: [
            "title": .string(title), "body": .string(body), "head": .string(branch), "base": .string(target),
            "draft": .bool(draft),
        ])
        guard let number = JSONValue.parse(created)?["number"]?.int else {
            throw ToolInputError("GitHub didn't say which pull request it opened.")
        }
        return try await read(repository: repository, number: number, folder: folder)
    }

    func status(of pullRequest: PullRequest) async throws -> PullRequest {
        let (repository, number) = try Self.reference(pullRequest.url)
        return try await read(repository: repository, number: number, folder: pullRequest.folder)
    }

    func merge(_ pullRequest: PullRequest, method: MergeMethod) async throws -> PullRequest {
        let (repository, number) = try Self.reference(pullRequest.url)
        // The branch stays: the thread's worktree still has it checked out.
        try await api.request("PUT", "repos/\(repository)/pulls/\(number)/merge",
                              body: ["merge_method": .string(method.rawValue)])
        return try await read(repository: repository, number: number, folder: pullRequest.folder)
    }

    func feedback(on pullRequest: PullRequest) async throws -> [PullRequestFeedback] {
        let (repository, number) = try Self.reference(pullRequest.url)
        var out: [PullRequestFeedback] = []
        for data in try await api.pages("repos/\(repository)/pulls/\(number)/reviews") {
            out += Self.parseReviews(data)
        }
        for data in try await api.pages("repos/\(repository)/issues/\(number)/comments") {
            out += Self.parseComments(data)
        }
        for data in try await api.pages("repos/\(repository)/pulls/\(number)/comments") {
            out += (try? GitHubPullRequests.parseLineComments(data)) ?? []
        }
        return out.sorted { ($0.at ?? .distantPast) < ($1.at ?? .distantPast) }
    }

    // MARK: Reading

    private func read(repository: String, number: Int, folder: String) async throws -> PullRequest {
        let data = try await api.get("repos/\(repository)/pulls/\(number)")
        let sha = JSONValue.parse(data)?["head"]?["sha"]?.string ?? ""
        var checks: [GitHubPullRequests.Fields.Check] = []
        if !sha.isEmpty {
            if let runs = try? await api.get("repos/\(repository)/commits/\(sha)/check-runs?per_page=100") {
                checks += Self.parseCheckRuns(runs)
            }
            if let statuses = try? await api.get("repos/\(repository)/commits/\(sha)/status") {
                checks += Self.parseStatuses(statuses)
            }
        }
        return try Self.parse(data, checks: checks, folder: folder)
    }

    /// Reads `GET repos/{owner}/{repo}/pulls/{number}`.
    static func parse(_ data: Data, checks: [GitHubPullRequests.Fields.Check], folder: String, now: Date = Date()) throws -> PullRequest {
        guard let json = JSONValue.parse(data), let number = json["number"]?.int, let url = json["html_url"]?.string else {
            throw ToolInputError("Could not read the pull request from GitHub: \(String(decoding: data.prefix(300), as: UTF8.self))")
        }
        let state: PullRequest.State
        if json["merged"]?.bool == true || json["merged_at"]?.string != nil {
            state = .merged
        } else if json["state"]?.string == "closed" {
            state = .closed
        } else {
            state = json["draft"]?.bool == true ? .draft : .open
        }
        return PullRequest(
            url: url,
            number: number,
            title: json["title"]?.string ?? "",
            branch: json["head"]?["ref"]?.string ?? "",
            base: json["base"]?["ref"]?.string ?? "",
            state: state,
            checks: GitHubPullRequests.checks(checks),
            folder: folder,
            updatedAt: now,
            additions: json["additions"]?.int ?? 0,
            deletions: json["deletions"]?.int ?? 0,
            headSHA: json["head"]?["sha"]?.string ?? "",
            failedChecks: GitHubPullRequests.failedChecks(checks)
        )
    }

    /// Check runs, as `gh`'s status rollup names them.
    static func parseCheckRuns(_ data: Data) -> [GitHubPullRequests.Fields.Check] {
        (JSONValue.parse(data)?["check_runs"]?.array ?? []).map { run in
            GitHubPullRequests.Fields.Check(status: run["status"]?.string, conclusion: run["conclusion"]?.string,
                                            name: run["name"]?.string, detailsUrl: run["details_url"]?.string)
        }
    }

    /// Commit statuses, as `gh`'s status rollup names them.
    static func parseStatuses(_ data: Data) -> [GitHubPullRequests.Fields.Check] {
        (JSONValue.parse(data)?["statuses"]?.array ?? []).map { status in
            GitHubPullRequests.Fields.Check(state: status["state"]?.string, context: status["context"]?.string,
                                            targetUrl: status["target_url"]?.string)
        }
    }

    static func parseReviews(_ data: Data) -> [PullRequestFeedback] {
        (JSONValue.parse(data)?.array ?? []).compactMap { review in
            let state = review["state"]?.string?.uppercased()
            // Pending reviews aren't submitted, so nobody else can see them yet.
            guard state != "PENDING", let id = review["id"]?.int else { return nil }
            return PullRequestFeedback(
                id: "review:\(id)", kind: .review, author: review["user"]?["login"]?.string ?? "someone",
                state: state, body: review["body"]?.string ?? "", url: review["html_url"]?.string,
                at: GitHubPullRequests.date(review["submitted_at"]?.string))
        }
    }

    static func parseComments(_ data: Data) -> [PullRequestFeedback] {
        (JSONValue.parse(data)?.array ?? []).compactMap { comment in
            guard let id = comment["id"]?.int else { return nil }
            return PullRequestFeedback(
                id: "comment:\(id)", kind: .comment, author: comment["user"]?["login"]?.string ?? "someone",
                body: comment["body"]?.string ?? "", url: comment["html_url"]?.string,
                at: GitHubPullRequests.date(comment["created_at"]?.string))
        }
    }

    /// `https://github.com/acme/shop/pull/7` → (`acme/shop`, 7).
    static func reference(_ url: String) throws -> (String, Int) {
        guard let parsed = URL(string: url), parsed.host == "github.com" else {
            throw ToolInputError("Sign in with GitHub reaches github.com only. Install the GitHub CLI for \(url).")
        }
        let parts = parsed.path.split(separator: "/").map(String.init)
        guard parts.count >= 4, parts[2] == "pull", let number = Int(parts[3]) else {
            throw ToolInputError("\(url) isn't a pull request link.")
        }
        return ("\(parts[0])/\(parts[1])", number)
    }

    /// `owner/name` of the checkout's `origin`, which must be on github.com.
    static func repository(of folder: String) async throws -> String {
        let result = await Shell.runAsync(Shell.gitPath, ["remote", "get-url", "origin"], cwd: folder, timeout: 15)
        let remote = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        guard GitHost.hostname(ofRemote: remote) == "github.com", let name = GitHubRepositories.fullName(from: remote) else {
            throw ToolInputError("Sign in with GitHub reaches github.com only, and this checkout's origin is \(remote.isEmpty ? "not set" : remote).")
        }
        return name
    }

    private func git(_ arguments: [String], in folder: String, timeout: TimeInterval = 30) async throws -> String {
        let result = await GitHubAccess.git(arguments, cwd: folder, timeout: timeout)
        guard result.ok else {
            if result.timedOut { throw ToolInputError("git \(arguments.first ?? "") timed out.") }
            let detail = (result.stderr.isEmpty ? result.stdout : result.stderr).trimmingCharacters(in: .whitespacesAndNewlines)
            throw ToolInputError("git \(arguments.prefix(2).joined(separator: " ")) failed: \(detail)")
        }
        return result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
