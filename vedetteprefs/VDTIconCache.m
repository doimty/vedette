// Copyright (c) 2026 Vedette contributors.
// SPDX-License-Identifier: GPL-3.0-only
#import "VDTIconCache.h"
#import <sys/stat.h>
#import <sys/sysctl.h>

@interface UIImage (VDTIconCache)
+ (instancetype)_applicationIconImageForBundleIdentifier:(NSString *)bundleIdentifier format:(int)format scale:(CGFloat)scale;
@end

#define VDT_ICON_CACHE_SCHEMA 1
#define VDT_ICON_INDEX_LIMIT (2 * 1024 * 1024)
#define VDT_ICON_FILE_LIMIT (512 * 1024)

static NSCache<NSString *, UIImage *> *VDTIconMemory(void) {
    static NSCache *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ cache = [NSCache new]; });
    return cache;
}

// One serial queue owns the disk index and every render.
static dispatch_queue_t VDTIconQueue(void) {
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        queue = dispatch_queue_create("com.doimty.vedette.icon-cache",
            dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INITIATED, 0));
    });
    return queue;
}

static NSString *VDTIconDirectory(void) {
    NSString *caches = NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES).firstObject;
    return caches.length ? [caches stringByAppendingPathComponent:@"com.doimty.vedette/icons"] : nil;
}

static NSString *VDTOSBuild(void) {
    char build[64] = {0};
    size_t size = sizeof(build) - 1;
    return sysctlbyname("kern.osversion", build, &size, NULL, 0) == 0 ? @(build) : @"";
}

static NSString *VDTIconFileName(NSString *bundleIdentifier, CGFloat scale) {
    NSCharacterSet *bad = [[NSCharacterSet characterSetWithCharactersInString:
        @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-_"] invertedSet];
    NSString *safe = [[bundleIdentifier componentsSeparatedByCharactersInSet:bad] componentsJoinedByString:@"_"];
    return [NSString stringWithFormat:@"%@@%dx.png", safe, (int)lround(scale)];
}

// "" when the app cannot be found: such icons are rendered but never stored.
static NSString *VDTIconStamp(NSString *bundleIdentifier) {
    Class proxyClass = NSClassFromString(@"LSApplicationProxy");
    SEL lookup = NSSelectorFromString(@"applicationProxyForIdentifier:");
    if (![proxyClass respondsToSelector:lookup]) return @"";
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
    id proxy = [proxyClass performSelector:lookup withObject:bundleIdentifier];
#pragma clang diagnostic pop
    NSURL *url = nil;
    @try { url = [proxy valueForKey:@"bundleURL"]; } @catch (NSException *e) { url = nil; }
    if (![url isKindOfClass:NSURL.class] || !url.path.length) return @"";
    NSString *info = [url.path stringByAppendingPathComponent:@"Info.plist"];
    struct stat st;
    if (stat(info.fileSystemRepresentation, &st) != 0) return @"";
    return [NSString stringWithFormat:@"%@|%llu|%lld.%ld", url.path, (unsigned long long)st.st_ino,
        (long long)st.st_mtimespec.tv_sec, (long)st.st_mtimespec.tv_nsec];
}

// Queue only. {bundle id: stamp}; reset when the schema or OS build differs.
static NSMutableDictionary<NSString *, NSString *> *VDTIconIndex(BOOL *dirty) {
    static NSMutableDictionary *index;
    if (index) return index;
    index = [NSMutableDictionary dictionary];
    NSString *dir = VDTIconDirectory();
    NSString *path = [dir stringByAppendingPathComponent:@"index.plist"];
    NSNumber *size = path ? [[NSFileManager defaultManager] attributesOfItemAtPath:path error:nil][NSFileSize] : nil;
    NSDictionary *plist = nil;
    if (size && size.unsignedLongLongValue <= VDT_ICON_INDEX_LIMIT) {
        NSData *data = [NSData dataWithContentsOfFile:path];
        id parsed = data ? [NSPropertyListSerialization propertyListWithData:data options:NSPropertyListImmutable
            format:NULL error:nil] : nil;
        if ([parsed isKindOfClass:NSDictionary.class]) plist = parsed;
    }
    BOOL valid = [plist[@"schema"] isEqual:@(VDT_ICON_CACHE_SCHEMA)] && [plist[@"build"] isEqual:VDTOSBuild()]
        && [plist[@"stamps"] isKindOfClass:NSDictionary.class];
    if (valid) {
        [(NSDictionary *)plist[@"stamps"] enumerateKeysAndObjectsUsingBlock:^(id key, id value, BOOL *stop) {
            (void)stop;
            if ([key isKindOfClass:NSString.class] && [value isKindOfClass:NSString.class]) index[key] = value;
        }];
    } else if (dir) {
        // Stale or broken cache: start over so no old icon outlives an OS update.
        [[NSFileManager defaultManager] removeItemAtPath:dir error:nil];
        if (dirty) *dirty = YES;
    }
    return index;
}

static void VDTIconWriteIndex(NSDictionary *index) {
    NSString *dir = VDTIconDirectory();
    if (!dir) return;
    [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:@{@"schema": @(VDT_ICON_CACHE_SCHEMA),
        @"build": VDTOSBuild(), @"stamps": index} format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil];
    // A failed write only costs the next open a render.
    [data writeToFile:[dir stringByAppendingPathComponent:@"index.plist"] options:NSDataWritingAtomic error:nil];
}

UIImage *VDTIconCacheMemory(NSString *bundleIdentifier) {
    return bundleIdentifier.length ? [VDTIconMemory() objectForKey:bundleIdentifier] : nil;
}

void VDTIconCacheLoad(NSArray<NSString *> *bundleIdentifiers, CGFloat scale,
    void (^done)(NSDictionary<NSString *, UIImage *> *icons)) {
    if (scale <= 0) scale = UIScreen.mainScreen.scale;
    NSMutableOrderedSet *wanted = [NSMutableOrderedSet orderedSet];
    for (NSString *identifier in bundleIdentifiers)
        if ([identifier isKindOfClass:NSString.class] && identifier.length && !VDTIconCacheMemory(identifier))
            [wanted addObject:identifier];
    if (!wanted.count) { if (done) done(@{}); return; }
    BOOL canRender = [UIImage respondsToSelector:@selector(_applicationIconImageForBundleIdentifier:format:scale:)];
    NSArray *list = wanted.array;
    dispatch_async(VDTIconQueue(), ^{
        BOOL dirty = NO;
        NSMutableDictionary *index = VDTIconIndex(&dirty);
        NSString *dir = VDTIconDirectory();
        __block NSMutableDictionary<NSString *, UIImage *> *found = [NSMutableDictionary dictionary];
        // Hand icons over in small batches so the first rows fill in at once.
        void (^flush)(void) = ^{
            if (!found.count) return;
            NSDictionary *batch = found;
            found = [NSMutableDictionary dictionary];
            dispatch_async(dispatch_get_main_queue(), ^{
                for (NSString *identifier in batch) [VDTIconMemory() setObject:batch[identifier] forKey:identifier];
                if (done) done(batch);
            });
        };
        for (NSString *identifier in list) {
            @autoreleasepool {
                NSString *stamp = VDTIconStamp(identifier);
                NSString *file = dir ? [dir stringByAppendingPathComponent:VDTIconFileName(identifier, scale)] : nil;
                UIImage *icon = nil;
                if (stamp.length && file && [index[identifier] isEqualToString:stamp]) {
                    NSNumber *size = [[NSFileManager defaultManager] attributesOfItemAtPath:file error:nil][NSFileSize];
                    NSData *data = size && size.unsignedLongLongValue <= VDT_ICON_FILE_LIMIT
                        ? [NSData dataWithContentsOfFile:file] : nil;
                    icon = data ? [UIImage imageWithData:data scale:scale] : nil;
                }
                if (!icon && canRender) {
                    icon = [UIImage _applicationIconImageForBundleIdentifier:identifier format:0 scale:scale];
                    NSData *png = icon ? UIImagePNGRepresentation(icon) : nil;
                    if (png && stamp.length && file) {
                        [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES
                            attributes:nil error:nil];
                        if ([png writeToFile:file options:NSDataWritingAtomic error:nil]) {
                            index[identifier] = stamp;
                            dirty = YES;
                        }
                    }
                }
                if (icon) found[identifier] = icon;
                if (found.count >= 12) flush();
            }
        }
        flush();
        if (dirty) VDTIconWriteIndex(index);
    });
}
