//  Copyright (c) 2021 udevs
//
//  This file is subject to the terms and conditions defined in
//  file 'LICENSE', which is part of this source code package.

#import "VDTApplicationListSubcontrollerController.h"
#import "VDTListPresentation.h"
#import "VDTLocalization.h"
#import "VDTStyle.h"
#import "VDTChipView.h"
#import "VDTIconCache.h"

// Cheap change token for the saved configuration. A rewrite replaces the file,
// so mtime+size advance; an unchanged file must not rebuild the whole list.
static NSString *VDTApplicationListPrefsToken(void) {
    NSDictionary *attributes = [[NSFileManager defaultManager] attributesOfItemAtPath:PREFS_PATH error:nil];
    if (!attributes) return @"";
    return [NSString stringWithFormat:@"%@:%@", attributes[NSFileModificationDate],
        attributes[NSFileSize]];
}

// AltList's LSApplicationProxy category (in its framework), declared here so
// this file does not pull a second LSApplicationProxy interface in.
@interface NSObject (VDTAltListProxy)
- (NSString *)atl_nameToDisplay;
- (NSString *)atl_bundleIdentifier;
@end

@interface VDTApplicationListSubcontrollerController ()
@property (nonatomic, copy) NSString *vdtLastPrefsToken;
@property (nonatomic, strong) NSMutableDictionary<NSString *, PSSpecifier *> *vdtIconWaiting;
@property (nonatomic) BOOL vdtIconLoadScheduled;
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
    // The list was just built from the current prefs: the first appearance
    // must not rebuild it again (that doubled every icon load and cell).
    self.vdtLastPrefsToken = VDTApplicationListPrefsToken();
    _searchController.searchBar.placeholder = VDTLoc(self.class, @"Search");
    VDTStyleSearchBar(_searchController.searchBar);
}

- (void)vdtDecorateCell:(UITableViewCell *)cell atIndexPath:(NSIndexPath *)indexPath {
    VDTStyleGroupedCell(cell, self.table, indexPath);
    PSSpecifier *specifier = [self specifierAtIndexPath:indexPath];
    NSString *identifier = [specifier propertyForKey:@"applicationIdentifier"];
    if ([identifier isKindOfClass:NSString.class] && identifier.length) {
        NSDictionary *prefs = [specifier propertyForKey:@"vdtListPrefsSnapshot"];
        BOOL on = VDTListConfigurationEnabled(identifier, VDTConfigTypeApp, [prefs isKindOfClass:NSDictionary.class] ? prefs : nil);
        VDTApplyChipAccessory(cell, on ? VDTLoc(self.class, @"On") : nil, VDTToneAccent, YES);
    }
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [super tableView:tableView cellForRowAtIndexPath:indexPath];
    [self vdtDecorateCell:cell atIndexPath:indexPath];
    return cell;
}

// AltList calls reloadSpecifier: once per app as each icon arrives. A row
// reload rebuilds the cell (UIKit's square inset-grouped background flashes
// before our card) and dozens of them on first open stall scrolling. For app
// rows only the icon changed: refresh the visible cell in place instead.
- (void)reloadSpecifier:(PSSpecifier *)specifier {
    NSString *identifier = [specifier propertyForKey:@"applicationIdentifier"];
    NSInteger index = [self indexOfSpecifier:specifier];
    if (![identifier isKindOfClass:NSString.class] || !identifier.length || index == NSNotFound) {
        [super reloadSpecifier:specifier];
        return;
    }
    NSIndexPath *indexPath = [self indexPathForIndex:index];
    UITableViewCell *cell = indexPath ? [self.table cellForRowAtIndexPath:indexPath] : nil;
    if (!cell) return;  // off screen: cellForRow picks the icon up later
    SEL refresh = NSSelectorFromString(@"refreshCellContentsWithSpecifier:");
    if (![cell respondsToSelector:refresh]) {
        [super reloadSpecifier:specifier];
        return;
    }
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
    [cell performSelector:refresh withObject:specifier];
#pragma clang diagnostic pop
    [self vdtDecorateCell:cell atIndexPath:indexPath];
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

// AltList's own createSpecifier, minus its per-app icon queue: icons come
// from the shared memory + disk cache (VDTIconCache) and only the missing ones
// are rendered, in batches, and filled into visible rows in place.
- (PSSpecifier *)createSpecifierForApplicationProxy:(LSApplicationProxy *)applicationProxy {
    PSCellType cellType = [self cellTypeForApplicationCells];
    PSSpecifier *specifier = [PSSpecifier preferenceSpecifierNamed:[(id)applicationProxy atl_nameToDisplay]
        target:self set:[self setterForSpecifierOfApplicationProxy:applicationProxy]
        get:[self getterForSpecifierOfApplicationProxy:applicationProxy]
        detail:nil cell:cellType edit:nil];
    NSString *identifier = [(id)applicationProxy atl_bundleIdentifier];
    specifier.identifier = identifier;
    [specifier setProperty:identifier forKey:@"applicationIdentifier"];
    Class cellClass = [self customCellClassForCellType:cellType];
    if (cellClass) [specifier setProperty:cellClass forKey:@"cellClass"];
    Class detailClass = [self detailControllerClassForSpecifierOfApplicationProxy:applicationProxy];
    if (detailClass) specifier.detailControllerClass = detailClass;
    [specifier setProperty:@YES forKey:@"enabled"];
    [specifier setProperty:@(VDTConfigTypeApp) forKey:@"configurationType"];

    UIImage *icon = VDTIconCacheMemory(identifier);
    [specifier setProperty:icon ?: _placeholderAppIcon forKey:@"iconImage"];
    if (!icon && identifier.length) {
        if (!self.vdtIconWaiting) self.vdtIconWaiting = [NSMutableDictionary dictionary];
        self.vdtIconWaiting[identifier] = specifier;
        [self vdtScheduleIconLoad];
    }
    return specifier;
}

// One load per specifier rebuild, after every row of it was created.
- (void)vdtScheduleIconLoad {
    if (self.vdtIconLoadScheduled) return;
    self.vdtIconLoadScheduled = YES;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        VDTApplicationListSubcontrollerController *strongSelf = weakSelf;
        if (!strongSelf) return;
        strongSelf.vdtIconLoadScheduled = NO;
        // Rows in list order, so the first screen fills in first.
        NSMutableArray *order = [NSMutableArray array];
        for (PSSpecifier *row in [strongSelf->_specifiers copy]) {
            NSString *identifier = [row propertyForKey:@"applicationIdentifier"];
            if ([identifier isKindOfClass:NSString.class] && strongSelf.vdtIconWaiting[identifier]) [order addObject:identifier];
        }
        for (NSString *identifier in strongSelf.vdtIconWaiting)
            if (![order containsObject:identifier]) [order addObject:identifier];
        CGFloat scale = strongSelf.traitCollection.displayScale;
        VDTIconCacheLoad(order, scale, ^(NSDictionary<NSString *, UIImage *> *icons) {
            VDTApplicationListSubcontrollerController *owner = weakSelf;
            if (!owner) return;
            for (NSString *identifier in icons) {
                PSSpecifier *row = owner.vdtIconWaiting[identifier];
                if (!row) continue;
                [owner.vdtIconWaiting removeObjectForKey:identifier];
                [row setProperty:icons[identifier] forKey:@"iconImage"];
                [owner reloadSpecifier:row];
            }
        });
    });
}

// The status is drawn as a chip in cellForRow; the native value stays empty.
- (NSString *)previewStringForApplicationWithIdentifier:(NSString *)applicationID {
    (void)applicationID;
    return @"";
}
@end
