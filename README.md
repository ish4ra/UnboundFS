<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="design/brand/github/readme-banner-dark.png">
    <img alt="UnboundFS — Storage without boundaries." src="design/brand/github/readme-banner-light.png" width="840">
  </picture>
</p>

<p align="center"><b>A free and open-source macOS utility for using Windows and Linux drives on a Mac.</b></p>

> [!IMPORTANT]
> **UnboundFS is in early development (Phase 2a).** No mount driver or end-user release exists yet, and
> nothing in this repository mounts or writes to drives today. Only the strictly read-only pre-mount safety
> inspector (`NTFSVolumeInspector` / `unboundfs-inspect`) is implemented. Never run experimental filesystem
> software on drives holding unbacked-up data.

## Vision

Plugging a Windows-formatted drive into a Mac should just work. UnboundFS aims to become a polished,
native macOS app that lets you use external SSDs, hard drives and USB sticks formatted for Windows
(NTFS first) and, later, Linux (`ext2/3/4`), without buying a commercial driver, disabling SIP, or
requiring a paid Apple Developer membership.

## Goals (planned, not yet implemented unless marked below)

- **Implemented (Phase 2a):** Strictly read-only (`O_RDONLY`) pre-mount NTFS safety inspector (`NTFSVolumeInspector`) and `unboundfs-inspect` CLI detecting BitLocker (`-FVE-FS-`), dirty `$Volume` flags, unclean `$LogFile` journals, active `hiberfil.sys` Windows Fast Startup/hibernation, and truncated/malformed headers
- **Planned (Phase 2b–3):** Guarded NTFS read/write via **`OpenMacFUSE` (MIT) + `ntfs-3g 2026.11.30`** behind a backend-agnostic core (keeping Apple FSKit pluggable as an optional future backend)
- **Planned (Phase 2c):** Drive detection, mounting, unmounting, plain-language read-only explanations, and safe eject from a native Swift menu bar app
- **Planned (Phase 5):** Linux `ext2/3/4` (and evaluating `btrfs`/`XFS`); HFS+ is already handled natively by macOS and `hfsprogs` is excluded due to APSL 2.0 GPL incompatibility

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
| 2a — Core scaffold & read-only inspector | **Implemented.** `UnboundFSCore`, `NTFSVolumeInspector`, `unboundfs-inspect` CLI, unit tests, and disposable-image CI. |
| 2b–3 — Backend spike, menu bar app & guarded writes | Not started; gated on Phase 2a review and disposable `hdiutil` image validation. |

## Phase 2a: Read-only NTFS safety inspector CLI

`unboundfs-inspect` opens a disposable raw NTFS partition image strictly read-only (`O_RDONLY`), verifies
structural bounds, and reports whether the volume is eligible for explicit opt-in read/write, forced
read-only, or refused:

```sh
swift build
swift test

# Inspect a disposable NTFS disk image (never touches physical drives)
.build/debug/unboundfs-inspect /path/to/disposable-ntfs.img
.build/debug/unboundfs-inspect /path/to/disposable-ntfs.img --json
```

Exit codes:
- `0` — `eligibleForReadWrite` (still defaults to `readOnly` until explicit user opt-in)
- `10` — `forcedReadOnly` (dirty `$Volume`, active `hiberfil.sys`, unclean `$LogFile`, or corrupted metadata)
- `20` — `refused` (BitLocker `-FVE-FS-`, non-NTFS, truncated/invalid boot sector, or unreadable file)
- `2` — invalid CLI arguments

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
