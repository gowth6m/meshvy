import AppKit
import DesignSystem
import ProjectKit
import SwiftUI

/// Settings ▸ Other apps: the switch that lets apps such as Claude Desktop,
/// Claude Code or Cursor start OpenConvoy threads over MCP, and what to paste
/// into each one to connect it.
struct OtherAppsPage: View {
    var model: ProjectsModel

    var body: some View {
        Page {
            PageHeader(title: "Other apps", subtitle: "Let Claude Desktop, Claude Code, Cursor or any app that speaks MCP hand work to OpenConvoy: list your projects, start a thread, and check how it's going.")

            ToggleRow(
                title: "Let other apps start threads",
                detail: "Apps you connect can start threads and message them as you. Those threads run like the ones you start, on the project's thread model. Only apps running as you on this Mac can connect.",
                isOn: Binding(get: { model.allowsOtherApps }, set: { model.setAllowsOtherApps($0) })
            )
            if let error = model.otherAppsError {
                Text(error).font(Theme.ui(12)).foregroundStyle(Theme.accent)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider().overlay(Theme.hairline)

            VStack(alignment: .leading, spacing: 12) {
                GroupTitle(title: "Connect an app", detail: "Add OpenConvoy as an MCP server in the app. It starts OpenConvoy's own binary, which passes each call to this window, so keep OpenConvoy open.")
                Snippet(title: "Claude Code", text: "claude mcp add --scope user openconvoy -- \(shellCommand)")
                Snippet(title: "Codex", text: "codex mcp add openconvoy -- \(shellCommand)")
                Snippet(title: "Claude Desktop, Cursor and others (JSON)", text: jsonConfig)
            }

            Divider().overlay(Theme.hairline)

            VStack(alignment: .leading, spacing: 8) {
                GroupTitle(title: "What they can do")
                ForEach(ExternalAPI.specs, id: \.name) { spec in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(spec.name).font(Theme.mono(11.5)).foregroundStyle(Theme.textPrimary)
                            .frame(width: 120, alignment: .leading)
                        Text(spec.description.components(separatedBy: ". ").first.map { $0.hasSuffix(".") ? $0 : $0 + "." } ?? "")
                            .font(Theme.ui(12)).foregroundStyle(Theme.textTertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    private var shellCommand: String {
        let (command, arguments) = model.otherAppsCommand
        let quoted = command.contains(" ") ? "'\(command)'" : command
        return ([quoted] + arguments).joined(separator: " ")
    }

    private var jsonConfig: String {
        let (command, arguments) = model.otherAppsCommand
        let config: JSONValue = ["mcpServers": ["openconvoy": [
            "command": .string(command),
            "args": .array(arguments.map { .string($0) }),
        ]]]
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(config)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }
}

/// A command or config to paste, with a Copy button.
private struct Snippet: View {
    var title: String
    var text: String
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(Theme.ui(12, .medium)).foregroundStyle(Theme.textSecondary)
            HStack(alignment: .top, spacing: 8) {
                Text(text).font(Theme.mono(11.5)).foregroundStyle(Theme.textPrimary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button(copied ? "Copied" : "Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
                }
                .pointingHandCursor()
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 8).fill(Theme.surfaceSunken))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.hairline))
        }
    }
}
