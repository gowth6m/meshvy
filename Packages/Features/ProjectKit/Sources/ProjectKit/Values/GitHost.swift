import Foundation

/// Where a repository is hosted, which decides the CLI OpenConvoy pushes and
/// opens pull requests with: `gh` for GitHub, `glab` for GitLab.
public enum GitHost: String, Codable, Hashable, Sendable, CaseIterable {
    case github, gitlab

    public var displayName: String {
        switch self {
        case .github: return "GitHub"
        case .gitlab: return "GitLab"
        }
    }

    /// What the host calls a pull request.
    public var requestNoun: String {
        switch self {
        case .github: return "pull request"
        case .gitlab: return "merge request"
        }
    }

    /// "Pull request" or "Merge request", to start a sentence.
    public var requestTitle: String { requestNoun.capitalizedFirst }

    /// `#12` on GitHub, `!12` on GitLab.
    public func reference(_ number: Int) -> String {
        switch self {
        case .github: return "#\(number)"
        case .gitlab: return "!\(number)"
        }
    }

    /// The CLI's command name.
    public var command: String {
        switch self {
        case .github: return "gh"
        case .gitlab: return "glab"
        }
    }

    public var installURL: URL {
        switch self {
        case .github: return URL(string: "https://cli.github.com")!
        case .gitlab: return URL(string: "https://gitlab.com/gitlab-org/cli#installation")!
        }
    }

    /// The host of a git remote, from any of the forms git accepts:
    /// `git@gitlab.com:group/repo.git`, `https://gitlab.example.com/group/repo`,
    /// `ssh://git@host:2222/group/repo.git`.
    public static func hostname(ofRemote remote: String) -> String? {
        let text = remote.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if text.contains("://") {
            return URLComponents(string: text)?.host?.lowercased()
        }
        // scp-like: [user@]host:path
        guard let colon = text.firstIndex(of: ":") else { return nil }
        let authority = text[..<colon]
        let host = authority.split(separator: "@").last.map(String.init) ?? String(authority)
        return host.isEmpty ? nil : host.lowercased()
    }

    /// The host a remote's name gives away, or nil when it could be either
    /// (a self-hosted server with a neutral name).
    public static func guess(remote: String) -> GitHost? {
        guard let host = hostname(ofRemote: remote) else { return nil }
        if host == "github.com" || host.hasSuffix(".github.com") || host.contains("github") { return .github }
        if host == "gitlab.com" || host.contains("gitlab") { return .gitlab }
        return nil
    }

    /// The host of a pull or merge request page.
    public static func of(requestURL url: String) -> GitHost {
        url.contains("/-/merge_requests/") ? .gitlab : .github
    }
}

extension PullRequest {
    /// Where it lives, read from its address.
    public var host: GitHost { GitHost.of(requestURL: url) }

    /// `#12` or `!12`.
    public var reference: String { host.reference(number) }
}

extension String {
    /// "merge request" → "Merge request".
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
