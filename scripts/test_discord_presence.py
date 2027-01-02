#!/usr/bin/env python3
"""Host tests for Discord Rich Presence.

Compiles the real activity plan, runtime bridge wrapper, Keychain wrapper,
session and presence service with small stubs for AppPreferences and
ErrorLogStore. Checks:
  - phone start/stop, wrong-phone stop, background/foreground and repeated events
  - a build or host without the helper stays off and unavailable
  - the opt-in switch needs the 13+ age confirmation
  - sign-in must wait for the opt-in, and errors end it with a notice
  - a connected account saves tokens, sets presence, clears in background and
    restores the same start time in front
  - a rejected presence update reaches the error log and retries once
  - stuck connections back off (20, then 40 polls)
  - token expiry, unlink and sign-out clear the saved login
  - the activity text, asset key, timestamp and iOS 15.1 gate stay in place

Runs on Linux and macOS with a Swift compiler. The macOS build runs this before
the Xcode archive.
"""

from __future__ import annotations

import os
import pathlib
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = pathlib.Path(__file__).resolve().parent.parent
SERVICE = ROOT / "ePhone" / "Services" / "DiscordPresenceService.swift"
SESSION = ROOT / "ePhone" / "Services" / "DiscordSession.swift"
PLAN = ROOT / "ePhone" / "Services" / "DiscordActivityPlan.swift"
BRIDGE = ROOT / "ePhone" / "Services" / "DiscordBridge.swift"
KEYCHAIN = ROOT / "ePhone" / "Services" / "DiscordKeychain.swift"
PREFERENCES = ROOT / "ePhone" / "Utilities" / "AppPreferences.swift"
PROJECT = ROOT / "project.yml"
EMBED = ROOT / "Discord" / "embed.yml"
HELPER_CPP = ROOT / "Discord" / "discord_bridge.cpp"
HELPER_H = ROOT / "Discord" / "discord_bridge.h"
HELPER_LICENSE = ROOT / "Discord" / "Helper-License.txt"
WORKFLOW = ROOT / ".github" / "workflows" / "build-ipa.yml"

STUB = """import Foundation

enum AppPreferences {
    static let discordPresenceEnabledKey = "__KEY__"
    static let discordAgeConfirmedKey = "__AGE_KEY__"
}

enum ErrorLogStore {
    struct Entry {
        let area: String
        let context: String
        let message: String
    }
    static var entries: [Entry] = []
    static func record(area: String, context: String = "", message: String) {
        entries.append(Entry(area: area, context: context, message: message))
    }
}
"""

HARNESS = r"""
import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

var failures = 0

func check(_ condition: Bool, _ message: String) {
    if condition { return }
    failures += 1
    print("FAIL: \(message)")
}

let service = DiscordPresenceService.shared
let firstPhone = UUID()
let secondPhone = UUID()
let start = Date(timeIntervalSince1970: 1_700_000_000)

let defaults = UserDefaults.standard
let enableKey = AppPreferences.discordPresenceEnabledKey
let ageKey = AppPreferences.discordAgeConfirmedKey
let oldEnable = defaults.object(forKey: enableKey)
let oldAge = defaults.object(forKey: ageKey)
func restoreDefaults() {
    if let oldEnable { defaults.set(oldEnable, forKey: enableKey) } else { defaults.removeObject(forKey: enableKey) }
    if let oldAge { defaults.set(oldAge, forKey: ageKey) } else { defaults.removeObject(forKey: ageKey) }
}
defaults.removeObject(forKey: enableKey)
defaults.removeObject(forKey: ageKey)

check(DiscordPresenceService.availability == .notInBuild, "a build without the helper says so")
check(DiscordPresenceService.minimumAge == 13, "the minimum age is 13")
check(service.isEnabled == false, "helper is off by default")
check(service.isForeground, "app starts in the foreground")
check(service.activePhone == nil, "no phone is active at start")

// Start: record the active phone, its system name and start time.
service.phoneDidStart(instanceID: firstPhone, systemName: "LineageOS 24", startedAt: start)
check(service.activePhone?.instanceID == firstPhone, "start records the active phone")
check(service.activePhone?.systemName == "LineageOS 24", "start records the system name")
check(service.activePhone?.startedAt == start, "start records the start time")

// A stop from another phone must not clear the active phone.
service.phoneDidStop(instanceID: secondPhone)
check(service.activePhone?.instanceID == firstPhone, "stop for another phone is ignored")

// Background: keep the session and start time for a later restore.
service.appDidEnterBackground()
check(service.isForeground == false, "background marks the app not foreground")
check(service.activePhone?.instanceID == firstPhone, "background keeps the active phone")
check(service.activePhone?.startedAt == start, "background keeps the start time")
service.appDidBecomeActive()
check(service.isForeground, "becoming active restores the foreground state")
check(service.activePhone?.startedAt == start, "foreground restore keeps the start time")

// Background and stop requests that repeat do not change the state.
service.appDidEnterBackground()
check(service.isForeground == false, "second background call keeps background state")
service.appDidBecomeActive()
check(service.isForeground, "second active call restores foreground")

// Stop: clear the active phone. A repeated stop does nothing.
service.phoneDidStop(instanceID: firstPhone)
check(service.activePhone == nil, "stop clears the active phone")
check(service.isForeground, "stop keeps the foreground state")
service.phoneDidStop(instanceID: firstPhone)
check(service.activePhone == nil, "repeated stop keeps the phone cleared")

// A new phone replaces the old session, and a late stop from the old phone
// must not clear the new one.
let later = Date(timeIntervalSince1970: 1_700_000_500)
service.phoneDidStart(instanceID: firstPhone, systemName: "LineageOS 24", startedAt: start)
service.phoneDidStart(instanceID: secondPhone, systemName: "QuantumOS 1.0", startedAt: later)
check(service.activePhone?.instanceID == secondPhone, "new start replaces the active phone")
check(service.activePhone?.startedAt == later, "new start records the new start time")
service.phoneDidStop(instanceID: firstPhone)
check(service.activePhone?.instanceID == secondPhone, "old phone stop leaves the new phone active")
service.phoneDidStop(instanceID: secondPhone)
check(service.activePhone == nil, "new phone stop clears the active phone")

// The shared helper stays disabled even if both opt-in and age keys are true.
defaults.set(true, forKey: enableKey)
defaults.set(true, forKey: ageKey)
check(service.isEnabled == false, "disabled helper ignores the opt-in and age keys")

// Activity plan: what friends see, and when it clears.
let planStart = Date(timeIntervalSince1970: 1_700_000_000)
let show = DiscordActivityPlan.wanted(foreground: true, enabled: true,
                                      systemName: "LineageOS 24", startedAt: planStart)
check(show == DiscordActivity(systemName: "LineageOS 24", startSeconds: 1_700_000_000),
      "a foreground phone shows its system and start time")
check(DiscordActivityPlan.wanted(foreground: false, enabled: true,
                                 systemName: "LineageOS 24", startedAt: planStart) == nil,
      "background clears presence")
check(DiscordActivityPlan.wanted(foreground: true, enabled: false,
                                 systemName: "LineageOS 24", startedAt: planStart) == nil,
      "turning the feature off clears presence")
check(DiscordActivityPlan.wanted(foreground: true, enabled: true,
                                 systemName: nil, startedAt: nil) == nil,
      "no running phone clears presence")
let blank = DiscordActivityPlan.wanted(foreground: true, enabled: true,
                                       systemName: "   ", startedAt: planStart)
check(blank?.systemName == "a phone", "blank system name uses a safe caption")
let long = DiscordActivityPlan.wanted(foreground: true, enabled: true,
                                      systemName: String(repeating: "x", count: 150), startedAt: planStart)
check(long?.systemName.count == 100, "long system name is capped")

// Helper text parsing.
check(DiscordActivityPlan.login("a\u{1F}r\u{1F}1700000000") ==
      DiscordLogin(access: "a", refresh: "r", expiresAt: 1_700_000_000), "login text parses")
check(DiscordActivityPlan.login("") == nil, "empty login text is rejected")
check(DiscordActivityPlan.login("a\u{1F}r\u{1F}x") == nil, "bad expiry is rejected")
check(DiscordActivityPlan.me("Ann\u{1F}https://a/1.png") ==
      DiscordAccount(name: "Ann", avatarURL: "https://a/1.png"), "account text parses")
check(DiscordActivityPlan.me("") == nil, "empty account text is rejected")

// Fake helper and store for the signed-in path.
final class FakeBridge: DiscordBridgeProtocol {
    var startCount = 0
    var lastLogin: DiscordLogin?
    var authorizeCount = 0
    var token = ""
    var status = DiscordBridgeStatus.disconnected
    var error = ""
    var presenceError = ""
    var me = ""
    var activities: [DiscordActivity] = []
    var clearCount = 0
    var pumpCount = 0
    var stopCount = 0
    func start(login: DiscordLogin?) {
        startCount += 1
        lastLogin = login
        status = DiscordBridgeStatus.disconnected
        error = ""
        me = ""
    }
    func authorize() { authorizeCount += 1 }
    func takeToken() -> String { let value = token; token = ""; return value }
    func takePresenceError() -> String { let value = presenceError; presenceError = ""; return value }
    func setActivity(_ activity: DiscordActivity) { activities.append(activity) }
    func clearActivity() { clearCount += 1 }
    func pump() { pumpCount += 1 }
    func stop() {
        stopCount += 1
        status = DiscordBridgeStatus.disconnected
        error = ""
        me = ""
    }
}

final class FakeStore: DiscordTokenStore {
    var login: DiscordLogin?
    var saves = 0
    func load() -> DiscordLogin? { login }
    @discardableResult func save(_ login: DiscordLogin) -> Bool {
        self.login = login
        saves += 1
        return true
    }
    func delete() { login = nil }
}

defaults.removeObject(forKey: enableKey)
defaults.removeObject(forKey: ageKey)
ErrorLogStore.entries.removeAll()
let bridge = FakeBridge()
let store = FakeStore()
let linked = DiscordPresenceService(bridge: bridge, store: store)
check(linked.isUsable, "an injected bridge is usable")
check(linked.link == .signedOut, "a usable bridge starts signed out")
check(linked.isEnabled == false, "opt-in is off by default")
linked.signIn()
check(bridge.authorizeCount == 0, "sign-in does nothing before opt-in")

defaults.set(true, forKey: enableKey)
check(linked.isEnabled == false, "opt-in alone does not enable without age confirmation")
linked.signIn()
check(bridge.authorizeCount == 0, "sign-in needs age confirmation")

// Turn on through the age confirmation path.
linked.enableWithAgeConfirmation()
check(linked.isEnabled, "age confirmation plus opt-in enables the feature")
check(linked.link == .signedOut, "no saved login waits signed out")
linked.phoneDidStart(instanceID: firstPhone, systemName: "LineageOS 24", startedAt: planStart)

// Sign-in error ends the attempt and stops the helper.
linked.signIn()
check(bridge.authorizeCount == 1, "link account starts Discord authorization")
check(linked.link == .signingIn, "link state is signing in")
check(bridge.startCount == 1 && bridge.lastLogin == nil, "sign-in starts an empty helper session")
bridge.error = "user cancelled"
linked.poll()
check(linked.link == .signedOut, "a sign-in error ends signing in")
check(linked.notice != nil, "a sign-in error gives a notice")
check(bridge.stopCount == 1, "a sign-in error stops the helper")
check(ErrorLogStore.entries.contains { $0.area == "Discord" && $0.context == "Sign in" && $0.message == "user cancelled" },
      "a sign-in error goes to the error log")

// Successful sign-in connects, saves tokens and sets the presence.
bridge.error = ""
linked.signIn()
bridge.status = DiscordBridgeStatus.connected
bridge.token = "access\u{1F}refresh\u{1F}9999999999"
bridge.me = "Ann\u{1F}https://example/a.png"
linked.poll()
check(linked.link == .connected, "ready status connects the account")
check(linked.account == DiscordAccount(name: "Ann", avatarURL: "https://example/a.png"), "account is read when ready")
check(store.login == DiscordLogin(access: "access", refresh: "refresh", expiresAt: 9_999_999_999),
      "tokens are saved to the secure store")
let shown = DiscordActivity(systemName: "LineageOS 24", startSeconds: 1_700_000_000)
check(bridge.activities.last == shown, "connected helper gets the running phone and start time")
let setCount = bridge.activities.count
linked.poll()
check(bridge.activities.count == setCount, "unchanged poll does not resend presence")

// A rejected presence update goes to the error log and gets one retry.
ErrorLogStore.entries.removeAll()
bridge.presenceError = "bad asset"
linked.poll()
check(bridge.activities.count == setCount + 1, "a rejected presence update retries once")
check(ErrorLogStore.entries.contains { $0.area == "Discord" && $0.context == "Presence" && $0.message.contains("bad asset") },
      "a rejected presence update goes to the error log")
let setAfterRetry = bridge.activities.count
linked.poll()
check(bridge.activities.count == setAfterRetry, "unchanged poll after retry does not resend presence")

// Background clears, foreground restores with the same start time.
let clearsBeforeBackground = bridge.clearCount
linked.appDidEnterBackground()
check(linked.isForeground == false, "background state is recorded")
check(linked.activePhone?.startedAt == planStart, "background keeps the start time")
check(bridge.clearCount == clearsBeforeBackground + 1, "background clears presence")
linked.appDidBecomeActive()
check(linked.isForeground, "foreground state returns")
check(linked.activePhone?.startedAt == planStart, "foreground keeps the start time")
check(bridge.activities.last == shown, "foreground restores the same start time")
let setAfterReturn = bridge.activities.count
check(setAfterReturn == setAfterRetry + 1, "foreground sends presence once")
linked.appDidBecomeActive()
check(bridge.activities.count == setAfterReturn, "repeated active event sends nothing")

// Stopping the phone clears it; a wrong-phone stop and repeated stop do nothing.
let clearsBeforeStop = bridge.clearCount
linked.phoneDidStop(instanceID: secondPhone)
check(bridge.clearCount == clearsBeforeStop, "wrong-phone stop sends nothing")
linked.phoneDidStop(instanceID: firstPhone)
check(linked.activePhone == nil, "phone stop clears the active phone")
check(bridge.clearCount == clearsBeforeStop + 1, "phone stop clears presence")
linked.phoneDidStop(instanceID: firstPhone)
check(bridge.clearCount == clearsBeforeStop + 1, "repeated stop does not resend clear")

// An expired token deletes the saved login and stops the helper.
ErrorLogStore.entries.removeAll()
bridge.error = "token expired"
linked.poll()
check(linked.link == .signedOut, "expired token returns to signed out")
check(store.login == nil, "expired token deletes the saved login")
check(linked.notice != nil, "expired token gives a notice")
check(ErrorLogStore.entries.contains { $0.area == "Discord" && $0.context == "Sign in" && $0.message.contains("expired") },
      "an expired token goes to the error log")

// Link again with a running phone, then unlink clears the saved login, the
// status and the account row.
bridge.error = ""
bridge.status = DiscordBridgeStatus.disconnected
linked.phoneDidStart(instanceID: firstPhone, systemName: "LineageOS 24", startedAt: planStart)
linked.signIn()
bridge.status = DiscordBridgeStatus.connected
bridge.token = "access2\u{1F}refresh2\u{1F}9999999999"
bridge.me = "Ann\u{1F}https://example/a.png"
linked.poll()
check(linked.link == .connected, "second sign-in connects")
check(store.login != nil, "second sign-in saves tokens")
check(bridge.activities.last == shown, "second sign-in shows the running phone")
let clearsBeforeUnlink = bridge.clearCount
linked.unlink()
check(store.login == nil, "unlink deletes the saved login")
check(linked.link == .signedOut, "unlink returns to signed out")
check(linked.account == nil, "unlink clears the account row")
check(bridge.clearCount == clearsBeforeUnlink + 1, "unlink clears presence")

// Turning the feature off clears presence, stops sending it and keeps the
// saved sign-in. Turning it on again reconnects that sign-in.
linked.signIn()
bridge.status = DiscordBridgeStatus.connected
bridge.token = "access3\u{1F}refresh3\u{1F}9999999999"
bridge.me = "Ann\u{1F}https://example/a.png"
linked.poll()
check(linked.link == .connected, "third sign-in connects")
let clearsBeforeOff = bridge.clearCount
defaults.set(true, forKey: enableKey)
linked.setOptIn(false)
check(linked.isEnabled == false, "turning the switch off disables the feature")
check(linked.link == .signedOut, "turning the feature off signs out of the helper")
check(linked.account == nil, "turning the feature off clears the account row")
check(store.login != nil, "turning the feature off keeps the saved login for later")
check(bridge.clearCount == clearsBeforeOff + 1, "turning the feature off clears presence")
linked.setOptIn(true)
check(linked.isEnabled, "turning the switch on enables the saved opt-in")
check(linked.link == .connecting, "turning the feature on reconnects the saved login")
check(bridge.lastLogin == store.login, "the saved sign-in is passed back to the helper")

// Stuck connections restart with binary backoff (20, then 40 polls).
let stuckBridge = FakeBridge()
let stuckStore = FakeStore()
stuckStore.login = DiscordLogin(access: "a", refresh: "r", expiresAt: 9_999_999_999)
let stuck = DiscordPresenceService(bridge: stuckBridge, store: stuckStore)
stuck.appDidLaunch()
check(stuck.link == .connecting, "launch with a saved sign-in starts connecting")
check(stuckBridge.startCount == 1, "saved sign-in starts the helper")
stuckBridge.error = "connect failed"
stuck.poll()
check(stuckStore.login != nil, "a temporary connect error keeps the saved sign-in")
check(stuck.link == .connecting, "a temporary connect error keeps waiting")
stuckBridge.error = ""
for _ in 0..<19 { stuck.poll() }
check(stuckBridge.stopCount == 1, "a stuck connection restarts after 20 polls")
for _ in 0..<39 { stuck.poll() }
check(stuckBridge.stopCount == 1, "the next restart waits 40 polls")
stuck.poll()
check(stuckBridge.stopCount == 2, "the doubled backoff restarts after 40 polls")

restoreDefaults()

if failures == 0 {
    print("Discord presence host tests passed.")
    exit(0)
} else {
    print("\(failures) Discord presence host test(s) failed.")
    exit(1)
}
"""


def find_swiftc() -> str:
    from_env = os.environ.get("SWIFTC")
    if from_env:
        return from_env
    found = shutil.which("swiftc")
    if found:
        return found
    if sys.platform == "darwin":
        result = subprocess.run(["xcrun", "--find", "swiftc"],
                                stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        if result.returncode == 0 and result.stdout.strip():
            return result.stdout.strip()
    raise SystemExit("swiftc not found. Install Swift or set SWIFTC to its path.")


def preferences_keys() -> tuple[str, str]:
    source = PREFERENCES.read_text(encoding="utf-8")
    enabled = re.search(r'discordPresenceEnabledKey\s*=\s*"([^"]+)"', source)
    age = re.search(r'discordAgeConfirmedKey\s*=\s*"([^"]+)"', source)
    if not enabled or not age:
        raise SystemExit("could not find the Discord preference keys in AppPreferences.swift")
    return enabled.group(1), age.group(1)


def check_wiring() -> list[str]:
    problems: list[str] = []
    project = PROJECT.read_text(encoding="utf-8")
    embed = EMBED.read_text(encoding="utf-8")
    workflow = WORKFLOW.read_text(encoding="utf-8")
    bridge_swift = BRIDGE.read_text(encoding="utf-8")
    helper_h = HELPER_H.read_text(encoding="utf-8")
    required_project = [
        'path: Discord/embed.yml',
        'enable: ${EPHONE_DISCORD_SDK}',
        'iOS: "15.0"',
        'MARKETING_VERSION: "2.2.19"',
        'CURRENT_PROJECT_VERSION: "86"',
        '- discord-1588691213157146686',
        '- discord',
        'CFBundleURLTypes:',
    ]
    for text in required_project:
        if text not in project:
            problems.append(f"project.yml is missing {text}")
    for text in ['link: false', 'License-Notices.txt', 'Helper-License.txt',
                 'discord_partner_sdk.xcframework', 'deploymentTarget: "15.1"',
                 'IPHONEOS_DEPLOYMENT_TARGET: "15.1"']:
        if text not in embed:
            problems.append(f"Discord/embed.yml is missing {text}")
    if embed.count('link: false') < 2:
        problems.append("both the helper and the SDK must be embedded without linking")
    for path in (HELPER_CPP, HELPER_H):
        if not path.read_text(encoding="utf-8").startswith("// SPDX-License-Identifier: MIT\n"):
            problems.append(f"{path.name} must start with an MIT licence line")
    if not HELPER_LICENSE.exists():
        problems.append("missing Discord/Helper-License.txt")
    else:
        license_text = HELPER_LICENSE.read_text(encoding="utf-8")
        for text in ["ARMSX2 contributors", "Permission is hereby granted", "THE SOFTWARE IS PROVIDED"]:
            if text not in license_text:
                problems.append(f"Helper-License.txt is missing {text}")
    cpp = HELPER_CPP.read_text(encoding="utf-8")
    for text in ['application_id = 1588691213157146686ULL', 'ephone_icon', 'Playing',
                 '"In ePhone"', '"Running "', '* 1000', 'SetTokenExpirationCallback',
                 'RefreshToken', 'CreateAuthorizationCodeVerifier', 'GetToken',
                 'ephone_discord_take_presence_error', 'last_presence_error', '"connect failed"']:
        if text not in cpp:
            problems.append(f"Discord/discord_bridge.cpp is missing {text}")
    if 'ephone_discord_take_presence_error' not in helper_h:
        problems.append("Discord/discord_bridge.h is missing ephone_discord_take_presence_error")
    for text in ['#available(iOS 15.1, *)', 'dlopen(', 'ephone_discord_take_presence_error',
                 'func takePresenceError() -> String']:
        if text not in bridge_swift:
            problems.append(f"DiscordBridge.swift is missing {text}")
    if 'func takePresenceError() -> String { "" }' not in bridge_swift:
        problems.append("the host DiscordBridge stub must answer takePresenceError")
    for path in (ROOT / "ePhone").rglob("*"):
        if path.suffix in {".swift", ".h", ".m", ".mm", ".cpp", ".c"}:
            if "discordpp" in path.read_text(encoding="utf-8", errors="ignore"):
                problems.append(f"{path.relative_to(ROOT)} must not include the Discord SDK headers")
    required_workflow = [
        'secrets.DISCORD_SDK_TOKEN',
        'error-9779/ephone-discord-sdk',
        'EPHONE_DISCORD_SDK: "1"',
        'ePhoneDiscord.framework',
        'discord_partner_sdk.framework',
        'License-Notices.txt',
        'Helper-License.txt',
        'otool -L',
        'chmod 755',
        'is not executable in the IPA',
    ]
    for text in required_workflow:
        if text not in workflow:
            problems.append(f"build workflow is missing {text}")
    return problems


def main() -> int:
    wiring = check_wiring()
    if wiring:
        for problem in wiring:
            print("FAIL:", problem)
        raise SystemExit("Discord wiring checks failed")

    compiler = find_swiftc()
    enabled_key, age_key = preferences_keys()
    with tempfile.TemporaryDirectory(prefix="ephone-discord-test-") as temporary:
        temp = pathlib.Path(temporary)
        stub = temp / "PreferencesStub.swift"
        harness = temp / "main.swift"
        binary = temp / "discord-presence-tests"
        stub.write_text(
            STUB.replace("__KEY__", enabled_key).replace("__AGE_KEY__", age_key),
            encoding="utf-8",
        )
        harness.write_text(HARNESS, encoding="utf-8")

        command = [
            compiler,
            str(PLAN),
            str(BRIDGE),
            str(KEYCHAIN),
            str(SESSION),
            str(SERVICE),
            str(stub),
            str(harness),
            "-o",
            str(binary),
        ]
        built = subprocess.run(command, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        if built.returncode != 0:
            print(built.stdout)
            print(built.stderr, file=sys.stderr)
            raise SystemExit("failed to compile the Discord presence sources")

        tested = subprocess.run([str(binary)], stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        print(tested.stdout, end="")
        if tested.stderr:
            print(tested.stderr, file=sys.stderr, end="")
        if tested.returncode != 0:
            raise SystemExit("Discord presence host tests failed")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
