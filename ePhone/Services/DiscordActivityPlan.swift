//
//  DiscordActivityPlan.swift
//  ePhone
//
//  What ePhone shows on Discord, and how the helper's login and account text
//  are read. Foundation only, so the host tests compile it.
//

import Foundation

/// The Discord sign-in saved in this iPhone's Keychain. expiresAt is Unix seconds.
struct DiscordLogin: Codable, Equatable {
    var access: String
    var refresh: String
    var expiresAt: Int64
}

/// The signed-in Discord user.
struct DiscordAccount: Equatable {
    var name: String
    var avatarURL: String
}

/// The Rich Presence activity sent to the helper. Starts are Unix seconds.
struct DiscordActivity: Equatable {
    var systemName: String
    var startSeconds: Int64
}

/// Status numbers returned by the helper's C ABI.
enum DiscordBridgeStatus {
    static let disconnected = 1
    static let connecting = 3
    static let connected = 4
    static let failed = 5
}

enum DiscordActivityPlan {
    /// Nil means clear the status. The status shows only while the feature is
    /// on, ePhone is in front and a phone is running. The session shows it
    /// only after Discord is connected.
    static func wanted(foreground: Bool,
                       enabled: Bool,
                       systemName: String?,
                       startedAt: Date?) -> DiscordActivity? {
        guard foreground, enabled,
              let systemName, let startedAt else { return nil }
        let clean = systemName.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = clean.isEmpty ? "a phone" : String(clean.prefix(100))
        return DiscordActivity(systemName: name,
                               startSeconds: max(0, Int64(startedAt.timeIntervalSince1970)))
    }

    /// Reads the helper's "access \x1F refresh \x1F expiry" text.
    static func login(_ text: String) -> DiscordLogin? {
        let fields = text.split(separator: "\u{1F}", omittingEmptySubsequences: false).map(String.init)
        guard fields.count == 3, !fields[0].isEmpty, let expiresAt = Int64(fields[2]) else { return nil }
        return DiscordLogin(access: fields[0], refresh: fields[1], expiresAt: expiresAt)
    }

    /// Reads the helper's "name \x1F avatar URL" text.
    static func me(_ text: String) -> DiscordAccount? {
        let fields = text.split(separator: "\u{1F}", omittingEmptySubsequences: false).map(String.init)
        guard fields.count == 2, !fields[0].isEmpty else { return nil }
        return DiscordAccount(name: fields[0], avatarURL: fields[1])
    }
}
