//
//  DiscordKeychain.swift
//  ePhone
//
//  Saves the Discord sign-in in this iPhone's Keychain, never synced and never
//  included in a backup.
//

import Foundation

#if canImport(Security)
import Security
#endif

final class DiscordKeychain: DiscordTokenStore {
    static let shared = DiscordKeychain()

    private init() {}

#if canImport(Security)
    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "com.ephone.app.discord",
        kSecAttrAccount as String: "login"
    ]

    func load() -> DiscordLogin? {
        var read = Self.query
        read[kSecReturnData as String] = true
        read[kSecMatchLimit as String] = kSecMatchLimitOne
        var found: CFTypeRef?
        guard SecItemCopyMatching(read as CFDictionary, &found) == errSecSuccess,
              let data = found as? Data,
              let login = try? JSONDecoder().decode(DiscordLogin.self, from: data),
              !login.access.isEmpty else { return nil }
        return login
    }

    @discardableResult
    func save(_ login: DiscordLogin) -> Bool {
        guard let data = try? JSONEncoder().encode(login) else { return false }
        var add = Self.query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        var status = SecItemAdd(add as CFDictionary, nil)
        if status == errSecDuplicateItem {
            status = SecItemUpdate(Self.query as CFDictionary,
                                   [kSecValueData as String: data] as CFDictionary)
        }
        return status == errSecSuccess
    }

    func delete() {
        SecItemDelete(Self.query as CFDictionary)
    }
#else
    func load() -> DiscordLogin? { nil }

    @discardableResult
    func save(_ login: DiscordLogin) -> Bool { false }

    func delete() {}
#endif
}
