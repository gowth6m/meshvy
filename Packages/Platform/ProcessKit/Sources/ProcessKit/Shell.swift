import Foundation

/// Minimal process runner for the handful of `git` invocations the app makes.
/// Everything is read-only; nothing here mutates a repository.
public enum Shell {
    public struct Result {
        public var status: Int32
        public var stdout: String
        public var stderr: String
        public var timedOut: Bool

        public init(
            status: Int32,
            stdout: String,
            stderr: String,
            timedOut: Bool
        ) {
            self.status = status
            self.stdout = stdout
            self.stderr = stderr
            self.timedOut = timedOut
        }
        public var ok: Bool { status == 0 && !timedOut }
        public var lines: [String] { stdout.split(separator: "\n", omittingEmptySubsequences: true).map(String.init) }
    }

    /// Resolved once — Homebrew git is preferred when present, else Apple git.
    public static let gitPath: String = {
        for candidate in ["/opt/homebrew/bin/git", "/usr/local/bin/git", "/usr/bin/git"]
        where FileManager.default.isExecutableFile(atPath: candidate) {
            return candidate
        }
        return "/usr/bin/git"
    }()

    @discardableResult
    public static func git(_ arguments: [String], cwd: String?, timeout: TimeInterval = 8) -> Result {
        run(gitPath, arguments, cwd: cwd, timeout: timeout)
    }

    public static func run(_ executable: String, _ arguments: [String], cwd: String?, timeout: TimeInterval = 8) -> Result {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        if let cwd { process.currentDirectoryURL = URL(fileURLWithPath: cwd) }

        // Keep git from touching a terminal, prompting for credentials, or
        // picking up the user's pager.
        var environment = ProcessInfo.processInfo.environment
        environment["GIT_TERMINAL_PROMPT"] = "0"
        environment["GIT_OPTIONAL_LOCKS"] = "0"
        environment["GIT_PAGER"] = "cat"
        environment["LC_ALL"] = "C"
        process.environment = environment

        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        do { try process.run() } catch {
            return Result(status: -1, stdout: "", stderr: String(describing: error), timedOut: false)
        }

        // Drain both pipes concurrently; a full 64 KB pipe buffer would otherwise
        // deadlock against `waitUntilExit`.
        var outData = Data()
        var errData = Data()
        let group = DispatchGroup()
        let ioQueue = DispatchQueue(label: "openconvoy.shell.io", attributes: .concurrent)
        let lock = NSLock()
        for (pipe, isOut) in [(outPipe, true), (errPipe, false)] {
            group.enter()
            ioQueue.async {
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                lock.lock()
                if isOut { outData = data } else { errData = data }
                lock.unlock()
                group.leave()
            }
        }

        let deadline = Date().addingTimeInterval(timeout)
        var timedOut = false
        while process.isRunning {
            if Date() >= deadline {
                process.terminate()
                timedOut = true
                break
            }
            usleep(10_000)
        }
        process.waitUntilExit()
        group.wait()

        return Result(
            status: process.terminationStatus,
            stdout: String(decoding: outData),
            stderr: String(decoding: errData),
            timedOut: timedOut
        )
    }
}

private extension String {
    /// git output is usually UTF-8 but filenames can be arbitrary bytes.
    init(decoding data: Data) {
        self = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
    }
}

// MARK: - Without blocking a thread

extension Shell {
    /// Runs a process without blocking the calling thread.
    ///
    /// `run` waits on a `DispatchGroup` and polls with `usleep`, which is fine
    /// on the main thread but not inside Swift concurrency: on macOS the
    /// cooperative pool and the global dispatch queues share threads, so a few
    /// of these at once can park every thread the pipe readers need, and the
    /// whole process deadlocks. This one only reacts to callbacks.
    ///
    /// Output goes to temporary files rather than pipes, so a background child
    /// that inherits them can't hold the result back. Stdin is empty, so a
    /// command that reads it ends instead of waiting. A command past its
    /// timeout gets SIGTERM, then SIGKILL two seconds later.
    public static func runAsync(
        _ executable: String,
        _ arguments: [String],
        cwd: String?,
        timeout: TimeInterval = 120,
        environment: [String: String]? = nil
    ) async -> Result {
        let directory = FileManager.default.temporaryDirectory
        let outURL = directory.appendingPathComponent("openconvoy-\(UUID().uuidString).out")
        let errURL = directory.appendingPathComponent("openconvoy-\(UUID().uuidString).err")
        _ = FileManager.default.createFile(atPath: outURL.path, contents: nil)
        _ = FileManager.default.createFile(atPath: errURL.path, contents: nil)
        defer {
            try? FileManager.default.removeItem(at: outURL)
            try? FileManager.default.removeItem(at: errURL)
        }
        guard let outHandle = try? FileHandle(forWritingTo: outURL),
              let errHandle = try? FileHandle(forWritingTo: errURL) else {
            return Result(status: -1, stdout: "", stderr: "could not create output files", timedOut: false)
        }
        defer {
            try? outHandle.close()
            try? errHandle.close()
        }

        let state = AsyncRunState()
        let status: Int32? = await withCheckedContinuation { continuation in
            state.set(continuation)
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            if let cwd { process.currentDirectoryURL = URL(fileURLWithPath: cwd) }
            if let environment { process.environment = environment }
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = outHandle
            process.standardError = errHandle
            process.terminationHandler = { process in
                state.finish(process.terminationStatus)
            }
            do {
                try process.run()
            } catch {
                state.finish(nil)
                return
            }
            let pid = process.processIdentifier
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                guard state.isWaiting else { return }
                state.markTimedOut()
                process.terminate()
                DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
                    guard state.isWaiting else { return }
                    kill(pid, SIGKILL)
                    // Whatever happens to the termination callback now, the
                    // caller has waited long enough.
                    DispatchQueue.global().asyncAfter(deadline: .now() + 1) { state.finish(-1) }
                }
            }
        }

        let stdout = (try? Data(contentsOf: outURL)).map { String(decoding: $0) } ?? ""
        let stderr = (try? Data(contentsOf: errURL)).map { String(decoding: $0) } ?? ""
        guard let status else {
            return Result(status: -1, stdout: "", stderr: "could not launch \(executable)", timedOut: false)
        }
        return Result(status: status, stdout: stdout, stderr: stderr, timedOut: state.timedOut)
    }
}

/// The shared state of one `runAsync`, touched from several dispatch queues.
private final class AsyncRunState: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Int32?, Never>?
    private var done = false
    private var _timedOut = false

    func set(_ continuation: CheckedContinuation<Int32?, Never>) {
        lock.lock()
        self.continuation = continuation
        lock.unlock()
    }

    var isWaiting: Bool {
        lock.lock()
        defer { lock.unlock() }
        return !done
    }

    var timedOut: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _timedOut
    }

    func markTimedOut() {
        lock.lock()
        _timedOut = true
        lock.unlock()
    }

    /// Resumes the caller once; later calls do nothing.
    func finish(_ status: Int32?) {
        lock.lock()
        let continuation = done ? nil : self.continuation
        done = true
        self.continuation = nil
        lock.unlock()
        continuation?.resume(returning: status)
    }
}
