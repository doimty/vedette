// Copyright (c) 2026 Vedette contributors. SPDX-License-Identifier: GPL-3.0-only
#pragma once
#import <Preferences/PSTableCell.h>
#import <Preferences/PSSpecifier.h>
#import "VDTCardViews.h"

// Check-details summary card. Reads the specifier's vdtCheckModel (one row of
// VDTCheckResultModels) and vdtCheckSymbol. Display only: no IO.
@interface VDTCheckSummaryCell : PSTableCell <VDTSelfStyledCell>
@end

PSSpecifier *VDTCheckSummarySpecifier(NSDictionary *model, NSString *symbol);
// Maps a model's compactTone string to a chip tone.
VDTTone VDTCheckToneForModel(NSDictionary *model);
NSString *VDTSummaryChipText(NSDictionary *model, Class owner);
