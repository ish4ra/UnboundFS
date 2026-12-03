// SPDX-License-Identifier: GPL-2.0-or-later

#if os(macOS)
import AppKit
import OpenMacFUSEBackend
import SwiftUI
import UnboundFSCore
import UnboundFSDriveMonitor

/// Floating dark-first Shear (Silver & Ember) HUD panel displayed neatly beneath the
/// macOS menu bar when a new external NTFS drive is plugged in while UnboundFS runs
/// in the background.
@MainActor
final class DrivePlugInPromptWindowController {
    private var panel: NSPanel?
    private var currentDriveID: String?

    var activeDriveID: String? {
        currentDriveID
    }

    func show(drive: DetectedDrive, viewModel: UnboundFSAppViewModel) {
        currentDriveID = drive.id

        let rootView = DrivePlugInPromptView(
            drive: drive,
            viewModel: viewModel,
            onDismiss: { [weak self] in
                self?.dismiss()
            }
        )

        if let existing = panel {
            let hosting = NSHostingView(rootView: rootView)
            hosting.sizingOptions = [.intrinsicContentSize]
            existing.contentView = hosting
            positionTopRight(existing)
            existing.orderFrontRegardless()
            return
        }

        let hosting = NSHostingView(rootView: rootView)
        hosting.sizingOptions = [.intrinsicContentSize]
        let newPanel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 372, height: 196),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        newPanel.isOpaque = false
        newPanel.backgroundColor = .clear
        newPanel.hasShadow = true
        newPanel.level = .floating
        newPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        newPanel.isMovableByWindowBackground = true
        newPanel.hidesOnDeactivate = false
        newPanel.contentView = hosting

        positionTopRight(newPanel)
        newPanel.orderFrontRegardless()
        self.panel = newPanel
    }

    func dismiss(ifMatching bsdName: String? = nil) {
        if let bsdName, currentDriveID != bsdName {
            return
        }
        panel?.orderOut(nil)
        panel = nil
        currentDriveID = nil
    }

    private func positionTopRight(_ window: NSWindow) {
        let fitting = window.contentView?.fittingSize ?? NSSize(width: 372, height: 196)
        let size = NSSize(width: 372, height: max(168, fitting.height))
        window.setContentSize(size)

        if let screen = NSScreen.main ?? NSScreen.screens.first {
            let visible = screen.visibleFrame
            let origin = NSPoint(
                x: visible.maxX - size.width - 16,
                y: visible.maxY - size.height - 14
            )
            window.setFrameOrigin(origin)
        }
    }
}

private struct DrivePlugInPromptView: View {
    let initialDrive: DetectedDrive
    @ObservedObject var viewModel: UnboundFSAppViewModel
    let onDismiss: () -> Void

    @State private var hasAttemptedEnable: Bool = false

    init(
        drive: DetectedDrive,
        viewModel: UnboundFSAppViewModel,
        onDismiss: @escaping () -> Void
    ) {
        self.initialDrive = drive
        self.viewModel = viewModel
        self.onDismiss = onDismiss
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
                }

                Spacer()

                Button(action: dismissCleanly) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(ShearTheme.steel)
                        .frame(width: 22, height: 22)
                        .background(ShearTheme.graphite)
                        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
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
                    Text(deviceMetaLine)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(managedRW != nil ? ShearTheme.reversedEmber : ShearTheme.steel)
                        .lineLimit(1)
                }
                Spacer()
                Text(managedRW != nil ? "Read/Write Active" : "Read-Only")
                    .font(.system(size: 10, weight: .semibold))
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
        .frame(width: 372)
        .background(ShearTheme.ink)
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(ShearTheme.ember.opacity(0.42), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .preferredColorScheme(.dark)
    }

    private var headerSubtitle: String {
        if managedRW != nil {
            return "Read/Write Enabled"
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

    @ViewBuilder
    private var contentBody: some View {
        if let managed = managedRW {
            Text("Mounted Read/Write at \(managed.mountPoint). Always use Safe Eject from the menu bar before unplugging.")
                .font(.system(size: 10.8))
                .foregroundStyle(ShearTheme.silver)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Button("Done") {
                    dismissCleanly()
                }
                .font(.system(size: 11.5, weight: .medium))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
                .background(ShearTheme.graphite)
                .foregroundStyle(ShearTheme.paper)
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .stroke(Color.white.opacity(0.09), lineWidth: 1)
                )
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                .buttonStyle(.plain)

                Button {
                    viewModel.openInFinder(drive)
                    dismissCleanly()
                } label: {
                    Label("Open in Finder", systemImage: "folder")
                        .font(.system(size: 11.5, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(ShearTheme.ember)
                        .foregroundStyle(ShearTheme.ink)
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(.plain)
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
                Button("Keep Read-Only") {
                    dismissCleanly()
                }
                .font(.system(size: 11.2, weight: .medium))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
                .background(ShearTheme.graphite)
                .foregroundStyle(ShearTheme.paper)
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                .buttonStyle(.plain)

                Button {
                    viewModel.openFullDiskAccessSettings()
                    dismissCleanly()
                } label: {
                    Text("Open Settings")
                        .font(.system(size: 11.2, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(ShearTheme.ember)
                        .foregroundStyle(ShearTheme.ink)
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        } else if needsV1JournalRecovery {
            Text("Unclosed Windows Quick-Removal v1.1 journal found (no dirty flag or Fast Startup). Recover the v1.1 journal and mount Read/Write now?")
                .font(.system(size: 10.8))
                .foregroundStyle(ShearTheme.silver)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Button("Keep Read-Only") {
                    dismissCleanly()
                }
                .font(.system(size: 11.2, weight: .medium))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
                .background(ShearTheme.graphite)
                .foregroundStyle(ShearTheme.paper)
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .stroke(Color.white.opacity(0.09), lineWidth: 1)
                )
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                .buttonStyle(.plain)

                Button {
                    hasAttemptedEnable = true
                    if viewModel.passwordlessStatus != .installedAndCurrent {
                        NSApp.activate(ignoringOtherApps: true)
                    }
                    viewModel.confirmRecoverAndEnableReadWrite(drive)
                } label: {
                    Text("Recover & Enable R/W")
                        .font(.system(size: 11.2, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(ShearTheme.ember)
                        .foregroundStyle(ShearTheme.ink)
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        } else if hasAttemptedEnable, let error = viewModel.errorBanner {
            Text(error)
                .font(.system(size: 10.8))
                .foregroundStyle(ShearTheme.reversedEmber)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Button("Keep Read-Only") {
                    dismissCleanly()
                }
                .font(.system(size: 11.5, weight: .medium))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
                .background(ShearTheme.graphite)
                .foregroundStyle(ShearTheme.paper)
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .stroke(Color.white.opacity(0.09), lineWidth: 1)
                )
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                .buttonStyle(.plain)

                if effectiveReport == nil {
                    Button {
                        hasAttemptedEnable = true
                        if viewModel.passwordlessStatus != .installedAndCurrent {
                            NSApp.activate(ignoringOtherApps: true)
                        }
                        viewModel.confirmEnableReadWrite(drive)
                    } label: {
                        Text("Try Again")
                            .font(.system(size: 11.5, weight: .semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .background(ShearTheme.ember)
                            .foregroundStyle(ShearTheme.ink)
                            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
        } else {
            Text("Enable Read/Write access now? UnboundFS checks safety gates strictly read-only first, then mounts via OpenMacFUSE + ntfs-3g.")
                .font(.system(size: 10.8))
                .foregroundStyle(ShearTheme.silver)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Button("Keep Read-Only") {
                    dismissCleanly()
                }
                .font(.system(size: 11.5, weight: .medium))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
                .background(ShearTheme.graphite)
                .foregroundStyle(ShearTheme.paper)
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .stroke(Color.white.opacity(0.09), lineWidth: 1)
                )
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                .buttonStyle(.plain)

                Button {
                    hasAttemptedEnable = true
                    if viewModel.passwordlessStatus != .installedAndCurrent {
                        NSApp.activate(ignoringOtherApps: true)
                    }
                    viewModel.confirmEnableReadWrite(drive)
                } label: {
                    Label("Enable Read/Write", systemImage: "pencil.line")
                        .font(.system(size: 11.5, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(ShearTheme.ember)
                        .foregroundStyle(ShearTheme.ink)
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
    }
}
#endif
