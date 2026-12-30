import Foundation

/// `OpenConvoy mcp`: a stdio MCP server that offers the project tools to a CLI
/// agent and forwards every call to the app over `ToolBridge`.
///
/// `OpenConvoy mcp --external` is the same server for other apps: it offers
/// `ExternalAPI`'s tools (list projects, start a thread, read its status)
/// and forwards to the app-wide socket instead of one project's.
///
/// MCP over stdio is newline-delimited JSON-RPC 2.0. Only what a client needs
/// for tools is answered: initialize, ping, tools/list and tools/call.
public struct MCPServer {
    public var socket: String
    public var conversation: String
    public var role: ProjectTools.Role
    /// Serving other apps (`ExternalAPI`) rather than a project's agent.
    public var external: Bool
    /// Answers a call; the bridge by default, replaceable in tests.
    public var call: (ToolBridge.Request) -> ToolOutput
    /// The calling app's name from `initialize`, which external calls carry
    /// so the chat can say where a thread came from.
    private let client = ClientName()

    public init(socket: String, conversation: String, role: ProjectTools.Role) {
        self.socket = socket
        self.conversation = conversation
        self.role = role
        self.external = false
        self.call = { request in
            let wait = request.name == Self.permissionTool ? TimeInterval(Self.approvalTimeout) : 3600
            return ToolBridge.call(socket: socket, request, timeout: wait)
        }
    }

    /// The server other apps start, on the app-wide socket.
    public static func external(socket: String = ExternalAPI.socketPath()) -> MCPServer {
        var server = MCPServer(socket: socket, conversation: ExternalAPI.conversationPrefix, role: .thread)
        server.external = true
        server.call = { ToolBridge.call(socket: socket, $0, unreachable: ExternalAPI.unreachable) }
        return server
    }

    /// The tool Claude Code hands its permission prompts to
    /// (`--permission-prompt-tool`). OpenConvoy answers it with an approval card.
    public static let permissionTool = "permission_prompt"

    /// How long, in seconds, a call may wait for the person's approval.
    public static let approvalTimeout = 86_400

    /// Listed so a CLI can call it, but not one of the project tools a model
    /// is told about.
    static let permissionSpec = ToolSpec(
        name: permissionTool,
        description: "OpenConvoy uses this to ask the person before a tool runs. Don't call it yourself.",
        inputSchema: Schema.object([
            "tool_name": Schema.string("The tool waiting for approval."),
            "input": Schema.object([:]),
        ], required: ["tool_name"])
    )

    /// Parses `mcp --socket PATH --conversation ID --role coordinator|thread|delegate`,
    /// or `mcp --external [--socket PATH]`.
    public init?(arguments: [String]) {
        func value(_ flag: String) -> String? {
            guard let index = arguments.firstIndex(of: flag), arguments.indices.contains(index + 1) else { return nil }
            return arguments[index + 1]
        }
        guard arguments.contains("mcp") else { return nil }
        if arguments.contains("--external") {
            self = .external(socket: value("--socket") ?? ExternalAPI.socketPath())
            return
        }
        guard let socket = value("--socket"), let conversation = value("--conversation") else {
            return nil
        }
        let role: ProjectTools.Role
        switch value("--role") {
        case "coordinator": role = .coordinator
        case "delegate": role = .delegate
        default: role = .thread
        }
        self.init(socket: socket, conversation: conversation, role: role)
    }

    /// The arguments other apps start `OpenConvoy` with.
    public static let externalArguments = ["mcp", "--external"]

    /// The arguments `OpenConvoy` is started with for this conversation.
    public static func arguments(socket: String, conversation: String, coordinator: Bool, delegate: Bool = false) -> [String] {
        ["mcp", "--socket", socket, "--conversation", conversation, "--role", coordinator ? "coordinator" : delegate ? "delegate" : "thread"]
    }

    /// Serves stdin until it closes.
    public func run() {
        while let line = Swift.readLine(strippingNewline: true) {
            guard let reply = handle(line) else { continue }
            FileHandle.standardOutput.write(Data((reply + "\n").utf8))
        }
    }

    /// The reply to one line, or nil for a notification.
    public func handle(_ line: String) -> String? {
        guard let message = JSONValue.parse(line), let method = message["method"]?.string else { return nil }
        guard let id = message["id"], id != .null else { return nil }

        let result: JSONValue
        switch method {
        case "initialize":
            client.value = message["params"]?["clientInfo"]?["title"]?.string
                ?? message["params"]?["clientInfo"]?["name"]?.string
            result = [
                "protocolVersion": message["params"]?["protocolVersion"] ?? "2025-06-18",
                "capabilities": ["tools": [:]],
                "serverInfo": ["name": "openconvoy", "version": "1"],
                "instructions": external
                    ? .string(ExternalAPI.instructions)
                    : "OpenConvoy's project tools: the only way to reach the person, the coordinator and other threads.",
            ]
        case "ping":
            result = [:]
        case "tools/list":
            let specs = external ? ExternalAPI.specs : ProjectTools.specs(for: role) + [Self.permissionSpec]
            result = ["tools": .array(specs.map {
                ["name": .string($0.name), "description": .string($0.description), "inputSchema": $0.inputSchema]
            })]
        case "tools/call":
            guard let name = message["params"]?["name"]?.string else {
                return Self.error(id, code: -32602, "tools/call needs a name")
            }
            let output = call(ToolBridge.Request(
                conversation: external ? ExternalAPI.conversationPrefix + (client.value ?? "") : conversation,
                name: name,
                input: message["params"]?["arguments"] ?? [:]
            ))
            result = ["content": [["type": "text", "text": .string(output.text)]], "isError": .bool(output.isError)]
        default:
            return Self.error(id, code: -32601, "\(method) is not supported")
        }
        return JSONValue.object(["jsonrpc": "2.0", "id": id, "result": result]).jsonText
    }

    private static func error(_ id: JSONValue, code: Int, _ message: String) -> String {
        JSONValue.object([
            "jsonrpc": "2.0", "id": id, "error": ["code": .number(Double(code)), "message": .string(message)],
        ]).jsonText
    }
}

/// Remembered across lines of one session; the server itself is a value.
private final class ClientName: @unchecked Sendable {
    var value: String?
}
