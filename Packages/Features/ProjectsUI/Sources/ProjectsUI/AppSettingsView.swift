import AppKit
import DesignSystem
import ProjectKit
import SwiftUI

/// The pages of Settings, in sidebar order.
public enum AppSettingsTab: String, SettingsTab, Sendable {
    case appearance, accounts, models, usage, connections, apps, tools

    public var id: String { rawValue }

    var title: String {
        switch self {
        case .appearance: return "Appearance"
        case .accounts: return "Accounts"
        case .models: return "Models"
        case .usage: return "Usage"
        case .connections: return "Connections"
        case .apps: return "Other apps"
        case .tools: return "Tools"
        }
    }

    var icon: String {
        switch self {
        case .appearance: return "paintbrush"
        case .accounts: return "person.crop.circle"
        case .models: return "cpu"
        case .usage: return "chart.bar"
        case .connections: return "link"
        case .apps: return "app.connected.to.app.below.fill"
        case .tools: return "puzzlepiece.extension"
        }
    }

    var startsGroup: Bool { false }
}

/// OpenConvoy ▸ Settings: the same dialog as Project settings, with pages for the
/// theme and text size, the accounts for each lab, and the other model
/// sources and the model list.
public struct AppSettingsView: View {
    var model: ProjectsModel
    @State private var tab: AppSettingsTab
    @Environment(\.dismiss) private var dismiss

    public init(model: ProjectsModel, tab: AppSettingsTab = .appearance) {
        self.model = model
        _tab = State(initialValue: tab)
    }

    public var body: some View {
        SettingsDialog(title: "Settings", tab: $tab, close: { dismiss() }) { tab in
            switch tab {
            case .appearance: AppearancePage()
            case .accounts: AccountsPage(model: model)
            case .models: ModelsPage(model: model)
            case .usage: UsageDashboardPage(model: model)
            case .connections: ConnectionsPage(model: model)
            case .apps: OtherAppsPage(model: model)
            case .tools: ToolsSettingsPage()
            }
        }
        .onAppear { model.refreshAccounts() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            // Back from a sign-in in Terminal and the browser.
            model.refreshAccounts()
        }
    }
}

// MARK: - Pages

private struct AppearancePage: View {
    @AppStorage(AppTheme.defaultsKey) private var theme: AppTheme = .system

    var body: some View {
        Page {
            PageHeader(title: "Appearance", subtitle: "How OpenConvoy looks. Changes apply right away.")
            SettingRow(title: "Theme", detail: "System follows your Mac's light or dark setting.") {
                Picker("Theme", selection: $theme) {
                    ForEach(AppTheme.allCases) { Text($0.label).tag($0) }
                }
                .pointingHandCursor()
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            Divider().overlay(Theme.hairline)
            TextSizeRow()
        }
    }
}

private struct AccountsPage: View {
    var model: ProjectsModel

    var body: some View {
        Page {
            PageHeader(title: "Accounts", subtitle: "Connect a subscription through the lab's own app, or add an API key. Either one makes that lab's models available to the coordinator and threads.")
            ForEach(Array(AccountVendor.allCases.enumerated()), id: \.element) { index, vendor in
                if index > 0 { Divider().overlay(Theme.hairline) }
                AccountCard(model: model, vendor: vendor)
            }
        }
    }
}

private struct ModelsPage: View {
    var model: ProjectsModel

    var body: some View {
        Page {
            PageHeader(title: "Models", subtitle: "Which models new projects start on, other places models come from, and the list OpenConvoy picks from.")

            VStack(alignment: .leading, spacing: 10) {
                GroupTitle(title: "Defaults for new projects", detail: "New projects start on these. You can still change them in each project's settings.")
                DefaultModelRow(model: model, title: "Coordinator", detail: "Talks to you, plans, and starts threads.", coordinator: true)
                DefaultModelRow(model: model, title: "Threads", detail: "Does the work the coordinator hands out.", coordinator: false)
            }

            Divider().overlay(Theme.hairline)

            VStack(alignment: .leading, spacing: 10) {
                GroupTitle(title: "Other providers", detail: "One OpenRouter key reaches hundreds of models from every lab. Keys are kept in your login keychain; a key set in the environment is used when none is saved here.")
                KeyRow(model: model, provider: .openrouter)
            }

            Divider().overlay(Theme.hairline)

            VStack(alignment: .leading, spacing: 10) {
                GroupTitle(title: "Local models", detail: "Any OpenAI-compatible server, such as Ollama or LM Studio.")
                LocalURLRow(model: model)
            }

            Divider().overlay(Theme.hairline)

            ModelList(model: model)
        }
    }
}

/// One default model for new projects: a picker, and a way back to the
/// built-in choice.
private struct DefaultModelRow: View {
    var model: ProjectsModel
    var title: String
    var detail: String
    var coordinator: Bool

    var body: some View {
        let picked = coordinator ? model.defaultCoordinatorModel : model.defaultThreadModel
        let current = coordinator ? model.defaultModels().0 : model.defaultModels().1
        SettingRow(title: title, detail: detail) {
            HStack(spacing: 8) {
                if picked != nil {
                    Button("Use built-in") { model.setDefaultModel(nil, coordinator: coordinator) }
                        .buttonStyle(.plain)
                        .font(Theme.ui(12))
                        .foregroundStyle(Theme.textTertiary)
                        .pointingHandCursor()
                        .help("Go back to OpenConvoy's pick: Claude Code when it is installed")
                }
                ModelMenu(model: model, current: current) { model.setDefaultModel($0, coordinator: coordinator) }
            }
        }
    }
}

/// Every model OpenConvoy can run, grouped by how it runs, with a switch to
/// hide each one from the model picker.
private struct ModelList: View {
    var model: ProjectsModel
    @State private var query = ""
    @State private var scope: Scope = .available
    @State private var expanded: Set<String> = []

    enum Scope: String, CaseIterable, Identifiable {
        case available = "Ready to run", all = "All", hidden = "Hidden"
        var id: String { rawValue }
    }

    private struct Group: Identifiable {
        var id: String
        var title: String
        var models: [CatalogModel]
    }

    /// Rows shown in a group before "Show all".
    private static let preview = 8

    private var groups: [Group] {
        let found = model.catalog.search(query).filter { item in
            switch scope {
            case .available: return model.isAvailable(item.choice)
            case .all: return true
            case .hidden: return model.isHidden(item.choice)
            }
        }
        var order: [String] = []
        var byKey: [String: Group] = [:]
        for item in found {
            let key = item.choice.runtime == .api ? "api-\(item.choice.provider.rawValue)" : item.choice.runtime.rawValue
            if byKey[key] == nil {
                let title = item.choice.runtime == .api ? "\(item.choice.provider.displayName) API" : item.choice.runtime.displayName
                byKey[key] = Group(id: key, title: title, models: [])
                order.append(key)
            }
            byKey[key]?.models.append(item)
        }
        return order.compactMap { byKey[$0] }
    }

    var body: some View {
        let usable = model.catalog.usable
        let ready = usable.filter { model.isAvailable($0.choice) }.count
        let hidden = usable.filter { model.isHidden($0.choice) }.count
        VStack(alignment: .leading, spacing: 12) {
            SettingRow(title: "Model list",
                       detail: "\(usable.count) models with tool use, \(ready) ready to run\(hidden > 0 ? ", \(hidden) hidden" : ""). Hidden models stay out of the model picker until you search for them.") {
                Button(model.refreshingCatalog ? "Refreshing…" : "Refresh") { model.refreshCatalog() }
                    .pointingHandCursor()
                    .disabled(model.refreshingCatalog)
            }
            ForEach(model.catalog.failures.keys.sorted { $0.rawValue < $1.rawValue }, id: \.self) { provider in
                Label("\(provider.displayName): \(model.catalog.failures[provider] ?? "")", systemImage: "exclamationmark.triangle")
                    .font(Theme.ui(11)).foregroundStyle(Theme.dirty)
            }
            HStack(spacing: 10) {
                SearchField(text: $query, prompt: "Search \(usable.count) models")
                Picker("Show", selection: $scope) {
                    ForEach(Scope.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .pointingHandCursor()
            }

            let groups = self.groups
            if groups.isEmpty {
                Text(emptyText).font(Theme.ui(12)).foregroundStyle(Theme.textTertiary)
                    .padding(.vertical, 6)
            }
            ForEach(groups) { group in
                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        Text(group.title).font(Theme.ui(12, .semibold)).foregroundStyle(Theme.textSecondary)
                        Text("\(group.models.count)").font(Theme.ui(11)).foregroundStyle(Theme.textTertiary)
                        Spacer()
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    let showAll = expanded.contains(group.id) || !query.isEmpty
                    let rows = showAll ? group.models : Array(group.models.prefix(Self.preview))
                    LazyVStack(spacing: 0) {
                        ForEach(rows) { item in
                            Divider().overlay(Theme.hairline)
                            ModelRow(model: model, item: item)
                        }
                    }
                    if !showAll && group.models.count > Self.preview {
                        Divider().overlay(Theme.hairline)
                        Button("Show all \(group.models.count)") { expanded.insert(group.id) }
                            .buttonStyle(.plain)
                            .font(Theme.ui(12))
                            .foregroundStyle(Theme.textSecondary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .pointingHandCursor()
                    }
                }
                .background(RoundedRectangle(cornerRadius: 10).fill(Theme.surface))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.hairline, lineWidth: 1))
            }
        }
    }

    private var emptyText: String {
        if !query.isEmpty { return "No model matches “\(query)”." }
        switch scope {
        case .available: return "No model is ready to run. Connect an account or add a key, or look at All."
        case .all: return "No models yet. Refresh to fetch each provider's list."
        case .hidden: return "No hidden models. Turn a model off to keep it out of the picker."
        }
    }
}

/// One model: its name and details, and whether the picker shows it.
private struct ModelRow: View {
    var model: ProjectsModel
    var item: CatalogModel

    var body: some View {
        let available = model.isAvailable(item.choice)
        let hidden = model.isHidden(item.choice)
        HStack(spacing: 10) {
            Circle().fill(ModelBadge.tint(item.choice)).frame(width: 7, height: 7)
                .opacity(hidden ? 0.4 : 1)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).font(Theme.ui(12.5, .medium))
                    .foregroundStyle(available && !hidden ? Theme.textPrimary : Theme.textTertiary)
                    .lineLimit(1)
                Text(ModelPicker.detail(item, available: available))
                    .font(Theme.ui(10.5)).foregroundStyle(Theme.textTertiary).lineLimit(1)
            }
            Spacer(minLength: 8)
            Toggle("", isOn: Binding(get: { !hidden }, set: { model.setHidden(!$0, item.choice) }))
                .toggleStyle(.switch)
                .controlSize(.mini)
                .labelsHidden()
                .pointingHandCursor()
                .help(hidden ? "Show in the model picker" : "Hide from the model picker")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
    }
}

/// Text size: a stepped slider from a small A to a large A, applied to the
/// whole app as it moves. View ▸ Make Text Bigger, Make Text Smaller and
/// Actual Text Size (⌘+, ⌘−, ⌘0) move the same setting.
private struct TextSizeRow: View {
    private let size = TextSize.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Text size").font(Theme.ui(13)).foregroundStyle(Theme.textPrimary)
                Spacer()
                Text(size.percentLabel)
                    .font(Theme.ui(12).monospacedDigit()).foregroundStyle(Theme.textSecondary)
                Button("Reset") { size.reset() }
                    .pointingHandCursor()
                    .controlSize(.small)
                    .disabled(size.isDefault)
            }
            HStack(spacing: 10) {
                step("textformat.size.smaller", help: "Smaller text", enabled: size.canShrink) { size.shrink() }
                Slider(value: index, in: 0...Double(TextSize.steps.count - 1), step: 1)
                    .pointingHandCursor()
                    .accessibilityLabel("Text size")
                    .accessibilityValue(size.percentLabel)
                step("textformat.size.larger", help: "Larger text", enabled: size.canGrow) { size.grow() }
            }
            Text("The quick brown fox reads every thread.")
                .font(Theme.ui(13)).foregroundStyle(Theme.textSecondary)
        }
    }

    private var index: Binding<Double> {
        Binding(get: { Double(size.stepIndex) }, set: { size.set(step: Int($0.rounded())) })
    }

    // The icons stay one size so the ends of the slider don't move.
    private func step(_ icon: String, help: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 13)).foregroundStyle(Theme.textSecondary)
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointingHandCursor()
        .disabled(!enabled)
        .help(help)
    }
}

/// One lab: its subscription sign-in through its CLI, and its API key. A
/// connected lab folds to one line until it is opened.
private struct AccountCard: View {
    var model: ProjectsModel
    var vendor: AccountVendor
    /// nil until the person opens or closes it: then a connected lab is folded.
    @State private var expandedChoice: Bool?
    @State private var hovering = false
    @Environment(\.openURL) private var openURL

    private var state: SignInState { model.accounts[vendor] ?? .checking }
    private var hasKey: Bool {
        _ = model.keysChanged
        return model.credentials.apiKey(for: vendor.provider) != nil
    }
    private var connected: Bool { state.isSignedIn || hasKey }
    private var expanded: Bool { expandedChoice ?? !connected }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Button {
                withAnimation(.easeOut(duration: 0.15)) { expandedChoice = !expanded }
            } label: {
                HStack(spacing: 9) {
                    VendorMark(vendor: vendor)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(vendor.displayName).font(Theme.ui(13.5, .semibold)).foregroundStyle(Theme.textPrimary)
                        Text(expanded ? summary : foldedSummary).font(Theme.ui(11)).foregroundStyle(Theme.textTertiary)
                            .lineLimit(1)
                    }
                    Spacer()
                    StatusPill(connected: connected)
                    Image(systemName: "chevron.right")
                        .font(Theme.ui(10, .semibold))
                        .foregroundStyle(hovering ? Theme.textSecondary : Theme.textTertiary)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                        .frame(width: 14)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointingHandCursor()
            .onHover { hovering = $0 }
            .help(expanded ? "Fold" : "Show the subscription and key")

            if expanded {
                row(icon: "person.crop.circle", title: "Subscription") {
                    Text(subscriptionText).font(Theme.ui(11.5)).foregroundStyle(Theme.textSecondary)
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                } actions: {
                    subscriptionActions
                }

                row(icon: "key", title: "API key") {
                    Text(keyStatus).font(Theme.ui(11.5)).foregroundStyle(Theme.textSecondary)
                } actions: {
                    KeyButton(model: model, provider: vendor.provider, keyURL: vendor.keyURL)
                }

                Text(vendor.policyNote).font(Theme.ui(10.5)).foregroundStyle(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 33)
            }
        }
        .padding(.vertical, 2)
    }

    private var summary: String {
        "\(vendor.runtime.displayName) for \(vendor.plans)"
    }

    /// What a folded card says: how the lab is connected.
    private var foldedSummary: String {
        var parts: [String] = []
        if case .signedIn(let detail) = state { parts.append(detail ?? "Signed in") }
        if hasKey { parts.append("API key") }
        return parts.isEmpty ? summary : parts.joined(separator: " · ")
    }

    private var keyStatus: String {
        _ = model.keysChanged
        if model.credentials.hasStoredKey(for: vendor.provider) { return "In the keychain" }
        if hasKey { return "From the environment" }
        return "None"
    }

    private var subscriptionText: String {
        switch state {
        case .checking: return "Checking…"
        case .notInstalled: return "\(vendor.runtime.displayName) isn't installed."
        case .signedOut: return "\(vendor.runtime.displayName) is installed, not signed in."
        case .signedIn(let detail): return detail.map { "Signed in · \($0)" } ?? "Signed in"
        case .unknown: return "\(vendor.runtime.displayName) is installed. It checks its sign-in when a thread starts."
        }
    }

    // One button at most: OpenConvoy checks again when it is back in front, so
    // there is no separate Check again.
    @ViewBuilder private var subscriptionActions: some View {
        switch state {
        case .checking:
            ProgressView().controlSize(.small)
        case .notInstalled:
            Button("Install \(vendor.runtime.displayName)…") { openURL(vendor.installURL) }
                .pointingHandCursor()
                .help("Opens the install guide. OpenConvoy looks again when you come back.")
        case .signedOut, .unknown:
            Button(vendor.signInLabel) { model.signIn(vendor) }
                .pointingHandCursor()
                .buttonStyle(.borderedProminent)
        case .signedIn:
            if vendor.signOutArguments != nil {
                Button("Sign out") { model.signOut(vendor) }
                    .pointingHandCursor()
            }
        }
    }

    private func row<Detail: View, Actions: View>(
        icon: String, title: String,
        @ViewBuilder detail: () -> Detail,
        @ViewBuilder actions: () -> Actions
    ) -> some View {
        HStack(alignment: .center, spacing: 8) {
            Image(systemName: icon).font(Theme.ui(11)).foregroundStyle(Theme.textTertiary)
                .frame(width: 16).padding(.leading, 9)
            Text(title).font(Theme.ui(12, .medium)).foregroundStyle(Theme.textSecondary)
                .frame(width: Theme.scaled(84), alignment: .leading)
            detail()
            Spacer(minLength: 8)
            actions()
        }
        .controlSize(.small)
    }
}

/// A round mark in the lab's colour, with its initial.
private struct VendorMark: View {
    var vendor: AccountVendor

    var body: some View {
        let tint = ModelBadge.tint(ModelChoice(runtime: vendor.runtime, provider: vendor.provider, model: ""))
        Text(String(vendor.displayName.prefix(1)))
            .font(Theme.ui(12, .bold))
            .foregroundStyle(tint)
            .frame(width: 24, height: 24)
            .background(Circle().fill(tint.opacity(0.16)))
            .overlay(Circle().stroke(tint.opacity(0.45), lineWidth: 0.5))
    }
}

private struct StatusPill: View {
    var connected: Bool

    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(connected ? Theme.clean : Theme.textTertiary).frame(width: 6, height: 6)
            Text(connected ? "Connected" : "Not connected").font(Theme.ui(10.5, .medium))
        }
        .foregroundStyle(connected ? Theme.textPrimary : Theme.textTertiary)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Capsule().fill(Theme.fillSubtle))
        .overlay(Capsule().stroke(Theme.hairline, lineWidth: 0.5))
    }
}

/// A lab's API key: one button, Add key or Change, that opens a sheet with
/// the field, where to get a key, and Remove.
private struct KeyButton: View {
    var model: ProjectsModel
    var provider: Provider
    var keyURL: URL?
    @State private var editing = false

    var body: some View {
        Button(stored ? "Change…" : "Add key…") { editing = true }
            .pointingHandCursor()
            .sheet(isPresented: $editing) {
                KeySheet(model: model, provider: provider, keyURL: keyURL)
            }
    }

    private var stored: Bool {
        _ = model.keysChanged
        return model.credentials.hasStoredKey(for: provider)
    }
}

/// Adds, changes or removes one provider's API key.
struct KeySheet: View {
    var model: ProjectsModel
    var provider: Provider
    var keyURL: URL?
    @State private var draft = ""
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    private var stored: Bool {
        _ = model.keysChanged
        return model.credentials.hasStoredKey(for: provider)
    }

    var body: some View {
        SheetFrame(
            title: stored ? "Change your \(provider.displayName) key" : "Add a \(provider.displayName) API key",
            subtitle: "Kept in your login keychain. OpenConvoy sends it only to \(provider.displayName)."
        ) {
            VStack(alignment: .leading, spacing: 10) {
                SecureField("Paste a \(provider.displayName) key", text: $draft)
                    .boxedField()
                    .onSubmit(save)
                if let keyURL {
                    Button {
                        openURL(keyURL)
                    } label: {
                        Label("Get a key on \(keyURL.host ?? provider.displayName)", systemImage: "arrow.up.right.square")
                            .font(Theme.ui(12))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.accent)
                    .pointingHandCursor()
                }
            }
        } footer: {
            if stored {
                Button("Remove key", role: .destructive) {
                    model.setKey(nil, for: provider)
                    dismiss()
                }
                .pointingHandCursor()
            }
            Spacer()
            SecondaryButton(title: "Cancel") { dismiss() }
            PrimaryButton(title: "Save", isEnabled: !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, action: save)
        }
    }

    private func save() {
        let key = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        model.setKey(key, for: provider)
        dismiss()
    }
}

private struct KeyRow: View {
    var model: ProjectsModel
    var provider: Provider

    var body: some View {
        HStack(spacing: 8) {
            Text(provider.displayName).font(Theme.ui(12.5, .medium)).frame(width: Theme.scaled(90), alignment: .leading)
            Text(status).font(Theme.ui(11.5)).foregroundStyle(Theme.textTertiary)
            Spacer()
            KeyButton(model: model, provider: provider, keyURL: keyURL)
        }
    }

    private var keyURL: URL? {
        provider == .openrouter ? URL(string: "https://openrouter.ai/settings/keys") : nil
    }

    private var status: String {
        _ = model.keysChanged
        if model.credentials.hasStoredKey(for: provider) { return "Saved in the keychain" }
        if model.credentials.apiKey(for: provider) != nil { return "From the environment" }
        return "No key"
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
                .pointingHandCursor()
        }
        .onAppear { url = model.credentials.localServerURL.absoluteString }
    }

    private func save() {
        let trimmed = url.trimmingCharacters(in: .whitespaces)
        UserDefaults.standard.set(trimmed.isEmpty ? nil : trimmed, forKey: KeychainCredentials.localURLKey)
        model.refreshCatalog()
    }
}
