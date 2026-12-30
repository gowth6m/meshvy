import Foundation
import Testing

@testable import ProcessKit

@Suite("Shell", .serialized)
struct ShellTests {
    @Test("captures stdout and a zero status")
    func stdout() {
        let result = Shell.run("/bin/echo", ["hello"], cwd: nil)
        #expect(result.ok)
        #expect(result.status == 0)
        #expect(result.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "hello")
        #expect(!result.timedOut)
    }

    @Test("splits stdout into non-empty lines")
    func lines() {
        let result = Shell.run("/bin/sh", ["-c", "printf 'a\\n\\nb\\n'"], cwd: nil)
        #expect(result.lines == ["a", "b"])
    }

    @Test("a non-zero exit is not ok, and stderr is kept separate")
    func failure() {
        let result = Shell.run("/bin/sh", ["-c", "echo boom >&2; exit 3"], cwd: nil)
        #expect(!result.ok)
        #expect(result.status == 3)
        #expect(result.stderr.contains("boom"))
        #expect(result.stdout.isEmpty)
    }

    @Test("runs in the directory it was given")
    func cwd() throws {
        // Compared after resolving both sides: /var is a symlink to /private/var,
        // so `pwd` reports a different spelling of the same directory.
        let directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("openconvoy-cwd-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let result = Shell.run("/bin/pwd", [], cwd: directory.path)
        let reported = URL(fileURLWithPath: result.stdout.trimmingCharacters(in: .whitespacesAndNewlines))
        #expect(reported.resolvingSymlinksInPath().path == directory.resolvingSymlinksInPath().path)
    }

    // A git call against a wedged repository used to hang the status refresh.
    @Test("a process that overruns its timeout is killed and reported")
    func timesOut() {
        let result = Shell.run("/bin/sleep", ["5"], cwd: nil, timeout: 0.3)
        #expect(result.timedOut)
        #expect(!result.ok)
    }

    @Test("an executable that is not there fails instead of trapping")
    func missingExecutable() {
        #expect(!Shell.run("/nonexistent/binary", [], cwd: nil).ok)
    }

    @Test("git resolves to something executable")
    func gitPath() {
        #expect(FileManager.default.isExecutableFile(atPath: Shell.gitPath))
    }
}

@Suite("Shell.runAsync")
struct ShellAsyncTests {
    @Test("captures both streams and the status")
    func output() async {
        let result = await Shell.runAsync("/bin/sh", ["-c", "echo out; echo err >&2; exit 4"], cwd: nil)
        #expect(result.status == 4)
        #expect(result.stdout == "out\n")
        #expect(result.stderr == "err\n")
        #expect(!result.timedOut)
    }

    @Test("stdin is empty, so a command that reads it ends")
    func stdin() async {
        let result = await Shell.runAsync("/bin/cat", [], cwd: nil, timeout: 10)
        #expect(result.ok)
        #expect(!result.timedOut)
    }

    @Test("a command past its timeout is stopped")
    func timeout() async {
        let result = await Shell.runAsync("/bin/sh", ["-c", "sleep 30"], cwd: nil, timeout: 0.5)
        #expect(result.timedOut)
        #expect(!result.ok)
    }

    @Test("many at once finish, with no thread blocked waiting for them")
    func concurrent() async {
        let results = await withTaskGroup(of: Shell.Result.self) { group in
            for index in 0..<32 {
                group.addTask { await Shell.runAsync("/bin/sh", ["-c", "echo \(index)"], cwd: nil) }
            }
            return await group.reduce(into: []) { $0.append($1) }
        }
        #expect(results.count == 32)
        #expect(results.allSatisfy { $0.ok })
    }

    @Test("a missing executable fails instead of hanging")
    func missing() async {
        let result = await Shell.runAsync("/no/such/binary", [], cwd: nil)
        #expect(result.status == -1)
        #expect(!result.ok)
    }
}
