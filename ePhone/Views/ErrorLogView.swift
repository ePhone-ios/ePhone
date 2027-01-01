//
//  ErrorLogView.swift
//  ePhone
//
//  Settings -> Error log: saved errors from setup, downloads, boot, installs,
//  system images, cores and the library. Copy or clear the list here.
//

import SwiftUI
import UIKit

struct ErrorLogView: View {
    @ObservedObject private var log = ErrorLogStore.shared
    @State private var showClearConfirm = false
    @State private var copied = false

    var body: some View {
        List {
            if log.entries.isEmpty {
                Section {
                    Text("No errors logged.")
                        .foregroundColor(.secondary)
                } header: {
                    Text("Errors")
                } footer: {
                    Text("ePhone records setup, download, boot, install, system image, core, backup and library errors here. The log stays on this iPhone.")
                }
            } else {
                Section {
                    ForEach(log.entries) { entry in
                        ErrorLogRow(entry: entry)
                    }
                } header: {
                    Text("\(log.entries.count) error\(log.entries.count == 1 ? "" : "s")")
                } footer: {
                    Text("Newest first. ePhone keeps the last \(ErrorLogStore.maxEntries) errors. The log stays on this iPhone.")
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Error log")
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                Button(action: copyLog) {
                    Label(copied ? "Copied" : "Copy",
                          systemImage: copied ? "checkmark" : "doc.on.doc")
                }
                .disabled(log.entries.isEmpty)
                .accessibilityLabel(copied ? "Error log copied" : "Copy error log")
                Button(role: .destructive, action: { showClearConfirm = true }) {
                    Label("Clear", systemImage: "trash")
                }
                .disabled(log.entries.isEmpty)
                .accessibilityLabel("Clear error log")
            }
        }
        .alert(isPresented: $showClearConfirm) {
            Alert(title: Text("Clear error log?"),
                  message: Text("This removes every saved error from this iPhone."),
                  primaryButton: .destructive(Text("Clear")) {
                      log.clear()
                  },
                  secondaryButton: .cancel())
        }
    }

    private func copyLog() {
        UIPasteboard.general.string = log.entries.map { ErrorLogFormat.line($0) }.joined(separator: "\n")
        copied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            copied = false
        }
    }
}

private struct ErrorLogRow: View {
    let entry: ErrorLogEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(entry.area)
                    .font(.footnote.weight(.semibold))
                    .foregroundColor(.orange)
                Spacer(minLength: 4)
                Text(ErrorLogFormat.date(entry.date))
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
            if !entry.context.isEmpty {
                Text(entry.context)
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.secondary)
                    .lineLimit(2)
            }
            Text(entry.message)
                .font(.footnote)
                .foregroundColor(.primary)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        .padding(.vertical, 2)
    }
}
