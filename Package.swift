// swift-tools-version: 5.9
// SPDX-License-Identifier: GPL-2.0-or-later

import PackageDescription

let package = Package(
    name: "UnboundFS",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "UnboundFSCore",
            targets: ["UnboundFSCore"]
        ),
        .library(
            name: "NTFSVolumeInspector",
            targets: ["NTFSVolumeInspector"]
        ),
        .library(
            name: "OpenMacFUSEBackend",
            targets: ["OpenMacFUSEBackend"]
        ),
        .executable(
            name: "unboundfs-inspect",
            targets: ["UnboundFSInspectCLI"]
        ),
        .executable(
            name: "unboundfs-mount-spike",
            targets: ["UnboundFSMountSpikeCLI"]
        )
    ],
    targets: [
        .target(
            name: "UnboundFSCore"
        ),
        .target(
            name: "NTFSVolumeInspector",
            dependencies: ["UnboundFSCore"]
        ),
        .target(
            name: "OpenMacFUSEBackend",
            dependencies: ["UnboundFSCore", "NTFSVolumeInspector"]
        ),
        .executableTarget(
            name: "UnboundFSInspectCLI",
            dependencies: ["UnboundFSCore", "NTFSVolumeInspector"]
        ),
        .executableTarget(
            name: "UnboundFSMountSpikeCLI",
            dependencies: ["UnboundFSCore", "NTFSVolumeInspector", "OpenMacFUSEBackend"]
        ),
        .testTarget(
            name: "NTFSVolumeInspectorTests",
            dependencies: ["UnboundFSCore", "NTFSVolumeInspector"]
        ),
        .testTarget(
            name: "OpenMacFUSEBackendTests",
            dependencies: ["UnboundFSCore", "NTFSVolumeInspector", "OpenMacFUSEBackend"]
        )
    ]
)
