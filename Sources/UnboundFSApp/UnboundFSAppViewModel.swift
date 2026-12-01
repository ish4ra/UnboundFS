// SPDX-License-Identifier: GPL-2.0-or-later

#if os(macOS)
import AppKit
import Foundation
import NTFSVolumeInspector
import UnboundFSCore
import UnboundFSDriveMonitor

@MainActor
final class UnboundFSAppViewModel: ObservableObject {
    @Published private(set) var drives: [DetectedDrive] = []
    @Published private(set) var inspectedImageReport: VolumeSafetyReport?
    @Published private(set) var ejectingDriveID: String?
    @Published var statusBanner: String?
    @Published var errorBanner: String?

    private let monitor: any DriveMonitoring
    private let inspector: any VolumeInspecting

    init(
        monitor: any DriveMonitoring = DiskArbitrationMonitor(),
        inspector: any VolumeInspecting = NTFSVolumeInspector()
    ) {
        self.monitor = monitor
        self.inspector = inspector
        start()
    }

    func start() {
        monitor.startMonitoring { [weak self] updatedDrives in
            Task { @MainActor [weak self] in
                self?.drives = updatedDrives
            }
        }
    }

    func refresh() {
        errorBanner = nil
        let updated = monitor.refreshNow()
        drives = updated
        statusBanner = updated.isEmpty
            ? "Scanned external disks — no external NTFS volumes connected."
            : "Found \(updated.count) external NTFS volume\(updated.count == 1 ? "" : "s")."
    }

    func openInFinder(_ drive: DetectedDrive) {
        guard let mountPoint = drive.mountPoint else {
            errorBanner = "\(drive.volumeName) is not currently mounted."
            return
        }
        NSWorkspace.shared.open(URL(fileURLWithPath: mountPoint))
    }

    func safeEject(_ drive: DetectedDrive) {
        guard ejectingDriveID == nil else { return }
        ejectingDriveID = drive.id
        errorBanner = nil
        statusBanner = "Safely ejecting \(drive.volumeName)…"

        Task {
            do {
                try await monitor.safeEject(drive: drive)
                self.statusBanner = "Safely ejected \(drive.volumeName). You can unplug the drive."
            } catch {
                self.errorBanner = "\(error)"
                self.statusBanner = nil
            }
            self.ejectingDriveID = nil
        }
    }

    func pickAndInspectDisposableImage() {
        let panel = NSOpenPanel()
        panel.title = "Inspect Disposable NTFS Disk Image (Read-Only)"
        panel.message = "Select a raw NTFS partition image (.img / .raw). UnboundFS opens it strictly O_RDONLY and never modifies any bytes."
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false

        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else {
            return
        }

        errorBanner = nil
        let report = inspector.inspect(imagePath: url.path)
        inspectedImageReport = report
        statusBanner = "Inspected \(url.lastPathComponent) strictly read-only."
    }

    func clearInspectedImage() {
        inspectedImageReport = nil
    }

    func quitApp() {
        monitor.stopMonitoring()
        NSApplication.shared.terminate(nil)
    }
}
#endif
