// Copyright (c) 2026 Vedette contributors.
// SPDX-License-Identifier: GPL-3.0-only
#import <Foundation/Foundation.h>

// Persistent list caches in Vedette's settings folder (VDT_DATA_DIRECTORY/cache/lists), one file per list so
// no list can overwrite another:
//   Preferences/com.doimty.vedette/cache/lists/<name>.plist    {fingerprint, records, jbroot}
//   Preferences/com.doimty.vedette/logs/list-cache-error.txt   the most recent write failure
// Each file is capped at VDT_LIST_DISK_CACHE_LIMIT, for reads and writes. The
// owner defines its fingerprint and validates its records; this module only
// stores them and follows a RootHide jbroot rename (.jbroot-<hex> changes on
// every re-jailbreak after a hard reboot) so a renamed jbroot is not a miss.
#define VDT_LIST_DISK_CACHE_LIMIT (8 * 1024 * 1024)

#ifdef __cplusplus
extern "C" {
#endif

extern NSString *const VDTListDiskCacheDaemons;     // daemons.plist
extern NSString *const VDTListDiskCacheExtensions;  // extensions.plist

// kern.osversion, "" when unavailable.
NSString *VDTListDiskCacheOSBuild(void);
// "inode|mtime" of path, or "missing".
NSString *VDTListDiskCacheStamp(NSString *path);

// Any thread. The stored records (nil when missing, oversized or malformed) and
// their fingerprint. When the file was written under another jbroot, every
// string in both (dictionary keys, arrays, plists nested in NSData) has already
// been moved to the current jbroot and *relocated is YES; the caller compares
// fingerprints after that and should rewrite the file on a match. Files without
// a "jbroot" entry are returned unchanged.
id VDTListDiskCacheRead(NSString *name, NSDictionary **fingerprint, BOOL *relocated);

// Any thread except this module's own queue; blocks until the write finished.
// Stores records with fingerprint and the current jbroot. A failure is logged,
// written to logs/list-cache-error.txt, and an IO failure is kept for
// VDTListDiskCacheRetryPendingWrite. A later write always replaces it: one
// failure never stops future writes.
BOOL VDTListDiskCacheWrite(NSString *name, NSDictionary *fingerprint, id records);

// Any thread, never blocks. Retries the last failed write of name, if any.
void VDTListDiskCacheRetryPendingWrite(NSString *name);

#ifdef __cplusplus
}
#endif
