// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation

/// Pure, cross-platform state machine deciding when to present the auto plug-in
/// Read/Write prompt for newly connected external NTFS drives.
///
/// Guarantees:
/// - Never prompts for drives that were already attached when UnboundFS launched.
/// - Prompts once when a new external NTFS drive is plugged in.
/// - Does not re-prompt during an active Read/Write mount or after switching back to Read-Only.
/// - Resets cleanly once the drive is physically unplugged so plugging it back in prompts again.
public struct NewDrivePromptTracker: Sendable, Equatable {
    private var hasCompletedInitialSnapshot: Bool = false
    private var knownDriveIDs: Set<String> = []
    private var promptedDriveIDs: Set<String> = []

    public init() {}

    /// Marks a partition BSD name as already handled in this attachment session
    /// (for example, after manually enabling R/W or switching back to Read-Only).
    public mutating func markPrompted(_ bsdName: String) {
        knownDriveIDs.insert(bsdName)
        promptedDriveIDs.insert(bsdName)
    }

    /// Processes an updated list of external NTFS drives and returns a newly connected
    /// drive eligible for the plug-in Read/Write prompt, or `nil`.
    public mutating func process(
        drives: [DetectedDrive],
        activeManagedBSDs: Set<String>
    ) -> DetectedDrive? {
        let currentIDs = Set(drives.map(\.id))
        let retainedIDs = currentIDs.union(activeManagedBSDs)

        if !hasCompletedInitialSnapshot {
            hasCompletedInitialSnapshot = true
            knownDriveIDs = retainedIDs
            promptedDriveIDs = retainedIDs
            return nil
        }

        // Forget drives that have been physically unplugged so re-inserting them prompts again.
        knownDriveIDs = knownDriveIDs.intersection(retainedIDs)
        promptedDriveIDs = promptedDriveIDs.intersection(retainedIDs)

        var candidate: DetectedDrive?
        for drive in drives {
            let isBrandNew = !knownDriveIDs.contains(drive.id)
            let notYetPrompted = !promptedDriveIDs.contains(drive.id)
            let notAlreadyRW = !activeManagedBSDs.contains(drive.id)
            if isBrandNew && notYetPrompted && notAlreadyRW && candidate == nil {
                candidate = drive
            }
        }

        knownDriveIDs.formUnion(currentIDs)
        if let candidate {
            promptedDriveIDs.insert(candidate.id)
        }
        return candidate
    }
}
