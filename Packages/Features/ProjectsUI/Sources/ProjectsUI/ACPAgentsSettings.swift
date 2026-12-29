import DesignSystem
import ProjectKit
import SwiftUI

// MARK: - The person's ACP agents

extension ProjectsModel {
    nonisolated static let acpAgentsKey = "meshvy.acpAgents"

    nonisolated static func savedACPAgents() -> [ACPAgent] {
        guard let data = UserDefaults.standard.data(forKey: acpAgentsKey) else { return [] }
        return (try? JSONDecoder().decode([ACPAgent].self, from: data)) ?? []
    }

    /// Adds an ACP agent, or replaces the one with the same id.
    public func saveACPAgent(_ agent: ACPAgent) {
        var agents = customACPAgents.filter { $0.id != agent.id }
        agents.append(agent)
        setACPAgents(agents)
    }

    public func removeACPAgent(_ id: String) {
        setACPAgents(customACPAgents.filter { $0.id != id })
    }

    private func setACPAgents(_ agents: [ACPAgent]) {
        customACPAgents = agents
        acpRegistry.set(agents)
        UserDefaults.standard.set(try? JSONEncoder().encode(agents), forKey: Self.acpAgentsKey)
        // The agent shows at once with its default model, and is asked for
        // its own list straight away.
        catalog.setCustomACPAgents(agents)
        let fetcher = CatalogFetcher(credentials: credentials)
        let current = catalog
        Task {
            let updated = await fetcher.refreshACP(current, custom: agents)
            self.catalog = updated
        }
    }

    /// Opens an agent's own sign-in in Terminal.
    public func signIn(_ agent: ACPAgent) {
        guard let path = agent.locate(), let arguments = agent.signInArguments else { return }
        do {
            try TerminalLauncher.run(path, arguments, title: "Sign in to \(agent.name)")
        } catch {
            lastError = "Could not open Terminal to sign in: \(error)"
        }
    }
}

// MARK: - Settings ▸ Models ▸ ACP agents

/// Kiro, OpenCode, and any other agent that speaks the Agent Client
/// Protocol: whether each is installed, a sign-in, and the person's own.
struct ACPAgentsGroup: View {
    var model: ProjectsModel
    @State private var editing: ACPAgent?
    @State private var adding = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            GroupTitle(
                title: "ACP agents",
                detail: "Agents that speak the Agent Client Protocol run threads on their own sign-in, with the project's tools. Kiro and OpenCode are built in; add any other by its command."
            )
            ForEach(ACPAgent.builtIn) { agent in
                ACPAgentRow(model: model, agent: agent, custom: false, edit: {})
            }
            ForEach(model.customACPAgents) { agent in
                ACPAgentRow(model: model, agent: agent, custom: true, edit: { editing = agent })
            }
            Button {
                adding = true
            } label: {
                Label("Add an ACP agent…", systemImage: "plus").font(Theme.ui(12))
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.accent)
            .pointingHandCursor()
        }
        .sheet(isPresented: $adding) { ACPAgentSheet(model: model, agent: nil) }
        .sheet(item: $editing) { agent in ACPAgentSheet(model: model, agent: agent) }
    }
}

private struct ACPAgentRow: View {
    var model: ProjectsModel
    var agent: ACPAgent
    var custom: Bool
    var edit: () -> Void
    @Environment(\.openURL) private var openURL

    var body: some View {
        let path = model.acpPath(agent)
        HStack(spacing: 8) {
            Text(agent.name).font(Theme.ui(12.5, .medium)).frame(width: Theme.scaled(90), alignment: .leading)
                .lineLimit(1)
            Text(status(path)).font(Theme.ui(11.5)).foregroundStyle(Theme.textTertiary)
                .lineLimit(1).truncationMode(.middle)
            Spacer()
            if path == nil, let url = agent.installURL {
                Button("Install…") { openURL(url) }
                    .pointingHandCursor()
                    .help("Opens the install guide. Meshvy looks again when you come back.")
            } else if path != nil, agent.signInArguments != nil {
                Button("Sign in…") { model.signIn(agent) }
                    .pointingHandCursor()
                    .help("Opens \(agent.command) \(agent.signInArguments?.joined(separator: " ") ?? "") in Terminal.")
            }
            if custom {
                Button("Edit…", action: edit).pointingHandCursor()
            }
        }
        .controlSize(.small)
    }

    private func status(_ path: String?) -> String {
        let run = ([agent.command] + agent.arguments).joined(separator: " ")
        guard path != nil else { return "Not found · \(run)" }
        let spec = custom ? "acp:\(agent.id)" : "\(agent.id):"
        return "\(run) · \(spec)"
    }
}

/// Adds or changes one of the person's ACP agents.
struct ACPAgentSheet: View {
    var model: ProjectsModel
    var agent: ACPAgent?
    /// Fields to start from when adding (screenshots).
    var draft: ACPAgent? = nil
    @State private var name = ""
    @State private var command = ""
    @State private var arguments = ""
    @State private var signIn = ""
    @Environment(\.dismiss) private var dismiss

    private var id: String { agent?.id ?? ACPAgent.slug(name) }
    private var taken: Bool {
        agent == nil && (model.customACPAgents.contains { $0.id == id } || ACPAgent.builtIn.contains { $0.id == id })
    }
    private var valid: Bool {
        !id.isEmpty && !taken && !command.trimmingCharacters(in: .whitespaces).isEmpty
    }

    var body: some View {
        SheetFrame(
            title: agent == nil ? "Add an ACP agent" : "Edit \(agent?.name ?? "agent")",
            subtitle: "Any command that speaks the Agent Client Protocol on stdin and stdout. Threads pick it as acp:\(id.isEmpty ? "name" : id), or acp:\(id.isEmpty ? "name" : id)/<model>."
        ) {
            VStack(alignment: .leading, spacing: 10) {
                field("Name", text: $name, placeholder: "My agent")
                field("Command", text: $command, placeholder: "my-agent, or /usr/local/bin/my-agent")
                field("Arguments", text: $arguments, placeholder: "acp")
                field("Sign in", text: $signIn, placeholder: "Optional, such as: login")
                if taken {
                    Text("There is already an agent called \(id).").font(Theme.ui(11.5)).foregroundStyle(Theme.danger)
                }
            }
        } footer: {
            if let agent {
                Button("Remove", role: .destructive) {
                    model.removeACPAgent(agent.id)
                    dismiss()
                }
                .pointingHandCursor()
            }
            Spacer()
            SecondaryButton(title: "Cancel") { dismiss() }
            PrimaryButton(title: "Save", isEnabled: valid, action: save)
        }
        .onAppear {
            guard let agent = agent ?? draft else { return }
            name = agent.name
            command = agent.command
            arguments = agent.arguments.joined(separator: " ")
            signIn = agent.signInArguments?.joined(separator: " ") ?? ""
        }
    }

    private func field(_ title: String, text: Binding<String>, placeholder: String) -> some View {
        HStack(spacing: 8) {
            Text(title).font(Theme.ui(12, .medium)).foregroundStyle(Theme.textSecondary)
                .frame(width: Theme.scaled(76), alignment: .leading)
            TextField(placeholder, text: text).boxedField()
        }
    }

    private func save() {
        guard valid else { return }
        func words(_ text: String) -> [String] { text.split(separator: " ").map(String.init) }
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        model.saveACPAgent(ACPAgent(
            id: id,
            name: trimmed.isEmpty ? id : trimmed,
            command: command.trimmingCharacters(in: .whitespaces),
            arguments: words(arguments),
            environment: agent?.environment ?? [:],
            signInArguments: words(signIn).isEmpty ? nil : words(signIn)
        ))
        dismiss()
    }
}

// MARK: - Demo and snapshots

extension Demo {
    /// One agent of the person's own, and the models each agent reported,
    /// for screenshots.
    @MainActor
    static func addACPAgents(to model: ProjectsModel) {
        let goose = ACPAgent(id: "goose", name: "Goose", command: "goose", arguments: ["acp"], signInArguments: ["configure"])
        model.customACPAgents = [goose]
        model.acpRegistry.set([goose])
        var catalog = model.catalog
        catalog.setCustomACPAgents([goose])
        catalog.replaceACP(.kiro, with: [("auto", "Auto"), ("claude-sonnet-5-5", "Claude Sonnet 5.5"), ("claude-opus-5-5", "Claude Opus 5.5")])
        catalog.replaceACP(.opencode, with: [
            ("anthropic/claude-sonnet-5-5", "Anthropic: Claude Sonnet 5.5"),
            ("openai/gpt-6.2-sol", "OpenAI: GPT-6.2 Sol"),
            ("google/gemini-4", "Google: Gemini 4"),
        ])
        catalog.replaceACP(.acp, agent: "goose", with: [("claude-sonnet-5-5", "Claude Sonnet 5.5")])
        model.catalog = catalog
    }
}

/// The Add an ACP agent sheet, filled in, for `--snapshot-acp-agent`.
public enum ACPAgentWindows {
    public static func add(model: ProjectsModel) -> some View {
        ACPAgentSheet(model: model, agent: nil, draft: ACPAgent(
            id: "amp", name: "Amp", command: "amp", arguments: ["acp"], signInArguments: ["login"]))
    }
}
