// SPDX-License-Identifier: GPL-2.0-or-later

#if os(macOS)
import AppKit
import OpenMacFUSEBackend
import SwiftUI
import UnboundFSCore
import UnboundFSDriveMonitor

/// Custom borderless non-activating `NSPanel` subclass allowing immediate first-click
/// hit-testing on all SwiftUI buttons even when another app (e.g. Finder) is frontmost.
private final class ClickableHUDPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

private struct HUDContentHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        let next = nextValue()
        if next > 0 {
            value = next
        }
    }
}

/// Floating dark-first Shear (Silver & Ember) HUD panel displayed neatly beneath the
/// macOS menu bar when a new external NTFS drive is plugged in while UnboundFS runs
/// in the background.
@MainActor
final class DrivePlugInPromptWindowController {
    private static let panelWidth: CGFloat = 388
    private static let minPanelHeight: CGFloat = 176
    private static let maxPanelHeight: CGFloat = 440

    private var panel: NSPanel?
    private var currentDriveID: String?
    private var autoDismissTask: Task<Void, Never>?

    var activeDriveID: String? {
        currentDriveID
    }

    func show(
        drive: DetectedDrive,
        viewModel: UnboundFSAppViewModel,
        isAutoMounting: Bool = false
    ) {
        autoDismissTask?.cancel()
        autoDismissTask = nil
        currentDriveID = drive.id

        let rootView = DrivePlugInPromptView(
            drive: drive,
            viewModel: viewModel,
            startedAsAutoMount: isAutoMounting,
            onDismiss: { [weak self] in
                self?.dismiss()
            },
            onScheduleAutoDismiss: { [weak self] seconds in
                self?.scheduleAutoDismiss(after: seconds, matchingDriveID: drive.id)
            },
            onContentHeightChange: { [weak self] measuredHeight in
                self?.resizeTopRight(toHeight: measuredHeight)
            }
        )

        if let existing = panel {
            let hosting = NSHostingView(rootView: rootView)
            hosting.sizingOptions = []
            existing.appearance = viewModel.appearanceMode.nsAppearance
            existing.contentView = hosting
            positionTopRight(existing, preferredHeight: nil)
            existing.orderFrontRegardless()
            return
        }

        let hosting = NSHostingView(rootView: rootView)
        hosting.sizingOptions = []
        let newPanel = ClickableHUDPanel(
            contentRect: NSRect(x: 0, y: 0, width: Self.panelWidth, height: 224),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        newPanel.isOpaque = false
        newPanel.backgroundColor = .clear
        newPanel.hasShadow = true
        newPanel.level = .floating
        newPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        // Keep false so button clicks inside borderless SwiftUI views are never swallowed as window drags.
        newPanel.isMovableByWindowBackground = false
        newPanel.hidesOnDeactivate = false
        newPanel.becomesKeyOnlyIfNeeded = true
        newPanel.appearance = viewModel.appearanceMode.nsAppearance
        newPanel.contentView = hosting

        positionTopRight(newPanel, preferredHeight: nil)
        newPanel.orderFrontRegardless()
        self.panel = newPanel
    }

    func updateAppearance(_ appearance: NSAppearance?) {
        panel?.appearance = appearance
    }

    func dismiss(ifMatching bsdName: String? = nil) {
        if let bsdName, currentDriveID != bsdName {
            return
        }
        autoDismissTask?.cancel()
        autoDismissTask = nil
        panel?.orderOut(nil)
        panel = nil
        currentDriveID = nil
    }

    private func scheduleAutoDismiss(after seconds: Double, matchingDriveID bsdName: String) {
        autoDismissTask?.cancel()
        autoDismissTask = Task { @MainActor [weak self] in
            let nanos = UInt64(max(1.0, seconds) * 1_000_000_000)
            try? await Task.sleep(nanoseconds: nanos)
            guard !Task.isCancelled else { return }
            self?.dismiss(ifMatching: bsdName)
        }
    }

    private func resizeTopRight(toHeight measuredHeight: CGFloat) {
        guard let panel, measuredHeight > 1 else { return }
        positionTopRight(panel, preferredHeight: measuredHeight)
    }

    private func positionTopRight(_ window: NSWindow, preferredHeight: CGFloat?) {
        let rawHeight: CGFloat
        if let preferredHeight, preferredHeight > 1 {
            rawHeight = ceil(preferredHeight)
        } else {
            let fitting = window.contentView?.fittingSize ?? NSSize(width: Self.panelWidth, height: 224)
            rawHeight = ceil(fitting.height)
        }

        let targetSize = NSSize(
            width: Self.panelWidth,
            height: min(Self.maxPanelHeight, max(Self.minPanelHeight, rawHeight))
        )

        if let screen = NSScreen.main ?? NSScreen.screens.first {
            let visible = screen.visibleFrame
            let frame = NSRect(
                x: visible.maxX - targetSize.width - 16,
                y: visible.maxY - targetSize.height - 14,
                width: targetSize.width,
                height: targetSize.height
            )
            if abs(window.frame.height - frame.height) > 0.5 || abs(window.frame.origin.y - frame.origin.y) > 0.5 {
                window.setFrame(frame, display: true, animate: false)
            }
        } else {
            window.setContentSize(targetSize)
        }
    }
}

private struct DrivePlugInPromptView: View {
    let initialDrive: DetectedDrive
    @ObservedObject var viewModel: UnboundFSAppViewModel
    let startedAsAutoMount: Bool
    let onDismiss: () -> Void
    let onScheduleAutoDismiss: (Double) -> Void
    let onContentHeightChange: (CGFloat) -> Void

    @State private var hasAttemptedEnable: Bool
    @State private var rememberForAutoMount: Bool = true
    @State private var didScheduleSuccessAutoDismiss: Bool = false

    init(
        drive: DetectedDrive,
        viewModel: UnboundFSAppViewModel,
        startedAsAutoMount: Bool,
        onDismiss: @escaping () -> Void,
        onScheduleAutoDismiss: @escaping (Double) -> Void,
        onContentHeightChange: @escaping (CGFloat) -> Void
    ) {
        self.initialDrive = drive
        self.viewModel = viewModel
        self.startedAsAutoMount = startedAsAutoMount
        self.onDismiss = onDismiss
        self.onScheduleAutoDismiss = onScheduleAutoDismiss
        self.onContentHeightChange = onContentHeightChange
        self._hasAttemptedEnable = State(initialValue: startedAsAutoMount)
    }

    private var drive: DetectedDrive {
        viewModel.drives.first(where: { $0.id == initialDrive.id }) ?? initialDrive
    }

    private var isBusy: Bool {
        viewModel.busyDriveID == drive.id
    }

    private var managedRW: ManagedReadWriteMount? {
        viewModel.activeReadWriteMount(for: drive)
    }

    private var effectiveReport: VolumeSafetyReport? {
        viewModel.effectiveSafetyReport(for: drive)
    }

    private var needsFullDiskAccess: Bool {
        hasAttemptedEnable && effectiveReport?.reasons.contains(where: { $0.code == .fullDiskAccessRequired }) == true
    }

    private var needsV1JournalRecovery: Bool {
        hasAttemptedEnable && effectiveReport?.isRecoverableV1JournalOnly == true
    }

    private func dismissCleanly() {
        if viewModel.pendingJournalRecoveryDrive?.id == drive.id {
            viewModel.pendingJournalRecoveryDrive = nil
        }
        onDismiss()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Header
            HStack(spacing: 8) {
                Image(systemName: managedRW != nil ? "externaldrive.fill.badge.checkmark" : "externaldrive.fill.badge.plus")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(ShearTheme.ember)

                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 0) {
                        Text("UNBOUND")
                            .font(.system(size: 11, weight: .semibold))
                            .tracking(1.2)
                            .foregroundStyle(ShearTheme.paper)
                        Text("FS")
                            .font(.system(size: 11, weight: .semibold))
                            .tracking(1.2)
                            .foregroundStyle(ShearTheme.ember)
                    }
                    Text(headerSubtitle)
                        .font(.system(size: 10.2))
                        .foregroundStyle(ShearTheme.steel)
                        .lineLimit(1)
                        .minimumScaleFactor(0.88)
                }

                Spacer(minLength: 6)

                Button(action: dismissCleanly) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(ShearTheme.steel)
                        .frame(width: 24, height: 24)
                        .background(ShearTheme.graphite)
                        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Dismiss")
            }

            // Drive identity card
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(drive.volumeName)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(ShearTheme.paper)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Text(deviceMetaLine)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(managedRW != nil ? ShearTheme.reversedEmber : ShearTheme.steel)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
                Spacer(minLength: 6)
                Text(managedRW != nil ? "Read/Write Active" : "Read-Only")
                    .font(.system(size: 10, weight: .semibold))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(
                        (managedRW != nil ? ShearTheme.ember : ShearTheme.steel).opacity(0.20)
                    )
                    .foregroundStyle(managedRW != nil ? ShearTheme.reversedEmber : ShearTheme.silver)
                    .clipShape(Capsule())
            }
            .padding(9)
            .background(ShearTheme.surfaceElevated)
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(ShearTheme.cardStroke, lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

            // Dynamic message + action row
            contentBody
        }
        .padding(14)
        .frame(width: 388)
        .fixedSize(horizontal: false, vertical: true)
        .background(ShearTheme.ink)
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(ShearTheme.ember.opacity(0.42), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .background(
            GeometryReader { proxy in
                Color.clear
                    .preference(key: HUDContentHeightKey.self, value: proxy.size.height)
            }
        )
        .onPreferenceChange(HUDContentHeightKey.self) { height in
            onContentHeightChange(height)
        }
        .preferredColorScheme(viewModel.appearanceMode.preferredColorScheme)
        .onChange(of: managedRW != nil) { _, isMountedRW in
            if isMountedRW && startedAsAutoMount && !didScheduleSuccessAutoDismiss {
                didScheduleSuccessAutoDismiss = true
                onScheduleAutoDismiss(5.0)
            }
        }
    }

    private var headerSubtitle: String {
        if managedRW != nil {
            return startedAsAutoMount ? "Read/Write Enabled Automatically" : "Read/Write Enabled"
        }
        if isBusy && startedAsAutoMount {
            return "Auto-Enabling Read/Write…"
        }
        if needsV1JournalRecovery {
            return "Windows Quick-Removal Journal Detected"
        }
        if needsFullDiskAccess {
            return "One-Time Permission Required"
        }
        return "External NTFS Drive Connected"
    }

    private var deviceMetaLine: String {
        if let total = drive.totalBytes, total > 0 {
            return "/dev/\(drive.id) · NTFS · \(DriveDiagnosticsPresenter.formatByteCount(total))"
        }
        return "/dev/\(drive.id) · NTFS"
    }

    // Reusable full-area clickable Shear buttons (all padding & contentShape INSIDE label!)
    private func secondaryButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11.4, weight: .medium))
                .lineLimit(1)
                .minimumScaleFactor(0.88)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 7)
                .padding(.horizontal, 8)
                .background(ShearTheme.graphite)
                .foregroundStyle(ShearTheme.paper)
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .stroke(ShearTheme.controlStroke, lineWidth: 1)
                )
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func primaryButton(_ title: String, systemImage: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Group {
                if let systemImage {
                    Label(title, systemImage: systemImage)
                } else {
                    Text(title)
                }
            }
            .font(.system(size: 11.4, weight: .semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.88)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 7)
            .padding(.horizontal, 8)
            .background(ShearTheme.ember)
            .foregroundStyle(ShearTheme.ink)
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var rememberDriveToggleRow: some View {
        Toggle(isOn: $rememberForAutoMount) {
            Text("Always auto-enable R/W for this drive")
                .font(.system(size: 10.6))
                .foregroundStyle(ShearTheme.silver)
        }
        .toggleStyle(ShearEmberToggleStyle())
        .padding(.top, 1)
    }

    @ViewBuilder
    private var contentBody: some View {
        if let managed = managedRW {
            Text("Mounted Read/Write at \(managed.mountPoint). Always use Eject or Disable R/W from the menu bar before unplugging.")
                .font(.system(size: 10.8))
                .foregroundStyle(ShearTheme.silver)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                secondaryButton("Done") {
                    dismissCleanly()
                }
                primaryButton("Open in Finder", systemImage: "folder") {
                    viewModel.openInFinder(drive)
                    dismissCleanly()
                }
            }
        } else if isBusy {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                    .scaleEffect(0.8)
                Text(viewModel.statusBanner ?? "Inspecting safety gates and enabling Read/Write…")
                    .font(.system(size: 11))
                    .foregroundStyle(ShearTheme.silver)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 4)
        } else if needsFullDiskAccess {
            Text("macOS requires Full Disk Access once so UnboundFS can safely inspect raw NTFS drives. Enable UnboundFS, then Quit & Reopen.")
                .font(.system(size: 10.8))
                .foregroundStyle(ShearTheme.silver)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                secondaryButton("Keep Read-Only") {
                    dismissCleanly()
                }
                primaryButton("Open Settings") {
                    viewModel.openFullDiskAccessSettings()
                    dismissCleanly()
                }
            }
        } else if needsV1JournalRecovery {
            Text("Unclosed Windows Quick-Removal v1.1 journal found (no dirty flag or Fast Startup). Recover the v1.1 journal and mount Read/Write now?")
                .font(.system(size: 10.8))
                .foregroundStyle(ShearTheme.silver)
                .fixedSize(horizontal: false, vertical: true)

            rememberDriveToggleRow

            HStack(spacing: 8) {
                secondaryButton("Keep Read-Only") {
                    dismissCleanly()
                }
                primaryButton("Recover & Enable R/W") {
                    hasAttemptedEnable = true
                    if viewModel.passwordlessStatus != .installedAndCurrent {
                        NSApp.activate(ignoringOtherApps: true)
                    }
                    viewModel.confirmRecoverAndEnableReadWrite(drive, rememberForAutoMount: rememberForAutoMount)
                }
            }
        } else if hasAttemptedEnable, let error = viewModel.errorBanner {
            ScrollView(.vertical, showsIndicators: true) {
                Text(error)
                    .font(.system(size: 10.8))
                    .foregroundStyle(ShearTheme.reversedEmber)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxHeight: 110)

            HStack(spacing: 8) {
                secondaryButton("Keep Read-Only") {
                    dismissCleanly()
                }
                if effectiveReport == nil {
                    primaryButton("Try Again") {
                        hasAttemptedEnable = true
                        if viewModel.passwordlessStatus != .installedAndCurrent {
                            NSApp.activate(ignoringOtherApps: true)
                        }
                        viewModel.confirmEnableReadWrite(drive, rememberForAutoMount: rememberForAutoMount)
                    }
                }
            }
        } else {
            Text("Enable Read/Write access now? UnboundFS checks safety gates strictly read-only first, then mounts via OpenMacFUSE + ntfs-3g.")
                .font(.system(size: 10.8))
                .foregroundStyle(ShearTheme.silver)
                .fixedSize(horizontal: false, vertical: true)

            rememberDriveToggleRow

            HStack(spacing: 8) {
                secondaryButton("Keep Read-Only") {
                    dismissCleanly()
                }
                primaryButton("Enable Read/Write", systemImage: "pencil.line") {
                    hasAttemptedEnable = true
                    if viewModel.passwordlessStatus != .installedAndCurrent {
                        NSApp.activate(ignoringOtherApps: true)
                    }
                    viewModel.confirmEnableReadWrite(drive, rememberForAutoMount: rememberForAutoMount)
                }
            }
        }
    }
}
#endif
