import Foundation
import ProjectKit
import Security

/// The Linear key and the Jira token in the login keychain, the Jira site
/// and email in user defaults, with the environment as a fallback.
extension KeychainCredentials: IssueCredentialSource {
    static let issueService = "OpenConvoy issue trackers"
    static let jiraSiteKey = "openconvoy.jiraSite"
    static let jiraEmailKey = "openconvoy.jiraEmail"

    public func issueCredentials() -> IssueCredentials {
        let environment = EnvironmentIssueCredentials().issueCredentials()
        let defaults = UserDefaults.standard
        let site = defaults.string(forKey: Self.jiraSiteKey).flatMap { $0.isEmpty ? nil : $0 }
        return IssueCredentials(
            linearKey: Self.readSecret("linear") ?? environment.linearKey,
            jiraSite: site ?? environment.jiraSite,
            // The email belongs with the site it was saved for.
            jiraEmail: site != nil ? defaults.string(forKey: Self.jiraEmailKey) : environment.jiraEmail,
            jiraToken: Self.readSecret("jira") ?? environment.jiraToken
        )
    }

    /// Whether the tracker's token is in the keychain, as opposed to the
    /// environment.
    public func hasStoredToken(for source: IssueSource) -> Bool {
        Self.readSecret(source.rawValue) != nil
    }

    public func setLinearKey(_ key: String?) {
        Self.writeSecret(key, account: "linear")
    }

    /// Saves Jira's site, email and token; nil or empty clears them.
    public func setJira(site: String?, email: String?, token: String?) {
        let defaults = UserDefaults.standard
        let site = site.map(IssueCredentials.normalizedSite) ?? ""
        defaults.set(site.isEmpty ? nil : site, forKey: Self.jiraSiteKey)
        let email = email?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        defaults.set(email.isEmpty ? nil : email, forKey: Self.jiraEmailKey)
        // No site disconnects Jira; an empty token while a site is kept
        // means "keep the one saved".
        if site.isEmpty {
            Self.writeSecret(nil, account: "jira")
        } else if let token, !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            Self.writeSecret(token, account: "jira")
        }
    }

    private static func writeSecret(_ value: String?, account: String) {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: issueService,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(base as CFDictionary)
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmed.isEmpty else { return }
        var item = base
        item[kSecValueData as String] = Data(trimmed.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(item as CFDictionary, nil)
    }

    private static func readSecret(_ account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: issueService,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        let value = String(decoding: data, as: UTF8.self)
        return value.isEmpty ? nil : value
    }
}
