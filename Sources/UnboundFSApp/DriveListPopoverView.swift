// SPDX-License-Identifier: GPL-2.0-or-later

#if os(macOS)
import SwiftUI
import UnboundFSCore
import UnboundFSDriveMonitor

struct DriveListPopoverView: View {
    @ObservedObject var viewModel: UnboundFSAppViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerView

            if let error = viewModel.errorBanner {
                bannerView(text: error, isError: true) {
                    viewModel.errorBanner = nil
                }
            } else if let status = viewModel.statusBanner {
                bannerView(text: status, isError: false) {
                    viewModel.statusBanner = nil
                }
            }

            Divider()
                .overlay(ShearTheme.cardStroke)

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if viewModel.drives.isEmpty {
                        emptyDrivesCard
                    } else {
                        ForEach(viewModel.drives) { drive in
                            driveCard(drive)
                        }
                    }

                    disposableInspectorSection
                }
            }
            .frame(maxHeight: 360)

            Divider()
                .overlay(ShearTheme.cardStroke)

            footerView
        }
        .padding(14)
        .frame(width: 370)
        .background(ShearTheme.ink)
        .foregroundStyle(ShearTheme.paper)
        .preferredColorScheme(.dark)
    }

    // MARK: - Header

    private var headerView: some View {
        HStack(alignment: .center, spacing: 10) {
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
                Text("Read-Only Companion · Phase 2c")
                    .font(.system(size: 11))
                    .foregroundStyle(ShearTheme.steel)
            }

            Spacer()

            Button {
                viewModel.refresh()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(ShearTheme.silver)
                    .frame(width: 26, height: 26)
                    .background(ShearTheme.graphite)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            .buttonStyle(.plain)
            .help("Refresh external NTFS drives")
        }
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
            Text("Connect a Windows NTFS USB drive or external SSD to monitor safety status, browse read-only in Finder, and safely eject.")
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
        let summary = DriveDiagnosticsPresenter.summarize(drive: drive)
        let isEjecting = (viewModel.ejectingDriveID == drive.id)

        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(drive.volumeName)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(ShearTheme.paper)
                    Text("/dev/\(drive.id) · NTFS · \(drive.isMounted ? "Mounted" : "Unmounted")")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(ShearTheme.steel)
                }

                Spacer()

                safetyBadgePill(summary)
            }

            if let total = drive.totalBytes, total > 0 {
                capacityBar(totalBytes: total, availableBytes: drive.availableBytes)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(summary.headline)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(ShearTheme.silver)
                Text(summary.detail)
                    .font(.system(size: 11))
                    .foregroundStyle(ShearTheme.steel)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                if drive.isMounted {
                    Button {
                        viewModel.openInFinder(drive)
                    } label: {
                        Label("Open in Finder", systemImage: "folder")
                            .font(.system(size: 11.5, weight: .medium))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 5)
                            .background(ShearTheme.graphite)
                            .foregroundStyle(ShearTheme.paper)
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    viewModel.safeEject(drive)
                } label: {
                    Label(isEjecting ? "Ejecting…" : "Safe Eject", systemImage: "eject.fill")
                        .font(.system(size: 11.5, weight: .medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                        .background(ShearTheme.ember.opacity(isEjecting ? 0.45 : 0.92))
                        .foregroundStyle(ShearTheme.ink)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(isEjecting)
            }
        }
        .padding(12)
        .background(ShearTheme.surfaceElevated)
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(ShearTheme.cardStroke, lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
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
                return Color.green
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
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(tint.opacity(0.18))
            .foregroundStyle(tint == ShearTheme.steel ? ShearTheme.silver : tint)
            .clipShape(Capsule())
    }

    // MARK: - Disposable Image Inspector

    private var disposableInspectorSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Disposable NTFS Image Inspector")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(ShearTheme.silver)
                Spacer()
                Button("Inspect Image…") {
                    viewModel.pickAndInspectDisposableImage()
                }
                .font(.system(size: 11, weight: .medium))
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(ShearTheme.graphite)
                .foregroundStyle(ShearTheme.paper)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .buttonStyle(.plain)
            }

            if let report = viewModel.inspectedImageReport {
                let summary = DriveDiagnosticsPresenter.summarize(report: report)
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(URL(fileURLWithPath: report.targetPath).lastPathComponent)
                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                            .lineLimit(1)
                        Spacer()
                        safetyBadgePill(summary)
                        Button {
                            viewModel.clearInspectedImage()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(ShearTheme.steel)
                        }
                        .buttonStyle(.plain)
                    }

                    Text(summary.headline)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(ShearTheme.silver)
                    Text(summary.detail)
                        .font(.system(size: 11))
                        .foregroundStyle(ShearTheme.steel)
                        .fixedSize(horizontal: false, vertical: true)

                    if let meta = report.metadata {
                        Text("Cluster: \(meta.clusterSize) B · Journal: \(meta.journalState.rawValue) · Hibernation: \(meta.hibernationState.rawValue)")
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(ShearTheme.steel)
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

    private func bannerView(text: String, isError: Bool, onDismiss: @escaping () -> Void) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "info.circle.fill")
                .font(.system(size: 12))
                .foregroundStyle(isError ? ShearTheme.ember : ShearTheme.silver)
            Text(text)
                .font(.system(size: 11))
                .foregroundStyle(ShearTheme.paper)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(ShearTheme.steel)
            }
            .buttonStyle(.plain)
        }
        .padding(8)
        .background((isError ? ShearTheme.ember : ShearTheme.graphite).opacity(isError ? 0.18 : 0.9))
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
    }

    private var footerView: some View {
        HStack {
            Text("Storage without boundaries · GPL-2.0-or-later")
                .font(.system(size: 10.5))
                .foregroundStyle(ShearTheme.steel)
            Spacer()
            Button("Quit") {
                viewModel.quitApp()
            }
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(ShearTheme.silver)
            .buttonStyle(.plain)
        }
    }
}
#endif
