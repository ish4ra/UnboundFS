# UnboundFS — Phase 1 technical feasibility report

**Scope:** free NTFS read/write access to external drives on macOS with Finder integration (plus future Linux ext2/3/4; HFS/HFS+ evaluated and explicitly excluded).
**Status:** Phase 1 complete and updated with 2026-12-01 verified upstream findings and confirmed owner decisions. No application code or physical-drive tests in this document.
**Date:** 24 November 2026 (updated 1 December 2026).

## How to read this report

Every finding is labelled:

| Label | Meaning |
|---|---|
| **✅ Verified** | Stated in a primary source: Apple documentation or an Apple engineer, upstream source or license text |
| **🟡 Reported** | Stated in a third-party project's documentation; plausible but not reproduced by us |
| **❓ Unverified** | Not established; an assumption, conflicting sources, or needs hardware testing |

Nothing in this report was tested on a Mac. Findings marked 🟡 or ❓ must be confirmed in the staged
tests described in section 9 before anything is promised to users.

---

## 1. Summary

1. **Two kext-free, SIP-safe, FOSS NTFS read/write architectures exist on macOS:**
   - **In-process localhost NFSv4.0 FUSE (`ntfstool/openmacfuse`, MIT) + `ntfs-3g 2026.11.30` (GPL-2.0-or-later):** Links a clean-room ~17k-line C static library (`libopenmacfuse.a`) that serves NFSv4.0 locally to macOS's built-in `mount_nfs` client, exposing FUSE 2.x callbacks. Requires **no kernel extension, no SIP/Reduced Security changes, no FSKit restricted entitlement, and no paid Apple Developer Program membership**. ✅ ([ntfstool/openmacfuse](https://github.com/ntfstool/openmacfuse)) Tradeoffs: mounts as a local NFS network volume (no Trash, macOS network-volume prompt), raw block-device access requires admin elevation, and macOS 13–26 are not yet tested upstream 🟡/❓.
   - **Apple FSKit (`FSUnaryFileSystem`) + vendored `libntfs-3g`:** Native local `/Volumes` & Disk Utility integration without a root helper. Several GPL projects (`xntfs`, `ntfs4mac`, `MNtfs`, `ntfstool`) use this 🟡, **but** FSKit extensions require the restricted `com.apple.developer.fskit.fsmodule` entitlement backed by a **paid Apple Developer Program** provisioning profile — ad-hoc and free personal teams cannot load the extension ✅ ([Apple DTS](https://developer.apple.com/forums/thread/817501)).
2. **Upstream `tuxera/ntfs-3g` is actively releasing in 2026:** Verified GitHub releases include `2026.9.28`, `2026.11.23`, and **`2026.11.30`** (GPL-2.0-or-later) ✅.
3. **macOS 15 Sequoia vs. macOS 26 Tahoe for FSKit:** FSKit exists from 15.4, but on macOS 15.x Apple's built-in read-only NTFS driver takes priority on physical disks (`ntfs4mac` and `ntfstool` both report macOS 26+ is needed for FSKit writes 🟡). `OpenMacFUSE` bypasses FSKit driver-priority arbitration by unmounting Apple's R/O mount and mounting via `mount_nfs`, making macOS 15.6.1 R/W worth spiking with disposable disk images first ❓.
4. **HFS / HFS+ & `hfsprogs` are explicitly out of scope:** Modern macOS already provides native HFS+ read/write support ✅, classic HFS (pre-1998) is legacy niche media dropped in macOS 10.15, and `hfsprogs` (`diskdev_cmds`) is licensed under **APSL 2.0**, which the FSF explicitly classifies as **incompatible with the GNU GPL** ✅.
5. **Confirmed Owner Direction (2026-12-01):**
   - **Primary write backend candidate:** `OpenMacFUSE` (MIT) + `ntfs-3g 2026.11.30` (no paid Apple Developer account, no SIP/Reduced Security changes).
   - **Backend-agnostic core:** Abstract volume safety inspection (`VolumeInspecting`) and mount backends so **Apple FSKit** remains a clean optional future backend if a paid Apple Developer membership is ever acquired.
   - **License:** `GPL-2.0-or-later`.
   - **Scope:** Windows NTFS first, followed by Linux filesystems (`ext2/3/4`, later `btrfs`/`XFS`); no custom HFS engine or `hfsprogs`.

---

## 2. Answers to the nine questions

| # | Question | Answer |
|---|---|---|
| 1 | Can physical NTFS volumes be mounted read/write on macOS 15.6.1? | **Via FSKit: unlikely** (Apple's built-in read-only NTFS driver takes priority on physical disks on macOS 15.x 🟡). **Via `OpenMacFUSE` + `ntfs-3g`: plausible, needs spike** (bypasses FSKit driver priority via `mount_nfs`, though upstream has tested macOS 12 and 27 and left macOS 13–26 untested ❓). |
| 2 | Does the same implementation work on macOS 26? | **FSKit:** Yes, all surveyed FSKit NTFS projects target macOS 26 🟡. **`OpenMacFUSE`:** Uses local Unix socket transport on macOS 26+ (127.0.0.1 TCP before) 🟡; needs testing on macOS 15 and 26 ❓. |
| 3 | Signing, entitlement, provisioning and distribution requirements | **OpenMacFUSE:** No FSKit entitlement or provisioning profile; builds with Xcode Command Line Tools; unnotarized apps require one-time Gatekeeper approval in System Settings → Privacy & Security → Open Anyway on Sequoia ✅. **FSKit:** Restricted entitlement + paid team provisioning profile + Developer ID signing/notarization ✅. **macFUSE:** Separate macFUSE install ✅. |
| 4 | Is a free Apple account or ad-hoc signing enough? | **For `OpenMacFUSE` + `ntfs-3g`, read-only tools, and the menu bar app: yes** (with one-time Gatekeeper Open Anyway on Sequoia) ✅. **For FSKit: no** — ad-hoc signing and free personal teams cannot authorize `com.apple.developer.fskit.fsmodule` ✅. |
| 5 | Can GitHub Actions build and meaningfully test each backend? | **Build & engine/inspector tests on disposable `mkntfs` images: yes** on `ubuntu-latest`, `macos-15`, and `macos-26` runners ✅. **Live FSKit mounts on hosted runners: no** (requires System Settings toggle + paid profile) ❓. **`OpenMacFUSE` in-memory smoke tests:** upstream provides `make test` and `tests/m0_smoke.sh` 🟡. Section 11 has the full table. |
| 6 | Security changes, admin rights, external drivers or private APIs? | **OpenMacFUSE:** No SIP or Reduced Security change, no kext, no separate driver install, no private API; requires admin authorization to unmount Apple's R/O mount and open raw `/dev/rdiskNsM` plus one-time macOS "network volumes" permission 🟡. **FSKit:** No SIP/Reduced Security, no root helper, one System Settings extension toggle ✅. **macFUSE kernel:** Reduced Security on Apple Silicon ✅. |
| 7 | Is standalone Finder integration genuinely possible? | **Yes with `OpenMacFUSE`** (single static library, standalone DMG; appears in Finder as a local NFS volume without Trash) 🟡 and **yes with FSKit** (native `/Volumes` + Disk Utility, requires paid Apple Dev membership) 🟡. With macFUSE/FUSE-T, a separate closed/partly-closed install is required. |
| 8 | Can dependencies be legally redistributed in a free GPL app? | **`libntfs-3g` / `ntfs-3g` (GPL-2.0-or-later): yes** ✅. **`OpenMacFUSE` (MIT): yes** ✅. **Sparkle 2 (MIT): yes** ✅. **`hfsprogs` (APSL 2.0): NO** (FSF classifies APSL 2.0 as GPL-incompatible) ✅. **FUSE-T: NO** (closed-source proprietary server) ✅. **macFUSE:** partly closed + BSD clause 4 ✅. Section 6. |
| 9 | Expected performance and reliability limits | `ntfs-3g` is mature and single-threaded per volume 🟡. `OpenMacFUSE` reports 293–313 MB/s sequential USB SSD writes, 45–51 MB RAM, 6–35× faster metadata ops than FUSE-T, and 0.2–0.5 s unmount on surprise unplug 🟡. FSKit adds XPC overhead and is a young API with known bugs 🟡. Section 8. |

---

## 3. Requirement scorecard

Approaches compared:

- **A1.** **`OpenMacFUSE` (MIT) + `ntfs-3g 2026.11.30`** — in-process localhost NFSv4.0 FUSE 2.x static library (**selected primary candidate for no-paid-membership Apple Silicon macOS**)
- **A2.** **Apple FSKit extension + `libntfs-3g`** — Developer ID-notarized DMG (**preserved optional future backend via backend-agnostic core**)
- **B.** UnboundFS app + `ntfs-3g` on **macFUSE's FSKit backend** (user installs macFUSE)
- **C.** `ntfs-3g` on **macFUSE's kernel backend** (classic setup)
- **D.** **microVM**: Linux `ntfs3` driver in a lightweight VM, exported over NFS (`anylinuxfs`-style)
- **E.** **Read-only companion**: Apple's built-in read-only NTFS + UnboundFS `VolumeInspector` & drive manager, no write support

| Requirement | A1 (`OpenMacFUSE`) | A2 (`FSKit`) | B (`macFUSE FSKit`) | C (`macFUSE kext`) | D (`microVM`) | E (`R/O Companion`) |
|---|---|---|---|---|---|---|
| Free and open-source (GPL-2.0-or-later compatible) | ✅ MIT + GPL-2+ | ✅ GPL-2+ | ⚠️ partly closed | ⚠️ closed kext | ✅ (verify per component) | ✅ |
| No paid runtime components | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ |
| No subscriptions, ads, accounts, telemetry | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ |
| No mandatory Homebrew | ✅ | ✅ | ✅ (`.pkg`) | ✅ | ⚠️ could be bundled | ✅ |
| Standalone DMG | ✅ | ✅ | ❌ separate install | ❌ | ✅ | ✅ |
| No kernel extension | ✅ | ✅ | ✅ | ❌ | ✅ | ✅ |
| No disabling SIP | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ |
| No Reduced Security | ✅ | ✅ | ✅ | ❌ on Apple Silicon | ✅ | ✅ |
| **No paid Apple Developer membership** | ✅* | ❌ | ✅* | ✅* | ❓* | ✅* |
| Finder read/write | ⚠️ NFS volume (no Trash) | ✅ native local | ✅ (via macFUSE) | ✅ | ⚠️ NFS network volume | ❌ read-only |
| Physical SSD/HDD/USB drives | ❓ needs Sequoia/Tahoe spike (admin for raw dev) | ✅ on 26 🟡, ❓ on 15 | ❓ undocumented | ✅ | ✅ 🟡 | ✅ |
| Offline | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ |
| Low CPU and memory | ✅ (~45–51 MB 🟡) | ✅ | ⚠️ | ✅ | ❌ VM memory | ✅ |
| Strong data integrity | ✅ `ntfs-3g` + safety gates | ✅ `ntfs-3g` + safety gates | ✅ `ntfs-3g` | ✅ `ntfs-3g` | ⚠️ `ntfs3` | ✅ no writes |

\* Without Developer ID notarization, users must approve the app once in **System Settings → Privacy & Security → Open Anyway** (Sequoia removed the Control-click bypass ✅).

**Summary:** **A1 (`OpenMacFUSE` + `ntfs-3g`)** is the only fully open-source, kext-free, SIP-safe read/write candidate that works without a paid Apple Developer Program membership, trading native Disk Arbitration local-volume semantics for local NFSv4.0 mount semantics and admin authorization for raw block device access. **A2 (FSKit)** remains the cleanest native-Finder long-term backend if a paid Apple Developer membership is acquired later. **E (Read-Only Companion)** is built first as the unconditional safe foundation (Phase 2a `VolumeInspector`).

---

## 4. Backend findings

### 4.1 Apple FSKit

- Introduced in **macOS 15.4**; early releases support only `FSUnaryFileSystem` (one resource, one
  volume), meant for "traditional file systems ... FAT, HFS, and so on". The module's entry point must be
  Swift. ✅ [DTS](https://developer.apple.com/forums/thread/776322)
- Needs the restricted `com.apple.developer.fskit.fsmodule` entitlement and a paid team's provisioning
  profile. ✅ [DTS](https://developer.apple.com/forums/thread/817501)
- The user enables the module in **System Settings → General → Login Items & Extensions → File System
  Extensions**. ✅ [Apple engineer](https://developer.apple.com/forums/thread/776322) Enablement is per user,
  so `sudo mount` does not work 🟡 ([ext4mac](https://github.com/xVanTuring/ext4all/blob/main/ext4mac/README.md)).
  Re-signing or reinstalling resets the enabled state 🟡 ([GHFS](https://github.com/indragiek/GHFS/blob/main/FSKIT.md)).
- Physical disks come in as `FSBlockDeviceResource` (`bsdName`, `blockSize`, direct read/write). 🟡 Manual
  mounting uses `mount -F -t <type> diskNsM <dir>`. ✅ (DTS)
- Disk Arbitration fails to probe FSKit modules on **15.4/15.5** (Apple bug FB17772372), so automount works
  from 15.6. 🟡 ([ntfs4mac](https://github.com/vahidzekic/ntfs4mac))
- macOS 26 adds `FSPathURLResource` and `FSGenericURLResource`. 🟡 (GHFS)
- Known issues and limits 🟡:
  - FSKit offers no way to make the disk flush its own write cache.
  - The kernel side hands the extension up to 8 concurrent writes.
  - Kernel-offloaded I/O has undocumented caching behaviour, and one project found and fixed a data-loss
    bug in it.
  - `fskitd` caches failed probes.
  - Sources: [ext4mac](https://github.com/xVanTuring/ext4all/blob/main/ext4mac/README.md), [GHFS](https://github.com/indragiek/GHFS/blob/main/FSKIT.md).
- The extension runs sandboxed, cannot join App Groups, and the system hands it only the resource it
  mounts. 🟡

### 4.2 NTFS-3G / libntfs-3g

- Upstream: [tuxera/ntfs-3g](https://github.com/tuxera/ntfs-3g). The drivers, ntfsprogs and libntfs-3g are
  all GPL; Debian packages them as GPL-2+. ✅ The exact per-file wording in the 2022.10.3 tree should be
  re-read before release. ❓
- It is the engine behind every FSKit NTFS project found, built **without FUSE** and linked into the
  extension. 🟡
- It is mature (around 15 years in Linux distributions) and handles large files, sparse files and
  Unicode names. Write support for compressed and encrypted (EFS) data is limited or rejected by FSKit
  projects. 🟡
- Not designed for concurrent calls: FSKit projects serialise all I/O per volume. 🟡
- Upstream is actively releasing again in 2026: verified GitHub releases include `2026.9.28`, `2026.11.23`,
  and **`2026.11.30`** (released 30 November 2026, GPL-2.0-or-later) ✅. Security fixes for crafted images
  have been an ongoing upstream focus 🟡, and fuzzing remains part of the test plan (section 9).

### 4.3 macFUSE (including the FSKit backend)

- **Kernel backend:** the default. On Apple Silicon it needs **Reduced Security** with user-managed kernel
  extensions, set in Recovery. It cannot load when macOS boots from an external volume or in VMs. ✅
  ([Getting Started](https://github.com/macfuse/macfuse/wiki/Getting-Started))
- **FSKit backend:** opt-in with `-o backend=fskit`, built on FSKit (macOS 15.4+). It needs no kext and no
  Recovery changes. Documented limits: no notification API, most kernel mount options missing, and I/O
  "not on par" with the kernel backend. ✅ ([FUSE Backends](https://github.com/macfuse/macfuse/wiki/FUSE-Backends))
- Release notes (from search summaries; the pages themselves could not be fetched from this environment):
  - 5.1 added the FSKit backend.
  - 5.3 sped up FSKit reads by up to 15×.
  - 5.5 added read-only FSKit mounts on macOS 26.4+ and worked around an FSKit data-corruption issue on
    macOS 26/27.
  - Status 🟡; [5.5.0 notes](https://macfuse.github.io/2026/10/17/macfuse-5.5.0.html).
- **Not documented:** whether the FSKit backend can give a FUSE file system such as ntfs-3g access to a
  physical block device, and whether a third-party FUSE app needs its own entitlement. ❓
- **License:** BSD-style, with clause 4: *"Redistributions in binary form, bundled with commercial
  software, are not allowed without specific prior written permission."* The kernel extension has been
  closed source since 3.9 (2019); the last fully open release is 3.8.3. ✅
  ([LICENSE](https://github.com/macfuse/macfuse/blob/master/LICENSE.txt), [Open Source Status](https://github.com/macfuse/macfuse/wiki/Open-Source-Status))
- macFUSE itself does not provide NTFS; ntfs-3g on macOS has relied on macFUSE. ✅ ([FAQ](https://github.com/macfuse/macfuse/wiki/Frequently-Asked-Questions))

### 4.4 OpenMacFUSE (`ntfstool/openmacfuse`)

- **Verified live (1 December 2026):** [`ntfstool/openmacfuse`](https://github.com/ntfstool/openmacfuse) is a
  clean-room, **MIT-licensed** (~17,000 lines of C, RFCs 7530/7531/5531/4506) static library
  (`libopenmacfuse.a`) exposing the **FUSE 2.x high-level API** through an in-process localhost **NFSv4.0**
  server mounted with macOS's built-in `mount_nfs` client. ✅
- **No paid Apple Developer account, no kext, no SIP/Reduced Security change:** Builds with Xcode Command
  Line Tools (`make universal`) and links directly into the filesystem driver binary with zero external FUSE
  installers and zero FSKit restricted entitlements. ✅
- **Reported performance & failure behaviour 🟡:**
  - Sequential USB SSD throughput: 293–313 MB/s write, 245–251 MB/s cold read; 6–35× faster metadata
    operations than FUSE-T; bounded 45–51 MB memory footprint.
  - Surprise USB unplug during writes: fails closed and unmounts within 0.2–0.5 s; watchdog (30 s default)
    and guard process prevent hung Finder mounts.
  - Built-in macOS semantics: Unicode NFC normalization (`openmacfuse_nfc=1`), case-insensitive lookup, and
    `adfile` xattr translation avoiding `._` clutter.
- **Known caveats & unverified areas:**
  - Status is **v0.9 preview**: tested upstream on macOS 12 (Intel) and macOS 27 (Apple Silicon);
    **macOS 13–26 (including macOS 15.6.1 Sequoia) are untested** and require a dedicated disposable-image
    spike. ❓
  - Mounted volumes appear as **NFS network volumes** (no macOS Trash, one-time macOS "network volumes"
    permission prompt, slower initial open on 40,000+ file directories). ✅
  - Opening raw `/dev/rdiskNsM` on physical drives after unmounting Apple's built-in read-only NTFS mount
    requires admin elevation (`sudo` / privileged helper). 🟡
  - Callbacks are serialized on one global lock (matching `libntfs-3g`'s single-threaded model). ✅
- **Other FUSE-over-FSKit projects:** `[fusetta](https://github.com/hsorbo/fusetta)` remains an early-stage
  FSKit-backed FUSE project (still requires a paid FSKit provisioning profile).

### 4.5 NTFS4Mac and other open-source FSKit NTFS projects

| Project | Engine | License | Distribution | Notes |
|---|---|---|---|---|
| [ntfs4mac](https://github.com/vahidzekic/ntfs4mac) | FSKit + libntfs-3g 2022.10.3 | GPL-2.0-or-later | Build yourself; paid team required | Work in progress. Read-only on macOS 15 in practice ("use macOS 26 or later for read-write"). Hibernated volumes fall back to read-only. No xattrs or ADS. Tested on RAM disks and images on one Intel Mac only. 🟡 |
| [xntfs](https://github.com/HuanchuanTech/xntfs) | FSKit + ntfs-3g | GPLv2 | Mac App Store | Claims physical drives. On macOS 15 "the built-in NTFS driver may take priority" (provides a Terminal command). Stores xattrs as ADS. Rejects compressed-stream writes. 🟡 |
| [MNtfs](https://github.com/maclifevn/mntfs) | FSKit + libntfs-3g | GPL-2.0 | Developer ID, notarized DMG, Sparkle | Claims 15.4+, Apple Silicon. Strongest safety policy: never resets `$LogFile` or deletes `hiberfil.sys`; read-only when state is unsafe; write-error barrier. Version 0.1. 🟡 |
| [ntfstool](https://github.com/ntfstool/ntfstool), [branchway-ntfs](https://github.com/prashantguleria/branchway-ntfs), [xmac-ntfs](https://github.com/trinhhaox/xmac-ntfs) | FSKit + libntfs-3g | MIT / GPL | Various | `ntfstool` (MIT) confirms macOS 15 keeps Apple's R/O driver on physical disks and FSKit write requires macOS 26+ + paid Apple Developer account. ✅ |

**Observation:** in 2026 several FSKit NTFS projects appeared, all young and all blocked on a paid Apple
Developer Program team for end-user execution. Keeping UnboundFS's core backend-agnostic lets us validate
`OpenMacFUSE + ntfs-3g` immediately without a paid account while preserving an easy future FSKit backend.

### 4.6 Other approaches (FUSE-T, microVM, HFS / HFS+ / `hfsprogs`, scratch engines)

- **[FUSE-T](https://github.com/macos-fuse-t/fuse-t):** kext-free FUSE through a local NFS/SMB server, **but
  the server binary is closed-source** with a restrictive proprietary license forbidding bundling/redistribution
  and commercial use. ✅ Rejected as incompatible with UnboundFS's FOSS/GPL-2.0-or-later commitments.
- **HFS / HFS+ and `hfsprogs`:**
  - **HFS+ (Mac OS Extended)** is **natively supported read/write by macOS** on Apple Silicon (Sequoia/Tahoe)
    with no third-party driver needed. ✅ (Classic pre-1998 HFS Standard was dropped in macOS 10.15 Catalina
    and is out of scope.)
  - **`hfsprogs`** (`diskdev_cmds`, Linux `mkfs.hfsplus`/`fsck.hfsplus`) is licensed under the **Apple Public
    Source License (APSL) 2.0**, which the FSF explicitly classifies as **incompatible with the GNU GPL** ✅
    ([FSF APSL 2.0 opinion](https://www.gnu.org/licenses/license-list.html#apsl2)). Furthermore, `hfsprogs`
    contains formatting/checking utilities rather than a mount driver. **Custom HFS drivers and `hfsprogs`
    are explicitly excluded from UnboundFS.**
- **microVM ([anylinuxfs](https://github.com/nohajc/anylinuxfs)):**
  - Runs Linux under libkrun, mounts the drive with Linux drivers and exports it to macOS over
    localhost NFS. No kext and no security changes. 🟡
  - Needs `sudo` for the raw device and is installed through Homebrew today. 🟡
  - ntfs-3g misbehaves over NFS, while the kernel `ntfs3` driver does not. 🟡
  - Heavy for NTFS, but it is the most realistic route to **btrfs and XFS** later.
- **New NTFS write engine from scratch:** rejected. Rewriting a journaling filesystem's write path is the
  highest-risk option for data integrity. Clean-room Swift parsing is used **only** for strictly read-only
  pre-mount safety inspection (`NTFSVolumeInspector`).

---

## 5. Signing, entitlements and distribution

| Item | OpenMacFUSE + ntfs-3g (A1) | FSKit (A2) | macFUSE (B, C) | Read-only companion (E) |
|---|---|---|---|---|
| Extension entitlement | None ✅ | `com.apple.developer.fskit.fsmodule` (restricted) ✅ | None for the app ❓ | None |
| Provisioning profile | Not required ✅ | Required; paid team ✅ | Not required | Not required |
| Developer ID signing + notarization | Optional (recommended if paid account later) | Required for frictionless install (paid) | Recommended (paid) | Recommended (paid) |
| Without paid membership | Runs after Open Anyway ✅ | Cannot run at all ✅ | Runs after Open Anyway ✅ | Runs after Open Anyway ✅ |
| User steps | One-time Gatekeeper Open Anyway + network-volume prompt | Enable extension in System Settings | Install macFUSE (+ Recovery steps for kernel backend) | None beyond first launch |
| Admin password | Required for raw block device / unmounting Apple R/O mount 🟡 | Optional, for Disk Utility name bundle 🟡 | macFUSE installer | No |

- **Gatekeeper on Sequoia:** Control-click no longer bypasses Gatekeeper; users approve unnotarized apps
  in System Settings → Privacy & Security. ✅ ([Apple](https://developer.apple.com/news/?id=saqachfa))
- **Mac App Store:** possible for FSKit (xntfs ships there 🟡), but it also needs the paid membership, and
  GPL code on the App Store carries a known terms-compatibility risk. Prefer the DMG.
- **Sparkle updates:** EdDSA update signing is free. A smooth update experience still assumes notarized
  builds. ❓

---

## 6. Dependencies and licensing

| Component | License | Compatible with UnboundFS (`GPL-2.0-or-later`)? |
|---|---|---|
| `ntfs-3g` / `libntfs-3g` (`2026.11.30`) | `GPL-2.0-or-later` ✅ | Yes |
| `OpenMacFUSE` (`ntfstool/openmacfuse`) | MIT ✅ | Yes |
| Sparkle 2 | MIT ✅ | Yes |
| Apple system frameworks (FSKit, DiskArbitration, SwiftUI) | System libraries | Yes (GPL system-library exception) |
| `ext4mac` `ext4-core` (future) | `GPL-3.0-or-later` 🟡 | Yes (under `GPL-2.0-or-later`) |
| Linux kernel / `ntfs3` in a VM (future) | `GPL-2.0` | Separate program in the VM image |
| `hfsprogs` (`diskdev_cmds`) | **APSL 2.0** ✅ | **No — FSF classifies APSL 2.0 as GPL-incompatible** (excluded) |
| FUSE-T server | **Proprietary / Closed-source** ✅ | **No** (excluded) |
| macFUSE installer (not chosen) | BSD-style + clause 4, closed kext ✅ | Not linked; partly closed-source |

**Confirmed License Decision (2026-12-01):** **`GPL-2.0-or-later`** (declared in `README.md` and `SPDX-License-Identifier: GPL-2.0-or-later` headers across source files; verbatim GPL-2.0 `LICENSE` text stays intact). This maintains full compatibility with `ntfs-3g` (`GPL-2.0-or-later`), `OpenMacFUSE` (MIT), and future `GPL-3.0-or-later` Linux filesystem modules.

---

## 7. Security implications

- **FSKit:** file-system parsing runs in a sandboxed user-space extension that receives only the device
  it mounts. 🟡 A bug in libntfs-3g triggered by a malicious drive is contained, unlike a kernel driver.
  Crafted-image bugs in ntfs-3g have existed in the past 🟡, so fuzzing is mandatory.
- **No root helper** is needed on the FSKit path; `fskitd` opens the device. 🟡
- **macFUSE kernel backend:** loading a third-party kext and lowering boot security weakens the whole
  system. ✅ Not acceptable as a default.
- **microVM:** runs a full Linux kernel; good isolation, but needs root for raw device access. 🟡
- **Supply chain:** vendor ntfs-3g by exact release tarball and checksum, build from source in CI, publish
  an SBOM. Use no network access at runtime other than optional update checks.

---

## 8. Performance and reliability

- FSKit adds an XPC/kernel round trip per operation, and macFUSE documents FSKit I/O as slower than its
  kext. ✅
- Reported throughput for an FSKit ext4 module on a 10 Gbps USB NVMe:
  - about 424 MB/s for uncached 1 MB writes
  - up to about 997 MB/s with parallel reads and writes 🟡
- NTFS through libntfs-3g will be slower because I/O is serialised.
- **Expectation:** large file copies limited by the USB link; slower creation of many small files and
  slower directory operations than commercial kernel drivers. ❓ To be measured in Phase 2.
- **Reliability risks:**
  - FSKit is young: it arrived in 15.4, Disk Arbitration was broken until 15.6 🟡, and there are reports
    of an FSKit data-corruption issue on macOS 26/27 🟡.
  - FSKit cannot force a drive to flush its write cache 🟡.
  - The engine itself (ntfs-3g) is mature.
- Memory and CPU at idle should be negligible for the FSKit path, since the extension runs only while a
  volume is mounted. ❓

---

## 9. Data integrity and testing strategy

### 9.1 Safety policy: read-only unless provably safe

Before any read/write mount, the extension inspects the volume read-only and **mounts read-only** if any
of these hold:

| Condition | Detection |
|---|---|
| Windows hibernated, or **Fast Startup** active | `hiberfil.sys` present with an active hibernation signature (libntfs-3g has a hiberfile check) |
| Volume marked **dirty** | `$Volume` flags |
| Journal (`$LogFile`) not clean | libntfs-3g logfile check. **Never reset `$LogFile` automatically** (MNtfs policy 🟡; ntfs-3g's recovery options can discard Windows' pending changes) |
| BitLocker | Volume signature: refuse to mount, explain why |
| Unsupported features in use | Compressed or EFS write targets rejected per file; deduplication reparse points read-only |
| Device reports write-protect, or I/O errors | Medium attributes; error barrier |

The app explains every read-only decision in plain language ("Windows did not shut down completely: turn
off Fast Startup or run chkdsk on Windows"), with no option to force writes in the first releases.

### 9.2 Operational safeguards

- **Safe eject:** flush, then `DADiskUnmount` and `DADiskEject`. Refuse while files are open and list the
  apps holding them.
- **Unexpected disconnection:**
  - Stop all writes at the first device error and keep the error until eject (write barrier).
  - On the next mount the volume is dirty, so it mounts read-only until chkdsk has run.
- **Files larger than 4 GB:** native to NTFS. Test 5 GB and 50 GB files, sparse files, and appends across
  4 GB boundaries.
- **Unicode:**
  - NTFS stores UTF-16 names, case-insensitively, using `$UpCase`.
  - Normalise names to NFC on disk so Windows sees the same names (ntfs-3g has a macOS NFC conversion
    option 🟡).
  - Reject Windows-invalid names (`<>:"\|?*`, `CON`, `NUL` and others) with a clear error.
  - Test case-only renames.
- **Permissions and attributes:**
  - No Windows ACL mapping at first. Files appear owned by the logged-in user.
  - Map the read-only and hidden attributes.
  - Store macOS extended attributes and Finder tags in NTFS alternate data streams rather than `._`
    files. Decide this before 1.0, because the on-disk format is hard to change later.
- **Large drives:** GPT disks above 2 TB, 4Kn drives, cluster sizes from 4 KB up to the largest Windows
  supports. Large clusters need verification against libntfs-3g. ❓
- **Concurrency:** one serial I/O queue per volume, because FSKit delivers up to 8 concurrent writes and
  libntfs-3g is not re-entrant 🟡.

### 9.3 Staged validation (no experimental writes on real user drives)

| Stage | Where | What |
|---|---|---|
| 0 | GitHub Actions | Unit tests of the inspector and libntfs-3g bridge on NTFS images created with `mkntfs` |
| 1 | GitHub Actions | Property tests (random operation sequences checked against an in-memory model) and fuzzing of the image parser |
| 2 | GitHub Actions | Cross-validation: images written by UnboundFS checked by Windows `chkdsk` on a Windows runner (raw image → fixed VHD, `Mount-DiskImage`, read-only `chkdsk`), and read back by Linux `ntfs3` |
| 3 | Owner's Mac | **Disk images only** (`hdiutil attach -nomount`), read-only first, then read/write. This exercises the FSKit block-device path but **not** USB bridges, sleep, surprise removal, or Apple's driver priority on physical media |
| 4 | Owner's Mac | A **dedicated, empty test drive** formatted on Windows. Read/write tests, then `chkdsk` on Windows |
| 5 | Test PC or VM | Fast Startup, hibernation and dirty-volume scenarios created on purpose, then plugged into the Mac |
| 6 | Public pre-release | Read-only by default; read/write opt-in per volume with a backup warning |

A disk image attached with `hdiutil` is a real `/dev/diskN` block device, but success there is **not**
proof for external drives. Stage 4 is mandatory before any read/write claim.

---

## 10. Proposed native architecture (backend-agnostic core)

```
UnboundFS.app  (Swift, SwiftUI + AppKit where needed, MenuBarExtra)
 ├─ UnboundFSCore       Shared protocols & models: VolumeInspecting, MountPolicy (.readOnly default), MountBackend
 ├─ NTFSVolumeInspector Pure Swift, O_RDONLY safety checks (boot sector, BitLocker, $Volume, hiberfil.sys, $LogFile)
 ├─ DriveMonitor        Disk Arbitration: appear/disappear, info, unmount, eject
 ├─ UI                  Menu bar, drive list, plain-language read-only explanations, settings
 └─ Updates             Sparkle 2 (optional; EdDSA signed)

Primary Write Backend Candidate (No Paid Apple Dev Account Required):
 └─ OpenMacFUSEBackend  In-process NFSv4.0 FUSE 2.x (ntfstool/openmacfuse, MIT) + ntfs-3g 2026.11.30 (GPL-2.0-or-later)
                        Enforces NTFSVolumeInspector gate before every mount; read-only by default; opt-in R/W

Optional Future Native Backend (If Paid Apple Developer Membership Acquired Later):
 └─ UnboundFSNTFS.appex Apple FSKit FSUnaryFileSystem + shared NTFSVolumeInspector + C bridge + libntfs-3g
```

- **Backend abstraction:** `UnboundFSCore` defines `VolumeInspecting`, `VolumeSafetyReport`, `MountPolicy`
  (strictly `.readOnly` by default), and mount-backend protocols so both the `OpenMacFUSE + ntfs-3g`
  backend and a future `FSKit` extension share the exact same pre-mount safety gates, UI, and diagnostics.
- **Privilege separation:** `NTFSVolumeInspector` and the menu bar UI run unprivileged. On the `OpenMacFUSE`
  path, elevated privileges are scoped narrowly to unmounting Apple's R/O mount and opening raw
  `/dev/rdiskNsM` when mounting a physical volume. On an optional future FSKit path, `fskitd` opens the
  device inside a sandboxed AppEx with no root helper.
- **Packaging:** Universal binary (`arm64` + `x86_64`) standalone DMG; unsigned/ad-hoc distribution uses
  one-time Gatekeeper approval on Sequoia, with Developer ID notarization optional if a paid membership is
  acquired later.

---

## 11. GitHub Actions feasibility

| Task | Feasible? |
|---|---|
| Build Swift packages (`UnboundFSCore`, `NTFSVolumeInspector`, CLI) and run unit tests on `ubuntu-latest` and `macos-15` / `macos-26` | ✅ |
| Disposable NTFS image creation (`mkntfs` 4 KB / 64 KB clusters) and read-only inspector + SHA-256 immutability tests | ✅ |
| Build `OpenMacFUSE` + `ntfs-3g 2026.11.30` and run in-memory smoke tests (`make test`) on `macos-15` / `macos-26` | ✅ |
| Windows `chkdsk` validation on `windows-latest` & Linux `ntfs3` read-back on `ubuntu-latest` | ✅ by design; to verify in Phase 2b/3 |
| Load an FSKit extension and mount a volume on a hosted runner | ❌ needs System Settings toggle and paid FSKit profile |
| Developer ID signing, notarization, DMG | ✅ optional if a paid membership is acquired later |
| Publishing releases | Out of scope until the owner approves |

---

## 12. Confirmed strategy & recommendation (updated 1 December 2026)

**Selected primary architecture (A1 — Backend-Agnostic Core + `OpenMacFUSE` + `ntfs-3g 2026.11.30`):**

- **Core (`UnboundFSCore` + `NTFSVolumeInspector`):** Pure Swift, strictly `O_RDONLY` safety gate enforcing
  read-only by default and explicit per-volume opt-in write mode.
- **Primary write backend candidate:** `ntfstool/openmacfuse` (MIT, in-process localhost NFSv4.0 FUSE 2.x
  static library) linked with `tuxera/ntfs-3g 2026.11.30` (`GPL-2.0-or-later`). Operates on Apple Silicon
  macOS with **no paid Apple Developer Program account, no kext, and no SIP/Reduced Security changes**.
- **Optional future backend (A2 — Apple FSKit):** Kept cleanly pluggable behind the same core abstractions
  should a paid Apple Developer membership or sponsor be acquired in the future.
- **Read-only companion fallback (E):** Unconditionally safe baseline if `OpenMacFUSE` encounters blocking
  issues on macOS 15.6.1 during disposable-image spiking.
- **Scope & License:** Windows NTFS first, followed by Linux filesystems (`ext2/3/4`, later `btrfs`/`XFS`).
  HFS+ is handled natively by macOS and `hfsprogs` is excluded due to APSL 2.0 GPL incompatibility.
  Licensed under **`GPL-2.0-or-later`**.

**Excluded approaches:**
- **macFUSE kernel backend:** Rejected (requires Reduced Security on Apple Silicon; closed-source kext).
- **FUSE-T:** Rejected (closed-source proprietary server binary).
- **`hfsprogs`:** Rejected (APSL 2.0 is GPL-incompatible; macOS already supports HFS+ R/W natively).
- **Clean-room NTFS write engine:** Rejected (unacceptable data-corruption risk).

---

## 13. Decision status & remaining blockers

| # | Item | Status / Type |
|---|---|---|
| B1 | Backend strategy without paid Apple Developer membership | **Resolved (2026-12-01):** Option A (`OpenMacFUSE` + `ntfs-3g 2026.11.30`) primary candidate; FSKit kept optional behind backend abstraction |
| B2 | `OpenMacFUSE` + `ntfs-3g` disposable-image spike on Apple Silicon macOS 15.6.1 | **Pending (Phase 2b):** upstream tested macOS 12 & 27; macOS 15/26 unverified |
| B3 | HFS / `hfsprogs` scope | **Resolved (2026-12-01):** NTFS first + future Linux `ext2/3/4`; no `hfsprogs` or custom HFS engine |
| B4 | License variant | **Resolved (2026-12-01):** `GPL-2.0-or-later` |
| B5 | Extended attributes: `adfile` / NTFS alternate data streams vs `._` files | Design decision before 1.0 |
| B6 | Test equipment: dedicated empty USB drive + Windows PC or VM | Owner (Stage 4–5 hardware validation) |
| B7 | Privileged raw block-device helper UX for physical drives (`OpenMacFUSE` path) | Design/security review in Phase 2b/2c |
| B8 | Optional future FSKit backend if paid Apple Developer membership acquired | Deferred (supported by backend abstraction) |

---

## 14. Phased roadmap (each phase ends at an owner approval gate)

| Phase | Deliverables | Needs paid Apple membership? |
|---|---|---|
| **2a — Core scaffold & read-only inspector** | `ADR-001`, Swift package (`UnboundFSCore`, `NTFSVolumeInspector`, `unboundfs-inspect` CLI), unit + disposable `mkntfs` image CI on `ubuntu-latest` and `macos-15` | No |
| **2b — `OpenMacFUSE` + `ntfs-3g` read-only spike** | Build `libopenmacfuse.a` + `ntfs-3g 2026.11.30`, mount disposable `hdiutil` NTFS images read-only on macOS 15.6.1 Apple Silicon, verify stability & unplug handling | No |
| **2c — Native Swift menu bar app** | Drive list, Disk Arbitration monitor, plain-language read-only diagnostics, safe eject | No |
| **3 — Guarded opt-in writes** | Explicit per-volume opt-in R/W behind `NTFSVolumeInspector` safety gates, write-error barrier, Stage 4–5 dedicated USB drive + Windows `chkdsk` validation | No |
| **4 — Packaging & optional FSKit backend** | Standalone DMG, Sparkle EdDSA updates, optional FSKit extension + Developer ID notarization if paid account acquired | Optional |
| **5 — Linux filesystems** | `ext2/3/4` behind backend abstraction; evaluate `anylinuxfs`/microVM for `btrfs` and `XFS` | No |

---

## Sources

Apple

- [FSKit entitlement is restricted; profile needs a paid team (DTS)](https://developer.apple.com/forums/thread/817501)
- [FSKit introduction, FSUnaryFileSystem, Swift entry point, enabling modules (DTS, Apple engineer)](https://developer.apple.com/forums/thread/776322)
- [Updates to runtime protection in macOS Sequoia (Gatekeeper)](https://developer.apple.com/news/?id=saqachfa)

OpenMacFUSE & NTFS-3G

- [ntfstool/openmacfuse (MIT-licensed in-process NFSv4.0 FUSE 2.x library)](https://github.com/ntfstool/openmacfuse)
- [tuxera/ntfs-3g (releases including `2026.11.30`, GPL-2.0-or-later)](https://github.com/tuxera/ntfs-3g/releases) · [Debian ntfs-3g copyright](https://metadata.ftp-master.debian.org/changelogs//main/n/ntfs-3g/ntfs-3g_2022.10.3-1+deb12u2_copyright)

Licensing & HFS

- [FSF: Apple Public Source License (APSL) 2.0 — GPL incompatibility](https://www.gnu.org/licenses/license-list.html#apsl2)

macFUSE

- [Getting Started](https://github.com/macfuse/macfuse/wiki/Getting-Started)
- [FUSE Backends](https://github.com/macfuse/macfuse/wiki/FUSE-Backends)
- [Open Source Status](https://github.com/macfuse/macfuse/wiki/Open-Source-Status)
- [LICENSE](https://github.com/macfuse/macfuse/blob/master/LICENSE.txt)
- [FAQ](https://github.com/macfuse/macfuse/wiki/Frequently-Asked-Questions)
- [5.5.0 release notes](https://macfuse.github.io/2026/10/17/macfuse-5.5.0.html)

FSKit NTFS projects

- [ntfs4mac](https://github.com/vahidzekic/ntfs4mac) · [xntfs](https://github.com/HuanchuanTech/xntfs) · [MNtfs](https://github.com/maclifevn/mntfs) · [ntfstool](https://github.com/ntfstool/ntfstool) · [branchway-ntfs](https://github.com/prashantguleria/branchway-ntfs) · [xmac-ntfs](https://github.com/trinhhaox/xmac-ntfs)
- [GHFS FSKit notes](https://github.com/indragiek/GHFS/blob/main/FSKIT.md) · [ext4mac](https://github.com/xVanTuring/ext4all/blob/main/ext4mac/README.md) · [fusetta](https://github.com/hsorbo/fusetta)

Other approaches and infrastructure

- [FUSE-T](https://github.com/macos-fuse-t/fuse-t) · [anylinuxfs](https://github.com/nohajc/anylinuxfs)
- [GitHub: macOS 26 runners generally available](https://github.blog/changelog/2026-02-26-macos-26-is-now-generally-available-for-github-hosted-runners/)
