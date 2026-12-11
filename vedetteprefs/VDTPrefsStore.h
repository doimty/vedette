//  Checked preference writes for the Settings bundle only.
//  VDTShared is part of the frozen CPU runtime, so the strict read and
//  failure reporting live here instead of changing its signatures.

#import <Foundation/Foundation.h>
#import "../VDTShared.h"

// Saved preferences larger than this are never read for update or written.
// Same bound as the nice/resource stores.
#define VDT_PREFS_SIZE_LIMIT (2u * 1024u * 1024u)

#ifdef __cplusplus
extern "C" {
#endif

// Strict base for read-modify-write: @{} only when the file does not exist;
// nil for unreadable, non-regular, oversized or malformed settings.
NSDictionary *VDTReadPreferencesForUpdate(void);
// Checked atomic write of a complete dictionary; notifies only on success.
BOOL VDTWritePreferences(NSDictionary *prefs);
// Refuse to write when the current file cannot be read safely, then confirm
// the value really landed. NO means nothing usable was saved.
BOOL VDTSetValueForKeyChecked(NSString *key, id value);
BOOL VDTSetProcessConfigValueChecked(NSString *identifier, NSString *key, id value, VDTConfigType type);

#ifdef __cplusplus
}
#endif
