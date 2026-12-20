# Changelog

All notable changes to **UnboundFS** are documented in this file.

## [0.3.0-beta.1] — Pro Reliability, NTFS Engine Hardening & Daily-Driver macOS UX

### Added
- **Smart "What's Blocking Eject?" Blocker Detector (`VolumeProcessInspector`):** When Eject or Disable R/W hits `Resource busy`, UnboundFS runs a fast, deadlock-free `/usr/sbin/lsof -w -n -P -F pcn` probe to show the exact blocking apps/processes (with friendly names for `mds_stores`, `QuickLookSatellite`, etc., open file counts, and relative file paths), lets you gently quit regular GUI apps via `NSRunningApplication.terminate()`, and provides a 1-click **Retry** button.
- **Opt-In AppleDouble-Verified macOS Junk Cleaner (`MacOSMetadataCleaner`):** Removes `.DS_Store`, AppleDouble-verified `._*` sidecars (strictly validating the 4-byte `00 05 16 07` magic header so ordinary user files are never touched), and root `.Trashes` / `.TemporaryItems` / `.fseventsd` / `.Spotlight-V100` directories without ever following symlinks. Available on-demand inside each drive's **Details & Tools** drawer and as an opt-in **Clean before ejecting** toggle in Settings (default OFF).
- **Collapsible "Details & Tools" Drawer & 6-Gate Safety Checklist:** Every drive card now includes an expandable drawer showing live pass/warning/fail status for all 6 read-only safety gates (`Boot Sector`, `$MFT`, `$Volume Dirty Bit`, `$LogFile`, `Fast Startup`, `BitLocker`), NTFS structural metadata (NTFS version, cluster/sector/MFT sizes, serial), and 1-click **Clean macOS Junk**, **Copy Path**, **Copy Safety Report**, and **Re-Inspect** actions.
- **Multi-Drive Bulk Actions & Simultaneous Plug-In Queue:** Added a **Disable All R/W** / **Eject All** bar when 2+ NTFS volumes are connected, a plug-in queue so multi-partition NTFS SSDs and USB hubs never drop the second drive when plugged in together, and automatic sibling R/W partition unmounting on whole-disk Safe Eject.
- **Live Event Log Viewer, `.md` Diagnostics Export & Per-Drive Auto-R/W Manager:** Expanded Settings with an inline scrollable live event log, **Save `.md…`** export (`NSSavePanel`), **Clear** log action, enriched readiness diagnostics (Full Disk Access, Passwordless Helper, Persistent App Identity, Theme), and individual `×` forget controls for each remembered auto-R/W drive.
- **Menu Bar Active R/W Count & 1-Click Setup Relaunch:** Shows a compact native active R/W count alongside the Shear menu bar icon when drives are mounted Read/Write, and adds a clean **Relaunch** button inside the Full Disk Access setup banner.

### Hardened & Fixed
- **NTFS `$ATTRIBUTE_LIST` (`0x20`) Extension-Record Inspection (`NTFSMFTParser`):** Upgraded the bounds-checked, cycle-guarded NTFS inspector to follow `$ATTRIBUTE_LIST` extension MFT records and merge multi-extent non-resident runs sorted by `lowestVCN` across `$Volume`, `$LogFile`, root directory (`$I30`), and `hiberfil.sys` — closing a real-world Windows system-drive edge case where fragmented root directories store `hiberfil.sys` in extension records.
- **macOS 15 TCC Permission & `umount` Preservation Across `.app` Icon Swaps:** Replaced live in-place `FileManager.replaceItemAt` on `/Applications/UnboundFS.app` (which caused macOS 15 Sequoia `tccd` to invalidate the running process's unlinked bundle vnode, triggering false Full Disk Access prompts and `umount: Operation not permitted` on Eject) with clean detached swap-and-relaunch (`stageIconSwapAndRelaunchCurrentApp`), guarded by active R/W mounts.
- **Exact Mount-Point Matching in Privileged Helper (`unboundfs-privileged-mount.sh`):** Replaced substring `grep` matching with exact `awk` field/suffix matching so mount names like `/Volumes/Backup` never collide with `/Volumes/Backup 2` (kept Passwordless Helper schema at `v4` — zero password prompt on update).
- **Status Banner Preservation, Ghost Unmounted Drive Pruning & Live Popover UX:** Fixed `switchToReadOnly` / `safeEject` overwriting success banners via `refresh(updateBanner: false)`, pruned disconnected unmounted ghost drives in `DiskArbitrationMonitor.refreshNow()`, refreshed live R/W free-space capacity bars whenever the popover opens, added `ScrollViewReader` auto-scroll on alerts/confirmations, collapsed repeated spaces in sanitized volume names, and expanded GitHub Releases polling (`per_page=50`) so Stable releases are never hidden behind pre-releases.

---

## [0.2.0-beta.12] — Unified Dark/Light Theme & Icon Switcher + Native External Drive Desktop Icon

### Improved
- **Simplified Appearance & App Icon Settings:** Moved **Appearance & App Icon** to the lower Settings section and unified it into two clean **Dark** (default) and **Light** cards — clicking **Light** or **Dark** switches both the entire UnboundFS interface and the macOS `.app` icon together in one click (removed redundant third `Auto` icon tile).

### Fixed
- **Native macOS External Drive Icon on Desktop Shortcuts:** Updated `DesktopVolumeShortcutManager` to load Apple's real external/removable drive icons from `IOStorageFamily.kext` (`External.icns` / `Removable.icns`, falling back to `/` volume disk icon) and notify Finder immediately so active R/W drives on Desktop display a real macOS External Drive icon instead of a blue folder.

---

## [0.2.0-beta.11] — Fix Startup Hang ("Application Is Not Responding") Pipe Deadlock

### Fixed
- **Critical Launch Deadlock (`SystemProcessRunner` POSIX 64 KB Pipe Buffer):** Fixed a deadlock where `Process.waitUntilExit()` ran before draining `stdout`/`stderr` pipes. On Macs with many open apps or browser tabs where `/bin/ps -axo args` exceeded macOS's 64 KB pipe buffer, `UnboundFS` hung on launch during initial active-mount detection (`"You can't open the application UnboundFS because it is not responding"`). All subprocess runners (`SystemProcessRunner`, `InAppUpdater`, `PersistentCodeSigner`) now drain `stdout` and `stderr` concurrently before `waitUntilExit()`, verified with a 256 KB stdout + 256 KB stderr automated CI regression test.

---

## [0.2.0-beta.10] — Light & Dark Shear Theme + Dynamic macOS App Icon Switcher

### Added
- **Light, Dark & System UI Themes (`AppAppearanceMode` + Adaptive `ShearTheme`):** Switch seamlessly between **Dark**, **Light**, and **System** appearances in **Settings → Appearance & App Icon**. Every Shear (Silver & Ember) surface, card border, secondary control, toggle, and floating Plug-In HUD adapts cleanly across Light and Dark modes.
- **Code-Sign-Safe Dynamic macOS App Icon Switching (`AppIconManager` + `PersistentCodeSigner`):** Bundles both official Retina `.icns` variants (`AppIcon.icns` Light & `AppIcon-dark.icns` Dark) plus 1024 px PNG previews. Choose **Auto** (linked automatically to Light / Dark / System theme), **Light**, or **Dark** right in Settings. Updates the running `NSApplication` icon immediately for every user, and when Persistent App Identity is active, atomically updates `CFBundleIconFile` and re-signs a staged bundle with your persistent local certificate (zero resource-fork/FinderInfo detritus, `codesign --verify --deep --strict` clean, byte-identical Designated Requirement, and preserved automatically across future in-app updates).
- **Automatic Theme Sync:** Observes `AppleInterfaceThemeChangedNotification` when set to `System` + `Auto`, keeping both the UI and `.app` icon synchronized automatically with macOS appearance changes.
- **CI Signing Verification (`test-macos-persistent-signing.sh` Step 6):** Added automated macOS 15 CI verification confirming that swapping `CFBundleIconFile` (`AppIcon` ↔ `AppIcon-dark`) and re-signing with Persistent App Identity passes `codesign --verify --deep --strict` with a byte-identical Designated Requirement.

---

## [0.2.0-beta.9] — Zero `127.0.0.1` Sidebar Clutter, Auto Desktop Drive Icons & Live R/W Free Space

### Added
- **Zero `127.0.0.1` Finder Sidebar Clutter (`-o nobrowse`):** Mounts OpenMacFUSE NFSv4.0 volumes with `nobrowse` (`helperSchemaVersion = v4`) so macOS Finder never displays a confusing `127.0.0.1` computer icon under Locations — works automatically for every user with zero Finder settings changes.
- **Automatic Native Desktop Drive Icons (`DesktopVolumeShortcutManager`):** Active R/W NTFS drives automatically appear right on your Desktop (`~/Desktop/<VolumeName>`) with Apple's native External Drive icon for instant double-click and drag-and-drop access (and Open/Save dialog access via Desktop), and are strictly auto-removed on Eject, Disable R/W, Quit, or unplug (toggleable in **Settings → Show active R/W drives on Desktop**).

### Fixed
- **Live Free-Space Capacity Bar in R/W Mode:** Active OpenMacFUSE R/W drive cards now query live `availableBytes` / `totalBytes` directly from the mounted `/Volumes/<name>` path, displaying real `XX.X GB available` metrics instead of only total capacity.

---

## [0.2.0-beta.8] — Full-App UI Layout Overhaul & Zero-Password Resource Busy Fix

### Fixed
- **Floating Plug-In HUD Dynamic Sizing:** Added live SwiftUI content-height measurement (`HUDContentHeightKey`) so the floating `NSPanel` dynamically resizes anchored to the top-right below the menu bar whenever errors, status text, or journal recovery cards appear — eliminating top/bottom clipping, with long error details bounded in a scrollable box.
- **Menu Bar Popover Clipping & Squished Cards:** Moved all Drives-tab banners and confirmation cards inside a single unified `ScrollView` with adaptive explicit height (`420pt` width) so macOS `MenuBarExtra(.window)` never squishes drive cards into a tiny sliver when banners appear.
- **App-Wide Text Wrapping, Badge Sizing & Button Hit Areas:** Added `.fixedSize(horizontal: false, vertical: true)` across all multi-line text inside `ScrollView`, `.fixedSize(horizontal: true, vertical: false)` on every status pill, full-area `.contentShape(Rectangle())` inside every `Button` label, and label wrapping inside `ShearEmberToggleStyle`.
- **`Resource busy` Auto-Mount Race (Zero Helper Refresh Required):** Seeded live OpenMacFUSE mounts synchronously on launch before DiskArbitration fires, adopted already-live mounts instead of double-mounting, added a 450 ms settle window + 1-time automatic `Resource busy` retry, and formatted user-friendly error messages while keeping Passwordless Helper schema unchanged at `v3` (zero password prompt on update).

### Improved
- Documented in Setup Guide why Finder shows `127.0.0.1` under Locations while OpenMacFUSE R/W is mounted (macOS's automatic sidebar entry for active local NFSv4.0 mounts) and how to hide it anytime in Finder Sidebar settings.

---

## [0.2.0-beta.7] — Dead Loopback NFS Orphan Auto-Cleanup & UI Polish

### Added
- **Managed Mount Registry & Dead Loopback NFS Auto-Cleaner (`cleanup-orphans`):** Tracks UnboundFS mount points in `/var/tmp/unboundfs-managed-mounts.tab` and automatically reaps dead `127.0.0.1:/` loopback NFS stubs whose `ntfs-3g` server exited after an abrupt USB unplug — eliminating duplicate Finder volume entries under `127.0.0.1` and `/Volumes/<name>-2` leftovers.

### Improved
- Renamed the active drive card's `Read-Only` action button to **`Disable R/W`** for unmistakable clarity.
- Shortened the active device subtitle to `/dev/<bsd> · NTFS · Read/Write` so it never truncates on the drive card.
- Bumped Passwordless Helper schema version to `v3` to include `cleanup-orphans`.

---

## [0.2.0-beta.6]

### Improved
- **Auto-Open Finder Default OFF:** Enabling Read/Write no longer pops a Finder window over your workspace by default (still toggleable in **Settings → Startup & Behavior**, or click **Open in Finder** on the floating HUD).
- **Resilient Remembered-Drive Matching:** Hardened `AutoMountDriveStore` with UUID + normalized volume-name & capacity fallback and deferral on transient unnamed Disk Arbitration events, plus automatic Windows Quick-Removal `v1.1` journal recovery for already-remembered drives.
- **Stable Passwordless Helper Schema (`helper.version`):** Replaced per-build binary SHA-256 freshness checks with an explicit schema version so regular app updates never prompt for your Mac password again.
- Guarded `safe-eject` in `unboundfs-privileged-mount.sh` when `/dev/<wholeDisk>` was already unplugged.

---

## [0.2.0-beta.5]

### Added
- **Remember This Drive → Zero-Click Auto-Enable R/W on Plug-In (`AutoMountDriveStore`):** Remembers drives by hardware Disk Arbitration Volume UUID across dynamic BSD changes (`disk4s1` → `disk5s1`). With Passwordless Mode enabled, plugging in a remembered drive runs strict read-only safety gates and enables Read/Write automatically with zero clicks and zero passwords.

### Fixed
- **Floating HUD Button Hit-Testing (`ClickableHUDPanel`):** Fixed borderless `NSPanel` button clicks (`Done`, `Open in Finder`, `Keep Read-Only`, `Enable Read/Write`) so every button responds on the first click even when Finder is frontmost.
- **Ghost Drive Card Elimination:** Filtered `ActiveOpenMacFUSEMountDetector.detectLiveMounts()` and `reconcileDrives()` by live `/dev/<bsd>` existence and added `cleanup-stale` mount stub reclamation.

---

## [0.2.0-beta.4]

### Added
- **1-Time Persistent App Identity (`PersistentCodeSigner` + `PersistentSigningParser`):** Creates an isolated per-Mac local Code Signing keychain (`~/Library/Application Support/UnboundFS/signing/UnboundFS-Signing.keychain-db`, never modifying `login.keychain-db`) and pins `UnboundFS.app` to `identifier "io.github.ish4ra.UnboundFS" and certificate leaf = H"<sha1>"` (zero `cdhash`). `InAppUpdater` automatically re-signs every future update with that exact local identity so **macOS Full Disk Access survives updates permanently** — verified live on `macos-15` CI and M1 hardware.

---

## [0.2.0-beta.3]

### Added
- **Optional 1-Time Passwordless Mode (`unboundfs-passwordless-setup.sh`):** Installs root-owned (`root:wheel 0755`), tamper-proof helper copies under `/usr/local/libexec/unboundfs/` plus a strictly scoped, `visudo`-validated `/etc/sudoers.d/unboundfs` rule — eliminating repeated `osascript` password prompts on every mount, switch to Read-Only, or Safe Eject, with 1-click removal anytime and zero background daemons.

---

## [0.2.0-beta.2]

### Added
- **Automatic Floating Plug-In Read/Write HUD (`DrivePlugInPromptPanel` + `NewDrivePromptTracker`):** Displays a non-activating dark **Shear (Silver & Ember)** HUD beneath the menu bar whenever a new external NTFS drive is plugged in while UnboundFS runs in the background, with full support for in-panel Windows Quick-Removal `v1.1` recovery and a Settings toggle.

---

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
