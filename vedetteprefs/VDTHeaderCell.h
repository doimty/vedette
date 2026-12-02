#import <Preferences/PSTableCell.h>
#import <Preferences/PSSpecifier.h>
#import "VDTStyle.h"

@interface VDTHeaderCell : PSTableCell <VDTSelfStyledCell>
@end

PSSpecifier *VDTHeaderSpecifier(NSString *title, NSString *subtitle, NSString *symbol);
// Root page header: no card background, large centred icon, title, subtitle
// and an optional version line (property "headerVersion").
PSSpecifier *VDTStandaloneHeaderSpecifier(NSString *title, NSString *subtitle, NSString *symbol);
// Installed package version, resolved once per process off the main thread.
// The completion runs on main; nil when no version could be determined.
void VDTLoadPackageVersion(void (^completion)(NSString *version));
