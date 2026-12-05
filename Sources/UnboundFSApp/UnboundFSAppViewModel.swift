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
struct ManagedReadWriteMount: Equatable {
    let bsdName: String
    let mountPoint: String
    let safetyReport: VolumeSafetyReport?
}

@MainActor
final class UnboundFSAppViewModel: ObservableObject {
    private enum DefaultsKeys {
        static let updateChannel = "UnboundFS.UpdateChannel"
        static let checkUpdatesOnLaunch = "UnboundFS.CheckUpdatesOnLaunch"
        static let openInFinderOnMount = "UnboundFS.OpenInFinderOnMountV2"
        static let promptOnDriveConnect = "UnboundFS.PromptOnDriveConnect"
        static let showActiveDrivesOnDesktop = "UnboundFS.ShowActiveDrivesOnDesktop"
        static let appearanceMode = "UnboundFS.AppearanceMode"
        static let appIconChoice = "UnboundFS.AppIconChoice"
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
    @Published private(set) var updateState: UpdateState = .idle
    @Published private(set) var updateChannel: UpdateChannel
    @Published private(set) var checkUpdatesOnLaunch: Bool
    @Published private(set) var openInFinderOnMount: Bool
    @Published private(set) var promptOnDriveConnect: Bool
    @Published private(set) var showActiveDrivesOnDesktop: Bool
    @Published private(set) var appearanceMode: AppAppearanceMode
    @Published private(set) var appIconChoice: AppIconChoice
    @Published private(set) var resolvedAppIconVariant: AppIconManager.ResolvedVariant = .dark
    @Published private(set) var isUpdatingAppIcon: Bool = false
    @Published private(set) var autoMountStore: AutoMountDriveStore = AutoMountDriveStore()
    @Published private(set) var passwordlessStatus: PasswordlessHelperStatus = .notInstalled
    @Published private(set) var isUpdatingPasswordlessHelper: Bool = false
    @Published private(set) var persistentSigningStatus: PersistentSigningStatus = .adHoc
    @Published private(set) var isUpdatingPersistentSigning: Bool = false
    @Published private(set) var launchAtLoginEnabled: Bool = false
    @Published private(set) var diagnosticEventCount: Int = 0
    @Published var pendingReadWriteConfirmationDrive: DetectedDrive?
    @Published var pendingJournalRecoveryDrive: DetectedDrive?
    @Published var pendingQuitConfirmation: Bool = false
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
    private var appIconSyncGeneration: Int = 0
    private var promptTracker = NewDrivePromptTracker()
    private let startupGraceDeadline = Date().addingTimeInterval(2.0)
    private var sleepObserver: NSObjectProtocol?
    private var wakeObserver: NSObjectProtocol?
    private var systemThemeObserver: NSObjectProtocol?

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

        if let savedAppearance = defaults.string(forKey: DefaultsKeys.appearanceMode),
           let parsedAppearance = AppAppearanceMode(rawValue: savedAppearance) {
            self.appearanceMode = parsedAppearance
        } else {
            self.appearanceMode = .dark
        }

        if let savedIconChoice = defaults.string(forKey: DefaultsKeys.appIconChoice),
           let parsedIconChoice = AppIconChoice(rawValue: savedIconChoice) {
            self.appIconChoice = parsedIconChoice
        } else {
            self.appIconChoice = .matchTheme
        }

        if let savedAutoMountData = defaults.data(forKey: DefaultsKeys.rememberedAutoMountDrives) {
            self.autoMountStore = AutoMountDriveStore.decode(from: savedAutoMountData)
        }

        self.dismissedPasswordlessBanner = defaults.bool(forKey: DefaultsKeys.dismissedPasswordlessBanner)
        self.dismissedPersistentSigningBanner = defaults.bool(forKey: DefaultsKeys.dismissedPersistentSigningBanner)

        self.launchAtLoginEnabled = (SMAppService.mainApp.status == .enabled)
        self.hasFullDiskAccess = Self.checkFullDiskAccessGranted()

        log("app", "UnboundFS v\(InAppUpdater.currentAppVersionString) launched (\(InAppUpdater.currentArchitecture), channel=\(self.updateChannel.rawValue), theme=\(self.appearanceMode.rawValue), icon=\(self.appIconChoice.rawValue), fda=\(self.hasFullDiskAccess), rememberedDrives=\(self.autoMountStore.count))")
        let initialLiveMounts = ActiveOpenMacFUSEMountDetector.detectLiveMounts()
        for active in initialLiveMounts {
            self.managedReadWriteMounts[active.bsdName] = ManagedReadWriteMount(
                bsdName: active.bsdName,
                mountPoint: active.mountPoint,
                safetyReport: nil
            )
            self.promptTracker.markPrompted(active.bsdName)
        }
        self.resolvedAppIconVariant = AppIconManager.resolveVariant(
            iconChoice: self.appIconChoice,
            appearanceMode: self.appearanceMode
        )
        syncDesktopShortcuts()
        installSleepWakeObservers()
        installSystemThemeObserver()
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

    func refresh() {
        errorBanner = nil
        refreshFullDiskAccessStatus()
        let updated = monitor.refreshNow()
        reconcileDrives(updated)
        syncLiveOpenMacFUSEMounts(reason: "refresh")
        log("drives", "Manual refresh detected \(drives.count) external NTFS volume(s)")
        statusBanner = drives.isEmpty
            ? "Scanned external disks — no external NTFS volumes connected."
            : "Found \(drives.count) external NTFS volume\(drives.count == 1 ? "" : "s")."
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

    func setAppearanceMode(_ mode: AppAppearanceMode) {
        guard appearanceMode != mode else { return }
        appearanceMode = mode
        UserDefaults.standard.set(mode.rawValue, forKey: DefaultsKeys.appearanceMode)
        applyAppearanceAndIcon()
        log("appearance", "UI appearance set to \(mode.rawValue) (resolvedIcon=\(resolvedAppIconVariant.rawValue))")
    }

    func setAppIconChoice(_ choice: AppIconChoice) {
        guard appIconChoice != choice else { return }
        appIconChoice = choice
        UserDefaults.standard.set(choice.rawValue, forKey: DefaultsKeys.appIconChoice)
        applyAppearanceAndIcon()
        log("appearance", "App icon choice set to \(choice.rawValue) (resolvedIcon=\(resolvedAppIconVariant.rawValue))")
    }

    func applyAppearanceAndIcon() {
        if let app = NSApp {
            app.appearance = appearanceMode.nsAppearance
        }
        plugInPromptController.updateAppearance(appearanceMode.nsAppearance)
        resolvedAppIconVariant = appIconManager.applyRunningAppIcon(
            iconChoice: appIconChoice,
            appearanceMode: appearanceMode
        )
        syncBundledAppIconIfNeeded()
    }

    private func syncBundledAppIconIfNeeded() {
        guard persistentSigningStatus.isActive else { return }
        let targetIconName = resolvedAppIconVariant.bundleIconFileName
        let bundlePath = Bundle.main.bundlePath
        if PersistentCodeSigner.currentBundleIconFile(forAppAt: bundlePath) == targetIconName {
            return
        }

        appIconSyncGeneration += 1
        let generation = appIconSyncGeneration
        isUpdatingAppIcon = true
        let signer = codeSigner

        Task.detached(priority: .userInitiated) {
            do {
                let updated = try signer.applyBundledIconToCurrentApp(iconName: targetIconName)
                await MainActor.run {
                    if self.appIconSyncGeneration == generation {
                        self.isUpdatingAppIcon = false
                    }
                    if updated {
                        NSWorkspace.shared.noteFileSystemChanged(bundlePath)
                        self.log("appearance", "Updated .app bundle icon cleanly to \(targetIconName).icns (Persistent App Identity intact)")
                    }
                }
            } catch {
                await MainActor.run {
                    if self.appIconSyncGeneration == generation {
                        self.isUpdatingAppIcon = false
                    }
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
                if status.isActive {
                    self.syncBundledAppIconIfNeeded()
                }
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

    func inspectPhysicalDrive(_ drive: DetectedDrive) {
        guard busyDriveID == nil else { return }
        guard let coordinator else {
            errorBanner = "Bundled mount helpers are unavailable when running outside UnboundFS.app."
            return
        }

        busyDriveID = drive.id
        errorBanner = nil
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
                }
            } catch {
                await MainActor.run {
                    self.log("inspect", "/dev/\(drive.id) error: \(error)")
                    self.errorBanner = "\(error)"
                    self.statusBanner = nil
                    self.busyDriveID = nil
                }
            }
        }
    }

    func requestEnableReadWrite(_ drive: DetectedDrive) {
        guard busyDriveID == nil else { return }
        pendingJournalRecoveryDrive = nil
        pendingReadWriteConfirmationDrive = drive
    }

    func requestRecoverAndEnableReadWrite(_ drive: DetectedDrive) {
        guard busyDriveID == nil else { return }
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
        guard busyDriveID == nil else { return }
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
                }
            } catch {
                await MainActor.run {
                    self.log("mount-rw", "Failed mounting /dev/\(drive.id) R/W: \(error)")
                    self.errorBanner = Self.friendlyMountErrorMessage(for: error, volumeName: drive.volumeName)
                    self.statusBanner = nil
                    self.busyDriveID = nil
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

    func switchToReadOnly(_ drive: DetectedDrive) {
        guard busyDriveID == nil else { return }
        guard let managed = managedReadWriteMounts[drive.id], let coordinator else { return }

        promptTracker.markPrompted(drive.id)
        plugInPromptController.dismiss(ifMatching: drive.id)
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
                    self.refresh()
                }
            } catch {
                await MainActor.run {
                    self.log("unmount-ro", "Failed switching /dev/\(drive.id) to Read-Only: \(error)")
                    self.errorBanner = "\(error)"
                    self.statusBanner = nil
                    self.busyDriveID = nil
                }
            }
        }
    }

    func safeEject(_ drive: DetectedDrive) {
        guard busyDriveID == nil else { return }
        promptTracker.markPrompted(drive.id)
        plugInPromptController.dismiss(ifMatching: drive.id)
        busyDriveID = drive.id
        errorBanner = nil
        statusBanner = "Safely ejecting \(drive.volumeName)…"
        log("eject", "Safe eject requested for /dev/\(drive.id) (wholeDisk=\(drive.wholeDiskBSDName))")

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
                        self.log("eject", "Safely ejected managed R/W drive /dev/\(drive.wholeDiskBSDName)")
                        self.statusBanner = "Safely ejected \(drive.volumeName). You can unplug the drive."
                        self.busyDriveID = nil
                        self.refresh()
                    }
                } catch {
                    await MainActor.run {
                        self.log("eject", "Safe eject failed for /dev/\(drive.id): \(error)")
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
                self.log("eject", "Safely ejected /dev/\(drive.wholeDiskBSDName)")
                self.statusBanner = "Safely ejected \(drive.volumeName). You can unplug the drive."
            } catch {
                self.log("eject", "Safe eject failed for /dev/\(drive.id): \(error)")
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

    func copyDiagnosticsReportToClipboard() {
        let activeMap = managedReadWriteMounts.mapValues(\.mountPoint)
        let openMacFUSELogTail = Self.readLogTail(at: "/tmp/unboundfs-openmacfuse.log", maxLines: 60)
        let osVersion = ProcessInfo.processInfo.operatingSystemVersionString
        let report = DiagnosticsReportBuilder.buildReport(
            appVersion: InAppUpdater.currentAppVersionString,
            osVersion: osVersion,
            architecture: InAppUpdater.currentArchitecture,
            updateChannel: updateChannel,
            drives: drives,
            activeReadWriteMounts: activeMap,
            entries: logger.snapshot(),
            openMacFUSELogTail: openMacFUSELogTail
        )

        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(report, forType: .string)
        statusBanner = "Copied diagnostics report to clipboard."
        log("diagnostics", "Copied sanitized diagnostics report to clipboard")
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
            await MainActor.run {
                if let lastError {
                    self.errorBanner = "Could not switch all drives back to Read-Only before quitting: \(lastError)"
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
        if let systemThemeObserver {
            DistributedNotificationCenter.default().removeObserver(systemThemeObserver)
        }
        monitor.stopMonitoring()
        NSApplication.shared.terminate(nil)
    }

    // MARK: - Sleep / Wake, System Theme & Active OpenMacFUSE Mount Recovery

    private func installSystemThemeObserver() {
        systemThemeObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("AppleInterfaceThemeChangedNotification"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.appearanceMode == .system && self.appIconChoice == .matchTheme {
                    self.applyAppearanceAndIcon()
                    self.log("appearance", "macOS system theme changed — updated linked app icon to \(self.resolvedAppIconVariant.rawValue)")
                }
            }
        }
    }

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

        if let activePromptID = plugInPromptController.activeDriveID,
           !activeDriveIDs.contains(activePromptID) {
            plugInPromptController.dismiss(ifMatching: activePromptID)
        }

        let readyForPromptDrives = drives.filter { drive in
            let isPlaceholder = drive.volumeName.hasPrefix("NTFS Volume (") && !drive.isMounted && drive.volumeUUID == nil
            return !isPlaceholder
        }

        let newlyConnected = promptTracker.process(
            drives: readyForPromptDrives,
            activeManagedBSDs: Set(managedReadWriteMounts.keys)
        )

        if Date() < startupGraceDeadline {
            for drive in readyForPromptDrives {
                promptTracker.markPrompted(drive.id)
            }
            return
        }

        if let drive = newlyConnected,
           isPrivilegedHelperAvailable,
           busyDriveID == nil {
            if let existing = ActiveOpenMacFUSEMountDetector.detectLiveMounts().first(where: { $0.bsdName == drive.id }) {
                managedReadWriteMounts[drive.id] = ManagedReadWriteMount(
                    bsdName: drive.id,
                    mountPoint: existing.mountPoint,
                    safetyReport: inspectedReportsByBSD[drive.id]
                )
                promptTracker.markPrompted(drive.id)
                mergeManagedMountsIntoDriveList()
                log("auto-mount", "Adopted already-active OpenMacFUSE mount for /dev/\(drive.id) at \(existing.mountPoint) instead of prompting")
                return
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
            } else if promptOnDriveConnect {
                log("ui", "New external NTFS drive connected (/dev/\(drive.id), \(drive.volumeName)) — showing plug-in R/W prompt")
                plugInPromptController.show(drive: drive, viewModel: self, isAutoMounting: false)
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
        diagnosticEventCount = logger.snapshot().count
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
