// SPDX-License-Identifier: GPL-2.0-or-later

#if os(macOS)
import AppKit
import Darwin
import Foundation
import NTFSVolumeInspector
import OpenMacFUSEBackend
import UnboundFSCore
import UnboundFSDriveMonitor

/// Tracks an external NTFS partition currently mounted Read/Write via OpenMacFUSE + `ntfs-3g`.
struct ManagedReadWriteMount: Equatable {
    let bsdName: String
    let mountPoint: String
    let safetyReport: VolumeSafetyReport
}

@MainActor
final class UnboundFSAppViewModel: ObservableObject {
    @Published private(set) var drives: [DetectedDrive] = []
    @Published private(set) var managedReadWriteMounts: [String: ManagedReadWriteMount] = [:]
    @Published private(set) var inspectedReportsByBSD: [String: VolumeSafetyReport] = [:]
    @Published private(set) var inspectedImageReport: VolumeSafetyReport?
    @Published private(set) var busyDriveID: String?
    @Published var pendingReadWriteConfirmationDrive: DetectedDrive?
    @Published var statusBanner: String?
    @Published var errorBanner: String?

    private let monitor: any DriveMonitoring
    private let inspector: any VolumeInspecting
    private let coordinator: PhysicalMountCoordinator?

    init(
        monitor: any DriveMonitoring = DiskArbitrationMonitor(),
        inspector: any VolumeInspecting = NTFSVolumeInspector(),
        coordinator: PhysicalMountCoordinator? = PrivilegedToolPaths.fromAppBundle().map { PhysicalMountCoordinator(toolPaths: $0) }
    ) {
        self.monitor = monitor
        self.inspector = inspector
        self.coordinator = coordinator
        start()
    }

    var isPrivilegedHelperAvailable: Bool {
        coordinator != nil
    }

    func start() {
        monitor.startMonitoring { [weak self] updatedDrives in
            Task { @MainActor [weak self] in
                self?.reconcileDrives(updatedDrives)
            }
        }
    }

    func refresh() {
        errorBanner = nil
        let updated = monitor.refreshNow()
        reconcileDrives(updated)
        statusBanner = drives.isEmpty
            ? "Scanned external disks — no external NTFS volumes connected."
            : "Found \(drives.count) external NTFS volume\(drives.count == 1 ? "" : "s")."
    }

    func activeReadWriteMount(for drive: DetectedDrive) -> ManagedReadWriteMount? {
        managedReadWriteMounts[drive.id]
    }

    func effectiveSafetyReport(for drive: DetectedDrive) -> VolumeSafetyReport? {
        managedReadWriteMounts[drive.id]?.safetyReport
            ?? inspectedReportsByBSD[drive.id]
            ?? drive.safetyReport
    }

    func effectiveMountPoint(for drive: DetectedDrive) -> String? {
        managedReadWriteMounts[drive.id]?.mountPoint ?? drive.mountPoint
    }

    func openInFinder(_ drive: DetectedDrive) {
        guard let mountPoint = effectiveMountPoint(for: drive) else {
            errorBanner = "\(drive.volumeName) is not currently mounted."
            return
        }
        NSWorkspace.shared.open(URL(fileURLWithPath: mountPoint))
    }

    func inspectPhysicalDrive(_ drive: DetectedDrive) {
        guard busyDriveID == nil else { return }
        guard let coordinator else {
            errorBanner = "Bundled mount helpers are unavailable when running outside UnboundFS.app."
            return
        }

        busyDriveID = drive.id
        errorBanner = nil
        statusBanner = "Inspecting \(drive.volumeName) strictly read-only…"

        Task.detached(priority: .userInitiated) {
            do {
                let report = try coordinator.inspectPhysicalPartition(bsdName: drive.id)
                await MainActor.run {
                    self.inspectedReportsByBSD[drive.id] = report
                    self.statusBanner = "Read-only inspection complete for \(drive.volumeName): \(report.verdict.rawValue)."
                    self.busyDriveID = nil
                }
            } catch {
                await MainActor.run {
                    self.errorBanner = "\(error)"
                    self.statusBanner = nil
                    self.busyDriveID = nil
                }
            }
        }
    }

    func requestEnableReadWrite(_ drive: DetectedDrive) {
        guard busyDriveID == nil else { return }
        pendingReadWriteConfirmationDrive = drive
    }

    func confirmEnableReadWrite(_ drive: DetectedDrive) {
        pendingReadWriteConfirmationDrive = nil
        guard busyDriveID == nil else { return }
        guard let coordinator else {
            errorBanner = "Bundled mount helpers are unavailable when running outside UnboundFS.app."
            return
        }

        busyDriveID = drive.id
        errorBanner = nil
        statusBanner = "Checking NTFS safety gates and remounting \(drive.volumeName) Read/Write…"

        let uid = getuid()
        let gid = getgid()

        Task.detached(priority: .userInitiated) {
            do {
                let outcome = try coordinator.inspectAndRemountReadWrite(
                    bsdName: drive.id,
                    volumeName: drive.volumeName,
                    uid: uid,
                    gid: gid
                )
                await MainActor.run {
                    switch outcome {
                    case .mountedReadWrite(let mountPoint, let report):
                        self.managedReadWriteMounts[drive.id] = ManagedReadWriteMount(
                            bsdName: drive.id,
                            mountPoint: mountPoint,
                            safetyReport: report
                        )
                        self.inspectedReportsByBSD[drive.id] = report
                        self.statusBanner = "\(drive.volumeName) is now mounted Read/Write at \(mountPoint). Always use Safe Eject before unplugging."
                        self.errorBanner = nil
                    case .blockedBySafetyGate(let report):
                        self.inspectedReportsByBSD[drive.id] = report
                        let summary = DriveDiagnosticsPresenter.summarize(report: report)
                        self.errorBanner = "Write mode blocked for \(drive.volumeName): \(summary.headline). \(summary.detail)"
                        self.statusBanner = nil
                    }
                    self.busyDriveID = nil
                }
            } catch {
                await MainActor.run {
                    self.errorBanner = "\(error)"
                    self.statusBanner = nil
                    self.busyDriveID = nil
                }
            }
        }
    }

    func switchToReadOnly(_ drive: DetectedDrive) {
        guard busyDriveID == nil else { return }
        guard let managed = managedReadWriteMounts[drive.id], let coordinator else { return }

        busyDriveID = drive.id
        errorBanner = nil
        statusBanner = "Flushing and switching \(drive.volumeName) back to Read-Only…"

        Task.detached(priority: .userInitiated) {
            do {
                try coordinator.switchToReadOnly(bsdName: drive.id, mountPoint: managed.mountPoint)
                await MainActor.run {
                    self.managedReadWriteMounts.removeValue(forKey: drive.id)
                    self.statusBanner = "\(drive.volumeName) switched safely back to macOS Read-Only."
                    self.busyDriveID = nil
                    self.refresh()
                }
            } catch {
                await MainActor.run {
                    self.errorBanner = "\(error)"
                    self.statusBanner = nil
                    self.busyDriveID = nil
                }
            }
        }
    }

    func safeEject(_ drive: DetectedDrive) {
        guard busyDriveID == nil else { return }
        busyDriveID = drive.id
        errorBanner = nil
        statusBanner = "Safely ejecting \(drive.volumeName)…"

        if let managed = managedReadWriteMounts[drive.id], let coordinator {
            Task.detached(priority: .userInitiated) {
                do {
                    try coordinator.safeEjectManagedMount(
                        wholeDiskBSDName: drive.wholeDiskBSDName,
                        mountPoint: managed.mountPoint
                    )
                    await MainActor.run {
                        self.managedReadWriteMounts.removeValue(forKey: drive.id)
                        self.inspectedReportsByBSD.removeValue(forKey: drive.id)
                        self.statusBanner = "Safely ejected \(drive.volumeName). You can unplug the drive."
                        self.busyDriveID = nil
                        self.refresh()
                    }
                } catch {
                    await MainActor.run {
                        self.errorBanner = "\(error)"
                        self.statusBanner = nil
                        self.busyDriveID = nil
                    }
                }
            }
            return
        }

        Task {
            do {
                try await monitor.safeEject(drive: drive)
                self.inspectedReportsByBSD.removeValue(forKey: drive.id)
                self.statusBanner = "Safely ejected \(drive.volumeName). You can unplug the drive."
            } catch {
                self.errorBanner = "\(error)"
                self.statusBanner = nil
            }
            self.busyDriveID = nil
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

    // MARK: - Helpers

    private func reconcileDrives(_ incoming: [DetectedDrive]) {
        let incomingIDs = Set(incoming.map(\.id))
        // Drop stale managed mounts if the underlying disk disappeared.
        managedReadWriteMounts = managedReadWriteMounts.filter { incomingIDs.contains($0.key) }
        drives = incoming
    }
}
#endif
