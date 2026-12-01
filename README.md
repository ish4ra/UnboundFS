<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="design/brand/github/readme-banner-dark.png">
    <img alt="UnboundFS — Storage without boundaries." src="design/brand/github/readme-banner-light.png" width="840">
  </picture>
</p>

<p align="center"><b>A free and open-source macOS utility for using Windows and Linux drives on a Mac.</b></p>

> [!IMPORTANT]
> **UnboundFS is in early pre-release testing (Phase 3a — Guarded Opt-In Read/Write).** No stable release
> exists yet, and physical USB drive testing is still pending on owner hardware. Always back up important
> data before enabling experimental write mode on any drive.

## Vision

Plugging a Windows-formatted drive into a Mac should just work. UnboundFS aims to become a polished,
native macOS app that lets you use external SSDs, hard drives and USB sticks formatted for Windows
(NTFS first) and, later, Linux (`ext2/3/4`), without buying a commercial driver, disabling SIP, or
requiring a paid Apple Developer membership.

## Goals (planned, not yet implemented unless marked below)

- **Implemented (Phase 2a):** Strictly read-only (`O_RDONLY`) pre-mount NTFS safety inspector (`NTFSVolumeInspector`) and `unboundfs-inspect` CLI detecting BitLocker (`-FVE-FS-`), dirty `$Volume` flags, unclean `$LogFile` journals, active `hiberfil.sys` Windows Fast Startup/hibernation, and truncated/malformed headers
- **Implemented (Phase 2b):** Reproducible build script for statically linked **`OpenMacFUSE` (MIT) + `ntfs-3g 2026.11.30`** (`GPL-2.0-or-later`), `OpenMacFUSEBackend` (`UnboundFSCore.MountBackend`), and live macOS 15 Apple Silicon read-only disposable-image CI verification
- **Implemented (Phase 2c):** Native macOS SwiftUI + AppKit Menu Bar App (`UnboundFS.app`) styled with approved **Shear (Silver & Ember)** tokens/icons, live Disk Arbitration external NTFS drive monitor, plain-language read-only safety diagnostics, disposable image inspector, Open in Finder, and Safe Eject
- **Implemented (Phase 3a — CI-verified on disposable images; physical USB test pending):** Guarded explicit opt-in NTFS Read/Write via `PhysicalMountCoordinator` + bundled `unboundfs-privileged-mount.sh` (strict `disk0` block, mandatory pre-mount `O_RDONLY` inspection, `windows_names`, Unicode NFC, Switch to Read-Only, Safe Eject) + cross-OS CI verification with **Microsoft Windows `chkdsk`** and **Linux kernel `ntfs3`**
- **Planned (Phase 4–5):** Standalone `.dmg` pre-release packaging after physical USB validation, optional FSKit backend if a paid Apple Developer membership is acquired later, and Linux `ext2/3/4` (HFS+ is already native on macOS and `hfsprogs` is excluded due to APSL 2.0 GPL incompatibility)

## Commitments

UnboundFS is and will remain **free and open-source software**:

- No paid or premium editions, subscriptions, trials or advertisements
- No accounts and no telemetry; works offline
- Native macOS app (Swift), not a web wrapper
- No kernel extensions, no disabling SIP, and no Reduced Security on Apple Silicon
- Data integrity before features: read-only by default; when in doubt, force read-only

## Intended platforms

Apple Silicon (M1+) and, where feasible, Intel Macs, on macOS 15 Sequoia and macOS 26 Tahoe or later.

## Project status

| Phase | Status |
|---|---|
| 0 — Visual identity | **Done.** Owner-approved **Shear (Silver & Ember)** in [`design/brand/`](design/brand/). |
| 1 — Technical feasibility | **Done.** See [`docs/research/phase-1-feasibility.md`](docs/research/phase-1-feasibility.md) and [`docs/architecture/ADR-001-backend-and-safety.md`](docs/architecture/ADR-001-backend-and-safety.md). |
| 2a — Core scaffold & read-only inspector | **Done.** `UnboundFSCore`, `NTFSVolumeInspector`, `unboundfs-inspect` CLI, unit tests, and disposable-image CI. |
| 2b — `OpenMacFUSE` + `ntfs-3g` read-only spike | **Done.** Live-verified on macOS 15 Apple Silicon CI ([`docs/research/phase-2b-openmacfuse-spike.md`](docs/research/phase-2b-openmacfuse-spike.md)). |
| 2c — Native macOS Menu Bar App (`UnboundFS.app`) | **Done.** Disk Arbitration monitor, Shear UI, disposable image inspector, safe eject, and `.app` bundler. |
| 3a — Guarded opt-in Read/Write & Cross-OS CI | **Implemented.** Physical drive unmount/remount flow, `Enable R/W` confirmation UI, and automated macOS → Windows `chkdsk` + Linux `ntfs3` CI. |
| 3b–4 — Owner M1 physical USB test & `.dmg` release | Pending owner hardware test on a dedicated empty NTFS USB drive before first public pre-release. |

## Building & running (Phase 2a–2c)

```sh
swift build
swift test

# Inspect a disposable NTFS disk image (strictly read-only O_RDONLY)
.build/debug/unboundfs-inspect /path/to/disposable-ntfs.img --json

# Package native macOS Menu Bar App bundle (macOS 14+ / Apple Silicon)
./scripts/package-app-bundle.sh .build/UnboundFS.app
open .build/UnboundFS.app
```

For Phase 2b static `OpenMacFUSE` + `ntfs-3g 2026.11.30` build and disposable-image read-only mount instructions, see [`docs/research/phase-2b-openmacfuse-spike.md`](docs/research/phase-2b-openmacfuse-spike.md).

## Brand

<img src="design/brand/app-icon/png/AppIcon-default-1024.png" width="96" align="left" alt="UnboundFS app icon">

The identity is a storage disc split along a fault line, with the boundary itself exposed in Ember.
Assets, colours and usage rules are in [`design/brand/`](design/brand/) and the
[brand guidelines](design/brand/GUIDELINES.md). Earlier concepts are preserved in
[`design/archive/`](design/archive/).
<br clear="left">

## License

UnboundFS is licensed under the [GNU General Public License v2.0 or later](LICENSE) (`GPL-2.0-or-later`).

Windows is a trademark of Microsoft Corporation; macOS and Finder are trademarks of Apple Inc. UnboundFS is an independent project and is not affiliated
with Microsoft, Apple, Tuxera or Paragon Software.
