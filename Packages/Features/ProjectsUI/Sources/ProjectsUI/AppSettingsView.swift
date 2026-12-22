import DesignSystem
import ProjectKit
import SwiftUI

/// Meshvy ▸ Settings: the theme, model keys, the local server, and which CLIs
/// were found.
public struct AppSettingsView: View {
    var model: ProjectsModel
    @AppStorage(AppTheme.defaultsKey) private var theme: AppTheme = .system

    public init(model: ProjectsModel) {
        self.model = model
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                section("Appearance", hint: nil) {
                    Picker("Theme", selection: $theme) {
                        ForEach(AppTheme.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }

                section("Agent CLIs", hint: "Signed-in CLIs run threads with your own subscription. Meshvy gives each one the project tools through `meshvy mcp`.") {
                    ForEach([Runtime.claudeCode, .codex, .antigravity], id: \.self) { runtime in
                        HStack(spacing: 8) {
                            Image(systemName: model.installedRuntimes.contains(runtime) ? "checkmark.circle.fill" : "circle.dashed")
                                .foregroundStyle(model.installedRuntimes.contains(runtime) ? Theme.clean : Theme.textTertiary)
                            Text(runtime.displayName).font(Theme.ui(12.5, .medium))
                            Text(Self.command(runtime)).font(Theme.mono(11)).foregroundStyle(Theme.textTertiary)
                            Spacer()
                            Text(model.installedRuntimes.contains(runtime) ? "Found" : "Not installed")
                                .font(Theme.ui(11)).foregroundStyle(Theme.textTertiary)
                        }
                    }
                }

                section("API keys", hint: "Kept in your login keychain. A key set in the environment is used when none is saved here.") {
                    ForEach([Provider.anthropic, .openai, .google, .openrouter], id: \.self) { provider in
                        KeyRow(model: model, provider: provider)
                    }
                }

                section("Local models", hint: "Any OpenAI-compatible server, such as Ollama or LM Studio.") {
                    LocalURLRow(model: model)
                }

                section("Model list", hint: nil) {
                    HStack {
                        Text("\(model.catalog.usable.count) models with tool use")
                            .font(Theme.ui(12)).foregroundStyle(Theme.textSecondary)
                        Spacer()
                        Button(model.refreshingCatalog ? "Refreshing…" : "Refresh") { model.refreshCatalog() }
                            .disabled(model.refreshingCatalog)
                    }
                    ForEach(model.catalog.failures.keys.sorted { $0.rawValue < $1.rawValue }, id: \.self) { provider in
                        Label("\(provider.displayName): \(model.catalog.failures[provider] ?? "")", systemImage: "exclamationmark.triangle")
                            .font(Theme.ui(11)).foregroundStyle(Theme.dirty)
                    }
                }
            }
            .padding(22)
        }
        .frame(width: 560, height: 560)
        .background(Theme.surfaceSunken)
        .tint(Theme.accent)
    }

    private func section<Content: View>(_ title: String, hint: String?, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title.uppercased()).font(Theme.ui(10, .heavy)).tracking(0.7).foregroundStyle(Theme.textTertiary)
            if let hint {
                Text(.init(hint)).font(Theme.ui(11)).foregroundStyle(Theme.textTertiary).fixedSize(horizontal: false, vertical: true)
            }
            Panel(padding: 12) {
                VStack(alignment: .leading, spacing: 10) { content() }
            }
        }
    }

    static func command(_ runtime: Runtime) -> String {
        switch runtime {
        case .claudeCode: return "claude"
        case .codex: return "codex"
        case .antigravity: return "agy"
        case .api: return ""
        }
    }
}

private struct KeyRow: View {
    var model: ProjectsModel
    var provider: Provider
    @State private var draft = ""
    @State private var editing = false

    var body: some View {
        HStack(spacing: 8) {
            Text(provider.displayName).font(Theme.ui(12.5, .medium)).frame(width: 90, alignment: .leading)
            if editing {
                SecureField("Paste a key", text: $draft).boxedField()
                    .onSubmit(save)
                Button("Save", action: save)
            } else {
                Text(status).font(Theme.ui(11.5)).foregroundStyle(Theme.textTertiary)
                Spacer()
                Button(model.credentials.hasStoredKey(for: provider) ? "Change" : "Add") { editing = true }
                if model.credentials.hasStoredKey(for: provider) {
                    Button("Remove") { model.setKey(nil, for: provider) }
                }
            }
        }
    }

    private var status: String {
        _ = model.keysChanged
        if model.credentials.hasStoredKey(for: provider) { return "Saved in the keychain" }
        if model.credentials.apiKey(for: provider) != nil { return "From the environment" }
        return "No key"
    }

    private func save() {
        model.setKey(draft, for: provider)
        draft = ""
        editing = false
    }
}

private struct LocalURLRow: View {
    var model: ProjectsModel
    @State private var url = ""

    var body: some View {
        HStack(spacing: 8) {
            TextField(OpenAICompatibleClient.defaultLocalURL.absoluteString, text: $url).boxedField()
                .onSubmit(save)
            Button("Save", action: save)
        }
        .onAppear { url = model.credentials.localServerURL.absoluteString }
    }

    private func save() {
        let trimmed = url.trimmingCharacters(in: .whitespaces)
        UserDefaults.standard.set(trimmed.isEmpty ? nil : trimmed, forKey: KeychainCredentials.localURLKey)
        model.refreshCatalog()
    }
}
