# ADR-001: Filesystem Backend Strategy, Licensing, and Pre-Mount Safety Gates

- **Status:** Accepted (2026-12-01)
- **Owners:** Ishara Lakshan (`ish4ra`)
- **Related:** [Phase 1 Technical Feasibility Report](../research/phase-1-feasibility.md)

---

## 1. Context

UnboundFS is a free and open-source native macOS utility for accessing external Windows drives (NTFS first) and, later, Linux drives (`ext2/3/4`, and potentially `btrfs`/`XFS`). The project operates under four hard constraints:

1. **Free & Open-Source (`GPL-2.0-or-later`):** All core and bundled components must be compatible with GNU GPL v2.0 or later. No proprietary runtime binaries, paid tiers, accounts, or telemetry.
2. **Apple Silicon macOS without a paid Apple Developer Program account:** Must be buildable and runnable on Apple Silicon Macs without requiring a paid Apple Developer membership or provisioning profile by default.
3. **No System Security Degradation:** Must **never** require disabling System Integrity Protection (SIP), enabling Reduced Security in Recovery, or installing third-party kernel extensions (kexts).
4. **Data Integrity First:** Must default to read-only, require explicit user opt-in for writes, enforce strict pre-mount safety gates, and fail closed on I/O errors or surprise drive removal.

---

## 2. Decisions

### 2.1 Primary Write Backend Candidate: `OpenMacFUSE` (MIT) + `ntfs-3g 2026.11.30` (`GPL-2.0-or-later`)
- **Decision:** Adopt [`ntfstool/openmacfuse`](https://github.com/ntfstool/openmacfuse) (MIT, clean-room C static library implementing an in-process localhost NFSv4.0 FUSE 2.x server) paired with [`tuxera/ntfs-3g`](https://github.com/tuxera/ntfs-3g) (`2026.11.30`, `GPL-2.0-or-later`) as the primary write-capable backend candidate.
- **Rationale:**
  - Links statically (`libopenmacfuse.a`) and mounts via macOS's built-in `mount_nfs` client with **zero kernel extensions, zero SIP/Reduced Security changes, zero separate FUSE installer, and zero restricted Apple entitlements**.
  - Both `OpenMacFUSE` (MIT) and `ntfs-3g` (`GPL-2.0-or-later`) are fully compatible with UnboundFS's `GPL-2.0-or-later` license.
  - Known tradeoffs (NFS volume semantics without macOS Trash, one-time macOS "network volumes" permission prompt, admin authorization to unmount Apple's R/O mount and open raw `/dev/rdiskNsM`, and verifying macOS 15.6.1 / 26 behavior via disposable-image spikes) are accepted and explicitly tracked for Phase 2b validation.

### 2.2 Backend-Agnostic Core (`UnboundFSCore`)
- **Decision:** Decouple pre-mount volume safety inspection (`VolumeInspecting`), mount policy (`MountPolicy`), and mount execution (`MountBackend`) from any specific macOS mounting technology.
- **Rationale:**
  - Keeps **Apple FSKit (`FSUnaryFileSystem`)** cleanly pluggable as an optional future backend if a paid Apple Developer Program membership (`com.apple.developer.fskit.fsmodule` provisioning profile) is acquired later.
  - Supports a pure **Read-Only Companion** mode (Apple's built-in read-only NTFS + UnboundFS diagnostics + safe eject) as an unconditional safe fallback.
  - Enables future Linux filesystem modules (`ext2/3/4`) to share identical safety reporting and UI contracts.

### 2.3 License & Filesystem Scope
- **Decision:** Confirm **`GPL-2.0-or-later`** across source files (`SPDX-License-Identifier: GPL-2.0-or-later`) and `README.md` while keeping the verbatim GNU GPL v2.0 `LICENSE` text intact. Scope UnboundFS strictly to **NTFS first, followed by Linux `ext2/3/4`** (and later `btrfs`/`XFS`).
- **Explicit Exclusions:**
  - **HFS+ & `hfsprogs`:** macOS already supports HFS+ read/write natively. `hfsprogs` (`diskdev_cmds`) is licensed under **APSL 2.0**, which the FSF explicitly classifies as **incompatible with the GNU GPL**. No `hfsprogs` or custom HFS engine will be included.
  - **FUSE-T:** Closed-source server binary with a proprietary redistribution license; excluded.
  - **macFUSE kernel extension:** Closed-source kext requiring Reduced Security on Apple Silicon; excluded.
  - **Clean-room NTFS write engine:** Rejected due to unacceptable journaling/corruption risk. Clean-room Swift code is strictly limited to read-only inspection (`NTFSVolumeInspector`).

### 2.4 Mandatory Pre-Mount Safety Gates (`NTFSVolumeInspector`)
Every volume must pass a strictly read-only (`O_RDONLY`) pre-mount inspection before any backend may mount it:

| Condition | Safety Verdict | Reason Code | Behavior |
|---|---|---|---|
| Non-NTFS boot sector or malformed BPB | `.refused` | `.notNTFSVolume` / `.invalidBootSector` | Refuse NTFS mount |
| BitLocker OEM ID (`"-FVE-FS-"`) | `.refused` | `.bitLockerEncrypted` | Refuse mount; explain BitLocker is unsupported |
| Out-of-bounds MFT / metadata pointers | `.refused` | `.outOfBoundsMetadata` | Refuse mount (protect against truncated/crafted images) |
| `$Volume` dirty flag (`0x0001`) set | `.forcedReadOnly` | `.dirtyVolume` | Force read-only; instruct user to run `chkdsk` on Windows |
| Active `hiberfil.sys` (`hibr`/`HIBR`/`wake`/`WAKE`) | `.forcedReadOnly` | `.windowsHibernated` | Force read-only; never delete or alter `hiberfil.sys` |
| Unclean `$LogFile` restart area | `.forcedReadOnly` | `.uncleanJournal` | Force read-only; never auto-reset `$LogFile` |
| Corrupted MFT / USA fixup mismatch | `.forcedReadOnly` | `.corruptedMetadata` | Force read-only |
| All checks pass | `.eligibleForReadWrite` | *(none)* | Still mounts **read-only by default** (`MountPolicy.default`); write mode requires explicit per-volume user opt-in |

---

## 3. Consequences

- **Phase 2a (Current):** Builds `UnboundFSCore`, `NTFSVolumeInspector`, `unboundfs-inspect` CLI, unit tests, and GitHub Actions CI (`ubuntu-latest` + `macos-15`) validating real disposable `mkntfs` images — with zero paid Apple Developer account requirements and zero physical drive access.
- **Phase 2b (Next Gate):** Disposable `hdiutil` image spike of `OpenMacFUSE` + `ntfs-3g 2026.11.30` on Apple Silicon macOS 15.6.1 before any physical drive testing.
