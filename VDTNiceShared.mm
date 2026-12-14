// Copyright (c) 2026 Vedette contributors. SPDX-License-Identifier: GPL-3.0-only
#import "VDTNiceShared.h"
#import "VDTStateStore.h"
#include <errno.h>
#include <fcntl.h>
#include <math.h>
#include <notify.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/sysctl.h>
#include <unistd.h>

static BOOL niceBoolean(id value, BOOL missingDefault) {
    return value ? ([value isKindOfClass:NSNumber.class] &&
        CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID() && [value boolValue]) : missingDefault;
}
BOOL VDTNiceParseValue(id value, int *result) {
    if (!result) return NO;
    if ([value isKindOfClass:NSNumber.class]) {
        if (CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID()) return NO;
        double n = [value doubleValue];
        if (!isfinite(n) || n < VDTNiceMinimum || n > VDTNiceMaximum || floor(n) != n) return NO;
        *result = (int)n; return YES;
    }
    if (![value isKindOfClass:NSString.class] || [value length] == 0 || [value length] > 32) return NO;
    const char *text = [value UTF8String];
    if (!text) return NO;
    const char *p = text;
    if (*p == '-' || *p == '+') ++p;
    if (!*p) return NO;
    for (; *p; ++p) if (*p < '0' || *p > '9') return NO;
    // Embedded NUL must not turn an invalid string into a valid prefix.
    if (strlen(text) != [value lengthOfBytesUsingEncoding:NSUTF8StringEncoding]) return NO;
    errno = 0; char *end = NULL; long n = strtol(text, &end, 10);
    if (errno || !end || *end || n < VDTNiceMinimum || n > VDTNiceMaximum) return NO;
    *result = (int)n; return YES;
}
NSString *VDTNiceRuleKey(VDTConfigType type, NSString *identifier) {
    if ((type != VDTConfigTypeApp && type != VDTConfigTypeDaemon && type != VDTConfigTypeExtension) ||
        ![identifier isKindOfClass:NSString.class] || !identifier.length || identifier.length > 1024 ||
        [identifier rangeOfString:[NSString stringWithFormat:@"%C", (unichar)0]].location != NSNotFound) return nil;
    return [NSString stringWithFormat:@"%lu:%@", (unsigned long)type, identifier];
}
// In Vedette's settings folder under jbroot: on RootHide, runningboardd cannot
// create anything in the real /var/mobile/Library/Caches, so the store never
// opened and nice neither applied nor published. state/ is created root:wheel
// 0755 by the root writer (VDTNiceStoreOpen). Only recovery consults the
// legacy paths.
NSString *VDTNiceStateDirectory(void) {
#ifdef VDT_TEST_STATE_DIRECTORY
    return VDT_TEST_STATE_DIRECTORY(@"nice");
#else
    return VDT_STATE_ROOT_DIRECTORY(@"nice");
#endif
}
NSString *VDTNiceBootToken(void) {
    struct timeval boot = {}; size_t length = sizeof(boot);
    if (sysctlbyname("kern.boottime", &boot, &length, NULL, 0) || length != sizeof(boot) ||
        boot.tv_sec <= 0 || boot.tv_usec < 0 || boot.tv_usec >= 1000000) return nil;
    return [NSString stringWithFormat:@"%lld:%ld", (long long)boot.tv_sec, (long)boot.tv_usec];
}
static NSString *niceReceiptBootSession(void) {
    char value[37] = {}; size_t length = sizeof(value);
    int saved = errno;
    int error = sysctlbyname("kern.bootsessionuuid", value, &length, NULL, 0);
    errno = saved;
    if (error || length != sizeof(value) || value[sizeof(value) - 1] != '\0' || strlen(value) != 36) return nil;
    NSString *raw = [[NSString alloc] initWithBytes:value length:36 encoding:NSASCIIStringEncoding];
    NSUUID *session = raw ? [[NSUUID alloc] initWithUUIDString:raw] : nil;
    return session.UUIDString;
}
NSDictionary *VDTNiceReceiptWithBootSession(NSDictionary *receipt) {
    NSString *session = niceReceiptBootSession();
    if (!session) return receipt; // Unsupported systems keep exact legacy matching.
    NSMutableDictionary *result = [receipt mutableCopy];
    result[@"bootSession"] = session;
    return [result copy];
}
BOOL VDTNiceReceiptBootMatches(NSDictionary *receipt) {
    if (![receipt isKindOfClass:NSDictionary.class]) return NO;
    id session = receipt[@"bootSession"];
    if (session) {
        // Do not accept another boot, malformed data, or an inaccessible UUID
        // just because the legacy wall-clock timestamp happens to match.
        return [session isKindOfClass:NSString.class] && [session isEqual:niceReceiptBootSession()];
    }
    id legacy = receipt[@"boot"];
    return [legacy isKindOfClass:NSString.class] && [legacy isEqual:VDTNiceBootToken()];
}
static NSString *niceSection(VDTConfigType type) {
    switch (type) {
        case VDTConfigTypeApp: return @"appConfigs";
        case VDTConfigTypeDaemon: return @"daemonConfigs";
        case VDTConfigTypeExtension: return @"extensionConfigs";
    }
    return nil;
}
static NSString *niceIdentifierKey(VDTConfigType type) {
    switch (type) {
        case VDTConfigTypeApp: return @"bundleIdentifier";
        case VDTConfigTypeDaemon: return @"daemonName";
        case VDTConfigTypeExtension: return @"extensionIdentifier";
    }
    return nil;
}
static BOOL niceFieldsPresent(NSDictionary *entry) {
    return entry[VDT_NICE_ENABLED_KEY] || entry[VDT_NICE_VALUE_KEY] || entry[VDT_NICE_REVISION_KEY];
}
BOOL VDTNiceHasIndependentRule(NSString *identifier, VDTConfigType type, NSDictionary *prefs) {
    if (!VDTNiceRuleKey(type, identifier) || ![prefs isKindOfClass:NSDictionary.class]) return NO;
    id raw = prefs[niceSection(type)];
    if (![raw isKindOfClass:NSArray.class]) return NO;
    for (id entry in raw)
        if ([entry isKindOfClass:NSDictionary.class] && [entry[niceIdentifierKey(type)] isEqual:identifier] &&
            niceFieldsPresent(entry)) return YES;
    return NO;
}
NSDictionary<NSString *, NSDictionary *> *VDTNiceRulesFromPrefs(NSDictionary *prefs) {
    if (![prefs isKindOfClass:NSDictionary.class]) return @{};
    BOOL global = niceBoolean(prefs[@"enabled"], YES);
    NSMutableDictionary *rules = [NSMutableDictionary dictionary];
    for (NSUInteger type = VDTConfigTypeApp; type <= VDTConfigTypeExtension; ++type) {
        NSString *section = niceSection((VDTConfigType)type);
        NSString *identifierKey = niceIdentifierKey((VDTConfigType)type);
        id raw = prefs[section];
        if (![raw isKindOfClass:NSArray.class]) continue;
        for (id item in (NSArray *)raw) {
            if (![item isKindOfClass:NSDictionary.class]) continue;
            NSDictionary *entry = item; NSString *identifier = entry[identifierKey];
            // A CPU-only extension row is NOT an independent nice override.
            if (type == VDTConfigTypeExtension && !niceFieldsPresent(entry)) continue;
            NSString *key = VDTNiceRuleKey((VDTConfigType)type, identifier);
            if (!key || rules[key]) continue; // Includes disabled first entries.
            id flag = entry[VDT_NICE_ENABLED_KEY];
            BOOL requested = niceBoolean(flag, NO);
            BOOL valid = !flag || ([flag isKindOfClass:NSNumber.class] &&
                CFGetTypeID((__bridge CFTypeRef)flag) == CFBooleanGetTypeID());
            int value = 0;
            BOOL valueValid = VDTNiceParseValue(entry[VDT_NICE_VALUE_KEY], &value);
            if (entry[VDT_NICE_VALUE_KEY] || requested) valid = valid && valueValid;
            id revision = entry[VDT_NICE_REVISION_KEY];
            if (revision && (![revision isKindOfClass:NSString.class] || [revision length] > 80)) {
                valid = NO; revision = nil;
            }
            rules[key] = @{@"identifier": identifier, @"type": @(type), @"value": @(value),
                @"requestedEnabled": @(requested), @"enabled": @(global && requested && valid),
                @"valid": @(valid), @"revision": revision ?: @"", @"present": @(niceFieldsPresent(entry))};
        }
    }
    return [rules copy];
}

NSDictionary *VDTNiceEffectiveRuleFromRules(NSString *identifier, VDTConfigType type,
    NSString *host, NSDictionary<NSString *, NSDictionary *> *rules) {
    NSString *key = VDTNiceRuleKey(type, identifier);
    if (!key) return nil;
    if (!VDTNiceRuleKey(VDTConfigTypeApp, host)) host = nil;
    NSDictionary *source = rules[key];
    BOOL inherited = NO;
    if (type == VDTConfigTypeExtension && !source && host) {
        NSDictionary *hostRule = rules[VDTNiceRuleKey(VDTConfigTypeApp, host)];
        // A CPU-only host row is not a source nice rule.
        if ([hostRule[@"present"] boolValue]) { source = hostRule; inherited = YES; }
    }
    NSMutableDictionary *rule = source ? [source mutableCopy] : [@{
        @"value": @0, @"valid": @YES, @"enabled": @NO, @"requestedEnabled": @NO,
        @"revision": @"", @"present": @NO} mutableCopy];
    rule[@"identifier"] = identifier; rule[@"type"] = @(type);
    rule[@"inherited"] = @(inherited);
    rule[@"sourceType"] = @(inherited ? VDTConfigTypeApp : type);
    rule[@"sourceIdentifier"] = inherited ? host : identifier;
    rule[@"sourceRevision"] = rule[@"revision"];
    if (type == VDTConfigTypeExtension) rule[@"containingAppIdentifier"] = host ?: @"";
    return rule;
}
NSDictionary *VDTNiceEffectiveRule(NSString *identifier, VDTConfigType type, NSString *host, NSDictionary *prefs) {
    return VDTNiceEffectiveRuleFromRules(identifier, type, host, VDTNiceRulesFromPrefs(prefs));
}

static BOOL preferenceError(NSError **error, int code, NSString *text) {
    if (error) *error = [NSError errorWithDomain:@"com.doimty.vedette.nice-preferences" code:code
        userInfo:@{NSLocalizedDescriptionKey: text}];
    return NO;
}
static NSDictionary *readWritablePrefs(NSError **error) {
    int fd = open(PREFS_PATH.fileSystemRepresentation, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
    if (fd < 0) {
        if (errno == ENOENT) return @{};
        preferenceError(error, errno, @"Cannot read the existing preferences."); return nil;
    }
    struct stat st;
    if (fstat(fd, &st) || !S_ISREG(st.st_mode) || st.st_size < 0 || st.st_size > VDT_NICE_STORE_LIMIT) {
        close(fd); preferenceError(error, EINVAL, @"Existing preferences are not a bounded regular file."); return nil;
    }
    NSMutableData *data = [NSMutableData dataWithLength:(NSUInteger)st.st_size];
    size_t used = 0; int failure = 0;
    while (used < data.length) {
        ssize_t n = read(fd, (char *)data.mutableBytes + used, data.length - used);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) { failure = n < 0 ? errno : EIO; break; }
        used += (size_t)n;
    }
    close(fd);
    if (failure) { preferenceError(error, failure, @"Cannot read all existing preferences."); return nil; }
    id result = [NSPropertyListSerialization propertyListWithData:data options:NSPropertyListImmutable format:NULL error:error];
    if (![result isKindOfClass:NSDictionary.class]) {
        preferenceError(error, EINVAL, @"Existing preferences are invalid; they were not replaced."); return nil;
    }
    return result;
}
BOOL VDTNiceSavePreference(NSString *identifier, VDTConfigType type, NSString *key, id value, NSError **error) {
    if (!VDTNiceRuleKey(type, identifier) || ![key isKindOfClass:NSString.class])
        return preferenceError(error, EINVAL, @"Invalid target or preference key.");
    BOOL isSwitch = [key isEqualToString:VDT_NICE_ENABLED_KEY];
    int numeric = 0;
    if (isSwitch) {
        if (![value isKindOfClass:NSNumber.class] || CFGetTypeID((__bridge CFTypeRef)value) != CFBooleanGetTypeID())
            return preferenceError(error, EINVAL, @"Invalid nice switch.");
    } else if (![key isEqualToString:VDT_NICE_VALUE_KEY] || !VDTNiceParseValue(value, &numeric)) {
        return preferenceError(error, EINVAL, @"Nice must be an integer from -20 to 20.");
    }
    NSDictionary *old = readWritablePrefs(error);
    if (!old) return NO;
    NSMutableDictionary *prefs = [old mutableCopy];
    NSString *sectionKey = niceSection(type);
    NSString *idKey = niceIdentifierKey(type);
    id rawSection = prefs[sectionKey];
    if (rawSection && ![rawSection isKindOfClass:NSArray.class])
        return preferenceError(error, EINVAL, @"Invalid existing rule list; it was not replaced.");
    NSMutableArray *section = rawSection ? [rawSection mutableCopy] : [NSMutableArray array];
    NSUInteger index = NSNotFound, firstMatch = NSNotFound;
    for (NSUInteger i = 0; i < section.count; ++i) {
        id entry = section[i];
        if ([entry isKindOfClass:NSDictionary.class] && [entry[idKey] isKindOfClass:NSString.class] &&
            [entry[idKey] isEqualToString:identifier]) {
            if (firstMatch == NSNotFound) firstMatch = i;
            if (type == VDTConfigTypeExtension && !niceFieldsPresent(entry)) continue;
            index = i; break;
        }
    }
    if (index == NSNotFound) index = firstMatch;
    NSMutableDictionary *entry = index == NSNotFound ? [@{idKey: identifier} mutableCopy] : [section[index] mutableCopy];
    entry[key] = isSwitch ? value : @(numeric);
    if (isSwitch && [value boolValue] && !entry[VDT_NICE_VALUE_KEY]) entry[VDT_NICE_VALUE_KEY] = @0;
    entry[VDT_NICE_REVISION_KEY] = NSUUID.UUID.UUIDString;
    if (index == NSNotFound) [section addObject:entry]; else section[index] = entry;
    prefs[sectionKey] = section;
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:prefs format:NSPropertyListBinaryFormat_v1_0 options:0 error:error];
    if (!data || data.length > VDT_NICE_STORE_LIMIT) return preferenceError(error, EFBIG, @"Preferences exceed the safe size limit.");
    if (![data writeToFile:PREFS_PATH options:NSDataWritingAtomic error:error]) return NO;
    notify_post([PREFS_CHANGED_NN UTF8String]);
    return YES;
}
BOOL VDTNiceRemoveIndependentRule(NSString *identifier, VDTConfigType type, NSError **error) {
    if (!VDTNiceRuleKey(type, identifier)) return preferenceError(error, EINVAL, @"Invalid target.");
    NSDictionary *old = readWritablePrefs(error);
    if (!old) return NO;
    NSString *sectionKey = niceSection(type), *idKey = niceIdentifierKey(type);
    id raw = old[sectionKey];
    if (raw && ![raw isKindOfClass:NSArray.class])
        return preferenceError(error, EINVAL, @"Invalid existing rule list; it was not replaced.");
    NSMutableArray *remaining = [NSMutableArray array]; BOOL changed = NO;
    for (id item in raw) {
        if ([item isKindOfClass:NSDictionary.class] && [item[idKey] isEqual:identifier]) {
            NSMutableDictionary *entry = [item mutableCopy];
            changed = changed || niceFieldsPresent(entry);
            for (NSString *field in @[VDT_NICE_ENABLED_KEY, VDT_NICE_VALUE_KEY, VDT_NICE_REVISION_KEY])
                [entry removeObjectForKey:field];
            if (entry.count > 1) [remaining addObject:entry];
        } else [remaining addObject:item];
    }
    if (!changed) return YES;
    NSMutableDictionary *prefs = [old mutableCopy]; prefs[sectionKey] = remaining;
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:prefs format:NSPropertyListBinaryFormat_v1_0 options:0 error:error];
    if (!data || data.length > VDT_NICE_STORE_LIMIT) return preferenceError(error, EFBIG, @"Preferences exceed the safe size limit.");
    if (![data writeToFile:PREFS_PATH options:NSDataWritingAtomic error:error]) return NO;
    notify_post([PREFS_CHANGED_NN UTF8String]);
    return YES;
}
// Receipt field written by the runtime: rule key -> revision it had loaded.
// Absent or malformed (older runtimes) means unknown, never a mismatch.
static NSDictionary *niceLoadedRules(id raw) {
    if (![raw isKindOfClass:NSDictionary.class] || [raw count] > 4096) return nil;
    for (id key in raw)
        if (![key isKindOfClass:NSString.class] || [key length] > 1100 ||
            ![raw[key] isKindOfClass:NSString.class] || [raw[key] length] > 80) return nil;
    return raw;
}
NSDictionary *VDTNiceMatchingStatus(NSString *identifier, VDTConfigType type, NSDictionary *prefs) {
    return VDTNiceMatchingStatusWithHost(identifier, type, nil, prefs);
}
static BOOL niceReceiptInteger(id value) {
    return [value isKindOfClass:NSNumber.class] && CFGetTypeID((__bridge CFTypeRef)value) == CFNumberGetTypeID() &&
        !CFNumberIsFloatType((__bridge CFNumberRef)value);
}
static NSDictionary *niceReadReceipt(void) {
    VDTNiceStore store;
    if (VDTOpenStateStore(VDTNiceStateDirectory(), NO, &store)) return nil;
    void *bytes = NULL; size_t length = 0;
    int error = VDTNiceStoreRead(&store, VDT_NICE_STATUS, &bytes, &length);
    VDTNiceStoreClose(&store);
    if (error) return nil;
    NSData *data = [NSData dataWithBytesNoCopy:bytes length:length freeWhenDone:YES];
    id raw = [NSPropertyListSerialization propertyListWithData:data options:NSPropertyListImmutable format:NULL error:nil];
    if (![raw isKindOfClass:NSDictionary.class]) return nil;
    NSDictionary *receipt = raw;
    if (!niceReceiptInteger(receipt[@"version"]) || ![receipt[@"version"] isEqual:@1] ||
        !VDTNiceReceiptBootMatches(receipt)) return nil;
    return receipt;
}
static NSTimeInterval niceReceiptTime(id stamp) {
    if (![stamp isKindOfClass:NSNumber.class] || CFGetTypeID((__bridge CFTypeRef)stamp) == CFBooleanGetTypeID()) return 0;
    double seconds = [stamp doubleValue];
    return isfinite(seconds) && seconds > 0 && seconds < 253402300800.0 ? seconds : 0;
}
static NSTimeInterval niceReceiptStamp(NSDictionary *receipt) {
    // Republishing an older load must not acknowledge a same-revision retry.
    id stamp = receipt[@"statusError"] ? receipt[@"updatedAt"] : (receipt[@"rulesLoadedAt"] ?: receipt[@"updatedAt"]);
    return niceReceiptTime(stamp);
}
NSTimeInterval VDTNiceLastReceiptStamp(void) {
    return niceReceiptStamp(niceReadReceipt());
}
NSDictionary *VDTNiceMatchingStatusWithHost(NSString *identifier, VDTConfigType type, NSString *host, NSDictionary *prefs) {
    NSString *key = VDTNiceRuleKey(type, identifier);
    if (!key) return nil;
    NSDictionary *receipt = niceReadReceipt();
    if (!receipt) return nil;
    id statusError = receipt[@"statusError"];
    if (statusError) {
        const char *encoding = [statusError isKindOfClass:NSNumber.class] ? [statusError objCType] : NULL;
        id stamp = receipt[@"updatedAt"];
        if (!encoding || strlen(encoding) != 1 || !strchr("cCsSiIlLqQ", encoding[0]) ||
            CFGetTypeID((__bridge CFTypeRef)statusError) == CFBooleanGetTypeID() ||
            [statusError longLongValue] != EFBIG || ![stamp isKindOfClass:NSNumber.class] ||
            CFGetTypeID((__bridge CFTypeRef)stamp) == CFBooleanGetTypeID() ||
            !isfinite([stamp doubleValue]) || [stamp doubleValue] <= 0 ||
            [stamp doubleValue] >= 253402300800.0) return nil;
        // Global display-cache failure, not a rule result. Do not attach the
        // current settings, reuse an old success row, or invent a check time.
        return @{@"state": @"receipt-unavailable", @"error": statusError, @"receiptUpdatedAt": stamp, @"receiptStamp": stamp};
    }
    if (![receipt[@"rules"] isKindOfClass:NSDictionary.class]) return nil;
    id row = receipt[@"rules"][key];
    if (row && (![row isKindOfClass:NSDictionary.class] || ![row[@"state"] isKindOfClass:NSString.class])) return nil;
    if (type == VDTConfigTypeExtension && !host) host = row[@"containingAppIdentifier"];
    NSDictionary *rule = VDTNiceEffectiveRule(identifier, type, host, prefs);
    NSNumber *receiptStamp = @(niceReceiptStamp(receipt));
    NSDictionary *loaded = niceLoadedRules(receipt[@"loadedRules"]);
    if (loaded) {
        NSString *sourceKey = VDTNiceRuleKey((VDTConfigType)[rule[@"sourceType"] unsignedIntegerValue],
            rule[@"sourceIdentifier"]);
        NSString *want = [rule[@"present"] boolValue] ? (rule[@"sourceRevision"] ?: @"") : nil;
        NSString *have = sourceKey ? loaded[sourceKey] : nil;
        // An inheriting extension must not still have its removed own rule loaded.
        BOOL staleOwn = [rule[@"inherited"] boolValue] && loaded[key] != nil;
        id stamp = [receipt[@"updatedAt"] isKindOfClass:NSNumber.class] ? receipt[@"updatedAt"] : @0;
        if (staleOwn || (want ? ![have isEqual:want] : have != nil))
            return @{@"state": @"settings-not-loaded", @"receiptUpdatedAt": stamp, @"receiptStamp": receiptStamp,
                @"loadedRevision": have ?: @"", @"savedRevision": want ?: @""};
        if (!row && [rule[@"enabled"] boolValue] && receiptStamp.doubleValue > 0 &&
            niceReceiptTime(receipt[@"updatedAt"]) > 0 && [receipt[@"paused"] isEqual:@NO] &&
            CFGetTypeID((__bridge CFTypeRef)receipt[@"paused"]) == CFBooleanGetTypeID() &&
            niceReceiptInteger(receipt[@"storeError"]) && [receipt[@"storeError"] isEqual:@0])
            // Loaded and enabled, but no instance was identified in this publish.
            return @{@"state": @"target-not-running", @"targetCount": @0, @"receiptUpdatedAt": stamp, @"receiptStamp": receiptStamp};
    }
    if (!row) return nil;
    for (NSString *field in @[@"identifier", @"type", @"value", @"valid", @"revision", @"enabled", @"requestedEnabled"])
        if (![row[field] isEqual:rule[field]]) return nil;
    if (type == VDTConfigTypeExtension) {
        BOOL inherited = [rule[@"inherited"] boolValue];
        for (NSString *field in @[@"present", @"inherited", @"sourceType", @"sourceIdentifier", @"sourceRevision", @"containingAppIdentifier"]) {
            // An extension's OWN rule does not depend on its host. The runtime
            // publishes rules that have no running target with an empty host,
            // so comparing the host here would hide their invalid/protected/
            // paused/store-error rows from the settings page.
            if (!inherited && [field isEqual:@"containingAppIdentifier"]) continue;
            if (![row[field] isEqual:rule[field]]) return nil;
        }
    }
    NSMutableDictionary *status = [row mutableCopy];
    status[@"receiptStamp"] = receiptStamp;
    return [status copy];
}
