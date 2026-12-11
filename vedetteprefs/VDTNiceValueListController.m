#import "VDTNiceValueListController.h"
#import "VDTProcessConfiguration.h"
#import "VDTNicePreferences.h"
#import "VDTStyle.h"

@implementation VDTNiceValueListController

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

VDT_STYLED_TABLE_HOOKS(VDTNiceValueListController)

- (VDTNicePreferences *)nicePreferencesOwner {
    PSViewController *controller = self.parentController;
    while (controller && ![controller isKindOfClass:[VDTProcessConfiguration class]])
        controller = controller.parentController;
    return [controller isKindOfClass:[VDTProcessConfiguration class]]
        ? [(VDTProcessConfiguration *)controller vdtNicePreferences] : nil;
}

// PSListItemsController installs itself as the selection target for link-list
// specifiers. Route the selection back through the retained detail helper.
- (id)readPreferenceValue:(PSSpecifier *)specifier {
    VDTNicePreferences *owner = [self nicePreferencesOwner];
    return owner ? [owner readPreferenceValue:specifier] : [specifier propertyForKey:@"default"];
}

- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier {
    VDTNicePreferences *owner = [self nicePreferencesOwner];
    if (owner) {
        [owner setPreferenceValue:value specifier:specifier];
        // The helper refreshes the row on its original owner after a checked save.
    }
}

@end
