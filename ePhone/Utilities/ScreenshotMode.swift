//
//  ScreenshotMode.swift
//  ePhone
//
//  Launch arguments from scripts/capture-app-screenshots.sh. The CI job
//  runs the app in the iOS Simulator with these arguments to take real
//  screenshots of the Library, the brand tiles, one tile setup screen and
//  Settings.
//

import Foundation

enum ScreenshotMode {
    /// True when the app runs for the screenshot job. The new-build notice
    /// and rows that only reflect the Simulator are left out then.
    static var isActive: Bool {
        ProcessInfo.processInfo.arguments.contains("-ephone-screenshot")
    }

    /// Screen to show: "library" (default), "tiles", "setup" or "settings".
    static var screen: String {
        guard isActive else { return "library" }
        let arguments = ProcessInfo.processInfo.arguments
        if let index = arguments.firstIndex(of: "-ephone-screenshot-screen"), index + 1 < arguments.count {
            return arguments[index + 1].lowercased()
        }
        return "library"
    }

    /// File the app writes in Documents when the requested screen is on
    /// display. The capture script waits for it before the screenshot, so
    /// a slow first launch never takes a picture too early.
    static var readyFlagURL: URL? {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?
            .appendingPathComponent("ephone-screenshot-ready.txt")
    }

    /// Tells the capture script that the screen is ready.
    static func markReady() {
        guard isActive, let url = readyFlagURL else { return }
        try? Data("ready".utf8).write(to: url)
    }
}
