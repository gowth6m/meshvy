import Foundation

/// Runs a command and hands over its stdout one line at a time, without
/// blocking a thread. The CLI runtimes print one JSON event per line.
public enum ProcessStream {
    public struct Exit: Sendable {
        public var status: Int32
        public var stderr: String
    }

    /// Runs `executable` and calls `onLine` for each stdout line as it
    /// arrives. Cancelling the task terminates the process.
    public static func run(
        _ executable: String,
        _ arguments: [String],
        cwd: String?,
        environment: [String: String]? = nil,
        onLine: @escaping @Sendable (String) -> Void
    ) async throws -> Exit {
        let errURL = FileManager.default.temporaryDirectory.appendingPathComponent("openconvoy-\(UUID().uuidString).err")
        _ = FileManager.default.createFile(atPath: errURL.path, contents: nil)
        defer { try? FileManager.default.removeItem(at: errURL) }
        let errHandle = try FileHandle(forWritingTo: errURL)
        defer { try? errHandle.close() }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        if let cwd { process.currentDirectoryURL = URL(fileURLWithPath: cwd) }
        if let environment { process.environment = environment }
        process.standardInput = FileHandle.nullDevice
        process.standardError = errHandle
        let outPipe = Pipe()
        process.standardOutput = outPipe

        let lines = LineBuffer(onLine)
        let reader = outPipe.fileHandleForReading
        let state = StreamState()

        let status: Int32 = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                state.set(continuation)
                reader.readabilityHandler = { handle in
                    let data = handle.availableData
                    if data.isEmpty {
                        handle.readabilityHandler = nil
                    } else {
                        lines.append(data)
                    }
                }
                process.terminationHandler = { process in
                    let code = process.terminationStatus
                    // Give the reader a moment for the last lines, then take
                    // whatever is left without waiting for an EOF a child
                    // holding the pipe might never send.
                    DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) {
                        reader.readabilityHandler = nil
                        lines.append(drain(reader.fileDescriptor))
                        lines.flush()
                        state.finish(.success(code))
                    }
                }
                do {
                    try process.run()
                    state.started(process)
                } catch {
                    reader.readabilityHandler = nil
                    state.finish(.failure(error))
                }
            }
        } onCancel: {
            state.cancel()
        }
        if state.wasCancelled { throw CancellationError() }
        let stderr = (try? Data(contentsOf: errURL)).map { String(decoding: $0, as: UTF8.self) } ?? ""
        return Exit(status: status, stderr: stderr)
    }

    /// Reads what is already in a pipe without waiting for more.
    private static func drain(_ fd: Int32) -> Data {
        let flags = fcntl(fd, F_GETFL)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = read(fd, &buffer, buffer.count)
            if count <= 0 { break }
            data.append(buffer, count: count)
        }
        return data
    }

    /// Finds an executable on PATH, the usual install places, or the login
    /// shell's PATH (an app started from Finder has a minimal PATH).
    public static func locate(_ name: String, extra: [String] = []) -> String? {
        let home = NSHomeDirectory()
        var candidates = extra + [
            "/opt/homebrew/bin/\(name)", "/usr/local/bin/\(name)", "\(home)/.local/bin/\(name)",
            "\(home)/.npm-global/bin/\(name)", "\(home)/.bun/bin/\(name)", "/usr/bin/\(name)",
        ]
        for directory in (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":") {
            candidates.append("\(directory)/\(name)")
        }
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }
}

/// Splits bytes into lines.
private final class LineBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var pending = Data()
    private let onLine: @Sendable (String) -> Void

    init(_ onLine: @escaping @Sendable (String) -> Void) {
        self.onLine = onLine
    }

    func append(_ data: Data) {
        guard !data.isEmpty else { return }
        lock.lock()
        pending.append(data)
        var lines: [String] = []
        while let newline = pending.firstIndex(of: 0x0A) {
            lines.append(String(decoding: pending[pending.startIndex..<newline], as: UTF8.self))
            pending.removeSubrange(pending.startIndex...newline)
        }
        lock.unlock()
        lines.filter { !$0.isEmpty }.forEach(onLine)
    }

    func flush() {
        lock.lock()
        let rest = String(decoding: pending, as: UTF8.self)
        pending = Data()
        lock.unlock()
        if !rest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { onLine(rest) }
    }
}

private final class StreamState: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Int32, Error>?
    private var process: Process?
    private var done = false
    private var cancelled = false

    func set(_ continuation: CheckedContinuation<Int32, Error>) {
        lock.lock()
        self.continuation = continuation
        lock.unlock()
    }

    func started(_ process: Process) {
        lock.lock()
        self.process = process
        let alreadyCancelled = cancelled
        lock.unlock()
        if alreadyCancelled { process.terminate() }
    }

    var wasCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let process = self.process
        lock.unlock()
        guard let process, process.isRunning else { return }
        process.terminate()
        let pid = process.processIdentifier
        DispatchQueue.global().asyncAfter(deadline: .now() + 3) {
            if process.isRunning { kill(pid, SIGKILL) }
        }
    }

    func finish(_ result: Result<Int32, Error>) {
        lock.lock()
        let continuation = done ? nil : self.continuation
        done = true
        self.continuation = nil
        lock.unlock()
        continuation?.resume(with: result)
    }
}
