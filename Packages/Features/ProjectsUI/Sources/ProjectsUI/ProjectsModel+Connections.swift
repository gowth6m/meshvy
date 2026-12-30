import Foundation
import ProjectKit

/// Settings ▸ Connections: the git hosts threads push to and the issue
/// trackers threads start from.
extension ProjectsModel {
    /// Asks `gh` and `glab` whether they are installed and signed in.
    public func refreshGitHosts() {
        guard !isDemo else { return }
        for host in GitHost.allCases {
            if gitHosts[host] == nil { gitHosts[host] = .checking }
            Task {
                let state = await GitHostStatus.check(host)
                self.gitHosts[host] = state
            }
        }
    }

    /// Opens `gh auth login` or `glab auth login` in Terminal. OpenConvoy checks
    /// again when it is back in front.
    public func signIn(_ host: GitHost) {
        guard let path = GitHostStatus.locate(host) else { return }
        do {
            try TerminalLauncher.run(path, GitHostStatus.signInArguments(host), title: "Sign in to \(host.displayName)")
        } catch {
            lastError = "Could not open Terminal to sign in: \(error)"
        }
    }

    public func setLinearKey(_ key: String?) {
        credentials.setLinearKey(key)
        trackersChanged += 1
    }

    public func setJira(site: String?, email: String?, token: String?) {
        credentials.setJira(site: site, email: email, token: token)
        trackersChanged += 1
    }

    /// Reads the person's open issues once, to prove a token works.
    public func testTracker(_ source: IssueSource) async -> String {
        do {
            let issues = try await IssueTrackers(credentials: credentials).list(source, query: nil, limit: 5)
            return issues.isEmpty ? "Connected. No open issues are assigned to you."
                : "Connected. \(issues.count == 5 ? "5 or more" : String(issues.count)) open issue\(issues.count == 1 ? "" : "s") assigned to you."
        } catch {
            return (error as? LocalizedError)?.errorDescription ?? String(describing: error)
        }
    }
}
