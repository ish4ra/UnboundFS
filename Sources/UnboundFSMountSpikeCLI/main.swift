// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation
import NTFSVolumeInspector
import OpenMacFUSEBackend
import UnboundFSCore

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

private func printUsage() {
    let usage = """
    Usage: unboundfs-mount-spike <image-path> <mount-point> --ntfs3g <binary-path> [options]

    Disposable-image mount CLI for OpenMacFUSE + ntfs-3g 2026.11.30 after
    passing NTFSVolumeInspector safety gates.

    Guardrails:
      - Defaults strictly to read-only (MountPolicy.default)
      - Refuses physical block devices (/dev/disk*, /dev/rdisk*)

    Options:
      --ntfs3g <path>           Path to the statically linked OpenMacFUSE ntfs-3g binary
      --allow-experimental-rw   Explicitly opt into read/write on a clean disposable image
      --dry-run                 Validate safety gates and print the exact command without mounting
      --json                    Print the pre-mount VolumeSafetyReport as JSON
      -h, --help                Show this help message
    """
    fputs(usage + "\n", stderr)
}

private func runSpike() -> Int32 {
    let args = Array(CommandLine.arguments.dropFirst())
    var positional: [String] = []
    var ntfs3gPath: String?
    var dryRun = false
    var jsonOutput = false
    var allowExperimentalRW = false

    var index = 0
    while index < args.count {
        let arg = args[index]
        switch arg {
        case "-h", "--help":
            printUsage()
            return 0
        case "--dry-run":
            dryRun = true
        case "--json":
            jsonOutput = true
        case "--allow-experimental-rw":
            allowExperimentalRW = true
        case "--ntfs3g":
            index += 1
            guard index < args.count else {
                fputs("Error: --ntfs3g requires a binary path argument\n", stderr)
                return 2
            }
            ntfs3gPath = args[index]
        default:
            if arg.hasPrefix("-") {
                fputs("Error: unknown option '\(arg)'\n", stderr)
                printUsage()
                return 2
            }
            positional.append(arg)
        }
        index += 1
    }

    guard positional.count == 2, let binaryPath = ntfs3gPath else {
        fputs("Error: expected <image-path> <mount-point> and --ntfs3g <binary-path>\n", stderr)
        printUsage()
        return 2
    }

    let imagePath = positional[0]
    let mountPoint = positional[1]

    // 1. Mandatory strictly read-only safety inspection first.
    let inspector = NTFSVolumeInspector()
    let report = inspector.inspect(imagePath: imagePath)

    if jsonOutput {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let encoded = try? encoder.encode(report),
           let text = String(data: encoded, encoding: .utf8) {
            print(text)
        }
    } else {
        print("Pre-mount verdict: \(report.verdict.rawValue) (filesystem: \(report.filesystem.rawValue))")
        for reason in report.reasons {
            print("  [\(reason.code.rawValue)] \(reason.summary)")
        }
    }

    // 2. Construct OpenMacFUSE backend locked to disposable images (physical devices always blocked here).
    let config = OpenMacFUSEConfiguration(
        ntfs3gBinaryPath: binaryPath,
        allowPhysicalDevices: false,
        allowExperimentalWrites: allowExperimentalRW
    )
    let policy = MountPolicy(requestedMode: allowExperimentalRW ? .readWrite : .readOnly)
    let backend = OpenMacFUSEBackend(configuration: config, verifyExecutables: !dryRun)

    do {
        let (mode, mountArgs) = try backend.buildMountArguments(
            deviceOrImagePath: imagePath,
            mountPoint: mountPoint,
            policy: policy,
            report: report
        )

        if dryRun {
            print("Dry-run effective mode: \(mode.rawValue)")
            print("Command: \(binaryPath) \(mountArgs.joined(separator: " "))")
            return 0
        }

        try backend.mount(
            deviceOrImagePath: imagePath,
            mountPoint: mountPoint,
            policy: policy,
            report: report
        )
        print("Mounted '\(imagePath)' (\(mode.rawValue)) at '\(mountPoint)' via OpenMacFUSE.")
        return 0
    } catch let error as OpenMacFUSEBackendError {
        fputs("Error: \(error.description)\n", stderr)
        switch error {
        case .mountRefused:
            return 20
        case .physicalDeviceBlocked, .experimentalWriteBlocked:
            return 15
        default:
            return 1
        }
    } catch {
        fputs("Error: \(error)\n", stderr)
        return 1
    }
}

exit(runSpike())
