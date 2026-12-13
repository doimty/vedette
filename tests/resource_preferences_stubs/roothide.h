#ifndef VDT_RESOURCE_PREFS_TEST_ROOTHIDE_H
#define VDT_RESOURCE_PREFS_TEST_ROOTHIDE_H
#import <Foundation/Foundation.h>
#include <stdlib.h>
// Only test compiler include paths see this file. Never maps to a device plist.
static inline NSString *VDTResourceFixtureRoot(void) {
    const char *root = getenv("VDT_RESOURCE_PREFS_FIXTURE_ROOT");
    if (!root || !root[0]) abort();
    return [NSString stringWithUTF8String:root];
}
static inline NSString *VDTResourceFixturePath(NSString *path) {
    NSString *name = [path hasPrefix:@"/var/tmp/"] ? @"temp-prefs.plist" : @"prefs.plist";
    return [VDTResourceFixtureRoot() stringByAppendingPathComponent:name];
}
#define jbroot(path) VDTResourceFixturePath(path)
#define VDT_TEST_STATE_DIRECTORY(name) [VDTResourceFixtureRoot() stringByAppendingPathComponent:(name)]
#endif
