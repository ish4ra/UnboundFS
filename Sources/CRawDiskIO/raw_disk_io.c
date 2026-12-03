// SPDX-License-Identifier: GPL-2.0-or-later

#include "raw_disk_io.h"

#include <errno.h>
#include <stddef.h>
#include <sys/ioctl.h>

#if defined(__APPLE__)
#include <sys/disk.h>
#elif defined(__linux__)
#include <linux/fs.h>
#endif

int unboundfs_query_device_geometry(
    int fd,
    uint64_t *out_size_bytes,
    uint32_t *out_block_size
) {
    if (fd < 0 || out_size_bytes == NULL || out_block_size == NULL) {
        return EINVAL;
    }

#if defined(__APPLE__)
    uint64_t block_count = 0;
    uint32_t block_size = 0;

    if (ioctl(fd, DKIOCGETBLOCKCOUNT, &block_count) != 0) {
        return errno != 0 ? errno : EIO;
    }
    if (ioctl(fd, DKIOCGETBLOCKSIZE, &block_size) != 0) {
        return errno != 0 ? errno : EIO;
    }
    if (block_size == 0 || block_count == 0) {
        return EINVAL;
    }
    if (block_count > (UINT64_MAX / (uint64_t)block_size)) {
        return EOVERFLOW;
    }

    *out_block_size = block_size;
    *out_size_bytes = block_count * (uint64_t)block_size;
    return 0;

#elif defined(__linux__)
    uint64_t size_bytes = 0;
    int sector_size = 0;

    if (ioctl(fd, BLKGETSIZE64, &size_bytes) != 0) {
        return errno != 0 ? errno : EIO;
    }
    if (ioctl(fd, BLKSSZGET, &sector_size) != 0 || sector_size <= 0) {
        sector_size = 512;
    }
    if (size_bytes == 0) {
        return EINVAL;
    }

    *out_block_size = (uint32_t)sector_size;
    *out_size_bytes = size_bytes;
    return 0;

#else
    (void)fd;
    return ENOTSUP;
#endif
}
