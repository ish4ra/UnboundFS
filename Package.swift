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
        .executable(
            name: "unboundfs-inspect",
            targets: ["UnboundFSInspectCLI"]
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
        .executableTarget(
            name: "UnboundFSInspectCLI",
            dependencies: ["UnboundFSCore", "NTFSVolumeInspector"]
        ),
        .testTarget(
            name: "NTFSVolumeInspectorTests",
            dependencies: ["UnboundFSCore", "NTFSVolumeInspector"]
        )
    ]
)
