import Foundation
import Testing

@testable import ProjectKit
import ProcessKit

@Suite("Project actions (openconvoy.json)", .timeLimit(.minutes(1)))
struct ActionsTests {
    static let claude = ModelChoice.api(.anthropic, "claude-opus-5-5")

    @Test("shorthands come first, setup takes a string or a list, and a named action replaces a shorthand")
    func parse() throws {
        let file = """
        {
          "setup": "npm ci",
          "test": "npm test",
          "run": "npm run dev",
          "lint": "",
          "actions": [
            { "name": "Storybook", "command": "npm run storybook", "icon": "book" },
            { "name": "test", "command": "npm run test:all" }
          ]
        }
        """
        let actions = try ProjectActions.parse(Data(file.utf8))
        #expect(actions.setup == ["npm ci"])
        #expect(actions.actions.map(\.name) == ["Run", "Storybook", "test"])
        #expect(actions.actions.last?.command == "npm run test:all")
        #expect(actions.actions[1].symbol == "book")
        #expect(actions.actions[0].symbol == "play")
        #expect(actions.actions[0].isLongRunning)
        #expect(!actions.actions[2].isLongRunning)

        let list = try ProjectActions.parse(Data(#"{"setup": ["a", " ", "b"]}"#.utf8))
        #expect(list.setup == ["a", "b"])
    }

    @Test("a broken file says what is wrong")
    func errors() {
        for (file, words) in [
            ("{", "valid JSON"),
            ("[]", "one JSON object"),
            (#"{"setup": 3}"#, "setup must be"),
            (#"{"test": ["x"]}"#, "test must be"),
            (#"{"actions": [{"name": "X"}]}"#, "name and a command"),
        ] {
            do {
                _ = try ProjectActions.parse(Data(file.utf8))
                Issue.record("\(file) parsed")
            } catch {
                #expect(ProjectEngine.message(error).contains(words), "\(file)")
            }
        }
    }

    @Test("a thread with several repositories gets each one's actions, named after it")
    func sources() throws {
        let folder = temporaryFolder()
        let api = folder + "/api", web = folder + "/web", docs = folder + "/docs"
        for path in [api, web, docs] { try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true) }
        try #"{"test": "go test ./..."}"#.write(toFile: api + "/openconvoy.json", atomically: true, encoding: .utf8)
        try #"{"test": "npm test", "setup": "npm ci"}"#.write(toFile: web + "/openconvoy.json", atomically: true, encoding: .utf8)

        let sources = ProjectActions.sources(in: folder)
        #expect(sources.map(\.repository) == ["api", "web"])
        let actions = sources.flatMap { $0.actions?.actions ?? [] }
        #expect(actions.map(\.title) == ["api: Test", "web: Test"])
        #expect(actions.map(\.folder) == [api, web])
        #expect(Set(actions.map(\.id)).count == 2)

        // A file at the top wins over the ones below it.
        try #"{"lint": "make lint"}"#.write(toFile: folder + "/openconvoy.json", atomically: true, encoding: .utf8)
        #expect(ProjectActions.sources(in: folder).flatMap { $0.actions?.actions ?? [] }.map(\.title) == ["Lint"])
    }

    @Test("the starter file follows what the folder holds")
    func suggested() throws {
        let folder = temporaryFolder()
        try #"{"scripts": {"test": "vitest", "lint": "eslint .", "dev": "vite"}}"#
            .write(toFile: folder + "/package.json", atomically: true, encoding: .utf8)
        try "".write(toFile: folder + "/pnpm-lock.yaml", atomically: true, encoding: .utf8)
        try "A=1".write(toFile: folder + "/.env", atomically: true, encoding: .utf8)

        let text = ProjectActions.suggested(for: folder)
        let actions = try ProjectActions.parse(Data(text.utf8))
        #expect(actions.setup == ["pnpm install", "cp \"$OPENCONVOY_REPOSITORY/.env\" .env"])
        #expect(actions.actions.map(\.command) == ["pnpm test", "pnpm lint", "pnpm dev"])

        let empty = try ProjectActions.parse(Data(ProjectActions.suggested(for: temporaryFolder()).utf8))
        #expect(empty.isEmpty)
    }

    @Test("a run keeps its output and exit status, stderr included")
    func run() async throws {
        let runner = ActionRunner()
        let action = ProjectAction(name: "Test", command: "echo one; echo two >&2; printf \"$OPENCONVOY_X\"; exit 3")
        let run = await withCheckedContinuation { continuation in
            runner.start(action, in: "t_1", folder: temporaryFolder(), environment: ["OPENCONVOY_X": "three"]) {
                continuation.resume(returning: $0)
            }
        }
        #expect(run.status == 3)
        #expect(!run.succeeded)
        #expect(run.output.contains("one\ntwo\nthree"))
        #expect(run.summary.hasPrefix("Test failed (exit 3)"))
        #expect(runner.latest(in: "t_1").first?.id == run.id)
    }

    @Test("a dev server runs until stopped, and running it again replaces it")
    func stop() async throws {
        let runner = ActionRunner()
        let server = ProjectAction(name: "Run", command: "echo up; sleep 37")
        let first = runner.start(server, in: "t_1", folder: temporaryFolder())
        try await Task.sleep(nanoseconds: 300_000_000)
        #expect(runner.run(first.id)?.isRunning == true)

        let ended = Counter()
        let second = runner.start(server, in: "t_1", folder: temporaryFolder()) { _ in _ = ended.next() }
        try await waitFor { runner.run(first.id)?.isRunning == false }
        #expect(runner.run(first.id)?.stopped == true)
        #expect(runner.latest(in: "t_1").map(\.id) == [second.id])

        runner.stopAll(in: "t_1")
        try await waitFor { runner.run(second.id)?.isRunning == false }
        #expect(runner.run(second.id)?.summary.hasPrefix("Run stopped after") == true)
        #expect(runner.run(second.id)?.output.hasPrefix("up") == true)
        // What the command started is stopped too, not left running.
        try await Task.sleep(nanoseconds: 300_000_000)
        #expect(!(await Shell.runAsync("/bin/sh", ["-c", "ps ax -o command | grep -v grep | grep -q 'sleep 37'"], cwd: nil).ok))
    }

    @Test("a new worktree runs its setup before the thread's first turn")
    func setup() async throws {
        let repo = try await Self.repository(file: #"{"setup": ["echo ready > setup.txt", "test -n \"$OPENCONVOY_REPOSITORY\" && echo \"$OPENCONVOY_REPOSITORY\" > source.txt"], "test": "true"}"#)
        let sawSetup = Counter()
        let root = temporaryFolder() + "/threads"
        let thread = ScriptedClient { request in
            let folders = (try? FileManager.default.contentsOfDirectory(atPath: root)) ?? []
            if !request.afterTool, folders.contains(where: { FileManager.default.fileExists(atPath: root + "/\($0)/setup.txt") }) {
                _ = sawSetup.next()
            }
            return .assistant("")
        }
        let engine = Self.engine(repo: repo, thread: thread, root: root)
        let id = try await engine.personStartsThread("Fix the footer")
        await engine.waitUntilIdle()

        #expect(sawSetup.next() == 2, "the first turn ran after setup")
        let state = await engine.state
        let conversation = try #require(state.conversation(id))
        let folder = try #require(conversation.folder)
        let source = try String(contentsOfFile: folder + "/source.txt", encoding: .utf8)
        #expect(source.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix((repo as NSString).lastPathComponent))
        #expect(conversation.messages.contains { $0.text.hasPrefix("Setup ran 2 commands") })
        #expect(await engine.actions(in: id).map(\.name) == ["Test"])
    }

    @Test("a failed setup tells the thread, which starts anyway")
    func failedSetup() async throws {
        let repo = try await Self.repository(file: #"{"setup": ["echo missing-tool; exit 7", "echo never > never.txt"]}"#)
        let thread = ScriptedClient { _ in .assistant("") }
        let engine = Self.engine(repo: repo, thread: thread)
        let id = try await engine.personStartsThread("Fix the footer")
        await engine.waitUntilIdle()

        let input = thread.requests.first?.messages.first?.text ?? ""
        #expect(input.contains("[setup]"))
        #expect(input.contains("missing-tool"))
        let conversation = try #require(await engine.state.conversation(id))
        #expect(conversation.messages.contains { $0.text.contains("Setup failed: `echo missing-tool; exit 7` exited with 7") })
        #expect(!FileManager.default.fileExists(atPath: (conversation.folder ?? "") + "/never.txt"))
    }

    @Test("an action the person runs leaves a note in the thread")
    func runActionNote() async throws {
        let repo = try await Self.repository(file: #"{"lint": "echo clean"}"#)
        let engine = Self.engine(repo: repo, thread: ScriptedClient { _ in .assistant("") })
        let id = try await engine.personStartsThread("Tidy up")
        await engine.waitUntilIdle()
        let lint = try #require(await engine.actions(in: id).first)
        let run = try #require(await engine.runAction(lint, in: id))
        try await waitFor { engine.actionRunner.run(run.id)?.isRunning == false }
        try await waitFor { await engine.state.conversation(id)?.messages.contains { $0.text.hasPrefix("Lint passed in") } == true }
        #expect(engine.actionRunner.run(run.id)?.output == "clean\n")
    }

    // MARK: - Helpers

    // Shell.runAsync, never the blocking Shell.run: tests run in parallel,
    // and blocking calls inside Swift concurrency can deadlock on macOS.
    static func repository(file: String) async throws -> String {
        let repo = temporaryFolder()
        try file.write(toFile: repo + "/openconvoy.json", atomically: true, encoding: .utf8)
        for arguments in [["init", "-q", "-b", "main"], ["add", "."],
                          ["-c", "user.email=a@b", "-c", "user.name=a", "-c", "commit.gpgsign=false", "commit", "-q", "-m", "start"]] {
            let result = await Shell.runAsync(Shell.gitPath, ["-C", repo] + arguments, cwd: nil, timeout: 20)
            guard result.ok else { throw ActionsFileError(message: result.stderr) }
        }
        return repo
    }

    static func engine(repo: String, thread: LLMClient, root: String = temporaryFolder() + "/threads") -> ProjectEngine {
        let settings = ProjectSettings(name: "Shop", folders: [repo], coordinatorModel: claude, threadModel: claude)
        return ProjectEngine(
            state: ProjectState(settings: settings),
            runtimes: ScriptedRuntimes(clients: [claude.spec: thread]),
            memory: MemoryStore(folder: temporaryFolder()),
            folders: WorktreeFolders(root: root)
        )
    }
}

func waitFor(_ condition: @escaping @Sendable () async -> Bool, timeout: TimeInterval = 10) async throws {
    let end = Date().addingTimeInterval(timeout)
    while !(await condition()) {
        if Date() > end { Issue.record("timed out waiting"); return }
        try await Task.sleep(nanoseconds: 50_000_000)
    }
}

@Suite("Project actions in the thread brief")
struct ActionsBriefTests {
    @Test("a thread's brief names the checks from openconvoy.json, not the dev server")
    func brief() throws {
        let folder = temporaryFolder()
        try #"{"test": "swift test", "run": "swift run"}"#.write(toFile: folder + "/openconvoy.json", atomically: true, encoding: .utf8)
        let line = Briefs.projectActions(in: folder)
        #expect(line.contains("Test: `swift test`"))
        #expect(!line.contains("swift run"))
        #expect(Briefs.projectActions(in: temporaryFolder()).isEmpty)
    }
}
