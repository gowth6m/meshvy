import Foundation
import Testing

@testable import ProjectKit

@Suite("Workspace tools")
struct WorkspaceToolsTests {
    @Test("paths can't leave the folder")
    func confined() async {
        let tools = WorkspaceTools(root: temporaryFolder(), allowCommands: false)
        let output = await tools.execute("read_file", ["path": "../../etc/passwd"])
        #expect(output.isError)
        #expect(output.text.contains("outside your folder"))
        let absolute = await tools.execute("write_file", ["path": "/tmp/elsewhere.txt", "content": "x"])
        #expect(absolute.isError)
    }

    @Test("write, read with line numbers, edit once and refuse an ambiguous edit")
    func files() async {
        let tools = WorkspaceTools(root: temporaryFolder(), allowCommands: false)
        #expect(await !tools.execute("write_file", ["path": "src/a.txt", "content": "one\ntwo\ntwo"]).isError)
        #expect(await tools.execute("read_file", ["path": "src/a.txt", "offset": 2, "limit": 1]).text == "2\ttwo\n(1 more lines)")
        #expect(await tools.execute("edit_file", ["path": "src/a.txt", "old_text": "two", "new_text": "2"]).isError)
        #expect(await !tools.execute("edit_file", ["path": "src/a.txt", "old_text": "one", "new_text": "1"]).isError)
        #expect(await !tools.execute("edit_file", ["path": "src/a.txt", "old_text": "two", "new_text": "2", "replace_all": true]).isError)
        #expect(await tools.execute("read_file", ["path": "src/a.txt"]).text == "1\t1\n2\t2\n3\t2")
        #expect(await tools.execute("list_files", [:]).text == "src\nsrc/a.txt")
        #expect(await tools.execute("search", ["pattern": "^1$"]).text == "src/a.txt:1:1")
    }

    @Test("commands run in the folder, and only when allowed")
    func commands() async {
        let root = temporaryFolder()
        let allowed = WorkspaceTools(root: root, allowCommands: true)
        let output = await allowed.execute("run_command", ["command": "pwd; exit 2"])
        #expect(output.isError)
        #expect(output.text.contains("exit 2"))
        #expect(output.text.contains((root as NSString).lastPathComponent))

        let denied = WorkspaceTools(root: root, allowCommands: false)
        #expect(!denied.specs().contains { $0.name == "run_command" })
        #expect(await denied.execute("run_command", ["command": "true"]).isError)
    }
}
