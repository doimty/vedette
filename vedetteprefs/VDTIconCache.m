// Copyright (c) 2026 Vedette contributors.
// SPDX-License-Identifier: GPL-3.0-only
#import "VDTIconCache.h"
#import "../Common.h"
#import <sys/stat.h>
#import <sys/sysctl.h>

@interface UIImage (VDTIconCache)
+ (instancetype)_applicationIconImageForBundleIdentifier:(NSString *)bundleIdentifier format:(int)format scale:(CGFloat)scale;
@end

// Two files in cache/:
//   icons.pack   every icon's PNG bytes, appended one after another
//   icons.plist  {schema, build, scale, entries: {bundle id: {stamp, offset, length}}}
// The pack is memory-mapped, so an open reads only the icons it shows.
#define VDT_ICON_CACHE_SCHEMA 2
#define VDT_ICON_INDEX_LIMIT (2 * 1024 * 1024)
#define VDT_ICON_ENTRY_LIMIT (512 * 1024)
#define VDT_ICON_PACK_LIMIT (64 * 1024 * 1024)

static NSCache<NSString *, UIImage *> *VDTIconMemory(void) {
    static NSCache *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ cache = [NSCache new]; });
    return cache;
}

// One serial queue owns the index, the pack and every render.
static dispatch_queue_t VDTIconQueue(void) {
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        queue = dispatch_queue_create("com.doimty.vedette.icon-cache",
            dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INITIATED, 0));
    });
    return queue;
}

static NSString *VDTIconPackPath(void) { return VDT_CACHE_DIRECTORY(@"icons.pack"); }
static NSString *VDTIconIndexPath(void) { return VDT_CACHE_DIRECTORY(@"icons.plist"); }

static NSString *VDTOSBuild(void) {
    char build[64] = {0};
    size_t size = sizeof(build) - 1;
    return sysctlbyname("kern.osversion", build, &size, NULL, 0) == 0 ? @(build) : @"";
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

// Queue only.
static NSMutableDictionary<NSString *, NSDictionary *> *gEntries;
static NSData *gPack;            // mapped pack, nil when empty or unreadable
static unsigned long long gPackSize;
static CGFloat gScale;

static void VDTIconResetDisk(void) {
    NSFileManager *fm = NSFileManager.defaultManager;
    [fm removeItemAtPath:VDTIconPackPath() error:nil];
    [fm removeItemAtPath:VDTIconIndexPath() error:nil];
    [fm removeItemAtPath:VDT_CACHE_DIRECTORY(@"icons") error:nil]; // 1.2.5-era one-file-per-icon cache
    gEntries = [NSMutableDictionary dictionary];
    gPack = nil; gPackSize = 0;
}

static void VDTIconMapPack(void) {
    NSData *pack = [NSData dataWithContentsOfFile:VDTIconPackPath() options:NSDataReadingMappedIfSafe error:nil];
    gPack = pack.length ? pack : nil;
    gPackSize = pack.length;
}

static void VDTIconOpen(CGFloat scale) {
    if (gEntries && gScale == scale) return;
    gScale = scale;
    NSString *path = VDTIconIndexPath();
    NSNumber *size = [NSFileManager.defaultManager attributesOfItemAtPath:path error:nil][NSFileSize];
    NSDictionary *plist = nil;
    if (size && size.unsignedLongLongValue <= VDT_ICON_INDEX_LIMIT) {
        NSData *data = [NSData dataWithContentsOfFile:path];
        id parsed = data ? [NSPropertyListSerialization propertyListWithData:data options:NSPropertyListImmutable
            format:NULL error:nil] : nil;
        if ([parsed isKindOfClass:NSDictionary.class]) plist = parsed;
    }
    BOOL valid = [plist[@"schema"] isEqual:@(VDT_ICON_CACHE_SCHEMA)] && [plist[@"build"] isEqual:VDTOSBuild()] &&
        [plist[@"scale"] isEqual:@((int)lround(scale))] && [plist[@"entries"] isKindOfClass:NSDictionary.class];
    if (!valid) {
        // Stale or broken cache: start over so no old icon outlives an OS update.
        VDTIconResetDisk();
        return;
    }
    VDTIconMapPack();
    gEntries = [NSMutableDictionary dictionary];
    [(NSDictionary *)plist[@"entries"] enumerateKeysAndObjectsUsingBlock:^(id key, id value, BOOL *stop) {
        (void)stop;
        if (![key isKindOfClass:NSString.class] || ![value isKindOfClass:NSDictionary.class]) return;
        NSNumber *offset = value[@"offset"], *length = value[@"length"];
        if (![value[@"stamp"] isKindOfClass:NSString.class] || ![offset isKindOfClass:NSNumber.class] ||
            ![length isKindOfClass:NSNumber.class]) return;
        unsigned long long o = offset.unsignedLongLongValue, l = length.unsignedLongLongValue;
        if (l == 0 || l > VDT_ICON_ENTRY_LIMIT || o > gPackSize || l > gPackSize - o) return;
        gEntries[key] = value;
    }];
}

static UIImage *VDTIconRead(NSString *identifier, NSString *stamp, CGFloat scale) {
    NSDictionary *entry = gEntries[identifier];
    if (!gPack || !stamp.length || ![entry[@"stamp"] isEqualToString:stamp]) return nil;
    NSRange range = NSMakeRange([entry[@"offset"] unsignedLongLongValue], [entry[@"length"] unsignedLongLongValue]);
    if (NSMaxRange(range) > gPack.length) return nil;
    return [UIImage imageWithData:[gPack subdataWithRange:range] scale:scale];
}

// Appends the new PNGs in one write and rewrites the small index once.
static void VDTIconStore(NSDictionary<NSString *, NSArray *> *pending) {
    if (!pending.count) return;
    NSString *packPath = VDTIconPackPath();
    if (!VDTEnsureDataDirectory(packPath.stringByDeletingLastPathComponent)) return;
    NSFileManager *fm = NSFileManager.defaultManager;
    if (![fm fileExistsAtPath:packPath]) [fm createFileAtPath:packPath contents:nil attributes:nil];
    NSFileHandle *handle = [NSFileHandle fileHandleForWritingAtPath:packPath];
    if (!handle) return;
    unsigned long long end = 0;
    NSMutableData *blob = [NSMutableData data];
    NSMutableDictionary *added = [NSMutableDictionary dictionary];
    @try {
        end = [handle seekToEndOfFile];
        if (end > VDT_ICON_PACK_LIMIT) { [handle closeFile]; VDTIconResetDisk(); return; }
        for (NSString *identifier in pending) {
            NSString *stamp = pending[identifier][0]; NSData *png = pending[identifier][1];
            if (png.length > VDT_ICON_ENTRY_LIMIT) continue;
            added[identifier] = @{@"stamp": stamp, @"offset": @(end + blob.length), @"length": @(png.length)};
            [blob appendData:png];
        }
        [handle writeData:blob];
        [handle synchronizeFile];
        [handle closeFile];
    } @catch (NSException *e) {
        [handle closeFile];
        return; // Index untouched: the partial tail is simply never referenced.
    }
    [gEntries addEntriesFromDictionary:added];
    NSData *index = [NSPropertyListSerialization dataWithPropertyList:@{@"schema": @(VDT_ICON_CACHE_SCHEMA),
        @"build": VDTOSBuild(), @"scale": @((int)lround(gScale)), @"entries": gEntries}
        format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil];
    // A failed write only costs the next open a render.
    [index writeToFile:VDTIconIndexPath() options:NSDataWritingAtomic error:nil];
    VDTIconMapPack();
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
        VDTIconOpen(scale);
        NSMutableDictionary<NSString *, NSArray *> *pending = [NSMutableDictionary dictionary];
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
                UIImage *icon = VDTIconRead(identifier, stamp, scale);
                if (!icon && canRender) {
                    icon = [UIImage _applicationIconImageForBundleIdentifier:identifier format:0 scale:scale];
                    NSData *png = icon && stamp.length ? UIImagePNGRepresentation(icon) : nil;
                    if (png.length) pending[identifier] = @[stamp, png];
                }
                if (icon) found[identifier] = icon;
                if (found.count >= 12) flush();
            }
        }
        flush();
        VDTIconStore(pending);
    });
}
