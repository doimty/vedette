#import <Preferences/PSTableCell.h>
#import <Preferences/PSSpecifier.h>
#import "VDTStyle.h"
#import "VDTCardViews.h"

// Centred process-page header (libhooker configurator layout): 84 pt icon,
// name, identifier and a row of status chips. No card is drawn.
// Specifier properties:
//   headerTitle, headerSubtitle (NSString)
//   headerSymbol (SF Symbol for daemons; "vedette" for the brand icon)
//   headerIconBundleIdentifier (NSString): App whose icon is shown
//   headerChips (NSArray of @{@"text", @"tone": NSNumber VDTTone, @"dot": NSNumber})
@interface VDTHeaderCell : PSTableCell <VDTSelfStyledCell>
@end

PSSpecifier *VDTHeaderSpecifier(NSString *title, NSString *subtitle, NSString *symbol);
// Kept for source compatibility; identical to VDTHeaderSpecifier.
PSSpecifier *VDTStandaloneHeaderSpecifier(NSString *title, NSString *subtitle, NSString *symbol);
// Installed package version, resolved once per process off the main thread.
// The completion runs on main; nil when no version could be determined.
void VDTLoadPackageVersion(void (^completion)(NSString *version));
