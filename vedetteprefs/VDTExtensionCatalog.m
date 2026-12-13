// Copyright (c) 2026 Vedette contributors.
// SPDX-License-Identifier: GPL-3.0-only
#import "VDTExtensionCatalog.h"
#import "../PrivateHeaders.h"
#import "../VDTBundleIdentity.h"
#import "VDTListDiskCache.h"

// Match AltList 9db09f9's workspace observer selectors, not its instance cache.
@interface LSApplicationWorkspace (VDTCatalogObservation)
- (void)addObserver:(id)observer;
- (void)removeObserver:(id)observer;
@end

// Read-only one-level PlugIns enumeration; never a recursive filesystem scan.
// nil means failure, @[] is a successfully enumerated empty catalog.
static NSArray *VDTScanExtensions(void) {
    Class workspaceClass = objc_getClass("LSApplicationWorkspace");
    if (![workspaceClass respondsToSelector:@selector(defaultWorkspace)]) return nil;
    LSApplicationWorkspace *workspace = [workspaceClass defaultWorkspace];
    if (![workspace respondsToSelector:@selector(allApplications)]) return nil;
    id applications = [workspace allApplications];
    if (![applications isKindOfClass:[NSArray class]]) return nil;
    NSMutableDictionary *byIdentifier = [NSMutableDictionary new];
    for (LSApplicationProxy *proxy in applications) {
        @autoreleasepool {
            if (![proxy respondsToSelector:@selector(bundleURL)]) continue;
            NSURL *appURL = proxy.bundleURL;
            if (![appURL isKindOfClass:[NSURL class]] || !appURL.isFileURL ||
                [appURL.path.pathExtension caseInsensitiveCompare:@"app"] != NSOrderedSame) continue;
            NSString *pluginsPath = [appURL.path stringByAppendingPathComponent:@"PlugIns"];
            NSError *error = nil;
            NSArray *children = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:pluginsPath error:&error];
            if (!children) {
                // Applications without PlugIns are normal; other IO errors are not empty success.
                if ([error.domain isEqualToString:NSCocoaErrorDomain] &&
                    (error.code == NSFileNoSuchFileError || error.code == NSFileReadNoSuchFileError)) continue;
                return nil;
            }
            for (NSString *child in [children sortedArrayUsingSelector:@selector(compare:)]) {
                if ([child.pathExtension caseInsensitiveCompare:@"appex"] != NSOrderedSame) continue;
                NSString *path = [pluginsPath stringByAppendingPathComponent:child];
                NSString *plist = [path stringByAppendingPathComponent:@"Info.plist"];
                if ([[NSFileManager defaultManager] fileExistsAtPath:plist] &&
                    ![[NSFileManager defaultManager] isReadableFileAtPath:plist]) return nil;
                NSDictionary *info = VDTReadExtensionBundleInfo(path, nil);
                NSString *identifier = info[@"extensionIdentifier"];
                if (!identifier || byIdentifier[identifier]) continue;
                NSMutableDictionary *record = [NSMutableDictionary new];
                // Freeze strings too; never keep LS proxies or mutable plist values.
                for (NSString *key in info) {
                    id value = info[key];
                    if ([value isKindOfClass:NSString.class]) record[[key copy]] = [value copy];
                }
                record[@"containingAppName"] = [appURL.path.lastPathComponent.stringByDeletingPathExtension copy] ?: @"";
                if ([proxy respondsToSelector:@selector(bundleIdentifier)] &&
                    [proxy.bundleIdentifier isKindOfClass:NSString.class])
                    record[@"containingAppIdentifier"] = [proxy.bundleIdentifier copy];
                byIdentifier[identifier] = [record copy];
            }
        }
    }
    NSMutableArray *result = [NSMutableArray new];
    for (NSString *identifier in [[byIdentifier allKeys] sortedArrayUsingSelector:@selector(compare:)])
        [result addObject:byIdentifier[identifier]];
    return [result copy];
}

#define VDT_EXTENSION_CACHE_SCHEMA 1

// OS build plus, for every application LaunchServices lists, its bundle path,
// identifier and the inode/mtime of its Info.plist, its PlugIns directory and
// each .appex Info.plist inside it: what VDTScanExtensions reads, without
// parsing any of it. Sorted, so LaunchServices' order does not matter. nil
// whenever the scan itself would fail at the same step.
static NSDictionary *VDTExtensionSourceFingerprint(void) {
    Class workspaceClass = objc_getClass("LSApplicationWorkspace");
    if (![workspaceClass respondsToSelector:@selector(defaultWorkspace)]) return nil;
    LSApplicationWorkspace *workspace = [workspaceClass defaultWorkspace];
    if (![workspace respondsToSelector:@selector(allApplications)]) return nil;
    id applications = [workspace allApplications];
    if (![applications isKindOfClass:[NSArray class]]) return nil;
    NSMutableArray<NSString *> *entries = [NSMutableArray new];
    for (LSApplicationProxy *proxy in applications) {
        @autoreleasepool {
            if (![proxy respondsToSelector:@selector(bundleURL)]) continue;
            NSURL *appURL = proxy.bundleURL;
            if (![appURL isKindOfClass:[NSURL class]] || !appURL.isFileURL ||
                [appURL.path.pathExtension caseInsensitiveCompare:@"app"] != NSOrderedSame) continue;
            NSString *appPath = appURL.path;
            NSString *owner = @"";
            if ([proxy respondsToSelector:@selector(bundleIdentifier)] &&
                [proxy.bundleIdentifier isKindOfClass:NSString.class]) owner = proxy.bundleIdentifier;
            NSString *pluginsPath = [appPath stringByAppendingPathComponent:@"PlugIns"];
            NSMutableArray<NSString *> *parts = [NSMutableArray arrayWithObjects:appPath, owner,
                VDTListDiskCacheStamp([appPath stringByAppendingPathComponent:@"Info.plist"]),
                VDTListDiskCacheStamp(pluginsPath), nil];
            NSError *error = nil;
            NSArray *children = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:pluginsPath error:&error];
            if (!children) {
                if (![error.domain isEqualToString:NSCocoaErrorDomain] ||
                    (error.code != NSFileNoSuchFileError && error.code != NSFileReadNoSuchFileError)) return nil;
                children = @[];
            }
            for (NSString *child in [children sortedArrayUsingSelector:@selector(compare:)]) {
                if ([child.pathExtension caseInsensitiveCompare:@"appex"] != NSOrderedSame) continue;
                NSString *plist = [[pluginsPath stringByAppendingPathComponent:child]
                    stringByAppendingPathComponent:@"Info.plist"];
                [parts addObject:[NSString stringWithFormat:@"%@=%@", child, VDTListDiskCacheStamp(plist)]];
            }
            [entries addObject:[parts componentsJoinedByString:@"|"]];
        }
    }
    [entries sortUsingSelector:@selector(compare:)];
    return @{@"schema": @(VDT_EXTENSION_CACHE_SCHEMA), @"build": VDTListDiskCacheOSBuild(),
             @"applications": [entries copy]};
}

// nil for any malformed cache; never a partially trusted list. Same shape the
// scan publishes: string-only records with unique extension identifiers. An
// empty array is a real, successfully enumerated empty catalog.
static NSArray *VDTExtensionRecordsFromCache(id cached) {
    if (![cached isKindOfClass:[NSArray class]]) return nil;
    NSMutableArray *records = [NSMutableArray arrayWithCapacity:[(NSArray *)cached count]];
    NSMutableSet<NSString *> *seen = [NSMutableSet new];
    for (id record in (NSArray *)cached) {
        if (![record isKindOfClass:[NSDictionary class]]) return nil;
        __block BOOL valid = YES;
        [(NSDictionary *)record enumerateKeysAndObjectsUsingBlock:^(id key, id value, BOOL *stop) {
            if (![key isKindOfClass:NSString.class] || ![value isKindOfClass:NSString.class]) { valid = NO; *stop = YES; }
        }];
        NSString *identifier = valid ? ((NSDictionary *)record)[@"extensionIdentifier"] : nil;
        if (!identifier.length || [seen containsObject:identifier]) return nil;
        [seen addObject:identifier];
        [records addObject:[(NSDictionary *)record copy]];
    }
    return [records copy];
}

@implementation VDTExtensionCatalog
+ (instancetype)sharedInstance {
    NSAssert(NSThread.isMainThread, @"Catalog access must be on main");
    static VDTExtensionCatalog *instance;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ instance = [self new]; });
    return instance;
}
- (instancetype)init {
    NSAssert(NSThread.isMainThread, @"Catalog state must be on main");
    if ((self = [super init])) {
        VDTListCatalogInit(&_state);
        _observers = [NSHashTable weakObjectsHashTable];
        Class workspaceClass = objc_getClass("LSApplicationWorkspace");
        LSApplicationWorkspace *workspace = [workspaceClass respondsToSelector:@selector(defaultWorkspace)]
            ? [workspaceClass defaultWorkspace] : nil;
        if ([workspace respondsToSelector:@selector(addObserver:)]) [workspace addObserver:self];
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(applicationBecameActive:)
            name:@"UIApplicationDidBecomeActiveNotification" object:nil];
    }
    return self;
}
// A disk snapshot shown while it is revalidated counts as loaded for display.
- (BOOL)loaded { NSAssert(NSThread.isMainThread, @"Main only"); return _state.loaded || _records != nil; }
- (BOOL)loading { NSAssert(NSThread.isMainThread, @"Main only"); return _state.loading; }
- (BOOL)failed { NSAssert(NSThread.isMainThread, @"Main only"); return _state.failed; }
- (NSArray *)records { NSAssert(NSThread.isMainThread, @"Main only"); return _records; }
- (void)ensureLoaded {
    NSAssert(NSThread.isMainThread, @"Main only");
    [self beginScanWithFallback:YES];
}
- (void)refresh {
    if (!NSThread.isMainThread) { dispatch_async(dispatch_get_main_queue(), ^{ [self refresh]; }); return; }
    // Explicit refresh (pull to refresh, Retry, LaunchServices events) rescans.
    _forceRescan = YES;
    VDTListCatalogInvalidate(&_state);
    [self beginScanWithFallback:NO];
}
- (void)beginScanWithFallback:(BOOL)fallback {
    NSAssert(NSThread.isMainThread, @"Main only");
    // A cache write that failed earlier is retried whenever the list is wanted.
    VDTListDiskCacheRetryPendingWrite(VDTListDiskCacheExtensions);
    if (!VDTListCatalogEnsure(&_state, NSProcessInfo.processInfo.systemUptime, fallback)) return;
    uint64_t generation = _state.activeGeneration;
    // Only the first load of a process may answer from disk; every later scan
    // (refresh, LaunchServices events, bounded fallback) rescans as before.
    BOOL useCache = !_forceRescan && _records == nil;
    _forceRescan = NO;
    [self notifyObservers];
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        @autoreleasepool {
            NSArray *records = nil;
            NSArray *cached = nil;
            NSDictionary *cachedFingerprint = nil;
            BOOL relocated = NO;
            if (useCache) {
                cached = VDTExtensionRecordsFromCache(
                    VDTListDiskCacheRead(VDTListDiskCacheExtensions, &cachedFingerprint, &relocated));
                // Show the previous rows at once; the fingerprint below decides
                // whether they stand or a rescan replaces them.
                if (cached) [self scheduleInterimRecords:cached generation:generation];
            }
            // Taken before scanning: a change during the scan makes the stored
            // fingerprint older than the list, which only costs a later rescan.
            NSDictionary *fingerprint = VDTExtensionSourceFingerprint();
            if (cached && fingerprint && [cachedFingerprint isEqual:fingerprint]) {
                records = cached;
                // Matched only after following a jbroot rename: store it under
                // the current jbroot now so later launches compare directly.
                if (relocated) (void)VDTListDiskCacheWrite(VDTListDiskCacheExtensions, fingerprint, records);
            }
            if (!records) {
                @try { records = VDTScanExtensions(); }
                @catch (NSException *exception) { (void)exception; }
                if (records && fingerprint) (void)VDTListDiskCacheWrite(VDTListDiskCacheExtensions, fingerprint, records);
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                VDTListCatalogCompletion completion = VDTListCatalogComplete(&self->_state, generation, records != nil);
                if (completion == VDTListCatalogIgnored) return;
                if (completion == VDTListCatalogPublish) self->_records = [records copy];
                if (completion != VDTListCatalogSuperseded) [self notifyObservers];
                // Complete stale work first; one follow-up for every merged invalidation.
                [self beginScanWithFallback:NO];
            });
        }
    });
}
// Any thread. Publishes disk rows only for the scan that is still running and
// never over a snapshot that is already shown.
- (void)scheduleInterimRecords:(NSArray *)records generation:(uint64_t)generation {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!self->_state.loading || self->_state.activeGeneration != generation || self->_records) return;
        self->_records = [records copy];
        [self notifyObservers];
    });
}
- (void)addObserver:(id<VDTExtensionCatalogObserver>)observer {
    NSAssert(NSThread.isMainThread, @"Main only");
    [_observers addObject:observer];
}
- (void)removeObserver:(id<VDTExtensionCatalogObserver>)observer {
    NSAssert(NSThread.isMainThread, @"Main only");
    [_observers removeObject:observer];
}
- (void)notifyObservers {
    NSAssert(NSThread.isMainThread, @"Main only");
    for (id<VDTExtensionCatalogObserver> observer in _observers.allObjects)
        [observer extensionCatalogDidUpdate:self];
}
- (void)applicationsDidInstall:(id)applications { (void)applications; [self refresh]; }
- (void)applicationsDidUninstall:(id)applications { (void)applications; [self refresh]; }
- (void)applicationsDidUpdate:(id)applications { (void)applications; [self refresh]; }
- (void)applicationBecameActive:(NSNotification *)notification {
    (void)notification;
    if (!NSThread.isMainThread) { dispatch_async(dispatch_get_main_queue(), ^{ [self ensureLoaded]; }); return; }
    [self ensureLoaded];
}
@end
