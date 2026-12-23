import AppKit
import DesignSystem
import ProjectKit
import SwiftUI

/// The pages of Settings, in sidebar order.
public enum AppSettingsTab: String, SettingsTab, Sendable {
    case appearance, accounts, models

    public var id: String { rawValue }

    var title: String {
        switch self {
        case .appearance: return "Appearance"
        case .accounts: return "Accounts"
        case .models: return "Models"
        }
    }

    var icon: String {
        switch self {
        case .appearance: return "paintbrush"
        case .accounts: return "person.crop.circle"
        case .models: return "cpu"
        }
    }

    var startsGroup: Bool { false }
}

/// Meshvy ▸ Settings: the same dialog as Project settings, with pages for the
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
            PageHeader(title: "Appearance", subtitle: "How Meshvy looks. Changes apply right away.")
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
            PageHeader(title: "Models", subtitle: "Other places models come from, and the list Meshvy picks from.")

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

            VStack(alignment: .leading, spacing: 10) {
                SettingRow(title: "Model list", detail: "\(model.catalog.usable.count) models with tool use") {
                    Button(model.refreshingCatalog ? "Refreshing…" : "Refresh") { model.refreshCatalog() }
                        .pointingHandCursor()
                        .disabled(model.refreshingCatalog)
                }
                ForEach(model.catalog.failures.keys.sorted { $0.rawValue < $1.rawValue }, id: \.self) { provider in
                    Label("\(provider.displayName): \(model.catalog.failures[provider] ?? "")", systemImage: "exclamationmark.triangle")
                        .font(Theme.ui(11)).foregroundStyle(Theme.dirty)
                }
            }
        }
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

/// One lab: its subscription sign-in through its CLI, and its API key.
private struct AccountCard: View {
    var model: ProjectsModel
    var vendor: AccountVendor
    @Environment(\.openURL) private var openURL

    private var state: SignInState { model.accounts[vendor] ?? .checking }
    private var hasKey: Bool {
        _ = model.keysChanged
        return model.credentials.apiKey(for: vendor.provider) != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 9) {
                VendorMark(vendor: vendor)
                VStack(alignment: .leading, spacing: 1) {
                    Text(vendor.displayName).font(Theme.ui(13.5, .semibold)).foregroundStyle(Theme.textPrimary)
                    Text(summary).font(Theme.ui(11)).foregroundStyle(Theme.textTertiary)
                }
                Spacer()
                StatusPill(connected: state.isSignedIn || hasKey)
            }

            row(icon: "person.crop.circle", title: "Subscription") {
                Text(subscriptionText).font(Theme.ui(11.5)).foregroundStyle(Theme.textSecondary)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            } actions: {
                subscriptionActions
            }

            row(icon: "key", title: "API key") {
                EmptyView()
            } actions: {
                KeyField(model: model, provider: vendor.provider, keyURL: vendor.keyURL)
            }

            Text(vendor.policyNote).font(Theme.ui(10.5)).foregroundStyle(Theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 33)
        }
        .padding(.vertical, 2)
    }

    private var summary: String {
        "\(vendor.runtime.displayName) for \(vendor.plans)"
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

    @ViewBuilder private var subscriptionActions: some View {
        switch state {
        case .checking:
            ProgressView().controlSize(.small)
        case .notInstalled:
            Button("Install \(vendor.runtime.displayName)…") { openURL(vendor.installURL) }
                .pointingHandCursor()
            Button("Check again") { model.refreshAccounts() }
                .pointingHandCursor()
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

/// A lab's API key: its status and buttons, or a field while editing.
private struct KeyField: View {
    var model: ProjectsModel
    var provider: Provider
    var keyURL: URL
    @State private var draft = ""
    @State private var editing = false
    @Environment(\.openURL) private var openURL

    var body: some View {
        HStack(spacing: 6) {
            if editing {
                SecureField("Paste a \(provider.displayName) key", text: $draft).boxedField()
                    .frame(width: 220)
                    .onSubmit(save)
                Button("Save", action: save)
                    .pointingHandCursor()
                Button("Cancel") { draft = ""; editing = false }
                    .pointingHandCursor()
            } else {
                Text(status).font(Theme.ui(11.5)).foregroundStyle(Theme.textSecondary)
                if !stored {
                    Button("Get a key…") { openURL(keyURL) }
                        .pointingHandCursor()
                }
                Button(stored ? "Change" : "Add key") { editing = true }
                    .pointingHandCursor()
                if stored {
                    Button("Remove") { model.setKey(nil, for: provider) }
                        .pointingHandCursor()
                }
            }
        }
    }

    private var stored: Bool {
        _ = model.keysChanged
        return model.credentials.hasStoredKey(for: provider)
    }

    private var status: String {
        _ = model.keysChanged
        if stored { return "In the keychain" }
        if model.credentials.apiKey(for: provider) != nil { return "From the environment" }
        return "None"
    }

    private func save() {
        model.setKey(draft, for: provider)
        draft = ""
        editing = false
    }
}

private struct KeyRow: View {
    var model: ProjectsModel
    var provider: Provider
    @State private var draft = ""
    @State private var editing = false

    var body: some View {
        HStack(spacing: 8) {
            Text(provider.displayName).font(Theme.ui(12.5, .medium)).frame(width: Theme.scaled(90), alignment: .leading)
            if editing {
                SecureField("Paste a key", text: $draft).boxedField()
                    .onSubmit(save)
                Button("Save", action: save)
                    .pointingHandCursor()
            } else {
                Text(status).font(Theme.ui(11.5)).foregroundStyle(Theme.textTertiary)
                Spacer()
                Button(model.credentials.hasStoredKey(for: provider) ? "Change" : "Add") { editing = true }
                    .pointingHandCursor()
                if model.credentials.hasStoredKey(for: provider) {
                    Button("Remove") { model.setKey(nil, for: provider) }
                        .pointingHandCursor()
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
