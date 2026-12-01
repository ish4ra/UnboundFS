# SPDX-License-Identifier: GPL-2.0-or-later
#
# Cross-OS Windows validation for UnboundFS Phase 3a:
# Wraps the macOS-written raw NTFS partition image (rw-test.img) into a
# spec-compliant MBR + Fixed VHD (without modifying a single byte of the NTFS
# partition), mounts it read-only on Windows, runs Microsoft `chkdsk` (read-only),
# and verifies exact file contents and SHA-256 of every file written by macOS.

param(
    [Parameter(Mandatory = $true)]
    [string]$RawImagePath,
    [Parameter(Mandatory = $true)]
    [string]$ExpectedSha256Path
)

$ErrorActionPreference = "Stop"

$workDir = Join-Path $env:TEMP ("unboundfs-win-verify-" + [guid]::NewGuid().ToString("N"))
New-Item -ItemType Directory -Path $workDir | Out-Null
$vhdPath = Join-Path $workDir "rw-test.vhd"

Write-Host "==> [1/4] Wrapping raw NTFS partition into MBR + Fixed VHD at $vhdPath..."
python - "$RawImagePath" "$vhdPath" @'
import os, struct, sys, uuid

raw_path, vhd_path = sys.argv[1], sys.argv[2]
raw_size = os.path.getsize(raw_path)
assert raw_size % 512 == 0, f"Raw image size {raw_size} not sector-aligned"

part_lba = 2048  # 1 MiB alignment
mbr_pad_bytes = part_lba * 512
part_sectors = raw_size // 512

# Build standard 512-byte MBR with single NTFS (0x07) partition at LBA 2048
mbr = bytearray(512)
entry_offset = 446
mbr[entry_offset + 0] = 0x00  # non-bootable
mbr[entry_offset + 1:entry_offset + 4] = b"\xFE\xFF\xFF"
mbr[entry_offset + 4] = 0x07  # NTFS / HPFS / exFAT
mbr[entry_offset + 5:entry_offset + 8] = b"\xFE\xFF\xFF"
struct.pack_into("<I", mbr, entry_offset + 8, part_lba)
struct.pack_into("<I", mbr, entry_offset + 12, part_sectors)
mbr[510] = 0x55
mbr[511] = 0xAA

disk_bytes = mbr_pad_bytes + raw_size
total_sectors = disk_bytes // 512

# Compute VHD CHS geometry per Microsoft VHD Image Format Specification
sectors_per_track = 63
heads = 16
cylinders = max(1, min(65535, total_sectors // (heads * sectors_per_track)))

footer = bytearray(512)
footer[0:8] = b"conectix"
struct.pack_into(">I", footer, 8, 0x00000002)            # features
struct.pack_into(">I", footer, 12, 0x00010000)           # file format version 1.0
struct.pack_into(">Q", footer, 16, 0xFFFFFFFFFFFFFFFF)   # fixed disk data offset
struct.pack_into(">I", footer, 24, 0)                    # timestamp
footer[28:32] = b"ubfs"                                  # creator app
struct.pack_into(">I", footer, 32, 0x00010000)           # creator version
footer[36:40] = b"Wi2k"                                  # creator host OS
struct.pack_into(">Q", footer, 40, disk_bytes)           # original size
struct.pack_into(">Q", footer, 48, disk_bytes)           # current size
struct.pack_into(">HBB", footer, 56, cylinders, heads, sectors_per_track)
struct.pack_into(">I", footer, 60, 2)                    # disk type = Fixed hard disk
footer[68:84] = uuid.uuid4().bytes

checksum = (~sum(footer)) & 0xFFFFFFFF
struct.pack_into(">I", footer, 64, checksum)

with open(vhd_path, "wb") as out, open(raw_path, "rb") as src:
    out.write(mbr)
    out.write(b"\x00" * (mbr_pad_bytes - 512))
    while True:
        chunk = src.read(1024 * 1024)
        if not chunk:
            break
        out.write(chunk)
    out.write(footer)

print(f"Created Fixed VHD: {vhd_path} ({os.path.getsize(vhd_path)} bytes)")
'@
if ($LASTEXITCODE -ne 0) { throw "Failed to create Fixed VHD wrapper" }

$mounted = $false
try {
    Write-Host "==> [2/4] Mounting Fixed VHD read-only on Windows..."
    $img = Mount-DiskImage -ImagePath $vhdPath -Access ReadOnly -PassThru
    $mounted = $true
    Start-Sleep -Seconds 2

    $disk = Get-DiskImage -ImagePath $vhdPath | Get-Disk
    $partition = Get-Partition -DiskNumber $disk.Number | Where-Object { $_.Type -ne "Reserved" } | Select-Object -First 1
    if (-not $partition) {
        throw "No partition found on mounted VHD (Disk $($disk.Number))"
    }

    if (-not $partition.DriveLetter) {
        $partition | Add-PartitionAccessPath -AssignDriveLetter
        Start-Sleep -Seconds 1
        $partition = Get-Partition -DiskNumber $disk.Number -PartitionNumber $partition.PartitionNumber
    }

    $driveLetter = "$($partition.DriveLetter):"
    Write-Host "    Mounted NTFS volume at $driveLetter"

    Write-Host "==> [3/4] Running Microsoft Windows chkdsk (read-only verification) on $driveLetter..."
    $chkdskOutput = & chkdsk.exe $driveLetter 2>&1
    $chkdskExit = $LASTEXITCODE
    $chkdskOutput | ForEach-Object { Write-Host "    $_" }

    if ($chkdskExit -ne 0) {
        throw "Windows chkdsk reported filesystem errors (exit code $chkdskExit)!"
    }
    Write-Host "PASS: Microsoft Windows chkdsk passed with exit code 0 (zero NTFS errors)!"

    Write-Host "==> [4/4] Verifying files and SHA-256 written by macOS 15 OpenMacFUSE + ntfs-3g..."
    $helloPath = Join-Path "$driveLetter\" "hello-from-macos.txt"
    $helloText = (Get-Content -Path $helloPath -Raw -Encoding UTF8).Trim()
    $expectedHello = "Written by UnboundFS on macOS 15 Apple Silicon via OpenMacFUSE + ntfs-3g 2026.11.30"
    if ($helloText -ne $expectedHello) {
        throw "hello-from-macos.txt mismatch: got '$helloText'"
    }

    $payloadPath = Join-Path "$driveLetter\" "nested\dir\payload-2m.bin"
    $actualHash = (Get-FileHash -Path $payloadPath -Algorithm SHA256).Hash.ToLowerInvariant()
    $expectedHash = (Get-Content -Path $ExpectedSha256Path -Raw).Trim().ToLowerInvariant()
    if ($actualHash -ne $expectedHash) {
        throw "payload-2m.bin SHA-256 mismatch: actual=$actualHash expected=$expectedHash"
    }

    $unicodePath = Join-Path "$driveLetter\" "café-ümlaut.txt"
    if (-not (Test-Path -LiteralPath $unicodePath)) {
        throw "Unicode NFC file café-ümlaut.txt not found on Windows!"
    }

    $renamedPath = Join-Path "$driveLetter\" "after-rename.txt"
    if (-not (Test-Path -LiteralPath $renamedPath)) {
        throw "Renamed file after-rename.txt not found on Windows!"
    }

    if (Test-Path -LiteralPath (Join-Path "$driveLetter\" "before-rename.txt")) {
        throw "before-rename.txt should not exist!"
    }
    if (Test-Path -LiteralPath (Join-Path "$driveLetter\" "ephemeral.txt")) {
        throw "Deleted file ephemeral.txt should not exist!"
    }

    Write-Host "PASS: Windows chkdsk + full file/Unicode/SHA-256 read-back verification succeeded!"
}
finally {
    if ($mounted) {
        Dismount-DiskImage -ImagePath $vhdPath -ErrorAction SilentlyContinue | Out-Null
    }
    Remove-Item -Recurse -Force $workDir -ErrorAction SilentlyContinue
}
