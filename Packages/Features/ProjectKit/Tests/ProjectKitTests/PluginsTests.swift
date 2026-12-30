import Foundation
import Testing

@testable import ProjectKit

@Suite("Plugins page")
struct PluginsTests {
    @Test("Every project tool and workspace tool sits in exactly one group")
    func builtInGroups() {
        let groups = Plugins.builtIn()
        let shown = groups.flatMap(\.tools)
        #expect(Set(shown).count == shown.count)
        let expected = Set(ProjectTools.specs(for: .coordinator).map(\.name))
            .union(ProjectTools.specs(for: .thread).map(\.name))
            .union(WorkspaceTools.names)
        #expect(Set(shown) == expected)
        #expect(groups.first?.name == "Conversation")
    }

    @Test("Claude Code's user servers are read from ~/.claude.json, OpenConvoy's own left out")
    func claudeServers() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("plugins-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: home + "/.codex", withIntermediateDirectories: true)
        try Data(#"{"mcpServers":{"github":{"command":"npx","args":["-y","@acme/github-mcp"]},"linear":{"type":"http","url":"https://mcp.linear.app/mcp"},"openconvoy":{"command":"/x"}}}"#.utf8)
            .write(to: URL(fileURLWithPath: home + "/.claude.json"))
        try Data("""
        model = "gpt-6"

        [mcp_servers.sentry]
        command = "npx"
        args = ["-y", "sentry-mcp"]

        [mcp_servers.sentry.env]
        TOKEN = "x"

        [mcp_servers."docs"]
        url = "https://docs.example.com/mcp"
        """.utf8).write(to: URL(fileURLWithPath: home + "/.codex/config.toml"))

        let servers = Plugins.servers(home: home)
        #expect(servers.map(\.name) == ["github", "linear", "docs", "sentry"])
        #expect(servers[0].target == "npx -y @acme/github-mcp")
        #expect(servers[1].target == "https://mcp.linear.app/mcp")
        #expect(servers[2].runtime == .codex)
        #expect(servers[3].target == "npx -y sentry-mcp")
        #expect(Plugins.servers(home: home + "/missing").isEmpty)
    }
}
