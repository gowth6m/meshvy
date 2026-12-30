import Foundation

/// What the coordinator and threads can use beyond the model itself: the
/// tools OpenConvoy gives every runtime, and the MCP servers the person added to
/// their own CLI agents, which those CLIs keep loading when OpenConvoy runs them.
public enum Plugins {
    /// A named set of OpenConvoy's own tools, as the Plugins page shows them.
    public struct Group: Identifiable, Hashable, Sendable {
        public var id: String { name }
        public var name: String
        public var icon: String
        public var summary: String
        public var tools: [String]
        /// Who gets these: "Coordinator", "Threads", "API models"...
        public var availableTo: String
    }

    /// OpenConvoy's tools, grouped by what they are for. Names come from the
    /// tool specs, so a tool added there shows up here under "Project".
    public static func builtIn() -> [Group] {
        let coordinator = Set(ProjectTools.specs(for: .coordinator).map(\.name))
        let thread = Set(ProjectTools.specs(for: .thread).map(\.name))
        let all = coordinator.union(thread)

        func pick(_ names: [String]) -> [String] { names.filter(all.contains) }
        let conversation = pick(["post_message", "request_decision", "submit_plan", "no_reply_needed", "update_checklist", "rename_thread"])
        let memory = pick(["memory_list", "memory_read", "memory_write"])
        let threads = pick(["start_thread", "list_threads", "read_thread", "message_thread", "delegate", "message_coordinator", "resolve_thread"])
        let projects = pick(["list_projects", "message_project"])
        let pullRequests = pick(["open_pull_request", "pull_request_status", "merge_pull_request"])
        let grouped = Set(conversation + memory + threads + projects + pullRequests)
        let other = all.subtracting(grouped).sorted()

        var groups = [
            Group(name: "Conversation", icon: "bubble.left.and.text.bubble.right",
                  summary: "Reply to you, ask you to decide, and keep a checklist of the work.",
                  tools: conversation, availableTo: "Coordinator and threads"),
            Group(name: "Memory", icon: "brain",
                  summary: "Read and write the project's memory, which every chat shares and outlives each thread.",
                  tools: memory, availableTo: "Coordinator and threads"),
            Group(name: "Threads", icon: "square.stack.3d.up",
                  summary: "Start a thread for each piece of work, follow it, and pass messages between them.",
                  tools: threads, availableTo: "Coordinator and threads"),
            Group(name: "Projects", icon: "folder",
                  summary: "Message the coordinator of another project. Both projects have to allow it in their settings.",
                  tools: projects, availableTo: "Coordinator"),
            Group(name: "Pull requests", icon: "arrow.triangle.pull",
                  summary: "Open a pull request with the gh CLI and follow its checks. Merging always waits for your Merge button.",
                  tools: pullRequests, availableTo: "Threads"),
            Group(name: "Files and commands", icon: "terminal",
                  summary: "Read, write and search files in the thread's folder, and run commands when the project allows them. CLI agents bring their own instead.",
                  tools: WorkspaceTools.names.sorted(), availableTo: "Threads on API models"),
        ]
        if !other.isEmpty {
            groups.append(Group(name: "More", icon: "ellipsis.circle", summary: "Other project tools.", tools: other,
                                availableTo: "Coordinator and threads"))
        }
        return groups.filter { !$0.tools.isEmpty }
    }

    /// An MCP server the person set up in one of their CLI agents.
    public struct Server: Identifiable, Hashable, Sendable {
        public var id: String { "\(runtime.rawValue)/\(name)" }
        public var name: String
        public var runtime: Runtime
        /// The command line, or the URL of a remote server.
        public var target: String
        /// Where it was read from, shown so the person can edit it.
        public var source: String
    }

    /// The servers in the person's Claude Code and Codex settings. OpenConvoy's
    /// own server is left out, since every runtime already gets it.
    public static func servers(home: String = NSHomeDirectory()) -> [Server] {
        var found: [Server] = []
        let claude = (home as NSString).appendingPathComponent(".claude.json")
        if let data = FileManager.default.contents(atPath: claude), let json = JSONValue.parse(data) {
            found += claudeServers(json, source: "~/.claude.json")
        }
        let codex = (home as NSString).appendingPathComponent(".codex/config.toml")
        if let data = FileManager.default.contents(atPath: codex) {
            found += tomlServers(String(decoding: data, as: UTF8.self), runtime: .codex, source: "~/.codex/config.toml")
        }
        return found.filter { $0.name != "openconvoy" && $0.name != "meshvy" }.sorted { ($0.runtime.rawValue, $0.name) < ($1.runtime.rawValue, $1.name) }
    }

    /// `mcpServers` at the top of `~/.claude.json`: the user-scope servers
    /// `claude mcp add --scope user` writes.
    static func claudeServers(_ json: JSONValue, source: String) -> [Server] {
        guard let servers = json["mcpServers"]?.object else { return [] }
        return servers.map { name, server in
            Server(name: name, runtime: .claudeCode, target: target(command: server["command"]?.string,
                                                                     args: server["args"]?.array?.compactMap(\.string) ?? [],
                                                                     url: server["url"]?.string),
                   source: source)
        }
    }

    /// `[mcp_servers.<name>]` tables in a Codex-style TOML file. Only the
    /// keys the page shows are read: `command`, `args` and `url`.
    static func tomlServers(_ text: String, runtime: Runtime, source: String) -> [Server] {
        var servers: [String: (command: String?, args: [String], url: String?)] = [:]
        var order: [String] = []
        var current: String?
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") {
                current = nil
                let header = line.trimmingCharacters(in: CharacterSet(charactersIn: "[] "))
                let prefix = "mcp_servers."
                if header.hasPrefix(prefix) {
                    let name = String(header.dropFirst(prefix.count)).trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
                    // `[mcp_servers.x.env]` belongs to `x`; its keys are not shown.
                    if !name.contains(".") {
                        current = name
                        if servers[name] == nil { servers[name] = (nil, [], nil); order.append(name) }
                    }
                }
                continue
            }
            guard let name = current, let equals = line.firstIndex(of: "=") else { continue }
            let key = line[..<equals].trimmingCharacters(in: .whitespaces)
            let value = line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            switch key {
            case "command": servers[name]?.command = JSONValue.parse(value)?.string ?? value
            case "args": servers[name]?.args = JSONValue.parse(value)?.array?.compactMap(\.string) ?? []
            case "url": servers[name]?.url = JSONValue.parse(value)?.string ?? value
            default: break
            }
        }
        return order.compactMap { name in
            guard let server = servers[name] else { return nil }
            return Server(name: name, runtime: runtime,
                          target: target(command: server.command, args: server.args, url: server.url), source: source)
        }
    }

    static func target(command: String?, args: [String], url: String?) -> String {
        if let url, !url.isEmpty { return url }
        return ([command ?? ""] + args).joined(separator: " ").trimmingCharacters(in: .whitespaces)
    }
}
