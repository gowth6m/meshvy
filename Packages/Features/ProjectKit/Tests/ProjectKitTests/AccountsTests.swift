import Foundation
import Testing

@testable import ProjectKit

@Suite("Accounts")
struct AccountsTests {
    @Test("Claude Code's auth status: the plan and email when signed in")
    func claude() {
        let signedIn = AccountStatus.parseClaude(
            output: #"{"loggedIn":true,"authMethod":"claude.ai","email":"me@example.com","subscriptionType":"max"}"#, status: 0)
        #expect(signedIn == .signedIn("Claude Max · me@example.com"))
        #expect(AccountStatus.parseClaude(output: #"{"loggedIn":false}"#, status: 1) == .signedOut)
        #expect(AccountStatus.parseClaude(output: "", status: 1) == .signedOut)
        #expect(AccountStatus.parseClaude(output: "Logged in", status: 0) == .signedIn(nil))
    }

    @Test("Codex's login status: ChatGPT, an API key, or signed out")
    func codex() {
        #expect(AccountStatus.parseCodex(output: "Logged in using ChatGPT", status: 0) == .signedIn("ChatGPT account"))
        #expect(AccountStatus.parseCodex(output: "Logged in using an API key - sk-proj-***", status: 0) == .signedIn("API key"))
        #expect(AccountStatus.parseCodex(output: "Not logged in", status: 1) == .signedOut)
    }

    @Test("each lab maps to its CLI runtime and API provider")
    func vendors() {
        #expect(AccountVendor.allCases.map(\.runtime) == [.claudeCode, .codex, .antigravity, .grokBuild])
        #expect(AccountVendor.allCases.map(\.provider) == [.anthropic, .openai, .google, .xai])
        for vendor in AccountVendor.allCases {
            #expect(Provider.native(to: vendor.runtime) == vendor.provider)
        }
    }

    @Test("a CLI that is not installed, or has no status command")
    func check() async {
        #expect(await AccountStatus.check(.claude, executable: nil) == .notInstalled)
        #expect(await AccountStatus.check(.grok, executable: "/bin/echo") == .unknown)
    }
}
