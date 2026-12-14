// Copyright (c) 2026 Vedette contributors. SPDX-License-Identifier: GPL-3.0-only
// Root-only, one-shot removal handshake. This tool NEVER changes nice itself.
#import "../VDTNiceShared.h"
#import "../VDTStateStore.h"
#import "../VDTResourceShared.h"
#include <errno.h>
#include <notify.h>
#include <stdio.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
static double monotonic(void) {
    struct timespec time = {};
    if (clock_gettime(CLOCK_MONOTONIC, &time)) return -1;
    return (double)time.tv_sec + time.tv_nsec / 1e9;
}
static int restore(VDTNiceStore *store, NSString *boot, BOOL resource, BOOL legacy) {
    NSString *nonce = NSUUID.UUID.UUIDString;
    NSData *request = [NSPropertyListSerialization dataWithPropertyList:
        @{@"version": @1, @"boot": boot, @"nonce": nonce, @"restoreLegacy": @(legacy)}
        format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil];
    if (!request) return EINVAL;
    int error = VDTNiceStoreWrite(store, VDT_NICE_REQUEST, request.bytes, request.length);
    if (error) return error;
    if (notify_post(resource ? VDT_RESOURCE_RESTORE_NN : VDT_NICE_RESTORE_NOTIFICATION) != NOTIFY_STATUS_OK) return EIO;
    double start = monotonic();
    if (start < 0) return EIO;
    // Bounded foreground command, not a resident service or recurring timer.
    for (unsigned attempt = 0; attempt < 80; ++attempt) {
        @autoreleasepool {
            NSDictionary *receipt = VDTReadState(store, VDT_NICE_STATUS, &error);
            if (!error && [receipt[@"version"] isEqual:@1] && [receipt[@"boot"] isEqual:boot] &&
                [receipt[@"restoreNonce"] isEqual:nonce] && [receipt[@"paused"] isEqual:@YES] &&
                [receipt[@"storeError"] isEqual:@0] && [receipt[@"recordCount"] isEqual:@0]) {
                // Check the private journal too, not just its public receipt.
                NSDictionary *journal = VDTReadState(store, VDT_NICE_JOURNAL, &error);
                if (error == ENOENT && !resource && !legacy) return 0;
                if (!error && [journal[@"version"] isEqual:@1] && [journal[@"boot"] isEqual:boot] &&
                    [journal[@"records"] isKindOfClass:NSDictionary.class] && [journal[@"records"] count] == 0) return 0;
            }
        }
        double now = monotonic();
        if (now < start || now - start >= 8.0) break;
        struct timespec interval = {.tv_sec = 0, .tv_nsec = 100000000};
        nanosleep(&interval, NULL);
    }
    return ETIMEDOUT;
}
// CPU limits have no durable journal: they live in the kernel per process and
// in runningboardd's memory. Hand runningboardd a snapshot of the saved rules
// and ask it to restore every matching process. It deletes the snapshot when
// done, which is the acknowledgement this bounded wait observes.
static int cpuRestoreForRemoval(void) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *prefs = PREFS_PATH, *snapshot = PREFS_PATH_TMP;
    // No saved rules means Vedette cannot have applied a CPU limit.
    if (![fm fileExistsAtPath:prefs]) return 0;
    [fm removeItemAtPath:snapshot error:nil];
    VDTEnsureDataDirectory(VDT_BACKUP_DIRECTORY);
    if (![fm copyItemAtPath:prefs toPath:snapshot error:nil]) return EIO;
    if (notify_post(RESTORE_ALL_MONITORS_NN.UTF8String) != NOTIFY_STATUS_OK) {
        [fm removeItemAtPath:snapshot error:nil];
        return EIO;
    }
    double start = monotonic();
    if (start < 0) return EIO;
    for (unsigned attempt = 0; attempt < 80; ++attempt) {
        if (![fm fileExistsAtPath:snapshot]) return 0;
        double now = monotonic();
        if (now < start || now - start >= 8.0) break;
        struct timespec interval = {.tv_sec = 0, .tv_nsec = 100000000};
        nanosleep(&interval, NULL);
    }
    // Never leave a stale snapshot that a later reset could misread.
    [fm removeItemAtPath:snapshot error:nil];
    return ETIMEDOUT;
}
static int legacyPending(BOOL resource, NSString *boot, BOOL *pending) {
    *pending = NO;
    VDTNiceStore old;
    int error = VDTNiceStoreOpen(VDTLegacyStateDirectory(resource).fileSystemRepresentation, 0, &old);
    if (error) return error == ENOENT ? 0 : error;
    NSDictionary *journal = VDTReadState(&old, VDT_NICE_JOURNAL, &error);
    VDTNiceStoreClose(&old);
    if (error) return error == ENOENT ? 0 : error;
    if (!VDTStateHeaderValid(journal)) return EINVAL;
    if (![journal[@"boot"] isEqual:boot]) return 0;
    if (![journal[@"records"] isKindOfClass:NSDictionary.class]) return EINVAL;
    *pending = [journal[@"records"] count] != 0;
    return 0;
}
static int control(BOOL resource, BOOL removal) {
    VDTNiceStore store;
    // nicectl does not link VDTResourceShared.mm.
    NSString *path = resource ? VDT_RESOURCE_STATE_DIRECTORY : VDTNiceStateDirectory();
    int error = VDTOpenStateStore(path, removal, &store);
    if (error == ENOENT && !removal) return 0;
    if (error) return error;
    if (!removal) {
        error = VDTNiceStoreRemove(&store, VDT_NICE_REQUEST);
        VDTNiceStoreClose(&store);
        if (!error && notify_post(resource ? PREFS_CHANGED_NN.UTF8String : VDT_NICE_RETRY_NOTIFICATION) != NOTIFY_STATUS_OK) return EIO;
        return error;
    }
    NSString *boot = VDTNiceBootToken();
    error = boot ? restore(&store, boot, resource, NO) : ENOTSUP;
    BOOL pending = NO;
    if (!error) error = legacyPending(resource, boot, &pending);
    if (!error && pending) {
        error = restore(&store, boot, resource, YES);
        if (!error) error = legacyPending(resource, boot, &pending);
        if (!error && pending) error = EBUSY;
    }
    VDTNiceStoreClose(&store);
    return error;
}
int main(int argc, char **argv) {
    @autoreleasepool {
        if (getuid() != 0 || geteuid() != 0) { fprintf(stderr, "nice control requires root\n"); return 1; }
        if (argc == 2 && !strcmp(argv[1], "cpu-restore-for-removal")) {
            int error = cpuRestoreForRemoval();
            if (error) fprintf(stderr, "CPU restoration not acknowledged (errno=%d); limits clear when each process exits\n", error);
            return error ? 1 : 0;
        }
        if (argc == 2 && (!strcmp(argv[1], "resource-restore-for-removal") || !strcmp(argv[1], "resource-resume"))) {
            int error = control(YES, !strcmp(argv[1], "resource-restore-for-removal"));
            if (error) fprintf(stderr, "resource control failed (errno=%d); journal retained\n", error);
            return error ? 1 : 0;
        }
        if (argc != 2 || (strcmp(argv[1], "restore-for-removal") && strcmp(argv[1], "resume"))) {
            fprintf(stderr, "usage: vedette-nicectl restore-for-removal|resume|resource-restore-for-removal|resource-resume|cpu-restore-for-removal\n"); return 2;
        }
        BOOL removal = !strcmp(argv[1], "restore-for-removal");
        int error = control(NO, removal);
        if (error) {
            fprintf(stderr, "nice restoration/control failed (errno=%d). Records retained; removal must stop.\n", error);
            return 1;
        }
        puts(removal ? "nice restoration acknowledged; no managed records remain" : "nice removal pause cleared");
        return 0;
    }
}
