// Copyright (c) 2026 Vedette contributors.
// SPDX-License-Identifier: GPL-3.0-only
#import "VDTListDiskCache.h"
#import "../Common.h"
#import "../VDTBoundedRead.h"
#import <sys/stat.h>
#import <sys/sysctl.h>

NSString *const VDTListDiskCacheDaemons = @"daemons";
NSString *const VDTListDiskCacheExtensions = @"extensions";

#pragma mark - Paths

static NSString *VDTListDiskCacheDirectory(void) {
    NSString *caches = NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES).firstObject;
    return caches.length ? [caches stringByAppendingPathComponent:@"com.doimty.vedette/lists"] : nil;
}

// Plain lowercase names only, so a name can never leave the lists directory.
static NSString *VDTListDiskCachePath(NSString *name) {
    if (![name isKindOfClass:NSString.class] || !name.length) return nil;
    NSCharacterSet *invalid = [[NSCharacterSet characterSetWithCharactersInString:
        @"abcdefghijklmnopqrstuvwxyz-"] invertedSet];
    if ([name rangeOfCharacterFromSet:invalid].location != NSNotFound) return nil;
    NSString *directory = VDTListDiskCacheDirectory();
    return directory ? [directory stringByAppendingPathComponent:[name stringByAppendingPathExtension:@"plist"]] : nil;
}

NSString *VDTListDiskCacheOSBuild(void) {
    char build[64] = {0};
    size_t size = sizeof(build) - 1;
    return sysctlbyname("kern.osversion", build, &size, NULL, 0) == 0 ? @(build) : @"";
}

NSString *VDTListDiskCacheStamp(NSString *path) {
    struct stat info;
    if (!path.length || stat(path.fileSystemRepresentation, &info) != 0) return @"missing";
    return [NSString stringWithFormat:@"%llu|%lld.%ld", (unsigned long long)info.st_ino,
        (long long)info.st_mtimespec.tv_sec, (long)info.st_mtimespec.tv_nsec];
}

#pragma mark - RootHide jbroot relocation

// The cache records the jbroot it was written under so a read can follow a
// rename instead of rescanning. A userspace reboot keeps the name; a hard
// reboot plus re-jailbreak picks a new .jbroot-<hex>. The rename keeps every
// inode and mtime, so relocated fingerprints match directly.
// Trailing slashes are dropped; "/" stays "/".
static NSString *VDTNormalizedJBRoot(id root) {
    if (![root isKindOfClass:NSString.class]) return nil;
    NSString *path = root;
    while (path.length > 1 && [path hasSuffix:@"/"]) path = [path substringToIndex:path.length - 1];
    return path;
}

static NSString *VDTCurrentJBRoot(void) {
    return VDTNormalizedJBRoot(VDT_JBROOT_PATH("/"));
}

typedef NSString *(^VDTPathRewriter)(NSString *string);

static BOOL VDTIsRootHideJBRootName(NSString *name) {
    return name.length > 8 && [name hasPrefix:@".jbroot-"];
}

// nil when there is nothing to move or the move cannot be expressed safely;
// the caller then keeps the plain fingerprint comparison (and so a rescan).
static VDTPathRewriter VDTMakeJBRootRewriter(id cachedRoot, NSString *currentRoot) {
    NSString *oldRoot = VDTNormalizedJBRoot(cachedRoot), *newRoot = VDTNormalizedJBRoot(currentRoot);
    if (!oldRoot.length || [oldRoot isEqualToString:@"/"]) return nil;
    if (!newRoot.length || [newRoot isEqualToString:@"/"]) return nil;
    if ([oldRoot isEqualToString:newRoot]) return nil;
    NSString *oldName = oldRoot.lastPathComponent, *newName = newRoot.lastPathComponent;
    if (VDTIsRootHideJBRootName(oldName) && VDTIsRootHideJBRootName(newName)) {
        // Swap only the .jbroot-<hex> path component, wherever it sits, so both
        // the /private/var/... and /var/... spellings follow. '|' ends a path in
        // the "path|inode|mtime" fingerprint entries.
        NSString *pattern = [NSString stringWithFormat:@"(?<=/)%@(?=/|\\||\\z)",
            [NSRegularExpression escapedPatternForString:oldName]];
        NSRegularExpression *regex = [NSRegularExpression regularExpressionWithPattern:pattern options:0 error:nil];
        if (!regex) return nil;
        NSString *replacement = [NSRegularExpression escapedTemplateForString:newName];
        return ^NSString *(NSString *string) {
            if ([string rangeOfString:oldName].location == NSNotFound) return string;
            return [regex stringByReplacingMatchesInString:string options:0
                range:NSMakeRange(0, string.length) withTemplate:replacement];
        };
    }
    // Any other layout: replace the whole old prefix, on a component boundary.
    return ^NSString *(NSString *string) {
        if (![string hasPrefix:oldRoot]) return string;
        if (string.length > oldRoot.length) {
            unichar next = [string characterAtIndex:oldRoot.length];
            if (next != '/' && next != '|') return string;
        }
        return [newRoot stringByAppendingString:[string substringFromIndex:oldRoot.length]];
    };
}

// Rewrites every string in a property list: values, dictionary keys, array
// items and plists nested inside NSData (kept in their original format).
static id VDTRelocateObject(id object, VDTPathRewriter rewrite, NSUInteger depth, NSUInteger *remaining) {
    if (depth > 32 || !*remaining) return nil;
    --*remaining;
    if ([object isKindOfClass:NSString.class]) return rewrite(object);
    if ([object isKindOfClass:NSArray.class]) {
        if ([object count] > *remaining) return nil;
        NSMutableArray *array = [NSMutableArray array];
        for (id item in (NSArray *)object) {
            id value = VDTRelocateObject(item, rewrite, depth + 1, remaining);
            if (!value) return nil;
            [array addObject:value];
        }
        return [array copy];
    }
    if ([object isKindOfClass:NSDictionary.class]) {
        if ([object count] > *remaining / 2) return nil;
        NSMutableDictionary *dictionary = [NSMutableDictionary dictionary];
        for (NSString *key in (NSDictionary *)object) {
            NSString *newKey = VDTRelocateObject(key, rewrite, depth + 1, remaining);
            if (!newKey || dictionary[newKey]) return nil;
            id value = VDTRelocateObject(object[key], rewrite, depth + 1, remaining);
            if (!value) return nil;
            dictionary[newKey] = value;
        }
        return [dictionary copy];
    }
    if ([object isKindOfClass:NSData.class]) {
        NSPropertyListFormat format = NSPropertyListBinaryFormat_v1_0;
        id nested = [NSPropertyListSerialization propertyListWithData:object options:NSPropertyListImmutable
            format:&format error:nil];
        // Not a plist, or OpenStep (which cannot be written back): keep the bytes.
        if (!nested || format == NSPropertyListOpenStepFormat) return object;
        id relocated = VDTRelocateObject(nested, rewrite, depth + 1, remaining);
        if (!relocated) return nil;
        if ([relocated isEqual:nested]) return object;
        NSData *data = [NSPropertyListSerialization dataWithPropertyList:relocated format:format options:0 error:nil];
        return data;
    }
    return object;
}

#pragma mark - Read

id VDTListDiskCacheRead(NSString *name, NSDictionary **fingerprint, BOOL *relocated) {
    if (fingerprint) *fingerprint = nil;
    if (relocated) *relocated = NO;
    NSString *path = VDTListDiskCachePath(name);
    NSData *data = VDTReadBoundedFile(path, VDT_LIST_DISK_CACHE_LIMIT);
    id plist = data ? [NSPropertyListSerialization propertyListWithData:data options:NSPropertyListImmutable
        format:NULL error:nil] : nil;
    if (![plist isKindOfClass:NSDictionary.class] || ![plist[@"fingerprint"] isKindOfClass:NSDictionary.class]) return nil;
    id cachedFingerprint = plist[@"fingerprint"], records = plist[@"records"];
    if (!records) return nil;
    BOOL moved = NO;
    VDTPathRewriter rewrite = VDTMakeJBRootRewriter(plist[@"jbroot"], VDTCurrentJBRoot());
    if (rewrite) {
        NSUInteger remaining = 250000;
        cachedFingerprint = VDTRelocateObject(cachedFingerprint, rewrite, 0, &remaining);
        if (!cachedFingerprint) return nil;
        records = VDTRelocateObject(records, rewrite, 0, &remaining);
        if (!records) return nil;
        moved = YES;
    }
    if (fingerprint) *fingerprint = cachedFingerprint;
    if (relocated) *relocated = moved;
    return records;
}

#pragma mark - Write

// One serial queue owns every write, last-error.txt and the pending writes.
static dispatch_queue_t VDTListDiskCacheQueue(void) {
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        queue = dispatch_queue_create("com.doimty.vedette.list-cache",
            dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0));
    });
    return queue;
}

// Queue only. {name: serialized cache whose last write failed with an IO error}.
static NSMutableDictionary<NSString *, NSData *> *VDTListDiskCachePending(void) {
    static NSMutableDictionary *pending;
    if (!pending) pending = [NSMutableDictionary dictionary];
    return pending;
}

static NSError *VDTListDiskCacheError(NSString *description) {
    return [NSError errorWithDomain:@"com.doimty.vedette.list-cache" code:1
        userInfo:@{NSLocalizedDescriptionKey: description}];
}

// Queue only. NSLog plus the most recent failure in last-error.txt (replaced,
// not appended, so it stays tiny). A successful write leaves the file alone.
static void VDTListDiskCacheReport(NSString *name, NSString *step, NSString *path, NSError *error) {
    NSString *line = [NSString stringWithFormat:@"%@ cache %@: %@ %@: %@\n",
        [[NSISO8601DateFormatter new] stringFromDate:[NSDate date]], name ?: @"?", step, path ?: @"-",
        error.description ?: @"(no error)"];
    NSLog(@"[Vedette] list cache: %@", [line stringByTrimmingCharactersInSet:NSCharacterSet.newlineCharacterSet]);
    NSString *directory = VDTListDiskCacheDirectory();
    if (!directory) return;
    NSError *logError = nil;
    if (![[NSFileManager defaultManager] createDirectoryAtPath:directory withIntermediateDirectories:YES
            attributes:nil error:&logError] ||
        ![line writeToFile:[directory stringByAppendingPathComponent:@"last-error.txt"] atomically:YES
            encoding:NSUTF8StringEncoding error:&logError])
        NSLog(@"[Vedette] list cache: cannot record last error: %@", logError);
}

// Queue only. IO failures stay pending for a retry; success clears them.
static BOOL VDTListDiskCacheStore(NSString *name, NSString *path, NSData *data) {
    NSError *error = nil;
    NSString *directory = path.stringByDeletingLastPathComponent;
    BOOL stored = NO;
    if (![[NSFileManager defaultManager] createDirectoryAtPath:directory
            withIntermediateDirectories:YES attributes:nil error:&error])
        VDTListDiskCacheReport(name, @"cannot create", directory, error);
    else if (![data writeToFile:path options:NSDataWritingAtomic error:&error])
        VDTListDiskCacheReport(name, @"cannot write", path, error);
    else
        stored = YES;
    if (stored) [VDTListDiskCachePending() removeObjectForKey:name];
    else VDTListDiskCachePending()[name] = data;
    return stored;
}

BOOL VDTListDiskCacheWrite(NSString *name, NSDictionary *fingerprint, id records) {
    __block BOOL stored = NO;
    dispatch_sync(VDTListDiskCacheQueue(), ^{
        NSString *path = VDTListDiskCachePath(name);
        if (!path) {
            VDTListDiskCacheReport(name, @"no cache path", nil, VDTListDiskCacheError(@"Caches directory unavailable"));
            return;
        }
        // This attempt supersedes any older failed one, even if it fails itself.
        [VDTListDiskCachePending() removeObjectForKey:name];
        if (![fingerprint isKindOfClass:NSDictionary.class] || !records) {
            VDTListDiskCacheReport(name, @"refusing", path, VDTListDiskCacheError(@"missing fingerprint or records"));
            return;
        }
        NSMutableDictionary *cache = [NSMutableDictionary dictionary];
        cache[@"fingerprint"] = fingerprint;
        cache[@"records"] = records;
        NSString *root = VDTCurrentJBRoot();
        if (root.length) cache[@"jbroot"] = root;
        NSError *error = nil;
        NSData *data = [NSPropertyListSerialization dataWithPropertyList:cache
            format:NSPropertyListBinaryFormat_v1_0 options:0 error:&error];
        // Deterministic failures: retrying the same payload cannot succeed.
        if (!data) {
            VDTListDiskCacheReport(name, @"cannot serialize", path, error);
            return;
        }
        if (data.length > VDT_LIST_DISK_CACHE_LIMIT) {
            VDTListDiskCacheReport(name, @"too large", path, VDTListDiskCacheError([NSString stringWithFormat:
                @"%lu bytes exceeds %d", (unsigned long)data.length, VDT_LIST_DISK_CACHE_LIMIT]));
            return;
        }
        stored = VDTListDiskCacheStore(name, path, data);
    });
    return stored;
}

void VDTListDiskCacheRetryPendingWrite(NSString *name) {
    if (![name isKindOfClass:NSString.class]) return;
    NSString *key = [name copy];
    dispatch_async(VDTListDiskCacheQueue(), ^{
        NSData *data = VDTListDiskCachePending()[key];
        NSString *path = data ? VDTListDiskCachePath(key) : nil;
        if (path) (void)VDTListDiskCacheStore(key, path, data);
    });
}
