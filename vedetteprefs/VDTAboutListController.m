#import "VDTAboutListController.h"
#import "../Common.h"
#import "../PrivateHeaders.h"
#import <Preferences/PSSpecifier.h>
#import "VDTLocalization.h"
#import "VDTStyle.h"
#import "VDTHeaderCell.h"

@interface VDTAboutListController () {
    PSSpecifier *_versionSpecifier;
    NSString *_version;
}
@end

@implementation VDTAboutListController

- (UITableViewStyle)tableViewStyle { return UITableViewStyleInsetGrouped; }

- (NSArray *)specifiers {
    if (!_specifiers) {
        NSMutableArray *items = [NSMutableArray array];
        PSSpecifier *project = [PSSpecifier emptyGroupSpecifier];
        [project setProperty:VDTLoc(self.class, @"Licensed under GPLv3. Bundled components keep their own licenses.") forKey:@"footerText"];
        [items addObject:project];

        _versionSpecifier = [PSSpecifier preferenceSpecifierNamed:VDTLoc(self.class, @"Version")
            target:self set:nil get:@selector(versionValue:) detail:nil cell:PSTitleValueCell edit:nil];
        [_versionSpecifier setProperty:VDTTile(@"number", VDTToneMuted, VDTTileSide) forKey:@"iconImage"];
        [items addObject:_versionSpecifier];

        PSSpecifier *source = [PSSpecifier preferenceSpecifierNamed:VDTLoc(self.class, @"Project source")
            target:self set:nil get:nil detail:nil cell:PSButtonCell edit:nil];
        [source setProperty:@"https://github.com/doimty/vedette" forKey:@"url"];
        [source setProperty:@YES forKey:@"vdtExternalLink"];
        [source setProperty:VDTTile(@"chevron.left.forwardslash.chevron.right", VDTToneAccent, VDTTileSide) forKey:@"iconImage"];
        [source setButtonAction:@selector(openProjectLink:)];
        [items addObject:source];

        // Moved here from the root page: rule changes never need it.
        PSSpecifier *respringGroup = [PSSpecifier emptyGroupSpecifier];
        [respringGroup setProperty:VDTLoc(self.class, @"Not required for ordinary rule changes.") forKey:@"footerText"];
        [items addObject:respringGroup];
        PSSpecifier *respring = [PSSpecifier preferenceSpecifierNamed:VDTLoc(self.class, @"Respring")
            target:self set:nil get:nil detail:nil cell:PSButtonCell edit:nil];
        [respring setButtonAction:@selector(confirmRespring)];
        [respring setProperty:VDTTile(@"arrow.clockwise", VDTToneAccent, VDTTileSide) forKey:@"iconImage"];
        [items addObject:respring];
        _specifiers = items;
    }
    return _specifiers;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = VDTLoc(self.class, @"About Vedette");
    self.view.tintColor = VDTAccentColor();
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    VDTStyleTable(self.table);
    __weak typeof(self) weakSelf = self;
    VDTLoadPackageVersion(^(NSString *version) {
        VDTAboutListController *strongSelf = weakSelf;
        if (!strongSelf || version.length == 0) return;
        strongSelf->_version = [version copy];
        if (strongSelf->_versionSpecifier) [strongSelf reloadSpecifier:strongSelf->_versionSpecifier animated:NO];
    });
}

- (id)versionValue:(PSSpecifier *)specifier {
    (void)specifier;
    return _version ?: @"—";
}

- (void)openProjectLink:(PSSpecifier *)specifier {
    NSURL *url = [NSURL URLWithString:[specifier propertyForKey:@"url"]];
    if (url) [[UIApplication sharedApplication] openURL:url options:@{} completionHandler:nil];
}

- (void)confirmRespring {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:VDTLoc(self.class, @"Respring?")
        message:VDTLoc(self.class, @"The system interface restarts. This is not required for ordinary rule changes.")
        preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:VDTLoc(self.class, @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:VDTLoc(self.class, @"Respring") style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
        (void)action;
        [self _reallyRespring];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

-(void)_reallyRespring{
    NSURL *relaunchURL = [NSURL URLWithString:@"prefs:root=Vedette"];
    SBSRelaunchAction *restartAction = [NSClassFromString(@"SBSRelaunchAction") actionWithReason:@"RestartRenderServer" options:4 targetURL:relaunchURL];
    [[NSClassFromString(@"FBSSystemService") sharedService] sendActions:[NSSet setWithObject:restartAction] withResult:nil];
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    // PSListController may omit optional willDisplayCell on iOS 15.
    UITableViewCell *cell = [super tableView:tableView cellForRowAtIndexPath:indexPath];
    VDTStyleGroupedCell(cell, tableView, indexPath);
    if ([[[self specifierAtIndexPath:indexPath] propertyForKey:@"vdtExternalLink"] boolValue]) {
        UIImageView *arrow = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"arrow.up.right"
            withConfiguration:[UIImageSymbolConfiguration configurationWithTextStyle:UIFontTextStyleFootnote
                scale:UIImageSymbolScaleMedium]]];
        arrow.tintColor = VDTColorTertiary();
        cell.accessoryView = arrow;
    } else if ([cell.accessoryView isKindOfClass:UIImageView.class]) {
        cell.accessoryView = nil; // reused cell: drop the external-link arrow
    }
    return cell;
}

VDT_STYLED_TABLE_HOOKS(VDTAboutListController)
@end
