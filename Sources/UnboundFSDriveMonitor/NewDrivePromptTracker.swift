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

    /// Processes an updated list of external NTFS drives and returns ALL newly connected
    /// drives eligible for auto-mount or the plug-in Read/Write prompt (supporting USB hubs
    /// and multi-partition NTFS SSDs plugged in simultaneously).
    public mutating func processNewDrives(
        drives: [DetectedDrive],
        activeManagedBSDs: Set<String>
    ) -> [DetectedDrive] {
        let currentIDs = Set(drives.map(\.id))
        let retainedIDs = currentIDs.union(activeManagedBSDs)

        if !hasCompletedInitialSnapshot {
            hasCompletedInitialSnapshot = true
            knownDriveIDs = retainedIDs
            promptedDriveIDs = retainedIDs
            return []
        }

        // Forget drives that have been physically unplugged so re-inserting them prompts again.
        knownDriveIDs = knownDriveIDs.intersection(retainedIDs)
        promptedDriveIDs = promptedDriveIDs.intersection(retainedIDs)

        var candidates: [DetectedDrive] = []
        for drive in drives {
            let isBrandNew = !knownDriveIDs.contains(drive.id)
            let notYetPrompted = !promptedDriveIDs.contains(drive.id)
            let notAlreadyRW = !activeManagedBSDs.contains(drive.id)
            if isBrandNew && notYetPrompted && notAlreadyRW {
                candidates.append(drive)
                promptedDriveIDs.insert(drive.id)
            }
        }

        knownDriveIDs.formUnion(currentIDs)
        return candidates
    }

    /// Processes an updated list of external NTFS drives and returns the first newly connected
    /// drive eligible for the plug-in Read/Write prompt, or `nil`.
    public mutating func process(
        drives: [DetectedDrive],
        activeManagedBSDs: Set<String>
    ) -> DetectedDrive? {
        processNewDrives(drives: drives, activeManagedBSDs: activeManagedBSDs).first
    }
}
