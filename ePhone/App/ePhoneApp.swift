//
//  ePhoneApp.swift
//  ePhone
//
//  App entry point: a native bottom tab bar with the phone library and
//  Settings.
//

import SwiftUI
import UIKit

@main
struct EPhoneApp: App {
    @StateObject private var store = LibraryStore()

    var body: some Scene {
        WindowGroup {
            RootTabView(store: store)
                .appAppearance()
                .onAppear {
                    store.reload()
                    DiscordPresenceService.shared.appDidLaunch()
                }
                .onOpenURL { url in
                    _ = DiscordPresenceService.shared.handleOpenURL(url)
                }
        }
    }
}

struct RootTabView: View {
    @ObservedObject var store: LibraryStore
    @StateObject private var updateChecker = UpdateChecker()
    /// 0 is Library, 1 is Settings. The screenshot job switches to Settings
    /// shortly after launch with -ephone-screenshot-screen settings.
    @State private var selectedTab = 0

    var body: some View {
        TabView(selection: $selectedTab) {
            HomeLibraryView(store: store)
                .tabItem {
                    Label("Library", systemImage: "iphone")
                }
                .tag(0)
            SettingsView(store: store)
                .tabItem {
                    Label("Settings", systemImage: "gear")
                }
                .tag(1)
        }
        .onAppear {
            updateChecker.checkForUpdates()
            // The screenshot job opens Settings through the normal tab
            // switch, a moment after the first screen is up.
            if ScreenshotMode.screen == "settings" {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
                    selectedTab = 1
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            updateChecker.checkForUpdates()
            DiscordPresenceService.shared.appDidBecomeActive()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
            DiscordPresenceService.shared.appDidEnterBackground()
        }
        // The single new-build notice: a popup with Download and Later.
        .alert(item: $updateChecker.notice) { notice in
            Alert(title: Text("New build available"),
                  message: Text(notice.message),
                  primaryButton: .default(Text("Download")) {
                      UIApplication.shared.open(notice.downloadURL)
                      updateChecker.notice = nil
                  },
                  secondaryButton: .cancel(Text("Later")) {
                      updateChecker.notice = nil
                  })
        }
    }
}
