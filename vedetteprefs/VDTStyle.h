#import <UIKit/UIKit.h>
#import "VDTTheme.h"
#import "VDTCardViews.h"

// Compatibility layer over VDTTheme / VDTCardViews. The VDTSelfStyledCell
// protocol now lives in VDTCardViews.h.

#ifdef __cplusplus
extern "C" {
#endif
// Brand accent (icon blue). Kept so every `tintColor = VDTAccentColor()`
// follows the new palette.
UIColor *VDTAccentColor(void);
UIImage *VDTSettingsSymbol(NSString *name);
// Deprecated: use VDTTile. Red maps to danger, grey to muted, anything else
// to accent; the colour argument no longer paints a solid square.
UIImage *VDTIconTile(NSString *symbol, UIColor *color) __attribute__((deprecated("use VDTTile")));
// Transparent table over the static Vedette backdrop, brand separators.
void VDTStyleTable(UITableView *table);
// Deprecated: cannot know the row's position in its group. Use
// VDTStyleGroupedCell(cell, tableView, indexPath).
void VDTStyleCell(UITableViewCell *cell) __attribute__((deprecated("use VDTStyleGroupedCell")));
#ifdef __cplusplus
}
#endif
