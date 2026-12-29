import Foundation
import Testing

@testable import ProjectKit

/// Answers like Linear and Jira, from canned JSON.
func trackerTransport() -> FixedTransport {
    FixedTransport { request in
        let url = request.url?.absoluteString ?? ""
        if url.hasPrefix("https://api.linear.app") {
            let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
            if body.contains("assignedIssues") {
                return (Data(#"{"data":{"viewer":{"assignedIssues":{"nodes":[{"identifier":"ENG-7","title":"Fix login","url":"https://linear.app/acme/issue/ENG-7/fix-login","priorityLabel":"High","state":{"name":"Todo"},"assignee":{"name":"Ada"},"labels":{"nodes":[]}}]}}}}"#.utf8), 200)
            }
            if !body.contains("\"ENG-7\"") {
                return (Data(#"{"data":{"issue":null},"errors":[{"message":"Entity not found: Issue"}]}"#.utf8), 200)
            }
            return (Data(#"{"data":{"issue":{"identifier":"ENG-7","title":"Fix login","url":"https://linear.app/acme/issue/ENG-7/fix-login","description":"Tokens expire too early.","priorityLabel":"No priority","state":{"name":"In Progress"},"assignee":null,"labels":{"nodes":[{"name":"bug"}]}}}}"#.utf8), 200)
        }
        if url.contains("/rest/api/3/issue/PROJ-42") {
            return (Data(#"{"key":"PROJ-42","fields":{"summary":"Export CSV","status":{"name":"To Do"},"assignee":{"displayName":"Lin"},"priority":{"name":"Medium"},"labels":["csv"],"description":{"type":"doc","version":1,"content":[{"type":"paragraph","content":[{"type":"text","text":"Add an "},{"type":"text","text":"Export","marks":[{"type":"code"}]},{"type":"text","text":" button."}]},{"type":"bulletList","content":[{"type":"listItem","content":[{"type":"paragraph","content":[{"type":"text","text":"CSV first"}]}]}]}]}}}"#.utf8), 200)
        }
        if url.contains("/rest/api/2/issue/OPS-1") {
            return (Data(#"{"key":"OPS-1","fields":{"summary":"Rotate keys","description":"Plain text on Data Center.","status":{"name":"Open"}}}"#.utf8), 200)
        }
        if url.contains("/rest/api/3/search/jql") {
            return (Data(#"{"issues":[{"key":"PROJ-42","fields":{"summary":"Export CSV","status":{"name":"To Do"}}}]}"#.utf8), 200)
        }
        return (Data(#"{"errorMessages":["Issue does not exist"]}"#.utf8), 404)
    }
}

struct FixedIssueCredentials: IssueCredentialSource {
    var value: IssueCredentials
    func issueCredentials() -> IssueCredentials { value }
}

@Suite("Issues")
struct IssueTests {
    static let both = IssueCredentials(linearKey: "lin_api_x", jiraSite: "acme.atlassian.net/", jiraEmail: "me@acme.dev", jiraToken: "tok")

    @Test("reads Linear and Jira links and bare keys")
    func references() {
        #expect(IssueReference.parse("https://linear.app/acme/issue/ENG-123/fix-login") == IssueReference(source: .linear, key: "ENG-123"))
        #expect(IssueReference.parse("https://acme.atlassian.net/browse/PROJ-42") == IssueReference(source: .jira, key: "PROJ-42", site: "https://acme.atlassian.net"))
        #expect(IssueReference.parse("https://acme.atlassian.net/jira/software/projects/PROJ/boards/1?selectedIssue=PROJ-9")?.key == "PROJ-9")
        #expect(IssueReference.parse("  eng-5 ") == IssueReference(source: nil, key: "ENG-5"))
        #expect(IssueReference.parse("Fix the login bug") == nil)
        #expect(IssueReference.parse("https://github.com/acme/shop/issues/3") == nil)
        #expect(IssueCredentials.normalizedSite("acme.atlassian.net/") == "https://acme.atlassian.net")
    }

    @Test("reads a Linear issue with the key as the Authorization header")
    func linear() async throws {
        let transport = trackerTransport()
        let trackers = IssueTrackers(credentials: FixedIssueCredentials(value: IssueCredentials(linearKey: "lin_api_x")), transport: transport)
        let issue = try await trackers.issue("https://linear.app/acme/issue/ENG-7/fix-login")
        #expect(issue.key == "ENG-7")
        #expect(issue.status == "In Progress")
        #expect(issue.priority == nil)
        #expect(issue.labels == ["bug"])
        #expect(issue.brief.contains("Tokens expire too early."))
        #expect(transport.requests.first?.value(forHTTPHeaderField: "Authorization") == "lin_api_x")

        let mine = try await trackers.list(.linear, query: nil, limit: 10)
        #expect(mine.map(\.key) == ["ENG-7"])
        #expect(mine.first?.line.contains("Todo, Ada, High") == true)

        await #expect(throws: ToolInputError.self) { try await trackers.issue("https://linear.app/acme/issue/ENG-404") }
    }

    @Test("reads a Jira Cloud issue with basic auth and turns its document into text")
    func jiraCloud() async throws {
        let transport = trackerTransport()
        let trackers = IssueTrackers(credentials: FixedIssueCredentials(value: Self.both), transport: transport)
        let issue = try await trackers.issue("https://acme.atlassian.net/browse/PROJ-42")
        #expect(issue.title == "Export CSV")
        #expect(issue.url == "https://acme.atlassian.net/browse/PROJ-42")
        #expect(issue.description == "Add an `Export` button.\n\n- CSV first")
        let auth = transport.requests.last?.value(forHTTPHeaderField: "Authorization") ?? ""
        #expect(auth == "Basic " + Data("me@acme.dev:tok".utf8).base64EncodedString())

        let found = try await trackers.list(.jira, query: "csv", limit: 5)
        #expect(found.map(\.key) == ["PROJ-42"])
        let body = String(decoding: transport.requests.last?.httpBody ?? Data(), as: UTF8.self)
        #expect(body.contains("text ~ \\\"csv\\\""))

        // Another Jira site than the one connected is refused, not guessed.
        await #expect(throws: ToolInputError.self) { try await trackers.issue("https://other.atlassian.net/browse/PROJ-42") }
    }

    @Test("a Data Center token goes as a bearer token on API v2")
    func jiraDataCenter() async throws {
        let transport = trackerTransport()
        let creds = IssueCredentials(jiraSite: "https://jira.acme.dev", jiraToken: "pat")
        let trackers = IssueTrackers(credentials: FixedIssueCredentials(value: creds), transport: transport)
        let issue = try await trackers.issue("OPS-1")
        #expect(issue.description == "Plain text on Data Center.")
        #expect(transport.requests.last?.value(forHTTPHeaderField: "Authorization") == "Bearer pat")
    }

    @Test("a bare key is looked for in each connected tracker")
    func bareKey() async throws {
        let trackers = IssueTrackers(credentials: FixedIssueCredentials(value: Self.both), transport: trackerTransport())
        // Linear has no PROJ-42, Jira does.
        let issue = try await trackers.issue("PROJ-42")
        #expect(issue.source == .jira)

        let none = IssueTrackers(credentials: FixedIssueCredentials(value: IssueCredentials()), transport: trackerTransport())
        #expect(none.connected().isEmpty)
        await #expect(throws: ToolInputError.self) { try await none.issue("ENG-7") }
    }

    // MARK: Threads from issues

    static let model = ModelChoice.api(.anthropic, "claude-opus-5-5")

    func engine(coordinator: LLMClient? = nil) -> ProjectEngine {
        let quiet = ScriptedClient { request in
            request.afterTool ? .assistant("") : call("post_message", ["text": "On it.", "update_type": "progress"])
        }
        return ProjectEngine(
            state: ProjectState(settings: ProjectSettings(name: "Shop", coordinatorModel: Self.model, threadModel: Self.model)),
            runtimes: ScriptedRuntimes(clients: [Self.model.spec: coordinator ?? quiet]),
            memory: MemoryStore(folder: temporaryFolder()),
            issues: IssueTrackers(credentials: FixedIssueCredentials(value: Self.both), transport: trackerTransport())
        )
    }

    @Test("pasting an issue link into a new thread starts it from that issue")
    func personStartsFromIssue() async throws {
        let engine = engine()
        let id = try await engine.personStartsThread("https://linear.app/acme/issue/ENG-7/fix-login")
        await engine.waitUntilIdle()
        let thread = try #require(await engine.state.conversation(id))
        #expect(thread.title == "Fix login")
        #expect(thread.issue == IssueLink(source: .linear, key: "ENG-7", title: "Fix login", url: "https://linear.app/acme/issue/ENG-7/fix-login"))
        #expect(thread.messages.first?.text.contains("Tokens expire too early.") == true)
    }

    @Test("the coordinator starts a thread for an issue and the thread is told about it")
    func coordinatorStartsFromIssue() async throws {
        let client = ScriptedClient { request in
            if request.system.contains("You are the coordinator") {
                if request.afterTool { return .assistant("") }
                return call("start_thread", ["title": "Export CSV", "task": "Build the export.", "issue": "PROJ-42"])
            }
            return request.afterTool ? .assistant("") : call("post_message", ["text": "Started.", "update_type": "progress"])
        }
        let engine = engine(coordinator: client)
        await engine.personSays("Pick up PROJ-42")
        await engine.waitUntilIdle()

        let thread = try #require(await engine.state.threads.first)
        #expect(thread.issue?.key == "PROJ-42")
        let threadRequest = try #require(client.requests.first { $0.system.contains("# Your issue") })
        #expect(threadRequest.system.contains("PROJ-42"))
        #expect(client.requests.contains { $0.system.contains("# Issue trackers") })
        #expect(threadRequest.lastWake.contains("Add an `Export` button."))
    }
}
