//
//  DiscordBridge.swift
//  ePhone
//
//  Loads ePhoneDiscord.framework with dlopen, so the app never links Discord's
//  SDK. A build without the helper has no Discord bridge.
//

import Foundation

#if os(iOS)
import Darwin

final class DiscordBridge: DiscordBridgeProtocol {
    private typealias VoidFn = @convention(c) () -> Void
    private typealias StringFn = @convention(c) () -> UnsafeMutablePointer<CChar>?
    private typealias StartFn = @convention(c) (UnsafePointer<CChar>?, UnsafePointer<CChar>?, Int64) -> Void
    private typealias StatusFn = @convention(c) () -> Int32
    private typealias ActivityFn = @convention(c) (UnsafePointer<CChar>?, Int64) -> Void
    private typealias FreeFn = @convention(c) (UnsafeMutablePointer<CChar>?) -> Void

    /// False on iOS 15.0 and 15.0.1. The helper targets iOS 15.1, and the app
    /// never tries to load it on an older system.
    static let supportedOnThisSystem: Bool = {
        if #available(iOS 15.1, *) { return true }
        return false
    }()

    /// Nil when the helper is absent, unsupported on this iOS version or missing a symbol.
    static let shared: DiscordBridge? = supportedOnThisSystem ? DiscordBridge() : nil

    private let startFn: StartFn
    private let authorizeFn: VoidFn
    private let takeTokenFn: StringFn
    private let statusFn: StatusFn
    private let errorFn: StringFn
    private let presenceErrorFn: StringFn
    private let setActivityFn: ActivityFn
    private let clearActivityFn: VoidFn
    private let selfFn: StringFn
    private let freeFn: FreeFn
    private let pumpFn: VoidFn
    private let stopFn: VoidFn

    private init?() {
        guard let frameworks = Bundle.main.privateFrameworksPath else {
            ErrorLogStore.record(area: "Discord", context: "Load helper", message: "The Frameworks folder is missing.")
            return nil
        }
        let path = frameworks + "/ePhoneDiscord.framework/ePhoneDiscord"
        guard let handle = dlopen(path, RTLD_NOW | RTLD_LOCAL) else {
            let reason = dlerror().map { String(cString: $0) } ?? "Unknown error"
            ErrorLogStore.record(area: "Discord", context: "Load helper", message: reason)
            return nil
        }
        func symbol<T>(_ name: String, _: T.Type) -> T? {
            dlsym(handle, name).map { unsafeBitCast($0, to: T.self) }
        }
        guard let start = symbol("ephone_discord_start", StartFn.self),
              let authorize = symbol("ephone_discord_authorize", VoidFn.self),
              let takeToken = symbol("ephone_discord_take_token", StringFn.self),
              let status = symbol("ephone_discord_status", StatusFn.self),
              let error = symbol("ephone_discord_error", StringFn.self),
              let presenceError = symbol("ephone_discord_take_presence_error", StringFn.self),
              let setActivity = symbol("ephone_discord_set_activity", ActivityFn.self),
              let clearActivity = symbol("ephone_discord_clear_activity", VoidFn.self),
              let me = symbol("ephone_discord_self", StringFn.self),
              let free = symbol("ephone_discord_free", FreeFn.self),
              let pump = symbol("ephone_discord_pump", VoidFn.self),
              let stop = symbol("ephone_discord_stop", VoidFn.self) else {
            let reason = dlerror().map { String(cString: $0) } ?? "A required function is missing."
            ErrorLogStore.record(area: "Discord", context: "Load helper", message: reason)
            dlclose(handle)
            return nil
        }
        startFn = start
        authorizeFn = authorize
        takeTokenFn = takeToken
        statusFn = status
        errorFn = error
        presenceErrorFn = presenceError
        setActivityFn = setActivity
        clearActivityFn = clearActivity
        selfFn = me
        freeFn = free
        pumpFn = pump
        stopFn = stop
    }

    private func take(_ fn: StringFn) -> String {
        guard let text = fn() else { return "" }
        defer { freeFn(text) }
        return String(cString: text)
    }

    func start(login: DiscordLogin?) {
        startFn(login?.access ?? "", login?.refresh ?? "", login?.expiresAt ?? 0)
    }

    func authorize() { authorizeFn() }
    func takeToken() -> String { take(takeTokenFn) }
    var status: Int { Int(statusFn()) }
    var error: String { take(errorFn) }
    func takePresenceError() -> String { take(presenceErrorFn) }

    func setActivity(_ activity: DiscordActivity) {
        setActivityFn(activity.systemName, activity.startSeconds)
    }

    func clearActivity() { clearActivityFn() }
    var me: String { take(selfFn) }
    func pump() { pumpFn() }
    func stop() { stopFn() }
}

#else

/// Host builds have no Discord SDK. The app target is the only build that loads the helper.
final class DiscordBridge: DiscordBridgeProtocol {
    static let supportedOnThisSystem = true
    static let shared: DiscordBridge? = nil

    func start(login: DiscordLogin?) {}
    func authorize() {}
    func takeToken() -> String { "" }
    var status: Int { DiscordBridgeStatus.disconnected }
    var error: String { "" }
    func takePresenceError() -> String { "" }
    func setActivity(_ activity: DiscordActivity) {}
    func clearActivity() {}
    var me: String { "" }
    func pump() {}
    func stop() {}
}

#endif
