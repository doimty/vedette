#import "VDTActionListController.h"
#import "VDTProcessConfiguration.h"
#import "VDTStyle.h"

@implementation VDTActionListController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.tintColor = VDTAccentColor();
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    VDTStyleTable(self.table);
}

- (UITableViewStyle)tableViewStyle { return UITableViewStyleInsetGrouped; }

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [super tableView:tableView cellForRowAtIndexPath:indexPath];
    VDTStyleGroupedCell(cell, tableView, indexPath);
    return cell;
}

VDT_STYLED_TABLE_HOOKS(VDTActionListController)

- (VDTProcessConfiguration *)ownerConfiguration {
    PSViewController *parent = self.parentController;
    return [parent isKindOfClass:VDTProcessConfiguration.class]
        ? (VDTProcessConfiguration *)parent : nil;
}

- (id)readPreferenceValue:(PSSpecifier *)specifier {
    VDTProcessConfiguration *owner = [self ownerConfiguration];
    return owner ? [owner readProcessConfigValue:specifier] : [specifier propertyForKey:@"default"];
}

- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier {
    VDTProcessConfiguration *owner = [self ownerConfiguration];
    if (owner) {
        [owner setProcessConfigValue:value specifier:specifier];
        [owner reloadSpecifier:specifier animated:NO];
    }
}

@end
