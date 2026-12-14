//  Copyright (c) 2021 udevs
//
//  This file is subject to the terms and conditions defined in
//  file 'LICENSE', which is part of this source code package.

#include <Foundation/Foundation.h>
#include <HBLog.h>
#include <objc/runtime.h>
#include <roothide.h>

#define VEDETTE_IDENTIFIER @"com.doimty.vedette"
#define VEDETTE_LEGACY_IDENTIFIER @"com.udevs.vedette"

// Runtime-resolved paths for roothide compatibility.
// jbroot() returns the original path on rootless, remapped path on roothide.
static inline NSString *VDTPrefsPath(void) {
    static NSString *path;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        path = jbroot(@"/var/mobile/Library/Preferences/com.doimty.vedette.plist");
    });
    return path;
}

// Rules saved by udevs' original package or Vedette <= 1.1.14. Read only for
// one-time migration; afterwards it is renamed to *.migrated so a later reset
// can never resurrect old rules.
static inline NSString *VDTLegacyPrefsPath(void) {
    static NSString *path;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        path = jbroot(@"/var/mobile/Library/Preferences/com.udevs.vedette.plist");
    });
    return path;
}

static inline NSString *VDTPrefsPathTmp(void) {
    static NSString *path;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        path = jbroot(@"/var/tmp/com.doimty.vedette.plist");
    });
    return path;
}

// Vedette's own folder next to its settings plist (jbroot on RootHide, so
// runningboardd, Preferences and vedette-nicectl all resolve the same path;
// the real rootfs Caches is not writable from runningboardd there).
//   state/nice, state/resource  root-owned engine journals and receipts
//   lists/, icons/              settings-side list and icon caches
#define VDT_DATA_DIRECTORY jbroot(@"/var/mobile/Library/Preferences/com.doimty.vedette")
#define VDT_STATE_ROOT_DIRECTORY(name) [[VDT_DATA_DIRECTORY stringByAppendingPathComponent:@"state"] stringByAppendingPathComponent:(name)]

#define PREFS_PATH VDTPrefsPath()
#define PREFS_PATH_TMP VDTPrefsPathTmp()
#define PREFS_PATH_LEGACY VDTLegacyPrefsPath()

// Copies legacy rules to PREFS_PATH when no new file exists yet. Must run in a
// process that owns the mobile Preferences directory (the settings bundle);
// postinst performs the same copy as root with ownership preserved.
static inline BOOL VDTMigrateLegacyPrefsIfNeeded(void) {
    NSFileManager *fm = [NSFileManager defaultManager];
    if ([fm fileExistsAtPath:PREFS_PATH] || ![fm fileExistsAtPath:PREFS_PATH_LEGACY]) return NO;
    id legacy = [NSDictionary dictionaryWithContentsOfFile:PREFS_PATH_LEGACY];
    if (![legacy isKindOfClass:[NSDictionary class]]) return NO;
    if (![legacy writeToFile:PREFS_PATH atomically:YES]) return NO;
    NSString *kept = [PREFS_PATH_LEGACY stringByAppendingPathExtension:@"migrated"];
    [fm removeItemAtPath:kept error:nil];
    [fm moveItemAtPath:PREFS_PATH_LEGACY toPath:kept error:nil];
    return YES;
}

#define NOTIFY_PID_NN "com.udevs.vedette.notify-pid"
#define PREFS_CHANGED_NN @"com.udevs.vedette.prefschanged"
#define RESTORE_ALL_MONITORS_NN @"com.udevs.vedette.restore-all-monitors"

#define VDT_JBROOT_PATH(path) jbroot(@(path))
