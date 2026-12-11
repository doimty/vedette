// Copyright (c) 2026 Vedette contributors. SPDX-License-Identifier: GPL-3.0-only
#import "VDTCheckDetailsController.h"
#import "VDTCheckFieldCell.h"
#import "VDTCheckSummaryCell.h"
#import "VDTCheckResultReader.h"
#import "VDTCheckPresentation.h"
#import "VDTLocalization.h"
#import "VDTNavChrome.h"
#import "VDTStyle.h"

@interface PSListController (VDTCheckIndexPath)
- (NSIndexPath *)indexPathForSpecifier:(PSSpecifier *)specifier;
@end

static NSString *VDTCheckSectionTitle(Class owner, NSString *identifier) {
    NSDictionary *keys = @{@"result": @"Check result", @"check": @"Check summary",
        @"history": @"Check history", @"identity": @"Evidence and process",
        @"execution": @"Execution and readback", @"coverage": @"Coverage and diagnostics"};
    return VDTLoc(owner, keys[identifier] ?: @"Check details");
}

@interface VDTCheckDetailsController () {
    NSArray<PSSpecifier *> *_fieldRows;
    PSSpecifier *_summaryRow;
    BOOL _ignoresNicePending;
    VDTNavChrome *_chrome;
}
- (BOOL)showsDiagnostics;
- (void)refreshDisplay;
@end

@implementation VDTCheckDetailsController
- (BOOL)showsDiagnostics { return NO; }
- (UITableViewStyle)tableViewStyle { return UITableViewStyleInsetGrouped; }
- (NSDictionary *)checkContext {
    id incoming = [self.specifier propertyForKey:@"vdtCheckContext"];
    if (![incoming isKindOfClass:NSDictionary.class]) return @{};
    NSMutableDictionary *context = [incoming mutableCopy];
    // Pending belongs to the primary view's transient retry display, not to a
    // saved receipt. Do not mutate the presenting link's cached context.
    if (_ignoresNicePending) context[@"nicePending"] = @NO;
    return [context copy];
}
- (NSArray<NSDictionary *> *)loadModels {
    NSDictionary *context = [self checkContext];
    BOOL pending = [context[@"nicePending"] boolValue];
    return VDTReadCheckResultModels(context, pending,
        ^NSString *(NSString *key) { return VDTLoc(self.class, key); });
}
- (NSUInteger)selectedIndexForModels:(NSArray *)models {
    id value = [self.specifier propertyForKey:@"vdtCheckIndex"];
    if (![value isKindOfClass:NSNumber.class]) return NSNotFound;
    NSInteger index = [value integerValue];
    if (index < 0 || (NSUInteger)index >= models.count || [value doubleValue] != (double)index) return NSNotFound;
    return (NSUInteger)index; // An invalid link never falls back to another mechanism.
}
- (NSDictionary *)selectedModel:(NSArray *)models {
    NSUInteger index = [self selectedIndexForModels:models];
    NSDictionary *model = index == NSNotFound ? nil : models[index];
    if (model && index == 0 && [[self checkContext][@"nicePending"] boolValue]) {
        NSMutableDictionary *busy = [model mutableCopy];
        busy[@"compactBusy"] = @YES;
        model = [busy copy];
    }
    return model;
}
- (NSString *)checkSymbol {
    NSString *symbol = [self.specifier propertyForKey:@"vdtCheckSymbol"];
    return [symbol isKindOfClass:NSString.class] && symbol.length ? symbol : @"checkmark.seal";
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = self.specifier.name.length ? self.specifier.name : VDTLoc(self.class, @"Check details");
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    self.view.tintColor = VDTAccentColor();
    VDTStyleTable(self.table);
    // Refresh rereads saved receipts only; there is no edit shortcut here.
    self.navigationItem.rightBarButtonItem = [VDTCircleButton barItemWithSymbol:@"arrow.clockwise"
        accessibilityLabel:VDTLoc(self.class, @"Refresh display") target:self action:@selector(refreshDisplay)];
    if (![self showsDiagnostics]) _chrome = [[VDTNavChrome alloc] initWithController:self title:self.title];
}
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self refreshDisplay]; // Re-read saved files, never replace live specifier objects.
}
- (void)scrollViewDidScroll:(UIScrollView *)scrollView {
    if ([PSListController instancesRespondToSelector:_cmd]) [super scrollViewDidScroll:scrollView];
    if (!_chrome) return;
    NSIndexPath *indexPath = _summaryRow ? [self indexPathForSpecifier:_summaryRow] : nil;
    // The summary card carries the name; the small title takes over once its
    // heading row has scrolled under the bar.
    CGFloat maxY = indexPath ? CGRectGetMinY([self.table rectForRowAtIndexPath:indexPath]) + 60 : -1;
    [_chrome updateWithScrollView:scrollView headerMaxY:maxY];
}
- (void)updateTitleForModel:(NSDictionary *)model {
    NSString *title = [model[@"title"] isKindOfClass:NSString.class] ? model[@"title"] : nil;
    if (!title.length) title = VDTLoc(self.class, @"Check details");
    if ([self showsDiagnostics]) title = VDTLoc(self.class, @"Diagnostic details");
    self.title = title;
    [_chrome setTitle:title];
}
- (NSArray *)specifiers {
    if (!_specifiers) {
        NSArray *models = [self loadModels];
        NSUInteger index = [self selectedIndexForModels:models];
        NSDictionary *model = [self selectedModel:models];
        NSMutableArray *rows = [NSMutableArray array], *fields = [NSMutableArray array];
        if (![self showsDiagnostics]) {
            // Summary card: state chip, saved target and last readback.
            [rows addObject:[PSSpecifier emptyGroupSpecifier]];
            _summaryRow = VDTCheckSummarySpecifier(model, [self checkSymbol]);
            [rows addObject:_summaryRow];
            [rows addObject:[PSSpecifier emptyGroupSpecifier]];
            PSSpecifier *diagnostics = [PSSpecifier preferenceSpecifierNamed:VDTLoc(self.class, @"Diagnostic details")
                target:nil set:nil get:nil detail:VDTCheckDiagnosticsController.class cell:PSLinkCell edit:nil];
            for (NSString *key in @[@"vdtCheckContext", @"vdtCheckIndex", @"vdtCheckSymbol"]) {
                id value = [self.specifier propertyForKey:key];
                if (value) [diagnostics setProperty:value forKey:key];
            }
            [diagnostics setProperty:VDTTile(@"list.bullet.rectangle", VDTToneAccent, VDTTileSide) forKey:@"iconImage"];
            [rows addObject:diagnostics];
        } else {
            for (NSDictionary *section in VDTCheckPresentationSections(model, YES)) {
                NSString *sectionID = section[@"id"];
                PSSpecifier *header = [PSSpecifier preferenceSpecifierNamed:VDTCheckSectionTitle(self.class, sectionID)
                    target:nil set:nil get:nil detail:nil cell:PSGroupCell edit:nil];
                [rows addObject:header];
                for (NSDictionary *field in section[@"fields"]) {
                    PSSpecifier *row = VDTCheckFieldSpecifier(field);
                    [row setProperty:@(index) forKey:@"vdtCheckIndex"];
                    [row setProperty:field[@"id"] forKey:@"vdtCheckFieldID"];
                    [fields addObject:row]; [rows addObject:row];
                }
            }
            if (!fields.count) {
                PSSpecifier *empty = [PSSpecifier emptyGroupSpecifier];
                [empty setProperty:VDTLoc(self.class, @"Not recorded") forKey:@"footerText"];
                [rows addObject:empty];
            }
        }
        _fieldRows = [fields copy]; _specifiers = [rows copy];
        [self updateTitleForModel:model];
    }
    return _specifiers;
}
- (void)refreshDisplay {
    // Read saved files only. Clearing this local presentation flag neither
    // requests a retry nor changes the primary view's current pending state.
    _ignoresNicePending = YES;
    NSArray *models = [self loadModels];
    if (!_specifiers) return;
    NSDictionary *model = [self selectedModel:models];
    [self updateTitleForModel:model];
    if (_summaryRow) {
        [_summaryRow setProperty:[model copy] ?: @{} forKey:@"vdtCheckModel"];
        if (self.isViewLoaded) [self reloadSpecifier:_summaryRow animated:NO];
    }
    NSArray *visibleFields = VDTCheckPresentationFields(model, YES);
    for (PSSpecifier *row in _fieldRows) {
        NSString *identifier = [row propertyForKey:@"vdtCheckFieldID"];
        NSDictionary *previous = [row propertyForKey:@"vdtCheckField"];
        NSDictionary *updated = @{@"id": identifier ?: @"", @"label": previous[@"label"] ?: @"",
            @"value": VDTLoc(self.class, @"Not recorded"), @"tone": @"plain"};
        for (NSDictionary *field in visibleFields) {
            if (![field[@"id"] isEqual:identifier]) continue;
            updated = field;
            break;
        }
        // Preserve every cached specifier. If a field is absent, replace its
        // value with unknown rather than retaining stale evidence on screen.
        [row setProperty:updated forKey:@"vdtCheckField"];
        if (self.isViewLoaded) [self reloadSpecifier:row animated:NO];
    }
}
- (CGFloat)tableView:(UITableView *)tableView heightForRowAtIndexPath:(NSIndexPath *)indexPath {
    PSSpecifier *specifier = [self specifierAtIndexPath:indexPath];
    if ([[specifier propertyForKey:@"vdtCheckFieldRow"] boolValue] || [[specifier propertyForKey:@"vdtHeader"] boolValue])
        return UITableViewAutomaticDimension;
    CGFloat height = [super tableView:tableView heightForRowAtIndexPath:indexPath];
    return height > 0 && height < VDTRowMinHeight ? VDTRowMinHeight : height;
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [super tableView:tableView cellForRowAtIndexPath:indexPath];
    VDTStyleGroupedCell(cell, tableView, indexPath);
    return cell;
}
VDT_STYLED_TABLE_HOOKS(VDTCheckDetailsController)
- (void)traitCollectionDidChange:(UITraitCollection *)previous {
    [super traitCollectionDidChange:previous];
    if (previous && ![previous.preferredContentSizeCategory isEqual:self.traitCollection.preferredContentSizeCategory])
        [self.table reloadData];
}
@end
@implementation VDTCheckDiagnosticsController
- (BOOL)showsDiagnostics { return YES; }
@end
