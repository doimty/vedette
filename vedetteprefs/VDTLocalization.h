#import <Foundation/Foundation.h>

// Strings introduced or reworded by the 2026 visual refresh live in their
// own table (VedetteUI.strings) and win over Localizable.strings; every
// other key keeps its existing translation.
static inline NSString *VDTLoc(Class cls, NSString *key) {
    if (key.length == 0) return @"";
    NSBundle *bundle = [NSBundle bundleForClass:cls] ?: [NSBundle mainBundle];
    static NSString *const missing = @"\x1F" "vdt-missing";
    NSString *refreshed = [bundle localizedStringForKey:key value:missing table:@"VedetteUI"];
    if (refreshed.length && ![refreshed isEqualToString:missing]) return refreshed;
    return [bundle localizedStringForKey:key value:key table:nil];
}
