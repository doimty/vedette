// Copyright (c) 2026 Vedette contributors.
// SPDX-License-Identifier: GPL-3.0-only
#import "VDTExtensionListController.h"
#import "VDTProcessConfiguration.h"
#import "VDTListPresentation.h"
#import "VDTLocalization.h"
#import "VDTStyle.h"
#import "VDTChipView.h"
#import "VDTExtensionCatalog.h"

// Private UIKit icon lookup, the same call AltList 9db09f9 uses for app rows.
@interface UIImage (VDTApplicationIcon)
+ (instancetype)_applicationIconImageForBundleIdentifier:(NSString *)bundleIdentifier format:(int)format scale:(CGFloat)scale;
@end

// Containing-app icons, shared by every list rebuild in this Settings process.
static NSCache<NSString *, UIImage *> *VDTExtensionIconCache(void) {
    static NSCache *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ cache = [NSCache new]; });
    return cache;
}

static UIImage *VDTExtensionPlaceholderIcon(void) {
    return VDTTile(@"puzzlepiece.extension.fill", VDTToneAccent, VDTTileSide);
}

@interface VDTExtensionListController ()
@property (nonatomic, strong) UISearchController *extensionSearch;
@property (nonatomic, copy) NSString *extensionQuery;
@property (nonatomic) BOOL catalogVisible;
@property (nonatomic) BOOL catalogNeedsReload;
@property (nonatomic, strong) NSMutableSet<NSString *> *pendingIconHosts;
@end

@implementation VDTExtensionListController
- (UITableViewStyle)tableViewStyle { return UITableViewStyleInsetGrouped; }

- (void)viewDidLoad {
    [super viewDidLoad];
    [[VDTExtensionCatalog sharedInstance] addObserver:self];
    self.pendingIconHosts = [NSMutableSet set];
    UIRefreshControl *refresh = [UIRefreshControl new];
    [refresh addTarget:self action:@selector(pullToRefresh:) forControlEvents:UIControlEventValueChanged];
    self.table.refreshControl = refresh;
    self.title = VDTLoc(self.class, @"App extensions");
    self.definesPresentationContext = YES;
    self.view.tintColor = VDTAccentColor();
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    VDTStyleTable(self.table);
    self.extensionSearch = [[UISearchController alloc] initWithSearchResultsController:nil];
    self.extensionSearch.obscuresBackgroundDuringPresentation = NO;
    self.extensionSearch.searchResultsUpdater = self;
    self.extensionSearch.searchBar.placeholder = VDTLoc(self.class, @"Search");
    VDTStyleSearchBar(self.extensionSearch.searchBar);
    self.navigationItem.searchController = self.extensionSearch;
    self.navigationItem.hidesSearchBarWhenScrolling = YES;
}

- (void)dealloc {
    [[VDTExtensionCatalog sharedInstance] removeObserver:self];
}

- (void)viewWillAppear:(BOOL)animated {
    self.catalogVisible = NO;
    // Keep the live table snapshot until the visible, superclass-managed reload.
    self.catalogNeedsReload = YES;
    [super viewWillAppear:animated];
    [[VDTExtensionCatalog sharedInstance] ensureLoaded];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    self.catalogVisible = YES;
    if (self.catalogNeedsReload) [self reloadSpecifiers];
}

- (void)viewWillDisappear:(BOOL)animated {
    self.catalogVisible = NO;
    [super viewWillDisappear:animated];
}

- (void)viewDidDisappear:(BOOL)animated {
    [super viewDidDisappear:animated];
    // Leaving mid-scan must not leave the spinner running on return.
    [self.table.refreshControl endRefreshing];
}

- (void)reloadSpecifiers {
    self.catalogNeedsReload = YES;
    if (!self.catalogVisible) return;
    self.catalogNeedsReload = NO;
    [super reloadSpecifiers];
}

- (void)extensionCatalogDidUpdate:(VDTExtensionCatalog *)catalog {
    NSAssert(NSThread.isMainThread, @"Main only");
    if (!catalog.loading) [self.table.refreshControl endRefreshing];
    [self reloadSpecifiers];
}

- (void)pullToRefresh:(UIRefreshControl *)control {
    [self refreshExtensionRecords];
    if (![VDTExtensionCatalog sharedInstance].loading) [control endRefreshing];
}

// Icons load off the main thread once per host; rows keep the tile until then.
- (void)loadIconsForHosts:(NSSet<NSString *> *)hosts {
    if (![UIImage respondsToSelector:@selector(_applicationIconImageForBundleIdentifier:format:scale:)]) return;
    NSMutableSet *wanted = [hosts mutableCopy];
    [wanted minusSet:self.pendingIconHosts];
    if (!wanted.count) return;
    [self.pendingIconHosts unionSet:wanted];
    CGFloat scale = self.traitCollection.displayScale > 0 ? self.traitCollection.displayScale : 2.0;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSMutableDictionary<NSString *, UIImage *> *loaded = [NSMutableDictionary dictionary];
        for (NSString *host in wanted) {
            @autoreleasepool {
                UIImage *icon = [UIImage _applicationIconImageForBundleIdentifier:host format:0 scale:scale];
                if (icon) loaded[host] = icon;
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            for (NSString *host in loaded) [VDTExtensionIconCache() setObject:loaded[host] forKey:host];
            VDTExtensionListController *strongSelf = weakSelf;
            if (!strongSelf) return;
            [strongSelf.pendingIconHosts minusSet:wanted];
            for (PSSpecifier *row in [strongSelf->_specifiers copy]) {
                UIImage *icon = loaded[[row propertyForKey:@"containingAppIdentifier"] ?: @""];
                if (!icon) continue;
                [row setProperty:icon forKey:@"iconImage"];
                [strongSelf reloadSpecifier:row animated:NO];
            }
        });
    });
}

- (void)refreshExtensionRecords {
    [[VDTExtensionCatalog sharedInstance] refresh];
}

- (NSArray *)specifiers {
    if (!_specifiers) {
        NSMutableArray *rows = [NSMutableArray new];
        VDTExtensionCatalog *catalog = [VDTExtensionCatalog sharedInstance];
        if (!catalog.loaded) {
            // Same loading shape as the daemon list: a spinner row while
            // loading, a footer plus Retry once it has failed.
            if (catalog.failed) {
                PSSpecifier *status = [PSSpecifier emptyGroupSpecifier];
                [status setProperty:VDTLoc(self.class, @"Unable to load App extensions.") forKey:@"footerText"];
                [rows addObject:status];
                [rows addObject:[self catalogRetrySpecifier]];
            } else {
                PSSpecifier *loading = [PSSpecifier preferenceSpecifierNamed:VDTLoc(self.class, @"Loading…")
                    target:self set:nil get:nil detail:nil
                    cell:[PSTableCell cellTypeFromString:@"PSSpinnerCell"] edit:nil];
                [rows addObject:loading];
            }
            _specifiers = rows;
            return _specifiers;
        }
        NSMutableSet<NSString *> *missingIcons = [NSMutableSet set];
        for (NSDictionary *record in catalog.records) {
            PSSpecifier *row = [PSSpecifier preferenceSpecifierNamed:record[@"displayName"]
                target:self set:nil get:@selector(previewStringForSpecifier:)
                detail:VDTProcessConfiguration.class cell:PSLinkListCell edit:nil];
            [row setProperty:record[@"extensionIdentifier"] forKey:@"extensionIdentifier"];
            [row setProperty:record[@"containingAppName"] forKey:@"containingAppName"];
            [row setProperty:record[@"containingAppIdentifier"] forKey:@"containingAppIdentifier"];
            [row setProperty:record forKey:@"vdtExtensionMetadata"];
            [row setProperty:@(VDTConfigTypeExtension) forKey:@"configurationType"];
            NSString *host = record[@"containingAppIdentifier"];
            UIImage *icon = host.length ? [VDTExtensionIconCache() objectForKey:host] : nil;
            if (host.length && !icon) [missingIcons addObject:host];
            [row setProperty:icon ?: VDTExtensionPlaceholderIcon() forKey:@"iconImage"];
            [rows addObject:row];
        }
        [self loadIconsForHosts:missingIcons];
        NSString *query = self.extensionQuery ?: @"";
        _specifiers = VDTGroupedListSpecifiers(rows, @"extensionIdentifier", VDTConfigTypeExtension,
            self.class, ^BOOL(PSSpecifier *row) {
                return query.length == 0 || [row.name localizedStandardContainsString:query] ||
                    [[row propertyForKey:@"extensionIdentifier"] localizedStandardContainsString:query] ||
                    [[row propertyForKey:@"containingAppName"] localizedStandardContainsString:query];
            }, query.length ? @"No Results" : @"No App extensions");
        if (catalog.failed) {
            NSMutableArray *withFailure = [_specifiers mutableCopy];
            PSSpecifier *status = [PSSpecifier emptyGroupSpecifier];
            [status setProperty:VDTLoc(self.class, @"Refresh failed. Showing the previous list.") forKey:@"footerText"];
            [withFailure addObject:status];
            [withFailure addObject:[self catalogRetrySpecifier]];
            _specifiers = withFailure;
        }
    }
    return _specifiers;
}

- (PSSpecifier *)catalogRetrySpecifier {
    PSSpecifier *retry = [PSSpecifier preferenceSpecifierNamed:VDTLoc(self.class, @"Retry")
        target:self set:nil get:nil detail:nil cell:PSButtonCell edit:nil];
    [retry setButtonAction:@selector(refreshExtensionRecords)];
    return retry;
}

// The status is drawn as a chip in cellForRow; the native value stays empty.
- (id)previewStringForSpecifier:(PSSpecifier *)specifier {
    (void)specifier;
    return @"";
}

- (void)reloadExtensionRule:(NSString *)identifier {
    (void)identifier;
    [self reloadSpecifiers];
}

- (void)updateSearchResultsForSearchController:(UISearchController *)searchController {
    NSString *query = [searchController.searchBar.text copy] ?: @"";
    if ([self.extensionQuery isEqualToString:query]) return;
    self.extensionQuery = query;
    [self reloadSpecifiers];
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [super tableView:tableView cellForRowAtIndexPath:indexPath];
    VDTStyleGroupedCell(cell, tableView, indexPath);
    PSSpecifier *specifier = [self specifierAtIndexPath:indexPath];
    NSString *identifier = [specifier propertyForKey:@"extensionIdentifier"];
    if ([identifier isKindOfClass:NSString.class] && identifier.length) {
        NSDictionary *prefs = [specifier propertyForKey:@"vdtListPrefsSnapshot"] ?: getPrefs();
        NSString *key = VDTListExtensionSubtitleKey(identifier, prefs);
        // "Independent · On" / "Follows app · On" are accent; every other
        // saved state is neutral.
        BOOL on = [key hasSuffix:@"· On"];
        VDTApplyChipAccessory(cell, VDTLoc(self.class, key), on ? VDTToneAccent : VDTToneNeutral, YES);
    }
    return cell;
}

VDT_STYLED_TABLE_HOOKS(VDTExtensionListController)
@end
