import AppKit
import DesignSystem
import ProjectKit
import SwiftUI

/// Settings ▸ Connections: the git hosts threads open pull requests on, and
/// the issue trackers threads can start from.
struct ConnectionsPage: View {
    var model: ProjectsModel

    var body: some View {
        Page {
            PageHeader(title: "Connections", subtitle: "Where threads push their branches, and where they pick up work. OpenConvoy uses each host's own CLI and sign-in, or Sign in with GitHub on a Mac without gh; tokens stay in your keychain.")

            GroupTitle(title: "Git hosts", detail: "Threads open a pull request on GitHub, or a merge request on GitLab, depending on where the repository's origin points.")
            ForEach(Array(GitHost.allCases.enumerated()), id: \.element) { index, host in
                if index > 0 { Divider().overlay(Theme.hairline) }
                GitHostRow(model: model, host: host)
                if host == .github, model.usesGitHubSignIn, model.githubLogin == nil {
                    GitHubSignInPanel(model: model)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Theme.surface.opacity(0.5)))
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.hairline, lineWidth: 1))
                }
            }

            Divider().overlay(Theme.hairline).padding(.vertical, 4)

            GroupTitle(title: "Issue trackers", detail: "Paste a Linear or Jira link into a new thread, or ask the coordinator to pick up your issues, and the thread starts with the issue's text.")
            ForEach(Array(IssueSource.allCases.enumerated()), id: \.element) { index, source in
                if index > 0 { Divider().overlay(Theme.hairline) }
                TrackerRow(model: model, source: source)
            }
        }
        .onAppear { model.refreshGitHosts() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            // Back from a sign-in in Terminal.
            model.refreshGitHosts()
        }
    }
}

/// A round mark with an initial, tinted.
private struct ConnectionMark: View {
    var letter: String
    var tint: Color

    var body: some View {
        Text(letter)
            .font(Theme.ui(12, .bold))
            .foregroundStyle(tint)
            .frame(width: 24, height: 24)
            .background(Circle().fill(tint.opacity(0.16)))
            .overlay(Circle().stroke(tint.opacity(0.45), lineWidth: 0.5))
    }
}

private struct ConnectedPill: View {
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
        .fixedSize()
    }
}

/// One row: mark, name and status, the pill, and its action.
private struct ConnectionRow<Actions: View>: View {
    var mark: ConnectionMark
    var title: String
    var detail: String
    var connected: Bool
    @ViewBuilder var actions: Actions

    var body: some View {
        HStack(spacing: 9) {
            mark
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(Theme.ui(13.5, .semibold)).foregroundStyle(Theme.textPrimary)
                Text(detail).font(Theme.ui(11)).foregroundStyle(Theme.textTertiary).lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            ConnectedPill(connected: connected)
            actions.controlSize(.small)
        }
        .padding(.vertical, 2)
    }
}

private struct GitHostRow: View {
    var model: ProjectsModel
    var host: GitHost
    @Environment(\.openURL) private var openURL

    private var state: SignInState { model.gitHosts[host] ?? .checking }
    /// No `gh`, so GitHub goes through Sign in with GitHub.
    private var signInWithGitHub: Bool { host == .github && state == .notInstalled }

    var body: some View {
        ConnectionRow(
            mark: ConnectionMark(letter: String(host.displayName.prefix(1)), tint: host == .github ? Theme.textSecondary : Theme.busy),
            title: host.displayName,
            detail: detail,
            connected: state.isSignedIn || (signInWithGitHub && model.githubLogin != nil)
        ) {
            if signInWithGitHub {
                if model.githubLogin != nil {
                    Button("Sign out") { model.signOutOfGitHub() }
                        .pointingHandCursor()
                        .help("Removes the sign-in from your keychain. Revoke OpenConvoy on GitHub too to end it there.")
                }
            } else {
                switch state {
                case .checking:
                    ProgressView().controlSize(.small)
                case .notInstalled:
                    Button("Install \(host.command)…") { openURL(host.installURL) }
                        .pointingHandCursor()
                        .help("Opens the install guide. OpenConvoy looks again when you come back.")
                case .signedOut, .unknown:
                    Button("Sign in…") { model.signIn(host) }
                        .buttonStyle(.borderedProminent)
                        .pointingHandCursor()
                        .help("Runs \(host.command) auth login in Terminal")
                case .signedIn:
                    Button("Add account…") { model.signIn(host) }
                        .pointingHandCursor()
                        .help("Runs \(host.command) auth login in Terminal, for another account or a self-hosted server")
                }
            }
        }
    }

    private var detail: String {
        if signInWithGitHub {
            if let login = model.githubLogin { return "Signed in with GitHub · \(login). No gh needed." }
            return "No GitHub CLI on this Mac. Sign in with GitHub, or install gh."
        }
        switch state {
        case .checking: return "Checking \(host.command)…"
        case .notInstalled: return "The \(host.displayName) CLI (\(host.command)) isn't installed."
        case .signedOut, .unknown: return "\(host.command) is installed, not signed in."
        case .signedIn(let who): return who.map { "Signed in · \($0)" } ?? "Signed in"
        }
    }
}

private struct TrackerRow: View {
    var model: ProjectsModel
    var source: IssueSource
    @State private var editing = false

    private var credentials: IssueCredentials {
        _ = model.trackersChanged
        return model.credentials.issueCredentials()
    }

    private var connected: Bool { credentials.isConnected(source) }

    var body: some View {
        ConnectionRow(
            mark: ConnectionMark(letter: String(source.displayName.prefix(1)), tint: source == .linear ? Theme.labOther : Theme.accent),
            title: source.displayName,
            detail: detail,
            connected: connected
        ) {
            Button(connected ? "Change…" : "Connect…") { editing = true }
                .pointingHandCursor()
                .sheet(isPresented: $editing) {
                    switch source {
                    case .linear: LinearSheet(model: model)
                    case .jira: JiraSheet(model: model)
                    }
                }
        }
    }

    private var detail: String {
        let stored = model.credentials.hasStoredToken(for: source)
        switch source {
        case .linear:
            guard connected else { return "Add a personal API key." }
            return stored ? "API key in the keychain" : "API key from the environment"
        case .jira:
            guard connected else { return "Add your site and an API token." }
            let site = IssueCredentials.normalizedSite(credentials.jiraSite ?? "")
            return site.replacingOccurrences(of: "https://", with: "") + (stored ? "" : " · token from the environment")
        }
    }
}

/// Adds, changes or removes the Linear API key.
private struct LinearSheet: View {
    var model: ProjectsModel
    @State private var key = ""
    @State private var result: String?
    @State private var testing = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    private var stored: Bool {
        _ = model.trackersChanged
        return model.credentials.hasStoredToken(for: .linear)
    }

    var body: some View {
        SheetFrame(
            title: stored ? "Change your Linear key" : "Connect Linear",
            subtitle: "A personal API key, kept in your login keychain. OpenConvoy sends it only to Linear, to read issues."
        ) {
            VStack(alignment: .leading, spacing: 10) {
                SecureField("lin_api_…", text: $key).boxedField().onSubmit(save)
                TokenLink(source: .linear)
                if let result { TestResult(text: result) }
            }
        } footer: {
            if stored {
                Button("Disconnect", role: .destructive) {
                    model.setLinearKey(nil)
                    dismiss()
                }
                .pointingHandCursor()
            }
            Spacer()
            SecondaryButton(title: "Cancel") { dismiss() }
            PrimaryButton(title: testing ? "Checking…" : "Save", isEnabled: !trimmed.isEmpty && !testing, action: save)
        }
    }

    private var trimmed: String { key.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func save() {
        guard !trimmed.isEmpty else { return }
        model.setLinearKey(trimmed)
        testing = true
        Task {
            let answer = await model.testTracker(.linear)
            testing = false
            if answer.hasPrefix("Connected") { dismiss() } else { result = answer }
        }
    }
}

/// Adds, changes or removes the Jira site, email and token.
private struct JiraSheet: View {
    var model: ProjectsModel
    @State private var site = ""
    @State private var email = ""
    @State private var token = ""
    @State private var result: String?
    @State private var testing = false
    @Environment(\.dismiss) private var dismiss

    private var stored: Bool {
        _ = model.trackersChanged
        return model.credentials.hasStoredToken(for: .jira)
    }

    var body: some View {
        SheetFrame(
            title: stored ? "Change Jira" : "Connect Jira",
            subtitle: "Jira Cloud takes your Atlassian email and an API token. For Jira Data Center, leave the email empty and paste a personal access token. The token is kept in your login keychain."
        ) {
            VStack(alignment: .leading, spacing: 12) {
                FormField(label: "Site") {
                    TextField("acme.atlassian.net", text: $site).boxedField()
                }
                FormField(label: "Email", hint: "Empty for a Data Center personal access token.") {
                    TextField("you@acme.com", text: $email).boxedField()
                }
                FormField(label: "API token", hint: stored ? "Leave empty to keep the saved token." : nil) {
                    SecureField("Paste a token", text: $token).boxedField().onSubmit(save)
                }
                TokenLink(source: .jira)
                if let result { TestResult(text: result) }
            }
        } footer: {
            if stored {
                Button("Disconnect", role: .destructive) {
                    model.setJira(site: nil, email: nil, token: nil)
                    dismiss()
                }
                .pointingHandCursor()
            }
            Spacer()
            SecondaryButton(title: "Cancel") { dismiss() }
            PrimaryButton(title: testing ? "Checking…" : "Save", isEnabled: canSave && !testing, action: save)
        }
        .onAppear {
            let current = model.credentials.issueCredentials()
            site = current.jiraSite ?? ""
            email = current.jiraEmail ?? ""
        }
    }

    private var canSave: Bool {
        !site.trimmingCharacters(in: .whitespaces).isEmpty
            && (stored || !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    private func save() {
        guard canSave else { return }
        model.setJira(site: site, email: email, token: token)
        testing = true
        Task {
            let answer = await model.testTracker(.jira)
            testing = false
            if answer.hasPrefix("Connected") { dismiss() } else { result = answer }
        }
    }
}

private struct TokenLink: View {
    var source: IssueSource
    @Environment(\.openURL) private var openURL

    var body: some View {
        Button {
            openURL(source.tokenURL)
        } label: {
            Label("Make a token on \(source.tokenURL.host ?? source.displayName)", systemImage: "arrow.up.right.square")
                .font(Theme.ui(12))
        }
        .buttonStyle(.plain)
        .foregroundStyle(Theme.accent)
        .pointingHandCursor()
    }
}

/// Why a token didn't work: it stays saved, so the person can fix it or
/// disconnect.
private struct TestResult: View {
    var text: String

    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle")
            .font(Theme.ui(11.5))
            .foregroundStyle(Theme.danger)
            .fixedSize(horizontal: false, vertical: true)
    }
}
