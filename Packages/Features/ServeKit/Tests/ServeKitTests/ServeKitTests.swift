import Foundation
import Testing
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

import ProjectKit
@testable import ServeKit

/// A runtime whose turns end at once, saying nothing.
struct QuietRuntime: AgentRuntime {
    var needsWorkspaceTools: Bool { false }
    func runTurn(_ context: TurnContext, tools: @escaping ToolHandler,
                 activity: @escaping @Sendable (RuntimeActivity) -> Void) async throws -> TurnResult {
        TurnResult()
    }
}

struct QuietRuntimes: RuntimeFactory {
    func runtime(for choice: ModelChoice) throws -> AgentRuntime { QuietRuntime() }
}

let model = ModelChoice.api(.anthropic, "claude-sonnet-5-5")
let token = String(repeating: "t", count: 43)

func folder() -> String {
    let path = NSTemporaryDirectory() + "meshvy-serve-tests-" + UUID().uuidString
    try? FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
    return path
}

/// A project with one thread that is waiting on a question card.
func waitingProject() -> ProjectState {
    var state = ProjectState(id: "p1", settings: ProjectSettings(name: "Shop", coordinatorModel: model, threadModel: model))
    let card = Decision(question: "Ship the redesign?", options: [
        .init(label: "Ship it", consequence: "Merges today."),
        .init(label: "Wait", consequence: "Holds until Monday."),
    ], recommended: 0, reason: "Tests pass.")
    state.threads = [Conversation(id: "t1", title: "Redesign checkout", model: model, messages: [
        ChatMessage(author: Author(kind: .thread, threadID: "t1"), text: "The new checkout is ready.", update: .progress),
        ChatMessage(id: "m-card", author: Author(kind: .thread, threadID: "t1"), kind: .decision,
                    text: "Ship the redesign?", update: .needsYou, decision: card),
    ])]
    return state
}

func makeAPI(_ state: ProjectState = waitingProject()) async -> (RemoteAPI, ProjectEngine) {
    let library = ProjectLibrary(directory: URL(fileURLWithPath: folder()))
    let host = ServeHost(library: library)
    let engine = ProjectEngine(state: state, runtimes: QuietRuntimes(), memory: MemoryStore(folder: folder()))
    await host.add(engine, state: state)
    return (RemoteAPI(host: host, token: token), engine)
}

func get(_ path: String, auth: Bool = true, peer: String = "10.0.0.1") -> HTTPRequest {
    var request = HTTPRequest(method: "GET", path: path, headers: auth ? ["authorization": "Bearer \(token)"] : [:])
    request.peer = peer
    return request
}

func post(_ path: String, _ body: String) -> HTTPRequest {
    var request = HTTPRequest(method: "POST", path: path, headers: ["authorization": "Bearer \(token)"], body: Data(body.utf8))
    request.peer = "10.0.0.1"
    return request
}

func object(_ response: HTTPResponse) -> JSONValue? { JSONValue.parse(response.body) }

@Suite struct HTTPParsingTests {
    @Test func parsesTheRequestLineHeadersQueryAndBody() throws {
        let raw = "POST /api/projects/a%20b?x=1&y=two+words HTTP/1.1\r\nHost: m\r\nAuthorization: Bearer abc\r\nContent-Length: 2\r\n\r\n{}"
        let request = try #require(HTTPRequest.parse(Data(raw.utf8)))
        #expect(request.method == "POST")
        #expect(request.path == "/api/projects/a b")
        #expect(request.segments == ["api", "projects", "a b"])
        #expect(request.query == ["x": "1", "y": "two words"])
        #expect(request.bearer == "abc")
        #expect(request.body == Data("{}".utf8))
    }

    @Test func refusesGarbage() {
        #expect(HTTPRequest.parse(Data("hello\r\n\r\n".utf8)) == nil)
        #expect(HTTPRequest.parse(Data("GET / HTTP/1.1\r\nno colon\r\n\r\n".utf8)) == nil)
    }

    @Test func responsesCarrySecurityHeadersAndLength() {
        let text = String(decoding: HTTPResponse.text("hi").serialized(), as: UTF8.self)
        #expect(text.hasPrefix("HTTP/1.1 200 OK\r\n"))
        #expect(text.contains("Content-Length: 2\r\n"))
        #expect(text.contains("X-Frame-Options: DENY\r\n"))
        #expect(text.hasSuffix("\r\n\r\nhi"))
    }
}

@Suite struct AuthTests {
    @Test func everyAPICallNeedsTheToken() async {
        let (api, _) = await makeAPI()
        for path in ["/api/waiting", "/api/projects", "/api/projects/p1", "/api/nope"] {
            #expect(await api.respond(to: get(path, auth: false)).status == 401)
        }
        var wrong = get("/api/waiting", auth: false)
        wrong.headers["authorization"] = "Bearer " + String(repeating: "x", count: 43)
        #expect(await api.respond(to: wrong).status == 401)
    }

    @Test func thePageNeedsNoTokenAndForbidsInlineScripts() async throws {
        let (api, _) = await makeAPI()
        let page = await api.respond(to: get("/", auth: false))
        #expect(page.status == 200)
        #expect(String(decoding: page.body, as: UTF8.self).contains("<script src=\"/app.js\"></script>"))
        let policy = try #require(page.headers["Content-Security-Policy"])
        #expect(policy.contains("script-src 'self'"))
        #expect(!policy.contains("unsafe-inline"))
        #expect(await api.respond(to: get("/app.js", auth: false)).status == 200)
        #expect(await api.respond(to: get("/secret", auth: false)).status == 404)
    }

    @Test func wrongTokensFromOneAddressAreThrottled() async {
        let (api, _) = await makeAPI()
        for _ in 0..<10 { _ = await api.respond(to: get("/api/waiting", auth: false, peer: "1.2.3.4")) }
        #expect(await api.respond(to: get("/api/waiting", peer: "1.2.3.4")).status == 429)
        #expect(await api.respond(to: get("/api/waiting", peer: "5.6.7.8")).status == 200)
    }

    @Test func tokensAreLongRandomAndKeptPrivately() throws {
        let file = URL(fileURLWithPath: folder()).appendingPathComponent("serve-token")
        let first = try PairingToken.load(rotate: false, at: file)
        #expect(first.count == 43)
        #expect(try PairingToken.load(rotate: false, at: file) == first)
        #expect(try PairingToken.load(rotate: true, at: file) != first)
        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
    }
}

@Suite struct APITests {
    @Test func listsWhatIsWaitingWithItsContext() async throws {
        let (api, _) = await makeAPI()
        let response = await api.respond(to: get("/api/waiting"))
        #expect(response.status == 200)
        let cards = try #require(object(response)?.array)
        #expect(cards.count == 1)
        #expect(cards[0]["question"]?.string == "Ship the redesign?")
        #expect(cards[0]["projectName"]?.string == "Shop")
        #expect(cards[0]["conversationTitle"]?.string == "Redesign checkout")
        #expect(cards[0]["context"]?.string == "The new checkout is ready.")
        #expect(cards[0]["options"]?.array?.count == 2)
    }

    @Test func projectsCountWhatIsWaiting() async throws {
        let (api, _) = await makeAPI()
        let projects = try #require(object(await api.respond(to: get("/api/projects")))?.array)
        #expect(projects.first?["waiting"] == .number(1))
        let detail = try #require(object(await api.respond(to: get("/api/projects/p1"))))
        let titles = detail["conversations"]?.array?.compactMap { $0["title"]?.string }
        #expect(titles == ["Project chat", "Redesign checkout"])
        #expect(await api.respond(to: get("/api/projects/nope")).status == 404)
    }

    @Test func answeringACardTellsTheThreadOnce() async throws {
        let (api, engine) = await makeAPI()
        let path = "/api/projects/p1/conversations/t1/decisions/m-card/answer"
        #expect(await api.respond(to: post(path, #"{"option":5}"#)).status == 400)
        #expect(await api.respond(to: post(path, #"{"option":1}"#)).status == 200)
        await engine.waitUntilIdle()
        let card = await engine.state.conversation("t1")?.messages.first { $0.id == "m-card" }?.decision
        #expect(card?.chosen == 1)
        #expect(await api.respond(to: post(path, #"{"option":0}"#)).status == 409)
        let waiting = try #require(object(await api.respond(to: get("/api/waiting")))?.array)
        #expect(waiting.isEmpty)
    }

    @Test func aReplyLandsAsThePersonsMessage() async throws {
        let (api, engine) = await makeAPI()
        #expect(await api.respond(to: post("/api/projects/p1/conversations/t1/messages", #"{"text":"  "}"#)).status == 400)
        let response = await api.respond(to: post("/api/projects/p1/conversations/t1/messages", #"{"text":"Hold off until Monday"}"#))
        #expect(response.status == 200)
        await engine.waitUntilIdle()
        let last = await engine.state.conversation("t1")?.messages.last { $0.author.kind == .person }
        #expect(last?.text == "Hold off until Monday")
    }

    @Test func threadsCanBeResolvedButNotTheProjectChat() async {
        let (api, engine) = await makeAPI()
        #expect(await api.respond(to: post("/api/projects/p1/conversations/t1/resolve", "")).status == 200)
        #expect(await engine.state.conversation("t1")?.resolvedAt != nil)
        #expect(await api.respond(to: post("/api/projects/p1/conversations/coordinator/resolve", "")).status == 400)
    }

    @Test func turnLogsStayOffThePhone() async throws {
        var state = waitingProject()
        state.threads[0].messages.append(ChatMessage(author: Author(kind: .thread, threadID: "t1"), kind: .turnLog, text: "ran 4 tools"))
        let (api, _) = await makeAPI(state)
        let detail = try #require(object(await api.respond(to: get("/api/projects/p1/conversations/t1"))))
        let kinds = detail["messages"]?.array?.compactMap { $0["kind"]?.string }
        #expect(kinds == ["text", "decision"])
        #expect(detail["messages"]?.array?.first?["authorLabel"]?.string == "Redesign checkout")
    }
}

@Suite struct AlertTests {
    @Test func aNewCardAlertsAndThePersonsOwnWordsDoNot() {
        var before = waitingProject()
        before.threads[0].messages.removeLast()
        let alerts = ServeAlert.changes(from: before, to: waitingProject())
        #expect(alerts.count == 1)
        #expect(alerts.first?.isDecision == true)
        #expect(alerts.first?.title == "Shop · Redesign checkout")
        #expect(alerts.first?.body == "Ship the redesign?")

        var replied = waitingProject()
        replied.threads[0].messages.append(ChatMessage(author: .person, text: "ok"))
        #expect(ServeAlert.changes(from: waitingProject(), to: replied).isEmpty)
    }

    @Test func projectsThatTurnedAlertsOffStayQuiet() {
        var before = waitingProject()
        before.threads[0].messages.removeLast()
        var after = waitingProject()
        after.settings.notifications.needsYou = false
        #expect(ServeAlert.changes(from: before, to: after).isEmpty)
    }

    @Test func notificationHeadersStayASCII() {
        #expect(Notifier.headerSafe("Shop · Redesign") == "Shop - Redesign")
    }
}

@Suite struct CommandTests {
    @Test func parsesOptions() throws {
        let options = try ServeCommand.parse(["Meshvy", "serve", "--host", "100.64.0.2", "--port", "8080",
                                              "--url", "https://mini.ts.net/", "--notify", "https://ntfy.sh/x", "--new-token"])
        #expect(options.host == "100.64.0.2")
        #expect(options.port == 8080)
        #expect(options.publicURL == "https://mini.ts.net")
        #expect(options.notify == "https://ntfy.sh/x")
        #expect(options.newToken)
        #expect(ServeCommand.matches(["Meshvy", "serve"]))
        #expect(!ServeCommand.matches(["Meshvy", "mcp", "--socket", "x"]))
        #expect(throws: ServeError.self) { try ServeCommand.parse(["m", "serve", "--port", "lots"]) }
        #expect(throws: ServeError.self) { try ServeCommand.parse(["m", "serve", "--wat"]) }
    }

    @Test func oneServerPerLibrary() throws {
        let path = folder()
        let first = try #require(ServeLock(folder: path))
        #expect(ServeLock(folder: path) == nil)
        first.release()
        #expect(ServeLock(folder: path) != nil)
    }
}

@Suite(.serialized) struct ServerTests {
    /// The real socket server, through URLSession: the page, an API call, and
    /// a live event when a card is answered.
    @Test func servesOverLoopback() async throws {
        let (api, _) = await makeAPI()
        let server = HTTPServer(host: "127.0.0.1", port: 0) { request, connection in
            await api.handle(request, on: connection)
        }
        try server.start()
        defer { server.stop() }
        let base = "http://127.0.0.1:\(server.port)"

        let (page, pageResponse) = try await URLSession.shared.data(from: URL(string: base + "/")!)
        #expect((pageResponse as? HTTPURLResponse)?.statusCode == 200)
        #expect(String(decoding: page, as: UTF8.self).contains("Meshvy"))

        var request = URLRequest(url: URL(string: base + "/api/waiting")!)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: request)
        #expect((response as? HTTPURLResponse)?.statusCode == 200)
        #expect(JSONValue.parse(data)?.array?.count == 1)

        var answer = URLRequest(url: URL(string: base + "/api/projects/p1/conversations/t1/decisions/m-card/answer")!)
        answer.httpMethod = "POST"
        answer.httpBody = Data(#"{"option":0}"#.utf8)
        answer.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (_, answered) = try await URLSession.shared.data(for: answer)
        #expect((answered as? HTTPURLResponse)?.statusCode == 200)
    }

    @Test func streamsChanges() async throws {
        let (api, engine) = await makeAPI()
        let server = HTTPServer(host: "127.0.0.1", port: 0) { request, connection in
            await api.handle(request, on: connection)
        }
        try server.start()
        defer { server.stop() }

        let stream = try RawStream(port: server.port, request: "GET /api/events HTTP/1.1\r\nHost: x\r\nAuthorization: Bearer \(token)\r\n\r\n")
        defer { stream.close() }
        #expect(stream.read(until: "event: hello").contains("text/event-stream"))
        // Wait for the subscription to register before changing anything.
        for _ in 0..<50 where await api.host.subscriberCount == 0 { try await Task.sleep(nanoseconds: 20_000_000) }
        await engine.personSays("hello", in: "t1")
        let text = stream.read(until: "event: change")
        #expect(text.contains(#""conversation":"t1""#))
    }
}

/// A plain socket for reading an event stream, which URLSession buffers.
final class RawStream {
    let fd: Int32

    init(port: UInt16, request: String) throws {
        #if canImport(Glibc)
        fd = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
        #else
        fd = socket(AF_INET, SOCK_STREAM, 0)
        #endif
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        #if canImport(Darwin)
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        #endif
        inet_pton(AF_INET, "127.0.0.1", &address.sin_addr)
        let ok = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0 }
        }
        guard ok else { throw ServeError("connect failed") }
        var limit = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
        _ = request.withCString { send(fd, $0, strlen($0), 0) }
    }

    private var seen = ""

    func read(until marker: String) -> String {
        var buffer = [UInt8](repeating: 0, count: 4096)
        while !seen.contains(marker) {
            let count = recv(fd, &buffer, buffer.count, 0)
            if count <= 0 { break }
            seen += String(decoding: buffer[0..<count], as: UTF8.self)
        }
        defer { seen = "" }
        return seen
    }

    func close() {
        #if canImport(Glibc)
        _ = Glibc.close(fd)
        #else
        _ = Darwin.close(fd)
        #endif
    }
}
