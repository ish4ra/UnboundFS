<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="design/brand/github/readme-banner-dark.png">
    <img alt="UnboundFS — Storage without boundaries." src="design/brand/github/readme-banner-light.png" width="840">
  </picture>
</p>

<p align="center">
  <b>Your Windows NTFS drives on macOS — with full Read/Write, zero kernel extensions, and zero SIP disable.</b><br>
  Free and open source. No paid license, no account, no telemetry, and no 24/7 background daemon.<br>
  <sub>An open-source native SwiftUI alternative to Paragon NTFS, Tuxera NTFS, and kext-based FUSE drivers.</sub>
</p>

<p align="center">
  <a href="https://github.com/ish4ra/UnboundFS/releases/download/v0.3.0-beta.1/UnboundFS-0.3.0-beta.1-macOS-universal.dmg"><img src="design/brand/github/btn-download-macos.svg" alt="Download for macOS" width="220"></a>&nbsp;&nbsp;<a href="#homebrew"><img src="design/brand/github/btn-install-homebrew.svg" alt="Install with Homebrew" width="220"></a>
</p>

<p align="center">
  <sub>
    Universal (Apple Silicon &amp; Intel) · macOS 14 Sonoma &amp; 15 Sequoia ·
    <a href="https://github.com/ish4ra/UnboundFS/releases">all downloads &amp; SHA-256</a> ·
    <a href="CHANGELOG.md">changelog</a>
  </sub>
</p>

<p align="center">
  <a href="https://github.com/ish4ra/UnboundFS/releases"><img src="https://img.shields.io/github/v/release/ish4ra/UnboundFS?include_prereleases&label=Public%20Beta&color=FF5A2C&style=flat-square" alt="Latest Public Beta"></a>
  <img src="https://img.shields.io/badge/macOS-14%20%2B%2015%20Universal-25282E?style=flat-square&logo=apple&logoColor=white" alt="macOS 14 and 15 Universal">
  <img src="https://img.shields.io/badge/Zero%20Kext-SIP%20Safe-25282E?style=flat-square" alt="Zero Kext, SIP Safe">
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-GPL--2.0--or--later-25282E?style=flat-square" alt="GPL-2.0-or-later"></a>
</p>

> [!IMPORTANT]
> **UnboundFS is in Public Beta (`v0.3.0-beta.1`).** Physical external NTFS USB & SSD Read/Write,
> 1-Time Persistent App Identity (preserving Full Disk Access across updates), 1-Time Passwordless
> Mode, zero-click Remembered Drive Auto-R/W, and zero-password in-app updates have been verified
> on Apple Silicon M1 (`macOS 15.6.1 Sequoia`), while Phase 6 upgrades (NTFS `$ATTRIBUTE_LIST`
> extension-record inspection, open-file Eject blocker detection, AppleDouble-verified macOS junk
> cleaner, TCC-safe detached `.app` icon switching, and 6-gate drive details drawer) are verified
> across all 4 cross-OS CI verification jobs (`ubuntu-latest`, `macos-15` Universal `arm64 + x86_64`
> live `/dev/rdisk*` + `/dev/disk*` + passwordless + persistent signing, Linux kernel `ntfs3`, and
> Microsoft Windows `chkdsk` — 65/65 unit tests passing).
> Physical Windows PC cross-OS verification on a real USB stick is queued before `v1.0.0` Stable.
> Always keep backups of important data before enabling write mode.

---

## Why UnboundFS?

| Feature | UnboundFS | Paid Drivers (Paragon / Tuxera) | Traditional FUSE / Mounty |
| :--- | :---: | :---: | :---: |
| **100% Free & Open Source (`GPL-2.0-or-later`)** | Yes | No (paid license) | Partial / Mixed |
| **No Kernel Extensions & No Reduced Security / SIP Disable** | Yes (`OpenMacFUSE`) | Usually requires kext / Reduced Security | Requires macFUSE kext or Apple hidden rw mount |
| **Strict `O_RDONLY` Pre-Mount NTFS Safety Gate** | Yes (6-gate + `$ATTRIBUTE_LIST`, blocks BitLocker, dirty `$Volume`, `hiberfil.sys`, `$LogFile v2.0`) | Built-in | Varies / manual |
| **Native SwiftUI Menu Bar App (Apple Silicon + Intel)** | Yes | Yes | Varies |
| **Optional Passwordless Mode + Persistent FDA Across Updates** | Yes (zero 24/7 daemons) | Yes (uses system daemon) | No |

---

## Highlights

- **100% Free & Open Source (`GPL-2.0-or-later`):** Zero paid tiers, zero subscriptions, zero accounts, zero telemetry.
- **Zero Kernel Extensions & Zero SIP Disable:** Runs completely in user space via statically linked **`OpenMacFUSE`** (MIT, in-process localhost NFSv4.0 loopback with `nobrowse`) + **`ntfs-3g 2026.11.30`** (`GPL-2.0-or-later`). Works on Apple Silicon and Intel Macs with standard macOS security enabled.
- **Universal macOS App (`arm64` + `x86_64`):** Native SwiftUI + AppKit menu bar app styled in **Shear (Silver & Ember)** with unified Dark & Light themes + code-sign-safe `.app` icon switching — not an Electron or web wrapper.
- **Seamless Daily-Driver UX (Zero Repeated Prompts, Zero `127.0.0.1` Clutter):**
  - **Automatic Desktop Drive Icons:** Active R/W drives appear directly on your **Desktop** with Apple's native External Drive icon while keeping Finder's Locations sidebar free of `127.0.0.1` clutter — and disappear automatically on Eject, Disable R/W, or unplug.
  - **Smart "What's Blocking Eject?" Detector:** When an app or macOS indexer (`Spotlight`, `Quick Look`, etc.) blocks Eject or Disable R/W, UnboundFS identifies the exact processes and open files, lets you gently quit regular GUI apps, and retries in one click.
  - **Opt-In AppleDouble-Verified macOS Junk Cleaner:** Cleans `.DS_Store`, verified `._*` AppleDouble sidecars (`00 05 16 07` magic check), and root `.Trashes` / `.TemporaryItems` / `.fseventsd` / `.Spotlight-V100` on demand or optionally before ejecting — keeping drives spotless for Windows PCs and Smart TVs.
  - **Collapsible Details & Tools Drawer + Multi-Drive Bulk Bar:** Inspect all 6 read-only safety gates & NTFS metadata per drive, copy paths/reports, manage multi-partition SSDs and USB hubs cleanly, and run 1-click **Disable All R/W** or **Eject All**.
  - **Automatic Floating Plug-In HUD & Remember This Drive:** Opt in per drive (with individual forget controls in Settings) to automatically run safety checks and enable Read/Write on every future plug-in.
  - **Optional 1-Time Passwordless Mode + 1-Time Persistent App Identity:** Root-locked helper under `/usr/local/libexec/unboundfs/` (`visudo`-validated rule, zero 24/7 daemons, 1-click uninstall) plus a per-Mac local signing keychain so **macOS Full Disk Access survives every future in-app update**.
- **Data Integrity First (6-Gate `O_RDONLY` Pre-Mount Safety Engine):**
  - External NTFS volumes always default to **Read-Only** until you opt in.
  - Inspects raw `/dev/rdisk*` partitions strictly `O_RDONLY` (including fragmented `$ATTRIBUTE_LIST` extension MFT records) before unmounting or enabling writes.
  - Hard-blocks **BitLocker** (`-FVE-FS-`), dirty **`$Volume`** flags (`0x0001`), active Windows **Fast Startup / `hiberfil.sys`**, **`$LogFile` v2.0** Windows cached metadata, and torn/corrupt MFT headers.
  - Supports Windows 10/11 USB **Quick-Removal v1.1** unclosed journal recovery (`ntfs-3g -o rw,recover`), `windows_names`, Unicode NFC normalization, live R/W free-space reporting, Safe Eject, **Disable R/W**, Safe-Quit guard, and dead-loopback NFS orphan cleanup.
- **Built-In SHA-256 Verified Self-Updater & Live Diagnostics:** Separate **Stable** and **Beta** channels with live `0% → 100%` download progress, streaming SHA-256 verification, automatic persistent identity preservation, inline live event log viewer, and `.md` diagnostics export.

---

## Installation (Universal: Apple Silicon & Intel)

<a id="homebrew"></a>

### Option 1 — Homebrew (Recommended)

Installs the latest verified Universal DMG via [`ish4ra/homebrew-tap`](https://github.com/ish4ra/homebrew-tap) and clears the macOS Gatekeeper quarantine flag in one step:

```sh
brew install --cask ish4ra/tap/unboundfs
xattr -cr /Applications/UnboundFS.app
```

### Option 2 — Direct DMG Download

Download the latest `UnboundFS-*-macOS-universal.dmg` (and optional `.sha256`) using the **Download for macOS** button above or from [GitHub Releases](https://github.com/ish4ra/UnboundFS/releases):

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
- Once enabled, your drive appears right on your **Desktop** with a native External Drive icon (or click **Finder** in the menu bar popover).
- Keep **Always auto-enable R/W for this drive** enabled if you want future plug-ins of that drive to mount Read/Write automatically with zero clicks.
- Always click **Eject** or **Disable R/W** before unplugging the drive.

---

## FAQ & Security Transparency

- **Where does my Read/Write drive appear in Finder?**
  OpenMacFUSE runs a kext-free, SIP-safe local NFSv4.0 bridge with `-o nobrowse` so macOS Finder never clutters your Locations sidebar with `127.0.0.1`. Instead, UnboundFS automatically displays your active R/W drive right on your **Desktop** with a native External Drive icon (toggleable in **Settings → Show active R/W drives on Desktop**), and you can open it anytime from the menu bar popover.
- **Why does macOS Gatekeeper warn on direct DMG downloads?**
  UnboundFS is 100% free and open source without a paid $99/year Apple Developer Program certificate. Every release binary is compiled transparently in public GitHub Actions workflows with a published `.sha256` checksum so you can verify downloads or build from source yourself.
- **Does UnboundFS install a 24/7 background root daemon?**
  No. There are zero `launchd` daemons or kernel extensions. Optional **Passwordless Mode** installs a single root-owned (`root:wheel 0755`) script + bundled binaries under `/usr/local/libexec/unboundfs/` with a strictly scoped `visudo`-validated rule in `/etc/sudoers.d/unboundfs` (it rejects `disk0`/internal drives, ignores caller binary paths, and can be removed in 1 click).
- **How do I report a bug?**
  Open **UnboundFS → Settings → Copy Diagnostics Log** (sanitized — zero passwords or secrets) and paste it into a [GitHub Bug Report](https://github.com/ish4ra/UnboundFS/issues/new/choose).

---

## Clean Uninstall

1. Inside UnboundFS **Settings**, click **Remove Passwordless Mode** and **Remove Local Signing Identity** (if enabled), then **Quit** UnboundFS.
2. Delete `/Applications/UnboundFS.app` (or if installed via Homebrew, run `brew uninstall --cask --zap unboundfs`).
3. Optional Terminal verification / manual full cleanup:
   ```sh
   sudo rm -rf /usr/local/libexec/unboundfs /etc/sudoers.d/unboundfs
   rm -rf ~/Library/Application\ Support/UnboundFS ~/Library/Preferences/io.github.ish4ra.UnboundFS.plist
   ```

---

## Supported Platforms

- **macOS 14 Sonoma & macOS 15 Sequoia** (and later), **Apple Silicon (`arm64`) & Intel (`x86_64`)** Universal binaries.

---

## Project Roadmap & Status

| Phase | Status |
| :--- | :--- |
| **0 — Visual identity** | **Done.** Approved **Shear (Silver & Ember)** brand system in [`design/brand/`](design/brand/). |
| **1 — Technical feasibility & architecture** | **Done.** [`docs/research/phase-1-feasibility.md`](docs/research/phase-1-feasibility.md) & [`docs/architecture/ADR-001-backend-and-safety.md`](docs/architecture/ADR-001-backend-and-safety.md). |
| **2 — `O_RDONLY` inspector, `OpenMacFUSE` spike & Menu Bar App** | **Done.** `UnboundFSCore`, `CRawDiskIO`, `NTFSVolumeInspector`, `OpenMacFUSEBackend`, `UnboundFSDriveMonitor`, `UnboundFS.app`. |
| **3 — Guarded Read/Write & Cross-OS CI** | **Done (CI + M1 hardware-verified).** Linux `ntfs3`, Microsoft Windows `chkdsk`, live macOS `/dev/rdisk*` + `/dev/disk*`, and M1 `macOS 15.6.1` physical USB & SSD R/W verified. |
| **4 — Standalone Universal DMG, Self-Updater, Passwordless & Persistent Identity** | **Done (M1 hardware-verified).** Verified Universal `.dmg` + `.sha256`, Homebrew Tap, live `%` self-updater (`Stable`/`Beta`), 1-Time Persistent App Identity, 1-Time Passwordless Mode (`v4`), zero `127.0.0.1` sidebar clutter (`nobrowse`), auto Desktop drive icons, live R/W free space, dynamic Plug-In HUD, Remembered Auto-R/W Drives, Sleep/Wake recovery, and orphan loopback NFS cleanup. |
| **5 — `v1.0.0` Stable & Future Filesystems** | **In Progress.** Queued: physical Windows PC `chkdsk` verification on a Mac-written USB drive & Intel hardware check before `v1.0.0` Stable; future Linux `ext2/3/4` backend and optional FSKit backend. |

---

## Building from Source (macOS)

```sh
swift build
swift test

# Build Universal (arm64 + x86_64) statically linked OpenMacFUSE + ntfs-3g 2026.11.30,
# package UnboundFS.app, and create a verified UDZO DMG + SHA-256:
./scripts/build-openmacfuse-ntfs3g.sh .build/openmacfuse-ntfs3g
./scripts/package-app-bundle.sh .build/UnboundFS.app .build/openmacfuse-ntfs3g
./scripts/create-dmg.sh .build/UnboundFS.app .build/dist 0.2.0-beta.12
```

See [`docs/research/phase-2b-openmacfuse-spike.md`](docs/research/phase-2b-openmacfuse-spike.md) for details on the pinned static `OpenMacFUSE` + `ntfs-3g 2026.11.30` build, and [`CHANGELOG.md`](CHANGELOG.md) for release history.

---

## Brand — Shear (Silver & Ember)

<table>
  <tr>
    <td align="center" width="136">
      <img src="design/brand/app-icon/png/AppIcon-default-1024.png" width="96" alt="UnboundFS light app icon"><br>
      <sub><b>Light</b></sub>
    </td>
    <td align="center" width="136">
      <img src="design/brand/app-icon/png/AppIcon-dark-1024.png" width="96" alt="UnboundFS dark app icon"><br>
      <sub><b>Dark</b></sub>
    </td>
    <td valign="middle">
      The <b>UnboundFS</b> identity is a storage disc split along a fault line, with the boundary itself exposed in <b>Ember (<code>#FF5A2C</code>)</b>.<br><br>
      Approved palette: <code>#FF5A2C</code> Ember · <code>#121316</code> Ink · <code>#25282E</code> Graphite · <code>#878D97</code> Steel · <code>#D3D7DD</code> Silver · <code>#FBFBFC</code> Paper.<br><br>
      Assets, colours, and usage rules live in <a href="design/brand/"><code>design/brand/</code></a> and the <a href="design/brand/GUIDELINES.md">brand guidelines</a>. Earlier concepts, README backups, and UI snapshots are preserved in <a href="design/archive/"><code>design/archive/</code></a>, <a href="docs/archive/"><code>docs/archive/</code></a>, and <code>archive/*</code> branches.
    </td>
  </tr>
</table>

---

## License & Attributions

- **UnboundFS:** [GNU General Public License v2.0 or later](LICENSE) (`GPL-2.0-or-later`)
- **OpenMacFUSE** ([`ntfstool/openmacfuse`](https://github.com/ntfstool/openmacfuse)): MIT License
- **ntfs-3g 2026.11.30** ([`tuxera/ntfs-3g`](https://github.com/tuxera/ntfs-3g)): `GPL-2.0-or-later`

<sub>Windows is a trademark of Microsoft Corporation; macOS and Finder are trademarks of Apple Inc. UnboundFS is an independent open-source project and is not affiliated with Microsoft, Apple, Tuxera, or Paragon Software.</sub>
