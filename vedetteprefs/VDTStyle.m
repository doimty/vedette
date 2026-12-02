#import "VDTStyle.h"

UIColor *VDTAccentColor(void) {
    return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
        return traits.userInterfaceStyle == UIUserInterfaceStyleDark
            ? [UIColor colorWithRed:0.42 green:0.82 blue:0.76 alpha:1]
            : [UIColor colorWithRed:0.08 green:0.43 blue:0.40 alpha:1];
    }];
}

UIColor *VDTSlateColor(void) {
    return [UIColor colorWithRed:0.42 green:0.52 blue:0.66 alpha:1];
}

UIImage *VDTSettingsSymbol(NSString *name) {
    return [UIImage systemImageNamed:name withConfiguration:
        [UIImageSymbolConfiguration configurationWithPointSize:21 weight:UIImageSymbolWeightRegular]];
}

static UIImage *VDTRenderIconTile(NSString *symbol, UIColor *fill) {
    const CGFloat side = 29;
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat preferredFormat];
    format.opaque = NO;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc]
        initWithSize:CGSizeMake(side, side) format:format];
    UIImage *glyph = [[UIImage systemImageNamed:symbol withConfiguration:
        [UIImageSymbolConfiguration configurationWithPointSize:16 weight:UIImageSymbolWeightMedium]]
        imageWithTintColor:UIColor.whiteColor renderingMode:UIImageRenderingModeAlwaysOriginal];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        (void)context;
        CGRect bounds = CGRectMake(0, 0, side, side);
        // UIBezierPath rounded rects use the continuous (squircle) curve.
        [fill setFill];
        [[UIBezierPath bezierPathWithRoundedRect:bounds cornerRadius:6.5] fill];
        if (glyph) {
            CGSize size = glyph.size;
            CGFloat scale = MIN(1.0, MIN(19.0 / MAX(size.width, 1.0), 19.0 / MAX(size.height, 1.0)));
            CGSize drawn = CGSizeMake(size.width * scale, size.height * scale);
            [glyph drawInRect:CGRectMake((side - drawn.width) / 2.0, (side - drawn.height) / 2.0,
                drawn.width, drawn.height)];
        }
    }];
}

UIImage *VDTIconTile(NSString *symbol, UIColor *color) {
    if (symbol.length == 0) return nil;
    UIColor *base = color ?: UIColor.systemGrayColor;
    static NSCache<NSString *, UIImage *> *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ cache = [NSCache new]; });
    UITraitCollection *light = [UITraitCollection traitCollectionWithUserInterfaceStyle:UIUserInterfaceStyleLight];
    UITraitCollection *dark = [UITraitCollection traitCollectionWithUserInterfaceStyle:UIUserInterfaceStyleDark];
    UIColor *lightColor = [base resolvedColorWithTraitCollection:light];
    UIColor *darkColor = [base resolvedColorWithTraitCollection:dark];
    CGFloat l[4] = {0, 0, 0, 0}, d[4] = {0, 0, 0, 0};
    [lightColor getRed:&l[0] green:&l[1] blue:&l[2] alpha:&l[3]];
    [darkColor getRed:&d[0] green:&d[1] blue:&d[2] alpha:&d[3]];
    // Keyed by the resolved components, never by an object address.
    NSString *key = [NSString stringWithFormat:@"%@|%.3f,%.3f,%.3f,%.3f|%.3f,%.3f,%.3f,%.3f", symbol,
        (double)l[0], (double)l[1], (double)l[2], (double)l[3], (double)d[0], (double)d[1], (double)d[2], (double)d[3]];
    UIImage *cached = [cache objectForKey:key];
    if (cached) return cached;
    UIImage *lightImage = VDTRenderIconTile(symbol, lightColor);
    UIImage *darkImage = VDTRenderIconTile(symbol, darkColor);
    UIImageAsset *asset = [UIImageAsset new];
    UITraitCollection *scale = [UITraitCollection traitCollectionWithDisplayScale:lightImage.scale];
    [asset registerImage:lightImage withTraitCollection:[UITraitCollection traitCollectionWithTraitsFromCollections:@[scale, light]]];
    [asset registerImage:darkImage withTraitCollection:[UITraitCollection traitCollectionWithTraitsFromCollections:@[scale, dark]]];
    // Renderer output is not a template image, so tint never recolors it.
    UIImage *tile = [asset imageWithTraitCollection:UITraitCollection.currentTraitCollection] ?: lightImage;
    [cache setObject:tile forKey:key];
    return tile;
}

void VDTStyleTable(UITableView *table) {
    table.backgroundColor = UIColor.systemGroupedBackgroundColor;
    table.tintColor = VDTAccentColor();
    table.estimatedRowHeight = 56;
    table.rowHeight = UITableViewAutomaticDimension;
    table.keyboardDismissMode = UIScrollViewKeyboardDismissModeInteractive;
}

void VDTStyleCell(UITableViewCell *cell) {
    if ([cell conformsToProtocol:@protocol(VDTSelfStyledCell)]) return;
    cell.backgroundColor = UIColor.secondarySystemGroupedBackgroundColor;
    cell.tintColor = VDTAccentColor();
    cell.imageView.tintColor = VDTAccentColor();
    cell.textLabel.textColor = UIColor.labelColor;
    cell.textLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    cell.textLabel.adjustsFontForContentSizeCategory = YES;
    cell.textLabel.numberOfLines = 0;
    cell.detailTextLabel.textColor = UIColor.secondaryLabelColor;
    cell.detailTextLabel.adjustsFontForContentSizeCategory = YES;
    cell.detailTextLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
}
