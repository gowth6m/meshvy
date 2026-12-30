import Foundation

/// A lab whose models OpenConvoy can run, as Settings ▸ Accounts shows it: a
/// subscription through the lab's own CLI, an API key, or both.
///
/// OpenConvoy never takes a subscription sign-in itself. Each lab's terms
/// (checked 2026-12-22) allow its own CLI, signed in through the lab's own
/// page and run unmodified, but not another app holding the tokens:
///
/// - Anthropic: "Anthropic does not permit third-party developers to offer
///   Claude.ai login into their own applications"; signing in to the
///   unmodified Claude Code binary is allowed (code.claude.com legal and
///   compliance).
/// - Google: Antigravity's terms (2026-12-02) allow running the unmodified
///   CLI headless or as a subagent, and ban using its OAuth tokens outside it.
/// - OpenAI: Codex signs in with ChatGPT itself. "Sign in with ChatGPT" for
///   other apps is a preview for open-source apps that each app registers for.
/// - xAI: Grok Build signs in with SuperGrok or X Premium+; xAI offers Grok
///   sign-in to a handful of partner apps only.
public enum AccountVendor: String, CaseIterable, Identifiable, Sendable {
    case claude, openai, gemini, grok

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .claude: return "Claude"
        case .openai: return "OpenAI"
        case .gemini: return "Gemini"
        case .grok: return "Grok"
        }
    }

    public var runtime: Runtime {
        switch self {
        case .claude: return .claudeCode
        case .openai: return .codex
        case .gemini: return .antigravity
        case .grok: return .grokBuild
        }
    }

    public var provider: Provider {
        switch self {
        case .claude: return .anthropic
        case .openai: return .openai
        case .gemini: return .google
        case .grok: return .xai
        }
    }

    /// The CLI's command name.
    public var command: String {
        switch self {
        case .claude: return "claude"
        case .openai: return "codex"
        case .gemini: return "agy"
        case .grok: return "grok"
        }
    }

    /// What the sign-in button says.
    public var signInLabel: String {
        switch self {
        case .claude: return "Sign in with Claude"
        case .openai: return "Sign in with ChatGPT"
        case .gemini: return "Sign in with Google"
        case .grok: return "Sign in with Grok"
        }
    }

    /// The plans the subscription sign-in covers.
    public var plans: String {
        switch self {
        case .claude: return "Pro, Max, Team or Enterprise"
        case .openai: return "ChatGPT Plus, Pro, Business or Enterprise"
        case .gemini: return "a Google account, or Google AI Pro or Ultra"
        case .grok: return "SuperGrok or X Premium+"
        }
    }

    /// Arguments that sign in, run in a Terminal window because each CLI's
    /// sign-in is interactive. Antigravity has no sign-in command: it asks on
    /// first launch.
    public var signInArguments: [String] {
        switch self {
        case .claude: return ["auth", "login"]
        case .openai: return ["login"]
        case .gemini: return []
        case .grok: return ["login"]
        }
    }

    /// Arguments that sign out, or nil when the CLI only signs out from
    /// inside (Antigravity's `/logout`).
    public var signOutArguments: [String]? {
        switch self {
        case .claude: return ["auth", "logout"]
        case .openai: return ["logout"]
        case .gemini: return nil
        case .grok: return ["logout"]
        }
    }

    /// Arguments that report the sign-in without changing it, or nil when the
    /// CLI has no such command.
    public var statusArguments: [String]? {
        switch self {
        case .claude: return ["auth", "status"]
        case .openai: return ["login", "status"]
        case .gemini, .grok: return nil
        }
    }

    /// Where to install the CLI.
    public var installURL: URL {
        switch self {
        case .claude: return URL(string: "https://code.claude.com/docs/en/setup")!
        case .openai: return URL(string: "https://developers.openai.com/codex/cli")!
        case .gemini: return URL(string: "https://antigravity.google/docs/cli/install")!
        case .grok: return URL(string: "https://docs.x.ai/build/overview")!
        }
    }

    /// Where to create an API key.
    public var keyURL: URL {
        switch self {
        case .claude: return URL(string: "https://platform.claude.com/settings/keys")!
        case .openai: return URL(string: "https://platform.openai.com/api-keys")!
        case .gemini: return URL(string: "https://aistudio.google.com/apikey")!
        case .grok: return URL(string: "https://console.x.ai")!
        }
    }

    /// One line on what the lab allows, shown under its card.
    public var policyNote: String {
        switch self {
        case .claude:
            return "Anthropic doesn't let other apps offer Claude sign-in, so OpenConvoy runs your own Claude Code, signed in on Anthropic's page."
        case .openai:
            return "OpenConvoy runs your own Codex, signed in with ChatGPT on OpenAI's page."
        case .gemini:
            return "Google allows its own Antigravity CLI, signed in on Google's page. OpenConvoy runs it and never reads its sign-in."
        case .grok:
            return "xAI offers Grok sign-in to a few partner apps only, so OpenConvoy runs your own Grok Build, signed in on xAI's page."
        }
    }
}

/// Where a subscription sign-in stands.
public enum SignInState: Hashable, Sendable {
    /// Not checked yet.
    case checking
    case notInstalled
    case signedOut
    /// Signed in; the detail says how, when the CLI says, such as
    /// "Claude Max · you@example.com".
    case signedIn(String?)
    /// Installed, but the CLI has no command that reports its sign-in.
    case unknown

    public var isSignedIn: Bool {
        if case .signedIn = self { return true }
        return false
    }
}

public enum AccountStatus {
    /// Reads `claude auth status`, which prints JSON such as
    /// `{"loggedIn":true,"authMethod":"claude.ai","email":"…","subscriptionType":"max"}`
    /// and exits 1 when signed out.
    public static func parseClaude(output: String, status: Int32) -> SignInState {
        guard let json = JSONValue.parse(output.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return status == 0 ? .signedIn(nil) : .signedOut
        }
        guard json["loggedIn"]?.bool ?? (status == 0) else { return .signedOut }
        var parts: [String] = []
        if let plan = json["subscriptionType"]?.string, !plan.isEmpty {
            parts.append("Claude \(plan.prefix(1).uppercased())\(plan.dropFirst())")
        } else if let method = json["authMethod"]?.string, !method.isEmpty {
            parts.append(method == "claude.ai" ? "Claude account" : method)
        }
        if let email = json["email"]?.string, !email.isEmpty { parts.append(email) }
        return .signedIn(parts.isEmpty ? nil : parts.joined(separator: " · "))
    }

    /// Reads `codex login status`, which says "Logged in using ChatGPT" or
    /// "Logged in using an API key - sk-…", and exits non-zero when signed out.
    public static func parseCodex(output: String, status: Int32) -> SignInState {
        let text = output.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = text.lowercased()
        guard status == 0, lower.contains("logged in"), !lower.contains("not logged in") else { return .signedOut }
        if lower.contains("chatgpt") { return .signedIn("ChatGPT account") }
        if lower.contains("api key") { return .signedIn("API key") }
        return .signedIn(nil)
    }

    /// Asks the CLI at `executable` where its sign-in stands.
    public static func check(_ vendor: AccountVendor, executable: String?) async -> SignInState {
        guard let executable else { return .notInstalled }
        guard let arguments = vendor.statusArguments else { return .unknown }
        let lines = LinesBox()
        guard let exit = try? await ProcessStream.run(executable, arguments, cwd: nil, onLine: { lines.append($0) }) else {
            return .unknown
        }
        let output = lines.text + "\n" + exit.stderr
        switch vendor {
        case .claude: return parseClaude(output: lines.text, status: exit.status)
        case .openai: return parseCodex(output: output, status: exit.status)
        case .gemini, .grok: return .unknown
        }
    }
}

private final class LinesBox: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []

    func append(_ line: String) {
        lock.lock()
        lines.append(line)
        lock.unlock()
    }

    var text: String {
        lock.lock()
        defer { lock.unlock() }
        return lines.joined(separator: "\n")
    }
}
