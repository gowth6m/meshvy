import Foundation
import MeshvyCore

/// A pull request a thread opened for its branch, as Meshvy last saw it.
public struct PullRequest: Codable, Hashable, Sendable, Identifiable {
    public enum State: String, Codable, Hashable, Sendable {
        case open, draft, merged, closed

        public var title: String {
            switch self {
            case .open: return "Open"
            case .draft: return "Draft"
            case .merged: return "Merged"
            case .closed: return "Closed"
            }
        }
    }

    /// The combined result of the pull request's CI checks.
    public enum Checks: String, Codable, Hashable, Sendable {
        case none, pending, passing, failing

        public var title: String {
            switch self {
            case .none: return "No checks"
            case .pending: return "Checks running"
            case .passing: return "Checks passed"
            case .failing: return "Checks failed"
            }
        }
    }

    public var url: String
    public var number: Int
    public var title: String
    /// The branch it merges from, the thread's own.
    public var branch: String
    /// The branch it merges into.
    public var base: String
    public var state: State
    public var checks: Checks
    /// The checkout it was opened from, so the status can be read again.
    public var folder: String
    public var updatedAt: Date
    /// Lines added and removed, as GitHub counts them.
    public var additions: Int
    public var deletions: Int

    public var id: String { url }
    public var isOpen: Bool { state == .open || state == .draft }

    public init(
        url: String,
        number: Int,
        title: String,
        branch: String,
        base: String,
        state: State,
        checks: Checks = .none,
        folder: String,
        updatedAt: Date = Date(),
        additions: Int = 0,
        deletions: Int = 0
    ) {
        self.url = url
        self.number = number
        self.title = title
        self.branch = branch
        self.base = base
        self.state = state
        self.checks = checks
        self.folder = folder
        self.updatedAt = updatedAt
        self.additions = additions
        self.deletions = deletions
    }

    private enum CodingKeys: String, CodingKey {
        case url, number, title, branch, base, state, checks, folder, updatedAt, additions, deletions
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        url = try c.decode(String.self, forKey: .url)
        number = try c.decode(Int.self, forKey: .number)
        title = c.value(.title, or: "")
        branch = c.value(.branch, or: "")
        base = c.value(.base, or: "")
        state = c.value(.state, or: .open)
        checks = c.value(.checks, or: .none)
        folder = c.value(.folder, or: "")
        updatedAt = c.value(.updatedAt, or: Date(timeIntervalSince1970: 0))
        additions = c.value(.additions, or: 0)
        deletions = c.value(.deletions, or: 0)
    }

    /// `#12 Fix login bug: Open, Checks passed (meshvy/fix-login-k3j9 → main) https://…`
    public var summary: String {
        var parts = ["#\(number) \(title): \(state.title)"]
        if isOpen { parts[0] += ", \(checks.title)" }
        parts.append("(\(branch) → \(base))")
        parts.append(url)
        return parts.joined(separator: " ")
    }
}

/// How a pull request is merged.
public enum MergeMethod: String, Codable, Hashable, Sendable, CaseIterable {
    case squash, merge, rebase
}

/// Pushes a branch and opens, reads and merges its pull request. The app uses
/// the GitHub CLI with the person's own sign-in; tests use a fake.
public protocol PullRequestService: Sendable {
    /// Pushes the branch checked out in `folder` and opens a pull request for
    /// it, or returns the one already open for that branch after the push.
    func open(folder: String, title: String, body: String, base: String?, draft: Bool) async throws -> PullRequest
    /// Reads the pull request's state and checks again.
    func status(of pullRequest: PullRequest) async throws -> PullRequest
    func merge(_ pullRequest: PullRequest, method: MergeMethod) async throws -> PullRequest
}
