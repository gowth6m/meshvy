import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// A child process that leads its own process group, so stopping it stops
/// everything it started: `npm run dev` and the server under it, not just
/// the shell. Foundation's `Process` keeps children in the app's group, and
/// a shell can't be relied on for job control without a terminal.
///
/// stdout and stderr share one pipe so the output reads in order. Stdin is
/// empty. Signals start at their defaults, whatever the app blocks.
final class GroupProcess: @unchecked Sendable {
    let pid: pid_t

    private let lock = NSLock()
    private var ended = false

    /// Every process still running, for the app to stop as it quits.
    private static let liveLock = NSLock()
    nonisolated(unsafe) private static var live: [pid_t: GroupProcess] = [:]

    static func stopEverything() {
        let all = liveLock.withLock { Array(live.values) }
        for process in all {
            kill(-process.pid, SIGTERM)
        }
        // The app is going away: a short grace, then make sure.
        if !all.isEmpty { usleep(300_000) }
        for process in all where process.lock.withLock({ !process.ended }) {
            kill(-process.pid, SIGKILL)
        }
    }

    /// Starts `executable` with `arguments`. `output` gets bytes as they
    /// arrive, from a background thread.
    init(executable: String, arguments: [String], environment: [String: String],
         output: @escaping @Sendable (Data) -> Void) throws {
        var fds: [Int32] = [0, 0]
        guard pipe(&fds) == 0 else { throw GroupProcessError("could not make a pipe (errno \(errno))") }
        let (readEnd, writeEnd) = (fds[0], fds[1])

        #if canImport(Darwin)
        var actions: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
        #else
        var actions = posix_spawn_file_actions_t()
        var attributes = posix_spawnattr_t()
        #endif
        posix_spawn_file_actions_init(&actions)
        posix_spawnattr_init(&attributes)
        defer {
            posix_spawn_file_actions_destroy(&actions)
            posix_spawnattr_destroy(&attributes)
        }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&actions, writeEnd, 1)
        posix_spawn_file_actions_adddup2(&actions, writeEnd, 2)
        posix_spawn_file_actions_addclose(&actions, readEnd)
        posix_spawn_file_actions_addclose(&actions, writeEnd)

        var noSignals = sigset_t()
        sigemptyset(&noSignals)
        var defaults = sigset_t()
        sigemptyset(&defaults)
        for signal in [SIGTERM, SIGINT, SIGHUP, SIGPIPE, SIGQUIT] { sigaddset(&defaults, signal) }
        posix_spawnattr_setsigmask(&attributes, &noSignals)
        posix_spawnattr_setsigdefault(&attributes, &defaults)
        posix_spawnattr_setpgroup(&attributes, 0)
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF))

        let argv = ([executable] + arguments).map { strdup($0) } + [nil]
        let envp = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            argv.forEach { free($0) }
            envp.forEach { free($0) }
        }

        var pid: pid_t = 0
        let result = posix_spawn(&pid, executable, &actions, &attributes, argv, envp)
        close(writeEnd)
        guard result == 0 else {
            close(readEnd)
            throw GroupProcessError("could not start \(executable): \(String(cString: strerror(result)))")
        }
        self.pid = pid
        Self.liveLock.withLock { Self.live[pid] = self }

        // A plain thread, not the cooperative pool: read blocks.
        let reader = Thread { [readEnd] in
            var buffer = [UInt8](repeating: 0, count: 65_536)
            while true {
                let count = read(readEnd, &buffer, buffer.count)
                if count > 0 {
                    output(Data(buffer[0..<count]))
                } else if count < 0 && errno == EINTR {
                    continue
                } else {
                    break
                }
            }
            close(readEnd)
        }
        reader.start()
    }

    /// Waits for the process to exit and returns its status: the exit code,
    /// or 128 + the signal that ended it. Blocks a plain thread, never the
    /// caller's.
    func wait() async -> Int32 {
        let pid = self.pid
        let status: Int32 = await withCheckedContinuation { continuation in
            Thread {
                var status: Int32 = 0
                while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
                continuation.resume(returning: status)
            }.start()
        }
        lock.withLock { ended = true }
        Self.liveLock.withLock { Self.live[pid] = nil }
        // The output of the last moment is still in the pipe; give the
        // reader a moment, without waiting on a child that holds it open.
        try? await Task.sleep(nanoseconds: 150_000_000)
        let signal = status & 0x7f
        return signal == 0 ? (status >> 8) & 0xff : 128 + signal
    }

    /// Stops the whole group: SIGTERM, then SIGKILL if it is still there
    /// after `grace` seconds.
    func stop(grace: TimeInterval = 3) {
        guard lock.withLock({ !ended }) else { return }
        kill(-pid, SIGTERM)
        let pid = self.pid
        DispatchQueue.global().asyncAfter(deadline: .now() + grace) {
            // The group can outlive its leader, so this goes to the group
            // either way; a group that is gone just isn't found.
            kill(-pid, SIGKILL)
        }
    }
}

struct GroupProcessError: Error, CustomStringConvertible {
    var description: String
    init(_ description: String) { self.description = description }
}
