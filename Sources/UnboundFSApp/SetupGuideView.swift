// SPDX-License-Identifier: GPL-2.0-or-later

#if os(macOS)
import AppKit
import SwiftUI

/// Concise dark-first onboarding, Gatekeeper, data-safety, and attribution guide
/// displayed inside the UnboundFS menu bar popover.
struct SetupGuideView: View {
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Setup & Safety Guide")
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

            guideCard(
                icon: "checkmark.shield.fill",
                title: "1. No Kext · No SIP Disable",
                body: "UnboundFS runs entirely in user space using OpenMacFUSE (in-process localhost NFSv4.0 on 127.0.0.1) + ntfs-3g 2026.11.30. You never need to disable System Integrity Protection or enable Reduced Security. While an R/W drive is mounted, macOS Finder may show \"127.0.0.1\" under Locations — it disappears automatically on Eject/Disable R/W (or you can hide it anytime via Finder → Settings → Sidebar → uncheck Connected servers)."
            )

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "lock.open.display")
                        .font(.system(size: 11.5))
                        .foregroundStyle(ShearTheme.ember)
                    Text("2. One-Time macOS Permissions")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(ShearTheme.paper)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text("Because UnboundFS is distributed free without a paid Apple Developer membership, macOS Sequoia requires:\n• Gatekeeper: System Settings → Privacy & Security → Open Anyway (first launch).\n• Full Disk Access: System Settings → Privacy & Security → Full Disk Access → enable UnboundFS, then quit & reopen (required by macOS to read /dev/rdisk* raw NTFS partitions).\n• Optional 1-Time Persistent App Identity + Passwordless Mode in Settings keep permissions and zero-password mounts active automatically.")
                    .font(.system(size: 10.8))
                    .foregroundStyle(ShearTheme.steel)
                    .fixedSize(horizontal: false, vertical: true)

                Button {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
                        NSWorkspace.shared.open(url)
                    }
                } label: {
                    Label("Open Full Disk Access Settings", systemImage: "gearshape")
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
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(ShearTheme.surfaceElevated)
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(ShearTheme.cardStroke, lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

            guideCard(
                icon: "externaldrive.badge.exclamationmark",
                title: "3. Data Safety Policy",
                body: "Drives always default to Read-Only. Before enabling Read/Write, UnboundFS inspects the raw partition read-only and blocks writes if Windows Fast Startup (hiberfil.sys), a dirty $Volume flag, an unclean $LogFile journal, or BitLocker is detected. Always click Eject or Disable R/W before unplugging."
            )

            guideCard(
                icon: "doc.text.fill",
                title: "4. Free & Open-Source Licenses",
                body: "UnboundFS: GNU GPL v2.0 or later (GPL-2.0-or-later)\n• OpenMacFUSE (ntfstool/openmacfuse): MIT License\n• ntfs-3g 2026.11.30 (tuxera/ntfs-3g): GPL-2.0-or-later\nZero accounts, zero telemetry, 100% offline."
            )
        }
    }

    private func guideCard(icon: String, title: String, body: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 11.5))
                    .foregroundStyle(ShearTheme.ember)
                Text(title)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(ShearTheme.paper)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(body)
                .font(.system(size: 10.8))
                .foregroundStyle(ShearTheme.steel)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ShearTheme.surfaceElevated)
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(ShearTheme.cardStroke, lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}
#endif
