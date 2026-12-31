import AppKit
import DesignSystem
import ProjectKit
import Security
import SwiftUI

/// The token from Sign in with GitHub, in the login keychain.
extension KeychainCredentials {
    static let githubService = "OpenConvoy GitHub"
    static let githubLoginKey = "openconvoy.githubLogin"

    public func githubToken() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.githubService,
            kSecAttrAccount as String: "token",
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        let token = String(decoding: data, as: UTF8.self)
        return token.isEmpty ? nil : token
    }

    /// Saves the token; nil removes it.
    public func setGitHubToken(_ token: String?) {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.githubService,
            kSecAttrAccount as String: "token",
        ]
        SecItemDelete(base as CFDictionary)
        guard let token, !token.isEmpty else { return }
        var item = base
        item[kSecValueData as String] = Data(token.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(item as CFDictionary, nil)
    }
}

/// Where Sign in with GitHub stands.
public enum GitHubSignInState: Equatable {
    case idle
    /// Asking GitHub for a code.
    case starting
    /// The code is showing; waiting for the person to enter it on GitHub.
    case waiting(GitHubDeviceFlow.Code)
    case failed(String)
}

/// Sign in with GitHub, for Macs without `gh`: GitHub's device flow, the
/// token kept in the keychain.
extension ProjectsModel {
    /// Whether this Mac reaches GitHub through Sign in with GitHub rather
    /// than `gh`.
    var usesGitHubSignIn: Bool { gitHosts[.github] == .notInstalled }

    /// Starts the device flow: shows the code, copies it, opens GitHub's
    /// page, and waits for the person to approve.
    public func signInWithGitHub() {
        githubSignInTask?.cancel()
        guard let clientID = GitHubDeviceFlow.clientID else {
            githubSignIn = .failed("This build of OpenConvoy has no GitHub app client ID yet. Install the GitHub CLI instead, or set OPENCONVOY_GITHUB_CLIENT_ID.")
            return
        }
        githubSignIn = .starting
        githubSignInTask = Task {
            do {
                let code = try await GitHubDeviceFlow.start(clientID: clientID)
                guard !Task.isCancelled else { return }
                self.githubSignIn = .waiting(code)
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(code.userCode, forType: .string)
                NSWorkspace.shared.open(code.verificationURL)
                let token = try await GitHubDeviceFlow.token(for: code, clientID: clientID)
                guard !Task.isCancelled else { return }
                let login = try? await GitHubAPI(token: token).login()
                self.credentials.setGitHubToken(token)
                self.githubLogin = login ?? "GitHub"
                UserDefaults.standard.set(self.githubLogin, forKey: KeychainCredentials.githubLoginKey)
                self.githubSignIn = .idle
                self.githubRepositories = .idle
                self.loadGitHubRepositories(force: true)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                self.githubSignIn = .failed(error.localizedDescription)
            }
        }
    }

    public func cancelGitHubSignIn() {
        githubSignInTask?.cancel()
        githubSignInTask = nil
        githubSignIn = .idle
    }

    /// Forgets the token. GitHub keeps listing OpenConvoy under the
    /// account's authorized apps until it is revoked there.
    public func signOutOfGitHub() {
        credentials.setGitHubToken(nil)
        githubLogin = nil
        UserDefaults.standard.removeObject(forKey: KeychainCredentials.githubLoginKey)
        githubRepositories = .idle
    }
}

/// The sign-in button, and the code to enter while it waits. Used in
/// Settings ▸ Connections and in the repository picker.
struct GitHubSignInPanel: View {
    var model: ProjectsModel
    /// Also offers the GitHub CLI, for people who'd rather use it.
    var offersCLI = true

    var body: some View {
        switch model.githubSignIn {
        case .idle:
            VStack(spacing: 8) {
                Button("Sign in with GitHub…") { model.signInWithGitHub() }
                    .buttonStyle(.borderedProminent)
                    .pointingHandCursor()
                if offersCLI {
                    Button("Or install the GitHub CLI") { NSWorkspace.shared.open(GitHost.github.installURL) }
                        .buttonStyle(.link).font(Theme.ui(11.5))
                        .pointingHandCursor()
                }
            }
        case .starting:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Asking GitHub for a code…").font(Theme.ui(12)).foregroundStyle(Theme.textSecondary)
            }
        case .waiting(let code):
            VStack(spacing: 10) {
                Text("Enter this code on GitHub").font(Theme.ui(12.5, .medium)).foregroundStyle(Theme.textPrimary)
                Text(code.userCode)
                    .font(Theme.mono(22, .semibold))
                    .tracking(2)
                    .foregroundStyle(Theme.textPrimary)
                    .textSelection(.enabled)
                    .padding(.horizontal, 16).padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Theme.fill))
                Text("It's copied. GitHub opened in your browser: paste it there and approve OpenConvoy.")
                    .font(Theme.ui(11.5)).foregroundStyle(Theme.textTertiary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Button("Copy code") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(code.userCode, forType: .string)
                    }
                    Button("Open GitHub") { NSWorkspace.shared.open(code.verificationURL) }
                    Button("Cancel") { model.cancelGitHubSignIn() }
                }
                .controlSize(.small)
                .pointingHandCursor()
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text("Waiting for you to approve…").font(Theme.ui(11)).foregroundStyle(Theme.textTertiary)
                }
            }
        case .failed(let message):
            VStack(spacing: 8) {
                Text(message).font(Theme.ui(11.5)).foregroundStyle(Theme.danger)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Try again") { model.signInWithGitHub() }
                    .controlSize(.small)
                    .pointingHandCursor()
            }
        }
    }
}
