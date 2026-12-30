import Foundation
import Testing

@testable import ProjectKit
import ProcessKit

/// Runs git for a test, with signing off and a name set, whatever the
/// machine's own git config says. Async, because a blocking `Shell.run`
/// inside Swift concurrency can deadlock the macOS test runner.
@discardableResult
private func git(_ arguments: [String], in folder: String) async -> String {
    let result = await Shell.runAsync(Shell.gitPath, ["-C", folder, "-c", "commit.gpgsign=false",
                                                      "-c", "user.name=Test", "-c", "user.email=test@example.com"] + arguments,
                                      cwd: nil, timeout: 30)
    return result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
}

private func write(_ text: String, to path: String) {
    try? FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
    try? text.write(toFile: path, atomically: true, encoding: .utf8)
}

private func read(_ path: String) -> String? {
    try? String(contentsOfFile: path, encoding: .utf8)
}

private func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }

/// A repository with one commit, and a worktree of it on its own branch,
/// as a thread gets.
private func makeWorktree() async -> (repository: String, worktree: String) {
    let root = temporaryFolder()
    let repository = root + "/repo"
    let worktree = root + "/thread"
    try? FileManager.default.createDirectory(atPath: repository, withIntermediateDirectories: true)
    await git(["init", "-q", "-b", "main"], in: repository)
    write("one\n", to: repository + "/a.txt")
    write("keep\n", to: repository + "/keep.txt")
    write("*.log\n", to: repository + "/.gitignore")
    await git(["add", "-A"], in: repository)
    await git(["commit", "-qm", "base"], in: repository)
    await git(["worktree", "add", "-q", "-b", "openconvoy/thread", worktree, "HEAD"], in: repository)
    return (repository, worktree)
}

/// Hands every thread the same prepared folder.
private struct FixedFolder: ThreadFolderProvider {
    var path: String
    func folder(forThread id: String, title: String, settings: ProjectSettings) async throws -> String? { path }
}

@Suite("Turn checkpoints")
struct CheckpointTests {
    static let claude = ModelChoice.api(.anthropic, "claude-opus-5-5")

    @Test("a snapshot puts back changed, deleted and new files, leaves ignored ones, and undoes unpushed commits")
    func snapshotRoundTrip() async throws {
        let (repository, worktree) = await makeWorktree()
        let base = await git(["rev-parse", "HEAD"], in: worktree)
        // Work in progress when the turn starts.
        write("one\ndirty\n", to: worktree + "/a.txt")
        write("new\n", to: worktree + "/untracked.txt")
        write("ignored\n", to: worktree + "/build.log")

        let service = GitCheckpoints()
        let snapshots = try await service.capture(folder: worktree, conversation: "t_1", turn: 1)
        let snapshot = try #require(snapshots.first)
        #expect(snapshots.count == 1)
        #expect(snapshot.head == base)
        #expect(snapshot.ref == "refs/openconvoy/checkpoints/t_1/1")
        // Nothing the person sees changed: no branch, same status.
        #expect(await git(["branch", "--list"], in: repository).contains("checkpoint") == false)
        #expect(await git(["rev-parse", "refs/openconvoy/checkpoints/t_1/1"], in: repository) == snapshot.commit)
        #expect(await git(["status", "--porcelain"], in: worktree).contains("?? untracked.txt"))

        // The turn edits, deletes, adds and commits.
        write("one\ndirty\nmore\n", to: worktree + "/a.txt")
        try FileManager.default.removeItem(atPath: worktree + "/keep.txt")
        write("z\n", to: worktree + "/dir/z.txt")
        await git(["add", "-A"], in: worktree)
        await git(["commit", "-qm", "turn"], in: worktree)
        write("after\n", to: worktree + "/after.txt")
        write("ignored too\n", to: worktree + "/later.log")

        try await service.restore(snapshots)

        #expect(read(worktree + "/a.txt") == "one\ndirty\n")
        #expect(read(worktree + "/keep.txt") == "keep\n")
        #expect(read(worktree + "/untracked.txt") == "new\n")
        #expect(!exists(worktree + "/dir/z.txt"))
        #expect(!exists(worktree + "/after.txt"))
        #expect(read(worktree + "/build.log") == "ignored\n")
        #expect(read(worktree + "/later.log") == "ignored too\n")
        #expect(await git(["rev-parse", "HEAD"], in: worktree) == base)

        await service.discard(snapshots)
        #expect(await git(["for-each-ref", "refs/openconvoy"], in: repository).isEmpty)
    }

    @Test("pushed commits stay; only the files go back")
    func pushedCommitsStay() async throws {
        let (repository, worktree) = await makeWorktree()
        let remote = temporaryFolder() + "/remote.git"
        await git(["init", "-q", "--bare", remote], in: repository)
        await git(["remote", "add", "origin", remote], in: repository)

        let service = GitCheckpoints()
        let snapshots = try await service.capture(folder: worktree, conversation: "t_2", turn: 1)
        write("two\n", to: worktree + "/a.txt")
        await git(["commit", "-qam", "turn"], in: worktree)
        await git(["push", "-q", "origin", "openconvoy/thread"], in: worktree)
        let pushed = await git(["rev-parse", "HEAD"], in: worktree)

        try await service.restore(snapshots)
        #expect(read(worktree + "/a.txt") == "one\n")
        #expect(await git(["rev-parse", "HEAD"], in: worktree) == pushed)
    }

    @Test("a folder holding several repositories gets a snapshot of each; a plain folder gets none")
    func folders() async throws {
        let root = temporaryFolder()
        for name in ["api", "web"] {
            let path = root + "/" + name
            try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
            await git(["init", "-q"], in: path)
            write("x\n", to: path + "/x.txt")
        }
        let snapshots = try await GitCheckpoints().capture(folder: root, conversation: "t_3", turn: 2)
        #expect(snapshots.map { ($0.repository as NSString).lastPathComponent } == ["api", "web"])
        // A repository with no commits yet still gets one, with no HEAD.
        #expect(snapshots.allSatisfy { snapshot in snapshot.head == nil })
        #expect(try await GitCheckpoints().capture(folder: temporaryFolder(), conversation: "t_3", turn: 1).isEmpty)
    }

    func engine(_ client: LLMClient, threadFolder: String?, projectFolder: String = temporaryFolder()) -> ProjectEngine {
        let settings = ProjectSettings(name: "Shop", folders: [projectFolder], coordinatorModel: Self.claude, threadModel: Self.claude)
        return ProjectEngine(
            state: ProjectState(settings: settings),
            runtimes: ScriptedRuntimes(clients: [Self.claude.spec: client]),
            memory: MemoryStore(folder: temporaryFolder()),
            folders: threadFolder.map { FixedFolder(path: $0) } ?? SharedFolder(),
            checkpoints: GitCheckpoints()
        )
    }

    @Test("editing an earlier message rewinds the chat, the model's history and the thread's files")
    func editAndResend() async throws {
        let (_, worktree) = await makeWorktree()
        let client = ScriptedClient { request in .assistant("Answered: \(request.lastWake.suffix(20))") }
        let engine = engine(client, threadFolder: worktree)

        let thread = try await engine.personStartsThread("Add a readme", title: "Readme")
        await engine.waitUntilIdle()
        write("first turn\n", to: worktree + "/README.md")

        await engine.personSays("Now add a license", in: thread)
        await engine.waitUntilIdle()
        write("second turn\n", to: worktree + "/LICENSE")

        var conversation = try #require(await engine.state.conversation(thread))
        #expect(conversation.checkpoints.map(\.turn) == [1, 2])
        #expect(conversation.checkpoints.allSatisfy { $0.hasFiles })
        let second = try #require(conversation.messages.first { $0.text == "Now add a license" })
        let transcriptBefore = try #require(conversation.checkpoint(for: second.id)).transcriptCount

        let restored = try await engine.editAndResend(second.id, in: thread, text: "Now add an MIT license")
        #expect(restored)
        // Files as they were when the second message was sent.
        #expect(read(worktree + "/README.md") == "first turn\n")
        #expect(!exists(worktree + "/LICENSE"))
        await engine.waitUntilIdle()

        conversation = try #require(await engine.state.conversation(thread))
        let texts = conversation.messages.filter { $0.kind == .text }.map(\.text)
        #expect(texts.count == 4)
        #expect(texts[0] == "Add a readme")
        #expect(texts[2] == "Now add an MIT license")
        #expect(!texts.contains("Now add a license"))
        // The model saw the first exchange, then the notice and the new text,
        // and not the turn that was taken back.
        let last = try #require(client.requests.last { $0.system.contains("You are a thread") })
        #expect(last.messages.count == transcriptBefore + 1)
        #expect(last.lastWake.contains("edited one of their earlier messages"))
        #expect(last.lastWake.contains("Now add an MIT license"))
        #expect(!last.messages.contains { $0.text.contains("Now add a license") })
        // The rewound turn's checkpoint was replaced by the new one.
        #expect(conversation.checkpoints.map(\.turn) == [1, 2])
    }

    @Test("the files can be kept as they are, and the model is told so")
    func keepFiles() async throws {
        let (_, worktree) = await makeWorktree()
        let client = ScriptedClient { _ in .assistant("ok") }
        let engine = engine(client, threadFolder: worktree)
        let thread = try await engine.personStartsThread("Add a readme", title: "Readme")
        await engine.waitUntilIdle()
        write("kept\n", to: worktree + "/README.md")

        let first = try #require(await engine.state.conversation(thread)?.messages.first)
        let restored = try await engine.editAndResend(first.id, in: thread, text: "Add a short readme", rollBackFiles: false)
        await engine.waitUntilIdle()
        #expect(!restored)
        #expect(read(worktree + "/README.md") == "kept\n")
        #expect(client.requests.last { $0.system.contains("You are a thread") }?.lastWake.contains("keep the files as they are now") == true)
        #expect(await engine.state.conversation(thread)?.messages.first?.text == "Add a short readme")
    }

    @Test("a thread working in the project's shared folder gets no file snapshots, but its chat still rewinds")
    func sharedFolder() async throws {
        let (_, worktree) = await makeWorktree()
        let client = ScriptedClient { _ in .assistant("ok") }
        let engine = engine(client, threadFolder: nil, projectFolder: worktree)
        let thread = try await engine.personStartsThread("Look around", title: "Look")
        await engine.waitUntilIdle()
        let conversation = try #require(await engine.state.conversation(thread))
        #expect(conversation.checkpoints.count == 1)
        #expect(conversation.checkpoints.first?.hasFiles == false)

        let first = try #require(conversation.messages.first)
        #expect(try await engine.editAndResend(first.id, in: thread, text: "Look around again") == false)
        await engine.waitUntilIdle()
        #expect(await engine.state.conversation(thread)?.messages.first?.text == "Look around again")
    }

    @Test("a message can't be edited while its conversation is busy")
    func busy() async throws {
        let client = GatedClient()
        let engine = engine(client, threadFolder: nil)
        await engine.personSays("hello")
        for _ in 0..<200 where !client.started { try? await Task.sleep(nanoseconds: 10_000_000) }
        let first = try #require(await engine.state.coordinator.messages.first)
        await #expect(throws: ToolInputError.self) {
            try await engine.editAndResend(first.id, in: Conversation.coordinatorID, text: "hi")
        }
        client.release()
        await engine.waitUntilIdle()
    }

    @Test("a session that can't be cut back is retold to the model")
    func recap() {
        let messages = [
            ChatMessage(at: Date(), author: .person, text: "Fix the login"),
            ChatMessage(at: Date(), author: Author(kind: .thread), text: "Fixed it."),
        ]
        let recap = ProjectEngine.recap(messages) ?? ""
        #expect(recap.contains("<person>\nFix the login\n</person>"))
        #expect(recap.contains("<you>\nFixed it.\n</you>"))
        #expect(ProjectEngine.recap([]) == nil)
    }
}
