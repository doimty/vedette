// Copyright (c) 2026 Vedette contributors. SPDX-License-Identifier: GPL-3.0-only
#pragma once
#import <Preferences/PSTableCell.h>
#import <Preferences/PSSpecifier.h>
#import "VDTCardViews.h"

typedef NS_ENUM(NSInteger, VDTHeroStatus) {
    VDTHeroStatusEmpty,   // no enabled rule
    VDTHeroStatusActive,  // global switch on and at least one enabled rule
    VDTHeroStatusPaused   // global switch off
};

// Root page hero. Properties on the specifier:
//   heroVersion (NSString), heroStatus (NSNumber VDTHeroStatus),
//   heroRuleCount (NSNumber).
@interface VDTHeroCell : PSTableCell <VDTSelfStyledCell>
@end

PSSpecifier *VDTHeroSpecifier(void);
