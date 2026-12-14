// Copyright (c) 2026 Vedette contributors.
// SPDX-License-Identifier: GPL-3.0-only
#import <UIKit/UIKit.h>

// App icons for the app and extension lists, kept in memory and on disk in two
// files under Vedette's folder: cache/icons.pack (PNGs back to back, mapped)
// and cache/icons.plist (index). Each icon is stored
// with a stamp of its app bundle (path, inode and mtime of its Info.plist), so
// an update or reinstall re-renders it; an OS update drops the whole cache.

// Main thread. Memory only; nil when the icon has not been loaded yet.
UIImage *VDTIconCacheMemory(NSString *bundleIdentifier);

// Main thread. Loads every missing icon off the main thread (disk first, then
// UIKit) and calls done on main with each small batch it finds, in order.
void VDTIconCacheLoad(NSArray<NSString *> *bundleIdentifiers, CGFloat scale,
    void (^done)(NSDictionary<NSString *, UIImage *> *icons));
