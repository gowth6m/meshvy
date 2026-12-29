import Foundation

/// An error from the other end of an ACP connection.
public enum ACPError: Error, Equatable, CustomStringConvertible {
    /// The agent answered a request with a JSON-RPC error.
    case remote(code: Int, message: String)
    /// The connection closed before the answer came.
    case closed(String)

    public var description: String {
        switch self {
        case .remote(_, let message): return message
        case .closed(let why): return why
        }
    }

    /// JSON-RPC's "method not found".
    public static let methodNotFound = -32601
    /// ACP's "authentication required".
    public static let authRequired = -32000

    var isMethodNotFound: Bool {
        if case .remote(let code, _) = self { return code == Self.methodNotFound }
        return false
    }
}

/// JSON-RPC 2.0 over newline-delimited JSON, the framing ACP uses on stdio.
///
/// Both sides send requests: Meshvy asks the agent to start a session and
/// run a prompt, and the agent asks Meshvy for permission to run a tool.
/// Lines are fed in with `receive` in the order they arrive, and handled
/// in that order, so every `session/update` before a prompt's answer has
/// been read by the time the answer is returned.
public final class ACPConnection: @unchecked Sendable {
    public typealias Notification = @Sendable (_ method: String, _ params: JSONValue) -> Void
    public typealias RequestHandler = @Sendable (_ method: String, _ params: JSONValue) async -> Result<JSONValue, ACPError>

    private let lock = NSLock()
    private let write: @Sendable (String) -> Void
    private var nextID = 1
    private var pending: [Int: CheckedContinuation<JSONValue, Error>] = [:]
    private var closedReason: String?
    private var onNotification: Notification = { _, _ in }
    private var onRequest: RequestHandler = { method, _ in .failure(.remote(code: ACPError.methodNotFound, message: "\(method) is not supported")) }

    /// `write` sends one line (without its newline) to the agent.
    public init(write: @escaping @Sendable (String) -> Void) {
        self.write = write
    }

    public func handle(notifications: @escaping Notification, requests: @escaping RequestHandler) {
        lock.lock()
        onNotification = notifications
        onRequest = requests
        lock.unlock()
    }

    /// Sends a request and waits for its answer.
    public func request(_ method: String, _ params: JSONValue) async throws -> JSONValue {
        try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            if let reason = closedReason {
                lock.unlock()
                continuation.resume(throwing: ACPError.closed(reason))
                return
            }
            let id = nextID
            nextID += 1
            pending[id] = continuation
            lock.unlock()
            write(JSONValue.object(["jsonrpc": "2.0", "id": .number(Double(id)), "method": .string(method), "params": params]).jsonText)
        }
    }

    /// Sends a notification, which has no answer.
    public func notify(_ method: String, _ params: JSONValue) {
        guard !isClosed else { return }
        write(JSONValue.object(["jsonrpc": "2.0", "method": .string(method), "params": params]).jsonText)
    }

    /// Handles one line from the agent.
    public func receive(_ line: String) {
        guard let message = JSONValue.parse(line), message.object != nil else { return }
        let method = message["method"]?.string
        let id = message["id"]

        if let method {
            let params = message["params"] ?? .null
            if let id, id != .null {
                // A request from the agent: answer it without holding up the
                // lines behind it.
                lock.lock()
                let handler = onRequest
                lock.unlock()
                Task {
                    let result = await handler(method, params)
                    self.reply(id: id, result)
                }
            } else {
                lock.lock()
                let handler = onNotification
                lock.unlock()
                handler(method, params)
            }
            return
        }

        // An answer to one of ours.
        guard let number = id?.int else { return }
        lock.lock()
        let continuation = pending.removeValue(forKey: number)
        lock.unlock()
        guard let continuation else { return }
        if let error = message["error"], error != .null {
            continuation.resume(throwing: ACPError.remote(
                code: error["code"]?.int ?? 0,
                message: Self.describe(error)
            ))
        } else {
            continuation.resume(returning: message["result"] ?? .null)
        }
    }

    /// Fails every request still waiting, and any sent later.
    public func close(_ reason: String) {
        lock.lock()
        if closedReason == nil { closedReason = reason }
        let waiting = pending
        pending = [:]
        lock.unlock()
        for continuation in waiting.values { continuation.resume(throwing: ACPError.closed(reason)) }
    }

    public var isClosed: Bool {
        lock.lock()
        defer { lock.unlock() }
        return closedReason != nil
    }

    private func reply(id: JSONValue, _ result: Result<JSONValue, ACPError>) {
        guard !isClosed else { return }
        var message: [String: JSONValue] = ["jsonrpc": "2.0", "id": id]
        switch result {
        case .success(let value):
            message["result"] = value
        case .failure(.remote(let code, let text)):
            message["error"] = ["code": .number(Double(code)), "message": .string(text)]
        case .failure(.closed(let text)):
            message["error"] = ["code": -32603, "message": .string(text)]
        }
        write(JSONValue.object(message).jsonText)
    }

    /// The error's message, with its `data` when that says more.
    static func describe(_ error: JSONValue) -> String {
        let message = error["message"]?.string ?? "the agent returned an error"
        if let detail = error["data"]?.string ?? error["data"]?["message"]?.string ?? error["data"]?["details"]?.string,
           !detail.isEmpty, detail != message {
            return "\(message): \(detail)"
        }
        return message
    }
}

// MARK: - The agent process

/// An ACP agent running as a child process, its stdio wired to a connection.
final class ACPProcess: @unchecked Sendable {
    let connection: ACPConnection
    private let process: Process
    private let input: FileHandle
    private let stderrTail: ACPStderr

    private init(process: Process, input: FileHandle, connection: ACPConnection, stderr: ACPStderr) {
        self.process = process
        self.input = input
        self.connection = connection
        self.stderrTail = stderr
    }

    /// Starts `executable`. Its stdout is read without blocking a thread.
    static func start(_ executable: String, _ arguments: [String], cwd: String?, environment: [String: String]) throws -> ACPProcess {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        if let cwd { process.currentDirectoryURL = URL(fileURLWithPath: cwd) }
        if !environment.isEmpty {
            process.environment = ProcessInfo.processInfo.environment.merging(environment) { _, new in new }
        }
        let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stderr

        let writer = stdin.fileHandleForWriting
        let connection = ACPConnection { line in
            try? writer.write(contentsOf: Data((line + "\n").utf8))
        }
        let tail = ACPStderr()
        let child = ACPProcess(process: process, input: writer, connection: connection, stderr: tail)

        let lines = ACPLineBuffer { connection.receive($0) }
        stdout.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil } else { lines.append(data) }
        }
        stderr.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil } else { tail.keep(data) }
        }
        process.terminationHandler = { process in
            let status = process.terminationStatus
            // Let the reader take the last lines before failing what waits.
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) {
                stdout.fileHandleForReading.readabilityHandler = nil
                stderr.fileHandleForReading.readabilityHandler = nil
                lines.flush()
                let detail = tail.text
                connection.close("exited with status \(status)" + (detail.isEmpty ? "." : ". \(detail)"))
            }
        }
        try process.run()
        return child
    }

    /// Closes stdin and ends the process: politely, then for sure.
    func stop() {
        try? input.close()
        guard process.isRunning else { return }
        process.terminate()
        let process = self.process
        let pid = process.processIdentifier
        DispatchQueue.global().asyncAfter(deadline: .now() + 3) {
            if process.isRunning { kill(pid, SIGKILL) }
        }
    }
}

/// The last of what the agent wrote to stderr, for an error message.
final class ACPStderr: @unchecked Sendable {
    private let lock = NSLock()
    private var tail = Data()

    func keep(_ data: Data) {
        lock.lock()
        tail.append(data)
        if tail.count > 4000 { tail = tail.suffix(2000) }
        lock.unlock()
    }

    var text: String {
        lock.lock()
        defer { lock.unlock() }
        return String(String(decoding: tail, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).suffix(600))
    }
}

/// Splits bytes into lines.
final class ACPLineBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var pending = Data()
    private let onLine: @Sendable (String) -> Void

    init(_ onLine: @escaping @Sendable (String) -> Void) {
        self.onLine = onLine
    }

    func append(_ data: Data) {
        lock.lock()
        pending.append(data)
        var lines: [String] = []
        while let newline = pending.firstIndex(of: 0x0A) {
            lines.append(String(decoding: pending[pending.startIndex..<newline], as: UTF8.self))
            pending.removeSubrange(pending.startIndex...newline)
        }
        // Handled inside the lock, so lines are never handled out of order.
        for line in lines where !line.trimmingCharacters(in: .whitespaces).isEmpty { onLine(line) }
        lock.unlock()
    }

    func flush() {
        lock.lock()
        let rest = String(decoding: pending, as: UTF8.self)
        pending = Data()
        if !rest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { onLine(rest) }
        lock.unlock()
    }
}
