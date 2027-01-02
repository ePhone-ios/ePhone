//
//  AppPreferences.swift
//  ePhone
//
//  User preferences shared by Settings and the emulator screens.
//

import Foundation
import SwiftUI

enum AppPreferences {
    /// UserDefaults key for the Settings toggle that hides the phone frame
    /// and shows only the screen while a phone runs.
    static let fullScreenEmulationKey = "ephone.fullScreenEmulation"
    /// UserDefaults key for the Settings toggle that plays sound from QEMU
    /// phones on the iPhone speakers. On by default.
    static let soundEnabledKey = "ephone.guestSound"
    /// UserDefaults key for the Settings appearance choice: light, dark or
    /// system.
    static let appearanceKey = "ephone.appearance"
    /// UserDefaults key for the Settings toggle that shares a phone's Rich
    /// Presence on Discord. Off by default.
    static let discordPresenceEnabledKey = "ephone.discordRichPresence"
    /// UserDefaults key that records the user's 13+ age confirmation for
    /// Discord Rich Presence. Not set by default.
    static let discordAgeConfirmedKey = "ephone.discordAgeConfirmed"
}

/// Appearance choices in Settings -> User customisation.
enum AppAppearance: String, CaseIterable, Identifiable {
    case light
    case dark
    case system

    var id: String { rawValue }

    var title: String {
        switch self {
        case .light: return "Light"
        case .dark: return "Dark"
        case .system: return "System"
        }
    }

    /// The colour scheme to force, or nil to follow the iPhone setting.
    var colorScheme: ColorScheme? {
        switch self {
        case .light: return .light
        case .dark: return .dark
        case .system: return nil
        }
    }
}

/// Applies the appearance choice to a screen or a sheet.
private struct AppAppearanceModifier: ViewModifier {
    @AppStorage(AppPreferences.appearanceKey) private var appearance = AppAppearance.system.rawValue

    func body(content: Content) -> some View {
        content.preferredColorScheme(AppAppearance(rawValue: appearance)?.colorScheme)
    }
}

extension View {
    /// Follows Settings -> User customisation -> Appearance.
    func appAppearance() -> some View {
        modifier(AppAppearanceModifier())
    }

    /// Hides the status bar and the home indicator while a phone runs in
    /// full-screen emulation.
    @ViewBuilder
    func emulatorSystemChrome(fullScreen: Bool) -> some View {
        if #available(iOS 16.0, *) {
            self.statusBar(hidden: fullScreen)
                .persistentSystemOverlays(fullScreen ? .hidden : .automatic)
        } else {
            self.statusBar(hidden: fullScreen)
        }
    }
}
