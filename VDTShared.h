//  Copyright (c) 2021 udevs
//
//  This file is subject to the terms and conditions defined in
//  file 'LICENSE', which is part of this source code package.

#import "Common.h"

typedef NS_ENUM(NSUInteger, VDTConfigType) {
    VDTConfigTypeApp = 0,
    VDTConfigTypeDaemon = 1,
    VDTConfigTypeExtension = 2
};

typedef NS_ENUM(NSUInteger, VDTViolationPolicy) {
    VDTViolationPolicyNone,
    VDTViolationPolicyMonitor,
    VDTViolationPolicyMonitorAndTerminate,
    VDTViolationPolicyThrottle
};

#ifdef __cplusplus
extern "C" {
#endif

// Saved preferences larger than this are never read for update or written.
// Same bound as the nice/resource stores (VDT_NICE_STORE_LIMIT).
#define VDT_PREFS_SIZE_LIMIT (2u * 1024u * 1024u)

// Lenient display readers: a missing or unreadable file reads as empty.
NSDictionary* getPrefs();
NSDictionary* getTempPrefs();
id valueForKey(NSString *key);
id valueForKeyWithPrefs(NSString *key, NSDictionary *prefs);
// Strict base for every read-modify-write: @{} only when the file does not
// exist; nil (refuse to write) for unreadable, non-regular, oversized or
// malformed settings, so a write can never replace rules it could not read.
NSDictionary *VDTReadPreferencesForUpdate(void);
// Checked atomic write of a complete preferences dictionary. Posts the
// change notification only after the write succeeded.
BOOL VDTWritePreferences(NSDictionary *prefs);
// All writers return NO without writing or notifying when the existing
// settings cannot be read safely or the write fails.
BOOL setValueForKey(NSString *key, id value);
BOOL setValueForKeyWithPrefs(NSString *key, id value, NSDictionary *prefs);
id valueForProcessConfigKey(NSString *identifier, NSString *key, id defaultValue, VDTConfigType type);
id valueForProcessConfigKeyWithPrefs(NSString *identifier, NSString *key, id defaultValue, VDTConfigType type, NSDictionary *prefs);
BOOL setValueForProcessConfigKey(NSString *identifier, NSString *key, id value, VDTConfigType type);
BOOL setValueForProcessConfigKeyWithPrefs(NSString *identifier, NSString *key, id value, VDTConfigType type, NSDictionary *prefs);
// CPU field presence is independent of nice fields (including invalid values).
BOOL VDTProcessConfigHasCPUFields(NSDictionary *entry);
// Extension presence means CPU fields, not merely an extensionConfigs record.
BOOL VDTHasProcessConfig(NSString *identifier, VDTConfigType type, NSDictionary *prefs);
// App/Daemon: removes records. Extension: clears only CPU fields on every
// matching record, preserving nice/unknown fields and all resource sections.
BOOL VDTRemoveProcessConfig(NSString *identifier, VDTConfigType type);
// Extension CPU Follow reports atomic save failure; no notification on failure.
BOOL VDTRemoveExtensionCPUConfigReportingResult(NSString *identifier);

// Independent per-resource rule storage. memoryRules / jetsamRules sections
// mirror appConfigs/daemonConfigs/extensionConfigs but never share a record
// with the CPU parameters; every record carries a schema marker.
id valueForProcessResourceRuleKey(NSString *identifier, NSString *key, id defaultValue, VDTConfigType type, NSString *sectionKey);
id valueForProcessResourceRuleKeyWithPrefs(NSString *identifier, NSString *key, id defaultValue, VDTConfigType type, NSString *sectionKey, NSDictionary *prefs);
BOOL setValueForProcessResourceRuleKey(NSString *identifier, NSString *key, id value, VDTConfigType type, NSString *sectionKey);
BOOL setValueForProcessResourceRuleKeyWithPrefs(NSString *identifier, NSString *key, id value, VDTConfigType type, NSString *sectionKey, NSDictionary *prefs);
BOOL VDTHasProcessResourceRule(NSString *identifier, VDTConfigType type, NSString *sectionKey, NSDictionary *prefs);
// Removes every matching record so inheritance can be restored deliberately.
BOOL VDTRemoveProcessResourceRule(NSString *identifier, VDTConfigType type, NSString *sectionKey);

#ifdef __cplusplus
}
#endif
