// SPDX-License-Identifier: GPL-2.0-or-later

#if os(macOS)
import OpenMacFUSEBackend
import SwiftUI
import UnboundFSCore
import UnboundFSDriveMonitor

private enum PopoverTab {
    case drives
    case settings
    case guide
}

struct DriveListPopoverView: View {
    @ObservedObject var viewModel: UnboundFSAppViewModel
    @State private var activeTab: PopoverTab = .drives
    @State private var expandedDriveDetailsIDs: Set<String> = []

    private var hasActiveDrivesTabBanners: Bool {
        let hasSetupBanner =
            (!viewModel.persistentSigningStatus.isActive && !viewModel.dismissedPersistentSigningBanner) ||
            (!viewModel.hasFullDiskAccess && !viewModel.dismissedSetupBanner && !viewModel.needsFullDiskAccessPrompt) ||
            (viewModel.isPrivilegedHelperAvailable &&
             viewModel.passwordlessStatus != .installedAndCurrent &&
             !viewModel.dismissedPasswordlessBanner)
        let hasMessageBanner = (viewModel.errorBanner != nil || viewModel.statusBanner != nil)
        let hasUpdateBanner: Bool = {
            switch viewModel.updateState {
            case .updateAvailable, .downloading, .installing:
                return true
            default:
                return false
            }
        }()
        let hasConfirmation =
            viewModel.pendingQuitConfirmation ||
            viewModel.pendingReadWriteConfirmationDrive != nil ||
            viewModel.pendingJournalRecoveryDrive != nil ||
            viewModel.blockingProcessesAlert != nil
        return hasSetupBanner || hasMessageBanner || hasUpdateBanner || hasConfirmation
    }

    private var scrollAreaHeight: CGFloat {
        switch activeTab {
        case .settings, .guide:
            return 470
        case .drives:
            let hasImageReport = (viewModel.inspectedImageReport != nil)
            let hasExpandedDetails = !expandedDriveDetailsIDs.isEmpty
            if viewModel.drives.count >= 2 || (hasActiveDrivesTabBanners && !viewModel.drives.isEmpty) || hasImageReport || hasExpandedDetails {
                return 450
            }
            if !viewModel.drives.isEmpty || hasActiveDrivesTabBanners {
                return 340
            }
            return 210
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerView

            Divider()
                .overlay(ShearTheme.cardStroke)

            ScrollViewReader { scrollProxy in
                ScrollView(.vertical, showsIndicators: true) {
                    VStack(alignment: .leading, spacing: 10) {
                        Color.clear
                            .frame(height: 0)
                            .id("popover-top")

                        switch activeTab {
                        case .guide:
                            SetupGuideView {
                                activeTab = .drives
                            }
                        case .settings:
                            SettingsAndDiagnosticsView(viewModel: viewModel) {
                                activeTab = .drives
                            }
                        case .drives:
                            drivesTabBanners

                            if viewModel.drives.isEmpty {
                                emptyDrivesCard
                            } else {
                                if viewModel.drives.count >= 2 || viewModel.managedReadWriteMounts.count >= 2 {
                                    bulkActionsBar
                                }

                                ForEach(viewModel.drives) { drive in
                                    driveCard(drive)
                                }
                            }

                            disposableInspectorSection
                        }
                    }
                    .padding(.trailing, 2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: scrollAreaHeight)
                .onChange(of: viewModel.pendingQuitConfirmation) { _, isPending in
                    if isPending {
                        withAnimation(.easeOut(duration: 0.18)) {
                            scrollProxy.scrollTo("popover-top", anchor: .top)
                        }
                    }
                }
                .onChange(of: viewModel.pendingReadWriteConfirmationDrive?.id) { _, newID in
                    if newID != nil {
                        withAnimation(.easeOut(duration: 0.18)) {
                            scrollProxy.scrollTo("popover-top", anchor: .top)
                        }
                    }
                }
                .onChange(of: viewModel.pendingJournalRecoveryDrive?.id) { _, newID in
                    if newID != nil {
                        withAnimation(.easeOut(duration: 0.18)) {
                            scrollProxy.scrollTo("popover-top", anchor: .top)
                        }
                    }
                }
                .onChange(of: viewModel.blockingProcessesAlert) { _, newAlert in
                    if newAlert != nil {
                        withAnimation(.easeOut(duration: 0.18)) {
                            scrollProxy.scrollTo("popover-top", anchor: .top)
                        }
                    }
                }
                .onChange(of: viewModel.errorBanner) { _, newError in
                    if newError != nil {
                        withAnimation(.easeOut(duration: 0.18)) {
                            scrollProxy.scrollTo("popover-top", anchor: .top)
                        }
                    }
                }
            }

            Divider()
                .overlay(ShearTheme.cardStroke)

            footerView
        }
        .padding(14)
        .frame(width: 420)
        .background(ShearTheme.ink)
        .foregroundStyle(ShearTheme.paper)
        .preferredColorScheme(viewModel.appearanceMode.preferredColorScheme)
        .onAppear {
            viewModel.refreshFullDiskAccessStatus()
            viewModel.refreshPasswordlessStatus()
            viewModel.refreshPersistentSigningStatus()
            viewModel.refreshActiveMountCapacities()
        }
    }

    @ViewBuilder
    private var drivesTabBanners: some View {
        if !viewModel.persistentSigningStatus.isActive && !viewModel.dismissedPersistentSigningBanner {
            persistentSigningBannerCard
        } else if !viewModel.hasFullDiskAccess && !viewModel.dismissedSetupBanner && !viewModel.needsFullDiskAccessPrompt {
            firstRunFullDiskAccessCard
        } else if viewModel.isPrivilegedHelperAvailable &&
                    viewModel.passwordlessStatus != .installedAndCurrent &&
                    !viewModel.dismissedPasswordlessBanner {
            passwordlessSetupBannerCard
        }

        if let error = viewModel.errorBanner {
            bannerView(
                text: error,
                isError: true,
                showFullDiskAccessButton: viewModel.needsFullDiskAccessPrompt
            ) {
                viewModel.errorBanner = nil
                viewModel.needsFullDiskAccessPrompt = false
            }
        } else if let status = viewModel.statusBanner {
            bannerView(text: status, isError: false, showFullDiskAccessButton: false) {
                viewModel.statusBanner = nil
            }
        }

        if case .updateAvailable(let update) = viewModel.updateState {
            updateAvailableInlineBanner(update)
        } else if case .downloading(let version, let progress) = viewModel.updateState {
            inlineUpdateProgressBanner(version: version, fraction: progress.fraction, percentInt: progress.percentInt, detail: progress.message)
        } else if case .installing(let version) = viewModel.updateState {
            inlineUpdateProgressBanner(version: version, fraction: 1.0, percentInt: 100, detail: "Installing and relaunching…")
        }

        if let blockerAlert = viewModel.blockingProcessesAlert {
            blockingProcessesCard(for: blockerAlert)
        }

        if viewModel.pendingQuitConfirmation {
            quitConfirmationCard
        }

        if let pendingDrive = viewModel.pendingReadWriteConfirmationDrive {
            readWriteConfirmationCard(for: pendingDrive)
        }

        if let recoveryDrive = viewModel.pendingJournalRecoveryDrive {
            journalRecoveryConfirmationCard(for: recoveryDrive)
        }
    }

    // MARK: - Header

    private var headerView: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 0) {
                    Text("UNBOUND")
                        .font(.system(size: 14, weight: .semibold))
                        .tracking(1.4)
                        .foregroundStyle(ShearTheme.paper)
                    Text("FS")
                        .font(.system(size: 14, weight: .semibold))
                        .tracking(1.4)
                        .foregroundStyle(ShearTheme.ember)
                }
                Text("v\(InAppUpdater.currentAppVersionString) · OpenMacFUSE")
                    .font(.system(size: 11))
                    .foregroundStyle(ShearTheme.steel)
            }

            Spacer()

            Button {
                activeTab = (activeTab == .settings) ? .drives : .settings
            } label: {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: activeTab == .settings ? "xmark" : "gearshape.fill")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(activeTab == .settings ? ShearTheme.ember : ShearTheme.silver)
                        .frame(width: 26, height: 26)
                        .background(ShearTheme.graphite)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .contentShape(Rectangle())

                    if viewModel.hasAvailableUpdate && activeTab != .settings {
                        Circle()
                            .fill(ShearTheme.ember)
                            .frame(width: 7, height: 7)
                            .offset(x: 2, y: -2)
                    }
                }
            }
            .buttonStyle(.plain)
            .help("Settings, In-App Updates & Diagnostics")

            Button {
                activeTab = (activeTab == .guide) ? .drives : .guide
            } label: {
                Image(systemName: activeTab == .guide ? "xmark" : "questionmark")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(activeTab == .guide ? ShearTheme.ember : ShearTheme.silver)
                    .frame(width: 26, height: 26)
                    .background(ShearTheme.graphite)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Setup, Gatekeeper & Safety Guide")

            Button {
                viewModel.refresh()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(ShearTheme.silver)
                    .frame(width: 26, height: 26)
                    .background(ShearTheme.graphite)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Refresh external NTFS drives")
        }
    }

    // MARK: - First-Run Setup & Inline Update Banners

    private var persistentSigningBannerCard: some View {
        let needsApply: Bool = {
            if case .identityExistsNeedsResign = viewModel.persistentSigningStatus { return true }
            return false
        }()
        return VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "checkmark.seal.fill")
                    .font(.system(size: 12.5))
                    .foregroundStyle(ShearTheme.ember)
                Text("Keep Full Disk Access Across Updates")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(ShearTheme.paper)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 6)
                Button {
                    viewModel.dismissPersistentSigningBannerAction()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(ShearTheme.steel)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            Text(
                needsApply
                    ? "Your local signing identity exists, but this build is ad-hoc signed. Apply it once so Full Disk Access stays active."
                    : "Lock UnboundFS to a local signing identity once (no password needed) so future in-app updates never reset macOS Full Disk Access."
            )
            .font(.system(size: 10.6))
            .foregroundStyle(ShearTheme.silver)
            .fixedSize(horizontal: false, vertical: true)

            Button {
                viewModel.enablePersistentSigningAndRelaunch()
            } label: {
                HStack(spacing: 6) {
                    if viewModel.isUpdatingPersistentSigning {
                        ProgressView()
                            .controlSize(.small)
                            .scaleEffect(0.7)
                    } else {
                        Image(systemName: "signature")
                            .font(.system(size: 10.5, weight: .semibold))
                    }
                    Text(
                        viewModel.isUpdatingPersistentSigning
                            ? "Signing & relaunching…"
                            : (needsApply ? "Apply Identity & Relaunch" : "Lock App Identity & Relaunch (1-Time)")
                    )
                    .font(.system(size: 11, weight: .semibold))
                    .lineLimit(1)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
                .background(ShearTheme.ember)
                .foregroundStyle(ShearTheme.ink)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(viewModel.isUpdatingPersistentSigning || !viewModel.managedReadWriteMounts.isEmpty)
        }
        .padding(10)
        .background(ShearTheme.surfaceElevated)
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(ShearTheme.ember.opacity(0.45), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private var firstRunFullDiskAccessCard: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "checkmark.shield.fill")
                    .font(.system(size: 12.5))
                    .foregroundStyle(ShearTheme.ember)
                Text("Finish One-Time macOS Setup")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(ShearTheme.paper)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 6)
                Button {
                    viewModel.dismissedSetupBanner = true
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(ShearTheme.steel)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            Text("macOS requires one-time Full Disk Access so UnboundFS can inspect external NTFS drives safely. Open Settings, toggle UnboundFS ON (or click + to add it), then click Relaunch.")
                .font(.system(size: 10.7))
                .foregroundStyle(ShearTheme.silver)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 6) {
                Button {
                    viewModel.openFullDiskAccessSettings()
                } label: {
                    Label("Open Settings", systemImage: "lock.open.display")
                        .font(.system(size: 11, weight: .semibold))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(ShearTheme.ember)
                        .foregroundStyle(ShearTheme.ink)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Button {
                    viewModel.revealAppInFinder()
                } label: {
                    Text("Reveal")
                        .font(.system(size: 11, weight: .medium))
                        .lineLimit(1)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .background(ShearTheme.graphite)
                        .foregroundStyle(ShearTheme.paper)
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .stroke(ShearTheme.controlStroke, lineWidth: 1)
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Show UnboundFS.app in Finder for easy drag-and-drop into Full Disk Access")

                Button {
                    viewModel.relaunchAppCleanly()
                } label: {
                    Text("Relaunch")
                        .font(.system(size: 11, weight: .medium))
                        .lineLimit(1)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .background(ShearTheme.graphite)
                        .foregroundStyle(ShearTheme.paper)
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .stroke(ShearTheme.controlStroke, lineWidth: 1)
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!viewModel.managedReadWriteMounts.isEmpty)
                .help("Relaunch UnboundFS so macOS applies your new Full Disk Access permission")
            }
        }
        .padding(10)
        .background(ShearTheme.surfaceElevated)
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(ShearTheme.ember.opacity(0.45), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private var passwordlessSetupBannerCard: some View {
        let isOutdated = (viewModel.passwordlessStatus == .outdated)
        return VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "key.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(ShearTheme.ember)
                Text(isOutdated ? "Refresh Passwordless Helper" : "Skip Password Prompts")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(ShearTheme.paper)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 6)
                Button {
                    viewModel.dismissPasswordlessSetupBanner()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(ShearTheme.steel)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            Text(
                isOutdated
                    ? "The root-locked mount helper has a new update. Refresh it once so NTFS mounts stay password-free."
                    : "Enter your Mac password once to enable Passwordless Mode — future NTFS Read/Write mounts will work instantly with zero password prompts."
            )
            .font(.system(size: 10.6))
            .foregroundStyle(ShearTheme.silver)
            .fixedSize(horizontal: false, vertical: true)

            Button {
                viewModel.enablePasswordlessMode()
            } label: {
                HStack(spacing: 6) {
                    if viewModel.isUpdatingPasswordlessHelper {
                        ProgressView()
                            .controlSize(.small)
                            .scaleEffect(0.7)
                    } else {
                        Image(systemName: isOutdated ? "arrow.clockwise" : "bolt.shield.fill")
                            .font(.system(size: 10.5, weight: .semibold))
                    }
                    Text(
                        viewModel.isUpdatingPasswordlessHelper
                            ? "Setting up…"
                            : (isOutdated ? "Refresh Helper (1-Time)" : "Enable Passwordless Mode (1-Time)")
                    )
                    .font(.system(size: 11, weight: .semibold))
                    .lineLimit(1)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
                .background(ShearTheme.ember)
                .foregroundStyle(ShearTheme.ink)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(viewModel.isUpdatingPasswordlessHelper)
        }
        .padding(10)
        .background(ShearTheme.surfaceElevated)
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(ShearTheme.ember.opacity(0.40), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private func updateAvailableInlineBanner(_ update: AvailableUpdate) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.down.circle.fill")
                .foregroundStyle(ShearTheme.ember)
            VStack(alignment: .leading, spacing: 1) {
                Text("Update \(update.tagName) available")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(ShearTheme.paper)
                    .lineLimit(1)
                Text("SHA-256 verified \(viewModel.updateChannel.displayName) release")
                    .font(.system(size: 10.2))
                    .foregroundStyle(ShearTheme.silver)
                    .lineLimit(1)
            }
            Spacer(minLength: 6)
            Button {
                activeTab = .settings
            } label: {
                Text("Update")
                    .font(.system(size: 11, weight: .semibold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(ShearTheme.ember)
                    .foregroundStyle(ShearTheme.ink)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .fixedSize()
        }
        .padding(8)
        .background(ShearTheme.ember.opacity(0.14))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(ShearTheme.ember.opacity(0.45), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func inlineUpdateProgressBanner(
        version: String,
        fraction: Double,
        percentInt: Int,
        detail: String
    ) -> some View {
        let clamped = min(1.0, max(0.0, fraction))
        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("Updating to \(version)")
                    .font(.system(size: 11.2, weight: .semibold))
                    .foregroundStyle(ShearTheme.paper)
                Spacer()
                Text("\(percentInt)%")
                    .font(.system(size: 11.2, weight: .semibold, design: .monospaced))
                    .foregroundStyle(ShearTheme.reversedEmber)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                        .fill(ShearTheme.graphite)
                    RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                        .fill(ShearTheme.ember)
                        .frame(width: max(6, geo.size.width * clamped))
                        .animation(.easeOut(duration: 0.15), value: clamped)
                }
            }
            .frame(height: 6)
            Text(detail)
                .font(.system(size: 10.2))
                .foregroundStyle(ShearTheme.silver)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(8)
        .background(ShearTheme.ember.opacity(0.12))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(ShearTheme.ember.opacity(0.45), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private var quitConfirmationCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(ShearTheme.ember)
                Text("Active Read/Write Drive(s) Mounted")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(ShearTheme.paper)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("Switching back to Read-Only flushes all writes cleanly before quitting UnboundFS.")
                .font(.system(size: 10.8))
                .foregroundStyle(ShearTheme.silver)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 6) {
                Button {
                    viewModel.pendingQuitConfirmation = false
                } label: {
                    Text("Cancel")
                        .font(.system(size: 11, weight: .medium))
                        .lineLimit(1)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(ShearTheme.graphite)
                        .foregroundStyle(ShearTheme.paper)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Button {
                    viewModel.switchAllToReadOnlyAndQuit()
                } label: {
                    Text("Disable R/W & Quit")
                        .font(.system(size: 11, weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.88)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .padding(.horizontal, 8)
                        .background(ShearTheme.ember)
                        .foregroundStyle(ShearTheme.ink)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Button {
                    viewModel.forceQuitKeepingMounts()
                } label: {
                    Text("Quit Anyway")
                        .font(.system(size: 11, weight: .medium))
                        .lineLimit(1)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(ShearTheme.graphite)
                        .foregroundStyle(ShearTheme.steel)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(10)
        .background(ShearTheme.ember.opacity(0.14))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(ShearTheme.ember.opacity(0.55), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    // MARK: - Explicit Read/Write Opt-In Confirmation

    private func readWriteConfirmationCard(for drive: DetectedDrive) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.shield.fill")
                    .foregroundStyle(ShearTheme.ember)
                Text("Enable Read/Write on \(drive.volumeName)?")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(ShearTheme.paper)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Text("UnboundFS will first inspect /dev/r\(drive.id) strictly read-only (blocking dirty volumes, Windows Fast Startup, or BitLocker) and remount via OpenMacFUSE + ntfs-3g. Always back up important data before writing.")
                .font(.system(size: 11))
                .foregroundStyle(ShearTheme.silver)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Button {
                    viewModel.pendingReadWriteConfirmationDrive = nil
                } label: {
                    Text("Cancel")
                        .font(.system(size: 11.5, weight: .medium))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(ShearTheme.graphite)
                        .foregroundStyle(ShearTheme.paper)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Button {
                    viewModel.confirmEnableReadWrite(drive)
                } label: {
                    Text("Inspect & Enable R/W")
                        .font(.system(size: 11.5, weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.88)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(ShearTheme.ember)
                        .foregroundStyle(ShearTheme.ink)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(10)
        .background(ShearTheme.ember.opacity(0.14))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(ShearTheme.ember.opacity(0.55), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private func journalRecoveryConfirmationCard(for drive: DetectedDrive) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "arrow.clockwise.circle.fill")
                    .foregroundStyle(ShearTheme.ember)
                Text("Recover Windows USB Journal on \(drive.volumeName)?")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(ShearTheme.paper)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Text("This drive has an unclosed v1.1 $LogFile (common when unplugged from Windows using Quick Removal). No dirty flag, Windows Fast Startup, or BitLocker was found. Confirm to let ntfs-3g recover the v1.1 journal and mount Read/Write — or cancel and safely eject it on Windows first.")
                .font(.system(size: 10.8))
                .foregroundStyle(ShearTheme.silver)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Button {
                    viewModel.pendingJournalRecoveryDrive = nil
                } label: {
                    Text("Keep Read-Only")
                        .font(.system(size: 11.2, weight: .medium))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(ShearTheme.graphite)
                        .foregroundStyle(ShearTheme.paper)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Button {
                    viewModel.confirmRecoverAndEnableReadWrite(drive)
                } label: {
                    Text("Recover & Enable R/W")
                        .font(.system(size: 11.2, weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.88)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(ShearTheme.ember)
                        .foregroundStyle(ShearTheme.ink)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(10)
        .background(ShearTheme.ember.opacity(0.14))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(ShearTheme.ember.opacity(0.55), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    // MARK: - Open-File Blocker Card

    private func blockingProcessesCard(for alert: VolumeBlockerAlert) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "hand.raised.fill")
                    .font(.system(size: 12.5))
                    .foregroundStyle(ShearTheme.ember)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Cannot \(alert.action.actionLabel) \(alert.drive.volumeName)")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(ShearTheme.paper)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("macOS blocked unmounting because these app(s) still have files open on the drive:")
                        .font(.system(size: 10.5))
                        .foregroundStyle(ShearTheme.silver)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                Button {
                    viewModel.dismissBlockingProcessesAlert()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(ShearTheme.steel)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            VStack(alignment: .leading, spacing: 6) {
                ForEach(alert.processes.prefix(6)) { proc in
                    HStack(alignment: .top, spacing: 6) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 5) {
                                Text(proc.displayName)
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(ShearTheme.paper)
                                    .lineLimit(1)
                                Text("PID \(proc.pid) · \(proc.openFileCount) open")
                                    .font(.system(size: 9.8, design: .monospaced))
                                    .foregroundStyle(ShearTheme.steel)
                                    .lineLimit(1)
                            }
                            if let firstPath = proc.samplePaths.first {
                                Text(firstPath)
                                    .font(.system(size: 9.8, design: .monospaced))
                                    .foregroundStyle(ShearTheme.silver)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                        }

                        Spacer(minLength: 6)

                        if viewModel.canGracefullyTerminate(pid: proc.pid) {
                            Button {
                                viewModel.terminateBlockingApp(pid: proc.pid)
                            } label: {
                                Text("Quit App")
                                    .font(.system(size: 10.2, weight: .medium))
                                    .lineLimit(1)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(ShearTheme.graphite)
                                    .foregroundStyle(ShearTheme.paper)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                                            .stroke(ShearTheme.controlStroke, lineWidth: 1)
                                    )
                                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .fixedSize()
                            .help("Ask \(proc.displayName) to quit cleanly (prompts to save unsaved files)")
                        }
                    }
                    .padding(.vertical, 4)
                    .padding(.horizontal, 7)
                    .background(ShearTheme.surfaceElevated.opacity(0.85))
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
            }

            HStack(spacing: 8) {
                Button {
                    viewModel.dismissBlockingProcessesAlert()
                } label: {
                    Text("Dismiss")
                        .font(.system(size: 11.2, weight: .medium))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(ShearTheme.graphite)
                        .foregroundStyle(ShearTheme.paper)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Button {
                    viewModel.retryBlockedAction()
                } label: {
                    Label("Retry \(alert.action.actionLabel)", systemImage: "arrow.clockwise")
                        .font(.system(size: 11.2, weight: .semibold))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(ShearTheme.ember)
                        .foregroundStyle(ShearTheme.ink)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(10)
        .background(ShearTheme.ember.opacity(0.14))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(ShearTheme.ember.opacity(0.55), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    // MARK: - Multi-Drive Bulk Action Bar

    private var bulkActionsBar: some View {
        let rwCount = viewModel.managedReadWriteMounts.count
        let isBusy = (viewModel.busyDriveID != nil || viewModel.isPerformingBulkAction)

        return HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 1) {
                Text("\(viewModel.drives.count) NTFS Volumes")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(ShearTheme.paper)
                Text(rwCount == 0 ? "All Read-Only" : "\(rwCount) Read/Write active")
                    .font(.system(size: 9.8))
                    .foregroundStyle(rwCount > 0 ? ShearTheme.reversedEmber : ShearTheme.steel)
            }

            Spacer(minLength: 6)

            if rwCount > 0 && viewModel.isPrivilegedHelperAvailable {
                Button {
                    viewModel.disableAllReadWriteMounts()
                } label: {
                    Label("Disable All R/W", systemImage: "lock.fill")
                        .font(.system(size: 10.5, weight: .medium))
                        .lineLimit(1)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(ShearTheme.graphite)
                        .foregroundStyle(ShearTheme.paper)
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .stroke(ShearTheme.controlStroke, lineWidth: 1)
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isBusy)
                .fixedSize()
            }

            Button {
                viewModel.ejectAllDrives()
            } label: {
                Label(viewModel.isPerformingBulkAction ? "Working…" : "Eject All", systemImage: "eject.fill")
                    .font(.system(size: 10.5, weight: .semibold))
                    .lineLimit(1)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(ShearTheme.graphite)
                    .foregroundStyle(ShearTheme.silver)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke(ShearTheme.controlStroke, lineWidth: 1)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isBusy)
            .fixedSize()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(ShearTheme.surfaceElevated)
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(ShearTheme.cardStroke, lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    // MARK: - Empty State

    private var emptyDrivesCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "externaldrive.badge.checkmark")
                    .font(.system(size: 16))
                    .foregroundStyle(ShearTheme.steel)
                Text("No External NTFS Drives Detected")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(ShearTheme.paper)
            }
            Text("Connect a Windows NTFS USB drive or external SSD to inspect safety state, mount Read/Write on demand, browse in Finder, and safely eject.")
                .font(.system(size: 11.5))
                .foregroundStyle(ShearTheme.steel)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ShearTheme.surfaceElevated)
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(ShearTheme.cardStroke, lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    // MARK: - Drive Card

    private func driveCard(_ drive: DetectedDrive) -> some View {
        let managedRW = viewModel.activeReadWriteMount(for: drive)
        let effectiveReport = viewModel.effectiveSafetyReport(for: drive)
        let summary: DriveDiagnosticsSummary = {
            if let report = effectiveReport {
                return DriveDiagnosticsPresenter.summarize(report: report)
            }
            return DriveDiagnosticsPresenter.summarize(drive: drive)
        }()
        let isBusy = (viewModel.busyDriveID == drive.id || viewModel.isPerformingBulkAction)
        let hasMountPoint = (viewModel.effectiveMountPoint(for: drive) != nil)
        let isDetailsExpanded = expandedDriveDetailsIDs.contains(drive.id)

        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(drive.volumeName)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(ShearTheme.paper)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Text("/dev/\(drive.id) · NTFS · \(managedRW != nil ? "Read/Write" : (drive.isMounted ? "Read-Only (macOS)" : "Unmounted"))")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(managedRW != nil ? ShearTheme.reversedEmber : ShearTheme.steel)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }

                Spacer(minLength: 6)

                if managedRW != nil {
                    Text("Read/Write Active")
                        .font(.system(size: 10, weight: .semibold))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(ShearTheme.ember.opacity(0.22))
                        .foregroundStyle(ShearTheme.reversedEmber)
                        .clipShape(Capsule())
                } else {
                    safetyBadgePill(summary)
                }
            }

            if let total = drive.totalBytes, total > 0 {
                capacityBar(totalBytes: total, availableBytes: drive.availableBytes)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(managedRW != nil ? "Mounted Read/Write via OpenMacFUSE + ntfs-3g" : summary.headline)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(ShearTheme.silver)
                    .fixedSize(horizontal: false, vertical: true)
                Text(managedRW != nil
                     ? "Path: \(managedRW!.mountPoint). Always click Eject or Disable R/W before unplugging."
                     : summary.detail)
                    .font(.system(size: 11))
                    .foregroundStyle(ShearTheme.steel)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                if hasMountPoint {
                    Button {
                        viewModel.openInFinder(drive)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "folder")
                            Text("Finder")
                        }
                        .font(.system(size: 11.3, weight: .medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .padding(.horizontal, 6)
                        .background(ShearTheme.graphite)
                        .foregroundStyle(ShearTheme.paper)
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .stroke(ShearTheme.controlStroke, lineWidth: 1)
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(isBusy)
                }

                if managedRW != nil {
                    Button {
                        viewModel.switchToReadOnly(drive)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "lock.fill")
                            Text("Disable R/W")
                        }
                        .font(.system(size: 11.3, weight: .medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .padding(.horizontal, 6)
                        .background(ShearTheme.graphite)
                        .foregroundStyle(ShearTheme.paper)
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .stroke(ShearTheme.controlStroke, lineWidth: 1)
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(isBusy)
                    .help("Flush writes and switch this drive safely back to Read-Only")
                } else if viewModel.isPrivilegedHelperAvailable {
                    Button {
                        viewModel.requestEnableReadWrite(drive)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "pencil.line")
                            Text(isBusy ? "Working…" : "Enable R/W")
                        }
                        .font(.system(size: 11.3, weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .padding(.horizontal, 6)
                        .background(ShearTheme.ember.opacity(isBusy ? 0.45 : 0.92))
                        .foregroundStyle(ShearTheme.ink)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(isBusy)
                }

                Button {
                    viewModel.safeEject(drive)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "eject.fill")
                        Text(isBusy ? "…" : "Eject")
                    }
                    .font(.system(size: 11.3, weight: .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .padding(.horizontal, 6)
                    .background(ShearTheme.graphite)
                    .foregroundStyle(ShearTheme.silver)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke(ShearTheme.controlStroke, lineWidth: 1)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isBusy)
            }

            if let report = effectiveReport,
               report.reasons.contains(where: { $0.code == .fullDiskAccessRequired }) {
                Button {
                    viewModel.openFullDiskAccessSettings()
                } label: {
                    Label("Open Full Disk Access Settings", systemImage: "lock.open.display")
                        .font(.system(size: 11, weight: .semibold))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(ShearTheme.ember)
                        .foregroundStyle(ShearTheme.ink)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else if managedRW == nil,
                      let report = effectiveReport,
                      report.isRecoverableV1JournalOnly,
                      viewModel.isPrivilegedHelperAvailable {
                Button {
                    viewModel.requestRecoverAndEnableReadWrite(drive)
                } label: {
                    Label("Recover v1.1 Journal & Enable R/W", systemImage: "arrow.clockwise.circle.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(ShearTheme.ember)
                        .foregroundStyle(ShearTheme.ink)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isBusy)
            } else if managedRW == nil && effectiveReport == nil && viewModel.isPrivilegedHelperAvailable {
                Button {
                    viewModel.inspectPhysicalDrive(drive)
                } label: {
                    Text("Run Read-Only Safety Inspection…")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(ShearTheme.steel)
                        .padding(.vertical, 2)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isBusy)
            }

            if viewModel.isPrivilegedHelperAvailable {
                Divider()
                    .overlay(ShearTheme.cardStroke)

                Toggle(isOn: Binding(
                    get: { viewModel.isAutoMountRemembered(drive) },
                    set: { viewModel.setAutoMountRemembered($0, for: drive) }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Auto-enable R/W when plugged in")
                            .font(.system(size: 10.8, weight: .medium))
                            .foregroundStyle(ShearTheme.silver)
                        if viewModel.isAutoMountRemembered(drive) && viewModel.passwordlessStatus != .installedAndCurrent {
                            Text("Enable Passwordless Mode in Settings for zero-click auto-mount.")
                                .font(.system(size: 9.8))
                                .foregroundStyle(ShearTheme.steel)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .toggleStyle(ShearEmberToggleStyle())
            }

            Divider()
                .overlay(ShearTheme.cardStroke)

            Button {
                withAnimation(.easeInOut(duration: 0.16)) {
                    if isDetailsExpanded {
                        expandedDriveDetailsIDs.remove(drive.id)
                    } else {
                        expandedDriveDetailsIDs.insert(drive.id)
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "checklist")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(ShearTheme.ember)
                    Text("Details & Tools")
                        .font(.system(size: 10.8, weight: .medium))
                        .foregroundStyle(ShearTheme.silver)
                    Spacer()
                    Image(systemName: isDetailsExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(ShearTheme.steel)
                }
                .padding(.vertical, 2)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isDetailsExpanded {
                driveDetailsDrawer(
                    drive: drive,
                    managedRW: managedRW,
                    report: effectiveReport,
                    isBusy: isBusy
                )
            }
        }
        .padding(12)
        .background(ShearTheme.surfaceElevated)
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(managedRW != nil ? ShearTheme.ember.opacity(0.45) : ShearTheme.cardStroke, lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private enum SafetyGateStatus {
        case pass(String)
        case warning(String)
        case fail(String)
        case neutral(String)
    }

    private struct SafetyGateItem: Identifiable {
        let id: String
        let title: String
        let status: SafetyGateStatus
    }

    private func buildSafetyGates(for report: VolumeSafetyReport) -> [SafetyGateItem] {
        let codes = Set(report.reasons.map(\.code))
        let meta = report.metadata

        let bitLocker: SafetyGateStatus = codes.contains(.bitLockerEncrypted)
            ? .fail("Encrypted (-FVE-FS-)")
            : .pass("Not encrypted")

        let bootSector: SafetyGateStatus = {
            if codes.contains(.notNTFSVolume) || codes.contains(.invalidBootSector) || codes.contains(.truncatedImage) || codes.contains(.imageUnreadable) {
                return .fail("Invalid header")
            }
            return report.filesystem == .ntfs ? .pass("Valid NTFS") : .neutral("Unknown")
        }()

        let mftCheck: SafetyGateStatus = {
            if codes.contains(.corruptedMetadata) || codes.contains(.outOfBoundsMetadata) {
                return .fail("Corrupted / OOB")
            }
            return meta != nil ? .pass("Verified") : .neutral("Not read")
        }()

        let dirtyBit: SafetyGateStatus = {
            if codes.contains(.dirtyVolume) {
                return .fail("Dirty flag set")
            }
            if codes.contains(.volumeUpgradePending) {
                return .fail("Upgrade pending")
            }
            if let flags = meta?.volumeFlags {
                return .pass(String(format: "Clean (0x%04X)", flags))
            }
            return .neutral("Not read")
        }()

        let logFile: SafetyGateStatus = {
            if codes.contains(.recoverableJournalV1) {
                return .warning("Unclosed v1.1")
            }
            if codes.contains(.uncleanJournal) {
                return .fail("Unclean / v2.0")
            }
            switch meta?.journalState {
            case .clean: return .pass("Clean")
            case .uninitialized: return .pass("Fresh / Empty")
            case .unclean: return .fail("Unclean")
            case .unreadable, .none: return .neutral("Not read")
            }
        }()

        let fastStartup: SafetyGateStatus = {
            if codes.contains(.windowsHibernated) {
                return .fail("Active hiberfil.sys")
            }
            switch meta?.hibernationState {
            case .notPresent: return .pass("No hiberfil.sys")
            case .inactive: return .pass("Inactive")
            case .active: return .fail("Active")
            case .unreadable, .none: return .neutral("Not read")
            }
        }()

        return [
            SafetyGateItem(id: "boot", title: "Boot Sector", status: bootSector),
            SafetyGateItem(id: "mft", title: "$MFT Metadata", status: mftCheck),
            SafetyGateItem(id: "dirty", title: "$Volume Dirty Bit", status: dirtyBit),
            SafetyGateItem(id: "journal", title: "$LogFile Journal", status: logFile),
            SafetyGateItem(id: "hiber", title: "Fast Startup", status: fastStartup),
            SafetyGateItem(id: "bitlocker", title: "BitLocker", status: bitLocker)
        ]
    }

    @ViewBuilder
    private func driveDetailsDrawer(
        drive: DetectedDrive,
        managedRW: ManagedReadWriteMount?,
        report: VolumeSafetyReport?,
        isBusy: Bool
    ) -> some View {
        let mountPath = viewModel.effectiveMountPoint(for: drive)

        VStack(alignment: .leading, spacing: 8) {
            if let report {
                VStack(alignment: .leading, spacing: 4) {
                    Text("6-Gate Read-Only Safety Checklist")
                        .font(.system(size: 10.2, weight: .semibold))
                        .foregroundStyle(ShearTheme.silver)

                    ForEach(buildSafetyGates(for: report)) { gate in
                        HStack(spacing: 6) {
                            safetyGateIcon(gate.status)
                            Text(gate.title)
                                .font(.system(size: 10.2))
                                .foregroundStyle(ShearTheme.silver)
                            Spacer(minLength: 6)
                            Text(safetyGateLabel(gate.status))
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(safetyGateColor(gate.status))
                                .lineLimit(1)
                        }
                    }
                }

                if let meta = report.metadata {
                    Divider()
                        .overlay(ShearTheme.cardStroke)

                    VStack(alignment: .leading, spacing: 2.5) {
                        Text("NTFS Volume Metadata")
                            .font(.system(size: 10.2, weight: .semibold))
                            .foregroundStyle(ShearTheme.silver)
                        Text("NTFS \(meta.ntfsVersion ?? "?") · Cluster \(meta.clusterSize) B · Sector \(meta.bytesPerSector) B · MFT \(meta.mftRecordSize) B")
                            .font(.system(size: 9.8, design: .monospaced))
                            .foregroundStyle(ShearTheme.steel)
                            .fixedSize(horizontal: false, vertical: true)
                        if let serial = meta.volumeSerialHex {
                            Text("Serial: \(serial) · Whole disk: /dev/\(drive.wholeDiskBSDName)")
                                .font(.system(size: 9.8, design: .monospaced))
                                .foregroundStyle(ShearTheme.steel)
                                .lineLimit(1)
                        }
                    }
                }
            } else {
                Text("Safety checklist populates after running Read-Only Inspection or enabling R/W.")
                    .font(.system(size: 10.2))
                    .foregroundStyle(ShearTheme.steel)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()
                .overlay(ShearTheme.cardStroke)

            VStack(spacing: 6) {
                if managedRW != nil {
                    Button {
                        viewModel.cleanMacOSJunk(for: drive)
                    } label: {
                        Label("Clean macOS Junk (.DS_Store & ._*)", systemImage: "sparkles")
                            .font(.system(size: 10.6, weight: .medium))
                            .lineLimit(1)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 5.5)
                            .padding(.horizontal, 8)
                            .background(ShearTheme.graphite)
                            .foregroundStyle(ShearTheme.paper)
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .stroke(ShearTheme.controlStroke, lineWidth: 1)
                            )
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(isBusy)
                    .help("Remove .DS_Store, AppleDouble ._* sidecars, and root macOS junk directories")
                } else if viewModel.isPrivilegedHelperAvailable {
                    Button {
                        viewModel.inspectPhysicalDrive(drive)
                    } label: {
                        Label("Run Read-Only Safety Inspection", systemImage: "magnifyingglass")
                            .font(.system(size: 10.6, weight: .medium))
                            .lineLimit(1)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 5.5)
                            .padding(.horizontal, 8)
                            .background(ShearTheme.graphite)
                            .foregroundStyle(ShearTheme.paper)
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .stroke(ShearTheme.controlStroke, lineWidth: 1)
                            )
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(isBusy)
                }

                HStack(spacing: 6) {
                    if let mountPath {
                        Button {
                            viewModel.copyPathToClipboard(mountPath)
                        } label: {
                            Label("Copy Path", systemImage: "link")
                                .font(.system(size: 10.4, weight: .medium))
                                .lineLimit(1)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 5.5)
                                .padding(.horizontal, 8)
                                .background(ShearTheme.graphite)
                                .foregroundStyle(ShearTheme.paper)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .stroke(ShearTheme.controlStroke, lineWidth: 1)
                                )
                                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }

                    Button {
                        viewModel.copyDriveSafetyReportToClipboard(for: drive)
                    } label: {
                        Label("Copy Safety Report", systemImage: "doc.on.doc")
                            .font(.system(size: 10.4, weight: .medium))
                            .lineLimit(1)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 5.5)
                            .padding(.horizontal, 8)
                            .background(ShearTheme.graphite)
                            .foregroundStyle(ShearTheme.paper)
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .stroke(ShearTheme.controlStroke, lineWidth: 1)
                            )
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(8)
        .background(ShearTheme.ink.opacity(0.45))
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .stroke(ShearTheme.cardStroke, lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
    }

    @ViewBuilder
    private func safetyGateIcon(_ status: SafetyGateStatus) -> some View {
        switch status {
        case .pass:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 10))
                .foregroundStyle(ShearTheme.statusGreen)
        case .warning:
            Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: 10))
                .foregroundStyle(ShearTheme.reversedEmber)
        case .fail:
            Image(systemName: "xmark.octagon.fill")
                .font(.system(size: 10))
                .foregroundStyle(Color.red)
        case .neutral:
            Image(systemName: "minus.circle")
                .font(.system(size: 10))
                .foregroundStyle(ShearTheme.steel)
        }
    }

    private func safetyGateLabel(_ status: SafetyGateStatus) -> String {
        switch status {
        case .pass(let text), .warning(let text), .fail(let text), .neutral(let text):
            return text
        }
    }

    private func safetyGateColor(_ status: SafetyGateStatus) -> Color {
        switch status {
        case .pass: return ShearTheme.statusGreen
        case .warning: return ShearTheme.reversedEmber
        case .fail: return Color.red
        case .neutral: return ShearTheme.steel
        }
    }

    private func capacityBar(totalBytes: UInt64, availableBytes: UInt64?) -> some View {
        let usedBytes: UInt64 = {
            guard let avail = availableBytes, avail <= totalBytes else { return 0 }
            return totalBytes - avail
        }()
        let ratio = totalBytes > 0 ? min(1.0, max(0.0, Double(usedBytes) / Double(totalBytes))) : 0.0

        return VStack(alignment: .leading, spacing: 4) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(ShearTheme.graphite)
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(ShearTheme.ember)
                        .frame(width: max(4, geo.size.width * ratio))
                }
            }
            .frame(height: 5)

            HStack {
                if let avail = availableBytes {
                    Text("\(DriveDiagnosticsPresenter.formatByteCount(avail)) available")
                } else {
                    Text("Capacity")
                }
                Spacer()
                Text(DriveDiagnosticsPresenter.formatByteCount(totalBytes))
            }
            .font(.system(size: 10.5))
            .foregroundStyle(ShearTheme.steel)
        }
    }

    private func safetyBadgePill(_ summary: DriveDiagnosticsSummary) -> some View {
        let tint: Color = {
            switch summary.badge {
            case .readyReadOnly:
                return ShearTheme.statusGreen
            case .protectedReadOnly:
                return ShearTheme.reversedEmber
            case .refusedEncrypted:
                return Color.red
            case .needsElevationToInspect, .unknown:
                return ShearTheme.steel
            }
        }()

        return Text(summary.badgeTitle)
            .font(.system(size: 10, weight: .semibold))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(tint.opacity(0.18))
            .foregroundStyle(tint == ShearTheme.steel ? ShearTheme.silver : tint)
            .clipShape(Capsule())
    }

    // MARK: - Disposable Image Inspector

    private var disposableInspectorSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("Disposable NTFS Image Inspector")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(ShearTheme.silver)
                    .lineLimit(1)
                Spacer(minLength: 6)
                Button {
                    viewModel.pickAndInspectDisposableImage()
                } label: {
                    Text("Inspect Image…")
                        .font(.system(size: 11, weight: .medium))
                        .lineLimit(1)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(ShearTheme.graphite)
                        .foregroundStyle(ShearTheme.paper)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .fixedSize()
            }

            if let report = viewModel.inspectedImageReport {
                let summary = DriveDiagnosticsPresenter.summarize(report: report)
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Text(URL(fileURLWithPath: report.targetPath).lastPathComponent)
                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 6)
                        safetyBadgePill(summary)
                        Button {
                            viewModel.clearInspectedImage()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(ShearTheme.steel)
                                .frame(width: 20, height: 20)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }

                    Text(summary.headline)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(ShearTheme.silver)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(summary.detail)
                        .font(.system(size: 11))
                        .foregroundStyle(ShearTheme.steel)
                        .fixedSize(horizontal: false, vertical: true)

                    if let meta = report.metadata {
                        Text("Cluster: \(meta.clusterSize) B · Journal: \(meta.journalState.rawValue) · Hibernation: \(meta.hibernationState.rawValue)")
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(ShearTheme.steel)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(10)
                .background(ShearTheme.surfaceElevated)
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(ShearTheme.cardStroke, lineWidth: 1)
                )
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
        .padding(.top, 2)
    }

    // MARK: - Banners & Footer

    private func bannerView(
        text: String,
        isError: Bool,
        showFullDiskAccessButton: Bool = false,
        onDismiss: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: isError ? "exclamationmark.triangle.fill" : "info.circle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(isError ? ShearTheme.ember : ShearTheme.silver)
                    .padding(.top, 1)
                Text(text)
                    .font(.system(size: 11))
                    .foregroundStyle(ShearTheme.paper)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(ShearTheme.steel)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            if showFullDiskAccessButton {
                Button {
                    viewModel.openFullDiskAccessSettings()
                } label: {
                    Label("Open Full Disk Access Settings", systemImage: "lock.open.display")
                        .font(.system(size: 11, weight: .semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(ShearTheme.ember)
                        .foregroundStyle(ShearTheme.ink)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(9)
        .background((isError ? ShearTheme.ember : ShearTheme.graphite).opacity(isError ? 0.18 : 0.9))
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
    }

    private var footerView: some View {
        HStack {
            Text("Storage without boundaries · GPL-2.0-or-later")
                .font(.system(size: 10.5))
                .foregroundStyle(ShearTheme.steel)
                .lineLimit(1)
            Spacer(minLength: 8)
            Button {
                activeTab = .drives
                viewModel.requestQuit()
            } label: {
                Text("Quit")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(ShearTheme.silver)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }
}
#endif
