// SPDX-License-Identifier: GPL-2.0-or-later

#if os(macOS)
import AppKit
import Darwin
import Foundation
import NTFSVolumeInspector
import OpenMacFUSEBackend
import ServiceManagement
import UnboundFSCore
import UnboundFSDriveMonitor

/// Tracks an external NTFS partition currently mounted Read/Write via OpenMacFUSE + `ntfs-3g`.
struct ManagedReadWriteMount: Equatable, Sendable {
    let bsdName: String
    let mountPoint: String
    let safetyReport: VolumeSafetyReport?
}

/// Identifies the operation that failed because another process held open files on the volume.
enum BlockedVolumeAction: Equatable {
    case eject
    case disableReadWrite

    var actionLabel: String {
        switch self {
        case .eject: return "Eject"
        case .disableReadWrite: return "Disable R/W"
        }
    }
}

/// Actionable alert payload listing the specific macOS apps/processes blocking unmount or Eject.
struct VolumeBlockerAlert: Equatable {
    let drive: DetectedDrive
    let mountPoint: String
    let action: BlockedVolumeAction
    let processes: [BlockingVolumeProcess]
}

@MainActor
final class UnboundFSAppViewModel: ObservableObject {
    private enum DefaultsKeys {
        static let updateChannel = "UnboundFS.UpdateChannel"
        static let checkUpdatesOnLaunch = "UnboundFS.CheckUpdatesOnLaunch"
        static let openInFinderOnMount = "UnboundFS.OpenInFinderOnMountV2"
        static let promptOnDriveConnect = "UnboundFS.PromptOnDriveConnect"
        static let showActiveDrivesOnDesktop = "UnboundFS.ShowActiveDrivesOnDesktop"
        static let cleanMacOSJunkOnEject = "UnboundFS.CleanMacOSJunkOnEject"
        static let appearanceMode = "UnboundFS.AppearanceMode"
        static let dismissedPasswordlessBanner = "UnboundFS.DismissedPasswordlessBanner"
        static let dismissedPersistentSigningBanner = "UnboundFS.DismissedPersistentSigningBanner"
        static let rememberedAutoMountDrives = "UnboundFS.RememberedAutoMountDrives"
    }

    @Published private(set) var drives: [DetectedDrive] = []
    @Published private(set) var managedReadWriteMounts: [String: ManagedReadWriteMount] = [:] {
        didSet {
            syncDesktopShortcuts()
        }
    }
    @Published private(set) var inspectedReportsByBSD: [String: VolumeSafetyReport] = [:]
    @Published private(set) var inspectedImageReport: VolumeSafetyReport?
    @Published private(set) var busyDriveID: String?
    @Published private(set) var isPerformingBulkAction: Bool = false
    @Published private(set) var updateState: UpdateState = .idle
    @Published private(set) var updateChannel: UpdateChannel
    @Published private(set) var checkUpdatesOnLaunch: Bool
    @Published private(set) var openInFinderOnMount: Bool
    @Published private(set) var promptOnDriveConnect: Bool
    @Published private(set) var showActiveDrivesOnDesktop: Bool
    @Published private(set) var cleanMacOSJunkOnEject: Bool
    @Published private(set) var appearanceMode: AppAppearanceMode
    @Published private(set) var resolvedAppIconVariant: AppIconManager.ResolvedVariant = .dark
    @Published private(set) var isUpdatingAppIcon: Bool = false
    @Published private(set) var pendingBundleIconSync: Bool = false
    @Published private(set) var autoMountStore: AutoMountDriveStore = AutoMountDriveStore()
    @Published private(set) var passwordlessStatus: PasswordlessHelperStatus = .notInstalled
    @Published private(set) var isUpdatingPasswordlessHelper: Bool = false
    @Published private(set) var persistentSigningStatus: PersistentSigningStatus = .adHoc
    @Published private(set) var isUpdatingPersistentSigning: Bool = false
    @Published private(set) var launchAtLoginEnabled: Bool = false
    @Published private(set) var diagnosticEventCount: Int = 0
    @Published private(set) var recentDiagnosticEntries: [DiagnosticsEntry] = []
    @Published var pendingReadWriteConfirmationDrive: DetectedDrive?
    @Published var pendingJournalRecoveryDrive: DetectedDrive?
    @Published var pendingQuitConfirmation: Bool = false
    @Published var blockingProcessesAlert: VolumeBlockerAlert?
    @Published var needsFullDiskAccessPrompt: Bool = false
    @Published private(set) var hasFullDiskAccess: Bool = true
    @Published var dismissedSetupBanner: Bool = false
    @Published var dismissedPasswordlessBanner: Bool = false
    @Published var dismissedPersistentSigningBanner: Bool = false
    @Published var statusBanner: String?
    @Published var errorBanner: String?

    private let monitor: any DriveMonitoring
    private let inspector: any VolumeInspecting
    private let coordinator: PhysicalMountCoordinator?
    private let updater: InAppUpdater
    private let codeSigner = PersistentCodeSigner()
    private let logger = DiagnosticsLogger(maxEntries: 500)
    private let plugInPromptController = DrivePlugInPromptWindowController()
    private let desktopShortcuts = DesktopVolumeShortcutManager()
    private let appIconManager = AppIconManager()
    private var promptTracker = NewDrivePromptTracker()
    private var pendingAutoMountQueue: [DetectedDrive] = []
    private let startupGraceDeadline = Date().addingTimeInterval(2.0)
    private var sleepObserver: NSObjectProtocol?
    private var wakeObserver: NSObjectProtocol?

    init(
        monitor: any DriveMonitoring = DiskArbitrationMonitor(),
        inspector: any VolumeInspecting = NTFSVolumeInspector(),
        coordinator: PhysicalMountCoordinator? = PrivilegedToolPaths.fromAppBundle().map { PhysicalMountCoordinator(toolPaths: $0) },
        updater: InAppUpdater = InAppUpdater()
    ) {
        self.monitor = monitor
        self.inspector = inspector
        self.coordinator = coordinator
        self.updater = updater

        let defaults = UserDefaults.standard
        if let savedChannel = defaults.string(forKey: DefaultsKeys.updateChannel),
           let parsed = UpdateChannel(rawValue: savedChannel) {
            self.updateChannel = parsed
        } else {
            self.updateChannel = UpdateChannel.defaultChannel(for: InAppUpdater.currentVersion)
        }

        if defaults.object(forKey: DefaultsKeys.checkUpdatesOnLaunch) != nil {
            self.checkUpdatesOnLaunch = defaults.bool(forKey: DefaultsKeys.checkUpdatesOnLaunch)
        } else {
            self.checkUpdatesOnLaunch = true
        }

        if defaults.object(forKey: DefaultsKeys.openInFinderOnMount) != nil {
            self.openInFinderOnMount = defaults.bool(forKey: DefaultsKeys.openInFinderOnMount)
        } else {
            self.openInFinderOnMount = false
        }

        if defaults.object(forKey: DefaultsKeys.promptOnDriveConnect) != nil {
            self.promptOnDriveConnect = defaults.bool(forKey: DefaultsKeys.promptOnDriveConnect)
        } else {
            self.promptOnDriveConnect = true
        }

        if defaults.object(forKey: DefaultsKeys.showActiveDrivesOnDesktop) != nil {
            self.showActiveDrivesOnDesktop = defaults.bool(forKey: DefaultsKeys.showActiveDrivesOnDesktop)
        } else {
            self.showActiveDrivesOnDesktop = true
        }

        if defaults.object(forKey: DefaultsKeys.cleanMacOSJunkOnEject) != nil {
            self.cleanMacOSJunkOnEject = defaults.bool(forKey: DefaultsKeys.cleanMacOSJunkOnEject)
        } else {
            self.cleanMacOSJunkOnEject = false
        }

        if let savedAppearance = defaults.string(forKey: DefaultsKeys.appearanceMode),
           let parsedAppearance = AppAppearanceMode(rawValue: savedAppearance) {
            self.appearanceMode = parsedAppearance
        } else {
            self.appearanceMode = .dark
        }

        if let savedAutoMountData = defaults.data(forKey: DefaultsKeys.rememberedAutoMountDrives) {
            self.autoMountStore = AutoMountDriveStore.decode(from: savedAutoMountData)
        }

        self.dismissedPasswordlessBanner = defaults.bool(forKey: DefaultsKeys.dismissedPasswordlessBanner)
        self.dismissedPersistentSigningBanner = defaults.bool(forKey: DefaultsKeys.dismissedPersistentSigningBanner)

        self.launchAtLoginEnabled = (SMAppService.mainApp.status == .enabled)
        self.hasFullDiskAccess = Self.checkFullDiskAccessGranted()

        log("app", "UnboundFS v\(InAppUpdater.currentAppVersionString) launched (\(InAppUpdater.currentArchitecture), channel=\(self.updateChannel.rawValue), theme=\(self.appearanceMode.rawValue), fda=\(self.hasFullDiskAccess), rememberedDrives=\(self.autoMountStore.count))")
        let initialLiveMounts = ActiveOpenMacFUSEMountDetector.detectLiveMounts()
        for active in initialLiveMounts {
            self.managedReadWriteMounts[active.bsdName] = ManagedReadWriteMount(
                bsdName: active.bsdName,
                mountPoint: active.mountPoint,
                safetyReport: nil
            )
            self.promptTracker.markPrompted(active.bsdName)
        }
        self.resolvedAppIconVariant = AppIconManager.resolveVariant(for: self.appearanceMode)
        syncDesktopShortcuts()
        installSleepWakeObservers()
        Task { @MainActor [weak self] in
            self?.applyAppearanceAndIcon()
        }
        start()
        syncLiveOpenMacFUSEMounts(reason: "launch")
        refreshPasswordlessStatus()
        refreshPersistentSigningStatus()

        if self.checkUpdatesOnLaunch {
            checkForUpdates(manual: false)
        }
    }

    var isPrivilegedHelperAvailable: Bool {
        coordinator != nil
    }

    var hasAvailableUpdate: Bool {
        if case .updateAvailable = updateState { return true }
        return false
    }

    func start() {
        monitor.startMonitoring { [weak self] updatedDrives in
            Task { @MainActor [weak self] in
                self?.reconcileDrives(updatedDrives)
            }
        }
    }

    func refresh(updateBanner: Bool = true) {
        if updateBanner {
            errorBanner = nil
        }
        refreshFullDiskAccessStatus()
        let updated = monitor.refreshNow()
        reconcileDrives(updated)
        syncLiveOpenMacFUSEMounts(reason: "refresh")
        if updateBanner {
            log("drives", "Manual refresh detected \(drives.count) external NTFS volume(s)")
            statusBanner = drives.isEmpty
                ? "Scanned external disks — no external NTFS volumes connected."
                : "Found \(drives.count) external NTFS volume\(drives.count == 1 ? "" : "s")."
        }
    }

    /// Refreshes live total/available space metrics for all active R/W mounts when the popover opens.
    func refreshActiveMountCapacities() {
        guard !managedReadWriteMounts.isEmpty else { return }
        mergeManagedMountsIntoDriveList()
    }

    func setOpenInFinderOnMount(_ enabled: Bool) {
        openInFinderOnMount = enabled
        UserDefaults.standard.set(enabled, forKey: DefaultsKeys.openInFinderOnMount)
        log("settings", "Open in Finder after enabling R/W set to \(enabled)")
    }

    func setPromptOnDriveConnect(_ enabled: Bool) {
        promptOnDriveConnect = enabled
        UserDefaults.standard.set(enabled, forKey: DefaultsKeys.promptOnDriveConnect)
        if !enabled {
            plugInPromptController.dismiss()
        }
        log("settings", "Prompt on external NTFS plug-in set to \(enabled)")
    }

    func setShowActiveDrivesOnDesktop(_ enabled: Bool) {
        showActiveDrivesOnDesktop = enabled
        UserDefaults.standard.set(enabled, forKey: DefaultsKeys.showActiveDrivesOnDesktop)
        syncDesktopShortcuts()
        log("settings", "Show active R/W drives on Desktop set to \(enabled)")
    }

    func setCleanMacOSJunkOnEject(_ enabled: Bool) {
        cleanMacOSJunkOnEject = enabled
        UserDefaults.standard.set(enabled, forKey: DefaultsKeys.cleanMacOSJunkOnEject)
        log("settings", "Auto-clean macOS metadata junk before ejecting set to \(enabled)")
    }

    func setAppearanceMode(_ mode: AppAppearanceMode) {
        guard appearanceMode != mode else { return }
        appearanceMode = mode
        UserDefaults.standard.set(mode.rawValue, forKey: DefaultsKeys.appearanceMode)
        applyAppearanceAndIcon()
        log("appearance", "Unified theme & app icon set to \(mode.rawValue)")

        // If Persistent App Identity is active, the on-disk .app icon differs, and no R/W
        // drive is currently mounted, perform a clean detached swap-and-relaunch (~0.8s)
        // so Finder/Applications update immediately without invalidating macOS 15 TCC.
        if pendingBundleIconSync && managedReadWriteMounts.isEmpty {
            applyBundleIconAndRelaunch()
        }
    }

    func applyAppearanceAndIcon() {
        if let app = NSApp {
            app.appearance = appearanceMode.nsAppearance
        }
        plugInPromptController.updateAppearance(appearanceMode.nsAppearance)
        resolvedAppIconVariant = appIconManager.applyRunningAppIcon(for: appearanceMode)
        refreshPendingBundleIconSync()
    }

    func refreshPendingBundleIconSync() {
        guard persistentSigningStatus.isActive else {
            pendingBundleIconSync = false
            return
        }
        let bundlePath = Bundle.main.bundlePath
        guard bundlePath.hasSuffix(".app") else {
            pendingBundleIconSync = false
            return
        }
        let targetIconName = resolvedAppIconVariant.bundleIconFileName
        let currentIconName = PersistentCodeSigner.currentBundleIconFile(forAppAt: bundlePath)
        pendingBundleIconSync = (currentIconName != nil && currentIconName != targetIconName)
    }

    func applyBundleIconAndRelaunch() {
        guard !isUpdatingAppIcon, !isUpdatingPersistentSigning else { return }
        guard persistentSigningStatus.isActive else { return }
        guard managedReadWriteMounts.isEmpty else {
            errorBanner = "Eject or Disable R/W on active drives before applying the new .app icon (UnboundFS will briefly relaunch)."
            return
        }

        let targetIconName = resolvedAppIconVariant.bundleIconFileName
        isUpdatingAppIcon = true
        let signer = codeSigner

        Task.detached(priority: .userInitiated) {
            do {
                let launched = try signer.stageIconSwapAndRelaunchCurrentApp(iconName: targetIconName)
                await MainActor.run {
                    if launched {
                        self.log("appearance", "Staged \(targetIconName).icns with Persistent App Identity; relaunching cleanly")
                        self.plugInPromptController.dismiss()
                        self.monitor.stopMonitoring()
                        NSApplication.shared.terminate(nil)
                    } else {
                        self.isUpdatingAppIcon = false
                        self.refreshPendingBundleIconSync()
                    }
                }
            } catch {
                await MainActor.run {
                    self.isUpdatingAppIcon = false
                    self.refreshPendingBundleIconSync()
                    self.log("appearance", "Skipped .app bundle icon swap: \(error)")
                }
            }
        }
    }

    private func syncDesktopShortcuts() {
        let activeMountPoints = Set(managedReadWriteMounts.values.map(\.mountPoint))
        desktopShortcuts.syncShortcuts(
            activeMountPoints: activeMountPoints,
            enabled: showActiveDrivesOnDesktop
        ) { [weak self] message in
            self?.log("desktop", message)
        }
    }

    func dismissPasswordlessSetupBanner() {
        dismissedPasswordlessBanner = true
        UserDefaults.standard.set(true, forKey: DefaultsKeys.dismissedPasswordlessBanner)
    }

    func refreshPasswordlessStatus() {
        guard let coordinator else {
            passwordlessStatus = .notInstalled
            return
        }
        Task.detached(priority: .utility) {
            let status = coordinator.passwordlessHelperStatus()
            await MainActor.run {
                self.passwordlessStatus = status
            }
        }
    }

    func enablePasswordlessMode() {
        guard !isUpdatingPasswordlessHelper else { return }
        guard let coordinator else {
            errorBanner = "Bundled mount helpers are unavailable when running outside UnboundFS.app."
            return
        }

        isUpdatingPasswordlessHelper = true
        errorBanner = nil
        statusBanner = "Installing root-locked passwordless helper (enter your Mac password once)…"
        log("passwordless", "Requesting 1-time administrator setup for passwordless helper")

        Task.detached(priority: .userInitiated) {
            do {
                try coordinator.installPasswordlessHelper()
                let updatedStatus = coordinator.passwordlessHelperStatus()
                await MainActor.run {
                    self.passwordlessStatus = updatedStatus
                    self.isUpdatingPasswordlessHelper = false
                    if updatedStatus == .installedAndCurrent {
                        self.log("passwordless", "Passwordless helper installed and verified via sudo -n")
                        self.statusBanner = "Passwordless Mode enabled! Future NTFS Read/Write mounts will not ask for your password."
                        self.errorBanner = nil
                    } else {
                        self.log("passwordless", "Helper installed but probe returned \(updatedStatus)")
                        self.errorBanner = "Helper was installed, but sudo verification did not confirm active passwordless access."
                        self.statusBanner = nil
                    }
                }
            } catch {
                await MainActor.run {
                    self.isUpdatingPasswordlessHelper = false
                    self.log("passwordless", "Passwordless setup failed: \(error)")
                    self.errorBanner = "\(error)"
                    self.statusBanner = nil
                }
            }
        }
    }

    func disablePasswordlessMode() {
        guard !isUpdatingPasswordlessHelper else { return }
        guard let coordinator else { return }

        isUpdatingPasswordlessHelper = true
        errorBanner = nil
        statusBanner = "Removing Passwordless Mode helper and sudoers rule…"
        log("passwordless", "Requesting removal of passwordless helper")

        Task.detached(priority: .userInitiated) {
            do {
                try coordinator.uninstallPasswordlessHelper()
                let updatedStatus = coordinator.passwordlessHelperStatus()
                await MainActor.run {
                    self.passwordlessStatus = updatedStatus
                    self.isUpdatingPasswordlessHelper = false
                    self.log("passwordless", "Passwordless helper removed cleanly")
                    self.statusBanner = "Passwordless Mode removed. UnboundFS will ask for your password per action."
                    self.errorBanner = nil
                }
            } catch {
                await MainActor.run {
                    self.isUpdatingPasswordlessHelper = false
                    self.log("passwordless", "Passwordless removal failed: \(error)")
                    self.errorBanner = "\(error)"
                    self.statusBanner = nil
                }
            }
        }
    }

    func dismissPersistentSigningBannerAction() {
        dismissedPersistentSigningBanner = true
        UserDefaults.standard.set(true, forKey: DefaultsKeys.dismissedPersistentSigningBanner)
    }

    func refreshPersistentSigningStatus() {
        let signer = codeSigner
        let bundlePath = Bundle.main.bundlePath
        Task.detached(priority: .utility) {
            let status = signer.currentStatus(forAppAt: bundlePath)
            await MainActor.run {
                self.persistentSigningStatus = status
                self.refreshPendingBundleIconSync()
            }
        }
    }

    func enablePersistentSigningAndRelaunch() {
        guard !isUpdatingPersistentSigning else { return }
        guard managedReadWriteMounts.isEmpty else {
            errorBanner = "Switch active Read/Write drives to Read-Only or Safe Eject them before applying Persistent App Identity (UnboundFS will relaunch)."
            return
        }

        isUpdatingPersistentSigning = true
        errorBanner = nil
        statusBanner = "Creating local signing identity and re-signing UnboundFS.app…"
        log("signing", "Applying persistent local code-signing identity to \(Bundle.main.bundlePath)")

        let signer = codeSigner
        Task.detached(priority: .userInitiated) {
            do {
                let sha1 = try signer.stageSignAndRelaunchCurrentApp()
                await MainActor.run {
                    self.log("signing", "Signed staged bundle with persistent leaf SHA-1 \(sha1.prefix(12))…; relaunching now")
                    self.plugInPromptController.dismiss()
                    self.monitor.stopMonitoring()
                    NSApplication.shared.terminate(nil)
                }
            } catch {
                await MainActor.run {
                    self.isUpdatingPersistentSigning = false
                    self.log("signing", "Persistent signing failed: \(error)")
                    self.errorBanner = "\(error)"
                    self.statusBanner = nil
                }
            }
        }
    }

    func removePersistentSigningIdentity() {
        guard !isUpdatingPersistentSigning else { return }
        isUpdatingPersistentSigning = true
        errorBanner = nil
        let signer = codeSigner
        let bundlePath = Bundle.main.bundlePath
        Task.detached(priority: .userInitiated) {
            do {
                try signer.removeLocalSigningIdentity()
                let updated = signer.currentStatus(forAppAt: bundlePath)
                await MainActor.run {
                    self.persistentSigningStatus = updated
                    self.isUpdatingPersistentSigning = false
                    self.log("signing", "Removed local persistent signing keychain cleanly")
                    self.statusBanner = "Removed local signing identity. Future updates will use standard ad-hoc signing."
                }
            } catch {
                await MainActor.run {
                    self.isUpdatingPersistentSigning = false
                    self.log("signing", "Failed removing local signing identity: \(error)")
                    self.errorBanner = "\(error)"
                }
            }
        }
    }

    func refreshFullDiskAccessStatus() {
        let granted = Self.checkFullDiskAccessGranted()
        hasFullDiskAccess = granted
        if granted {
            needsFullDiskAccessPrompt = false
        }
    }

    /// Strictly read-only (`O_RDONLY`) check for macOS Full Disk Access using the
    /// current user's TCC database (`~/Library/Application Support/com.apple.TCC/TCC.db`),
    /// which macOS protects behind `kTCCServiceSystemPolicyAllFiles`.
    static func checkFullDiskAccessGranted() -> Bool {
        let tccPath = NSHomeDirectory() + "/Library/Application Support/com.apple.TCC/TCC.db"
        let fd = open(tccPath, O_RDONLY)
        if fd >= 0 {
            close(fd)
            return true
        }
        let err = errno
        return (err != EPERM && err != EACCES)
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
        log("ui", "Opening Finder at \(mountPoint)")
        NSWorkspace.shared.open(URL(fileURLWithPath: mountPoint))
    }

    func openFullDiskAccessSettings() {
        log("permissions", "Opening macOS Full Disk Access settings pane")
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }

    func revealAppInFinder() {
        log("permissions", "Revealing \(Bundle.main.bundleURL.path) in Finder")
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }

    /// Cleanly relaunches the running `UnboundFS.app` (for example after granting Full Disk Access)
    /// without modifying the app bundle. Guarded so active R/W mounts are never abandoned.
    func relaunchAppCleanly() {
        guard managedReadWriteMounts.isEmpty else {
            errorBanner = "Eject or Disable R/W on active drives before relaunching UnboundFS."
            return
        }
        let bundlePath = Bundle.main.bundlePath
        guard bundlePath.hasSuffix(".app") else {
            errorBanner = "Relaunch is only available when running from UnboundFS.app."
            return
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "sleep 0.6; /usr/bin/open -n \"$1\"", "_", bundlePath]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            log("app", "Scheduled clean relaunch for \(bundlePath)")
            terminateNow()
        } catch {
            log("app", "Clean relaunch failed: \(error)")
            errorBanner = "Could not relaunch automatically: \(error.localizedDescription)"
        }
    }

    func inspectPhysicalDrive(_ drive: DetectedDrive) {
        guard busyDriveID == nil, !isPerformingBulkAction else { return }
        guard let coordinator else {
            errorBanner = "Bundled mount helpers are unavailable when running outside UnboundFS.app."
            return
        }

        busyDriveID = drive.id
        errorBanner = nil
        blockingProcessesAlert = nil
        needsFullDiskAccessPrompt = false
        statusBanner = "Inspecting \(drive.volumeName) strictly read-only…"
        log("inspect", "Starting raw O_RDONLY inspection for /dev/\(drive.id)")

        Task.detached(priority: .userInitiated) {
            do {
                let report = try coordinator.inspectPhysicalPartition(bsdName: drive.id)
                await MainActor.run {
                    self.inspectedReportsByBSD[drive.id] = report
                    let reasonSummary = report.reasons.map { "\($0.code.rawValue): \($0.summary)" }.joined(separator: " | ")
                    self.log("inspect", "/dev/\(drive.id) verdict=\(report.verdict.rawValue) \(reasonSummary)")
                    if report.reasons.contains(where: { $0.code == .fullDiskAccessRequired }) {
                        self.needsFullDiskAccessPrompt = true
                        self.errorBanner = "Full Disk Access is required to inspect \(drive.volumeName). Enable UnboundFS in System Settings → Privacy & Security → Full Disk Access, then quit and reopen UnboundFS."
                        self.statusBanner = nil
                    } else {
                        self.statusBanner = "Read-only inspection complete for \(drive.volumeName): \(report.verdict.rawValue)."
                    }
                    self.busyDriveID = nil
                    self.drainPendingAutoMountQueue()
                }
            } catch {
                await MainActor.run {
                    self.log("inspect", "/dev/\(drive.id) error: \(error)")
                    self.errorBanner = "\(error)"
                    self.statusBanner = nil
                    self.busyDriveID = nil
                    self.drainPendingAutoMountQueue()
                }
            }
        }
    }

    func requestEnableReadWrite(_ drive: DetectedDrive) {
        guard busyDriveID == nil, !isPerformingBulkAction else { return }
        blockingProcessesAlert = nil
        pendingJournalRecoveryDrive = nil
        pendingReadWriteConfirmationDrive = drive
    }

    func requestRecoverAndEnableReadWrite(_ drive: DetectedDrive) {
        guard busyDriveID == nil, !isPerformingBulkAction else { return }
        blockingProcessesAlert = nil
        pendingReadWriteConfirmationDrive = nil
        pendingJournalRecoveryDrive = drive
    }

    func isAutoMountRemembered(_ drive: DetectedDrive) -> Bool {
        autoMountStore.isRemembered(drive)
    }

    func setAutoMountRemembered(_ enabled: Bool, for drive: DetectedDrive) {
        if enabled {
            let allowV1 = autoMountStore.rule(for: drive)?.allowRecoverableV1Journal
                ?? (effectiveSafetyReport(for: drive)?.isRecoverableV1JournalOnly == true)
            autoMountStore.remember(drive: drive, allowRecoverableV1Journal: allowV1)
            log("auto-mount", "Remembered \(drive.volumeName) (\(drive.persistentIdentityKey)) for automatic R/W on plug-in")
        } else {
            autoMountStore.forget(drive: drive)
            log("auto-mount", "Removed \(drive.volumeName) (\(drive.persistentIdentityKey)) from automatic R/W list")
        }
        persistAutoMountStore()
    }

    func forgetRememberedAutoMountDrive(identityKey: String) {
        let label = autoMountStore.rulesByIdentity[identityKey]?.volumeName ?? identityKey
        autoMountStore.forget(identityKey: identityKey)
        persistAutoMountStore()
        log("auto-mount", "Forgot remembered auto-R/W drive \(label) (\(identityKey))")
        statusBanner = "Removed \(label) from remembered auto-R/W drives."
    }

    func clearAllRememberedAutoMountDrives() {
        autoMountStore.forgetAll()
        persistAutoMountStore()
        log("auto-mount", "Cleared all remembered auto-R/W drives")
        statusBanner = "Cleared all remembered auto-R/W drives."
    }

    private func persistAutoMountStore() {
        if let data = autoMountStore.encodeJSONData() {
            UserDefaults.standard.set(data, forKey: DefaultsKeys.rememberedAutoMountDrives)
        }
    }

    func confirmEnableReadWrite(_ drive: DetectedDrive, rememberForAutoMount: Bool = true) {
        performRemountReadWrite(
            drive,
            allowRecoverableV1Journal: false,
            rememberForAutoMount: rememberForAutoMount
        )
    }

    func confirmRecoverAndEnableReadWrite(_ drive: DetectedDrive, rememberForAutoMount: Bool = true) {
        performRemountReadWrite(
            drive,
            allowRecoverableV1Journal: true,
            rememberForAutoMount: rememberForAutoMount
        )
    }

    private func performRemountReadWrite(
        _ drive: DetectedDrive,
        allowRecoverableV1Journal: Bool,
        rememberForAutoMount: Bool,
        initialSettleDelayMs: UInt64 = 0
    ) {
        pendingReadWriteConfirmationDrive = nil
        pendingJournalRecoveryDrive = nil
        blockingProcessesAlert = nil
        guard busyDriveID == nil, !isPerformingBulkAction else { return }
        guard let coordinator else {
            errorBanner = "Bundled mount helpers are unavailable when running outside UnboundFS.app."
            return
        }

        promptTracker.markPrompted(drive.id)
        busyDriveID = drive.id
        errorBanner = nil
        needsFullDiskAccessPrompt = false
        statusBanner = allowRecoverableV1Journal
            ? "Recovering v1.1 journal and mounting \(drive.volumeName) Read/Write…"
            : "Checking NTFS safety gates and remounting \(drive.volumeName) Read/Write…"
        log("mount-rw", "User confirmed R/W opt-in for /dev/\(drive.id) (\(drive.volumeName), recoverV1=\(allowRecoverableV1Journal), remember=\(rememberForAutoMount), settleMs=\(initialSettleDelayMs))")

        let uid = getuid()
        let gid = getgid()

        Task.detached(priority: .userInitiated) {
            if initialSettleDelayMs > 0 {
                try? await Task.sleep(nanoseconds: initialSettleDelayMs * 1_000_000)
            }

            // If OpenMacFUSE already mounted this exact partition R/W, adopt it cleanly
            // instead of launching a second ntfs-3g process and hitting Resource busy.
            if let existing = ActiveOpenMacFUSEMountDetector.detectLiveMounts().first(where: { $0.bsdName == drive.id }) {
                await MainActor.run {
                    self.managedReadWriteMounts[drive.id] = ManagedReadWriteMount(
                        bsdName: drive.id,
                        mountPoint: existing.mountPoint,
                        safetyReport: self.inspectedReportsByBSD[drive.id]
                    )
                    self.log("mount-rw", "Adopted already-live OpenMacFUSE R/W mount for /dev/\(drive.id) at \(existing.mountPoint)")
                    self.statusBanner = "\(drive.volumeName) is already mounted Read/Write at \(existing.mountPoint)."
                    self.errorBanner = nil
                    self.busyDriveID = nil
                    self.drainPendingAutoMountQueue()
                }
                return
            }

            func runMountAttempt() throws -> PhysicalRemountOutcome {
                try coordinator.inspectAndRemountReadWrite(
                    bsdName: drive.id,
                    volumeName: drive.volumeName,
                    uid: uid,
                    gid: gid,
                    allowRecoverableV1Journal: allowRecoverableV1Journal
                )
            }

            do {
                let outcome: PhysicalRemountOutcome
                do {
                    outcome = try runMountAttempt()
                } catch {
                    let rawMessage = "\(error)"
                    if rawMessage.localizedCaseInsensitiveContains("Resource busy") {
                        // Re-check whether an active OpenMacFUSE mount already holds the partition,
                        // otherwise pause briefly for DiskArbitration/Spotlight to release and retry once.
                        if let existing = ActiveOpenMacFUSEMountDetector.detectLiveMounts().first(where: { $0.bsdName == drive.id }) {
                            await MainActor.run {
                                self.managedReadWriteMounts[drive.id] = ManagedReadWriteMount(
                                    bsdName: drive.id,
                                    mountPoint: existing.mountPoint,
                                    safetyReport: self.inspectedReportsByBSD[drive.id]
                                )
                                self.log("mount-rw", "Adopted live OpenMacFUSE mount after EBUSY check for /dev/\(drive.id) at \(existing.mountPoint)")
                                self.statusBanner = "\(drive.volumeName) is mounted Read/Write at \(existing.mountPoint)."
                                self.errorBanner = nil
                                self.busyDriveID = nil
                                self.drainPendingAutoMountQueue()
                            }
                            return
                        }
                        try? await Task.sleep(nanoseconds: 900_000_000)
                        outcome = try runMountAttempt()
                    } else {
                        throw error
                    }
                }

                await MainActor.run {
                    switch outcome {
                    case .mountedReadWrite(let mountPoint, let report):
                        self.managedReadWriteMounts[drive.id] = ManagedReadWriteMount(
                            bsdName: drive.id,
                            mountPoint: mountPoint,
                            safetyReport: report
                        )
                        self.inspectedReportsByBSD[drive.id] = report
                        self.mergeManagedMountsIntoDriveList()
                        self.needsFullDiskAccessPrompt = false
                        self.pendingJournalRecoveryDrive = nil
                        if rememberForAutoMount {
                            self.autoMountStore.remember(
                                drive: drive,
                                allowRecoverableV1Journal: allowRecoverableV1Journal
                            )
                            self.persistAutoMountStore()
                        }
                        self.log("mount-rw", "Mounted /dev/\(drive.id) R/W at \(mountPoint) (recoverV1=\(allowRecoverableV1Journal), remembered=\(rememberForAutoMount))")
                        self.statusBanner = "\(drive.volumeName) is now mounted Read/Write at \(mountPoint). Always use Eject or Disable R/W before unplugging."
                        self.errorBanner = nil
                        if self.openInFinderOnMount {
                            NSWorkspace.shared.open(URL(fileURLWithPath: mountPoint))
                        }
                    case .blockedBySafetyGate(let report):
                        self.inspectedReportsByBSD[drive.id] = report
                        let summary = DriveDiagnosticsPresenter.summarize(report: report)
                        let reasonSummary = report.reasons.map { "\($0.code.rawValue): \($0.summary)" }.joined(separator: " | ")
                        self.needsFullDiskAccessPrompt = report.reasons.contains(where: { $0.code == .fullDiskAccessRequired })
                        self.log("mount-rw", "Safety gate blocked /dev/\(drive.id): \(reasonSummary)")
                        if !allowRecoverableV1Journal && report.isRecoverableV1JournalOnly {
                            self.pendingJournalRecoveryDrive = drive
                            self.errorBanner = nil
                            self.statusBanner = nil
                        } else {
                            self.errorBanner = "Write mode blocked for \(drive.volumeName): \(summary.headline). \(summary.detail)"
                            self.statusBanner = nil
                        }
                    }
                    self.busyDriveID = nil
                    self.drainPendingAutoMountQueue()
                }
            } catch {
                await MainActor.run {
                    self.log("mount-rw", "Failed mounting /dev/\(drive.id) R/W: \(error)")
                    self.errorBanner = Self.friendlyMountErrorMessage(for: error, volumeName: drive.volumeName)
                    self.statusBanner = nil
                    self.busyDriveID = nil
                    self.drainPendingAutoMountQueue()
                }
            }
        }
    }

    private static func friendlyMountErrorMessage(for error: Error, volumeName: String) -> String {
        let raw = "\(error)"
        if raw.localizedCaseInsensitiveContains("Resource busy") {
            return "\(volumeName) is temporarily busy (another app, Finder, or an existing mount is using the drive). Close open files on the drive and click Try Again."
        }
        return raw
    }

    private nonisolated static func isBusyUnmountError(_ error: Error) -> Bool {
        let raw = "\(error)"
        return raw.localizedCaseInsensitiveContains("Resource busy")
            || raw.localizedCaseInsensitiveContains("busy")
            || raw.localizedCaseInsensitiveContains("in use")
            || raw.localizedCaseInsensitiveContains("EBUSY")
    }

    func switchToReadOnly(_ drive: DetectedDrive) {
        guard busyDriveID == nil, !isPerformingBulkAction else { return }
        guard let managed = managedReadWriteMounts[drive.id], let coordinator else { return }

        promptTracker.markPrompted(drive.id)
        plugInPromptController.dismiss(ifMatching: drive.id)
        blockingProcessesAlert = nil
        busyDriveID = drive.id
        errorBanner = nil
        statusBanner = "Flushing and switching \(drive.volumeName) back to Read-Only…"
        log("unmount-ro", "Switching /dev/\(drive.id) at \(managed.mountPoint) back to macOS Read-Only")

        Task.detached(priority: .userInitiated) {
            do {
                try coordinator.switchToReadOnly(bsdName: drive.id, mountPoint: managed.mountPoint)
                await MainActor.run {
                    self.managedReadWriteMounts.removeValue(forKey: drive.id)
                    self.log("unmount-ro", "Switched /dev/\(drive.id) back to Read-Only")
                    self.statusBanner = "\(drive.volumeName) switched safely back to macOS Read-Only."
                    self.busyDriveID = nil
                    self.refresh(updateBanner: false)
                    self.drainPendingAutoMountQueue()
                }
            } catch {
                let blockers: [BlockingVolumeProcess] = Self.isBusyUnmountError(error)
                    ? VolumeProcessInspector.inspectBlockingProcesses(mountPoint: managed.mountPoint)
                    : []
                await MainActor.run {
                    self.log("unmount-ro", "Failed switching /dev/\(drive.id) to Read-Only: \(error) (blockers=\(blockers.count))")
                    if !blockers.isEmpty {
                        self.blockingProcessesAlert = VolumeBlockerAlert(
                            drive: drive,
                            mountPoint: managed.mountPoint,
                            action: .disableReadWrite,
                            processes: blockers
                        )
                        self.errorBanner = nil
                    } else {
                        self.errorBanner = "\(error)"
                    }
                    self.statusBanner = nil
                    self.busyDriveID = nil
                    self.drainPendingAutoMountQueue()
                }
            }
        }
    }

    func safeEject(_ drive: DetectedDrive) {
        guard busyDriveID == nil, !isPerformingBulkAction else { return }
        promptTracker.markPrompted(drive.id)
        plugInPromptController.dismiss(ifMatching: drive.id)
        blockingProcessesAlert = nil
        busyDriveID = drive.id
        errorBanner = nil
        statusBanner = "Safely ejecting \(drive.volumeName)…"
        log("eject", "Safe eject requested for /dev/\(drive.id) (wholeDisk=\(drive.wholeDiskBSDName))")

        let shouldCleanJunk = cleanMacOSJunkOnEject
        let matchingDiskMounts = managedReadWriteMounts.values
            .filter { DiskArbitrationDescriptionParser.wholeDiskName(from: $0.bsdName) == drive.wholeDiskBSDName }
            .sorted { $0.bsdName < $1.bsdName }

        if !matchingDiskMounts.isEmpty, let coordinator {
            let primaryMount = managedReadWriteMounts[drive.id] ?? matchingDiskMounts[0]
            let siblingMounts = matchingDiskMounts.filter { $0.bsdName != primaryMount.bsdName }

            Task.detached(priority: .userInitiated) {
                var totalCleanedItems = 0
                var totalReclaimedBytes: UInt64 = 0
                var activeMountForError = primaryMount.mountPoint

                do {
                    if shouldCleanJunk {
                        for mount in matchingDiskMounts {
                            let cleanRes = MacOSMetadataCleaner.clean(volumeMountPoint: mount.mountPoint)
                            totalCleanedItems += cleanRes.totalItemsRemoved
                            totalReclaimedBytes &+= cleanRes.bytesReclaimed
                        }
                    }

                    // On multi-partition NTFS SSDs, switch any sibling R/W partitions on the same
                    // whole disk to Read-Only first so `diskutil eject /dev/<wholeDisk>` succeeds cleanly.
                    for sibling in siblingMounts {
                        activeMountForError = sibling.mountPoint
                        try coordinator.switchToReadOnly(bsdName: sibling.bsdName, mountPoint: sibling.mountPoint)
                    }

                    activeMountForError = primaryMount.mountPoint
                    try coordinator.safeEjectManagedMount(
                        wholeDiskBSDName: drive.wholeDiskBSDName,
                        mountPoint: primaryMount.mountPoint
                    )

                    let cleanedItemsSnapshot = totalCleanedItems
                    let reclaimedBytesSnapshot = totalReclaimedBytes
                    await MainActor.run {
                        for mount in matchingDiskMounts {
                            self.managedReadWriteMounts.removeValue(forKey: mount.bsdName)
                            self.inspectedReportsByBSD.removeValue(forKey: mount.bsdName)
                        }
                        self.inspectedReportsByBSD.removeValue(forKey: drive.id)
                        if cleanedItemsSnapshot > 0 {
                            let reclaimed = DriveDiagnosticsPresenter.formatByteCount(reclaimedBytesSnapshot)
                            self.log("clean", "Pre-eject cleaned \(cleanedItemsSnapshot) macOS metadata item(s) (\(reclaimed)) on /dev/\(drive.wholeDiskBSDName)")
                            self.statusBanner = "Cleaned \(cleanedItemsSnapshot) macOS junk item\(cleanedItemsSnapshot == 1 ? "" : "s") (\(reclaimed)) and safely ejected \(drive.volumeName)."
                        } else {
                            self.statusBanner = "Safely ejected \(drive.volumeName). You can unplug the drive."
                        }
                        self.log("eject", "Safely ejected managed R/W drive /dev/\(drive.wholeDiskBSDName) (partitions=\(matchingDiskMounts.count))")
                        self.busyDriveID = nil
                        self.refresh(updateBanner: false)
                        self.drainPendingAutoMountQueue()
                    }
                } catch {
                    let failedMountPoint = activeMountForError
                    let blockers: [BlockingVolumeProcess] = Self.isBusyUnmountError(error)
                        ? VolumeProcessInspector.inspectBlockingProcesses(mountPoint: failedMountPoint)
                        : []
                    await MainActor.run {
                        self.log("eject", "Safe eject failed for /dev/\(drive.id): \(error) (blockers=\(blockers.count))")
                        if !blockers.isEmpty {
                            self.blockingProcessesAlert = VolumeBlockerAlert(
                                drive: drive,
                                mountPoint: failedMountPoint,
                                action: .eject,
                                processes: blockers
                            )
                            self.errorBanner = nil
                        } else {
                            self.errorBanner = "\(error)"
                        }
                        self.statusBanner = nil
                        self.busyDriveID = nil
                        self.drainPendingAutoMountQueue()
                    }
                }
            }
            return
        }

        let roMountPoint = drive.mountPoint
        Task {
            do {
                try await monitor.safeEject(drive: drive)
                self.inspectedReportsByBSD.removeValue(forKey: drive.id)
                self.log("eject", "Safely ejected /dev/\(drive.wholeDiskBSDName)")
                self.statusBanner = "Safely ejected \(drive.volumeName). You can unplug the drive."
                self.refresh(updateBanner: false)
            } catch {
                let blockers: [BlockingVolumeProcess]
                if let mountPoint = roMountPoint, Self.isBusyUnmountError(error) {
                    blockers = await Task.detached(priority: .userInitiated) {
                        VolumeProcessInspector.inspectBlockingProcesses(mountPoint: mountPoint)
                    }.value
                } else {
                    blockers = []
                }
                self.log("eject", "Safe eject failed for /dev/\(drive.id): \(error) (blockers=\(blockers.count))")
                if !blockers.isEmpty, let mountPoint = roMountPoint {
                    self.blockingProcessesAlert = VolumeBlockerAlert(
                        drive: drive,
                        mountPoint: mountPoint,
                        action: .eject,
                        processes: blockers
                    )
                    self.errorBanner = nil
                } else {
                    self.errorBanner = "\(error)"
                }
                self.statusBanner = nil
            }
            self.busyDriveID = nil
            self.drainPendingAutoMountQueue()
        }
    }

    // MARK: - Open-File Blocker Resolution

    func dismissBlockingProcessesAlert() {
        blockingProcessesAlert = nil
    }

    func retryBlockedAction() {
        guard let alert = blockingProcessesAlert else { return }
        blockingProcessesAlert = nil
        switch alert.action {
        case .eject:
            safeEject(alert.drive)
        case .disableReadWrite:
            switchToReadOnly(alert.drive)
        }
    }

    /// Returns `true` only for regular GUI user applications (excluding Finder and system daemons)
    /// that can be safely asked to quit cleanly via standard Apple Events (`NSRunningApplication.terminate`).
    func canGracefullyTerminate(pid: Int32) -> Bool {
        guard let app = NSRunningApplication(processIdentifier: pid) else { return false }
        return app.activationPolicy == .regular && app.bundleIdentifier != "com.apple.finder"
    }

    func terminateBlockingApp(pid: Int32) {
        guard let app = NSRunningApplication(processIdentifier: pid),
              app.activationPolicy == .regular,
              app.bundleIdentifier != "com.apple.finder" else {
            return
        }
        let appName = app.localizedName ?? "PID \(pid)"
        app.terminate()
        log("eject", "Sent graceful Quit request to blocking app \(appName) (PID \(pid))")

        guard let alert = blockingProcessesAlert else { return }
        let mountPoint = alert.mountPoint
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 750_000_000)
            guard let self, let currentAlert = self.blockingProcessesAlert,
                  currentAlert.mountPoint == mountPoint else { return }
            let remaining = await Task.detached(priority: .userInitiated) {
                VolumeProcessInspector.inspectBlockingProcesses(mountPoint: mountPoint)
            }.value
            if remaining.isEmpty {
                self.blockingProcessesAlert = nil
                self.statusBanner = "\(appName) closed — \(currentAlert.drive.volumeName) is ready to \(currentAlert.action.actionLabel)."
            } else {
                self.blockingProcessesAlert = VolumeBlockerAlert(
                    drive: currentAlert.drive,
                    mountPoint: currentAlert.mountPoint,
                    action: currentAlert.action,
                    processes: remaining
                )
            }
        }
    }

    // MARK: - On-Demand macOS Metadata Junk Cleaner & Drive Utilities

    func cleanMacOSJunk(for drive: DetectedDrive) {
        guard busyDriveID == nil, !isPerformingBulkAction else { return }
        guard let managed = managedReadWriteMounts[drive.id] else {
            errorBanner = "Enable Read/Write on \(drive.volumeName) first to clean macOS .DS_Store & AppleDouble junk."
            return
        }

        busyDriveID = drive.id
        errorBanner = nil
        statusBanner = "Scanning \(drive.volumeName) for macOS .DS_Store & AppleDouble junk…"
        log("clean", "Starting on-demand macOS metadata clean at \(managed.mountPoint)")

        Task.detached(priority: .userInitiated) {
            let result = MacOSMetadataCleaner.clean(volumeMountPoint: managed.mountPoint)
            await MainActor.run {
                self.log("clean", "\(drive.volumeName): removed \(result.filesRemoved) file(s), \(result.directoriesRemoved) dir(s), reclaimed \(result.bytesReclaimed) B, skipped \(result.skippedCount)")
                self.statusBanner = result.summaryText(volumeName: drive.volumeName)
                self.mergeManagedMountsIntoDriveList()
                self.busyDriveID = nil
                self.drainPendingAutoMountQueue()
            }
        }
    }

    func copyPathToClipboard(_ path: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(path, forType: .string)
        statusBanner = "Copied path to clipboard: \(path)"
    }

    func copyDriveSafetyReportToClipboard(for drive: DetectedDrive) {
        let report = effectiveSafetyReport(for: drive)
        let mountPath = effectiveMountPoint(for: drive) ?? "unmounted"
        let managed = activeReadWriteMount(for: drive) != nil
        var lines: [String] = [
            "# UnboundFS Volume Report — \(drive.volumeName)",
            "- Device: `/dev/\(drive.id)` (whole disk: `/dev/\(drive.wholeDiskBSDName)`)",
            "- Mode: \(managed ? "Read/Write (OpenMacFUSE + ntfs-3g)" : (drive.isMounted ? "Read-Only (macOS)" : "Unmounted"))",
            "- Mount Path: `\(mountPath)`"
        ]
        if let total = drive.totalBytes {
            let availText = drive.availableBytes.map(DriveDiagnosticsPresenter.formatByteCount) ?? "unknown"
            lines.append("- Capacity: \(availText) available / \(DriveDiagnosticsPresenter.formatByteCount(total)) total")
        }
        if let report {
            lines.append("- Safety Verdict: `\(report.verdict.rawValue)`")
            if let meta = report.metadata {
                lines.append("- NTFS Version: `\(meta.ntfsVersion ?? "unknown")` · Cluster: `\(meta.clusterSize) B` · Sector: `\(meta.bytesPerSector) B` · MFT Record: `\(meta.mftRecordSize) B`")
                if let serial = meta.volumeSerialHex {
                    lines.append("- Volume Serial: `\(serial)`")
                }
                if let flags = meta.volumeFlags {
                    lines.append("- $Volume Flags: `\(String(format: "0x%04X", flags))`")
                }
                lines.append("- $LogFile Journal: `\(meta.journalState.rawValue)`")
                lines.append("- Hibernation (`hiberfil.sys`): `\(meta.hibernationState.rawValue)`")
            }
            if !report.reasons.isEmpty {
                lines.append("- Findings:")
                for reason in report.reasons {
                    lines.append("  - `\(reason.code.rawValue)`: \(reason.summary)")
                }
            }
        } else {
            lines.append("- Safety Verdict: `not yet inspected`")
        }

        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lines.joined(separator: "\n") + "\n", forType: .string)
        statusBanner = "Copied safety report for \(drive.volumeName) to clipboard."
    }

    // MARK: - Multi-Drive Bulk Actions

    func disableAllReadWriteMounts() {
        guard busyDriveID == nil, !isPerformingBulkAction else { return }
        guard !managedReadWriteMounts.isEmpty, let coordinator else { return }

        let mounts = managedReadWriteMounts.values.sorted { $0.bsdName < $1.bsdName }
        let drivesSnapshot = drives
        isPerformingBulkAction = true
        blockingProcessesAlert = nil
        errorBanner = nil
        statusBanner = "Switching \(mounts.count) active Read/Write drive\(mounts.count == 1 ? "" : "s") back to Read-Only…"
        log("bulk", "Disable All R/W requested for \(mounts.count) mount(s)")

        Task.detached(priority: .userInitiated) {
            var succeededBSDs: [String] = []
            var firstFailure: (mount: ManagedReadWriteMount, error: Error, blockers: [BlockingVolumeProcess])?

            for mount in mounts {
                do {
                    try coordinator.switchToReadOnly(bsdName: mount.bsdName, mountPoint: mount.mountPoint)
                    succeededBSDs.append(mount.bsdName)
                } catch {
                    let blockers = Self.isBusyUnmountError(error)
                        ? VolumeProcessInspector.inspectBlockingProcesses(mountPoint: mount.mountPoint)
                        : []
                    if firstFailure == nil {
                        firstFailure = (mount, error, blockers)
                    }
                }
            }

            let succeededSnapshot = succeededBSDs
            let failureSnapshot = firstFailure
            await MainActor.run {
                for bsd in succeededSnapshot {
                    self.managedReadWriteMounts.removeValue(forKey: bsd)
                }
                self.isPerformingBulkAction = false
                if let failure = failureSnapshot {
                    self.log("bulk", "Disable All R/W completed \(succeededSnapshot.count)/\(mounts.count); failed on /dev/\(failure.mount.bsdName): \(failure.error)")
                    if !failure.blockers.isEmpty,
                       let drive = drivesSnapshot.first(where: { $0.id == failure.mount.bsdName }) {
                        self.blockingProcessesAlert = VolumeBlockerAlert(
                            drive: drive,
                            mountPoint: failure.mount.mountPoint,
                            action: .disableReadWrite,
                            processes: failure.blockers
                        )
                        self.errorBanner = nil
                    } else {
                        self.errorBanner = "Switched \(succeededSnapshot.count) of \(mounts.count) drive(s) to Read-Only; failed on \(failure.mount.mountPoint): \(failure.error)"
                    }
                    self.statusBanner = nil
                } else {
                    self.log("bulk", "Disabled R/W on all \(succeededSnapshot.count) active mount(s)")
                    self.statusBanner = "Switched all \(succeededSnapshot.count) active drive\(succeededSnapshot.count == 1 ? "" : "s") back to Read-Only."
                }
                self.refresh(updateBanner: false)
                self.drainPendingAutoMountQueue()
            }
        }
    }

    func ejectAllDrives() {
        guard busyDriveID == nil, !isPerformingBulkAction else { return }
        guard !drives.isEmpty else { return }

        let drivesSnapshot = drives
        let managedSnapshot = managedReadWriteMounts
        let shouldCleanJunk = cleanMacOSJunkOnEject
        isPerformingBulkAction = true
        blockingProcessesAlert = nil
        errorBanner = nil
        statusBanner = "Safely ejecting all \(drivesSnapshot.count) external NTFS volume(s)…"
        log("bulk", "Eject All requested across \(drivesSnapshot.count) volume(s)")

        // Group partitions by physical whole-disk identifier so multi-partition SSDs are ejected once cleanly.
        var orderedWholeDisks: [String] = []
        var drivesByDisk: [String: [DetectedDrive]] = [:]
        for drive in drivesSnapshot {
            if drivesByDisk[drive.wholeDiskBSDName] == nil {
                orderedWholeDisks.append(drive.wholeDiskBSDName)
                drivesByDisk[drive.wholeDiskBSDName] = [drive]
            } else {
                drivesByDisk[drive.wholeDiskBSDName]?.append(drive)
            }
        }

        Task {
            var ejectedDiskCount = 0
            var failureMessage: String?
            var blockerAlert: VolumeBlockerAlert?

            for wholeDisk in orderedWholeDisks {
                guard let diskDrives = drivesByDisk[wholeDisk], let leadDrive = diskDrives.first else { continue }
                let diskManagedMounts = managedSnapshot.values
                    .filter { DiskArbitrationDescriptionParser.wholeDiskName(from: $0.bsdName) == wholeDisk }
                    .sorted { $0.bsdName < $1.bsdName }

                if !diskManagedMounts.isEmpty, let coordinator {
                    let result: (success: Bool, error: Error?, failedMount: String, blockers: [BlockingVolumeProcess]) =
                        await Task.detached(priority: .userInitiated) {
                            var activeMount = diskManagedMounts[0].mountPoint
                            do {
                                if shouldCleanJunk {
                                    for mount in diskManagedMounts {
                                        _ = MacOSMetadataCleaner.clean(volumeMountPoint: mount.mountPoint)
                                    }
                                }
                                for sibling in diskManagedMounts.dropFirst() {
                                    activeMount = sibling.mountPoint
                                    try coordinator.switchToReadOnly(bsdName: sibling.bsdName, mountPoint: sibling.mountPoint)
                                }
                                activeMount = diskManagedMounts[0].mountPoint
                                try coordinator.safeEjectManagedMount(
                                    wholeDiskBSDName: wholeDisk,
                                    mountPoint: diskManagedMounts[0].mountPoint
                                )
                                return (true, nil, activeMount, [])
                            } catch {
                                let blockers = Self.isBusyUnmountError(error)
                                    ? VolumeProcessInspector.inspectBlockingProcesses(mountPoint: activeMount)
                                    : []
                                return (false, error, activeMount, blockers)
                            }
                        }.value

                    if result.success {
                        for mount in diskManagedMounts {
                            self.managedReadWriteMounts.removeValue(forKey: mount.bsdName)
                            self.inspectedReportsByBSD.removeValue(forKey: mount.bsdName)
                        }
                        ejectedDiskCount += 1
                    } else if failureMessage == nil && blockerAlert == nil {
                        if !result.blockers.isEmpty {
                            blockerAlert = VolumeBlockerAlert(
                                drive: leadDrive,
                                mountPoint: result.failedMount,
                                action: .eject,
                                processes: result.blockers
                            )
                        } else if let err = result.error {
                            failureMessage = "Could not eject \(leadDrive.volumeName): \(err)"
                        }
                    }
                } else {
                    do {
                        try await monitor.safeEject(drive: leadDrive)
                        for d in diskDrives {
                            self.inspectedReportsByBSD.removeValue(forKey: d.id)
                        }
                        ejectedDiskCount += 1
                    } catch {
                        if failureMessage == nil && blockerAlert == nil {
                            if let mp = leadDrive.mountPoint, Self.isBusyUnmountError(error) {
                                let blockers = await Task.detached(priority: .userInitiated) {
                                    VolumeProcessInspector.inspectBlockingProcesses(mountPoint: mp)
                                }.value
                                if !blockers.isEmpty {
                                    blockerAlert = VolumeBlockerAlert(
                                        drive: leadDrive,
                                        mountPoint: mp,
                                        action: .eject,
                                        processes: blockers
                                    )
                                } else {
                                    failureMessage = "Could not eject \(leadDrive.volumeName): \(error)"
                                }
                            } else {
                                failureMessage = "Could not eject \(leadDrive.volumeName): \(error)"
                            }
                        }
                    }
                }
            }

            self.isPerformingBulkAction = false
            if let blockerAlert {
                self.blockingProcessesAlert = blockerAlert
                self.errorBanner = nil
                self.statusBanner = nil
            } else if let failureMessage {
                self.errorBanner = failureMessage
                self.statusBanner = nil
            } else {
                self.log("bulk", "Safely ejected all \(ejectedDiskCount) physical disk(s)")
                self.statusBanner = "Safely ejected all \(ejectedDiskCount) external NTFS disk\(ejectedDiskCount == 1 ? "" : "s"). You can unplug them."
            }
            self.refresh(updateBanner: false)
            self.drainPendingAutoMountQueue()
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
        log("image-inspect", "Inspected \(url.lastPathComponent): verdict=\(report.verdict.rawValue)")
        statusBanner = "Inspected \(url.lastPathComponent) strictly read-only."
    }

    func clearInspectedImage() {
        inspectedImageReport = nil
    }

    // MARK: - In-App Updates

    func setUpdateChannel(_ channel: UpdateChannel) {
        updateChannel = channel
        UserDefaults.standard.set(channel.rawValue, forKey: DefaultsKeys.updateChannel)
        log("updater", "Switched update channel to \(channel.rawValue)")
        checkForUpdates(manual: true)
    }

    func setCheckUpdatesOnLaunch(_ enabled: Bool) {
        checkUpdatesOnLaunch = enabled
        UserDefaults.standard.set(enabled, forKey: DefaultsKeys.checkUpdatesOnLaunch)
    }

    func checkForUpdates(manual: Bool) {
        let channel = updateChannel
        updateState = .checking
        log("updater", "Checking GitHub Releases (channel=\(channel.rawValue), current=\(InAppUpdater.currentAppVersionString))")

        Task {
            do {
                if let available = try await updater.checkForUpdate(channel: channel) {
                    self.updateState = .updateAvailable(available)
                    self.log("updater", "Update available: \(available.tagName) (\(available.dmgFileName))")
                } else {
                    self.updateState = .upToDate(checkedAt: Date())
                    self.log("updater", "Already up to date on channel \(channel.rawValue)")
                }
            } catch {
                self.log("updater", "Update check failed: \(error)")
                if manual {
                    self.updateState = .failed("Could not check for updates: \(error)")
                } else {
                    self.updateState = .idle
                }
            }
        }
    }

    func installAvailableUpdate(_ update: AvailableUpdate) {
        guard managedReadWriteMounts.isEmpty else {
            errorBanner = "Switch active Read/Write drives to Read-Only or Safe Eject them before installing an update."
            return
        }

        updateState = .downloading(
            version: update.tagName,
            progress: UpdateProgress(fraction: 0.0, message: "Starting download…")
        )
        log("updater", "Starting download & SHA-256 verification for \(update.tagName)")

        Task.detached(priority: .userInitiated) {
            do {
                let outcome = try await self.updater.downloadVerifyAndInstall(update: update) { progress in
                    Task { @MainActor in
                        let previousMessage: String? = {
                            if case .downloading(_, let prev) = self.updateState {
                                return prev.message
                            }
                            return nil
                        }()
                        self.updateState = .downloading(version: update.tagName, progress: progress)
                        if !progress.message.hasPrefix("Downloading "), previousMessage != progress.message {
                            self.log("updater", "\(progress.percentInt)% — \(progress.message)")
                        }
                    }
                }

                await MainActor.run {
                    switch outcome {
                    case .relaunchingNow:
                        self.updateState = .installing(version: update.tagName)
                        self.log("updater", "Swapping bundle and terminating for relaunch into \(update.tagName)")
                        self.monitor.stopMonitoring()
                        NSApplication.shared.terminate(nil)
                    case .openedVerifiedDMG(let dmgPath):
                        self.updateState = .readyInFinder(
                            dmgPath: dmgPath,
                            message: "Verified SHA-256 and opened \(update.dmgFileName) in Finder. Drag UnboundFS.app into Applications to finish updating."
                        )
                        self.log("updater", "Verified DMG opened in Finder at \(dmgPath)")
                    }
                }
            } catch {
                await MainActor.run {
                    self.log("updater", "Update install failed: \(error)")
                    self.updateState = .failed("Update failed: \(error)")
                }
            }
        }
    }

    // MARK: - Launch at Login & Diagnostics

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            launchAtLoginEnabled = (SMAppService.mainApp.status == .enabled)
            log("settings", "Launch at login set to \(launchAtLoginEnabled)")
        } catch {
            launchAtLoginEnabled = (SMAppService.mainApp.status == .enabled)
            log("settings", "Launch at login toggle failed: \(error)")
            errorBanner = "Could not update Launch at Login (move UnboundFS.app to /Applications first): \(error.localizedDescription)"
        }
    }

    private func buildSanitizedDiagnosticsReport() -> String {
        let activeMap = managedReadWriteMounts.mapValues(\.mountPoint)
        let openMacFUSELogTail = Self.readLogTail(at: "/tmp/unboundfs-openmacfuse.log", maxLines: 60)
        let osVersion = ProcessInfo.processInfo.operatingSystemVersionString
        let passwordlessLabel: String = {
            switch passwordlessStatus {
            case .installedAndCurrent: return "installed_and_current"
            case .outdated: return "outdated"
            case .notInstalled: return "not_installed"
            }
        }()
        let signingLabel: String = {
            switch persistentSigningStatus {
            case .active(let sha1): return "active (\(sha1.prefix(12))…)"
            case .identityExistsNeedsResign: return "identity_exists_needs_resign"
            case .adHoc: return "ad_hoc"
            }
        }()

        return DiagnosticsReportBuilder.buildReport(
            appVersion: InAppUpdater.currentAppVersionString,
            osVersion: osVersion,
            architecture: InAppUpdater.currentArchitecture,
            updateChannel: updateChannel,
            drives: drives,
            activeReadWriteMounts: activeMap,
            entries: logger.snapshot(),
            openMacFUSELogTail: openMacFUSELogTail,
            fullDiskAccessGranted: hasFullDiskAccess,
            passwordlessModeSummary: passwordlessLabel,
            persistentSigningSummary: signingLabel,
            appearanceMode: appearanceMode.rawValue
        )
    }

    func copyDiagnosticsReportToClipboard() {
        let report = buildSanitizedDiagnosticsReport()
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(report, forType: .string)
        statusBanner = "Copied diagnostics report to clipboard."
        log("diagnostics", "Copied sanitized diagnostics report to clipboard")
    }

    func saveDiagnosticsReportToFile() {
        let report = buildSanitizedDiagnosticsReport()
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        let stamp = formatter.string(from: Date())

        let panel = NSSavePanel()
        panel.title = "Save UnboundFS Diagnostics Report"
        panel.message = "Choose where to save the sanitized Markdown diagnostics bundle (contains no passwords or secrets)."
        panel.nameFieldStringValue = "UnboundFS-Diagnostics-\(stamp).md"
        panel.canCreateDirectories = true

        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }

        do {
            try report.write(to: url, atomically: true, encoding: .utf8)
            statusBanner = "Saved diagnostics report to \(url.lastPathComponent)."
            log("diagnostics", "Exported sanitized diagnostics report to \(url.path)")
        } catch {
            errorBanner = "Could not save diagnostics report: \(error.localizedDescription)"
            log("diagnostics", "Failed exporting diagnostics report: \(error)")
        }
    }

    func clearDiagnosticsLog() {
        logger.clear()
        diagnosticEventCount = 0
        recentDiagnosticEntries = []
        statusBanner = "Cleared in-memory diagnostics log."
    }

    // MARK: - Graceful Quit Safety Guard

    func requestQuit() {
        if managedReadWriteMounts.isEmpty {
            terminateNow()
        } else {
            pendingQuitConfirmation = true
        }
    }

    func switchAllToReadOnlyAndQuit() {
        pendingQuitConfirmation = false
        guard let coordinator else {
            terminateNow()
            return
        }
        let mountsToClose = Array(managedReadWriteMounts.values)
        statusBanner = "Switching \(mountsToClose.count) active Read/Write mount(s) back to Read-Only before quitting…"

        Task.detached(priority: .userInitiated) {
            var lastError: Error?
            for mount in mountsToClose {
                do {
                    try coordinator.switchToReadOnly(bsdName: mount.bsdName, mountPoint: mount.mountPoint)
                } catch {
                    lastError = error
                }
            }
            let finalError = lastError
            await MainActor.run {
                if let finalError {
                    self.errorBanner = "Could not switch all drives back to Read-Only before quitting: \(finalError)"
                    self.statusBanner = nil
                } else {
                    self.managedReadWriteMounts.removeAll()
                    self.terminateNow()
                }
            }
        }
    }

    func forceQuitKeepingMounts() {
        pendingQuitConfirmation = false
        terminateNow()
    }

    private func terminateNow() {
        plugInPromptController.dismiss()
        let nc = NSWorkspace.shared.notificationCenter
        if let sleepObserver { nc.removeObserver(sleepObserver) }
        if let wakeObserver { nc.removeObserver(wakeObserver) }
        monitor.stopMonitoring()
        NSApplication.shared.terminate(nil)
    }

    // MARK: - Sleep / Wake & Active OpenMacFUSE Mount Recovery

    private func installSleepWakeObservers() {
        let nc = NSWorkspace.shared.notificationCenter

        sleepObserver = nc.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.log("power", "macOS entering sleep (activeManagedRW=\(self.managedReadWriteMounts.count))")
            }
        }

        wakeObserver = nc.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.log("power", "macOS woke from sleep — refreshing external drives and active R/W mounts")
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                self.refreshFullDiskAccessStatus()
                let updated = self.monitor.refreshNow()
                self.reconcileDrives(updated)
                self.syncLiveOpenMacFUSEMounts(reason: "wake")
            }
        }
    }

    private func syncLiveOpenMacFUSEMounts(reason: String) {
        let coordinator = self.coordinator
        Task.detached(priority: .utility) {
            let liveMounts = ActiveOpenMacFUSEMountDetector.detectLiveMounts()
            let staleMounts = ActiveOpenMacFUSEMountDetector.detectStaleMounts()
            if let coordinator {
                for stale in staleMounts {
                    coordinator.cleanupStaleMountIfPasswordless(
                        bsdName: stale.bsdName,
                        mountPoint: stale.mountPoint
                    )
                }
                coordinator.cleanupOrphanedMountsIfPasswordless()
            }
            await MainActor.run {
                var mergedMounts = self.managedReadWriteMounts
                let liveBSDs = Set(liveMounts.map(\.bsdName))

                // Remove any tracked mount that is no longer active or whose /dev/<bsd> disappeared.
                mergedMounts = mergedMounts.filter { liveBSDs.contains($0.key) }

                var recoveredCount = 0
                for active in liveMounts {
                    if mergedMounts[active.bsdName] == nil {
                        recoveredCount += 1
                    }
                    let existingReport = mergedMounts[active.bsdName]?.safetyReport
                        ?? self.inspectedReportsByBSD[active.bsdName]
                    mergedMounts[active.bsdName] = ManagedReadWriteMount(
                        bsdName: active.bsdName,
                        mountPoint: active.mountPoint,
                        safetyReport: existingReport
                    )
                    self.promptTracker.markPrompted(active.bsdName)
                }

                self.managedReadWriteMounts = mergedMounts
                if !staleMounts.isEmpty {
                    self.log("mount-rw", "Cleaned \(staleMounts.count) stale disconnected FUSE mount stub(s) on \(reason)")
                }
                if recoveredCount > 0 {
                    self.log("mount-rw", "Recovered \(recoveredCount) active OpenMacFUSE R/W mount(s) on \(reason)")
                }
                self.mergeManagedMountsIntoDriveList()
            }
        }
    }

    // MARK: - Helpers

    private func reconcileDrives(_ incoming: [DetectedDrive]) {
        drives = incoming
        if !managedReadWriteMounts.isEmpty {
            let fm = FileManager.default
            var staleRemoved: [ManagedReadWriteMount] = []
            managedReadWriteMounts = managedReadWriteMounts.filter { bsdName, managed in
                let deviceStillPresent = fm.fileExists(atPath: "/dev/\(bsdName)")
                let mountStillPresent = fm.fileExists(atPath: managed.mountPoint)
                if !deviceStillPresent {
                    staleRemoved.append(managed)
                    return false
                }
                return mountStillPresent
            }
            if !staleRemoved.isEmpty, let coordinator {
                for stale in staleRemoved {
                    log("mount-rw", "Drive /dev/\(stale.bsdName) was unplugged without eject — removing ghost card and cleaning \(stale.mountPoint)")
                    Task.detached(priority: .utility) {
                        coordinator.cleanupStaleMountIfPasswordless(
                            bsdName: stale.bsdName,
                            mountPoint: stale.mountPoint
                        )
                    }
                }
            }
            syncLiveOpenMacFUSEMounts(reason: "disk-change")
        }
        mergeManagedMountsIntoDriveList()

        let activeDriveIDs = Set(drives.map(\.id))
        if !inspectedReportsByBSD.isEmpty {
            inspectedReportsByBSD = inspectedReportsByBSD.filter { activeDriveIDs.contains($0.key) }
        }
        if !pendingAutoMountQueue.isEmpty {
            pendingAutoMountQueue = pendingAutoMountQueue.filter { activeDriveIDs.contains($0.id) }
        }
        if let blocker = blockingProcessesAlert, !activeDriveIDs.contains(blocker.drive.id) {
            blockingProcessesAlert = nil
        }

        if let activePromptID = plugInPromptController.activeDriveID,
           !activeDriveIDs.contains(activePromptID) {
            plugInPromptController.dismiss(ifMatching: activePromptID)
        }

        let readyForPromptDrives = drives.filter { drive in
            let isPlaceholder = drive.volumeName.hasPrefix("NTFS Volume (") && !drive.isMounted && drive.volumeUUID == nil
            return !isPlaceholder
        }

        let newlyConnectedList = promptTracker.processNewDrives(
            drives: readyForPromptDrives,
            activeManagedBSDs: Set(managedReadWriteMounts.keys)
        )

        if Date() < startupGraceDeadline {
            for drive in readyForPromptDrives {
                promptTracker.markPrompted(drive.id)
            }
            return
        }

        guard !newlyConnectedList.isEmpty, isPrivilegedHelperAvailable else { return }

        let liveMounts = ActiveOpenMacFUSEMountDetector.detectLiveMounts()
        for drive in newlyConnectedList {
            if let existing = liveMounts.first(where: { $0.bsdName == drive.id }) {
                managedReadWriteMounts[drive.id] = ManagedReadWriteMount(
                    bsdName: drive.id,
                    mountPoint: existing.mountPoint,
                    safetyReport: inspectedReportsByBSD[drive.id]
                )
                promptTracker.markPrompted(drive.id)
                mergeManagedMountsIntoDriveList()
                log("auto-mount", "Adopted already-active OpenMacFUSE mount for /dev/\(drive.id) at \(existing.mountPoint) instead of prompting")
                continue
            }

            if !pendingAutoMountQueue.contains(where: { $0.id == drive.id }) {
                pendingAutoMountQueue.append(drive)
            }
        }

        drainPendingAutoMountQueue()
    }

    private func drainPendingAutoMountQueue() {
        guard busyDriveID == nil,
              !isPerformingBulkAction,
              isPrivilegedHelperAvailable,
              !pendingAutoMountQueue.isEmpty else {
            return
        }

        while !pendingAutoMountQueue.isEmpty {
            let candidate = pendingAutoMountQueue.removeFirst()
            guard let drive = drives.first(where: { $0.id == candidate.id }) else {
                continue
            }
            guard managedReadWriteMounts[drive.id] == nil else {
                continue
            }

            if let rememberedRule = autoMountStore.rule(for: drive),
               passwordlessStatus == .installedAndCurrent {
                // Remembered drives auto-enable R/W seamlessly (including Windows Quick-Removal v1.1
                // recovery if encountered, while BitLocker, dirty $Volume, active hiberfil.sys,
                // and $LogFile v2.0 remain strictly hard-blocked).
                let autoRecoverV1 = true
                log("auto-mount", "Remembered NTFS drive connected (/dev/\(drive.id), \(drive.volumeName)) — auto-enabling Read/Write (prevV1=\(rememberedRule.allowRecoverableV1Journal), recoverV1=\(autoRecoverV1))")
                plugInPromptController.show(drive: drive, viewModel: self, isAutoMounting: true)
                performRemountReadWrite(
                    drive,
                    allowRecoverableV1Journal: autoRecoverV1,
                    rememberForAutoMount: true,
                    initialSettleDelayMs: 450
                )
                return
            } else if promptOnDriveConnect {
                log("ui", "New external NTFS drive connected (/dev/\(drive.id), \(drive.volumeName)) — showing plug-in R/W prompt")
                plugInPromptController.show(drive: drive, viewModel: self, isAutoMounting: false)
                return
            }
        }
    }

    private func mergeManagedMountsIntoDriveList() {
        var byID: [String: DetectedDrive] = Dictionary(uniqueKeysWithValues: drives.map { ($0.id, $0) })

        // Ensure every active OpenMacFUSE R/W mount remains visible in the UI with live
        // free-space metrics even when Apple's built-in NTFS driver unmounted it.
        for (bsdName, managed) in managedReadWriteMounts {
            let mountURL = URL(fileURLWithPath: managed.mountPoint)
            let vals = try? mountURL.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityKey])
            let liveTotalBytes = vals?.volumeTotalCapacity.map { UInt64(max(0, $0)) }
            let liveAvailBytes = vals?.volumeAvailableCapacity.map { UInt64(max(0, $0)) }

            if let existing = byID[bsdName] {
                byID[bsdName] = DetectedDrive(
                    id: existing.id,
                    wholeDiskBSDName: existing.wholeDiskBSDName,
                    volumeName: existing.volumeName,
                    filesystemKindName: existing.filesystemKindName,
                    mountPoint: managed.mountPoint,
                    isInternal: existing.isInternal,
                    isRemovable: existing.isRemovable,
                    isMediaWritable: existing.isMediaWritable,
                    totalBytes: liveTotalBytes ?? existing.totalBytes,
                    availableBytes: liveAvailBytes ?? existing.availableBytes,
                    volumeUUID: existing.volumeUUID,
                    safetyReport: managed.safetyReport ?? existing.safetyReport,
                    inspectionNote: existing.inspectionNote
                )
            } else {
                byID[bsdName] = DetectedDrive(
                    id: bsdName,
                    wholeDiskBSDName: DiskArbitrationDescriptionParser.wholeDiskName(from: bsdName),
                    volumeName: mountURL.lastPathComponent,
                    filesystemKindName: "ntfs",
                    mountPoint: managed.mountPoint,
                    isInternal: false,
                    isRemovable: true,
                    isMediaWritable: true,
                    totalBytes: liveTotalBytes,
                    availableBytes: liveAvailBytes,
                    safetyReport: managed.safetyReport
                )
            }
        }

        drives = byID.values.sorted { $0.id.localizedStandardCompare($1.id) == .orderedAscending }
    }

    private func log(_ category: String, _ message: String) {
        logger.record(category: category, message: message)
        let snapshot = logger.snapshot()
        diagnosticEventCount = snapshot.count
        recentDiagnosticEntries = Array(snapshot.suffix(120).reversed())
    }

    private static func readLogTail(at path: String, maxLines: Int) -> String? {
        guard FileManager.default.isReadableFile(atPath: path),
              let content = try? String(contentsOfFile: path, encoding: .utf8) else {
            return nil
        }
        let lines = content.components(separatedBy: .newlines)
        return lines.suffix(maxLines).joined(separator: "\n")
    }
}
#endif
