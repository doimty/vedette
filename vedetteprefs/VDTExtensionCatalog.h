// Copyright (c) 2026 Vedette contributors.
// SPDX-License-Identifier: GPL-3.0-only
#import <Foundation/Foundation.h>
#import "VDTListCatalog.h"

@class VDTExtensionCatalog;
@protocol VDTExtensionCatalogObserver <NSObject>
- (void)extensionCatalogDidUpdate:(VDTExtensionCatalog *)catalog;
@end

/* All API/state/observers are main-thread confined. Records and their string
 * values are immutable; no controller, proxy or PID is retained in the snapshot.
 * The last successful snapshot is also kept on disk in its own file
 * (VDTListDiskCache, extensions.plist): the first load of a Settings process
 * shows it at once and rescans only when its fingerprint differs. Refresh,
 * LaunchServices events and the bounded fallback always rescan.
 * loaded is YES as soon as a snapshot is shown, including a disk snapshot that
 * is still being revalidated.
 */
@interface VDTExtensionCatalog : NSObject {
    VDTListCatalogState _state;
    NSHashTable *_observers;
    NSArray<NSDictionary<NSString *, NSString *> *> *_records;
    BOOL _forceRescan;
}
@property (nonatomic, readonly) BOOL loaded;
@property (nonatomic, readonly) BOOL loading;
@property (nonatomic, readonly) BOOL failed;
@property (nonatomic, readonly, copy) NSArray<NSDictionary<NSString *, NSString *> *> *records;
+ (instancetype)sharedInstance;
- (void)ensureLoaded;
- (void)refresh;
- (void)addObserver:(id<VDTExtensionCatalogObserver>)observer;
- (void)removeObserver:(id<VDTExtensionCatalogObserver>)observer;
@end
