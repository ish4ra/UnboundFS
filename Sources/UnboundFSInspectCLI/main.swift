// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation
import NTFSVolumeInspector
import UnboundFSCore

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

private enum ExitCode: Int32 {
    case eligibleForReadWrite = 0
    case usageError = 2
    case forcedReadOnly = 10
    case refused = 20
}

private func printUsage() {
    let message = """
    Usage: unboundfs-inspect <image-path> [--json]

    Inspects an NTFS disk image strictly read-only (O_RDONLY) and reports
    whether the volume is eligible for opt-in read/write, forced read-only,
    or refused.

    Options:
      --json        Emit machine-readable JSON output
      -h, --help    Show this help message

    Exit codes:
      0   Volume is eligible for explicit opt-in read/write (defaults to read-only)
      10  Volume is forced read-only by one or more safety gates
      20  Volume mount refused (BitLocker, non-NTFS, truncated, or unreadable)
      2   Invalid command-line arguments
    """
    fputs(message + "\n", stderr)
}

private func printHumanReadable(_ report: VolumeSafetyReport) {
    print("UnboundFS Volume Safety Report")
    print("==============================")
    print("Target:         \(report.targetPath)")
    print("Image Size:     \(report.imageSizeBytes) bytes")
    print("Filesystem:     \(report.filesystem.rawValue)")
    print("Verdict:        \(report.verdict.rawValue)")
    print("Default Policy: \(report.defaultMountPolicy.requestedMode.rawValue)")

    if let meta = report.metadata {
        print("")
        print("Volume Metadata:")
        print("  OEM ID:          '\(meta.oemID)'")
        if let label = meta.volumeLabel, !label.isEmpty {
            print("  Label:           \(label)")
        }
        if let serial = meta.volumeSerialHex {
            print("  Serial:          \(serial)")
        }
        if let version = meta.ntfsVersion {
            print("  NTFS Version:    \(version)")
        }
        print("  Sector Size:     \(meta.bytesPerSector) bytes")
        print("  Cluster Size:    \(meta.clusterSize) bytes")
        print("  MFT Record Size: \(meta.mftRecordSize) bytes")
        print("  MFT Start LCN:   \(meta.mftClusterNumber)")
        if let flags = meta.volumeFlags {
            let hexFlags = String(flags, radix: 16, uppercase: true)
            let padded = hexFlags.count < 4 ? String(repeating: "0", count: 4 - hexFlags.count) + hexFlags : hexFlags
            print("  Volume Flags:    0x\(padded)")
        }
        print("  Journal State:   \(meta.journalState.rawValue)")
        print("  Hibernation:     \(meta.hibernationState.rawValue)")
    }

    if !report.reasons.isEmpty {
        print("")
        print("Safety Findings (\(report.reasons.count)):")
        for reason in report.reasons {
            print("  - [\(reason.code.rawValue)] \(reason.summary)")
            print("    Action: \(reason.remediation)")
        }
    }
}

private func runCLI() -> ExitCode {
    let args = Array(CommandLine.arguments.dropFirst())
    var jsonOutput = false
    var allowRecoverableV1Journal = false
    var targetPath: String?

    for arg in args {
        switch arg {
        case "-h", "--help":
            printUsage()
            return .eligibleForReadWrite
        case "--json":
            jsonOutput = true
        case "--allow-recoverable-v1-journal":
            allowRecoverableV1Journal = true
        default:
            if arg.hasPrefix("-") {
                fputs("Error: unknown option '\(arg)'\n", stderr)
                printUsage()
                return .usageError
            }
            if targetPath != nil {
                fputs("Error: expected a single <image-path> argument\n", stderr)
                printUsage()
                return .usageError
            }
            targetPath = arg
        }
    }

    guard let path = targetPath else {
        fputs("Error: missing required <image-path> argument\n", stderr)
        printUsage()
        return .usageError
    }

    let inspector = NTFSVolumeInspector()
    let report = inspector.inspect(imagePath: path)

    if jsonOutput {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            let data = try encoder.encode(report)
            if let text = String(data: data, encoding: .utf8) {
                print(text)
            }
        } catch {
            fputs("Error: failed to encode JSON report: \(error)\n", stderr)
            return .usageError
        }
    } else {
        printHumanReadable(report)
    }

    switch report.verdict {
    case .eligibleForReadWrite:
        return .eligibleForReadWrite
    case .forcedReadOnly:
        if allowRecoverableV1Journal && report.isRecoverableV1JournalOnly {
            return .eligibleForReadWrite
        }
        return .forcedReadOnly
    case .refused:
        return .refused
    }
}

exit(runCLI().rawValue)
