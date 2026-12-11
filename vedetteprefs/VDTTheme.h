// Copyright (c) 2026 Vedette contributors. SPDX-License-Identifier: GPL-3.0-only
// Vedette visual tokens. Brand colour follows the plugin icon (lighthouse
// blue, gradient #419AFC -> #0E65E3). System font only: no monospaced,
// monospaced-digit or rounded designs anywhere in the settings bundle.
#pragma once
#import <UIKit/UIKit.h>

typedef NS_ENUM(NSInteger, VDTTone) {
    VDTToneAccent,
    VDTToneOK,
    VDTToneWarning,
    VDTToneDanger,
    VDTToneNeutral,
    VDTToneMuted
};

typedef NS_ENUM(NSInteger, VDTTextRole) {
    VDTTextHeroTitle,
    VDTTextPageTitle,
    VDTTextSummaryTitle,
    VDTTextCardTitle,
    VDTTextNavTitle,
    VDTTextRowTitle,
    VDTTextRowValue,
    VDTTextInput,
    VDTTextSubtitle,
    VDTTextSectionCaption,
    VDTTextFooter,
    VDTTextChip,
    VDTTextChipLarge,
    VDTTextCaption,
    VDTTextLink,
    VDTTextStatus,
    VDTTextBoxTitle,
    VDTTextBoxValue
};

#ifdef __cplusplus
extern "C" {
#endif

UIColor *VDTHex(uint32_t hex, CGFloat alpha);
UIColor *VDTDyn(UIColor *light, UIColor *dark);

// Text and icon accent. Light #0D5FD6 (5.79:1 on white), dark #6FB2FF.
UIColor *VDTColorAccent(void);
// Switch onTint, solid fills, glows. Light #0E65E3, dark #2F86F2.
UIColor *VDTColorAccentStrong(void);
UIColor *VDTColorText(void);
// Secondary text. Never the system secondaryLabel (≈3.4:1 on white).
UIColor *VDTColorSecondary(void);
// Captions and disabled rows only; still ≥4.5:1 on page and card.
UIColor *VDTColorTertiary(void);
UIColor *VDTColorCard(void);
UIColor *VDTColorCardPressed(void);
UIColor *VDTColorSeparator(void);
UIColor *VDTColorIconGradientTop(void);
UIColor *VDTColorIconGradientBottom(void);
// Neutral wash: dark = white@dark, light = accent@light (doubled with
// Increase Contrast).
UIColor *VDTWash(CGFloat dark, CGFloat light);
// Status text colour, already darkened for ≥4.5:1 on its own chip wash.
UIColor *VDTToneColor(VDTTone tone);
// Chip background: 14% (accent 10%) light / 20% dark of the tone's base colour.
UIColor *VDTToneWash(VDTTone tone);

extern const CGFloat VDTRadiusHero;
extern const CGFloat VDTRadiusCard;
extern const CGFloat VDTRadiusInner;
extern const CGFloat VDTTileSide;
extern const CGFloat VDTRowMinHeight;

CGFloat VDTHairline(void);
UIFont *VDTFont(VDTTextRole role);
// Tinted rounded-square tile: tone wash at 16% with the tone's glyph colour.
// Light and dark variants are registered in one UIImageAsset.
UIImage *VDTTile(NSString *symbol, VDTTone tone, CGFloat side);
// systemImageNamed with an iOS 13/14 fallback chain, so a symbol missing on an
// older iOS never leaves an empty tile.
UIImage *VDTSystemSymbol(NSString *symbol, UIImageConfiguration *configuration);
// Fallback brand icon (icon gradient + white glyph) when the bundle image
// cannot be loaded.
UIImage *VDTBrandIcon(CGFloat side);
BOOL VDTReduceMotion(void);
void VDTHaptic(UINotificationFeedbackType type);

#ifdef __cplusplus
}
#endif
