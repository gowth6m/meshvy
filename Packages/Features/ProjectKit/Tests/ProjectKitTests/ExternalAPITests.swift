import Foundation
import Testing

@testable import ProjectKit

@Suite("MCP server for other apps")
struct ExternalAPITests {
    static let model = ModelChoice.api(.local, "m")

    /// A project whose models answer every wake with one message.
    func engine(_ name: String, archived: Bool = false) -> ProjectEngine {
        let client = ScriptedClient { request in
            request.afterTool
                ? LLMMessage(role: .assistant, content: [.text("done")])
                : call("post_message", ["text": "On it.", "update_type": "progress"])
        }
        var state = ProjectState(settings: ProjectSettings(name: name, coordinatorModel: Self.model, threadModel: Self.model))
        if archived { state.archivedAt = Date() }
        return ProjectEngine(
            state: state,
            runtimes: ScriptedRuntimes(clients: [Self.model.spec: client]),
            memory: MemoryStore(folder: temporaryFolder() + "/memory")
        )
    }

    func request(_ name: String, _ input: JSONValue, client: String = "Claude Desktop") -> ToolBridge.Request {
        ToolBridge.Request(conversation: ExternalAPI.conversationPrefix + client, name: name, input: input)
    }

    @Test("lists projects, starts a thread from the task, and reports its status")
    func startAndRead() async throws {
        let app = engine("OpenConvoy")
        let api = ExternalAPI { [app] in [app] }

        let projects = await api.handle(request("list_projects", [:]))
        #expect(projects.text.contains("\"OpenConvoy\": 0 threads"))

        // One project: it can be left out.
        let started = await api.handle(request("start_thread", ["task": "Fix the Safari export button.\nIt does nothing."]))
        #expect(!started.isError)
        #expect(started.text.hasPrefix("Started thread t"))

        let state = await app.state
        let thread = try #require(state.threads.first)
        #expect(thread.title == "Fix the Safari export button")
        #expect(thread.messages.first?.author.kind == .person)
        #expect(thread.messages.contains { $0.text == "Started from Claude Desktop through OpenConvoy's MCP server." })
        #expect(state.coordinator.messages.last?.kind == .threadStarted)

        await app.waitUntilIdle()
        let status = await api.handle(request("thread_status", ["thread_id": .string(thread.id)]))
        #expect(status.text.contains("Status: Done"))
        #expect(status.text.contains("thread [progress]: On it."))

        let threads = await api.handle(request("list_threads", ["project": "openconvoy"]))
        #expect(threads.text.contains("\(thread.id) \"Fix the Safari export button\""))
    }

    @Test("messages a thread or the coordinator as the person")
    func message() async throws {
        let app = engine("P")
        let api = ExternalAPI { [app] in [app] }
        let sent = await api.handle(request("message_thread", ["thread_id": "coordinator", "text": "Plan the release"], client: ""))
        #expect(sent.text == "Sent to the coordinator.")
        let messages = await app.state.coordinator.messages
        #expect(messages.contains { $0.author.kind == .person && $0.text == "Plan the release" })
        #expect(messages.contains { $0.text == "Sent from another app through OpenConvoy's MCP server." })

        let missing = await api.handle(request("message_thread", ["thread_id": "t_nope", "text": "hi"]))
        #expect(missing.isError)
    }

    @Test("finds a project by id or name, and refuses archived or unclear ones")
    func projects() async throws {
        let one = engine("Web")
        let two = engine("App")
        let old = engine("Old", archived: true)
        let api = ExternalAPI { [one, two, old] in [one, two, old] }

        let unclear = await api.handle(request("start_thread", ["task": "x"]))
        #expect(unclear.isError && unclear.text.contains("Say which project"))

        let id = await two.state.id
        let byID = await api.handle(request("list_threads", ["project": .string(id)]))
        #expect(byID.text == "No threads in \"App\" yet.")

        let archived = await api.handle(request("start_thread", ["project": "old", "task": "x"]))
        #expect(archived.isError && archived.text.contains("archived"))

        let listed = await api.handle(request("list_projects", [:]))
        #expect(!listed.text.contains("Old"))

        let unknown = await api.handle(request("start_thread", ["project": "Nope", "task": "x"]))
        #expect(unknown.text == "No project Nope. Call list_projects.")

        let badModel = await api.handle(request("start_thread", ["project": "Web", "task": "x", "model": "nonsense"]))
        #expect(badModel.isError)
        #expect(await one.state.threads.isEmpty)
    }

    @Test("OpenConvoy mcp --external lists the other-app tools and tags calls with the client")
    func mcp() throws {
        var server = try #require(MCPServer(arguments: ["OpenConvoy", "mcp", "--external", "--socket", "/s"]))
        #expect(server.external && server.socket == "/s")
        server.call = { request in ToolOutput("\(request.conversation) \(request.name)") }

        let initialize = try #require(server.handle(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"clientInfo":{"name":"cursor"}}}"#).flatMap(JSONValue.parse))
        #expect(initialize["result"]?["instructions"]?.string?.contains("list_projects") == true)

        let list = try #require(server.handle(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#).flatMap(JSONValue.parse))
        let names = list["result"]?["tools"]?.array?.compactMap { $0["name"]?.string } ?? []
        #expect(names == ["list_projects", "list_threads", "start_thread", "thread_status", "message_thread"])

        let call = try #require(server.handle(#"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"list_projects","arguments":{}}}"#).flatMap(JSONValue.parse))
        #expect(call["result"]?["content"]?[0]?["text"] == "external:cursor list_projects")

        #expect(MCPServer(arguments: ["OpenConvoy", "mcp", "--external"])?.socket == ExternalAPI.socketPath())
    }

    @Test("over the socket: a call reaches the app, and a closed app says how to turn it on")
    func socket() async throws {
        let app = engine("P")
        let path = "/tmp/openconvoy-test-\(UUID().uuidString.prefix(8)).sock"
        let server = try ExternalAPI.startServer(at: path, api: ExternalAPI { [app] in [app] })
        defer { server.stop() }

        let output = await offPool {
            MCPServer.external(socket: path).call(ToolBridge.Request(conversation: "external:x", name: "list_projects", input: [:]))
        }
        #expect(output.text.contains("\"P\": 0 threads"))

        let closed = await offPool {
            MCPServer.external(socket: path + ".none").call(ToolBridge.Request(conversation: "external:", name: "list_projects", input: [:]))
        }
        #expect(closed == .error(ExternalAPI.unreachable))
    }
}

/// Runs a blocking call on a GCD thread. A socket call blocks its thread
/// until the server answers, and the server answers on the Swift
/// concurrency pool, so blocking a pool thread for it can starve the pool
/// on a small runner and hang the suite.
private func offPool<T: Sendable>(_ body: @escaping @Sendable () -> T) async -> T {
    await withCheckedContinuation { continuation in
        DispatchQueue.global().async { continuation.resume(returning: body()) }
    }
}
