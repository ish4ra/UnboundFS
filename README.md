<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="design/brand/github/readme-banner-dark.png">
    <img alt="UnboundFS — Storage without boundaries." src="design/brand/github/readme-banner-light.png" width="840">
  </picture>
</p>

<p align="center"><b>A free and open-source native macOS utility for using Windows (NTFS) and future Linux drives on a Mac — no kexts, no SIP disable, no paid license.</b></p>

> [!IMPORTANT]
> **UnboundFS is in Public Beta (`v0.2.0-beta.7`).** Physical external NTFS USB Read/Write, 1-Time
> Persistent App Identity (preserving Full Disk Access across updates), 1-Time Passwordless Mode,
> and zero-click Remembered Drive Auto-R/W have been verified on Apple Silicon M1 (`macOS 15.6.1 Sequoia`),
> and all 4 cross-OS CI verification jobs pass (`ubuntu-latest`, `macos-15` Universal `arm64 + x86_64` +
> live `/dev/rdisk*` / `/dev/disk*` + live passwordless & persistent-signing tests, Linux kernel `ntfs3`,
> and Microsoft Windows `chkdsk`). Physical Windows PC cross-OS verification on a real USB stick is still
> queued prior to `v1.0.0`. Always keep backups of important data before enabling write mode.

## Highlights

- **100% Free & Open Source (`GPL-2.0-or-later`):** Zero paid tiers, zero subscriptions, zero accounts, zero telemetry.
- **Zero Kernel Extensions & Zero SIP Disable:** Runs completely in user space via statically linked **`OpenMacFUSE`** (MIT, in-process localhost NFSv3/v4 loopback) + **`ntfs-3g 2026.11.30`** (`GPL-2.0-or-later`). Works on Apple Silicon and Intel Macs with standard macOS security enabled.
- **Universal macOS App (`arm64` + `x86_64`):** Native SwiftUI + AppKit menu bar app styled in **Shear (Silver & Ember)** — not an Electron or web wrapper.
- **Seamless Plug-In UX (Zero Repeated Prompts):**
  - **Automatic Floating Plug-In HUD:** Plug in an external NTFS drive while UnboundFS runs in the background for a sleek Shear HUD (**Keep Read-Only** | **Enable Read/Write**).
  - **Remember This Drive (Auto-Enable R/W):** Opt in per drive (matched by hardware Volume UUID) to automatically run safety checks and enable Read/Write on every future plug-in.
  - **Optional 1-Time Passwordless Mode:** Enter your Mac password once to install root-locked helpers under `/usr/local/libexec/unboundfs/` + a strictly scoped `visudo`-validated `/etc/sudoers.d/unboundfs` rule — zero repeated password prompts and zero background daemons, removable in 1 click.
  - **1-Time Persistent App Identity:** Creates an isolated per-Mac local signing keychain (`~/Library/Application Support/UnboundFS/signing/`) so **macOS Full Disk Access survives every future in-app update** without a paid Apple Developer certificate.
- **Data Integrity First (`O_RDONLY` Pre-Mount Safety Gate):**
  - External NTFS volumes always default to **Read-Only** until you opt in.
  - Inspects raw `/dev/rdisk*` partitions strictly `O_RDONLY` before unmounting or enabling writes.
  - Hard-blocks **BitLocker** (`-FVE-FS-`), dirty **`$Volume`** flags (`0x0001`), active Windows **Fast Startup / `hiberfil.sys`**, **`$LogFile` v2.0** Windows cached metadata, and torn/corrupt MFT headers.
  - Supports Windows 10/11 USB **Quick-Removal v1.1** unclosed journal recovery (`ntfs-3g -o rw,recover`), `windows_names`, Unicode NFC normalization, Safe Eject, **Disable R/W** (switch back to Read-Only), Safe-Quit guard, and automatic dead-loopback NFS orphan cleanup.
- **Built-In SHA-256 Verified Self-Updater:** Separate **Stable** and **Beta** channels with live `0% → 100%` download progress, strict GitHub HTTPS host allowlist, streaming SHA-256 verification, automatic persistent identity preservation, and atomic in-place relaunch.

## Installation (Universal: Apple Silicon & Intel)

Download the latest `UnboundFS-*-macOS-universal.dmg` (and optional `.sha256`) from [GitHub Releases](https://github.com/ish4ra/UnboundFS/releases):

1. Open the `.dmg` and drag **`UnboundFS.app`** into **`Applications`**.
2. **One-Time macOS Setup (Zero Paid Apple Cert Required):**
   - **Gatekeeper (first launch):** Open UnboundFS from Applications. If macOS blocks it, open **System Settings → Privacy & Security → Open Anyway**.
   - **Step 1 — Lock App Identity (1-Time, no password):** Click **Lock App Identity & Relaunch** inside UnboundFS so future updates keep Full Disk Access automatically.
   - **Step 2 — Full Disk Access (1-Time):** Click **Open Full Disk Access** inside UnboundFS, toggle **UnboundFS** ON, and Quit & Reopen.
   - **Step 3 — Passwordless Mode (Optional, 1-Time):** Click **Enable Passwordless Mode (1-Time)** to eliminate repeated macOS password prompts on mounts and ejects.
3. **Using an External NTFS Drive:**
   - Plug in your external NTFS drive — the floating Shear HUD appears automatically (**Keep Read-Only** | **Enable Read/Write**).
   - Keep **Always auto-enable R/W for this drive** enabled if you want future plug-ins of that drive to mount Read/Write automatically with zero clicks.
   - Always click **Eject** or **Disable R/W** before unplugging the drive.

## Supported Platforms

- **macOS 14 Sonoma & macOS 15 Sequoia** (and later), **Apple Silicon (`arm64`) & Intel (`x86_64`)** Universal binaries.

## Project Roadmap & Status

| Phase | Status |
|---|---|
| 0 — Visual identity | **Done.** Approved **Shear (Silver & Ember)** brand system in [`design/brand/`](design/brand/). |
| 1 — Technical feasibility & architecture | **Done.** [`docs/research/phase-1-feasibility.md`](docs/research/phase-1-feasibility.md) & [`docs/architecture/ADR-001-backend-and-safety.md`](docs/architecture/ADR-001-backend-and-safety.md). |
| 2 — `O_RDONLY` inspector, `OpenMacFUSE` spike & Menu Bar App | **Done.** `UnboundFSCore`, `CRawDiskIO`, `NTFSVolumeInspector`, `OpenMacFUSEBackend`, `UnboundFSDriveMonitor`, `UnboundFS.app`. |
| 3 — Guarded Read/Write & Cross-OS CI | **Done (CI + M1 hardware-verified).** Linux `ntfs3`, Microsoft Windows `chkdsk`, live macOS `/dev/rdisk*` + `/dev/disk*`, and M1 `macOS 15.6.1` physical USB R/W verified. |
| 4 — Standalone Universal DMG, In-App Updater, Passwordless & Persistent Identity | **Done (M1 hardware-verified).** Verified Universal `.dmg` + `.sha256`, live `%` self-updater (`Stable`/`Beta`), 1-Time Persistent App Identity, 1-Time Passwordless Mode (`v3`), Auto Plug-In HUD, Remembered Auto-R/W Drives, Sleep/Wake recovery, and orphan loopback NFS cleanup. |
| 5 — `v1.0.0` Stable & Future Filesystems | **In Progress.** Queued: physical Windows PC `chkdsk` verification on a Mac-written USB drive & Intel hardware check before `v1.0.0` Stable; future Linux `ext2/3/4` backend and optional FSKit backend. |

## Building from Source (macOS)

```sh
swift build
swift test

# Build Universal (arm64 + x86_64) statically linked OpenMacFUSE + ntfs-3g 2026.11.30,
# package UnboundFS.app, and create a verified UDZO DMG + SHA-256:
./scripts/build-openmacfuse-ntfs3g.sh .build/openmacfuse-ntfs3g
./scripts/package-app-bundle.sh .build/UnboundFS.app .build/openmacfuse-ntfs3g
./scripts/create-dmg.sh .build/UnboundFS.app .build/dist 0.2.0-beta.7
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
