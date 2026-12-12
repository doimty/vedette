// Copyright (c) 2026 Vedette contributors. SPDX-License-Identifier: GPL-3.0-only
#pragma once
#import <Preferences/PSTableCell.h>
#import <Preferences/PSSpecifier.h>

// Slider row (from the One UI branch): heading + live value, a track with a
// centre origin and ticks, end labels. Reads min/max, vdtTickStep,
// vdtCenterOrigin, vdtSliderLeft/Right from the specifier; saves on release.
// Stop mode: "vdtSliderStops" (ascending NSNumbers) limits the thumb to those
// values only; "vdtSliderStopTitles" names each stop next to its number,
// "vdtSliderUnsetTitle" labels a missing value and "vdtSliderOffStopFormat"
// (one %ld) labels a saved value that is not a stop. Nothing is written
// until the user releases the thumb.
@interface VDTSliderCell : PSTableCell
@end

extern const CGFloat VDTSliderRowHeight;
