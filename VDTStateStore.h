// Copyright (c) 2026 Vedette contributors. SPDX-License-Identifier: GPL-3.0-only
#pragma once
#import "VDTNiceShared.h"
#import "VDTNiceStore.h"
#include <errno.h>

static inline NSString *VDTLegacyStateDirectory(BOOL resource) {
    return resource ? jbroot(@"/var/tmp/com.doimty.vedette.resource") : jbroot(@"/var/tmp/com.doimty.vedette.nice");
}

static inline int VDTOpenStateStore(NSString *path, BOOL create, VDTNiceStore *store) {
    int error = VDTNiceStoreOpen(path.fileSystemRepresentation, create, store);
    if (error && error != ENOENT) NSLog(@"[Vedette] open %@ failed (errno=%d)", path, error);
    return error;
}

static inline NSDictionary *VDTReadStateWithPayload(VDTNiceStore *store, const char *name, int *error, NSData **payload) {
    void *bytes = NULL; size_t length = 0;
    *error = VDTNiceStoreRead(store, name, &bytes, &length);
    if (*error) return nil;
    NSData *data = [NSData dataWithBytesNoCopy:bytes length:length freeWhenDone:YES];
    id raw = [NSPropertyListSerialization propertyListWithData:data options:NSPropertyListImmutable format:NULL error:nil];
    if (![raw isKindOfClass:NSDictionary.class]) { *error = EINVAL; return nil; }
    if (payload) *payload = data;
    return raw;
}

static inline NSDictionary *VDTReadState(VDTNiceStore *store, const char *name, int *error) {
    return VDTReadStateWithPayload(store, name, error, NULL);
}

static inline BOOL VDTStateHeaderValid(NSDictionary *state) {
    id version = state[@"version"], boot = state[@"boot"];
    return [version isEqual:@1] && CFGetTypeID((__bridge CFTypeRef)version) != CFBooleanGetTypeID() &&
        [boot isKindOfClass:NSString.class] && [boot length] && [boot length] <= 100;
}

// Only runningboardd calls this, on its serial queue. The second removal pass
// requires a new root request after nicectl verified the first empty journal.
static inline int VDTImportLegacyState(VDTNiceStore *store, VDTNiceStore *old, NSString *boot,
        BOOL resource, BOOL removal, BOOL replaceEmpty, BOOL (*validRecords)(NSDictionary *journal)) {
    int error = 0;
    NSData *journalData = nil, *requestData = nil;
    NSDictionary *journal = VDTReadStateWithPayload(old, VDT_NICE_JOURNAL, &error, &journalData);
    if (error == ENOENT) return 0;
    if (error || !VDTStateHeaderValid(journal)) return error ?: EINVAL;
    if (![journal[@"boot"] isEqual:boot]) return 0;
    if (!validRecords(journal)) return EINVAL;

    NSDictionary *request = VDTReadStateWithPayload(old, VDT_NICE_REQUEST, &error, &requestData);
    if (error && error != ENOENT) return error;
    if (request && !removal) {
        id nonce = request[@"nonce"];
        if (!VDTStateHeaderValid(request) || ![nonce isKindOfClass:NSString.class] || ![nonce length] ||
            [nonce length] > (resource ? 80u : 100u) ||
            [nonce rangeOfString:[NSString stringWithFormat:@"%C", (unichar)0]].location != NSNotFound) return EINVAL;
        if ([request[@"boot"] isEqual:boot]) {
            // Install the pause first. A concurrent root request takes precedence.
            error = VDTNiceStoreWriteExclusive(store, VDT_NICE_REQUEST, requestData.bytes, requestData.length);
            if (error && error != EEXIST) return error;
        }
    }
    error = replaceEmpty ? VDTNiceStoreWrite(store, VDT_NICE_JOURNAL, journalData.bytes, journalData.length)
                         : VDTNiceStoreWriteExclusive(store, VDT_NICE_JOURNAL, journalData.bytes, journalData.length);
    if (error) return error;
    // Once committed, the new journal owns recovery even if cleanup fails.
    error = VDTNiceStoreRemove(old, VDT_NICE_JOURNAL);
    if (!error && request) error = VDTNiceStoreRemove(old, VDT_NICE_REQUEST);
    if (!error) error = VDTNiceStoreRemove(old, VDT_NICE_STATUS);
    if (error) NSLog(@"[Vedette] cleanup %@ failed (errno=%d)", VDTLegacyStateDirectory(resource), error);
    return 0;
}

static inline int VDTMigrateState(VDTNiceStore *store, NSString *boot, BOOL resource, BOOL removal,
        BOOL (*validRecords)(NSDictionary *journal)) {
    int error = 0;
    NSDictionary *current = VDTReadState(store, VDT_NICE_JOURNAL, &error);
    if (error && error != ENOENT) {
        NSLog(@"[Vedette] cannot inspect %s/%s journal (errno=%d), skipping migration", store->parentPath, store->leaf, error);
        return error;
    }
    if (current && !removal) {
        NSLog(@"[Vedette] %s/%s already has a journal, skipping migration", store->parentPath, store->leaf);
        return 0;
    }
    if (current && (!VDTStateHeaderValid(current) || ![current[@"boot"] isEqual:boot] ||
        !validRecords(current) || [current[@"records"] count])) return EBUSY;
    NSString *path = VDTLegacyStateDirectory(resource);
    VDTNiceStore old;
    error = VDTNiceStoreOpen(path.fileSystemRepresentation, 0, &old);
    if (error == ENOENT) return 0;
    if (!error) {
        error = VDTImportLegacyState(store, &old, boot, resource, removal, current != nil, validRecords);
        VDTNiceStoreClose(&old);
    }
    if (error) NSLog(@"[Vedette] migration from %@ failed (errno=%d)", path, error);
    return error;
}
