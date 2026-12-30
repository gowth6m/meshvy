import Foundation

/// One run of a project action (or of a worktree's setup) in a thread.
public struct ActionRun: Identifiable, Hashable, Sendable {
    public var id: String
    public var threadID: String
    public var action: ProjectAction
    public var startedAt: Date
    public var endedAt: Date?
    /// The exit status, once it ended. Nil while running or when it could
    /// not start.
    public var status: Int32?
    /// The person stopped it.
    public var stopped = false
    /// Combined stdout and stderr, the last `ActionRunner.outputLimit`
    /// characters of it.
    public var output: String = ""

    public init(id: String, threadID: String, action: ProjectAction, startedAt: Date) {
        self.id = id
        self.threadID = threadID
        self.action = action
        self.startedAt = startedAt
    }

    public var isRunning: Bool { endedAt == nil }
    public var succeeded: Bool { endedAt != nil && status == 0 && !stopped }

    /// "Test passed in 12s", "Lint failed (exit 1) in 3s", "Run is running".
    public var summary: String {
        guard let endedAt else { return "\(action.title) is running" }
        let took = ActionRun.duration(endedAt.timeIntervalSince(startedAt))
        if stopped { return "\(action.title) stopped after \(took)" }
        switch status {
        case 0: return "\(action.title) passed in \(took)"
        case let status?: return "\(action.title) failed (exit \(status)) in \(took)"
        case nil: return "\(action.title) could not start"
        }
    }

    static func duration(_ seconds: TimeInterval) -> String {
        let seconds = Int(seconds.rounded())
        if seconds < 60 { return "\(seconds)s" }
        if seconds < 3600 { return "\(seconds / 60)m \(seconds % 60)s" }
        return "\(seconds / 3600)h \(seconds / 60 % 60)m"
    }

    /// The end of the output, for a chat note or a message to the thread.
    public func tail(lines count: Int = 40) -> String {
        let lines = output.split(separator: "\n", omittingEmptySubsequences: false)
        return lines.suffix(count).joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Runs project actions in a login shell, keeps their output while they
/// run, and stops them on request. Safe to read from any thread, so the
/// engine can check `isSettingUp` without awaiting.
public final class ActionRunner: @unchecked Sendable {
    public static let outputLimit = 200_000
    /// Setup and one-shot actions (tests, lint) are stopped after this long.
    public static let timeout: TimeInterval = 30 * 60

    private let lock = NSLock()
    /// Every thread's runs, oldest first.
    private var runs: [String: [ActionRun]] = [:]
    private var settingUp: Set<String> = []
    /// Each running command's process.
    private var processes: [String: GroupProcess] = [:]
    private let clock: @Sendable () -> Date

    public init(clock: @escaping @Sendable () -> Date = { Date() }) {
        self.clock = clock
    }

    /// The latest run of each action in a thread, newest first.
    public func latest(in threadID: String) -> [ActionRun] {
        lock.withLock {
            var seen: Set<String> = []
            return (runs[threadID] ?? []).reversed().filter { seen.insert($0.action.id).inserted }
        }
    }

    public func run(_ id: String) -> ActionRun? {
        lock.withLock { runs.values.lazy.flatMap { $0 }.first { $0.id == id } }
    }

    public func isSettingUp(_ threadID: String) -> Bool {
        lock.withLock { settingUp.contains(threadID) }
    }

    func setSettingUp(_ threadID: String, _ value: Bool) {
        lock.withLock {
            if value { settingUp.insert(threadID) } else { settingUp.remove(threadID) }
        }
    }

    /// Starts an action and returns its run at once. `finished` gets the run
    /// when it ends, however it ends. Starting an action that is already
    /// running in the thread stops the old run first.
    @discardableResult
    public func start(
        _ action: ProjectAction,
        in threadID: String,
        folder: String,
        environment extra: [String: String] = [:],
        finished: @escaping @Sendable (ActionRun) -> Void = { _ in }
    ) -> ActionRun {
        if let old = latest(in: threadID).first(where: { $0.action.id == action.id && $0.isRunning }) {
            stop(old.id)
        }
        let run = ActionRun(id: UUID().uuidString, threadID: threadID, action: action, startedAt: clock())
        lock.withLock { runs[threadID, default: []].append(run) }

        let id = run.id
        Task.detached { [weak self] in
            guard let self else { return }
            let status = await self.execute(action, folder: folder, environment: extra, runID: id)
            let ended = self.finish(id, in: threadID, status: status)
            if let ended { finished(ended) }
        }
        return run
    }

    private func finish(_ id: String, in threadID: String, status: Int32?) -> ActionRun? {
        lock.withLock {
            processes[id] = nil
            guard let index = runs[threadID]?.firstIndex(where: { $0.id == id }) else { return nil }
            runs[threadID]![index].endedAt = clock()
            runs[threadID]![index].status = status
            return runs[threadID]![index]
        }
    }

    /// Runs an action and waits for it to end, for setup.
    func runToEnd(_ action: ProjectAction, in threadID: String, folder: String, environment: [String: String]) async -> ActionRun {
        await withCheckedContinuation { continuation in
            start(action, in: threadID, folder: folder, environment: environment) { continuation.resume(returning: $0) }
        }
    }

    public func stop(_ runID: String) {
        let process = lock.withLock { () -> GroupProcess? in
            for (thread, list) in runs {
                if let index = list.firstIndex(where: { $0.id == runID && $0.isRunning }) {
                    runs[thread]![index].stopped = true
                }
            }
            return processes[runID]
        }
        process?.stop()
    }

    /// Stops every action of every project, as the app quits.
    public static func stopEverything() {
        GroupProcess.stopEverything()
    }

    /// Stops everything running in a thread, as when it is resolved.
    public func stopAll(in threadID: String) {
        for run in latest(in: threadID) where run.isRunning { stop(run.id) }
    }

    private func append(_ text: String, to runID: String) {
        lock.withLock {
            for (thread, list) in runs {
                guard let index = list.firstIndex(where: { $0.id == runID }) else { continue }
                var output = runs[thread]![index].output + text
                if output.count > Self.outputLimit { output = String(output.suffix(Self.outputLimit)) }
                runs[thread]![index].output = output
                return
            }
        }
    }

    /// The exit status, or nil when the command could not start.
    private func execute(_ action: ProjectAction, folder: String, environment extra: [String: String], runID: String) async -> Int32? {
        let shell = Self.shell
        let process: GroupProcess
        do {
            // A login shell, so the person's PATH applies (nvm, Homebrew...).
            process = try GroupProcess(
                executable: shell,
                arguments: ["-lc", Self.script(action.command, in: folder)],
                environment: Self.environment(extra, longRunning: action.isLongRunning)
            ) { [weak self] data in
                self?.append(String(decoding: data, as: UTF8.self), to: runID)
            }
        } catch {
            append("Could not start \(shell): \(error)\n", to: runID)
            return nil
        }
        let stoppedEarly = lock.withLock { () -> Bool in
            processes[runID] = process
            return runs.values.contains { $0.contains { $0.id == runID && $0.stopped } }
        }
        if stoppedEarly { process.stop() }

        let timer = (action.isLongRunning ? nil : Self.timeout).map { seconds in
            Task.detached { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                guard !Task.isCancelled else { return }
                self?.append("\n[OpenConvoy stopped it after \(ActionRun.duration(seconds)).]\n", to: runID)
                process.stop()
            }
        }
        defer { timer?.cancel() }
        return await process.wait()
    }

    /// The command as the shell runs it, in the folder it belongs to. The
    /// folder is set here rather than on the process because a login
    /// shell's profile may change directory.
    static func script(_ command: String, in folder: String) -> String {
        "cd \(quoted(folder)) || exit 1\n" + command
    }

    /// A string as one shell word.
    static func quoted(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// The person's own shell, so their PATH (nvm, Homebrew, mise...) applies.
    static var shell: String {
        let candidates = [ProcessInfo.processInfo.environment["SHELL"], "/bin/zsh", "/bin/bash", "/bin/sh"]
        return candidates.compactMap { $0 }.first { FileManager.default.isExecutableFile(atPath: $0) } ?? "/bin/sh"
    }

    static func environment(_ extra: [String: String], longRunning: Bool = false) -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        let path = (environment["PATH"] ?? "").split(separator: ":").map(String.init)
        let more = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]
        environment["PATH"] = (path + more.filter { !path.contains($0) }).joined(separator: ":")
        environment["OPENCONVOY"] = "1"
        environment["MESHVY"] = "1"
        // Tests and linters then don't wait for input or start watching;
        // a dev server is left to watch.
        if !longRunning { environment["CI"] = environment["CI"] ?? "1" }
        environment["NO_COLOR"] = "1"
        environment["FORCE_COLOR"] = "0"
        environment["GIT_TERMINAL_PROMPT"] = "0"
        environment.merge(extra) { _, new in new }
        return environment
    }
}
