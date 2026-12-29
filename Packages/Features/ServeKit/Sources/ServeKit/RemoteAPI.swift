import Foundation
import ProjectKit

/// The phone's API: what is waiting on the person, each project's threads and
/// chat, and the few things a person does from a phone (answer a card, reply,
/// start or stop a thread, resolve).
///
/// Every `/api` call needs the pairing token as `Authorization: Bearer …`.
/// The page itself, its manifest and icon are public: they hold no data.
public struct RemoteAPI: Sendable {
    public let host: ServeHost
    public let token: String
    let throttle: Throttle

    public init(host: ServeHost, token: String) {
        self.host = host
        self.token = token
        self.throttle = Throttle()
    }

    /// Answers one request. Event streams answer on the connection
    /// themselves; everything else returns a response.
    public func handle(_ request: HTTPRequest, on connection: HTTPConnection) async {
        if request.segments.first == "api", request.segments.dropFirst().first == "events", request.method == "GET" {
            switch authorize(request) {
            case .some(let refusal): connection.send(refusal)
            case .none: await stream(to: connection)
            }
            return
        }
        connection.send(await respond(to: request))
    }

    public func respond(to request: HTTPRequest) async -> HTTPResponse {
        let parts = request.segments
        guard parts.first == "api" else { return PhoneApp.serve(request) }
        if let refusal = authorize(request) { return refusal }
        let route = Array(parts.dropFirst())
        do {
            switch (request.method, route.count) {
            case ("GET", 1) where route[0] == "status":
                return try json(Status(version: Self.version, projects: await host.all().count))
            case ("GET", 1) where route[0] == "waiting":
                return try json(await waiting())
            case ("GET", 1) where route[0] == "projects":
                return try json(await projects())
            case ("GET", 2) where route[0] == "projects":
                return try json(try await project(route[1]))
            case ("POST", 3) where route[0] == "projects" && route[2] == "threads":
                return try await startThread(route[1], request.body)
            case ("GET", 4) where route[0] == "projects" && route[2] == "conversations":
                return try json(try await conversation(route[1], route[3]))
            case ("POST", 5) where route[0] == "projects" && route[2] == "conversations":
                return try await act(route[4], project: route[1], conversation: route[3], body: request.body)
            case ("POST", 7) where route[0] == "projects" && route[2] == "conversations" && route[4] == "decisions" && route[6] == "answer":
                return try await answer(project: route[1], conversation: route[3], message: route[5], body: request.body)
            default:
                return .error("No such API call.", status: 404)
            }
        } catch let error as APIError {
            return .error(error.message, status: error.status)
        } catch {
            return .error("\(error)", status: 500)
        }
    }

    // MARK: Auth

    /// Nil when the token is right. Wrong tokens from one address are
    /// throttled, so the token can't be guessed over the network.
    func authorize(_ request: HTTPRequest) -> HTTPResponse? {
        if throttle.isBlocked(request.peer) {
            return .error("Too many wrong tokens. Try again in a few minutes.", status: 429)
        }
        guard let given = request.bearer, Self.constantTimeEquals(given, token) else {
            throttle.fail(request.peer)
            return .error("Pair this device again: open the link `meshvy serve` printed.", status: 401)
        }
        return nil
    }

    static func constantTimeEquals(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        guard x.count == y.count else { return false }
        var difference: UInt8 = 0
        for index in x.indices { difference |= x[index] ^ y[index] }
        return difference == 0
    }

    // MARK: Reading

    static var version: String {
        let env = ProcessInfo.processInfo.environment["MESHVY_VERSION"]
        return env ?? "dev"
    }

    func waiting() async -> [DecisionCard] {
        var cards: [DecisionCard] = []
        for project in await host.all() {
            let state = await project.engine.state
            guard !state.isArchived else { continue }
            for conversation in [state.coordinator] + state.threads where conversation.resolvedAt == nil {
                if let message = conversation.pendingDecision, let card = DecisionCard(message, in: conversation, project: state) {
                    cards.append(card)
                }
            }
        }
        return cards.sorted { $0.at > $1.at }
    }

    func projects() async -> [ProjectSummary] {
        var out: [ProjectSummary] = []
        for project in await host.all() {
            let engine = project.engine
            let state = await engine.state
            var waiting = 0, working = 0
            for thread in [state.coordinator] + state.threads {
                switch await engine.threadState(thread.id) {
                case .waitingOnYou: waiting += 1
                case .working: working += 1
                default: break
                }
            }
            let last = ([state.coordinator] + state.threads).map(\.lastActivity).max() ?? state.coordinator.createdAt
            out.append(ProjectSummary(id: state.id, name: state.settings.name, icon: state.settings.icon,
                                      archived: state.isArchived, waiting: waiting, working: working, lastActivity: last))
        }
        return out.sorted { ($0.archived ? 1 : 0, -$0.lastActivity.timeIntervalSince1970) < ($1.archived ? 1 : 0, -$1.lastActivity.timeIntervalSince1970) }
    }

    func project(_ id: String) async throws -> ProjectDetail {
        let engine = try await engine(id)
        let state = await engine.state
        var conversations: [ConversationSummary] = []
        for conversation in [state.coordinator] + state.threads {
            let status = await engine.threadState(conversation.id) ?? .idle
            conversations.append(ConversationSummary(conversation, state: status))
        }
        return ProjectDetail(id: state.id, name: state.settings.name, icon: state.settings.icon,
                             goal: state.settings.goal, conversations: conversations)
    }

    func conversation(_ projectID: String, _ id: String) async throws -> ConversationDetail {
        let engine = try await engine(projectID)
        let state = await engine.state
        guard let conversation = state.conversation(id) else { throw APIError("No such thread.", status: 404) }
        let status = await engine.threadState(id) ?? .idle
        let queued = await engine.queued()[id] ?? []
        let messages = conversation.messages.filter { $0.kind != .turnLog }.suffix(200).map {
            MessageView($0, queued: queued.contains($0.id), threads: state.threads)
        }
        let activity = await engine.activity(id)
        return ConversationDetail(
            summary: ConversationSummary(conversation, state: status),
            projectName: state.settings.name,
            checklist: conversation.checklist,
            activity: activity.map(Self.describe),
            canRetry: await engine.retryable().contains(id),
            messages: Array(messages)
        )
    }

    // MARK: Acting

    func answer(project projectID: String, conversation id: String, message: String, body: Data) async throws -> HTTPResponse {
        let engine = try await engine(projectID)
        let input = try decode(AnswerInput.self, body)
        guard let card = await engine.state.conversation(id)?.messages.first(where: { $0.id == message })?.decision else {
            throw APIError("That card is gone.", status: 404)
        }
        guard card.chosen == nil else { throw APIError("That card was already answered.", status: 409) }
        guard card.options.indices.contains(input.option) else { throw APIError("No such option.", status: 400) }
        await engine.answer(decision: message, in: id, option: input.option)
        return try json(try await conversation(projectID, id))
    }

    func act(_ action: String, project projectID: String, conversation id: String, body: Data) async throws -> HTTPResponse {
        let engine = try await engine(projectID)
        guard await engine.state.conversation(id) != nil else { throw APIError("No such thread.", status: 404) }
        switch action {
        case "messages":
            let input = try decode(MessageInput.self, body)
            let text = input.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { throw APIError("Write something first.", status: 400) }
            await engine.personSays(text, in: id)
        case "stop":
            _ = await engine.stop(id)
        case "retry":
            await engine.retry(id)
        case "resolve":
            guard id != Conversation.coordinatorID else { throw APIError("The project chat can't be resolved.", status: 400) }
            await engine.setResolved(id, true)
        case "reopen":
            await engine.setResolved(id, false)
        default:
            throw APIError("No such action.", status: 404)
        }
        return try json(try await conversation(projectID, id))
    }

    func startThread(_ projectID: String, _ body: Data) async throws -> HTTPResponse {
        let engine = try await engine(projectID)
        let input = try decode(ThreadInput.self, body)
        do {
            let id = try await engine.personStartsThread(input.task, title: input.title)
            return try json(try await conversation(projectID, id))
        } catch {
            throw APIError("The thread could not start: \(error)", status: 400)
        }
    }

    // MARK: Streaming

    /// Server-sent events: `change` with `{project, conversation}` whenever
    /// anything changes, and a comment every 20 seconds so proxies and the
    /// phone keep the stream open.
    func stream(to connection: HTTPConnection) async {
        connection.startEvents()
        connection.event("hello", data: #"{"ok":true}"#)
        let events = await host.events()
        let heartbeat = Task.detached {
            while !Task.isCancelled && !connection.isClosed {
                try? await Task.sleep(nanoseconds: 20_000_000_000)
                connection.comment("keep-alive")
            }
        }
        let listen = Task.detached {
            for await event in events {
                guard !connection.isClosed else { break }
                if let data = try? JSONEncoder().encode(event), let text = String(data: data, encoding: .utf8) {
                    connection.event("change", data: text)
                }
            }
        }
        connection.whenClosed {
            heartbeat.cancel()
            listen.cancel()
        }
    }

    // MARK: Helpers

    static func describe(_ activity: RuntimeActivity) -> String {
        switch activity {
        case .thinking: return "Thinking"
        case .tool(let name, let summary): return summary.isEmpty ? name : summary
        }
    }

    private func engine(_ id: String) async throws -> ProjectEngine {
        guard let project = await host.project(id) else { throw APIError("No such project.", status: 404) }
        return project.engine
    }

    private func decode<T: Decodable>(_ type: T.Type, _ body: Data) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: body)
        } catch {
            throw APIError("The request body isn't the JSON this call takes.", status: 400)
        }
    }

    private func json<T: Encodable>(_ value: T) throws -> HTTPResponse {
        .json(try Self.encoder.encode(value))
    }

    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()
}

struct APIError: Error {
    var message: String
    var status: Int
    init(_ message: String, status: Int) {
        self.message = message
        self.status = status
    }
}

/// Wrong tokens per address: ten in ten minutes blocks that address for the
/// rest of the window.
final class Throttle: @unchecked Sendable {
    private let lock = NSLock()
    private var failures: [String: [Date]] = [:]
    let limit = 10
    let window: TimeInterval = 600

    func fail(_ peer: String, at now: Date = Date()) {
        lock.withLock {
            failures[peer, default: []].append(now)
            failures[peer] = failures[peer]?.filter { now.timeIntervalSince($0) < window }
        }
    }

    func isBlocked(_ peer: String, at now: Date = Date()) -> Bool {
        lock.withLock {
            (failures[peer]?.filter { now.timeIntervalSince($0) < window }.count ?? 0) >= limit
        }
    }
}
