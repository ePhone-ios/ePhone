//
//  DiscordPresenceView.swift
//  ePhone
//
//  Settings -> Discord Rich Presence: the opt-in switch, the age confirmation,
//  the Discord account link and the current connection state.
//

import SwiftUI
import Foundation

struct DiscordPresenceView: View {
    @AppStorage(AppPreferences.discordPresenceEnabledKey) private var enabled = false
    @AppStorage(AppPreferences.discordAgeConfirmedKey) private var ageConfirmed = false
    @State private var revision = 0
    @State private var activeAlert: AlertKind?

    private let service = DiscordPresenceService.shared

    private enum AlertKind: Int, Identifiable {
        case age
        case unlink

        var id: Int { rawValue }
    }

    private var availability: DiscordPresenceService.Availability {
        DiscordPresenceService.availability
    }

    private var isOn: Bool {
        availability == .ready && enabled && ageConfirmed
    }

    private var link: DiscordSession.State { service.link }
    private var account: DiscordAccount? { service.account }
    private var notice: String? { service.notice }

    var body: some View {
        let _ = revision
        List {
            availabilitySection
            optInSection
            if isOn && availability == .ready {
                accountSection
            }
            ageSection
            if availability == .ready {
                infoSection
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Discord Rich Presence")
        .onAppear {
            service.appDidLaunch()
            refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: .ePhoneDiscordPresenceChanged)) { _ in
            refresh()
        }
        .alert(item: $activeAlert) { alert in
            switch alert {
            case .age:
                return Alert(
                    title: Text("Are you 13 or older?"),
                    message: Text("Discord Rich Presence is only for people aged \(DiscordPresenceService.minimumAge) or older. By tapping Yes, you confirm that you are \(DiscordPresenceService.minimumAge) or older and agree to Discord's Terms of Service and Privacy Policy."),
                    primaryButton: .default(Text("Yes, I am 13 or older")) {
                        enabled = true
                        ageConfirmed = true
                        service.enableWithAgeConfirmation()
                        refresh()
                    },
                    secondaryButton: .cancel(Text("Not now"))
                )
            case .unlink:
                return Alert(
                    title: Text("Unlink Discord account?"),
                    message: Text("ePhone stops showing your status and removes the saved sign-in from this iPhone. You can link again at any time."),
                    primaryButton: .destructive(Text("Unlink")) {
                        service.unlink()
                        refresh()
                    },
                    secondaryButton: .cancel()
                )
            }
        }
    }

    // MARK: - Sections

    @ViewBuilder
    private var availabilitySection: some View {
        switch availability {
        case .needsIOS151:
            unavailableSection(
                title: "Needs iOS 15.1",
                message: "This iPhone runs an iOS version before 15.1. Discord Rich Presence needs iOS 15.1 or later, so it is not available here.",
                header: "Not available on this iOS version",
                footer: "The rest of ePhone works as before, and your minimum iOS version stays 15.0."
            )
        case .notInBuild:
            unavailableSection(
                title: "Discord helper did not load",
                message: "This copy of ePhone could not load its Discord helper. Check Settings → Error log for the reason.",
                header: "Discord Rich Presence",
                footer: "Official ePhone builds include the helper. If you built ePhone from source, you need the Discord SDK to add it."
            )
        case .ready:
            EmptyView()
        }
    }

    private func unavailableSection(title: String,
                                    message: String,
                                    header: String,
                                    footer: String) -> some View {
        Section {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.body.weight(.semibold))
                    Text(message)
                        .font(.footnote)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } icon: {
                Image(systemName: "info.circle")
                    .foregroundColor(.secondary)
            }
        } header: {
            Text(header)
        } footer: {
            Text(footer)
        }
    }

    private var optInSection: some View {
        Section {
            Toggle(isOn: Binding(get: { isOn }, set: { turnOn in
                guard availability == .ready else { return }
                if turnOn {
                    if ageConfirmed {
                        service.setOptIn(true)
                        refresh()
                    } else {
                        activeAlert = .age
                    }
                } else {
                    service.setOptIn(false)
                    refresh()
                }
            })) {
                Label("Share on Discord", systemImage: "gamecontroller")
            }
            .disabled(availability != .ready)
        } header: {
            Text("Discord Rich Presence")
        } footer: {
            if availability == .ready {
                Text("Off by default. When on, ePhone shows “Playing ePhone”, the system you are running, and how long it has run on your Discord profile. Other people on Discord can see it. ePhone clears it when you leave ePhone or stop the phone.")
            } else {
                Text("The switch stays off on this device or in this build.")
            }
        }
    }

    private var accountSection: some View {
        Section {
            switch link {
            case .signedOut:
                Button(action: {
                    service.signIn()
                    refresh()
                }) {
                    Label("Link Discord account", systemImage: "link")
                }
                .disabled(!isOn)
                if notice == nil {
                    Text("No Discord account linked.")
                        .foregroundColor(.secondary)
                }
            case .signingIn:
                progressRow("Waiting for Discord…")
                Button(role: .cancel, action: {
                    service.cancelSignIn()
                    refresh()
                }) {
                    Text("Cancel")
                }
            case .connecting:
                progressRow("Connecting to Discord…")
                unlinkButton
            case .connected:
                accountRow
                unlinkButton
            }
            if let notice {
                Text(notice)
                    .font(.footnote)
                    .foregroundColor(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            Text("Discord account")
        } footer: {
            Text("Linking opens the Discord app, or a web page if the Discord app is not installed. ePhone keeps your sign-in in this iPhone's Keychain and never shows or logs your tokens.")
        }
    }

    private var ageSection: some View {
        Section {
            Text("You must be \(DiscordPresenceService.minimumAge) or older to use Discord Rich Presence.")
                .font(.body)
        } header: {
            Text("Age requirement")
        } footer: {
            Text("Discord does not allow children under \(DiscordPresenceService.minimumAge) to use Discord Rich Presence. ePhone asks you to confirm your age before it turns the feature on or links your Discord account.")
        }
    }

    private var infoSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                Text("What other people see")
                    .font(.body.weight(.semibold))
                Text("Playing ePhone")
                Text("Running \(activeSystemName)")
                Text("In ePhone")
                Text("Elapsed time since the phone started")
                    .foregroundColor(.secondary)
            }
            .font(.footnote)
        } header: {
            Text("Your Discord status")
        } footer: {
            Text("The status starts when a phone is running in ePhone and clears when the phone stops or ePhone is in the background. When ePhone returns, the timer continues from the same start time.")
        }
    }

    private func progressRow(_ text: String) -> some View {
        HStack(spacing: 8) {
            ProgressView()
            Text(text)
        }
    }

    private var unlinkButton: some View {
        Button(role: .destructive, action: {
            activeAlert = .unlink
        }) {
            Text("Unlink Discord account")
        }
    }

    private var accountRow: some View {
        HStack(spacing: 10) {
            Image(systemName: "person.crop.circle.fill")
                .font(.title2)
                .foregroundColor(.green)
            VStack(alignment: .leading, spacing: 2) {
                Text(account?.name ?? "Discord account")
                    .font(.body.weight(.semibold))
                Text("Connected")
                    .font(.footnote)
                    .foregroundColor(.green)
            }
        }
    }

    private var activeSystemName: String {
        let name = service.activePhone?.systemName.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return name.isEmpty ? "a phone" : name
    }

    private func refresh() {
        revision &+= 1
    }
}
