<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="design/brand/github/readme-banner-dark.png">
    <img alt="UnboundFS — Storage without boundaries." src="design/brand/github/readme-banner-light.png" width="840">
  </picture>
</p>

<p align="center"><b>A free and open-source native macOS utility for using Windows (NTFS) and future Linux drives on a Mac — no kexts, no SIP disable, no paid license.</b></p>

<p align="center">
  <a href="https://github.com/ish4ra/UnboundFS/releases/latest"><img src="https://img.shields.io/github/v/release/ish4ra/UnboundFS?include_prereleases&label=Public%20Beta&color=FF5A2C&style=flat-square" alt="Latest Public Beta"></a>
  <img src="https://img.shields.io/badge/macOS-14%20%2B%2015%20Universal-25282E?style=flat-square&logo=apple&logoColor=white" alt="macOS 14 and 15 Universal">
  <img src="https://img.shields.io/badge/Zero%20Kext-SIP%20Safe-25282E?style=flat-square" alt="Zero Kext, SIP Safe">
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-GPL--2.0--or--later-25282E?style=flat-square" alt="GPL-2.0-or-later"></a>
</p>

> [!IMPORTANT]
> **UnboundFS is in Public Beta (`v0.2.0-beta.8`).** Physical external NTFS USB Read/Write, 1-Time
> Persistent App Identity (preserving Full Disk Access across updates), 1-Time Passwordless Mode,
> zero-click Remembered Drive Auto-R/W, and zero-password in-app updates have been verified on Apple
> Silicon M1 (`macOS 15.6.1 Sequoia`), alongside all 4 automated cross-OS CI verification jobs
> (`ubuntu-latest`, `macos-15` Universal `arm64 + x86_64` live `/dev/rdisk*` + `/dev/disk*` +
> passwordless + persistent signing, Linux kernel `ntfs3`, and Microsoft Windows `chkdsk`).
> Physical Windows PC cross-OS verification on a real USB stick is queued before `v1.0.0` Stable.
> Always keep backups of important data before enabling write mode.

## Why UnboundFS?

| Feature | UnboundFS | Paid Drivers (Paragon / Tuxera) | Traditional FUSE / Mounty |
| :--- | :---: | :---: | :---: |
| **100% Free & Open Source (`GPL-2.0-or-later`)** | Yes | No (paid license) | Partial / Mixed |
| **No Kernel Extensions & No Reduced Security / SIP Disable** | Yes (`OpenMacFUSE`) | Usually requires kext / Reduced Security | Requires macFUSE kext or Apple hidden rw mount |
| **Strict `O_RDONLY` Pre-Mount NTFS Safety Gate** | Yes (blocks BitLocker, dirty `$Volume`, `hiberfil.sys`, `$LogFile v2.0`) | Built-in | Varies / manual |
| **Native SwiftUI Menu Bar App (Apple Silicon + Intel)** | Yes | Yes | Varies |
| **Optional Passwordless Mode + Persistent FDA Across Updates** | Yes (zero 24/7 daemons) | Yes (uses system daemon) | No |

## Highlights

- **100% Free & Open Source (`GPL-2.0-or-later`):** Zero paid tiers, zero subscriptions, zero accounts, zero telemetry.
- **Zero Kernel Extensions & Zero SIP Disable:** Runs completely in user space via statically linked **`OpenMacFUSE`** (MIT, in-process localhost NFSv4.0 loopback) + **`ntfs-3g 2026.11.30`** (`GPL-2.0-or-later`). Works on Apple Silicon and Intel Macs with standard macOS security enabled.
- **Universal macOS App (`arm64` + `x86_64`):** Native SwiftUI + AppKit menu bar app styled in **Shear (Silver & Ember)** — not an Electron or web wrapper.
- **Seamless Plug-In UX (Zero Repeated Prompts):**
  - **Automatic Floating Plug-In HUD:** Plug in an external NTFS drive while UnboundFS runs in the background for a dynamically sized Shear HUD (**Keep Read-Only** | **Enable Read/Write**).
  - **Remember This Drive (Auto-Enable R/W):** Opt in per drive (matched by hardware Volume UUID with name/capacity fallback) to automatically run safety checks and enable Read/Write on every future plug-in.
  - **Optional 1-Time Passwordless Mode:** Enter your Mac password once to install root-locked helpers under `/usr/local/libexec/unboundfs/` + a strictly scoped `visudo`-validated `/etc/sudoers.d/unboundfs` rule — zero repeated password prompts and zero background daemons, removable in 1 click.
  - **1-Time Persistent App Identity:** Creates an isolated per-Mac local signing keychain (`~/Library/Application Support/UnboundFS/signing/`) so **macOS Full Disk Access survives every future in-app update** without a paid Apple Developer certificate.
- **Data Integrity First (`O_RDONLY` Pre-Mount Safety Gate):**
  - External NTFS volumes always default to **Read-Only** until you opt in.
  - Inspects raw `/dev/rdisk*` partitions strictly `O_RDONLY` before unmounting or enabling writes.
  - Hard-blocks **BitLocker** (`-FVE-FS-`), dirty **`$Volume`** flags (`0x0001`), active Windows **Fast Startup / `hiberfil.sys`**, **`$LogFile` v2.0** Windows cached metadata, and torn/corrupt MFT headers.
  - Supports Windows 10/11 USB **Quick-Removal v1.1** unclosed journal recovery (`ntfs-3g -o rw,recover`), `windows_names`, Unicode NFC normalization, Safe Eject, **Disable R/W** (switch back to Read-Only), Safe-Quit guard, and automatic dead-loopback NFS orphan cleanup.
- **Built-In SHA-256 Verified Self-Updater:** Separate **Stable** and **Beta** channels with live `0% → 100%` download progress, strict GitHub HTTPS host allowlist, streaming SHA-256 verification, automatic persistent identity preservation, and atomic in-place relaunch.

## Installation (Universal: Apple Silicon & Intel)

### Option 1 — Homebrew (Recommended)

Installs the latest verified Universal DMG via [`ish4ra/homebrew-tap`](https://github.com/ish4ra/homebrew-tap) and avoids macOS Gatekeeper quarantine prompts automatically:

```sh
brew install --cask --no-quarantine ish4ra/tap/unboundfs
```

### Option 2 — Direct DMG Download

Download the latest `UnboundFS-*-macOS-universal.dmg` (and optional `.sha256`) from [GitHub Releases](https://github.com/ish4ra/UnboundFS/releases):

1. Open the `.dmg` and drag **`UnboundFS.app`** into **`Applications`**.
2. **Gatekeeper (first launch — free open-source build without a paid Apple Developer cert):**
   - Open UnboundFS from Applications. If macOS blocks it, open **System Settings → Privacy & Security → Open Anyway**.
   - On macOS 15 Sequoia, if Gatekeeper says *"UnboundFS is damaged and can't be opened"*, clear the browser quarantine attribute once in Terminal:
     ```sh
     xattr -cr /Applications/UnboundFS.app
     ```

### One-Time In-App Setup

1. **Lock App Identity (1-Time, no password):** Click **Lock App Identity & Relaunch** inside UnboundFS so future in-app updates preserve macOS Full Disk Access automatically.
2. **Full Disk Access (1-Time):** Click **Open Full Disk Access**, toggle **UnboundFS** ON, then Quit & Reopen (required by macOS to read `/dev/rdisk*` raw NTFS partitions).
3. **Passwordless Mode (Optional, 1-Time):** Click **Enable Passwordless Mode (1-Time)** to skip macOS password prompts on future mounts, Disable R/W, and Safe Eject.

### Daily Use

- Plug in an external NTFS drive — the floating Shear HUD appears automatically (**Keep Read-Only** | **Enable Read/Write**).
- Keep **Always auto-enable R/W for this drive** enabled if you want future plug-ins of that drive to mount Read/Write automatically with zero clicks (and without auto-opening Finder unless you enable that in Settings).
- Always click **Eject** or **Disable R/W** before unplugging the drive.

## FAQ & Security Transparency

- **Why does Finder show `127.0.0.1` under Locations while an NTFS drive is mounted R/W?**
  OpenMacFUSE enables kext-free, SIP-safe NTFS Read/Write by running a local in-process NFSv4.0 server on `127.0.0.1` and mounting it with Apple's built-in `mount_nfs`. macOS Finder automatically lists `127.0.0.1` while an NFS mount is active and removes it when you click **Eject** or **Disable R/W**. To hide `127.0.0.1` even while mounted, uncheck **Finder → Settings → Sidebar → Locations → Connected servers**.
- **Why does macOS Gatekeeper warn on direct DMG downloads?**
  UnboundFS is 100% free and open source without a paid \$99/year Apple Developer Program certificate. Every release binary is compiled transparently in public GitHub Actions workflows with a published `.sha256` checksum so you can verify downloads or build from source yourself.
- **Does UnboundFS install a 24/7 background root daemon?**
  No. There are zero `launchd` daemons or kernel extensions. Optional **Passwordless Mode** installs a single root-owned (`root:wheel 0755`) script + bundled binaries under `/usr/local/libexec/unboundfs/` with a strictly scoped `visudo`-validated rule in `/etc/sudoers.d/unboundfs` (it rejects `disk0`/internal drives, ignores caller binary paths, and can be removed in 1 click).
- **How do I report a bug?**
  Open **UnboundFS → Settings → Copy Diagnostics Log** (sanitized — zero passwords or secrets) and paste it into a [GitHub Bug Report](https://github.com/ish4ra/UnboundFS/issues/new/choose).

## Clean Uninstall

1. Inside UnboundFS **Settings**, click **Remove Passwordless Mode** and **Remove Local Signing Identity** (if enabled), then **Quit** UnboundFS.
2. Delete `/Applications/UnboundFS.app` (or if installed via Homebrew, run `brew uninstall --cask --zap unboundfs`).
3. Optional Terminal verification / manual full cleanup:
   ```sh
   sudo rm -rf /usr/local/libexec/unboundfs /etc/sudoers.d/unboundfs
   rm -rf ~/Library/Application\ Support/UnboundFS ~/Library/Preferences/io.github.ish4ra.UnboundFS.plist
   ```

## Supported Platforms

- **macOS 14 Sonoma & macOS 15 Sequoia** (and later), **Apple Silicon (`arm64`) & Intel (`x86_64`)** Universal binaries.

## Project Roadmap & Status

| Phase | Status |
|---|---|
| 0 — Visual identity | **Done.** Approved **Shear (Silver & Ember)** brand system in [`design/brand/`](design/brand/). |
| 1 — Technical feasibility & architecture | **Done.** [`docs/research/phase-1-feasibility.md`](docs/research/phase-1-feasibility.md) & [`docs/architecture/ADR-001-backend-and-safety.md`](docs/architecture/ADR-001-backend-and-safety.md). |
| 2 — `O_RDONLY` inspector, `OpenMacFUSE` spike & Menu Bar App | **Done.** `UnboundFSCore`, `CRawDiskIO`, `NTFSVolumeInspector`, `OpenMacFUSEBackend`, `UnboundFSDriveMonitor`, `UnboundFS.app`. |
| 3 — Guarded Read/Write & Cross-OS CI | **Done (CI + M1 hardware-verified).** Linux `ntfs3`, Microsoft Windows `chkdsk`, live macOS `/dev/rdisk*` + `/dev/disk*`, and M1 `macOS 15.6.1` physical USB R/W verified. |
| 4 — Standalone Universal DMG, Self-Updater, Passwordless & Persistent Identity | **Done (M1 hardware-verified).** Verified Universal `.dmg` + `.sha256`, Homebrew Tap, live `%` self-updater (`Stable`/`Beta`), 1-Time Persistent App Identity, 1-Time Passwordless Mode (`v3`), dynamic Auto Plug-In HUD, Remembered Auto-R/W Drives, Sleep/Wake recovery, and orphan loopback NFS cleanup. |
| 5 — `v1.0.0` Stable & Future Filesystems | **In Progress.** Queued: physical Windows PC `chkdsk` verification on a Mac-written USB drive & Intel hardware check before `v1.0.0` Stable; future Linux `ext2/3/4` backend and optional FSKit backend. |

## Building from Source (macOS)

```sh
swift build
swift test

# Build Universal (arm64 + x86_64) statically linked OpenMacFUSE + ntfs-3g 2026.11.30,
# package UnboundFS.app, and create a verified UDZO DMG + SHA-256:
./scripts/build-openmacfuse-ntfs3g.sh .build/openmacfuse-ntfs3g
./scripts/package-app-bundle.sh .build/UnboundFS.app .build/openmacfuse-ntfs3g
./scripts/create-dmg.sh .build/UnboundFS.app .build/dist 0.2.0-beta.8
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
