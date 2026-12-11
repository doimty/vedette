// Copyright (c) 2026 Vedette contributors. SPDX-License-Identifier: GPL-3.0-only
#import "VDTTheme.h"

const CGFloat VDTRadiusHero = 24;
const CGFloat VDTRadiusCard = 22;
const CGFloat VDTRadiusInner = 12;
const CGFloat VDTTileSide = 30;
const CGFloat VDTRowMinHeight = 52;

UIColor *VDTHex(uint32_t hex, CGFloat alpha) {
    return [UIColor colorWithRed:((hex >> 16) & 0xFF) / 255.0 green:((hex >> 8) & 0xFF) / 255.0
        blue:(hex & 0xFF) / 255.0 alpha:alpha];
}

UIColor *VDTDyn(UIColor *light, UIColor *dark) {
    return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
        return traits.userInterfaceStyle == UIUserInterfaceStyleDark ? dark : light;
    }];
}

#define VDT_TOKEN(name, expr) \
    UIColor *name(void) { static UIColor *color; static dispatch_once_t once; \
        dispatch_once(&once, ^{ color = (expr); }); return color; }

VDT_TOKEN(VDTColorAccent, VDTDyn(VDTHex(0x0D5FD6, 1), VDTHex(0x6FB2FF, 1)))
VDT_TOKEN(VDTColorAccentStrong, VDTDyn(VDTHex(0x0E65E3, 1), VDTHex(0x2F86F2, 1)))
VDT_TOKEN(VDTColorText, VDTDyn(VDTHex(0x141A22, 1), VDTHex(0xEEF3F5, 1)))
VDT_TOKEN(VDTColorCardPressed, VDTDyn(VDTHex(0xE8F0FC, 1), VDTHex(0x1C3566, 0.55)))
VDT_TOKEN(VDTColorSeparator, VDTDyn(VDTHex(0xE2E7EF, 1), [UIColor colorWithWhite:1 alpha:0.06]))
VDT_TOKEN(VDTColorIconGradientTop, VDTHex(0x419AFC, 1))
VDT_TOKEN(VDTColorIconGradientBottom, VDTHex(0x0E65E3, 1))

static BOOL VDTHighContrast(UITraitCollection *traits) {
    return traits.accessibilityContrast == UIAccessibilityContrastHigh;
}

UIColor *VDTColorSecondary(void) {
    static UIColor *color; static dispatch_once_t once;
    dispatch_once(&once, ^{
        color = [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
            BOOL dark = traits.userInterfaceStyle == UIUserInterfaceStyleDark;
            if (VDTHighContrast(traits)) return dark ? VDTHex(0xEEF3F5, 1) : VDTHex(0x141A22, 1);
            return dark ? VDTHex(0x9AA7AE, 1) : VDTHex(0x56616B, 1);
        }];
    });
    return color;
}

UIColor *VDTColorTertiary(void) {
    static UIColor *color; static dispatch_once_t once;
    dispatch_once(&once, ^{
        color = [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
            BOOL dark = traits.userInterfaceStyle == UIUserInterfaceStyleDark;
            if (VDTHighContrast(traits)) return dark ? VDTHex(0xC9D2D8, 1) : VDTHex(0x3B444D, 1);
            // #5E6872: 5.5:1 on white, ≥4.8:1 on the lightest page tint.
            // #808B94: 5.1:1 on the dark card.
            return dark ? VDTHex(0x808B94, 1) : VDTHex(0x5E6872, 1);
        }];
    });
    return color;
}

UIColor *VDTColorCard(void) {
    static UIColor *color; static dispatch_once_t once;
    dispatch_once(&once, ^{
        color = [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
            if (traits.userInterfaceStyle != UIUserInterfaceStyleDark) return UIColor.whiteColor;
            // Reduce Transparency: the same colour composited, but opaque.
            return UIAccessibilityIsReduceTransparencyEnabled() ? VDTHex(0x0E182C, 1) : VDTHex(0x14284E, 0.42);
        }];
    });
    return color;
}

UIColor *VDTWash(CGFloat dark, CGFloat light) {
    return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
        CGFloat factor = VDTHighContrast(traits) ? 2 : 1;
        if (traits.userInterfaceStyle == UIUserInterfaceStyleDark)
            return [UIColor colorWithWhite:1 alpha:MIN(1, dark * factor)];
        return [[VDTColorAccent() resolvedColorWithTraitCollection:traits]
            colorWithAlphaComponent:MIN(1, light * factor)];
    }];
}

static UIColor *VDTToneBase(VDTTone tone) {
    switch (tone) {
        case VDTToneOK: return UIColor.systemGreenColor;
        case VDTToneWarning: return UIColor.systemOrangeColor;
        case VDTToneDanger: return UIColor.systemRedColor;
        case VDTToneNeutral:
        case VDTToneMuted: return UIColor.systemGrayColor;
        case VDTToneAccent: break;
    }
    return VDTColorAccentStrong();
}

UIColor *VDTToneColor(VDTTone tone) {
    static UIColor *ok, *warning, *danger;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        ok = VDTDyn(VDTHex(0x16724A, 1), VDTHex(0x30D158, 1));
        warning = VDTDyn(VDTHex(0x8F5600, 1), VDTHex(0xF2C066, 1));
        danger = VDTDyn(VDTHex(0xB3261E, 1), VDTHex(0xFF7D6E, 1));
    });
    switch (tone) {
        case VDTToneOK: return ok;
        case VDTToneWarning: return warning;
        case VDTToneDanger: return danger;
        case VDTToneNeutral:
        case VDTToneMuted: return VDTColorSecondary();
        case VDTToneAccent: break;
    }
    return VDTColorAccent();
}

UIColor *VDTToneWash(VDTTone tone) {
    UIColor *base = VDTToneBase(tone);
    // The accent wash is lighter (10 %) so accent chip text keeps ≥4.5:1 even
    // on the tinted hero card; status tones use 14 % / 20 %.
    CGFloat light = tone == VDTToneAccent ? 0.10 : 0.14;
    return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
        BOOL dark = traits.userInterfaceStyle == UIUserInterfaceStyleDark;
        return [[base resolvedColorWithTraitCollection:traits] colorWithAlphaComponent:dark ? 0.20 : light];
    }];
}

CGFloat VDTHairline(void) {
    return 1.0 / MAX(UIScreen.mainScreen.scale, 1.0);
}

UIFont *VDTFont(VDTTextRole role) {
    CGFloat size = 16, maximum = 24;
    UIFontWeight weight = UIFontWeightMedium;
    UIFontTextStyle style = UIFontTextStyleBody;
    switch (role) {
        case VDTTextHeroTitle:
        case VDTTextPageTitle:
            size = 22; weight = UIFontWeightBold; style = UIFontTextStyleTitle2; maximum = 30; break;
        case VDTTextSummaryTitle:
            size = 20; weight = UIFontWeightBold; style = UIFontTextStyleTitle3; maximum = 28; break;
        case VDTTextCardTitle:
            size = 17; weight = UIFontWeightSemibold; style = UIFontTextStyleHeadline; maximum = 24; break;
        case VDTTextNavTitle:
            size = 17; weight = UIFontWeightSemibold; style = UIFontTextStyleHeadline; maximum = 22; break;
        case VDTTextRowTitle:
            break;
        case VDTTextRowValue:
            size = 15; weight = UIFontWeightRegular; style = UIFontTextStyleSubheadline; maximum = 22; break;
        case VDTTextInput:
            weight = UIFontWeightRegular; break;
        case VDTTextSubtitle:
        case VDTTextFooter:
            size = 13; weight = UIFontWeightRegular; style = UIFontTextStyleFootnote; maximum = 19; break;
        case VDTTextSectionCaption:
            size = 13; weight = UIFontWeightSemibold; style = UIFontTextStyleFootnote; maximum = 18; break;
        case VDTTextStatus:
            size = 13; weight = UIFontWeightMedium; style = UIFontTextStyleFootnote; maximum = 19; break;
        case VDTTextLink:
            size = 13; weight = UIFontWeightMedium; style = UIFontTextStyleFootnote; maximum = 18; break;
        case VDTTextChip:
            size = 12; weight = UIFontWeightSemibold; style = UIFontTextStyleCaption1; maximum = 17; break;
        case VDTTextChipLarge:
            size = 13; weight = UIFontWeightSemibold; style = UIFontTextStyleFootnote; maximum = 18; break;
        case VDTTextCaption:
            size = 12; weight = UIFontWeightRegular; style = UIFontTextStyleCaption1; maximum = 17; break;
        case VDTTextBoxTitle:
            size = 12; weight = UIFontWeightMedium; style = UIFontTextStyleCaption1; maximum = 17; break;
        case VDTTextBoxValue:
            size = 16; weight = UIFontWeightSemibold; style = UIFontTextStyleBody; maximum = 24; break;
    }
    // Plain system font only: never monospaced, monospacedDigit or rounded.
    UIFont *font = [UIFont systemFontOfSize:size weight:weight];
    // When the system language is not Simplified Chinese, Han characters in
    // our zh-Hans strings fall back to Japanese glyph forms (值 drawn as 値).
    // Put PingFang SC first in the cascade while the zh-Hans strings are used.
    static BOOL useSimplifiedHan;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        Class owner = NSClassFromString(@"VDTRootListController");
        NSBundle *bundle = owner ? [NSBundle bundleForClass:owner] : NSBundle.mainBundle;
        useSimplifiedHan = [bundle.preferredLocalizations.firstObject hasPrefix:@"zh-Hans"];
    });
    if (useSimplifiedHan) {
        UIFontDescriptor *pingFang = [UIFontDescriptor fontDescriptorWithName:@"PingFangSC-Regular" size:size];
        UIFontDescriptor *descriptor = [font.fontDescriptor fontDescriptorByAddingAttributes:@{
            UIFontDescriptorCascadeListAttribute : @[pingFang],
        }];
        font = [UIFont fontWithDescriptor:descriptor size:size] ?: font;
    }
    return [[UIFontMetrics metricsForTextStyle:style] scaledFontForFont:font maximumPointSize:maximum];
}

static UIColor *VDTTileGlyphColor(VDTTone tone) {
    switch (tone) {
        case VDTToneOK:
        case VDTToneWarning:
        case VDTToneDanger: return VDTToneColor(tone);
        case VDTToneNeutral:
        case VDTToneMuted: return VDTColorSecondary();
        case VDTToneAccent: break;
    }
    return VDTColorAccent();
}

UIImage *VDTSystemSymbol(NSString *symbol, UIImageConfiguration *configuration) {
    if (symbol.length == 0) return nil;
    UIImage *image = [UIImage systemImageNamed:symbol withConfiguration:configuration];
    if (image) return image;
    static NSDictionary<NSString *, NSArray<NSString *> *> *fallbacks;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        fallbacks = @{
            @"puzzlepiece.extension.fill": @[@"puzzlepiece.fill", @"square.grid.2x2.fill"],
            @"puzzlepiece.extension": @[@"puzzlepiece", @"square.grid.2x2"],
            @"shield.lefthalf.filled": @[@"shield.lefthalf.fill", @"shield.fill"],
            @"list.bullet.rectangle": @[@"list.bullet"],
            @"chevron.left.forwardslash.chevron.right": @[@"chevron.left.slash.chevron.right", @"doc.text"],
            @"memorychip": @[@"cpu", @"square.stack.3d.up.fill"],
            @"cpu": @[@"gauge", @"speedometer"],
            @"gearshape.2.fill": @[@"gear"],
            @"app.fill": @[@"square.fill"],
            @"checkmark.seal": @[@"checkmark.circle"],
        };
    });
    for (NSString *alternative in fallbacks[symbol]) {
        image = [UIImage systemImageNamed:alternative withConfiguration:configuration];
        if (image) return image;
    }
    return [UIImage systemImageNamed:@"circle.fill" withConfiguration:configuration];
}

static UIImage *VDTRenderTile(NSString *symbol, UIColor *wash, UIColor *glyphColor, CGFloat side) {
    // Small row tiles use side × 0.3; app-icon-sized tiles use side × 0.225.
    CGFloat radius = side > 44 ? side * 0.225 : side * 0.3;
    UIImageSymbolConfiguration *configuration = [UIImageSymbolConfiguration
        configurationWithPointSize:round(side * (side > 44 ? 0.43 : 0.47)) weight:UIImageSymbolWeightSemibold];
    UIImage *glyph = [VDTSystemSymbol(symbol, configuration)
        imageWithTintColor:glyphColor renderingMode:UIImageRenderingModeAlwaysOriginal];
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat preferredFormat];
    format.opaque = NO;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc]
        initWithSize:CGSizeMake(side, side) format:format];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        (void)context;
        [wash setFill];
        [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(0, 0, side, side) cornerRadius:radius] fill];
        if (glyph) {
            CGSize size = glyph.size;
            CGFloat limit = side * 0.68;
            CGFloat scale = MIN(1.0, MIN(limit / MAX(size.width, 1.0), limit / MAX(size.height, 1.0)));
            CGSize drawn = CGSizeMake(size.width * scale, size.height * scale);
            [glyph drawInRect:CGRectMake((side - drawn.width) / 2.0, (side - drawn.height) / 2.0,
                drawn.width, drawn.height)];
        }
    }];
}

UIImage *VDTTile(NSString *symbol, VDTTone tone, CGFloat side) {
    if (symbol.length == 0 || side <= 0) return nil;
    static NSCache<NSString *, UIImage *> *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ cache = [NSCache new]; });
    NSString *key = [NSString stringWithFormat:@"%@|%ld|%.1f", symbol, (long)tone, (double)side];
    UIImage *hit = [cache objectForKey:key];
    if (hit) return hit;
    UITraitCollection *light = [UITraitCollection traitCollectionWithUserInterfaceStyle:UIUserInterfaceStyleLight];
    UITraitCollection *dark = [UITraitCollection traitCollectionWithUserInterfaceStyle:UIUserInterfaceStyleDark];
    UIColor *base = VDTToneBase(tone);
    UIColor *glyph = VDTTileGlyphColor(tone);
    UIImage *lightImage = VDTRenderTile(symbol, [[base resolvedColorWithTraitCollection:light] colorWithAlphaComponent:0.16],
        [glyph resolvedColorWithTraitCollection:light], side);
    UIImage *darkImage = VDTRenderTile(symbol, [[base resolvedColorWithTraitCollection:dark] colorWithAlphaComponent:0.22],
        [glyph resolvedColorWithTraitCollection:dark], side);
    UIImageAsset *asset = [UIImageAsset new];
    UITraitCollection *scale = [UITraitCollection traitCollectionWithDisplayScale:lightImage.scale];
    [asset registerImage:lightImage withTraitCollection:
        [UITraitCollection traitCollectionWithTraitsFromCollections:@[scale, light]]];
    [asset registerImage:darkImage withTraitCollection:
        [UITraitCollection traitCollectionWithTraitsFromCollections:@[scale, dark]]];
    // Rendered as original artwork, so a cell tint can never recolour it.
    UIImage *tile = [asset imageWithTraitCollection:UITraitCollection.currentTraitCollection] ?: lightImage;
    [cache setObject:tile forKey:key];
    return tile;
}

UIImage *VDTBrandIcon(CGFloat side) {
    if (side <= 0) return nil;
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat preferredFormat];
    format.opaque = NO;
    UIImage *glyph = [VDTSystemSymbol(@"shield.lefthalf.fill",
        [UIImageSymbolConfiguration configurationWithPointSize:round(side * 0.46) weight:UIImageSymbolWeightSemibold])
        imageWithTintColor:UIColor.whiteColor renderingMode:UIImageRenderingModeAlwaysOriginal];
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc]
        initWithSize:CGSizeMake(side, side) format:format];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        CGRect bounds = CGRectMake(0, 0, side, side);
        [[UIBezierPath bezierPathWithRoundedRect:bounds cornerRadius:side * 0.225] addClip];
        CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
        NSArray *colors = @[(id)VDTColorIconGradientTop().CGColor, (id)VDTColorIconGradientBottom().CGColor];
        CGGradientRef gradient = CGGradientCreateWithColors(space, (__bridge CFArrayRef)colors, NULL);
        CGContextDrawLinearGradient(context.CGContext, gradient, CGPointZero, CGPointMake(0, side), 0);
        CGGradientRelease(gradient);
        CGColorSpaceRelease(space);
        if (glyph) {
            CGSize size = glyph.size;
            [glyph drawInRect:CGRectMake((side - size.width) / 2.0, (side - size.height) / 2.0, size.width, size.height)];
        }
    }];
}

BOOL VDTReduceMotion(void) {
    return UIAccessibilityIsReduceMotionEnabled();
}

void VDTHaptic(UINotificationFeedbackType type) {
    UINotificationFeedbackGenerator *generator = [UINotificationFeedbackGenerator new];
    [generator notificationOccurred:type];
}
