//
//  DiscordPresenceService.swift
//  ePhone
//
//  One entry point for Discord Rich Presence. The app never links Discord's
//  SDK: DiscordBridge loads ePhoneDiscord.framework with dlopen only on iOS
//  15.1 or later. The feature stays off and unavailable on iOS 15.0 and 15.0.1.
//

import Foundation
#if canImport(UIKit)
import UIKit
#endif

extension Notification.Name {
    /// Posted on the main thread when the link state, account, notice or active phone changes.
    static let ePhoneDiscordPresenceChanged = Notification.Name("ePhoneDiscordPresenceChanged")
}

final class DiscordPresenceService {
    /// The running phone that Rich Presence shows.
    struct ActivePhone: Equatable {
        let instanceID: UUID
        let systemName: String
        let startedAt: Date
    }

    enum Availability: Equatable {
        case ready
        case needsIOS151
        case notInBuild
    }

    static let shared = DiscordPresenceService()

    /// The minimum age for Discord Rich Presence, from Discord's terms.
    static let minimumAge = 13

    private let session: DiscordSession?
    private let defaults = UserDefaults.standard

    /// The running phone, or nil when no phone runs.
    private(set) var activePhone: ActivePhone? {
        didSet { if activePhone != oldValue { notifyChanged() } }
    }

    /// True while the app is in the foreground. The helper starts while the
    /// app is active, so it starts true.
    private(set) var isForeground = true

    /// The account link state. Updated on the main thread. When the helper is
    /// not available, `availability` says why and the account section stays hidden.
    var link: DiscordSession.State { session?.state ?? .signedOut }

    /// The signed-in Discord user while connected.
    var account: DiscordAccount? { session?.account }

    /// A short message for the settings screen after a sign-in problem or save
    /// warning. Technical details go to Settings -> Error log.
    var notice: String? { session?.notice }

    private convenience init() {
        self.init(bridge: DiscordBridge.shared, store: DiscordKeychain.shared)
    }

    /// Used by the host tests with a fake bridge and store.
    init(bridge: DiscordBridgeProtocol?, store: DiscordTokenStore) {
        guard let bridge else {
            session = nil
            return
        }
        let created = DiscordSession(bridge: bridge, store: store)
        session = created
        created.onChange = { [weak self] in self?.notifyChanged() }
        created.onError = { [weak self] message, context in self?.recordError(message, context: context) }
    }

    /// True only when the helper framework is in this build and the system can
    /// run it. A build without the SDK has this false. On iOS 15.0 and 15.0.1
    /// the helper is never loaded.
    static var availability: Availability {
        if !DiscordBridge.supportedOnThisSystem { return .needsIOS151 }
        return DiscordBridge.shared == nil ? .notInBuild : .ready
    }

    /// True only when this instance has a bridge. The shared instance has one
    /// only in a build with the helper on a supported system.
    var isUsable: Bool { session != nil }

    /// True after the user confirmed that they are 13 or older.
    var isAgeConfirmed: Bool {
        defaults.bool(forKey: AppPreferences.discordAgeConfirmedKey)
    }

    /// True only when the helper can run, the user turned on the opt-in
    /// switch, and the age confirmation is saved. The toggle is off by default.
    var isEnabled: Bool {
        isUsable && isAgeConfirmed && defaults.bool(forKey: AppPreferences.discordPresenceEnabledKey)
    }

    // MARK: - Launch and opt-in

    /// Reconnects a saved sign-in when the user already turned the feature on.
    /// Calling it again does nothing.
    func appDidLaunch() {
        guard let session, isEnabled, !session.isRunning else { return }
        connectSavedOrWait()
    }

    /// Turns the feature on after the user confirms the age requirement.
    func enableWithAgeConfirmation() {
        guard let session else { return }
        defaults.set(true, forKey: AppPreferences.discordAgeConfirmedKey)
        defaults.set(true, forKey: AppPreferences.discordPresenceEnabledKey)
        session.clearNotice()
        if session.isRunning { session.stopNow() }
        connectSavedOrWait()
    }

    /// Turns the opt-in switch off or on. Turning it off clears the status and
    /// stops the connection, but keeps the saved sign-in for later. Turning it
    /// on needs a saved age confirmation.
    func setOptIn(_ enabled: Bool) {
        guard let session else { return }
        if enabled && !isAgeConfirmed { return }
        defaults.set(enabled, forKey: AppPreferences.discordPresenceEnabledKey)
        session.clearNotice()
        if enabled {
            if session.isRunning && session.state == .signedOut { session.stopNow() }
            if session.isRunning {
                applyDesired()
            } else {
                connectSavedOrWait()
            }
        } else {
            applyDesired()
            session.disconnectAfterClear()
        }
    }

    // MARK: - Account linking

    /// Opens Discord's sign-in. The user must have turned on the feature and
    /// confirmed the age requirement first.
    func signIn() {
        guard let session, isEnabled, session.state != .signingIn else { return }
        if session.isRunning { session.stopNow() }
        session.startSignIn()
        applyDesired()
    }

    /// Stops a sign-in that is still waiting for Discord.
    func cancelSignIn() {
        session?.cancelSignIn()
    }

    /// Removes the saved sign-in from this iPhone and clears the status. The
    /// clear goes out before the client stops, so friends do not keep seeing
    /// the last status.
    func unlink() {
        session?.unlink()
    }

    /// Discord's sign-in callback. The SDK wraps the app delegate to catch the
    /// answer, but a SwiftUI scene delivers the URL to onOpenURL, so it is
    /// handed on here and kept away from other URL handlers.
    func handleOpenURL(_ url: URL) -> Bool {
#if canImport(UIKit)
        guard url.scheme?.lowercased().hasPrefix("discord-") == true else { return false }
        let app = UIApplication.shared
        _ = app.delegate?.application?(app, open: url, options: [:])
        return true
#else
        _ = url
        return false
#endif
    }

    // MARK: - Phone and app state

    /// Called on the main thread when a phone starts running.
    func phoneDidStart(instanceID: UUID, systemName: String, startedAt: Date = Date()) {
        activePhone = ActivePhone(instanceID: instanceID, systemName: systemName, startedAt: startedAt)
        applyDesired()
    }

    /// Called on the main thread when a phone stops, fails or starts a new
    /// boot. A stop from another phone leaves the active phone alone.
    func phoneDidStop(instanceID: UUID) {
        guard activePhone?.instanceID == instanceID else { return }
        activePhone = nil
        applyDesired()
    }

    /// Called on the main thread when the app enters the background. The
    /// active phone and its start time stay, so it can be shown again with the
    /// same clock when the app returns. The status clears first.
    func appDidEnterBackground() {
        guard isForeground else { return }
        isForeground = false
        applyDesired()
        session?.enterBackground()
    }

    /// Called on the main thread when the app becomes active again.
    func appDidBecomeActive() {
        guard !isForeground else { return }
        isForeground = true
        session?.leaveBackground()
        applyDesired()
    }

    // MARK: - Desired presence

    private func connectSavedOrWait() {
        guard let session, isEnabled else { return }
        session.connectSaved()
        applyDesired()
    }

    private func applyDesired() {
        guard let session else { return }
        let want = DiscordActivityPlan.wanted(
            foreground: isForeground,
            enabled: isEnabled,
            systemName: activePhone?.systemName,
            startedAt: activePhone?.startedAt
        )
        session.setWanted(want)
    }

    /// Internal so the host tests can drive one poll without a running timer.
    func poll() {
        session?.poll()
    }

    private func recordError(_ message: String, context: String) {
        ErrorLogStore.record(area: "Discord", context: context, message: message)
    }

    private func notifyChanged() {
        let post = {
            NotificationCenter.default.post(name: .ePhoneDiscordPresenceChanged, object: self)
        }
        if Thread.isMainThread {
            post()
        } else {
            DispatchQueue.main.async(execute: post)
        }
    }
}
