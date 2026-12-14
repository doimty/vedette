#import "VDTPrefsStore.h"
#import "../Common.h"

NSDictionary *VDTReadPreferencesForUpdate(void) {
    NSError *error = nil;
    NSDictionary *attributes = [[NSFileManager defaultManager] attributesOfItemAtPath:PREFS_PATH error:&error];
    if (!attributes) {
        BOOL missing = [error.domain isEqualToString:NSCocoaErrorDomain] &&
            (error.code == NSFileReadNoSuchFileError || error.code == NSFileNoSuchFileError);
        return missing ? @{} : nil;
    }
    if (![attributes[NSFileType] isEqual:NSFileTypeRegular] ||
        [attributes[NSFileSize] unsignedLongLongValue] > VDT_PREFS_SIZE_LIMIT) return nil;
    NSData *data = [NSData dataWithContentsOfFile:PREFS_PATH options:0 error:nil];
    if (!data || data.length > VDT_PREFS_SIZE_LIMIT) return nil;
    id raw = [NSPropertyListSerialization propertyListWithData:data options:NSPropertyListImmutable
        format:NULL error:nil];
    return [raw isKindOfClass:[NSDictionary class]] ? [raw copy] : nil;
}

BOOL VDTWritePreferences(NSDictionary *prefs) {
    if (![prefs isKindOfClass:[NSDictionary class]]) return NO;
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:prefs
        format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil];
    if (!data || data.length > VDT_PREFS_SIZE_LIMIT) return NO;
    if (!VDTEnsureDataDirectory(VDT_DATA_DIRECTORY)) return NO;
    if (![data writeToFile:PREFS_PATH options:NSDataWritingAtomic error:nil]) return NO;
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                         (CFStringRef)PREFS_CHANGED_NN, NULL, NULL, YES);
    return YES;
}

static BOOL VDTSameValue(id a, id b) {
    return (!a && !b) || [a isEqual:b];
}

BOOL VDTSetValueForKeyChecked(NSString *key, id value) {
    if (![key isKindOfClass:[NSString class]] || key.length == 0) return NO;
    NSDictionary *base = VDTReadPreferencesForUpdate();
    if (!base) return NO;
    NSMutableDictionary *next = [base mutableCopy];
    if (value) next[key] = value; else [next removeObjectForKey:key];
    return VDTWritePreferences(next);
}

BOOL VDTSetProcessConfigValueChecked(NSString *identifier, NSString *key, id value, VDTConfigType type) {
    if (![identifier isKindOfClass:[NSString class]] || identifier.length == 0 ||
        ![key isKindOfClass:[NSString class]] || key.length == 0) return NO;
    // The shared writer replaces the whole file with what it could read, so
    // never let it run on a file we could not read strictly.
    if (!VDTReadPreferencesForUpdate()) return NO;
    setValueForProcessConfigKey(identifier, key, value, type);
    return VDTSameValue(valueForProcessConfigKey(identifier, key, nil, type), value);
}
