// SPDX-License-Identifier: GPL-2.0-or-later

#if os(macOS)
import AppKit
import OpenMacFUSEBackend
import SwiftUI
import UnboundFSCore
import UnboundFSDriveMonitor

/// Settings, Appearance & App Icon, In-App Updates (Stable / Beta channels), Launch at Login, Passwordless Mode, and 1-Click Diagnostics panel.
struct SettingsAndDiagnosticsView: View {
    @ObservedObject var viewModel: UnboundFSAppViewModel
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Settings & Updates")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(ShearTheme.paper)
                Spacer()
                Button {
                    onClose()
                } label: {
                    Text("Back")
                        .font(.system(size: 11, weight: .medium))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(ShearTheme.graphite)
                        .foregroundStyle(ShearTheme.paper)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            appearanceCard
            updatesCard
            generalSettingsCard
            passwordlessModeCard
            persistentSigningCard
            diagnosticsCard
        }
    }

    // MARK: - Appearance & App Icon Card

    private var appearanceCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                HStack(spacing: 6) {
                    Image(systemName: "paintbrush.fill")
                        .font(.system(size: 12.2))
                        .foregroundStyle(ShearTheme.ember)
                    Text("Appearance & App Icon")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(ShearTheme.paper)
                }
                Spacer()
                Text(viewModel.resolvedAppIconVariant == .dark ? "Dark Icon" : "Light Icon")
                    .font(.system(size: 10, weight: .semibold))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .foregroundStyle(ShearTheme.silver)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(ShearTheme.graphite)
                    .overlay(
                        Capsule()
                            .stroke(ShearTheme.cardStroke, lineWidth: 1)
                    )
                    .clipShape(Capsule())
            }

            HStack {
                Text("Theme")
                    .font(.system(size: 11))
                    .foregroundStyle(ShearTheme.silver)
                Spacer()
                appearanceSelectorMenu
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("macOS App Icon")
                        .font(.system(size: 11))
                        .foregroundStyle(ShearTheme.silver)
                    Spacer()
                    Text(viewModel.appIconChoice == .matchTheme ? "Linked to theme" : "Custom icon")
                        .font(.system(size: 10.2))
                        .foregroundStyle(ShearTheme.steel)
                }

                HStack(spacing: 8) {
                    appIconTile(
                        choice: .matchTheme,
                        title: "Auto",
                        previewVariant: viewModel.resolvedAppIconVariant
                    )
                    appIconTile(
                        choice: .light,
                        title: "Light",
                        previewVariant: .light
                    )
                    appIconTile(
                        choice: .dark,
                        title: "Dark",
                        previewVariant: .dark
                    )
                }
            }

            if viewModel.isUpdatingAppIcon {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.small)
                        .scaleEffect(0.7)
                    Text("Updating macOS .app icon…")
                        .font(.system(size: 10.4))
                        .foregroundStyle(ShearTheme.silver)
                }
            }

            Text(
                viewModel.persistentSigningStatus.isActive
                    ? "Updates both the UnboundFS interface and the macOS .app icon in Finder & Applications without resetting Full Disk Access."
                    : "Theme updates instantly. Enable Persistent App Identity below to also switch the Finder & Applications .app icon without resetting Full Disk Access."
            )
            .font(.system(size: 10.2))
            .foregroundStyle(ShearTheme.steel)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ShearTheme.surfaceElevated)
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(ShearTheme.cardStroke, lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private var appearanceSelectorMenu: some View {
        HStack(spacing: 3) {
            ForEach(AppAppearanceMode.allCases) { mode in
                let isSelected = (mode == viewModel.appearanceMode)
                Button {
                    if !isSelected {
                        withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) {
                            viewModel.setAppearanceMode(mode)
                        }
                    }
                } label: {
                    Text(mode.displayName)
                        .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? ShearTheme.ink : ShearTheme.silver)
                        .frame(width: 58, height: 22)
                        .background(
                            RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                                .fill(isSelected ? ShearTheme.ember : Color.clear)
                        )
                        .shadow(
                            color: isSelected ? ShearTheme.ember.opacity(0.28) : .clear,
                            radius: 3,
                            y: 1
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(ShearTheme.graphite)
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(ShearTheme.controlStroke, lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func appIconTile(
        choice: AppIconChoice,
        title: String,
        previewVariant: AppIconManager.ResolvedVariant
    ) -> some View {
        let isSelected = (viewModel.appIconChoice == choice)
        return Button {
            if !isSelected {
                withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) {
                    viewModel.setAppIconChoice(choice)
                }
            }
        } label: {
            VStack(spacing: 5) {
                ZStack(alignment: .bottomTrailing) {
                    if let iconImage = AppIconManager.loadBundledIcon(variant: previewVariant) {
                        Image(nsImage: iconImage)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 34, height: 34)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    } else {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(previewVariant == .dark ? Color(red: 0.08, green: 0.09, blue: 0.11) : Color(red: 0.94, green: 0.95, blue: 0.97))
                            .frame(width: 34, height: 34)
                            .overlay(
                                Image(systemName: previewVariant == .dark ? "moon.fill" : "sun.max.fill")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(ShearTheme.ember)
                            )
                    }

                    if choice == .matchTheme {
                        Image(systemName: "circle.lefthalf.filled")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(ShearTheme.pureWhite)
                            .padding(2.5)
                            .background(ShearTheme.ember)
                            .clipShape(Circle())
                            .offset(x: 3, y: 3)
                    }
                }

                Text(title)
                    .font(.system(size: 10.6, weight: isSelected ? .semibold : .medium))
                    .lineLimit(1)
                    .foregroundStyle(isSelected ? ShearTheme.reversedEmber : ShearTheme.silver)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 7)
            .padding(.horizontal, 6)
            .background(isSelected ? ShearTheme.ember.opacity(0.14) : ShearTheme.graphite)
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(isSelected ? ShearTheme.ember : ShearTheme.controlStroke, lineWidth: isSelected ? 1.4 : 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - In-App Updates Card

    private var updatesCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.system(size: 12.5))
                        .foregroundStyle(ShearTheme.ember)
                    Text("In-App Updates")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(ShearTheme.paper)
                }
                Spacer()
                Text("v\(InAppUpdater.currentAppVersionString)")
                    .font(.system(size: 10.2, weight: .medium, design: .monospaced))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .foregroundStyle(ShearTheme.silver)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(ShearTheme.graphite)
                    .overlay(
                        Capsule()
                            .stroke(ShearTheme.cardStroke, lineWidth: 1)
                    )
                    .clipShape(Capsule())
            }

            HStack {
                Text("Channel")
                    .font(.system(size: 11))
                    .foregroundStyle(ShearTheme.silver)
                Spacer()
                channelSelectorMenu
            }

            Toggle(isOn: Binding(
                get: { viewModel.checkUpdatesOnLaunch },
                set: { viewModel.setCheckUpdatesOnLaunch($0) }
            )) {
                Text("Check for updates on launch")
                    .font(.system(size: 11))
                    .foregroundStyle(ShearTheme.silver)
            }
            .toggleStyle(ShearEmberToggleStyle())

            updateStatusContent

            Button {
                viewModel.checkForUpdates(manual: true)
            } label: {
                HStack(spacing: 6) {
                    if case .checking = viewModel.updateState {
                        ProgressView()
                            .controlSize(.small)
                            .scaleEffect(0.7)
                    }
                    Text(isCheckingUpdates ? "Checking GitHub Releases…" : "Check for Updates Now")
                        .font(.system(size: 11.5, weight: .medium))
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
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
            .disabled(isUpdateBusy)
        }
        .padding(10)
        .background(ShearTheme.surfaceElevated)
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(ShearTheme.cardStroke, lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private var channelSelectorMenu: some View {
        HStack(spacing: 3) {
            ForEach(UpdateChannel.allCases, id: \.self) { channel in
                let isSelected = (channel == viewModel.updateChannel)
                Button {
                    if !isSelected {
                        withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) {
                            viewModel.setUpdateChannel(channel)
                        }
                    }
                } label: {
                    Text(channel == .stable ? "Stable" : "Beta")
                        .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? ShearTheme.ink : ShearTheme.silver)
                        .frame(width: 68, height: 22)
                        .background(
                            RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                                .fill(isSelected ? ShearTheme.ember : Color.clear)
                        )
                        .shadow(
                            color: isSelected ? ShearTheme.ember.opacity(0.28) : .clear,
                            radius: 3,
                            y: 1
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isUpdateBusy)
            }
        }
        .padding(3)
        .background(ShearTheme.graphite)
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(ShearTheme.controlStroke, lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    @ViewBuilder
    private var updateStatusContent: some View {
        switch viewModel.updateState {
        case .idle:
            EmptyView()

        case .checking:
            Text("Contacting GitHub Releases (\(viewModel.updateChannel.displayName))…")
                .font(.system(size: 10.5))
                .foregroundStyle(ShearTheme.steel)
                .fixedSize(horizontal: false, vertical: true)

        case .upToDate:
            HStack(spacing: 5) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 10.5))
                    .foregroundStyle(ShearTheme.ember)
                Text("You are on the latest \(viewModel.updateChannel.displayName) build.")
                    .font(.system(size: 10.8, weight: .medium))
                    .foregroundStyle(ShearTheme.reversedEmber)
                    .fixedSize(horizontal: false, vertical: true)
            }

        case .updateAvailable(let update):
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Update available: \(update.tagName)")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(ShearTheme.reversedEmber)
                        .lineLimit(1)
                    Spacer(minLength: 6)
                    Text(DriveDiagnosticsPresenter.formatByteCount(update.dmgSizeBytes))
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(ShearTheme.steel)
                        .fixedSize(horizontal: true, vertical: false)
                }

                if !update.releaseNotes.isEmpty {
                    Text(update.releaseNotes.prefix(220))
                        .font(.system(size: 10.5))
                        .foregroundStyle(ShearTheme.silver)
                        .lineLimit(4)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if !viewModel.managedReadWriteMounts.isEmpty {
                    Text("Eject or disable R/W on active drives before installing.")
                        .font(.system(size: 10.5))
                        .foregroundStyle(ShearTheme.ember)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Button {
                    viewModel.installAvailableUpdate(update)
                } label: {
                    Label("Download, Verify SHA-256 & Install", systemImage: "arrow.down.to.line")
                        .font(.system(size: 11.5, weight: .semibold))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(ShearTheme.ember)
                        .foregroundStyle(ShearTheme.ink)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!viewModel.managedReadWriteMounts.isEmpty)
            }
            .padding(8)
            .background(ShearTheme.ember.opacity(0.12))
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .stroke(ShearTheme.ember.opacity(0.35), lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))

        case .downloading(let version, let progress):
            updateProgressCard(
                title: "Updating to \(version)",
                fraction: progress.fraction,
                percentInt: progress.percentInt,
                detail: progress.message
            )

        case .installing(let version):
            updateProgressCard(
                title: "Installing \(version)",
                fraction: 1.0,
                percentInt: 100,
                detail: "Swapping app bundle and relaunching…"
            )

        case .readyInFinder(_, let message):
            Text(message)
                .font(.system(size: 10.8))
                .foregroundStyle(ShearTheme.statusGreen)
                .fixedSize(horizontal: false, vertical: true)

        case .failed(let message):
            Text(message)
                .font(.system(size: 10.8))
                .foregroundStyle(ShearTheme.ember)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var isCheckingUpdates: Bool {
        if case .checking = viewModel.updateState { return true }
        return false
    }

    private var isUpdateBusy: Bool {
        switch viewModel.updateState {
        case .checking, .downloading, .installing:
            return true
        default:
            return false
        }
    }

    // MARK: - General Settings (Startup & Behavior)

    private var generalSettingsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "power.circle.fill")
                    .font(.system(size: 12.5))
                    .foregroundStyle(ShearTheme.ember)
                Text("Startup & Behavior")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(ShearTheme.paper)
            }

            Toggle(isOn: Binding(
                get: { viewModel.launchAtLoginEnabled },
                set: { viewModel.setLaunchAtLogin($0) }
            )) {
                Text("Launch UnboundFS at login")
                    .font(.system(size: 11))
                    .foregroundStyle(ShearTheme.silver)
            }
            .toggleStyle(ShearEmberToggleStyle())

            Toggle(isOn: Binding(
                get: { viewModel.promptOnDriveConnect },
                set: { viewModel.setPromptOnDriveConnect($0) }
            )) {
                Text("Prompt to enable R/W when NTFS drive connects")
                    .font(.system(size: 11))
                    .foregroundStyle(ShearTheme.silver)
            }
            .toggleStyle(ShearEmberToggleStyle())

            Toggle(isOn: Binding(
                get: { viewModel.showActiveDrivesOnDesktop },
                set: { viewModel.setShowActiveDrivesOnDesktop($0) }
            )) {
                Text("Show active R/W drives on Desktop")
                    .font(.system(size: 11))
                    .foregroundStyle(ShearTheme.silver)
            }
            .toggleStyle(ShearEmberToggleStyle())

            Toggle(isOn: Binding(
                get: { viewModel.openInFinderOnMount },
                set: { viewModel.setOpenInFinderOnMount($0) }
            )) {
                Text("Open drive in Finder after enabling R/W")
                    .font(.system(size: 11))
                    .foregroundStyle(ShearTheme.silver)
            }
            .toggleStyle(ShearEmberToggleStyle())

            if viewModel.autoMountStore.count > 0 {
                Divider()
                    .overlay(ShearTheme.cardStroke)

                HStack(spacing: 8) {
                    Text("Remembered Auto-R/W Drives (\(viewModel.autoMountStore.count))")
                        .font(.system(size: 10.8))
                        .foregroundStyle(ShearTheme.silver)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 6)
                    Button {
                        viewModel.clearAllRememberedAutoMountDrives()
                    } label: {
                        Text("Clear")
                            .font(.system(size: 10.5, weight: .medium))
                            .padding(.horizontal, 9)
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
                }
            }

            Text("Uses native macOS Login Items (SMAppService). No background helper daemon required.")
                .font(.system(size: 10.2))
                .foregroundStyle(ShearTheme.steel)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ShearTheme.surfaceElevated)
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(ShearTheme.cardStroke, lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    // MARK: - Passwordless Mode (1-Time Root Helper)

    private var passwordlessModeCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                HStack(spacing: 6) {
                    Image(systemName: viewModel.passwordlessStatus == .installedAndCurrent ? "lock.open.fill" : "key.fill")
                        .font(.system(size: 12.5))
                        .foregroundStyle(ShearTheme.ember)
                    Text("Passwordless Mode")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(ShearTheme.paper)
                }
                Spacer()
                passwordlessStatusBadge
            }

            Text(passwordlessDescription)
                .font(.system(size: 10.5))
                .foregroundStyle(ShearTheme.steel)
                .fixedSize(horizontal: false, vertical: true)

            if viewModel.isUpdatingPasswordlessHelper {
                HStack(spacing: 7) {
                    ProgressView()
                        .controlSize(.small)
                        .scaleEffect(0.75)
                    Text("Updating helper…")
                        .font(.system(size: 11))
                        .foregroundStyle(ShearTheme.silver)
                }
                .padding(.vertical, 2)
            } else {
                switch viewModel.passwordlessStatus {
                case .notInstalled:
                    Button {
                        viewModel.enablePasswordlessMode()
                    } label: {
                        Label("Enable Passwordless Mode (1-Time)", systemImage: "bolt.shield.fill")
                            .font(.system(size: 11.5, weight: .semibold))
                            .lineLimit(1)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .background(ShearTheme.ember)
                            .foregroundStyle(ShearTheme.ink)
                            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!viewModel.isPrivilegedHelperAvailable)

                case .outdated:
                    HStack(spacing: 7) {
                        Button {
                            viewModel.enablePasswordlessMode()
                        } label: {
                            Label("Refresh Helper", systemImage: "arrow.clockwise")
                                .font(.system(size: 11.2, weight: .semibold))
                                .lineLimit(1)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                                .background(ShearTheme.ember)
                                .foregroundStyle(ShearTheme.ink)
                                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        Button {
                            viewModel.disablePasswordlessMode()
                        } label: {
                            Text("Remove")
                                .font(.system(size: 11.2, weight: .medium))
                                .lineLimit(1)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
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
                        .fixedSize()
                    }

                case .installedAndCurrent:
                    Button {
                        viewModel.disablePasswordlessMode()
                    } label: {
                        Label("Remove Passwordless Mode", systemImage: "trash")
                            .font(.system(size: 11.2, weight: .medium))
                            .lineLimit(1)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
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
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ShearTheme.surfaceElevated)
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(ShearTheme.cardStroke, lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private var passwordlessStatusBadge: some View {
        let label: String
        let fg: Color
        let bg: Color
        switch viewModel.passwordlessStatus {
        case .installedAndCurrent:
            label = "Active"
            fg = ShearTheme.statusGreen
            bg = ShearTheme.statusGreen.opacity(0.16)
        case .outdated:
            label = "Refresh Needed"
            fg = ShearTheme.reversedEmber
            bg = ShearTheme.ember.opacity(0.18)
        case .notInstalled:
            label = "Off"
            fg = ShearTheme.steel
            bg = ShearTheme.graphite
        }

        return Text(label)
            .font(.system(size: 10, weight: .semibold))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(fg)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(bg)
            .overlay(
                Capsule()
                    .stroke(ShearTheme.cardStroke, lineWidth: 1)
            )
            .clipShape(Capsule())
    }

    private var passwordlessDescription: String {
        switch viewModel.passwordlessStatus {
        case .installedAndCurrent:
            return "Root-locked helper is active in /usr/local/libexec/unboundfs. Enabling Read/Write, Disable R/W, and Safe Eject require zero password prompts."
        case .outdated:
            return "The root-locked mount helper has a new update. Refresh it once to keep zero-password mounting active."
        case .notInstalled:
            return "Enter your Mac password once to install a root-locked helper (/usr/local/libexec/unboundfs + visudo-checked sudoers rule). No background daemon; removable anytime."
        }
    }

    // MARK: - Persistent App Identity (Keep Full Disk Access Across Updates)

    private var persistentSigningCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                HStack(spacing: 6) {
                    Image(systemName: viewModel.persistentSigningStatus.isActive ? "checkmark.seal.fill" : "seal.fill")
                        .font(.system(size: 12.5))
                        .foregroundStyle(ShearTheme.ember)
                    Text("Persistent App Identity")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(ShearTheme.paper)
                }
                Spacer()
                persistentSigningBadge
            }

            Text(persistentSigningDescription)
                .font(.system(size: 10.5))
                .foregroundStyle(ShearTheme.steel)
                .fixedSize(horizontal: false, vertical: true)

            if let sha1 = viewModel.persistentSigningStatus.certificateSHA1 {
                Text("Leaf SHA-1: \(sha1.prefix(16))…")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(ShearTheme.silver)
                    .lineLimit(1)
            }

            if viewModel.isUpdatingPersistentSigning {
                HStack(spacing: 7) {
                    ProgressView()
                        .controlSize(.small)
                        .scaleEffect(0.75)
                    Text("Signing bundle & relaunching…")
                        .font(.system(size: 11))
                        .foregroundStyle(ShearTheme.silver)
                }
                .padding(.vertical, 2)
            } else {
                switch viewModel.persistentSigningStatus {
                case .adHoc:
                    Button {
                        viewModel.enablePersistentSigningAndRelaunch()
                    } label: {
                        Label("Lock App Identity & Relaunch (1-Time)", systemImage: "signature")
                            .font(.system(size: 11.3, weight: .semibold))
                            .lineLimit(1)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .background(ShearTheme.ember)
                            .foregroundStyle(ShearTheme.ink)
                            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!viewModel.managedReadWriteMounts.isEmpty)

                case .identityExistsNeedsResign:
                    HStack(spacing: 7) {
                        Button {
                            viewModel.enablePersistentSigningAndRelaunch()
                        } label: {
                            Label("Apply Identity & Relaunch", systemImage: "signature")
                                .font(.system(size: 11.2, weight: .semibold))
                                .lineLimit(1)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                                .background(ShearTheme.ember)
                                .foregroundStyle(ShearTheme.ink)
                                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(!viewModel.managedReadWriteMounts.isEmpty)

                        Button {
                            viewModel.removePersistentSigningIdentity()
                        } label: {
                            Text("Remove")
                                .font(.system(size: 11.2, weight: .medium))
                                .lineLimit(1)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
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
                        .fixedSize()
                    }

                case .active:
                    Button {
                        viewModel.removePersistentSigningIdentity()
                    } label: {
                        Label("Remove Local Signing Identity", systemImage: "trash")
                            .font(.system(size: 11.2, weight: .medium))
                            .lineLimit(1)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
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
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ShearTheme.surfaceElevated)
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(ShearTheme.cardStroke, lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private var persistentSigningBadge: some View {
        let label: String
        let fg: Color
        let bg: Color
        switch viewModel.persistentSigningStatus {
        case .active:
            label = "Active"
            fg = ShearTheme.statusGreen
            bg = ShearTheme.statusGreen.opacity(0.16)
        case .identityExistsNeedsResign:
            label = "Apply Needed"
            fg = ShearTheme.reversedEmber
            bg = ShearTheme.ember.opacity(0.18)
        case .adHoc:
            label = "Ad-Hoc"
            fg = ShearTheme.steel
            bg = ShearTheme.graphite
        }

        return Text(label)
            .font(.system(size: 10, weight: .semibold))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(fg)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(bg)
            .overlay(
                Capsule()
                    .stroke(ShearTheme.cardStroke, lineWidth: 1)
            )
            .clipShape(Capsule())
    }

    private var persistentSigningDescription: String {
        switch viewModel.persistentSigningStatus {
        case .active:
            return "App identity is pinned to your Mac's local signing certificate. Future in-app updates preserve Full Disk Access automatically."
        case .identityExistsNeedsResign:
            return "Your local signing certificate exists, but this build is still ad-hoc signed. Apply it once to keep Full Disk Access intact."
        case .adHoc:
            return "Ad-hoc builds change hash on every update, causing macOS to reset Full Disk Access. Lock a local signing identity once so updates keep your permission permanently."
        }
    }

    // MARK: - Diagnostics & Bug Report Card

    private var diagnosticsCard: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                HStack(spacing: 6) {
                    Image(systemName: "doc.text.magnifyingglass")
                        .font(.system(size: 12.5))
                        .foregroundStyle(ShearTheme.ember)
                    Text("Diagnostics & Logs")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(ShearTheme.paper)
                }
                Spacer()
                Text("\(viewModel.diagnosticEventCount) events")
                    .font(.system(size: 10.2, weight: .medium, design: .monospaced))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .foregroundStyle(ShearTheme.silver)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(ShearTheme.graphite)
                    .overlay(
                        Capsule()
                            .stroke(ShearTheme.cardStroke, lineWidth: 1)
                    )
                    .clipShape(Capsule())
            }

            Text("Copies macOS version, detected drive states, recent app events, and OpenMacFUSE log tail (no passwords or secrets) for troubleshooting.")
                .font(.system(size: 10.5))
                .foregroundStyle(ShearTheme.steel)
                .fixedSize(horizontal: false, vertical: true)

            Button {
                viewModel.copyDiagnosticsReportToClipboard()
            } label: {
                Label("Copy Diagnostics Log", systemImage: "doc.on.doc")
                    .font(.system(size: 11.5, weight: .medium))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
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
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ShearTheme.surfaceElevated)
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(ShearTheme.cardStroke, lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private func updateProgressCard(
        title: String,
        fraction: Double,
        percentInt: Int,
        detail: String
    ) -> some View {
        let clamped = min(1.0, max(0.0, fraction))
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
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
            .frame(height: 7)

            Text(detail)
                .font(.system(size: 10.3))
                .foregroundStyle(ShearTheme.silver)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(8)
        .background(ShearTheme.ember.opacity(0.10))
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .stroke(ShearTheme.ember.opacity(0.35), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
}
#endif
