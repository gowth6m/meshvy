import Foundation
import Testing
import ProcessKit

@testable import ProjectKit

@Suite("Project files: one per conversation, backups, errors")
struct StorageTests {
    static let claude = ModelChoice.api(.anthropic, "claude-opus-5-5")

    func project(threads: [String] = ["t-one", "t-two"]) -> ProjectState {
        var state = ProjectState(settings: ProjectSettings(name: "Shop", coordinatorModel: Self.claude, threadModel: Self.claude))
        state.threads = threads.map { Conversation(id: $0, title: $0, model: Self.claude) }
        state.coordinator.messages = [ChatMessage(author: .person, text: "Hello")]
        return state
    }

    func store() -> ProjectStore {
        ProjectStore(url: URL(fileURLWithPath: temporaryFolder() + "/project.json"))
    }

    func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    @Test("each conversation gets its own file, and the project loads back the same")
    func split() throws {
        let store = store()
        let state = project()
        try store.save(state)
        #expect(exists(store.conversationURL("coordinator")))
        #expect(exists(store.conversationURL("t-one")))
        #expect(exists(store.conversationURL("t-two")))
        let head = try String(contentsOf: store.url, encoding: .utf8)
        #expect(!head.contains("Hello"))
        #expect(try store.load() == state)
        #expect(try ProjectStore(url: store.url).load() == state)
    }

    @Test("a save writes only the conversations that changed")
    func onlyChanged() throws {
        let store = store()
        var state = project()
        try store.save(state)
        let sentinel = Data(#"{"untouched":true}"#.utf8)
        try sentinel.write(to: store.conversationURL("t-two"))
        state.update("t-one") { $0.messages.append(ChatMessage(author: .person, text: "More")) }
        try store.save(state)
        #expect(FileManager.default.contents(atPath: store.conversationURL("t-two").path) == sentinel)
        #expect(try String(contentsOf: store.conversationURL("t-one"), encoding: .utf8).contains("More"))
    }

    @Test("a project saved as one file by 2.1 loads, and is split at its next save")
    func oneFileLoads() throws {
        let store = store()
        let state = project()
        try FileManager.default.createDirectory(at: store.folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(state).write(to: store.url)
        #expect(try store.load() == state)
        try store.save(state)
        #expect(exists(store.conversationURL("t-one")))
        #expect(try ProjectStore(url: store.url).load() == state)
    }

    @Test("a damaged file is read from its backup")
    func backup() throws {
        let store = store()
        var state = project()
        try store.save(state)
        state.update("t-one") { $0.title = "Renamed" }
        state.settings.name = "Shop 2"
        try store.save(state)
        try Data("{ not json".utf8).write(to: store.url)
        try Data("".utf8).write(to: store.conversationURL("t-one"))
        let loaded = try ProjectStore(url: store.url).load()
        // The backups are the versions before the last save.
        #expect(loaded.settings.name == "Shop")
        #expect(loaded.conversation("t-one")?.title == "t-one")
        #expect(loaded.threads.count == 2)
    }

    @Test("a project that can't be read is reported and left alone")
    func reportsDamaged() throws {
        let root = temporaryFolder()
        let library = ProjectLibrary(directory: URL(fileURLWithPath: root))
        try library.save(project())
        let broken = library.folder("p-broken")
        try FileManager.default.createDirectory(at: broken, withIntermediateDirectories: true)
        let junk = Data("{ not json".utf8)
        try junk.write(to: broken.appendingPathComponent("project.json"))
        let (projects, problems) = library.loadReporting()
        #expect(projects.count == 1)
        #expect(problems.map(\.id) == ["p-broken"])
        #expect(problems.first?.reason.contains("can't be read") == true)
        #expect(FileManager.default.contents(atPath: broken.appendingPathComponent("project.json").path) == junk)
    }

    @Test("a thread that is gone has its files removed")
    func removesGone() throws {
        let store = store()
        try store.save(project())
        try store.save(project())
        try store.save(project(threads: ["t-one"]))
        #expect(!exists(store.conversationURL("t-two")))
        #expect(!exists(ProjectStore.backupURL(store.conversationURL("t-two"))))
        #expect(try store.load().threads.map(\.id) == ["t-one"])
    }

    @Test("a failed save is reported, and cleared once saving works again")
    func saveError() async throws {
        let folder = temporaryFolder()
        // A file where the conversations folder should be.
        try Data().write(to: URL(fileURLWithPath: folder + "/conversations"))
        let store = ProjectStore(url: URL(fileURLWithPath: folder + "/project.json"))
        let engine = ProjectEngine(
            state: project(threads: []),
            runtimes: ScriptedRuntimes(clients: [Self.claude.spec: ScriptedClient { _ in .assistant("Hi.") }]),
            memory: MemoryStore(folder: temporaryFolder()),
            store: store
        )
        await engine.personSays("Hello")
        await engine.waitUntilIdle()
        #expect(await engine.saveError != nil)

        try FileManager.default.removeItem(atPath: folder + "/conversations")
        await engine.personSays("Again")
        await engine.waitUntilIdle()
        #expect(await engine.saveError == nil)
        #expect(try store.load().coordinator.messages.contains { $0.text == "Again" })
    }
}

@Suite("Memory files: safe writes and history")
struct MemorySafetyTests {
    @Test("a write with an old version is refused with the current text")
    func versions() throws {
        let memory = MemoryStore(folder: temporaryFolder())
        try memory.write("notes.md", "one", ifVersion: MemoryStore.noFile)
        #expect(throws: ToolInputError.self) { try memory.write("notes.md", "again", ifVersion: MemoryStore.noFile) }
        let read = MemoryStore.version(of: try memory.read("notes.md"))
        try memory.write("notes.md", "two", ifVersion: read)
        do {
            try memory.write("notes.md", "three", ifVersion: read)
            Issue.record("a stale version was accepted")
        } catch let error as ToolInputError {
            #expect(error.message.contains("changed since you read it"))
            #expect(error.message.hasSuffix("two"))
        }
        try memory.write("notes.md", "four")
        #expect(try memory.read("notes.md") == "four")
    }

    @Test("memory_read gives the version and memory_write checks it")
    func tools() async throws {
        let memory = MemoryStore(folder: temporaryFolder())
        try memory.write("notes.md", "old")
        let version = MemoryStore.version(of: "old")
        let client = ScriptedClient { request in
            switch request.lastResults.count {
            case _ where !request.afterTool: return call("memory_read", ["path": "notes.md"])
            default:
                if request.lastResults.last?.contains("[version \(version)") == true {
                    return call("memory_write", ["path": "notes.md", "content": "new", "if_version": .string(version)])
                }
                return .assistant("")
            }
        }
        let claude = StorageTests.claude
        let engine = ProjectEngine(
            state: ProjectState(settings: ProjectSettings(name: "Shop", coordinatorModel: claude, threadModel: claude)),
            runtimes: ScriptedRuntimes(clients: [claude.spec: client]),
            memory: memory
        )
        await engine.personSays("Update the notes")
        await engine.waitUntilIdle()
        #expect(try memory.read("notes.md") == "new")
    }

    @Test("each change is kept in the memory folder's git history")
    func history() async throws {
        guard FileManager.default.isExecutableFile(atPath: Shell.gitPath) else { return }
        let memory = MemoryStore(folder: temporaryFolder())
        try memory.write("notes.md", "one")
        await memory.recordHistory("First")
        try memory.write("notes.md", "two")
        await memory.recordHistory("Second")
        await memory.recordHistory("Nothing changed")
        let log = await Shell.runAsync(Shell.gitPath, ["log", "--format=%s"], cwd: memory.folder, timeout: 10)
        #expect(log.lines == ["Second", "First"])
        #expect(!memory.list().contains(".git"))
    }
}
