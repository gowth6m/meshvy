import Foundation

/// An issue tracker OpenConvoy can start threads from.
public enum IssueSource: String, Codable, Hashable, Sendable, CaseIterable, Identifiable {
    case linear, jira

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .linear: return "Linear"
        case .jira: return "Jira"
        }
    }

    /// Where the person makes the token OpenConvoy asks for.
    public var tokenURL: URL {
        switch self {
        case .linear: return URL(string: "https://linear.app/settings/account/security")!
        case .jira: return URL(string: "https://id.atlassian.com/manage-profile/security/api-tokens")!
        }
    }
}

/// One issue, as a thread's brief needs it.
public struct Issue: Codable, Hashable, Sendable, Identifiable {
    public var source: IssueSource
    /// `ENG-123`.
    public var key: String
    public var title: String
    public var url: String
    public var status: String?
    public var assignee: String?
    public var priority: String?
    public var labels: [String]
    /// The description as plain text or Markdown.
    public var description: String

    public var id: String { "\(source.rawValue):\(key)" }

    public init(source: IssueSource, key: String, title: String, url: String, status: String? = nil,
                assignee: String? = nil, priority: String? = nil, labels: [String] = [], description: String = "") {
        self.source = source
        self.key = key
        self.title = title
        self.url = url
        self.status = status
        self.assignee = assignee
        self.priority = priority
        self.labels = labels
        self.description = description
    }

    public var link: IssueLink { IssueLink(source: source, key: key, title: title, url: url) }

    /// `ENG-123 Fix login (In Progress, Ada) https://…`, for lists.
    public var line: String {
        let facts = [status, assignee, priority].compactMap { $0 }.filter { !$0.isEmpty }
        return "\(key) \(title)" + (facts.isEmpty ? "" : " (\(facts.joined(separator: ", ")))") + " \(url)"
    }

    /// The issue as Markdown: what a thread started from it reads first.
    public var brief: String {
        var out = "\(source.displayName) issue \(key): \(title)\n\(url)"
        let facts: [(String, String?)] = [("Status", status), ("Assignee", assignee), ("Priority", priority),
                                          ("Labels", labels.isEmpty ? nil : labels.joined(separator: ", "))]
        for (name, value) in facts {
            if let value, !value.isEmpty { out += "\n- \(name): \(value)" }
        }
        let text = description.trimmingCharacters(in: .whitespacesAndNewlines)
        out += "\n\n" + (text.isEmpty ? "(No description.)" : Self.clip(text, to: 8_000))
        return out
    }

    static func clip(_ text: String, to limit: Int) -> String {
        text.count <= limit ? text : String(text.prefix(limit)) + "\n…(cut; read the issue for the rest)"
    }
}

/// The issue a thread was started from, kept on the thread.
public struct IssueLink: Codable, Hashable, Sendable {
    public var source: IssueSource
    public var key: String
    public var title: String
    public var url: String

    public init(source: IssueSource, key: String, title: String, url: String) {
        self.source = source
        self.key = key
        self.title = title
        self.url = url
    }
}

/// What the person pasted: an issue page or a bare key such as `ENG-123`.
public struct IssueReference: Hashable, Sendable {
    /// nil for a bare key, which Linear and Jira write alike.
    public var source: IssueSource?
    public var key: String
    /// A Jira page's site, `https://acme.atlassian.net`.
    public var site: String?

    public init(source: IssueSource?, key: String, site: String? = nil) {
        self.source = source
        self.key = key
        self.site = site
    }

    static let keyPattern = #"^[A-Za-z][A-Za-z0-9_]*-[0-9]+$"#

    /// Reads a Linear or Jira link, or a bare key. Nil for anything else.
    ///
    /// - `https://linear.app/acme/issue/ENG-123/fix-login`
    /// - `https://acme.atlassian.net/browse/PROJ-42`, also with
    ///   `?selectedIssue=PROJ-42` on a board
    /// - `ENG-123`
    public static func parse(_ text: String) -> IssueReference? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "<>()"))
        guard !trimmed.isEmpty, !trimmed.contains(where: \.isWhitespace) else { return nil }

        if trimmed.range(of: keyPattern, options: .regularExpression) != nil {
            return IssueReference(source: nil, key: trimmed.uppercased())
        }
        guard let components = URLComponents(string: trimmed), let host = components.host?.lowercased(),
              ["http", "https"].contains(components.scheme?.lowercased() ?? "") else { return nil }
        let path = components.path.split(separator: "/").map(String.init)

        if host == "linear.app" || host.hasSuffix(".linear.app") {
            guard let index = path.firstIndex(of: "issue"), index + 1 < path.count, isKey(path[index + 1]) else { return nil }
            return IssueReference(source: .linear, key: path[index + 1].uppercased())
        }

        let site = "\(components.scheme?.lowercased() ?? "https")://\(host)" + (components.port.map { ":\($0)" } ?? "")
        if let index = path.firstIndex(of: "browse"), index + 1 < path.count, isKey(path[index + 1]) {
            return IssueReference(source: .jira, key: path[index + 1].uppercased(), site: site)
        }
        if let selected = components.queryItems?.first(where: { $0.name == "selectedIssue" })?.value, isKey(selected),
           host.hasSuffix("atlassian.net") || path.contains("jira") || path.contains("projects") {
            return IssueReference(source: .jira, key: selected.uppercased(), site: site)
        }
        return nil
    }

    static func isKey(_ text: String) -> Bool {
        text.range(of: keyPattern, options: .regularExpression) != nil
    }
}

// MARK: - Credentials

/// The person's tokens for each tracker.
public struct IssueCredentials: Hashable, Sendable {
    /// A Linear personal API key.
    public var linearKey: String?
    /// The Jira site, such as `https://acme.atlassian.net`.
    public var jiraSite: String?
    /// The Atlassian account's email, for Jira Cloud's API tokens. Empty for
    /// a Jira Data Center personal access token, sent as a bearer token.
    public var jiraEmail: String?
    public var jiraToken: String?

    public init(linearKey: String? = nil, jiraSite: String? = nil, jiraEmail: String? = nil, jiraToken: String? = nil) {
        self.linearKey = linearKey
        self.jiraSite = jiraSite
        self.jiraEmail = jiraEmail
        self.jiraToken = jiraToken
    }

    public func isConnected(_ source: IssueSource) -> Bool {
        switch source {
        case .linear: return !(linearKey ?? "").isEmpty
        case .jira: return !(jiraSite ?? "").isEmpty && !(jiraToken ?? "").isEmpty
        }
    }

    public var connected: [IssueSource] { IssueSource.allCases.filter(isConnected) }

    /// `acme.atlassian.net` → `https://acme.atlassian.net`, without a
    /// trailing slash.
    public static func normalizedSite(_ site: String) -> String {
        var text = site.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasSuffix("/") { text.removeLast() }
        if !text.isEmpty && !text.lowercased().hasPrefix("http") { text = "https://" + text }
        return text
    }
}

public protocol IssueCredentialSource: Sendable {
    func issueCredentials() -> IssueCredentials
}

/// `LINEAR_API_KEY`, and `JIRA_SITE` (or `JIRA_BASE_URL`), `JIRA_EMAIL`,
/// `JIRA_API_TOKEN`.
public struct EnvironmentIssueCredentials: IssueCredentialSource {
    public var environment: [String: String]

    public init(environment: [String: String] = ProcessInfo.processInfo.environment) {
        self.environment = environment
    }

    public func issueCredentials() -> IssueCredentials {
        func value(_ names: String...) -> String? { names.lazy.compactMap { environment[$0] }.first { !$0.isEmpty } }
        return IssueCredentials(
            linearKey: value("LINEAR_API_KEY"),
            jiraSite: value("JIRA_SITE", "JIRA_BASE_URL", "JIRA_URL"),
            jiraEmail: value("JIRA_EMAIL", "JIRA_USER"),
            jiraToken: value("JIRA_API_TOKEN", "JIRA_TOKEN")
        )
    }
}

// MARK: - The service

/// Reads issues from the trackers the person connected.
public protocol IssueService: Sendable {
    /// The trackers with a token.
    func connected() -> [IssueSource]
    /// One issue, by its page or key.
    func issue(_ reference: String) async throws -> Issue
    /// Open issues: the person's own, or those matching `query`.
    func list(_ source: IssueSource?, query: String?, limit: Int) async throws -> [Issue]
}

/// Linear and Jira, with the person's tokens.
public struct IssueTrackers: IssueService {
    public var credentials: IssueCredentialSource
    public var transport: HTTPTransport

    public init(credentials: IssueCredentialSource = EnvironmentIssueCredentials(), transport: HTTPTransport = URLSessionTransport()) {
        self.credentials = credentials
        self.transport = transport
    }

    public func connected() -> [IssueSource] { credentials.issueCredentials().connected }

    public func issue(_ text: String) async throws -> Issue {
        guard let reference = IssueReference.parse(text) else {
            throw ToolInputError("\(text) isn't a Linear or Jira issue. Give its link or its key, such as ENG-123.")
        }
        let creds = credentials.issueCredentials()
        let connected = creds.connected
        guard !connected.isEmpty else { throw Self.notConnected }

        if let source = reference.source {
            guard creds.isConnected(source) else {
                throw ToolInputError("\(source.displayName) isn't connected. The person can add it in Settings > Connections.")
            }
            if source == .jira, let site = reference.site, let mine = creds.jiraSite,
               site.lowercased() != IssueCredentials.normalizedSite(mine).lowercased() {
                throw ToolInputError("OpenConvoy is connected to the Jira site \(IssueCredentials.normalizedSite(mine)), not \(site).")
            }
            return try await client(source, creds).issue(reference.key)
        }

        // A bare key: ask each connected tracker in turn.
        var failures: [String] = []
        for source in connected {
            do {
                return try await client(source, creds).issue(reference.key)
            } catch {
                failures.append("\(source.displayName): \(ProjectEngine.message(error))")
            }
        }
        throw ToolInputError("Couldn't find \(reference.key). " + failures.joined(separator: " "))
    }

    public func list(_ source: IssueSource?, query: String?, limit: Int) async throws -> [Issue] {
        let creds = credentials.issueCredentials()
        let sources = source.map { [$0] } ?? creds.connected
        guard !sources.isEmpty else { throw Self.notConnected }
        var out: [Issue] = []
        for source in sources {
            guard creds.isConnected(source) else {
                throw ToolInputError("\(source.displayName) isn't connected. The person can add it in Settings > Connections.")
            }
            out += try await client(source, creds).list(query: query?.trimmingCharacters(in: .whitespacesAndNewlines),
                                                       limit: max(1, min(limit, 50)))
        }
        return out
    }

    private func client(_ source: IssueSource, _ creds: IssueCredentials) -> IssueClient {
        switch source {
        case .linear: return LinearClient(key: creds.linearKey ?? "", transport: transport)
        case .jira:
            return JiraClient(site: IssueCredentials.normalizedSite(creds.jiraSite ?? ""), email: creds.jiraEmail,
                              token: creds.jiraToken ?? "", transport: transport)
        }
    }

    static let notConnected = ToolInputError("No issue tracker is connected. The person can connect Linear or Jira in Settings > Connections.")
}

/// One tracker's API.
protocol IssueClient: Sendable {
    func issue(_ key: String) async throws -> Issue
    func list(query: String?, limit: Int) async throws -> [Issue]
}

extension IssueClient {
    /// A tracker's HTTP failure in words the person can act on.
    func explain(_ error: Error, tracker: String) -> Error {
        guard case let LLMError.http(status, body)? = error as? LLMError else { return error }
        switch status {
        case 401, 403: return ToolInputError("\(tracker) refused the token (\(status)). Check it in Settings > Connections.")
        case 404: return ToolInputError("\(tracker) has no such issue, or the token can't see it.")
        default: return ToolInputError("\(tracker) answered \(status): \(body.prefix(300))")
        }
    }
}
