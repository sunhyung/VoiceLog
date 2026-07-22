import Foundation
import Security

/// Stores provider API keys in the Keychain.
///
/// Not `UserDefaults`. A key in the preferences plist is a plain-text secret sitting in a file
/// that syncs to backups and is readable by anything running as the user; the Keychain is the
/// only place on this platform actually meant to hold one.
///
/// `…ThisDeviceOnly` accessibility keeps keys off iCloud Keychain and out of restores onto
/// another Mac — a key the user pasted into this app should not silently appear elsewhere.
public enum APIKeyStore {

    private static let service = "app.voicelog.llm"

    public static func key(for provider: LLMProvider) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: provider.rawValue,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]

        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
            let data = item as? Data,
            let key = String(data: data, encoding: .utf8)
        else { return nil }

        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    public static func hasKey(for provider: LLMProvider) -> Bool {
        key(for: provider) != nil
    }

    /// Saves `key`, or removes the stored one when `key` is `nil` or blank.
    ///
    /// Treating blank as "remove" matters because the settings field is how a user revokes a
    /// key: clearing the box has to actually clear the Keychain, not store an empty string that
    /// later reads back as a configured-but-broken provider.
    @discardableResult
    public static func setKey(_ key: String?, for provider: LLMProvider) -> Bool {
        let trimmed = key?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmed.isEmpty else { return removeKey(for: provider) }
        guard let data = trimmed.data(using: .utf8) else { return false }

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: provider.rawValue,
        ]

        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]

        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecSuccess { return true }
        guard status == errSecItemNotFound else { return false }

        return SecItemAdd(query.merging(attributes) { $1 } as CFDictionary, nil) == errSecSuccess
    }

    @discardableResult
    public static func removeKey(for provider: LLMProvider) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: provider.rawValue,
        ]
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
}
