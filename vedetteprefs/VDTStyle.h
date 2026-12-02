#import <UIKit/UIKit.h>

// Cells that draw their own background (for example the standalone root
// header) adopt this marker so VDTStyleCell leaves them untouched.
@protocol VDTSelfStyledCell <NSObject>
@end

UIColor *VDTAccentColor(void);
// Muted grey-blue used for informational tiles (About).
UIColor *VDTSlateColor(void);
UIImage *VDTSettingsSymbol(NSString *name);
// Settings-style 29 pt icon: a continuous rounded square filled with color
// and a white SF Symbol. Light and dark variants are registered for dynamic
// colors; the image is always drawn as original, never tinted by the cell.
UIImage *VDTIconTile(NSString *symbol, UIColor *color);
void VDTStyleTable(UITableView *table);
void VDTStyleCell(UITableViewCell *cell);
