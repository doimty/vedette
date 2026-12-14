//  Copyright (c) 2021 udevs
//
//  This file is subject to the terms and conditions defined in
//  file 'LICENSE', which is part of this source code package.

#include <Foundation/Foundation.h>
#include <HBLog.h>
#include <objc/runtime.h>
#include <roothide.h>
#include <unistd.h>

#define VEDETTE_IDENTIFIER @"com.doimty.vedette"
#define VEDETTE_LEGACY_IDENTIFIER @"com.udevs.vedette"

// Runtime-resolved paths for roothide compatibility.
// jbroot() returns the original path on rootless, remapped path on roothide.
//
// Everything Vedette keeps lives in ONE folder (jbroot on RootHide, so
// runningboardd, Preferences and vedette-nicectl all resolve the same path):
//   com.doimty.vedette/
//     settings.plist                  all rules (one atomic snapshot)
//     state/nice, state/resource      root-owned engine journals and receipts
//     cache/lists, cache/icons.pack   settings-side list and icon caches
//     cache/icons.plist               icon index
//     backup/restore-snapshot.plist   rules snapshot for reset / removal
//     logs/                           diagnostics (probe marker)
// The folder and every subfolder except state/ belong to mobile.
static inline NSString *VDTDataDirectory(void) {
    static NSString *path;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        path = jbroot(@"/var/mobile/Library/Preferences/com.doimty.vedette");
    });
    return path;
}
#define VDT_DATA_DIRECTORY VDTDataDirectory()
#define VDT_DATA_SUBPATH(component) [VDT_DATA_DIRECTORY stringByAppendingPathComponent:(component)]
#define VDT_STATE_ROOT_DIRECTORY(name) [VDT_DATA_SUBPATH(@"state") stringByAppendingPathComponent:(name)]
#define VDT_CACHE_DIRECTORY(name) [VDT_DATA_SUBPATH(@"cache") stringByAppendingPathComponent:(name)]
#define VDT_BACKUP_DIRECTORY VDT_DATA_SUBPATH(@"backup")
#define VDT_LOGS_DIRECTORY VDT_DATA_SUBPATH(@"logs")

static inline NSString *VDTPrefsPath(void) {
    static NSString *path;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ path = VDT_DATA_SUBPATH(@"settings.plist"); });
    return path;
}

static inline NSString *VDTPrefsPathTmp(void) {
    static NSString *path;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        path = [VDT_BACKUP_DIRECTORY stringByAppendingPathComponent:@"restore-snapshot.plist"];
    });
    return path;
}

// Rules saved by Vedette 1.1.15 - 1.2.5 next to the folder, and by udevs'
// original package or Vedette <= 1.1.14. Read only for one-time migration;
// afterwards each is renamed to *.migrated so a reset can never resurrect it.
static inline NSString *VDTPreviousPrefsPath(void) {
    static NSString *path;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        path = jbroot(@"/var/mobile/Library/Preferences/com.doimty.vedette.plist");
    });
    return path;
}
static inline NSString *VDTLegacyPrefsPath(void) {
    static NSString *path;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        path = jbroot(@"/var/mobile/Library/Preferences/com.udevs.vedette.plist");
    });
    return path;
}

#define PREFS_PATH VDTPrefsPath()
#define PREFS_PATH_TMP VDTPrefsPathTmp()
#define PREFS_PATH_PREVIOUS VDTPreviousPrefsPath()
#define PREFS_PATH_LEGACY VDTLegacyPrefsPath()

// Creates the Vedette folder and one mobile-owned subfolder (cache/<x>,
// backup, logs). When a root process (runningboardd, nicectl) creates them,
// they are handed to the owner of the Preferences directory so the settings
// bundle can still write there. Never use it for state/ (root only).
static inline BOOL VDTEnsureDataDirectory(NSString *directory) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *root = VDT_DATA_DIRECTORY;
    if (![directory hasPrefix:root]) return NO;
    NSMutableArray<NSString *> *missing = [NSMutableArray array];
    for (NSString *path = directory; path.length >= root.length; path = path.stringByDeletingLastPathComponent) {
        BOOL isDirectory = NO;
        if ([fm fileExistsAtPath:path isDirectory:&isDirectory]) {
            if (!isDirectory) return NO;
            break;
        }
        [missing insertObject:path atIndex:0];
        if ([path isEqualToString:root]) break;
    }
    if (!missing.count) return YES;
    NSDictionary *owner = nil;
    if (geteuid() == 0) {
        NSDictionary *container = [fm attributesOfItemAtPath:root.stringByDeletingLastPathComponent error:nil];
        if (container[NSFileOwnerAccountID] && container[NSFileGroupOwnerAccountID]) {
            owner = @{NSFileOwnerAccountID: container[NSFileOwnerAccountID],
                      NSFileGroupOwnerAccountID: container[NSFileGroupOwnerAccountID]};
        }
    }
    for (NSString *path in missing) {
        NSError *error = nil;
        if (![fm createDirectoryAtPath:path withIntermediateDirectories:NO
                attributes:@{NSFilePosixPermissions: @0755} error:&error] &&
            ![fm fileExistsAtPath:path]) return NO;
        if (owner) [fm setAttributes:owner ofItemAtPath:path error:nil];
    }
    return YES;
}

// Moves the previous rules file (or udevs' legacy one) into settings.plist when
// no settings.plist exists yet. postinst performs the same move as root with
// ownership preserved; this covers a settings bundle opened first.
static inline BOOL VDTMigrateLegacyPrefsIfNeeded(void) {
    NSFileManager *fm = [NSFileManager defaultManager];
    if ([fm fileExistsAtPath:PREFS_PATH]) return NO;
    for (NSString *source in @[PREFS_PATH_PREVIOUS, PREFS_PATH_LEGACY]) {
        if (![fm fileExistsAtPath:source]) continue;
        id rules = [NSDictionary dictionaryWithContentsOfFile:source];
        if (![rules isKindOfClass:[NSDictionary class]]) continue;
        if (!VDTEnsureDataDirectory(VDT_DATA_DIRECTORY)) return NO;
        if (![rules writeToFile:PREFS_PATH atomically:YES]) return NO;
        NSString *kept = [source stringByAppendingPathExtension:@"migrated"];
        [fm removeItemAtPath:kept error:nil];
        [fm moveItemAtPath:source toPath:kept error:nil];
        return YES;
    }
    return NO;
}

#define NOTIFY_PID_NN "com.udevs.vedette.notify-pid"
#define PREFS_CHANGED_NN @"com.udevs.vedette.prefschanged"
#define RESTORE_ALL_MONITORS_NN @"com.udevs.vedette.restore-all-monitors"

#define VDT_JBROOT_PATH(path) jbroot(@(path))
