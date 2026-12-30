import Foundation
import OpenConvoyCore

/// A pull request a thread opened for its branch, as OpenConvoy last saw it.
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
    /// The commit at the head of the branch, so a failure is reported once
    /// per push.
    public var headSHA: String
    /// The checks that failed, by name, with a link to each run when GitHub
    /// gives one.
    public var failedChecks: [FailedCheck]
    /// What PR Watch has already told the thread about. Nil until OpenConvoy
    /// first watches it, so a pull request from before PR Watch starts from
    /// what is on GitHub now instead of waking its thread for old comments.
    public var watch: WatchMark?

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
        deletions: Int = 0,
        headSHA: String = "",
        failedChecks: [FailedCheck] = [],
        watch: WatchMark? = nil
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
        self.headSHA = headSHA
        self.failedChecks = failedChecks
        self.watch = watch
    }

    private enum CodingKeys: String, CodingKey {
        case url, number, title, branch, base, state, checks, folder, updatedAt, additions, deletions
        case headSHA, failedChecks, watch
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
        headSHA = c.value(.headSHA, or: "")
        failedChecks = c.value(.failedChecks, or: [])
        watch = c.optional(WatchMark.self, .watch)
    }

    /// A check that failed.
    public struct FailedCheck: Codable, Hashable, Sendable {
        public var name: String
        public var url: String?

        public init(name: String, url: String? = nil) {
            self.name = name
            self.url = url
        }
    }

    /// PR Watch's bookmark: the comments and reviews it has passed on, and
    /// the head commit whose failure it reported.
    public struct WatchMark: Codable, Hashable, Sendable {
        public var seen: [String]
        public var reportedFailure: String?

        public init(seen: [String] = [], reportedFailure: String? = nil) {
            self.seen = seen
            self.reportedFailure = reportedFailure
        }
    }

    /// `#12 Fix login bug: Open, Checks passed (openconvoy/fix-login-k3j9 → main) https://…`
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
    /// Reviews and comments on the pull request, oldest first.
    func feedback(on pullRequest: PullRequest) async throws -> [PullRequestFeedback]
}

extension PullRequestService {
    /// A service that can't read comments reports none, so PR Watch still
    /// wakes threads on failed checks.
    public func feedback(on pullRequest: PullRequest) async throws -> [PullRequestFeedback] { [] }
}

/// A review, a review comment on a line, or a comment on the conversation.
public struct PullRequestFeedback: Hashable, Sendable {
    public enum Kind: String, Hashable, Sendable {
        /// A submitted review: approved, changes requested, or commented.
        case review
        /// A comment on a line of the diff.
        case line
        /// A comment on the pull request's conversation.
        case comment
    }

    /// Unique across kinds, such as `review:123`.
    public var id: String
    public var kind: Kind
    public var author: String
    /// For reviews: APPROVED, CHANGES_REQUESTED, COMMENTED or DISMISSED.
    public var state: String?
    public var body: String
    /// For line comments: the file and line.
    public var path: String?
    public var line: Int?
    public var url: String?
    public var at: Date?

    public init(id: String, kind: Kind, author: String, state: String? = nil, body: String,
                path: String? = nil, line: Int? = nil, url: String? = nil, at: Date? = nil) {
        self.id = id
        self.kind = kind
        self.author = author
        self.state = state
        self.body = body
        self.path = path
        self.line = line
        self.url = url
        self.at = at
    }

    /// Bots that post on every push (deploy previews, coverage) would wake
    /// a thread for nothing. A bot's review still counts.
    public var isBotChatter: Bool {
        kind == .comment && (author.hasSuffix("[bot]") || author.hasSuffix("-bot"))
    }
}

