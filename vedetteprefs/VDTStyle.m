#import "VDTStyle.h"

UIColor *VDTAccentColor(void) {
    return VDTColorAccent();
}

UIImage *VDTSettingsSymbol(NSString *name) {
    return [UIImage systemImageNamed:name withConfiguration:
        [UIImageSymbolConfiguration configurationWithPointSize:21 weight:UIImageSymbolWeightRegular]];
}

UIImage *VDTIconTile(NSString *symbol, UIColor *color) {
    VDTTone tone = VDTToneAccent;
    if ([color isEqual:UIColor.systemRedColor]) tone = VDTToneDanger;
    else if ([color isEqual:UIColor.systemGrayColor]) tone = VDTToneMuted;
    return VDTTile(symbol, tone, VDTTileSide);
}

void VDTStyleTable(UITableView *table) {
    table.backgroundColor = UIColor.clearColor;
    if (![table.backgroundView isKindOfClass:VDTBackdropView.class])
        table.backgroundView = [VDTBackdropView new];
    table.separatorColor = VDTColorSeparator();
    table.tintColor = VDTColorAccent();
    table.estimatedRowHeight = VDTRowMinHeight;
    table.rowHeight = UITableViewAutomaticDimension;
    table.keyboardDismissMode = UIScrollViewKeyboardDismissModeInteractive;
}

void VDTStyleCell(UITableViewCell *cell) {
    VDTStyleGroupedCell(cell, nil, nil);
}
