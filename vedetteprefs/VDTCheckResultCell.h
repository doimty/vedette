// Copyright (c) 2026 Vedette contributors. SPDX-License-Identifier: GPL-3.0-only
#pragma once
#import <Preferences/PSTableCell.h>
#import <Preferences/PSSpecifier.h>
#import <Preferences/PSListController.h>

// Native detail link; the adapter supplies current vdtCheckContext/vdtCheckIndex
// and the row's vdtCheckSymbol.
PSSpecifier *VDTCheckResultSpecifier(NSDictionary *model);
// Field/status text colour for a model tone ("ok", "warning", "plain", other).
UIColor *VDTCheckStateColor(NSString *tone);
@interface VDTCheckResultCell : PSTableCell
@end
