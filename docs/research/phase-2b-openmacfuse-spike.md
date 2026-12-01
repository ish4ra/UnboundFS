# UnboundFS — Phase 2b: OpenMacFUSE + `ntfs-3g 2026.11.30` Read-Only Spike

**Status:** In progress (read-only disposable-image spike; **no physical drives touched, no write mode enabled**).

---

## 1. Objective

Validate that UnboundFS can compile and run a **100% open-source, kext-free, SIP-safe, statically linked** NTFS read-only mount stack on **Apple Silicon macOS 15** without a paid Apple Developer Program account:

- **Mount layer:** [`ntfstool/openmacfuse`](https://github.com/ntfstool/openmacfuse) pinned at commit `f3176af45881fbdc3fcb4de81769096806188d07` (`MIT`).
- **Filesystem engine:** [`tuxera/ntfs-3g`](https://github.com/tuxera/ntfs-3g) pinned at tag `2026.11.30` (`GPL-2.0-or-later`).
- **Pre-mount safety gate:** `NTFSVolumeInspector` + `OpenMacFUSEBackend` (`UnboundFSCore.MountBackend`).

---

## 2. Phase 2b Guardrails

1. **Read-Only Lock (`allowExperimentalWrites = false`):** Even when an image passes all safety checks (`.eligibleForReadWrite`), `OpenMacFUSEBackend` rejects `.readWrite` requests until Phase 3 hardware validation.
2. **Physical Block Device Block (`allowPhysicalDevices = false`):** Paths matching `/dev/disk*` and `/dev/rdisk*` are refused outright during Phase 2b so physical drives cannot be accidentally targeted.
3. **Mandatory Pre-Mount Safety Inspection:** `unboundfs-mount-spike` always inspects the image strictly `O_RDONLY` via `NTFSVolumeInspector` first; BitLocker (`-FVE-FS-`), non-NTFS, and malformed images are refused before `ntfs-3g` is ever invoked.
4. **Zero External Runtime Dependencies:** `scripts/build-openmacfuse-ntfs3g.sh` verifies via `otool -L` that the compiled `ntfs-3g` binary links exclusively against Apple system libraries/frameworks (`/usr/lib`, `/System/Library`) with zero Homebrew, macFUSE, or FUSE-T runtime dylibs.

---

## 3. Reproducible Build & Disposable-Image Test Steps (Apple Silicon macOS)

> Never run Phase 2b commands against physical drives containing unbacked-up data. Use disposable image files only.

```sh
# 1. Install autotools build prerequisites (build-time only; zero runtime dependencies)
brew install autoconf automake libtool pkg-config libgcrypt

# 2. Build Swift targets (UnboundFSCore, NTFSVolumeInspector, OpenMacFUSEBackend, CLIs)
swift build
swift test

# 3. Build statically linked OpenMacFUSE + ntfs-3g 2026.11.30
./scripts/build-openmacfuse-ntfs3g.sh .build/openmacfuse-ntfs3g

# 4. Dry-run pre-mount safety gate on a disposable NTFS raw image
.build/debug/unboundfs-mount-spike /path/to/disposable.img /tmp/unboundfs-ro-mnt \
  --ntfs3g .build/openmacfuse-ntfs3g/bin/ntfs-3g --dry-run

# 5. Live read-only mount of a disposable NTFS image
mkdir -p /tmp/unboundfs-ro-mnt
.build/debug/unboundfs-mount-spike /path/to/disposable.img /tmp/unboundfs-ro-mnt \
  --ntfs3g .build/openmacfuse-ntfs3g/bin/ntfs-3g

# 6. Inspect files, confirm writes fail, and cleanly unmount
ls -la /tmp/unboundfs-ro-mnt
/sbin/umount /tmp/unboundfs-ro-mnt
```

---

## 4. Upstream Attribution & License Notices

`scripts/build-openmacfuse-ntfs3g.sh` copies all required upstream notices alongside the built binary under `.build/openmacfuse-ntfs3g/licenses/`:

- `OPENMACFUSE-LICENSE.txt` / `OPENMACFUSE-NOTICE.txt` (MIT License)
- `NTFS3G-COPYING.txt` / `NTFS3G-COPYING.LIB.txt` (GNU GPL v2.0 or later)
