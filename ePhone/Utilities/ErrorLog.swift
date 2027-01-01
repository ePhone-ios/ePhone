//
//  ErrorLog.swift
//  ePhone
//
//  Local log of user-visible errors, shown in Settings -> Error log.
//  Entries stay on this iPhone and are kept across app restarts.
//

import Foundation
import Combine

struct ErrorLogEntry: Codable, Identifiable, Equatable {
    let id: UUID
    let date: Date
    let area: String
    let context: String
    let message: String
}

/// Text helpers for the error log list and its Copy button.
enum ErrorLogFormat {
    private static let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "d MMM yyyy, HH:mm"
        return formatter
    }()

    static func date(_ date: Date) -> String {
        formatter.string(from: date)
    }

    static func line(_ entry: ErrorLogEntry) -> String {
        let title = entry.context.isEmpty ? entry.area : "\(entry.area) · \(entry.context)"
        return "[\(date(entry.date))] \(title): \(entry.message)"
    }
}

final class ErrorLogStore: ObservableObject {
    static let shared = ErrorLogStore()
    static let maxEntries = 100
    private static let defaultsKey = "ephone.errorLogEntries"

    /// Newest first. Updated on the main thread.
    @Published private(set) var entries: [ErrorLogEntry]

    private let lock = NSLock()
    private let queue = DispatchQueue(label: "ephone.errorlog", qos: .utility)
    private var stored: [ErrorLogEntry] = []

    private init() {
        let loaded = Self.load()
        stored = loaded
        entries = loaded
    }

    /// Saves one error. Safe to call from any thread.
    static func record(area: String, context: String = "", message: String) {
        let cleanMessage = clean(message, limit: 600)
        guard !cleanMessage.isEmpty else { return }
        let entry = ErrorLogEntry(id: UUID(),
                                  date: Date(),
                                  area: clean(area, limit: 40),
                                  context: clean(context, limit: 80),
                                  message: cleanMessage)
        let store = shared
        store.queue.async {
            store.lock.lock()
            store.stored.insert(entry, at: 0)
            if store.stored.count > maxEntries {
                store.stored.removeLast(store.stored.count - maxEntries)
            }
            let snapshot = store.stored
            store.lock.unlock()
            Self.save(snapshot)
            DispatchQueue.main.async {
                store.entries = snapshot
            }
        }
    }

    /// Removes every saved error.
    func clear() {
        queue.async {
            self.lock.lock()
            self.stored = []
            self.lock.unlock()
            Self.save([])
            DispatchQueue.main.async {
                self.entries = []
            }
        }
    }

    private static func load() -> [ErrorLogEntry] {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
              let decoded = try? JSONDecoder().decode([ErrorLogEntry].self, from: data) else {
            return []
        }
        return Array(decoded.prefix(maxEntries))
    }

    private static func save(_ entries: [ErrorLogEntry]) {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        UserDefaults.standard.set(data, forKey: defaultsKey)
    }

    /// Keeps one line, hides the app container path, drops URL queries and
    /// caps the length.
    private static func clean(_ text: String, limit: Int) -> String {
        var line = text
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let home = NSHomeDirectory()
        let documents = AppPaths.documents.path
        for prefix in [home, "/private" + home, documents, "/private" + documents] where prefix.count > 1 {
            line = line.replacingOccurrences(of: prefix, with: "~")
        }
        if let regex = try? NSRegularExpression(pattern: "(https?://[^\\s?#]+)[?#][^\\s]*") {
            let range = NSRange(line.startIndex..<line.endIndex, in: line)
            line = regex.stringByReplacingMatches(in: line,
                                                  options: [],
                                                  range: range,
                                                  withTemplate: "$1?…")
        }
        if line.count > limit {
            line = String(line.prefix(limit)) + "…"
        }
        return line
    }
}
