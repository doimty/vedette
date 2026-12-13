// Copyright (c) 2026 Vedette contributors. SPDX-License-Identifier: GPL-3.0-only
// Imported once by each extracted Foundation-only rule page.
#import "PreferencesHost.h"
#import "vedetteprefs/VDTLocalization.h"

#define PSStaticTextCell ((__typeof__(PSSwitchCell))100)
typedef NS_ENUM(NSInteger, VDTTone) { VDTToneNeutral, VDTToneAccent, VDTToneMuted };
enum { VDTTileSide = 28 };
static inline id VDTTile(NSString *symbol, VDTTone tone, NSInteger side) {
    (void)tone; (void)side;
    return symbol;
}

@interface VDTSliderCell : NSObject
@end
@implementation VDTSliderCell
@end

@interface VDTProcessConfiguration () {
    PSSpecifier *_headerSpecifier;
    PSSpecifier *_policySpecifier;
    PSSpecifier *_percentageSpecifier;
}
@end

@interface VDTProcessConfiguration (FixturePresentation)
- (BOOL)vdtCPULocked;
- (PSSpecifier *)vdtBuildHeaderSpecifier;
- (void)vdtRefreshHeader;
- (void)vdtUpdateIntervalAvailabilityForPolicy:(id)policy;
- (void)vdtSyncDisclosureForToggle:(PSSpecifier *)toggle;
- (void)vdtConfigureJetsamBandSlider:(PSSpecifier *)specifier;
@end
@implementation VDTProcessConfiguration (FixturePresentation)
- (BOOL)vdtCPULocked { return NO; }
- (PSSpecifier *)vdtBuildHeaderSpecifier {
    NSString *identifier = [self validIdentifier] ?: @"";
    return VDTHeaderSpecifier(identifier, identifier, @"cpu");
}
- (void)vdtRefreshHeader {}
- (void)vdtUpdateIntervalAvailabilityForPolicy:(id)policy { (void)policy; }
- (void)vdtSyncDisclosureForToggle:(PSSpecifier *)toggle { (void)toggle; }
- (void)vdtConfigureJetsamBandSlider:(PSSpecifier *)specifier {
    [specifier setProperty:VDTSliderCell.class forKey:@"cellClass"];
    [specifier setProperty:@YES forKey:@"vdtSlider"];
}
@end
