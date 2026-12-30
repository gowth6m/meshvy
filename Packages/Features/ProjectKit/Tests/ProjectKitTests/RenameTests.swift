import Foundation
import Testing

@testable import ProjectKit

/// Meshvy was renamed OpenConvoy: what a copy from before the rename left
/// behind still works.
@Suite("Rename from Meshvy", .timeLimit(.minutes(1)))
struct RenameTests {
    @Test("Meshvy's folders move to OpenConvoy's names once, with a symlink at each old path")
    func folders() throws {
        let home = URL(fileURLWithPath: temporaryFolder())
        let files = FileManager.default
        let oldProjects = home.appendingPathComponent("Library/Application Support/Meshvy/Projects/p1")
        try files.createDirectory(at: oldProjects, withIntermediateDirectories: true)
        try "{}".write(to: oldProjects.appendingPathComponent("project.json"), atomically: true, encoding: .utf8)
        let oldWorktree = home.appendingPathComponent(".meshvy/projects/p1/threads/t1")
        try files.createDirectory(at: oldWorktree, withIntermediateDirectories: true)

        let moved = LegacyFolders.migrate(home: home)
        #expect(moved.map(\.lastPathComponent).sorted() == [".openconvoy", "OpenConvoy"])

        let newProject = home.appendingPathComponent("Library/Application Support/OpenConvoy/Projects/p1/project.json")
        #expect(files.fileExists(atPath: newProject.path))
        #expect(files.fileExists(atPath: home.appendingPathComponent(".openconvoy/projects/p1/threads/t1").path))
        // A path saved before the rename still reaches the moved folder.
        #expect(files.fileExists(atPath: oldWorktree.path))
        #expect((try? files.destinationOfSymbolicLink(atPath: home.appendingPathComponent(".meshvy").path)) != nil)

        // The second launch has nothing left to move.
        #expect(LegacyFolders.migrate(home: home).isEmpty)
    }

    @Test("nothing moves when OpenConvoy's folder already exists")
    func keepsExisting() throws {
        let home = URL(fileURLWithPath: temporaryFolder())
        let files = FileManager.default
        try files.createDirectory(at: home.appendingPathComponent(".meshvy"), withIntermediateDirectories: true)
        try files.createDirectory(at: home.appendingPathComponent(".openconvoy"), withIntermediateDirectories: true)
        #expect(LegacyFolders.migrate(home: home).isEmpty)
        #expect((try? files.destinationOfSymbolicLink(atPath: home.appendingPathComponent(".meshvy").path)) == nil)
    }

    @Test("openconvoy.json wins, and a meshvy.json is read when it is the only one")
    func actionsFile() throws {
        let folder = temporaryFolder()
        #expect(ProjectActions.path(in: folder).hasSuffix("/openconvoy.json"))
        try #"{"test": "make old"}"#.write(toFile: folder + "/meshvy.json", atomically: true, encoding: .utf8)
        #expect(try ProjectActions.load(in: folder)?.actions.map(\.command) == ["make old"])
        try #"{"test": "make new"}"#.write(toFile: folder + "/openconvoy.json", atomically: true, encoding: .utf8)
        #expect(try ProjectActions.load(in: folder)?.actions.map(\.command) == ["make new"])
    }

    @Test("a Grok config's old meshvy table is replaced, not kept beside the new one")
    func grokTable() {
        let existing = "[mcp_servers.meshvy]\ncommand = \"old\"\nargs = []\n\n[mcp_servers.mine]\ncommand = \"x\"\n"
        let updated = GrokBuildRuntime.config(existing, server: ["command": "/x", "args": []])
        #expect(!updated.contains("[mcp_servers.meshvy]"))
        #expect(updated.contains("[mcp_servers.openconvoy]"))
        #expect(updated.contains("[mcp_servers.mine]"))
    }
}
