// swift-tools-version: 5.9
// SPDX-License-Identifier: GPL-2.0-or-later

import PackageDescription

var products: [Product] = [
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
    .library(
        name: "UnboundFSDriveMonitor",
        targets: ["UnboundFSDriveMonitor"]
    ),
    .executable(
        name: "unboundfs-inspect",
        targets: ["UnboundFSInspectCLI"]
    ),
    .executable(
        name: "unboundfs-mount-spike",
        targets: ["UnboundFSMountSpikeCLI"]
    )
]

var targets: [Target] = [
    .target(
        name: "UnboundFSCore"
    ),
    .target(
        name: "CRawDiskIO"
    ),
    .target(
        name: "NTFSVolumeInspector",
        dependencies: ["UnboundFSCore", "CRawDiskIO"]
    ),
    .target(
        name: "OpenMacFUSEBackend",
        dependencies: ["UnboundFSCore", "NTFSVolumeInspector"]
    ),
    .target(
        name: "UnboundFSDriveMonitor",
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
        name: "UnboundFSCoreTests",
        dependencies: ["UnboundFSCore"]
    ),
    .testTarget(
        name: "NTFSVolumeInspectorTests",
        dependencies: ["UnboundFSCore", "NTFSVolumeInspector"]
    ),
    .testTarget(
        name: "OpenMacFUSEBackendTests",
        dependencies: ["UnboundFSCore", "NTFSVolumeInspector", "OpenMacFUSEBackend"]
    ),
    .testTarget(
        name: "UnboundFSDriveMonitorTests",
        dependencies: ["UnboundFSCore", "NTFSVolumeInspector", "UnboundFSDriveMonitor"]
    )
]

#if os(macOS)
products.append(
    .executable(
        name: "UnboundFS",
        targets: ["UnboundFSApp"]
    )
)
targets.append(
    .executableTarget(
        name: "UnboundFSApp",
        dependencies: [
            "UnboundFSCore",
            "NTFSVolumeInspector",
            "OpenMacFUSEBackend",
            "UnboundFSDriveMonitor"
        ]
    )
)
#endif

let package = Package(
    name: "UnboundFS",
    platforms: [
        .macOS(.v14)
    ],
    products: products,
    targets: targets
)
