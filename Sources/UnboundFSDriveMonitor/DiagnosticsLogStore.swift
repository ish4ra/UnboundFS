// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation
import UnboundFSCore

/// Single timestamped diagnostic event captured in memory (never contains secrets or passwords).
public struct DiagnosticsEntry: Codable, Sendable, Equatable {
    public let timestampISO8601: String
    public let category: String
    public let message: String

    public init(timestampISO8601: String, category: String, message: String) {
        self.timestampISO8601 = timestampISO8601
        self.category = category
        self.message = message
    }
}

/// Thread-safe bounded ring-buffer logger for 1-click user bug reports.
public final class DiagnosticsLogger: @unchecked Sendable {
    private let lock = NSLock()
    private let maxEntries: Int
    private var entries: [DiagnosticsEntry] = []

    public init(maxEntries: Int = 500) {
        self.maxEntries = max(10, maxEntries)
    }

    public func record(category: String, message: String) {
        let formatter = ISO8601DateFormatter()
        let entry = DiagnosticsEntry(
            timestampISO8601: formatter.string(from: Date()),
            category: category,
            message: message
        )
        lock.lock()
        entries.append(entry)
        if entries.count > maxEntries {
            entries.removeFirst(entries.count - maxEntries)
        }
        lock.unlock()
    }

    public func snapshot() -> [DiagnosticsEntry] {
        lock.lock()
        let copy = entries
        lock.unlock()
        return copy
    }

    public func clear() {
        lock.lock()
        entries.removeAll()
        lock.unlock()
    }
}

/// Builds a sanitized, copy-ready Markdown/text diagnostics bundle for troubleshooting on real hardware.
public enum DiagnosticsReportBuilder {
    public static func buildReport(
        appVersion: String,
        osVersion: String,
        architecture: String,
        updateChannel: UpdateChannel,
        drives: [DetectedDrive],
        activeReadWriteMounts: [String: String],
        entries: [DiagnosticsEntry],
        openMacFUSELogTail: String? = nil,
        fullDiskAccessGranted: Bool? = nil,
        passwordlessModeSummary: String? = nil,
        persistentSigningSummary: String? = nil,
        appearanceMode: String? = nil
    ) -> String {
        var lines: [String] = []
        lines.append("# UnboundFS Diagnostics Report")
        lines.append("")
        lines.append("- App Version: `\(appVersion)`")
        lines.append("- OS: `\(osVersion)`")
        lines.append("- Architecture: `\(architecture)`")
        lines.append("- Update Channel: `\(updateChannel.rawValue)`")
        if let fda = fullDiskAccessGranted {
            lines.append("- Full Disk Access: `\(fda ? "granted" : "not_granted")`")
        }
        if let passwordless = passwordlessModeSummary {
            lines.append("- Passwordless Helper: `\(passwordless)`")
        }
        if let signing = persistentSigningSummary {
            lines.append("- Persistent App Identity: `\(signing)`")
        }
        if let theme = appearanceMode {
            lines.append("- Theme: `\(theme)`")
        }
        lines.append("- Detected External NTFS Drives: `\(drives.count)`")
        lines.append("- Active UnboundFS R/W Mounts: `\(activeReadWriteMounts.count)`")

        if !drives.isEmpty {
            lines.append("")
            lines.append("## Detected External NTFS Drives")
            for drive in drives {
                let rwPath = activeReadWriteMounts[drive.id]
                let verdict = drive.safetyReport?.verdict.rawValue ?? "uninspected"
                lines.append("- `/dev/\(drive.id)` (`\(drive.volumeName)`) — mounted=\(drive.isMounted), path=\(rwPath ?? drive.mountPoint ?? "none"), managedRW=\(rwPath != nil), verdict=\(verdict)")
            }
        }

        lines.append("")
        lines.append("## Recent App Events (\(entries.count))")
        if entries.isEmpty {
            lines.append("_No events recorded yet._")
        } else {
            for entry in entries.suffix(80) {
                lines.append("- [\(entry.timestampISO8601)] [\(entry.category)] \(entry.message)")
            }
        }

        if let fuseTail = openMacFUSELogTail?.trimmingCharacters(in: .whitespacesAndNewlines), !fuseTail.isEmpty {
            lines.append("")
            lines.append("## OpenMacFUSE Log Tail")
            lines.append("```")
            lines.append(fuseTail)
            lines.append("```")
        }

        return lines.joined(separator: "\n") + "\n"
    }
}
