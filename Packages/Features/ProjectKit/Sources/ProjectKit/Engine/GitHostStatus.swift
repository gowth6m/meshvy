import Foundation
import ProcessKit

/// Where `gh` or `glab` stands: installed, and signed in to which accounts.
/// OpenConvoy never holds a git host's token; the CLI keeps it.
public enum GitHostStatus {
    public static func locate(_ host: GitHost) -> String? {
        ProcessStream.locate(host.command)
    }

    /// Arguments that sign in, run in Terminal because they are interactive.
    public static func signInArguments(_ host: GitHost) -> [String] { ["auth", "login"] }

    /// Asks the CLI where its sign-in stands.
    public static func check(_ host: GitHost) async -> SignInState {
        guard let executable = locate(host) else { return .notInstalled }
        let environment = host == .gitlab ? GitLabMergeRequests.environment : GitHubPullRequests.environment
        let result = await Shell.runAsync(executable, ["auth", "status"], cwd: nil, timeout: 20, environment: environment)
        return parse(result.stdout + "\n" + result.stderr, ok: result.ok)
    }

    /// Reads `gh auth status` ("✓ Logged in to github.com account ada
    /// (keyring)") or `glab auth status` ("✓ Logged in to gitlab.com as ada
    /// (/Users/…/config.yml)"). glab exits non-zero when any one of several
    /// hosts fails, so a line that says logged in counts.
    public static func parse(_ output: String, ok: Bool) -> SignInState {
        var accounts: [String] = []
        for line in output.components(separatedBy: .newlines) {
            guard let range = line.range(of: "Logged in to ") else { continue }
            let words = line[range.upperBound...].split(separator: " ").map(String.init)
            guard let host = words.first else { continue }
            if words.count >= 3, ["account", "as"].contains(words[1]) {
                accounts.append("\(words[2]) on \(host)")
            } else {
                accounts.append(host)
            }
        }
        if !accounts.isEmpty { return .signedIn(accounts.joined(separator: ", ")) }
        return ok ? .signedIn(nil) : .signedOut
    }
}
