import Foundation

// MARK: - Linear

/// Linear's GraphQL API with a personal API key, which Linear takes as the
/// whole Authorization header.
struct LinearClient: IssueClient {
    var key: String
    var transport: HTTPTransport
    static let endpoint = URL(string: "https://api.linear.app/graphql")!

    static let fields = "identifier title url description priorityLabel state { name } assignee { name } labels { nodes { name } }"

    func issue(_ key: String) async throws -> Issue {
        let data = try await query(
            "query Issue($id: String!) { issue(id: $id) { \(Self.fields) } }",
            variables: ["id": .string(key)])
        guard let node = data["issue"], node != .null, let issue = Self.issue(node) else {
            throw ToolInputError("Linear has no issue \(key), or the key can't see it.")
        }
        return issue
    }

    func list(query text: String?, limit: Int) async throws -> [Issue] {
        let open: JSONValue = ["state": ["type": ["nin": ["completed", "canceled"]]]]
        let nodes: [JSONValue]
        if let text, !text.isEmpty {
            let filter: JSONValue = ["and": [open, ["title": ["containsIgnoreCase": .string(text)]]]]
            let data = try await query(
                "query Find($filter: IssueFilter, $first: Int) { issues(filter: $filter, first: $first, orderBy: updatedAt) { nodes { \(Self.fields) } } }",
                variables: ["filter": filter, "first": .number(Double(limit))])
            nodes = data["issues"]?["nodes"]?.array ?? []
        } else {
            let data = try await query(
                "query Mine($filter: IssueFilter, $first: Int) { viewer { assignedIssues(filter: $filter, first: $first, orderBy: updatedAt) { nodes { \(Self.fields) } } } }",
                variables: ["filter": open, "first": .number(Double(limit))])
            nodes = data["viewer"]?["assignedIssues"]?["nodes"]?.array ?? []
        }
        return nodes.compactMap(Self.issue)
    }

    private func query(_ text: String, variables: JSONValue) async throws -> JSONValue {
        let answer: JSONValue
        do {
            answer = try await transport.postJSON(Self.endpoint, headers: ["Authorization": key],
                                                  body: ["query": .string(text), "variables": variables], timeout: 30)
        } catch {
            throw explain(error, tracker: "Linear")
        }
        if let errors = answer["errors"]?.array, !errors.isEmpty {
            let messages = errors.compactMap { $0["message"]?.string }.joined(separator: "; ")
            throw ToolInputError("Linear: \(messages.isEmpty ? "the query failed" : messages)")
        }
        return answer["data"] ?? .null
    }

    static func issue(_ node: JSONValue) -> Issue? {
        guard let key = node["identifier"]?.string, let title = node["title"]?.string else { return nil }
        let priority = node["priorityLabel"]?.string
        return Issue(
            source: .linear,
            key: key,
            title: title,
            url: node["url"]?.string ?? "https://linear.app",
            status: node["state"]?["name"]?.string,
            assignee: node["assignee"]?["name"]?.string,
            priority: priority == "No priority" ? nil : priority,
            labels: node["labels"]?["nodes"]?.array?.compactMap { $0["name"]?.string } ?? [],
            description: node["description"]?.string ?? ""
        )
    }
}

// MARK: - Jira

/// Jira's REST API. Jira Cloud takes the account's email and an API token
/// as basic auth on API v3; Jira Data Center takes a personal access token
/// as a bearer token on API v2.
struct JiraClient: IssueClient {
    var site: String
    var email: String?
    var token: String
    var transport: HTTPTransport

    static let fields = ["summary", "description", "status", "assignee", "priority", "labels"]

    private var isCloud: Bool { !(email ?? "").isEmpty }
    private var api: String { site + (isCloud ? "/rest/api/3" : "/rest/api/2") }

    private var headers: [String: String] {
        var headers = ["Accept": "application/json"]
        if isCloud {
            headers["Authorization"] = "Basic " + Data("\(email ?? ""):\(token)".utf8).base64EncodedString()
        } else {
            headers["Authorization"] = "Bearer \(token)"
        }
        return headers
    }

    func issue(_ key: String) async throws -> Issue {
        guard let url = URL(string: "\(api)/issue/\(key)?fields=\(Self.fields.joined(separator: ","))") else {
            throw ToolInputError("\(site) isn't a Jira address.")
        }
        do {
            let json = try await transport.getJSON(url, headers: headers)
            guard let issue = Self.issue(json, site: site) else { throw ToolInputError("Jira answered with no issue \(key).") }
            return issue
        } catch {
            throw explain(error, tracker: "Jira")
        }
    }

    func list(query text: String?, limit: Int) async throws -> [Issue] {
        let jql: String
        if let text, !text.isEmpty {
            let escaped = text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            jql = "text ~ \"\(escaped)\" AND statusCategory != Done ORDER BY updated DESC"
        } else {
            jql = "assignee = currentUser() AND statusCategory != Done ORDER BY updated DESC"
        }
        // Cloud retired POST /search for /search/jql in 2025; Data Center
        // still has /search.
        guard let url = URL(string: api + (isCloud ? "/search/jql" : "/search")) else {
            throw ToolInputError("\(site) isn't a Jira address.")
        }
        let body: JSONValue = ["jql": .string(jql), "maxResults": .number(Double(limit)),
                               "fields": .array(Self.fields.map { .string($0) })]
        do {
            let json = try await transport.postJSON(url, headers: headers, body: body, timeout: 30)
            return (json["issues"]?.array ?? []).compactMap { Self.issue($0, site: site) }
        } catch {
            throw explain(error, tracker: "Jira")
        }
    }

    static func issue(_ json: JSONValue, site: String) -> Issue? {
        guard let key = json["key"]?.string, let fields = json["fields"] else { return nil }
        let description: String
        if let text = fields["description"]?.string {
            description = text
        } else if let document = fields["description"], document != .null {
            description = ADF.text(document)
        } else {
            description = ""
        }
        return Issue(
            source: .jira,
            key: key,
            title: fields["summary"]?.string ?? key,
            url: "\(site)/browse/\(key)",
            status: fields["status"]?["name"]?.string,
            assignee: fields["assignee"]?["displayName"]?.string,
            priority: fields["priority"]?["name"]?.string,
            labels: fields["labels"]?.array?.compactMap(\.string) ?? [],
            description: description
        )
    }
}

/// Atlassian Document Format, the JSON Jira Cloud writes descriptions in,
/// as Markdown-ish text.
enum ADF {
    static func text(_ node: JSONValue) -> String {
        render(node).replacingOccurrences(of: "\n{3,}", with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func render(_ node: JSONValue, depth: Int = 0) -> String {
        let children = node["content"]?.array ?? []
        let inner = { (separator: String) in children.map { render($0, depth: depth) }.joined(separator: separator) }
        switch node["type"]?.string ?? "" {
        case "text":
            let text = node["text"]?.string ?? ""
            let marks = node["marks"]?.array?.compactMap { $0["type"]?.string } ?? []
            if marks.contains("code") { return "`\(text)`" }
            if let href = node["marks"]?.array?.first(where: { $0["type"]?.string == "link" })?["attrs"]?["href"]?.string {
                return "[\(text)](\(href))"
            }
            return text
        case "hardBreak": return "\n"
        case "paragraph": return inner("") + "\n\n"
        case "heading":
            let level = max(1, min(6, node["attrs"]?["level"]?.int ?? 2))
            return String(repeating: "#", count: level) + " " + inner("") + "\n\n"
        case "bulletList", "orderedList":
            let ordered = node["type"]?.string == "orderedList"
            return children.enumerated().map { index, item in
                let bullet = ordered ? "\(index + 1)." : "-"
                let body = render(item, depth: depth + 1).trimmingCharacters(in: .whitespacesAndNewlines)
                return String(repeating: "  ", count: depth) + bullet + " " + body
            }.joined(separator: "\n") + "\n\n"
        case "listItem": return inner("\n")
        case "codeBlock": return "```\(node["attrs"]?["language"]?.string ?? "")\n" + inner("") + "\n```\n\n"
        case "blockquote": return inner("").split(separator: "\n").map { "> " + $0 }.joined(separator: "\n") + "\n\n"
        case "rule": return "---\n\n"
        case "mention": return node["attrs"]?["text"]?.string ?? "@someone"
        case "emoji": return node["attrs"]?["text"]?.string ?? node["attrs"]?["shortName"]?.string ?? ""
        case "inlineCard", "blockCard": return node["attrs"]?["url"]?.string ?? ""
        case "tableRow": return "| " + children.map { render($0, depth: depth).trimmingCharacters(in: .whitespacesAndNewlines) }.joined(separator: " | ") + " |\n"
        case "table": return inner("") + "\n"
        default: return inner("")
        }
    }
}
