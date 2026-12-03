<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="design/brand/github/readme-banner-dark.png">
    <img alt="UnboundFS — Storage without boundaries." src="design/brand/github/readme-banner-light.png" width="840">
  </picture>
</p>

<p align="center"><b>A free and open-source native macOS utility for using Windows (NTFS) and future Linux drives on a Mac — no kexts, no SIP disable, no paid license.</b></p>

> [!IMPORTANT]
> **UnboundFS is in Public Beta (`v0.2.0-beta.1`).** Physical external NTFS USB Read/Write has been
> verified on Apple Silicon M1 (`macOS 15.6.1 Sequoia`), and all 4 cross-OS CI verification jobs pass
> (`ubuntu-latest`, `macos-15` Universal `arm64 + x86_64` + live `/dev/rdisk*` / `/dev/disk*` tests,
> Linux kernel `ntfs3`, and Microsoft Windows `chkdsk`). Physical Windows PC cross-OS verification on a
> real USB stick is still queued prior to `v1.0.0`. Always keep backups of important data before enabling
> write mode.

## Highlights

- **100% Free & Open Source (`GPL-2.0-or-later`):** Zero paid tiers, zero subscriptions, zero accounts, zero telemetry.
- **Zero Kernel Extensions & Zero SIP Disable:** Runs completely in user space via statically linked **`OpenMacFUSE`** (MIT, in-process localhost NFSv4.0) + **`ntfs-3g 2026.11.30`** (`GPL-2.0-or-later`). Works on Apple Silicon and Intel Macs with standard macOS security enabled.
- **Universal macOS App (`arm64` + `x86_64`):** Native SwiftUI + AppKit menu bar app styled in **Shear (Silver & Ember)** — not an Electron or web wrapper.
- **Data Integrity First (`O_RDONLY` Pre-Mount Safety Gate):**
  - External NTFS volumes always default to **Read-Only**.
  - Inspects raw `/dev/rdisk*` partitions strictly `O_RDONLY` before unmounting or enabling writes.
  - Hard-blocks **BitLocker** (`-FVE-FS-`), dirty **`$Volume`** flags (`0x0001`), active Windows **Fast Startup / `hiberfil.sys`**, **`$LogFile` v2.0** Windows cached metadata, and torn/corrupt MFT headers.
  - Offers explicit user-confirmed recovery (`ntfs-3g -o rw,recover`) only when the sole finding is a Windows 10/11 USB **Quick-Removal v1.1** unclosed journal.
  - Enforces `windows_names`, Unicode NFC normalization, Safe Eject (never force-unmounts open files), Switch back to Read-Only, and a Safe-Quit active-mount guard.
- **Built-In SHA-256 Verified Self-Updater:** Separate **Stable** and **Beta** channels with live `0% → 100%` download progress, strict GitHub HTTPS host allowlist, streaming SHA-256 verification, `codesign` verification, and atomic in-place relaunch.
- **Resilient Everyday Ergonomics:** Auto-recovers already-active OpenMacFUSE Read/Write mounts after app restart or Sleep/Wake, optional auto-open in Finder on R/W mount, native Launch at Login (`SMAppService`), and 1-click sanitized **Copy Diagnostics Log**.

## Installation (Universal: Apple Silicon & Intel)

Download the latest `UnboundFS-*-macOS-universal.dmg` (and optional `.sha256`) from [GitHub Releases](https://github.com/ish4ra/UnboundFS/releases):

1. Open the `.dmg` and drag **`UnboundFS.app`** into **`Applications`**.
2. **One-Time macOS Permissions (Free Ad-Hoc Build):**
   - **Gatekeeper (first launch):** Open UnboundFS from Applications. If macOS blocks it, open **System Settings → Privacy & Security → Open Anyway**.
   - **Full Disk Access:** Required by macOS to read `/dev/rdisk*` raw NTFS partitions. Click **Open Full Disk Access** inside UnboundFS (or go to **System Settings → Privacy & Security → Full Disk Access**), enable **UnboundFS**, and click **Quit & Reopen**. *(After an in-app update on ad-hoc builds, toggle UnboundFS off and back on once.)*
3. **Using an External NTFS Drive:**
   - Plug in your external NTFS drive (macOS mounts it Read-Only by default).
   - Click the **UnboundFS** icon in the menu bar → **Enable R/W** → confirm and enter your macOS administrator password (and allow *"network volumes"* once).
   - Always click **Eject** or **Read-Only** before unplugging the drive.

## Supported Platforms

- **macOS 14 Sonoma & macOS 15 Sequoia** (and later), **Apple Silicon (`arm64`) & Intel (`x86_64`)** Universal binaries.

## Project Roadmap & Status

| Phase | Status |
|---|---|
| 0 — Visual identity | **Done.** Approved **Shear (Silver & Ember)** brand system in [`design/brand/`](design/brand/). |
| 1 — Technical feasibility & architecture | **Done.** [`docs/research/phase-1-feasibility.md`](docs/research/phase-1-feasibility.md) & [`docs/architecture/ADR-001-backend-and-safety.md`](docs/architecture/ADR-001-backend-and-safety.md). |
| 2 — `O_RDONLY` inspector, `OpenMacFUSE` spike & Menu Bar App | **Done.** `UnboundFSCore`, `CRawDiskIO`, `NTFSVolumeInspector`, `OpenMacFUSEBackend`, `UnboundFSDriveMonitor`, `UnboundFS.app`. |
| 3 — Guarded Read/Write & Cross-OS CI | **Done (CI + M1 hardware-verified).** Linux `ntfs3`, Microsoft Windows `chkdsk`, live macOS `/dev/rdisk*` + `/dev/disk*`, and M1 `macOS 15.6.1` physical USB R/W verified. |
| 4 — Standalone Universal DMG, In-App Updater & Shear Polish | **Done.** Verified UDZO Universal `.dmg` + `.sha256`, live `%` self-updater (`Stable`/`Beta`), active mount recovery across restarts/sleep-wake, Launch at Login, and 1-click Diagnostics. |
| 5 — `v1.0.0` Stable & Future Filesystems | **In Progress.** Queued: physical Windows PC `chkdsk` verification on a Mac-written USB drive & Intel hardware check before `v1.0.0` Stable; future Linux `ext2/3/4` backend and optional FSKit backend. |

## Building from Source (macOS)

```sh
swift build
swift test

# Build Universal (arm64 + x86_64) statically linked OpenMacFUSE + ntfs-3g 2026.11.30,
# package UnboundFS.app, and create a verified UDZO DMG + SHA-256:
./scripts/build-openmacfuse-ntfs3g.sh .build/openmacfuse-ntfs3g
./scripts/package-app-bundle.sh .build/UnboundFS.app .build/openmacfuse-ntfs3g
./scripts/create-dmg.sh .build/UnboundFS.app .build/dist 0.2.0-beta.1
```

See [`docs/research/phase-2b-openmacfuse-spike.md`](docs/research/phase-2b-openmacfuse-spike.md) for details on the pinned static `OpenMacFUSE` + `ntfs-3g 2026.11.30` build, and [`CHANGELOG.md`](CHANGELOG.md) for release history.

## Brand

<img src="design/brand/app-icon/png/AppIcon-default-1024.png" width="96" align="left" alt="UnboundFS app icon">

The identity is a storage disc split along a fault line, with the boundary itself exposed in Ember (`#FF5A2C`).
Assets, colours and usage rules live in [`design/brand/`](design/brand/) and the
[brand guidelines](design/brand/GUIDELINES.md). Earlier concepts and UI snapshots are preserved in
[`design/archive/`](design/archive/) and `archive/*` branches.
<br clear="left">

## License & Attributions

- **UnboundFS:** [GNU General Public License v2.0 or later](LICENSE) (`GPL-2.0-or-later`)
- **OpenMacFUSE** ([`ntfstool/openmacfuse`](https://github.com/ntfstool/openmacfuse)): MIT License
- **ntfs-3g 2026.11.30** ([`tuxera/ntfs-3g`](https://github.com/tuxera/ntfs-3g)): `GPL-2.0-or-later`

Windows is a trademark of Microsoft Corporation; macOS and Finder are trademarks of Apple Inc. UnboundFS is an independent open-source project and is not affiliated with Microsoft, Apple, Tuxera, or Paragon Software.
