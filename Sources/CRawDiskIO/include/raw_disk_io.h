// SPDX-License-Identifier: GPL-2.0-or-later

#ifndef UNBOUNDFS_RAW_DISK_IO_H
#define UNBOUNDFS_RAW_DISK_IO_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Queries total byte size and logical sector size for an open character or
/// block device file descriptor (`O_RDONLY`) using platform disk `ioctl`s.
///
/// Returns `0` on success, or a positive POSIX `errno` value on failure.
int unboundfs_query_device_geometry(
    int fd,
    uint64_t *out_size_bytes,
    uint32_t *out_block_size
);

#ifdef __cplusplus
}
#endif

#endif
