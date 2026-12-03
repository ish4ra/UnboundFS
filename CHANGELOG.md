# Changelog

All notable changes to **UnboundFS** are documented in this file.

## [0.2.0-beta.1] — Public Beta Milestone

### Added
- **Active OpenMacFUSE R/W Mount Auto-Recovery (`ActiveOpenMacFUSEMountDetector`):** Automatically detects and re-attaches live UnboundFS `OpenMacFUSE + ntfs-3g` Read/Write mounts on app startup, manual refresh, and macOS Sleep/Wake — including volume names containing spaces (e.g., `/Volumes/New Volume`).
- **macOS Sleep/Wake Observers:** Logs sleep/wake events and refreshes external drive & active mount state cleanly upon wake.
- **Auto-Open in Finder Toggle:** New Shear Ember preference in **Settings → Startup & Behavior** to automatically open newly mounted Read/Write drives in Finder (enabled by default).
- **Public Documentation:** Updated `README.md` with Universal install guide, Full Disk Access steps, and transparent Beta status, plus this `CHANGELOG.md`.

### Improved
- Expanded popover scroll area (`maxHeight: 440`) and single-line device subtitle scaling so drive cards never clip detail text.
- Added crisp Shear hairline borders to drive card action buttons (`Finder`, `Read-Only`, `Eject`).

---

## [0.1.0-alpha.5]

### Added
- **Explicit Opt-In Windows Quick-Removal (`$LogFile` v1.1) Recovery:** Distinguishes unclosed `RSTR v1.1` journals (typical of Windows 10/11 USB Quick Removal, with zero dirty bit / hibernation / `v2.0` cache) from hard-blocked `RSTR v2.0` cached metadata and offers an explicit **Recover & Enable R/W** confirmation flow (`ntfs-3g -o rw,recover`).
- Verified physical external NTFS USB Read/Write end-to-end on Apple Silicon M1 (`macOS 15.6.1 Sequoia`).

### Improved
- Replaced native AppKit dropdown menu in Settings with a pure-SwiftUI **Shear Graphite + Ember segmented selector (`Stable` | `Beta`)**.
- Styled the up-to-date update status line and checkmark in **Shear Ember**.

---

## [0.1.0-alpha.4]

### Improved
- Replaced macOS System Blue switches in Settings with custom **Shear Ember (`#FF5A2C`)** toggle switches (`ShearEmberToggleStyle`), Ember section header icons, and capsule badges.
- Added detailed `$LogFile` Page 0 / Page 1 version, LSN, client, and flag diagnostics to safety reports and the 1-click **Copy Diagnostics Log**.

---

## [0.1.0-alpha.3]

### Fixed
- **NTFS `$LogFile` Dual-Restart-Page Inspection:** Inspects both alternating restart pages (Page 0 and Page 1) and evaluates cleanliness on the highest-LSN page matching upstream `ntfs-3g 2026.11.30`.

### Added
- **Live In-App Update Progress Bar (`0% → 100%`):** Streams download bytes (`MB / MB`) via `URLSessionDownloadDelegate` plus SHA-256 verification and install stage progress.
- **First-Run Guided Full Disk Access Setup Card:** Auto-detects missing Full Disk Access on launch and presents **Open Full Disk Access** + **Reveal App** actions.

---

## [0.1.0-alpha.2]

### Added
- **Universal macOS Binaries (`arm64` + `x86_64`):** Single `UnboundFS-*-macOS-universal.dmg` supporting both Apple Silicon and Intel Macs.
- **Raw Block Device Geometry & Sector-Aligned Reads (`CRawDiskIO`):** ABI-safe C `ioctl` wrapper (`DKIOCGETBLOCKCOUNT` / `DKIOCGETBLOCKSIZE`) and automatic sector-aligned `pread` for macOS `/dev/rdisk*` devices, verified live on macOS 15 CI via `hdiutil`.
- **Mounted-Partition `EBUSY` & `/dev/disk*` Mount Fix:** Safely unmounts Apple's read-only mount if `/dev/rdisk*` is busy during inspection (restoring Read-Only if blocked) and passes `/dev/disk*` (`S_ISBLK`) to `ntfs-3g`.
- **1-Click Full Disk Access UX:** Dedicated `fullDiskAccessRequired` diagnostics and 1-click System Settings deep link.
- **GitHub Linguist `.gitattributes`:** Excluded archived design HTML from repository language stats.

---

## [0.1.0-alpha.1]

### Added
- Initial standalone macOS `UnboundFS.app` menu bar app (`Shear` visual identity), strictly `O_RDONLY` `NTFSVolumeInspector`, statically linked `OpenMacFUSE` (MIT) + `ntfs-3g 2026.11.30` (`GPL-2.0-or-later`), guarded Read/Write remount coordinator, SHA-256-verified in-app self-updater (`Stable` & `Beta`), Launch at Login, Safe-Quit guard, 1-click diagnostics, and 4-job cross-OS CI (`Linux`, `macOS 15`, `Linux ntfs3`, `Windows chkdsk`).
