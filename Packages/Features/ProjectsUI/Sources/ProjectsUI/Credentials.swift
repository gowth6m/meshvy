import Foundation
import ProjectKit
import Security

/// API keys in the login keychain, with the environment as a fallback, and
/// the local server's address in user defaults.
public final class KeychainCredentials: CredentialSource, @unchecked Sendable {
    private let service = "OpenConvoy model keys"
    private let lock = NSLock()
    private var cache: [Provider: String?] = [:]
    private let environment = EnvironmentCredentials()

    public init() {}

    public func apiKey(for provider: Provider) -> String? {
        lock.lock()
        if let cached = cache[provider] {
            lock.unlock()
            return cached ?? environment.apiKey(for: provider)
        }
        lock.unlock()
        let stored = read(provider)
        lock.lock()
        cache[provider] = .some(stored)
        lock.unlock()
        return stored ?? environment.apiKey(for: provider)
    }

    /// Whether the key comes from the keychain, as opposed to the environment.
    public func hasStoredKey(for provider: Provider) -> Bool { read(provider) != nil }

    public func setKey(_ key: String?, for provider: Provider) {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: provider.rawValue,
        ]
        SecItemDelete(base as CFDictionary)
        let trimmed = key?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmed.isEmpty {
            var item = base
            item[kSecValueData as String] = Data(trimmed.utf8)
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            SecItemAdd(item as CFDictionary, nil)
        }
        lock.lock()
        cache[provider] = .some(trimmed.isEmpty ? nil : trimmed)
        lock.unlock()
    }

    private func read(_ provider: Provider) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: provider.rawValue,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        let key = String(decoding: data, as: UTF8.self)
        return key.isEmpty ? nil : key
    }

    public static let localURLKey = "openconvoy.localServerURL"

    public var localServerURL: URL {
        UserDefaults.standard.string(forKey: Self.localURLKey).flatMap(URL.init(string:))
            ?? environment.localServerURL
    }
}
