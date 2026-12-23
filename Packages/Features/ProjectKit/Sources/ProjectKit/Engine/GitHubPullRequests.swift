import Foundation
import ProcessKit

/// Pull requests through `git` and the GitHub CLI (`gh`), signed in as the
/// person. Meshvy never force-pushes, never pushes the base branch, and only
/// merges when the person asks, by the button or on a decision card.
public struct GitHubPullRequests: PullRequestService {
    public init() {}

    static let fields = "number,url,title,state,isDraft,headRefName,baseRefName,statusCheckRollup,additions,deletions"

    public func open(folder: String, title: String, body: String, base: String?, draft: Bool) async throws -> PullRequest {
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
        try await view(pullRequest.url, gh: try Self.gh(), folder: pullRequest.folder)
    }

    public func merge(_ pullRequest: PullRequest, method: MergeMethod) async throws -> PullRequest {
        let gh = try Self.gh()
        // No --delete-branch: the thread's worktree still has it checked out.
        _ = try await run(gh, ["pr", "merge", pullRequest.url, "--\(method.rawValue)"], in: pullRequest.folder, timeout: 120)
        return try await view(pullRequest.url, gh: gh, folder: pullRequest.folder)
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
        }

        var number: Int
        var url: String
        var title: String
        var state: String
        var isDraft: Bool?
        var headRefName: String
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
            deletions: fields.deletions ?? 0
        )
    }

    /// Check runs report status and conclusion; commit statuses report state.
    static func checks(_ rollup: [Fields.Check]) -> PullRequest.Checks {
        guard !rollup.isEmpty else { return .none }
        let failed: Set<String> = ["FAILURE", "ERROR", "TIMED_OUT", "CANCELLED", "ACTION_REQUIRED", "STARTUP_FAILURE"]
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
            throw ToolInputError("The GitHub CLI isn't installed. Install it (brew install gh) and sign in with gh auth login to open pull requests from Meshvy.")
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
