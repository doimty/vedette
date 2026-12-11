//  Copyright (c) 2021 udevs
//
//  This file is subject to the terms and conditions defined in
//  file 'LICENSE', which is part of this source code package.

#import "VDTApplicationListSubcontrollerController.h"
#import "VDTListPresentation.h"
#import "VDTLocalization.h"
#import "VDTStyle.h"
#import "VDTChipView.h"

// Cheap change token for the saved configuration. A rewrite replaces the file,
// so mtime+size advance; an unchanged file must not rebuild the whole list.
static NSString *VDTApplicationListPrefsToken(void) {
    NSDictionary *attributes = [[NSFileManager defaultManager] attributesOfItemAtPath:PREFS_PATH error:nil];
    if (!attributes) return @"";
    return [NSString stringWithFormat:@"%@:%@", attributes[NSFileModificationDate],
        attributes[NSFileSize]];
}

@interface VDTApplicationListSubcontrollerController ()
@property (nonatomic, copy) NSString *vdtLastPrefsToken;
@end

@implementation VDTApplicationListSubcontrollerController

- (UITableViewStyle)tableViewStyle { return UITableViewStyleInsetGrouped; }

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = VDTLoc(self.class, @"Applications");
    self.definesPresentationContext = YES;
    self.view.tintColor = VDTAccentColor();
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    VDTStyleTable(self.table);
    _searchController.searchBar.placeholder = VDTLoc(self.class, @"Search");
    VDTStyleSearchBar(_searchController.searchBar);
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [super tableView:tableView cellForRowAtIndexPath:indexPath];
    VDTStyleGroupedCell(cell, tableView, indexPath);
    PSSpecifier *specifier = [self specifierAtIndexPath:indexPath];
    NSString *identifier = [specifier propertyForKey:@"applicationIdentifier"];
    if ([identifier isKindOfClass:NSString.class] && identifier.length) {
        NSDictionary *prefs = [specifier propertyForKey:@"vdtListPrefsSnapshot"];
        BOOL on = VDTListConfigurationEnabled(identifier, VDTConfigTypeApp, [prefs isKindOfClass:NSDictionary.class] ? prefs : nil);
        VDTApplyChipAccessory(cell, on ? VDTLoc(self.class, @"On") : nil, VDTToneAccent, YES);
    }
    return cell;
}

VDT_STYLED_TABLE_HOOKS(VDTApplicationListSubcontrollerController)

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    // Rebuild ordering after a detail change, but only when the saved
    // configuration actually changed since the previous build.
    NSString *token = VDTApplicationListPrefsToken();
    if (!self.vdtLastPrefsToken || ![self.vdtLastPrefsToken isEqual:token]) {
        self.vdtLastPrefsToken = token;
        [self reloadSpecifiers];
    }
}

// UIKit puts its own inset-grouped background on the first cells after
// cellForRow returns; restyle what is on screen once layout settles, and again
// when the page appears. (willDisplayCell must not be implemented here: it
// crashes PSListController on iOS 15.)
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    VDTRefreshGroupCards(self.table);
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    VDTRefreshGroupCards(self.table);
}

- (void)prepareForPopulatingSections {
    [super prepareForPopulatingSections];
    // AltList 9db09f9 indexes one flat alphabetic list, not enabled/other groups.
    self.alphabeticIndexingEnabled = NO;
}

- (void)updateSearchResultsForSearchController:(UISearchController *)searchController {
    // Pinned AltList dispatches this through a concurrent queue. Keep UIKit
    // reads and the query/cache update on main to avoid stale query races.
    NSString *query = [searchController.searchBar.text copy] ?: @"";
    if ([_searchKey isEqualToString:query]) return;
    _searchKey = query;
    [self reloadSpecifiers];
}

- (NSMutableArray *)specifiers {
    if (!_specifiers) {
        // Super owns installation observers, icon loading, identity properties
        // and search filtering. Never mutate its unfiltered _allSpecifiers cache.
        NSArray *filtered = [super specifiers];
        _specifiers = VDTGroupedListSpecifiers(filtered, @"applicationIdentifier",
            VDTConfigTypeApp, self.class, nil,
            _searchKey.length ? @"No Results" : @"No Applications");
    }
    return _specifiers;
}

- (PSSpecifier *)createSpecifierForApplicationProxy:(LSApplicationProxy *)applicationProxy {
    PSSpecifier *specifier = [super createSpecifierForApplicationProxy:applicationProxy];
    [specifier setProperty:@(VDTConfigTypeApp) forKey:@"configurationType"];
    return specifier;
}

// The status is drawn as a chip in cellForRow; the native value stays empty.
- (NSString *)previewStringForApplicationWithIdentifier:(NSString *)applicationID {
    (void)applicationID;
    return @"";
}
@end
