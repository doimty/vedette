// Copyright (c) 2019-2021 Lars Fröder

// Permission is hereby granted, free of charge, to any person obtaining a copy
// of this software and associated documentation files (the "Software"), to deal
// in the Software without restriction, including without limitation the rights
// to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
// copies of the Software, and to permit persons to whom the Software is
// furnished to do so, subject to the following conditions:

// The above copyright notice and this permission notice shall be included in all
// copies or substantial portions of the Software.

// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
// IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
// FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
// AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
// LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
// OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
// SOFTWARE.

#import "CHPDaemonList.h"
#import "CHPDaemonInfo.h"
#import "../../Common.h"
#import "../../VDTSpringBoardIdentity.h"

#import <dirent.h>
#import <errno.h>
#import <sys/stat.h>
#import <sys/sysctl.h>

// Persistent daemon catalogue. A full scan walks every LaunchDaemons plist,
// recursively enumerates /System/Library/(Private)Frameworks for .xpc bundles
// and lists /usr/{libexec,bin,sbin}: seconds on device, and paid again on
// every cold Settings launch. The result is cached under the mobile user's
// Caches together with a cheap fingerprint of its sources; a matching
// fingerprint skips the scan entirely. Pull to refresh always rescans.
#define VDT_DAEMON_CACHE_SCHEMA 2
#define VDT_DAEMON_CACHE_LIMIT (8 * 1024 * 1024)

static NSString *VDTDaemonCachePath(void) {
    NSString *caches = NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES).firstObject;
    return caches.length ? [caches stringByAppendingPathComponent:@"com.doimty.vedette/daemon-list.plist"] : nil;
}

// RootHide renames its .jbroot-<hex> directory on every re-jailbreak after a
// hard reboot (a userspace reboot keeps it). The cache records the jbroot it
// was written under so a read can follow the rename instead of rescanning.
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

// OS build (covers the sealed system volume) plus inode/mtime of every
// directory the scan lists (adding or removing an entry bumps its mtime) and
// the entry count of the jailbreak LaunchDaemons directory.
static NSDictionary *VDTDaemonSourceFingerprint(void) {
    char build[64] = {0};
    size_t size = sizeof(build) - 1;
    NSString *osBuild = sysctlbyname("kern.osversion", build, &size, NULL, 0) == 0 ? @(build) : @"";
    NSString *jbDaemons = VDT_JBROOT_PATH("/Library/LaunchDaemons");
    NSMutableArray *directories = [NSMutableArray array];
    for (NSString *path in @[@"/System/Library/LaunchDaemons", @"/System/Library/NanoLaunchDaemons", jbDaemons,
                             @"/System/Library/Frameworks", @"/System/Library/PrivateFrameworks",
                             @"/usr/libexec", @"/usr/bin", @"/usr/sbin"]) {
        struct stat info;
        if (stat(path.fileSystemRepresentation, &info) != 0) {
            [directories addObject:[path stringByAppendingString:@"|missing"]];
            continue;
        }
        [directories addObject:[NSString stringWithFormat:@"%@|%llu|%lld.%ld", path,
            (unsigned long long)info.st_ino, (long long)info.st_mtimespec.tv_sec, (long)info.st_mtimespec.tv_nsec]];
    }
    NSArray *jbEntries = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:jbDaemons error:nil];
    return @{@"schema": @(VDT_DAEMON_CACHE_SCHEMA), @"build": osBuild, @"directories": directories,
             @"jbLaunchDaemons": @(jbEntries.count)};
}

static NSArray *VDTDaemonRecordsFromInfos(NSArray<VDTDaemonInfo *> *infos) {
    NSMutableArray *records = [NSMutableArray arrayWithCapacity:infos.count];
    for (VDTDaemonInfo *info in infos) {
        if (!info.executablePath.length) continue;
        NSMutableDictionary *record = [NSMutableDictionary dictionaryWithObject:info.executablePath forKey:@"path"];
        if (info.plistIdentifier.length) record[@"plist"] = info.plistIdentifier;
        [records addObject:record];
    }
    return records;
}

// nil for any malformed cache; never a partially trusted list.
static NSArray<VDTDaemonInfo *> *VDTDaemonInfosFromRecords(id records) {
    if (![records isKindOfClass:NSArray.class] || [records count] == 0) return nil;
    NSMutableArray *infos = [NSMutableArray arrayWithCapacity:[records count]];
    for (id record in (NSArray *)records) {
        if (![record isKindOfClass:NSDictionary.class]) return nil;
        id path = record[@"path"], plist = record[@"plist"];
        if (![path isKindOfClass:NSString.class] || [path length] == 0) return nil;
        if (plist && ![plist isKindOfClass:NSString.class]) return nil;
        VDTDaemonInfo *info = [[VDTDaemonInfo alloc] init];
        info.executablePath = path;
        info.plistIdentifier = plist;
        [infos addObject:info];
    }
    return [infos copy];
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
        // the fingerprint's "path|inode|mtime" entries.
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
static id VDTRelocateObject(id object, VDTPathRewriter rewrite) {
    if ([object isKindOfClass:NSString.class]) return rewrite(object);
    if ([object isKindOfClass:NSArray.class]) {
        NSMutableArray *array = [NSMutableArray arrayWithCapacity:[object count]];
        for (id item in (NSArray *)object) [array addObject:VDTRelocateObject(item, rewrite)];
        return [array copy];
    }
    if ([object isKindOfClass:NSDictionary.class]) {
        NSMutableDictionary *dictionary = [NSMutableDictionary dictionaryWithCapacity:[object count]];
        [(NSDictionary *)object enumerateKeysAndObjectsUsingBlock:^(id key, id value, BOOL *stop) {
            (void)stop;
            dictionary[(id<NSCopying>)VDTRelocateObject(key, rewrite)] = VDTRelocateObject(value, rewrite);
        }];
        return [dictionary copy];
    }
    if ([object isKindOfClass:NSData.class]) {
        NSPropertyListFormat format = NSPropertyListBinaryFormat_v1_0;
        id nested = [NSPropertyListSerialization propertyListWithData:object options:NSPropertyListImmutable
            format:&format error:nil];
        // Not a plist, or OpenStep (which cannot be written back): keep the bytes.
        if (!nested || format == NSPropertyListOpenStepFormat) return object;
        id relocated = VDTRelocateObject(nested, rewrite);
        if ([relocated isEqual:nested]) return object;
        NSData *data = [NSPropertyListSerialization dataWithPropertyList:relocated format:format options:0 error:nil];
        return data ?: object;
    }
    return object;
}

// When the cache was written under another RootHide jbroot, every recorded
// jbroot path (fingerprint and daemons) is moved to the current one before the
// caller compares fingerprints; *relocated reports that it happened. Caches
// without a "jbroot" key (written by older builds) are returned unchanged.
static NSArray<VDTDaemonInfo *> *VDTReadDaemonCache(NSDictionary **fingerprint, BOOL *relocated) {
    if (relocated) *relocated = NO;
    NSString *path = VDTDaemonCachePath();
    NSNumber *size = path ? [[NSFileManager defaultManager] attributesOfItemAtPath:path error:nil][NSFileSize] : nil;
    if (!size || size.unsignedLongLongValue > VDT_DAEMON_CACHE_LIMIT) return nil;
    NSData *data = [NSData dataWithContentsOfFile:path];
    id plist = data ? [NSPropertyListSerialization propertyListWithData:data options:NSPropertyListImmutable
        format:NULL error:nil] : nil;
    if (![plist isKindOfClass:NSDictionary.class] || ![plist[@"fingerprint"] isKindOfClass:NSDictionary.class]) return nil;
    id cachedFingerprint = plist[@"fingerprint"], daemons = plist[@"daemons"];
    BOOL moved = NO;
    VDTPathRewriter rewrite = VDTMakeJBRootRewriter(plist[@"jbroot"], VDTCurrentJBRoot());
    if (rewrite) {
        cachedFingerprint = VDTRelocateObject(cachedFingerprint, rewrite);
        daemons = VDTRelocateObject(daemons, rewrite);
        moved = YES;
    }
    NSArray *infos = VDTDaemonInfosFromRecords(daemons);
    if (infos && fingerprint) *fingerprint = cachedFingerprint;
    if (infos && relocated) *relocated = moved;
    return infos;
}

static void VDTWriteDaemonCache(NSArray<VDTDaemonInfo *> *infos, NSDictionary *fingerprint) {
    NSString *path = VDTDaemonCachePath();
    if (!path || !fingerprint) return;
    // A failed write only costs the next cold launch a scan, but say why.
    NSError *error = nil;
    NSString *directory = path.stringByDeletingLastPathComponent;
    if (![[NSFileManager defaultManager] createDirectoryAtPath:directory
            withIntermediateDirectories:YES attributes:nil error:&error]) {
        NSLog(@"[Vedette] daemon cache: cannot create %@: %@", directory, error);
        return;
    }
    NSMutableDictionary *cache = [NSMutableDictionary dictionary];
    cache[@"fingerprint"] = fingerprint;
    cache[@"daemons"] = VDTDaemonRecordsFromInfos(infos);
    NSString *root = VDTCurrentJBRoot();
    if (root.length) cache[@"jbroot"] = root;
    error = nil;
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:cache
        format:NSPropertyListBinaryFormat_v1_0 options:0 error:&error];
    if (!data) {
        NSLog(@"[Vedette] daemon cache: cannot serialize: %@", error);
        return;
    }
    error = nil;
    if (![data writeToFile:path options:NSDataWritingAtomic error:&error])
        NSLog(@"[Vedette] daemon cache: cannot write %@: %@", path, error);
}

// Missing optional sources are normal; IO errors are never successful empties.
static NSArray *VDTDaemonDirectory(NSString *path, BOOL optional) {
    NSError *error = nil;
    NSArray *entries = [[NSFileManager defaultManager] contentsOfDirectoryAtURL:
        [NSURL fileURLWithPath:path isDirectory:YES] includingPropertiesForKeys:nil options:0 error:&error];
    if (!entries && optional && [error.domain isEqualToString:NSCocoaErrorDomain] &&
        (error.code == NSFileNoSuchFileError || error.code == NSFileReadNoSuchFileError)) return @[];
    return entries;
}

@implementation VDTDaemonList

+ (instancetype)sharedInstance
{
	NSAssert(NSThread.isMainThread, @"Daemon catalog access must be on main");
	static VDTDaemonList* sharedInstance = nil;
	static dispatch_once_t onceToken;
	dispatch_once(&onceToken, ^
	{
		//Initialise instance
		sharedInstance = [[VDTDaemonList alloc] init];
	});
	return sharedInstance;
}

- (instancetype)init
{
	if ((self = [super init])) {
		NSAssert(NSThread.isMainThread, @"Main only");
		_observers = [NSHashTable weakObjectsHashTable];
		VDTListCatalogInit(&_state);
	}
	return self;
}

- (BOOL)daemonList:(NSArray*)daemonList containsDisplayName:(NSString*)displayName
{
	for(VDTDaemonInfo* info in daemonList)
	{
		if([info.displayName isEqualToString:displayName])
		{
			return YES;
		}
	}

	return NO;
}

- (BOOL)loaded { NSAssert(NSThread.isMainThread, @"Main only"); return _state.loaded; }
- (BOOL)loading { NSAssert(NSThread.isMainThread, @"Main only"); return _state.loading; }
- (BOOL)failed { NSAssert(NSThread.isMainThread, @"Main only"); return _state.failed; }
- (NSArray *)daemonList { NSAssert(NSThread.isMainThread, @"Main only"); return _daemonList; }

- (void)updateDaemonListIfNeeded
{
	NSAssert(NSThread.isMainThread, @"Main only");
	// Preserve the original loaded gate: warm opens never re-enumerate daemons.
	if (!VDTListCatalogEnsure(&_state, NSProcessInfo.processInfo.systemUptime, false)) return;
	uint64_t generation = _state.activeGeneration;
	BOOL useCache = !_forceRescan;
	BOOL showInterim = _daemonList == nil;
	_forceRescan = NO;
	[self sendReloadToObservers];
	dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
		@autoreleasepool {
			NSArray *records = nil;
			NSDictionary *fingerprint = VDTDaemonSourceFingerprint();
			if (useCache) {
				NSDictionary *cachedFingerprint = nil;
				BOOL relocated = NO;
				NSArray *cached = VDTReadDaemonCache(&cachedFingerprint, &relocated);
				if (cached && [cachedFingerprint isEqual:fingerprint]) {
					records = cached;
					// Matched only after following a jbroot rename: store it under
					// the current jbroot now so later launches compare directly.
					if (relocated) VDTWriteDaemonCache(records, fingerprint);
				} else if (cached && showInterim) {
					// Sources changed: show the previous rows at once, rescan behind them.
					dispatch_async(dispatch_get_main_queue(), ^{
						[self publishInterimDaemonList:cached generation:generation];
					});
				}
			}
			if (!records) {
				@try { records = [self scanDaemonList]; }
				@catch (NSException *exception) { (void)exception; }
				if (records) VDTWriteDaemonCache(records, fingerprint);
			}
			dispatch_async(dispatch_get_main_queue(), ^{
				VDTListCatalogCompletion completion = VDTListCatalogComplete(&self->_state, generation, records != nil);
				if (completion == VDTListCatalogIgnored) return;
				if (completion == VDTListCatalogPublish) self->_daemonList = [records copy];
				if (completion != VDTListCatalogSuperseded) [self sendReloadToObservers];
				[self updateDaemonListIfNeeded];
			});
		}
	});
}

- (void)publishInterimDaemonList:(NSArray *)list generation:(uint64_t)generation
{
	NSAssert(NSThread.isMainThread, @"Main only");
	// Only for the scan that is still running, and never over a real result.
	if (!_state.loading || _state.activeGeneration != generation || _daemonList) return;
	_daemonList = [list copy];
	[self sendReloadToObservers];
}

- (void)refresh
{
	NSAssert(NSThread.isMainThread, @"Main only");
	// Explicit refresh (pull to refresh, Retry) always rebuilds from disk.
	_forceRescan = YES;
	VDTListCatalogInvalidate(&_state);
	[self updateDaemonListIfNeeded];
}

- (NSArray *)scanDaemonList
{
	NSArray *system = VDTDaemonDirectory(@"/System/Library/LaunchDaemons", NO);
	NSArray *nano = VDTDaemonDirectory(@"/System/Library/NanoLaunchDaemons", YES);
	NSArray *extra = VDTDaemonDirectory(VDT_JBROOT_PATH("/Library/LaunchDaemons"), YES);
	if (!system || !nano || !extra) return nil;
	NSMutableArray<NSURL*>* daemonPlists = [system mutableCopy];
	[daemonPlists addObjectsFromArray:nano];
	[daemonPlists addObjectsFromArray:extra];

	for(NSURL* daemonPlistURL in [daemonPlists reverseObjectEnumerator])
	{
		if(![daemonPlistURL.pathExtension isEqualToString:@"plist"])
		{
			[daemonPlists removeObject:daemonPlistURL];
		}
	}

	NSMutableArray* daemonListM = [NSMutableArray new];

	// Known system entry, not an assertion that it is currently running. This
	// remains available when LaunchDaemons/LaunchServices omit SpringBoard.
	// Seed first so later discovery cannot replace it with a same-named binary.
	VDTDaemonInfo* springBoard = [[VDTDaemonInfo alloc] init];
	springBoard.executablePath = @VDT_SPRINGBOARD_EXECUTABLE;
	springBoard.plistIdentifier = @VDT_SPRINGBOARD_LAUNCHD_ID;
	[daemonListM addObject:springBoard];

	for(NSURL* daemonPlistURL in daemonPlists)
	{
		NSDictionary* daemonDictionary = [NSDictionary dictionaryWithContentsOfURL:daemonPlistURL];
		// One unreadable or malformed plist (often written by a third-party
		// package) must not hide every daemon; skip just that entry.
		if (![daemonDictionary isKindOfClass:NSDictionary.class]) continue;
		
		VDTDaemonInfo* info = [[VDTDaemonInfo alloc] init];

		id program = [daemonDictionary objectForKey:@"Program"];
		info.executablePath = [program isKindOfClass:NSString.class] ? program : nil;

		if(!info.executablePath)
		{
			NSArray* programArguments = [daemonDictionary objectForKey:@"ProgramArguments"];
			if ([programArguments isKindOfClass:NSArray.class] && programArguments.count > 0 &&
				[programArguments.firstObject isKindOfClass:NSString.class])
			{
				info.executablePath = programArguments.firstObject;
			}
		}

		info.plistIdentifier = [daemonPlistURL lastPathComponent].stringByDeletingPathExtension;

		// Executables inside an .app bundle are resolved as Apps by the tweak,
		// so a daemon rule for them could never match. SpringBoard is seeded above.
		BOOL insideApp = [info.executablePath rangeOfString:@".app/" options:NSCaseInsensitiveSearch].location != NSNotFound;
		if(info.executablePath && !insideApp && [[NSFileManager defaultManager] fileExistsAtPath:info.executablePath] && ![info.plistIdentifier hasSuffix:@"Jetsam"] && ![info.plistIdentifier hasSuffix:@"SimulateCrash"] && ![info.plistIdentifier hasSuffix:@"_v2"]) //Filter out some useless entries
		{
			if(![self daemonList:daemonListM containsDisplayName:info.displayName])
			{
				[daemonListM addObject:info];
			}
		}
	}

	__block BOOL frameworkReadFailed = NO;
	NSDirectoryEnumerator* systemLibraryFrameworksEnumerator = [[NSFileManager defaultManager] enumeratorAtURL:[NSURL fileURLWithPath:@"/System/Library/Frameworks" isDirectory:YES] includingPropertiesForKeys:nil options:0 errorHandler:^(NSURL *url, NSError *error)
	{
		(void)url; (void)error;
		frameworkReadFailed = YES;
		return NO;
	}];

	NSDirectoryEnumerator* systemLibraryPrivateFrameworksEnumerator = [[NSFileManager defaultManager] enumeratorAtURL:[NSURL fileURLWithPath:@"/System/Library/PrivateFrameworks" isDirectory:YES] includingPropertiesForKeys:nil options:0 errorHandler:^(NSURL *url, NSError *error)
	{
		(void)url; (void)error;
		frameworkReadFailed = YES;
		return NO;
	}];

	NSMutableArray* XPCUrls = [NSMutableArray new];

	for(NSURL* fileURL in systemLibraryFrameworksEnumerator)
	{
		if([fileURL.path hasSuffix:@".xpc"])
		{
			[XPCUrls addObject:fileURL];
		}
	}

	for(NSURL* fileURL in systemLibraryPrivateFrameworksEnumerator)
	{
		if([fileURL.path hasSuffix:@".xpc"])
		{
			[XPCUrls addObject:fileURL];
		}
	}

	if (!systemLibraryFrameworksEnumerator || !systemLibraryPrivateFrameworksEnumerator || frameworkReadFailed) return nil;
	for(NSURL* XPCUrl in XPCUrls)
	{
		NSString* XPCPath = XPCUrl.path;

		NSString* XPCName = [XPCUrl.lastPathComponent stringByReplacingOccurrencesOfString:@".xpc" withString:@""];

		NSString* XPCExecutablePath = [XPCPath stringByAppendingPathComponent:XPCName];

		if([[NSFileManager defaultManager] fileExistsAtPath:XPCExecutablePath])
		{
			VDTDaemonInfo* info = [[VDTDaemonInfo alloc] init];
			info.executablePath = XPCExecutablePath;

			if(![self daemonList:daemonListM containsDisplayName:info.displayName])
			{
				[daemonListM addObject:info];
			}
		}
	}

	NSMutableArray* additionalPotentialDaemons = [NSMutableArray new];

	// On A12 unc0ver, using contentsOfDirectoryAtURL on /usr/libexec locks the thread and leaves a kernel thread looping
	// This causes all sorts of issues and heats the device up
	// This has been fixed in unc0ver 4.0, but we still use the old solution because some people might not be updated to 4.0
	// The C API is not affected by this issue, so we just use it instead
	DIR *dir = opendir("/usr/libexec");
	if (!dir) return nil;
	int readError = 0;
	for (;;) {
		errno = 0;
		struct dirent *dp = readdir(dir);
		if (!dp) { readError = errno; break; }
		if (!strcmp(dp->d_name, ".") || !strcmp(dp->d_name, "..")) continue;
		NSString *filename = [NSString stringWithCString:dp->d_name encoding:NSUTF8StringEncoding];
		if (filename) {
			NSURL *URL = [NSURL fileURLWithPath:[@"/usr/libexec" stringByAppendingPathComponent:filename]];
			[additionalPotentialDaemons addObject:URL];
		}
	}
	if (closedir(dir) != 0 || readError != 0) return nil;

	NSArray *bin = VDTDaemonDirectory(@"/usr/bin", NO);
	NSArray *sbin = VDTDaemonDirectory(@"/usr/sbin", NO);
	if (!bin || !sbin) return nil;
	[additionalPotentialDaemons addObjectsFromArray:bin];
	[additionalPotentialDaemons addObjectsFromArray:sbin];
	

	for(NSURL* URL in additionalPotentialDaemons)
	{
		if([URL.lastPathComponent hasSuffix:@"d"])
		{
			VDTDaemonInfo* info = [[VDTDaemonInfo alloc] init];
			info.executablePath = [URL path];

			if(![self daemonList:daemonListM containsDisplayName:info.displayName])
			{
				[daemonListM addObject:info];
			}
		}
	}

	[daemonListM sortUsingComparator:^NSComparisonResult(VDTDaemonInfo* a, VDTDaemonInfo* b)  //Sort alphabetically
	{
		return [[a displayName] localizedCaseInsensitiveCompare:[b displayName]];
	}];

	return [daemonListM copy];
}

- (void)addObserver:(id<VDTDaemonListObserver>)observer
{
	NSAssert(NSThread.isMainThread, @"Main only");
	[_observers addObject:observer];
}

- (void)removeObserver:(id<VDTDaemonListObserver>)observer
{
	NSAssert(NSThread.isMainThread, @"Main only");
	[_observers removeObject:observer];
}

- (void)sendReloadToObservers
{
	NSAssert(NSThread.isMainThread, @"Main only");
	for(id<VDTDaemonListObserver> observer in _observers.allObjects)
		[observer daemonListDidUpdate:self];
}

@end
