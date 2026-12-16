//  Copyright (c) 2021 udevs
//
//  This file is subject to the terms and conditions defined in
//  file 'LICENSE', which is part of this source code package.

#import "VDTRootListController.h"
#import "../VDTShared.h"
#import "VDTPrefsStore.h"
#import "VDTLocalization.h"
#import "VDTStyle.h"
#import "VDTChipView.h"
#import "VDTNavChrome.h"
#import "VDTHeroCell.h"
#import "VDTHeaderCell.h"
#import "VDTColophonView.h"
#import "VDTListPresentation.h"
#import "VDTAboutListController.h"
#import "VDTExtensionListController.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

// Backups use the same bound as every runtime reader of the saved settings
// (VDT_PREFS_SIZE_LIMIT, 2 MiB); a larger file could never be applied.
#define VDT_RULES_IMPORT_LIMIT VDT_PREFS_SIZE_LIMIT

// Implemented privately by PSListController; declared in a category so the
// compiler does not expect this class to define it.
@interface PSListController (VDTPrivateIndexPath)
- (NSIndexPath *)indexPathForSpecifier:(PSSpecifier *)specifier;
@end

@interface VDTRootListController () <UIDocumentPickerDelegate> {
    PSSpecifier *_heroSpecifier;
    PSSpecifier *_enabledSpecifier;
    PSSpecifier *_prewarmSpecifier;
    PSSpecifier *_exportSpecifier;
    NSArray<PSSpecifier *> *_ruleLinks;
    VDTNavChrome *_chrome;
}
@end

static void VDTPostPrefsChanged(void) {
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), (CFStringRef)PREFS_CHANGED_NN, NULL, NULL, YES);
}

// A backup must be a dictionary keyed by strings, carry at least one section
// Vedette writes, and keep every rule section an array.
static BOOL VDTLooksLikeVedetteRules(id rules) {
    if (![rules isKindOfClass:[NSDictionary class]] || [rules count] == 0) return NO;
    NSSet *known = [NSSet setWithArray:@[@"enabled", @"appConfigs", @"daemonConfigs", @"extensionConfigs", @"memoryRules", @"jetsamRules"]];
    BOOL recognized = NO;
    for (id key in (NSDictionary *)rules) {
        if (![key isKindOfClass:[NSString class]]) return NO;
        if ([known containsObject:key]) recognized = YES;
    }
    for (NSString *section in @[@"appConfigs", @"daemonConfigs", @"extensionConfigs", @"memoryRules", @"jetsamRules"]) {
        id value = ((NSDictionary *)rules)[section];
        if (value && ![value isKindOfClass:[NSArray class]]) return NO;
    }
    return recognized;
}

// Settings and the runtime must read a switch the same way. The runtime only
// accepts a real Boolean, while the list UI also honours 1/"YES". Convert the
// unambiguous spellings to Booleans before saving; anything else is kept as is
// and stays disabled at runtime.
static id VDTNormalizedSwitch(id value) {
    if (!value) return nil;
    if ([value isKindOfClass:[NSNumber class]]) {
        if (CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID()) return value;
        double number = [value doubleValue];
        if (number == 0 || number == 1) return @(number == 1);
        return value;
    }
    if ([value isKindOfClass:[NSString class]]) {
        NSString *text = [(NSString *)value lowercaseString];
        if ([@[@"1", @"yes", @"true"] containsObject:text]) return @YES;
        if ([@[@"0", @"no", @"false"] containsObject:text]) return @NO;
    }
    return value;
}

static NSDictionary *VDTNormalizedImportedRules(NSDictionary *rules) {
    NSMutableDictionary *result = [rules mutableCopy];
    if (result[@"enabled"]) result[@"enabled"] = VDTNormalizedSwitch(result[@"enabled"]);
    for (NSString *section in @[@"appConfigs", @"daemonConfigs", @"extensionConfigs", @"memoryRules", @"jetsamRules"]) {
        NSArray *rows = result[section];
        if (![rows isKindOfClass:[NSArray class]]) continue;
        NSMutableArray *normalized = [NSMutableArray arrayWithCapacity:rows.count];
        for (id row in rows) {
            if (![row isKindOfClass:[NSDictionary class]]) { [normalized addObject:row]; continue; }
            NSMutableDictionary *copy = [row mutableCopy];
            for (NSString *key in @[@"enabled", @"niceEnabled"])
                if (copy[key]) copy[key] = VDTNormalizedSwitch(copy[key]);
            [normalized addObject:copy];
        }
        result[section] = normalized;
    }
    return result;
}

// Same predicate the export action uses: an empty or missing file has nothing to export.
static BOOL VDTHasSavedRules(void) {
    id rules = [NSDictionary dictionaryWithContentsOfFile:PREFS_PATH];
    return [rules isKindOfClass:[NSDictionary class]] && [rules count] > 0;
}

static BOOL VDTGlobalSwitchOn(NSDictionary *prefs) {
    id value = prefs[@"enabled"];
    return !value || (([value isKindOfClass:[NSNumber class]] || [value isKindOfClass:[NSString class]]) && [value boolValue]);
}

@implementation VDTRootListController

+ (void)initialize {
    if (self != [VDTRootListController class]) return;
    // Settings runs as mobile and owns the Preferences directory, so it can
    // finish the com.udevs -> com.doimty rename if postinst could not.
    if (VDTMigrateLegacyPrefsIfNeeded()) VDTPostPrefsChanged();
}

- (PSSpecifier *)ruleLinkNamed:(NSString *)name detail:(Class)detail cell:(NSInteger)cell
    symbol:(NSString *)symbol type:(VDTConfigType)type {
    PSSpecifier *link = [PSSpecifier preferenceSpecifierNamed:name target:nil set:nil get:nil
        detail:detail cell:cell edit:nil];
    [link setProperty:VDTTile(symbol, VDTToneAccent, VDTTileSide) forKey:@"iconImage"];
    [link setProperty:@(type) forKey:@"vdtCountType"];
    return link;
}

- (NSArray *)specifiers {
    if (!_specifiers) {
        NSMutableArray *rootSpecifiers = [[NSMutableArray alloc] init];

        // Hero card: brand icon, version, saved-rule status.
        [rootSpecifiers addObject:[PSSpecifier emptyGroupSpecifier]];
        _heroSpecifier = VDTHeroSpecifier();
        [rootSpecifiers addObject:_heroSpecifier];

        // Global switch
        PSSpecifier *tweakEnabledGroupSpec = [PSSpecifier preferenceSpecifierNamed:@"" target:nil set:nil get:nil detail:nil cell:PSGroupCell edit:nil];
        [tweakEnabledGroupSpec setProperty:VDTLoc(self.class, @"Only individually enabled rules are applied. Turning this off keeps your saved rules.") forKey:@"footerText"];
        [rootSpecifiers addObject:tweakEnabledGroupSpec];

        PSSpecifier *tweakEnabledSpec = [PSSpecifier preferenceSpecifierNamed:VDTLoc(self.class, @"Enable Vedette") target:self set:@selector(setPreferenceValue:specifier:) get:@selector(readPreferenceValue:) detail:nil cell:PSSwitchCell edit:nil];
        [tweakEnabledSpec setProperty:VDTLoc(self.class, @"Enable Vedette") forKey:@"label"];
        [tweakEnabledSpec setProperty:@"enabled" forKey:@"key"];
        [tweakEnabledSpec setProperty:@YES forKey:@"default"];
        [tweakEnabledSpec setProperty:VEDETTE_IDENTIFIER forKey:@"defaults"];
        [tweakEnabledSpec setProperty:PREFS_CHANGED_NN forKey:@"PostNotification"];
        _enabledSpecifier = tweakEnabledSpec;
        [rootSpecifiers addObject:tweakEnabledSpec];

        // Prewarm guard (merged from DasX): hooks exist only on iOS 15-17, so
        // the row is shown only there. It shares the global card.
        NSInteger osMajor = NSProcessInfo.processInfo.operatingSystemVersion.majorVersion;
        if (osMajor >= 15 && osMajor <= 17) {
            [tweakEnabledGroupSpec setProperty:VDTLoc(self.class, @"Only individually enabled rules are applied. Turning this off keeps your saved rules. Blocking background prewarm stops the system from launching third-party apps ahead of time; background downloads and Live Activities may also be held back.") forKey:@"footerText"];
            PSSpecifier *prewarmSpec = [PSSpecifier preferenceSpecifierNamed:VDTLoc(self.class, @"Block background prewarm") target:self set:@selector(setPreferenceValue:specifier:) get:@selector(readPreferenceValue:) detail:nil cell:PSSwitchCell edit:nil];
            [prewarmSpec setProperty:VDTLoc(self.class, @"Block background prewarm") forKey:@"label"];
            [prewarmSpec setProperty:@"prewarmBlockEnabled" forKey:@"key"];
            [prewarmSpec setProperty:@YES forKey:@"default"];
            [prewarmSpec setProperty:VEDETTE_IDENTIFIER forKey:@"defaults"];
            [prewarmSpec setProperty:PREFS_CHANGED_NN forKey:@"PostNotification"];
            _prewarmSpecifier = prewarmSpec;
            [rootSpecifiers addObject:prewarmSpec];
        }

        // Rules
        PSSpecifier *manageGroupSpec = [PSSpecifier preferenceSpecifierNamed:VDTLoc(self.class, @"Process rules") target:nil set:nil get:nil detail:nil cell:PSGroupCell edit:nil];
        [manageGroupSpec setProperty:VDTLoc(self.class, @"Enabled rules are listed first. Status shows saved settings, not live activity.") forKey:@"footerText"];
        [rootSpecifiers addObject:manageGroupSpec];

        PSSpecifier *altListSpec = [PSSpecifier preferenceSpecifierNamed:VDTLoc(self.class, @"Applications") target:nil set:nil get:nil detail:NSClassFromString(@"VDTApplicationListSubcontrollerController") cell:PSLinkListCell edit:nil];
        [altListSpec setProperty:@"VDTProcessConfiguration" forKey:@"subcontrollerClass"];
        [altListSpec setProperty:VDTLoc(self.class, @"Applications") forKey:@"label"];
        [altListSpec setProperty:@[
            @{@"sectionType":@"All"},
        ] forKey:@"sections"];
        [altListSpec setProperty:@YES forKey:@"useSearchBar"];
        [altListSpec setProperty:@YES forKey:@"hideSearchBarWhileScrolling"];
        [altListSpec setProperty:@NO forKey:@"alphabeticIndexingEnabled"];
        [altListSpec setProperty:@NO forKey:@"showIdentifiersAsSubtitle"];
        [altListSpec setProperty:@(VDTConfigTypeApp) forKey:@"configurationType"];
        [altListSpec setProperty:VDTTile(@"square.grid.2x2.fill", VDTToneAccent, VDTTileSide) forKey:@"iconImage"];
        [altListSpec setProperty:@(VDTConfigTypeApp) forKey:@"vdtCountType"];
        [rootSpecifiers addObject:altListSpec];

        PSSpecifier *extensionListSpec = [self ruleLinkNamed:VDTLoc(self.class, @"App extensions")
            detail:VDTExtensionListController.class cell:PSLinkCell symbol:@"puzzlepiece.fill"
            type:VDTConfigTypeExtension];
        [rootSpecifiers addObject:extensionListSpec];

        PSSpecifier *daemonListSpec = [self ruleLinkNamed:VDTLoc(self.class, @"Daemons")
            detail:NSClassFromString(@"VDTDaemonListController") cell:PSLinkCell symbol:@"gearshape.2.fill"
            type:VDTConfigTypeDaemon];
        [rootSpecifiers addObject:daemonListSpec];
        _ruleLinks = @[altListSpec, extensionListSpec, daemonListSpec];

        // Backup
        PSSpecifier *backupGroupSpec = [PSSpecifier preferenceSpecifierNamed:VDTLoc(self.class, @"Backup") target:nil set:nil get:nil detail:nil cell:PSGroupCell edit:nil];
        [backupGroupSpec setProperty:VDTLoc(self.class, @"Export saves every rule to a file you can keep in Files or share. Importing replaces the current rules; the previous rules are kept as a backup.") forKey:@"footerText"];
        [rootSpecifiers addObject:backupGroupSpec];

        PSSpecifier *exportSpec = [PSSpecifier preferenceSpecifierNamed:VDTLoc(self.class, @"Export rules") target:self set:nil get:nil detail:nil cell:PSButtonCell edit:nil];
        [exportSpec setButtonAction:@selector(exportRules:)];
        _exportSpecifier = exportSpec;
        [self updateExportAvailability:VDTHasSavedRules()];
        [rootSpecifiers addObject:exportSpec];

        PSSpecifier *importSpec = [PSSpecifier preferenceSpecifierNamed:VDTLoc(self.class, @"Import rules") target:self set:nil get:nil detail:nil cell:PSButtonCell edit:nil];
        [importSpec setButtonAction:@selector(importRules:)];
        [importSpec setProperty:VDTTile(@"square.and.arrow.down", VDTToneAccent, VDTTileSide) forKey:@"iconImage"];
        [rootSpecifiers addObject:importSpec];

        // Reset: alone in its own card, destructive.
        PSSpecifier *resetGroupSpec = [PSSpecifier preferenceSpecifierNamed:@"" target:nil set:nil get:nil detail:nil cell:PSGroupCell edit:nil];
        [resetGroupSpec setProperty:VDTLoc(self.class, @"Remove saved rules and request restoration of system CPU limits.") forKey:@"footerText"];
        [rootSpecifiers addObject:resetGroupSpec];

        PSSpecifier *resetSpec = [PSSpecifier preferenceSpecifierNamed:VDTLoc(self.class, @"Reset settings") target:self set:nil get:nil detail:nil cell:PSButtonCell edit:nil];
        [resetSpec setProperty:VDTLoc(self.class, @"Reset settings") forKey:@"label"];
        [resetSpec setButtonAction:@selector(reset)];
        [resetSpec setProperty:@YES forKey:@"vdtDestructive"];
        [resetSpec setProperty:VDTTile(@"arrow.counterclockwise", VDTToneDanger, VDTTileSide) forKey:@"iconImage"];
        [rootSpecifiers addObject:resetSpec];

        // About, with the colophon as this group's footer.
        PSSpecifier *aboutGroup = [PSSpecifier emptyGroupSpecifier];
        [aboutGroup setProperty:NSStringFromClass(VDTColophonView.class) forKey:@"footerCellClass"];
        [rootSpecifiers addObject:aboutGroup];
        PSSpecifier *about = [PSSpecifier preferenceSpecifierNamed:VDTLoc(self.class, @"About Vedette")
            target:nil set:nil get:nil detail:VDTAboutListController.class cell:PSLinkCell edit:nil];
        [about setProperty:VDTTile(@"info.circle.fill", VDTToneMuted, VDTTileSide) forKey:@"iconImage"];
        [rootSpecifiers addObject:about];

        _specifiers = rootSpecifiers;
        [self updateSummaryReloading:NO];
        [self applyVersionToHero];
    }

    return _specifiers;
}

- (void)updateExportAvailability:(BOOL)available {
    [_exportSpecifier setProperty:@(available) forKey:@"enabled"];
    [_exportSpecifier setProperty:VDTTile(@"square.and.arrow.up", available ? VDTToneAccent : VDTToneMuted, VDTTileSide)
        forKey:@"iconImage"];
}

// Hero status, the enabled-rule counts on the three list links and the
// global switch icon. Saved settings only; never a live claim.
- (void)updateSummaryReloading:(BOOL)reload {
    NSDictionary *prefs = getPrefs();
    BOOL globalOn = VDTGlobalSwitchOn(prefs);
    NSUInteger total = 0;
    for (PSSpecifier *link in _ruleLinks) {
        NSUInteger count = VDTListEnabledRuleCount((VDTConfigType)[[link propertyForKey:@"vdtCountType"] unsignedIntegerValue], prefs);
        [link setProperty:@(count) forKey:@"vdtCount"];
        if (!reload) [link setProperty:@(count) forKey:@"vdtShownCount"];
        total += count;
    }
    VDTHeroStatus status = !globalOn ? VDTHeroStatusPaused : total ? VDTHeroStatusActive : VDTHeroStatusEmpty;
    [_heroSpecifier setProperty:@(status) forKey:@"heroStatus"];
    [_heroSpecifier setProperty:@(total) forKey:@"heroRuleCount"];
    [_enabledSpecifier setProperty:VDTTile(@"power", globalOn ? VDTToneAccent : VDTToneMuted, VDTTileSide) forKey:@"iconImage"];
    NSMutableArray<PSSpecifier *> *refresh = [NSMutableArray arrayWithObjects:_heroSpecifier, _enabledSpecifier, nil];
    if (_prewarmSpecifier) {
        id prewarm = prefs[@"prewarmBlockEnabled"];
        BOOL prewarmOn = !prewarm || ([prewarm respondsToSelector:@selector(boolValue)] && [prewarm boolValue]);
        [_prewarmSpecifier setProperty:VDTTile(@"moon.zzz.fill", globalOn && prewarmOn ? VDTToneAccent : VDTToneMuted, VDTTileSide) forKey:@"iconImage"];
        // The global switch also pauses the guard, so the row follows it.
        [_prewarmSpecifier setProperty:@(globalOn) forKey:@"enabled"];
        [refresh addObject:_prewarmSpecifier];
    }
    if (!reload || !self.isViewLoaded) return;
    // Like libhooker Configurator 1.5.8: never reload rows here. reloadSpecifier
    // rebuilt the switch row being toggled and the hero, so the card flashed.
    // Visible cells are updated in place with a short cross-dissolve instead.
    PSTableCell *heroCell = [self vdtVisibleCellForSpecifier:_heroSpecifier];
    if (heroCell) {
        [UIView transitionWithView:heroCell.contentView duration:0.2
            options:UIViewAnimationOptionTransitionCrossDissolve | UIViewAnimationOptionAllowUserInteraction
            animations:^{ [heroCell refreshCellContentsWithSpecifier:self->_heroSpecifier]; } completion:nil];
    }
    for (PSSpecifier *specifier in refresh) {
        if (specifier == _heroSpecifier) continue;
        PSTableCell *cell = [self vdtVisibleCellForSpecifier:specifier];
        if (!cell) continue;
        UIImage *icon = [specifier propertyForKey:@"iconImage"];
        if (icon && cell.imageView.image != icon) {
            [UIView transitionWithView:cell.imageView duration:0.2
                options:UIViewAnimationOptionTransitionCrossDissolve | UIViewAnimationOptionAllowUserInteraction
                animations:^{ cell.imageView.image = icon; } completion:nil];
        }
        id enabled = [specifier propertyForKey:@"enabled"];
        if (enabled && [cell respondsToSelector:@selector(setCellEnabled:)]) {
            BOOL on = [enabled boolValue];
            [UIView animateWithDuration:0.2 delay:0 options:UIViewAnimationOptionAllowUserInteraction
                animations:^{ [cell setCellEnabled:on]; cell.contentView.alpha = on ? 1 : 0.5; } completion:nil];
        }
    }
    // Rule counts only change on sub-pages; refresh a link only when its count moved.
    for (PSSpecifier *link in _ruleLinks) {
        NSNumber *shown = [link propertyForKey:@"vdtShownCount"];
        NSNumber *count = [link propertyForKey:@"vdtCount"];
        if (shown && [shown isEqual:count]) continue;
        [link setProperty:count forKey:@"vdtShownCount"];
        if ([_specifiers containsObject:link]) [self reloadSpecifier:link animated:NO];
    }
}

- (PSTableCell *)vdtVisibleCellForSpecifier:(PSSpecifier *)specifier {
    if (!specifier || ![_specifiers containsObject:specifier]) return nil;
    NSIndexPath *indexPath = [self indexPathForSpecifier:specifier];
    UITableViewCell *cell = indexPath ? [self.table cellForRowAtIndexPath:indexPath] : nil;
    return [cell isKindOfClass:PSTableCell.class] ? (PSTableCell *)cell : nil;
}

- (void)applyVersionToHero {
    __weak typeof(self) weakSelf = self;
    VDTLoadPackageVersion(^(NSString *version) {
        VDTRootListController *strongSelf = weakSelf;
        PSSpecifier *hero = strongSelf ? strongSelf->_heroSpecifier : nil;
        if (!hero || version.length == 0) return;
        if ([[hero propertyForKey:@"heroVersion"] isEqualToString:version]) return;
        [hero setProperty:version forKey:@"heroVersion"];
        if (strongSelf.isViewLoaded && [strongSelf->_specifiers containsObject:hero])
            [strongSelf reloadSpecifier:hero animated:NO];
    });
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    // Rules may have been created or removed on a sub-page.
    BOOL hasRules = VDTHasSavedRules();
    if (_exportSpecifier && ![[_exportSpecifier propertyForKey:@"enabled"] isEqual:@(hasRules)]) {
        [self updateExportAvailability:hasRules];
        [self reloadSpecifier:_exportSpecifier animated:NO];
    }
    [self updateSummaryReloading:YES];
}

-(void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Vedette";
    self.view.tintColor = VDTAccentColor();
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    VDTStyleTable(self.table);
    _chrome = [[VDTNavChrome alloc] initWithController:self title:@"Vedette"];
}

- (void)scrollViewDidScroll:(UIScrollView *)scrollView {
    if ([PSListController instancesRespondToSelector:_cmd]) [super scrollViewDidScroll:scrollView];
    NSIndexPath *indexPath = _heroSpecifier ? [self indexPathForSpecifier:_heroSpecifier] : nil;
    CGFloat maxY = indexPath ? CGRectGetMaxY([self.table rectForRowAtIndexPath:indexPath]) : -1;
    [_chrome updateWithScrollView:scrollView headerMaxY:maxY];
}

- (UITableViewStyle)tableViewStyle { return UITableViewStyleInsetGrouped; }

- (CGFloat)tableView:(UITableView *)tableView heightForRowAtIndexPath:(NSIndexPath *)indexPath {
    PSSpecifier *specifier = [self specifierAtIndexPath:indexPath];
    if ([[specifier propertyForKey:@"vdtHeader"] boolValue])
        return UITableViewAutomaticDimension;
    CGFloat height = [super tableView:tableView heightForRowAtIndexPath:indexPath];
    // Fixed heights get the 52 pt row minimum; automatic heights self-size.
    return height > 0 && height < VDTRowMinHeight ? VDTRowMinHeight : height;
}

- (void)reloadSpecifier:(PSSpecifier *)specifier animated:(BOOL)animated {
    [super reloadSpecifier:specifier animated:animated];
    // PSListController refreshes a visible cell in place without
    // cellForRowAtIndexPath, which resets its background: restyle the cards.
    if (!self.isViewLoaded) return;
    for (UITableViewCell *cell in self.table.visibleCells) {
        NSIndexPath *indexPath = [self.table indexPathForCell:cell];
        if (indexPath) [self decorateCell:cell atIndexPath:indexPath tableView:self.table];
    }
}

- (void)traitCollectionDidChange:(UITraitCollection *)previous {
    [super traitCollectionDidChange:previous];
    if (previous && ![previous.preferredContentSizeCategory isEqualToString:self.traitCollection.preferredContentSizeCategory]) {
        [self.table reloadData];
    }
}

- (void)decorateCell:(UITableViewCell *)cell atIndexPath:(NSIndexPath *)indexPath tableView:(UITableView *)tableView {
    VDTStyleGroupedCell(cell, tableView, indexPath);
    PSSpecifier *specifier = [self specifierAtIndexPath:indexPath];
    if ([[specifier propertyForKey:@"vdtDestructive"] boolValue])
        cell.textLabel.textColor = VDTToneColor(VDTToneDanger);
    id enabled = [specifier propertyForKey:@"enabled"];
    if (enabled && ![enabled boolValue]) cell.textLabel.textColor = VDTColorTertiary();
    NSNumber *countType = [specifier propertyForKey:@"vdtCountType"];
    if (countType) {
        NSUInteger count = [[specifier propertyForKey:@"vdtCount"] unsignedIntegerValue];
        VDTApplyChipAccessory(cell, count ? [NSString stringWithFormat:@"%lu", (unsigned long)count] : nil,
            VDTToneAccent, YES);
        if (count) cell.accessibilityValue = [NSString stringWithFormat:VDTLoc(self.class, @"%ld rules enabled"), (long)count];
    }
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    // PSListController may omit optional willDisplayCell on iOS 15.
    UITableViewCell *cell = [super tableView:tableView cellForRowAtIndexPath:indexPath];
    [self decorateCell:cell atIndexPath:indexPath tableView:tableView];
    // The prewarm row follows the global switch (dimmed like libhooker's disabled rows).
    if (_prewarmSpecifier && [self specifierAtIndexPath:indexPath] == _prewarmSpecifier) {
        id enabled = [_prewarmSpecifier propertyForKey:@"enabled"];
        cell.contentView.alpha = (!enabled || [enabled boolValue]) ? 1 : 0.5;
    }
    return cell;
}


- (void)tableView:(UITableView *)tableView willDisplayHeaderView:(UIView *)view forSection:(NSInteger)section {
    if ([PSListController instancesRespondToSelector:_cmd]) [super tableView:tableView willDisplayHeaderView:view forSection:section];
    VDTStyleSectionHeaderView(view);
}

- (void)tableView:(UITableView *)tableView willDisplayFooterView:(UIView *)view forSection:(NSInteger)section {
    if ([PSListController instancesRespondToSelector:_cmd]) [super tableView:tableView willDisplayFooterView:view forSection:section];
    VDTStyleSectionFooterView(view);
}

- (id)readPreferenceValue:(PSSpecifier*)specifier {
    return valueForKey(specifier.properties[@"key"]) ?: specifier.properties[@"default"];
}

- (void)setPreferenceValue:(id)value specifier:(PSSpecifier*)specifier {
    if (!VDTSetValueForKeyChecked(specifier.properties[@"key"], value)) {
        // Unreadable or unwritable settings are never replaced; show the
        // saved value again instead of an optimistic switch position.
        [self reloadSpecifier:specifier animated:YES];
        [self presentNoticeWithTitle:VDTLoc(self.class, @"Save failed")
            message:VDTLoc(self.class, @"The saved settings could not be read or written. Nothing was changed.")];
        VDTHaptic(UINotificationFeedbackTypeError);
        return;
    }
    [self updateSummaryReloading:YES];
}

-(void)reset{
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:VDTLoc(self.class, @"Restore default settings?")
        message:VDTLoc(self.class, @"All saved rules are removed and system defaults are requested.")
        preferredStyle:UIAlertControllerStyleAlert];

    UIAlertAction *yesAction = [UIAlertAction actionWithTitle:VDTLoc(self.class, @"Reset") style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action){
        (void)action;
        [self performReset];
    }];

    UIAlertAction *noAction = [UIAlertAction actionWithTitle:VDTLoc(self.class, @"Cancel") style:UIAlertActionStyleCancel handler:nil];

    [alert addAction:yesAction];
    [alert addAction:noAction];

    [self presentViewController:alert animated:YES completion:nil];
}

- (void)performReset {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSError *error = nil;
    [fm removeItemAtPath:PREFS_PATH_TMP error:nil];

    // Nothing saved yet is already the default state, not a failure.
    if (![fm fileExistsAtPath:PREFS_PATH]) {
        VDTPostPrefsChanged();
        [self finishReset];
        return;
    }

    // The CPU restore pass works from this snapshot of the old rules.
    VDTEnsureDataDirectory(VDT_BACKUP_DIRECTORY);
    if (![fm copyItemAtPath:PREFS_PATH toPath:PREFS_PATH_TMP error:&error]) {
        [self presentNoticeWithTitle:VDTLoc(self.class, @"Reset failed") message:error.localizedDescription];
        VDTHaptic(UINotificationFeedbackTypeError);
        return;
    }

    // Replace the rules with an explicit EMPTY configuration instead of
    // deleting the file. A missing file is "settings unavailable" to the
    // memory/reclaim runtime, which then may not revoke its own overrides;
    // a readable empty file is an authoritative "no rules" and restores them.
    // It also keeps the legacy-rule migration from ever running again.
    if (!VDTWritePreferences(@{})) {
        [fm removeItemAtPath:PREFS_PATH_TMP error:nil];
        [self presentNoticeWithTitle:VDTLoc(self.class, @"Reset failed")
            message:VDTLoc(self.class, @"The current rules were not changed.")];
        VDTHaptic(UINotificationFeedbackTypeError);
        return;
    }
    // VDTWritePreferences already posted the change notification.
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), (CFStringRef)RESTORE_ALL_MONITORS_NN, NULL, NULL, YES);
    [self finishReset];
}

- (void)finishReset {
    [self reloadSpecifiers];
    VDTHaptic(UINotificationFeedbackTypeSuccess);
    UIAccessibilityPostNotification(UIAccessibilityAnnouncementNotification,
        VDTLoc(self.class, @"Rules reset. System defaults were requested."));
}

#pragma mark - Backup

// Alert titles state the outcome or question itself, never just the app name.
- (void)presentNoticeWithTitle:(NSString *)title message:(NSString *)message {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title message:message.length ? message : nil preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:VDTLoc(self.class, @"OK") style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)anchorPopover:(UIViewController *)controller toSpecifier:(PSSpecifier *)specifier {
    UIPopoverPresentationController *popover = controller.popoverPresentationController;
    if (!popover) return;
    NSIndexPath *indexPath = specifier ? [self indexPathForSpecifier:specifier] : nil;
    UITableViewCell *cell = indexPath ? [self.table cellForRowAtIndexPath:indexPath] : nil;
    popover.sourceView = cell ?: self.view;
    popover.sourceRect = cell ? cell.bounds : CGRectMake(CGRectGetMidX(self.view.bounds), CGRectGetMidY(self.view.bounds), 1, 1);
}

- (void)exportRules:(PSSpecifier *)specifier {
    id rules = [NSDictionary dictionaryWithContentsOfFile:PREFS_PATH];
    if (![rules isKindOfClass:[NSDictionary class]] || [rules count] == 0) {
        [self presentNoticeWithTitle:VDTLoc(self.class, @"Nothing to export") message:VDTLoc(self.class, @"There are no saved rules to export yet.")];
        return;
    }
    NSDateFormatter *formatter = [NSDateFormatter new];
    formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    formatter.dateFormat = @"yyyyMMdd-HHmm";
    NSString *name = [NSString stringWithFormat:@"Vedette-rules-%@.plist", [formatter stringFromDate:[NSDate date]]];
    NSURL *url = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:name]];
    NSError *error = nil;
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:rules format:NSPropertyListXMLFormat_v1_0 options:0 error:&error];
    if (!data || ![data writeToURL:url options:NSDataWritingAtomic error:&error]) {
        [self presentNoticeWithTitle:VDTLoc(self.class, @"Export failed") message:error.localizedDescription];
        VDTHaptic(UINotificationFeedbackTypeError);
        return;
    }
    UIActivityViewController *share = [[UIActivityViewController alloc] initWithActivityItems:@[url] applicationActivities:nil];
    share.completionWithItemsHandler = ^(UIActivityType type, BOOL completed, NSArray *items, NSError *shareError) {
        (void)type; (void)items; (void)shareError;
        [[NSFileManager defaultManager] removeItemAtURL:url error:nil];
        if (completed) VDTHaptic(UINotificationFeedbackTypeSuccess);
    };
    [self anchorPopover:share toSpecifier:specifier];
    [self presentViewController:share animated:YES completion:nil];
}

- (void)importRules:(PSSpecifier *)specifier {
    (void)specifier;
    UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[UTTypePropertyList] asCopy:YES];
    picker.delegate = self;
    picker.allowsMultipleSelection = NO;
    [self presentViewController:picker animated:YES completion:nil];
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    (void)controller;
    NSURL *url = urls.firstObject;
    if (!url) return;
    BOOL scoped = [url startAccessingSecurityScopedResource];
    NSNumber *size = nil;
    [url getResourceValue:&size forKey:NSURLFileSizeKey error:nil];
    NSData *data = (size && size.unsignedLongLongValue <= VDT_RULES_IMPORT_LIMIT) ?
        [NSData dataWithContentsOfURL:url options:0 error:nil] : nil;
    if (scoped) [url stopAccessingSecurityScopedResource];
    id rules = (data.length > 0 && data.length <= VDT_RULES_IMPORT_LIMIT) ?
        [NSPropertyListSerialization propertyListWithData:data options:NSPropertyListImmutable format:NULL error:nil] : nil;
    if (!VDTLooksLikeVedetteRules(rules)) {
        [self presentNoticeWithTitle:VDTLoc(self.class, @"Can't import this file") message:VDTLoc(self.class, @"This file is not a Vedette rules backup.")];
        VDTHaptic(UINotificationFeedbackTypeError);
        return;
    }
    NSDictionary *normalized = VDTNormalizedImportedRules(rules);
    UIAlertController *confirm = [UIAlertController alertControllerWithTitle:VDTLoc(self.class, @"Replace current rules?")
        message:VDTLoc(self.class, @"Your current rules are kept as a backup.")
        preferredStyle:UIAlertControllerStyleAlert];
    [confirm addAction:[UIAlertAction actionWithTitle:VDTLoc(self.class, @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [confirm addAction:[UIAlertAction actionWithTitle:VDTLoc(self.class, @"Import") style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
        (void)action;
        [self applyImportedRules:normalized];
    }]];
    [self presentViewController:confirm animated:YES completion:nil];
}

- (void)applyImportedRules:(NSDictionary *)rules {
    NSFileManager *fm = [NSFileManager defaultManager];
    if ([fm fileExistsAtPath:PREFS_PATH]) {
        NSString *previous = [PREFS_PATH.stringByDeletingPathExtension stringByAppendingString:@".before-import.plist"];
        [fm removeItemAtPath:previous error:nil];
        // The promise is "your current rules are kept as a backup": never
        // overwrite them unless that backup actually exists.
        if (![fm copyItemAtPath:PREFS_PATH toPath:previous error:nil]) {
            [self presentNoticeWithTitle:VDTLoc(self.class, @"Import failed") message:VDTLoc(self.class, @"The current rules were not changed.")];
            VDTHaptic(UINotificationFeedbackTypeError);
            return;
        }
    }
    // Checked binary write: refuses anything larger than the runtime bound
    // and posts the change notification only after the write succeeded.
    if (!VDTWritePreferences(rules)) {
        [self presentNoticeWithTitle:VDTLoc(self.class, @"Import failed") message:VDTLoc(self.class, @"The current rules were not changed.")];
        VDTHaptic(UINotificationFeedbackTypeError);
        return;
    }
    // runningboardd reloads and retires targets whose rules disappeared.
    // Success needs no OK alert: a haptic and the refreshed list confirm it.
    VDTHaptic(UINotificationFeedbackTypeSuccess);
    UIAccessibilityPostNotification(UIAccessibilityAnnouncementNotification, VDTLoc(self.class, @"Rules imported."));
    [self reloadSpecifiers];
}
@end
