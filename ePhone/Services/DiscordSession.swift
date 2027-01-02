//
//  DiscordSession.swift
//  ePhone
//
//  Owns the Discord helper client, sign-in, token saving, timers and status
//  updates. The presence service above it decides when Discord should show
//  ePhone and what other people see.
//

import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// The helper's C ABI. DiscordBridge implements this in the app; the host tests
/// use a small fake.
protocol DiscordBridgeProtocol: AnyObject {
    func start(login: DiscordLogin?)
    func authorize()
    func takeToken() -> String
    var status: Int { get }
    var error: String { get }
    func takePresenceError() -> String
    func setActivity(_ activity: DiscordActivity)
    func clearActivity()
    var me: String { get }
    func pump()
    func stop()
}

/// Secure storage for the Discord sign-in.
protocol DiscordTokenStore: AnyObject {
    func load() -> DiscordLogin?
    @discardableResult func save(_ login: DiscordLogin) -> Bool
    func delete()
}

/// Runs one helper client at a time. All calls and callbacks stay on the main thread.
final class DiscordSession {
    enum State: Equatable {
        case signedOut
        case signingIn
        case connecting
        case connected
    }

    private enum Sent: Equatable {
        case nothing
        case cleared
        case activity(DiscordActivity)
    }

    // The SDK wants draining often; it is cheap when idle.
    private static let pumpInterval: TimeInterval = 0.05
    private static let pollInterval: TimeInterval = 1
    // Long enough for the Discord app or the browser.
    private static let signInWindow: TimeInterval = 5 * 60
    // Polls spent short of connected before the client is started again, doubling while it keeps failing.
    private static let stuckPolls = 20
    private static let stuckPollsMax = 80
    // Time given to send a clear before iOS suspends the app or the client stops.
    private static let flushTime: TimeInterval = 1.5

    private let bridge: DiscordBridgeProtocol
    private let store: DiscordTokenStore

    /// Called when the state, account or notice changes.
    var onChange: (() -> Void)?
    /// Called with a message and a short context for the error log.
    var onError: ((_ message: String, _ context: String) -> Void)?

    private(set) var state: State = .signedOut
    private(set) var account: DiscordAccount?
    private(set) var notice: String?
    private(set) var isRunning = false

    private var active = true
    private var wanted: DiscordActivity?
    private var sent: Sent = .nothing
    private var signInDeadline: Date?
    private var waitingPolls = 0
    private var stuckLimit = DiscordSession.stuckPolls
    private var pumpTimer: Timer?
    private var pollTimer: Timer?
    private var flushGeneration = 0
    private var pendingStopGeneration = 0
    private var changeDepth = 0
    private var pendingChange = false
#if canImport(UIKit)
    private var flushTask = UIBackgroundTaskIdentifier.invalid
#endif

    init(bridge: DiscordBridgeProtocol, store: DiscordTokenStore) {
        self.bridge = bridge
        self.store = store
    }

    // MARK: - Commands

    /// Starts the saved sign-in if there is one. Returns false when no login is saved.
    @discardableResult
    func connectSaved() -> Bool {
        guard let login = store.load() else {
            performChanges {
                setState(.signedOut)
                setAccount(nil)
            }
            return false
        }
        setState(.connecting)
        begin(login)
        return true
    }

    /// Starts a new Discord sign-in. The caller checks the opt-in and age first.
    func startSignIn() {
        cancelPendingStop()
        performChanges {
            setNotice(nil)
            setAccount(nil)
            setState(.signingIn)
        }
        begin(nil)
        bridge.authorize()
        signInDeadline = Date().addingTimeInterval(Self.signInWindow)
    }

    func cancelSignIn() {
        guard state == .signingIn, isRunning else { return }
        end(.signedOut, notice: nil)
    }

    /// Removes the saved sign-in and clears the status before stopping.
    func unlink() {
        store.delete()
        disconnectAfterClear()
    }

    /// Stops the helper and cancels a pending stop.
    func stopNow() {
        end(.signedOut, notice: nil)
    }

    func clearNotice() {
        setNotice(nil)
    }

    /// Clears the status and stops after a short flush. Used when the opt-in switch goes off.
    func disconnectAfterClear() {
        cancelPendingStop()
        wanted = nil
        var scheduled = false
        performChanges {
            setNotice(nil)
            if isRunning {
                if sent != .cleared {
                    bridge.clearActivity()
                    sent = .cleared
                }
                setState(.signedOut)
                setAccount(nil)
                scheduled = true
            } else {
                setState(.signedOut)
                setAccount(nil)
            }
        }
        guard scheduled else { return }
        let generation = pendingStopGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.flushTime) { [weak self] in
            guard let self, self.pendingStopGeneration == generation else { return }
            self.end(.signedOut, notice: nil)
        }
    }

    /// Sets what to show while connected. Nil clears the status.
    func setWanted(_ activity: DiscordActivity?) {
        wanted = activity
        applyPresence()
    }

    // MARK: - App lifecycle

    func enterBackground() {
        guard active else { return }
        active = false
        flushGeneration += 1
        guard isRunning else { return }
#if canImport(UIKit)
        let generation = flushGeneration
        flushTask = UIApplication.shared.beginBackgroundTask(withName: "ephone-discord") { [weak self] in
            self?.stopTimers()
            self?.endFlush()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.flushTime) { [weak self] in
            guard let self, generation == self.flushGeneration else { return }
            self.stopTimers()
            self.endFlush()
        }
#else
        stopTimers()
#endif
    }

    func leaveBackground() {
        guard !active else { return }
        active = true
        flushGeneration += 1
        endFlush()
        if isRunning { startTimers() }
    }

    // MARK: - Helper lifecycle

    private func begin(_ login: DiscordLogin?, resetStuck: Bool = true) {
        cancelPendingStop()
        bridge.start(login: login)
        isRunning = true
        sent = .cleared
        waitingPolls = 0
        if resetStuck { stuckLimit = Self.stuckPolls }
        if active { startTimers() }
        applyPresence()
    }

    private func end(_ next: State, notice: String?) {
        cancelPendingStop()
        bridge.stop()
        isRunning = false
        stopTimers()
        endFlush()
        sent = .nothing
        signInDeadline = nil
        waitingPolls = 0
        stuckLimit = Self.stuckPolls
        performChanges {
            setAccount(nil)
            setState(next)
            setNotice(notice)
        }
    }

    private func restart(with login: DiscordLogin) {
        bridge.stop()
        isRunning = false
        sent = .nothing
        waitingPolls = 0
        setState(.connecting)
        begin(login, resetStuck: false)
    }

    private func cancelPendingStop() {
        pendingStopGeneration += 1
    }

    // MARK: - Presence

    private func applyPresence() {
        guard isRunning else { return }
        if state == .connected, let wanted {
            guard sent != .activity(wanted) else { return }
            bridge.setActivity(wanted)
            sent = .activity(wanted)
        } else {
            guard sent != .cleared else { return }
            bridge.clearActivity()
            sent = .cleared
        }
    }

    // MARK: - Timers

    private func startTimers() {
        guard pumpTimer == nil else { return }
        let pump = Timer(timeInterval: Self.pumpInterval, repeats: true) { [weak self] _ in
            self?.bridge.pump()
        }
        let poll = Timer(timeInterval: Self.pollInterval, repeats: true) { [weak self] _ in
            self?.poll()
        }
        // Common modes, so a scroll or the sign-in sheet does not stall them.
        RunLoop.main.add(pump, forMode: .common)
        RunLoop.main.add(poll, forMode: .common)
        pumpTimer = pump
        pollTimer = poll
    }

    private func stopTimers() {
        pumpTimer?.invalidate()
        pollTimer?.invalidate()
        pumpTimer = nil
        pollTimer = nil
    }

    private func endFlush() {
#if canImport(UIKit)
        guard flushTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(flushTask)
        flushTask = .invalid
#endif
    }

    // MARK: - Polling

    /// Internal so the host tests can drive one poll without a running timer.
    func poll() {
        guard isRunning, state != .signedOut else { return }
        if let login = DiscordActivityPlan.login(bridge.takeToken()), !store.save(login) {
            let message = "ePhone could not save the Discord sign-in in the Keychain."
            onError?(message, "Keychain")
            setNotice("ePhone could not save your Discord sign-in. You may need to link again next time.")
        }

        let error = bridge.error
        if error == "token expired" {
            store.delete()
            onError?("The Discord sign-in expired and Discord no longer accepts its refresh token.", "Sign in")
            end(.signedOut, notice: "Your Discord sign-in expired. Link Discord again.")
            return
        }

        let presenceError = bridge.takePresenceError()
        if !presenceError.isEmpty {
            onError?("Discord rejected the Rich Presence update: \(presenceError)", "Presence")
            // A transient failure gets one more try. The helper drops repeated
            // identical errors, so a status Discord always rejects cannot loop.
            if state == .connected {
                sent = .nothing
                applyPresence()
            }
        }

        if bridge.status == DiscordBridgeStatus.connected {
            waitingPolls = 0
            stuckLimit = Self.stuckPolls
            signInDeadline = nil
            performChanges {
                if state != .connected {
                    setState(.connected)
                    applyPresence()
                }
                let current = DiscordActivityPlan.me(bridge.me)
                if current != account { setAccount(current) }
            }
            return
        }

        if state == .signingIn {
            if !error.isEmpty || (signInDeadline.map { Date() > $0 } ?? false) {
                onError?(error.isEmpty ? "Discord sign-in timed out." : error, "Sign in")
                end(.signedOut, notice: "Discord sign-in did not finish. Try again.")
            }
            return
        }
        if state == .connected {
            setState(.connecting)
            applyPresence()
        }
        guard state == .connecting else { return }
        waitingPolls += 1
        if waitingPolls >= stuckLimit, let login = store.load() {
            // The SDK sat on a dead or slow connection; a new client under the same sign-in repairs it.
            stuckLimit = min(stuckLimit * 2, Self.stuckPollsMax)
            restart(with: login)
        }
    }

    // MARK: - State helpers

    private func performChanges(_ body: () -> Void) {
        changeDepth += 1
        body()
        changeDepth -= 1
        if changeDepth == 0 && pendingChange {
            pendingChange = false
            notifyChanged()
        }
    }

    private func changed() {
        if changeDepth > 0 {
            pendingChange = true
        } else {
            notifyChanged()
        }
    }

    private func setState(_ next: State) {
        guard state != next else { return }
        state = next
        changed()
    }

    private func setAccount(_ next: DiscordAccount?) {
        guard account != next else { return }
        account = next
        changed()
    }

    private func setNotice(_ next: String?) {
        guard notice != next else { return }
        notice = next
        changed()
    }

    private func notifyChanged() {
        let post = { [weak self] in
            guard let self else { return }
            self.onChange?()
        }
        if Thread.isMainThread {
            post()
        } else {
            DispatchQueue.main.async(execute: post)
        }
    }
}
