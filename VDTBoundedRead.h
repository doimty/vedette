// Copyright (c) 2026 Vedette contributors. SPDX-License-Identifier: GPL-3.0-only
#pragma once
#import <Foundation/Foundation.h>
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <sys/stat.h>
#include <unistd.h>

// Validate and read the same regular file, even across an atomic replacement.
static inline NSData *VDTReadBoundedFile(NSString *path, NSUInteger limit) {
    if (!path.length) return nil;
    int fd = open(path.fileSystemRepresentation, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
    if (fd < 0) return nil;
    struct stat info;
    if (fstat(fd, &info) || !S_ISREG(info.st_mode) || info.st_size <= 0 || (uintmax_t)info.st_size > limit) {
        close(fd);
        return nil;
    }
    NSUInteger size = (NSUInteger)info.st_size, used = 0;
    NSMutableData *data = [NSMutableData dataWithLength:size];
    unsigned char *bytes = (unsigned char *)data.mutableBytes;
    while (used < size) {
        ssize_t count = read(fd, bytes + used, size - used);
        if (count < 0 && errno == EINTR) continue;
        if (count <= 0) break;
        used += (NSUInteger)count;
    }
    BOOL complete = used == size && !fstat(fd, &info) && (uintmax_t)info.st_size == size;
    close(fd);
    return complete ? data : nil;
}
