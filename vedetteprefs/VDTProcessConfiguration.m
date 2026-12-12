//  Copyright (c) 2021 udevs
//
//  This file is subject to the terms and conditions defined in
//  file 'LICENSE', which is part of this source code package.

#import "VDTProcessConfiguration.h"
#import "VDTSliderCell.h"
#import "../VDTJetsamPolicy.h"
#include <sys/sysctl.h>
#include <stdlib.h>
#import "VDTApplicationListSubcontrollerController.h"
#import "../VDTShared.h"
#import "VDTPrefsStore.h"
#import "../VDTResourceShared.h"
#import "../VDTNiceShared.h"
#import "ChoicyPreferences/CHPDaemonListController.h"
#import "VDTLocalization.h"
#import "VDTStyle.h"
#import "VDTChipView.h"
#import "VDTNavChrome.h"
#import "VDTHeaderCell.h"
#import "VDTActionListController.h"
#import "VDTNicePreferences.h"
#import "VDTCheckResultsPreferences.h"
#import "VDTExtensionListController.h"
#import <CoreFoundation/CoreFoundation.h>
#import <QuartzCore/QuartzCore.h>
#include <stdint.h>
#include <string.h>

// BEGIN resource rule input validation (also executed by the Foundation fixture).
static BOOL VDTResourceRuleFieldIsValid(id key, id section) {
    if (![key isKindOfClass:NSString.class] || ![section isKindOfClass:NSString.class]) return NO;
    BOOL memory = [section isEqualToString:@"memoryRules"];
    BOOL jetsam = [section isEqualToString:@"jetsamRules"];
    return ((memory || jetsam) && [key isEqualToString:@"enabled"])
        || (memory && ([key isEqualToString:@"active"] || [key isEqualToString:@"inactive"]))
        || (jetsam && [key isEqualToString:@"priority"]);
}

// Complete ASCII integer, with overflow checked BEFORE multiplication/addition.
// No trimming, intValue coercion, floating-point NSNumber, or Boolean-as-integer.
static NSNumber *VDTResourceRuleInteger(id value, int32_t minimum) {
    NSString *text = nil;
    if ([value isKindOfClass:NSString.class]) {
        text = value;
    } else if ([value isKindOfClass:NSNumber.class]) {
        if (CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID()) return nil;
        const char *type = [value objCType];
        if (!type || strlen(type) != 1 || !strchr("cCsSiIlLqQ", type[0])) return nil;
        text = [value stringValue];
    } else {
        return nil;
    }
    if (text.length == 0) return nil;
    NSUInteger index = 0;
    unichar first = [text characterAtIndex:0];
    BOOL negative = first == '-';
    // A non-negative domain never accepts a sign that could wrap the limit
    // below (-(int64)minimum would become 2^64 - 1 for minimum >= 0).
    if (negative && minimum >= 0) return nil;
    if (negative || first == '+') index++;
    if (index == text.length) return nil;
    uint64_t magnitude = 0;
    uint64_t limit = negative ? (uint64_t)(-(int64_t)minimum) : (uint64_t)INT32_MAX;
    for (; index < text.length; index++) {
        unichar character = [text characterAtIndex:index];
        if (character < '0' || character > '9') return nil;
        uint64_t digit = character - '0';
        if (digit > limit || magnitude > (limit - digit) / 10) return nil;
        magnitude = magnitude * 10 + digit;
    }
    int64_t parsed = negative ? -(int64_t)magnitude : (int64_t)magnitude;
    if (parsed < minimum || parsed > INT32_MAX) return nil;
    return @((NSInteger)parsed);
}

static NSNumber *VDTResourceRuleInput(id value, id key, id section) {
    if (!VDTResourceRuleFieldIsValid(key, section)) return nil;
    if ([key isEqualToString:@"enabled"]) {
        if (![value isKindOfClass:NSNumber.class]
            || CFGetTypeID((__bridge CFTypeRef)value) != CFBooleanGetTypeID()) return nil;
        return @([value boolValue]);
    }
    // Keep the advanced Jetsam raw int32 save domain. Version-specific band
    // validity remains in VDTJetsamPolicy; saving is NOT applying or remapping.
    int32_t minimum = [section isEqualToString:@"memoryRules"] ? -1 : INT32_MIN;
    return VDTResourceRuleInteger(value, minimum);
}
// END resource rule input validation.

static BOOL VDTStrictSwitchOn(id value) {
    return [value isKindOfClass:NSNumber.class] && CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID()
        && [value boolValue];
}

static BOOL VDTLegacySwitchOn(id value) {
    return ([value isKindOfClass:NSNumber.class] || [value isKindOfClass:NSString.class]) && [value boolValue];
}

// Implemented privately by Preferences; declared in categories on the
// superclasses so the compiler does not expect this file to define them.
@interface PSListController (VDTPrivateDisclosure)
- (void)insertContiguousSpecifiers:(NSArray *)specifiers afterSpecifier:(PSSpecifier *)specifier animated:(BOOL)animated;
- (void)removeContiguousSpecifiers:(NSArray *)specifiers animated:(BOOL)animated;
- (NSIndexPath *)indexPathForSpecifier:(PSSpecifier *)specifier;
@end

@interface PSViewController (VDTPrivatePush)
- (void)pushController:(PSViewController *)controller animate:(BOOL)animated;
@end

@interface PSSpecifier (VDTPrivateGetter)
- (id)performGetter;
@end

// One help topic as a card: title (card title) and body (13 pt secondary).
@interface VDTHelpTopicCell : PSTableCell
@end

@implementation VDTHelpTopicCell {
    UILabel *_title;
    UILabel *_body;
}
- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)identifier specifier:(PSSpecifier *)specifier {
    self = [super initWithStyle:style reuseIdentifier:identifier specifier:specifier];
    if (!self) return nil;
    self.selectionStyle = UITableViewCellSelectionStyleNone;
    self.textLabel.hidden = YES;
    self.detailTextLabel.hidden = YES;
    _title = [UILabel new];
    _title.font = VDTFont(VDTTextCardTitle);
    _title.textColor = VDTColorText();
    _title.numberOfLines = 0;
    _title.adjustsFontForContentSizeCategory = YES;
    _title.accessibilityTraits = UIAccessibilityTraitHeader;
    _body = [UILabel new];
    _body.font = VDTFont(VDTTextFooter);
    _body.textColor = VDTColorSecondary();
    _body.numberOfLines = 0;
    _body.adjustsFontForContentSizeCategory = YES;
    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[_title, _body]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 6;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [self.contentView addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [stack.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:16],
        [stack.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-16],
        [stack.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:16],
        [stack.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-16]
    ]];
    [self updateTopic:specifier];
    return self;
}
- (void)updateTopic:(PSSpecifier *)specifier {
    _title.text = [specifier propertyForKey:@"vdtTopicTitle"];
    _body.text = [specifier propertyForKey:@"vdtTopicBody"];
}
- (void)refreshCellContentsWithSpecifier:(PSSpecifier *)specifier {
    [super refreshCellContentsWithSpecifier:specifier];
    [self updateTopic:specifier];
}
@end

// Full explanations moved out of the rule page footers. Read-only text.
@interface VDTRuleHelpController : PSListController
@property (nonatomic) VDTConfigType vdtConfigurationType;
@end

@implementation VDTRuleHelpController
- (UITableViewStyle)tableViewStyle { return UITableViewStyleInsetGrouped; }

// Mutable return type: keeps the owner page's specifiers method the only NSArray one here.
- (NSMutableArray *)specifiers {
    if (!_specifiers) {
        NSMutableArray *items = [NSMutableArray array];
        NSMutableArray *topics = [NSMutableArray arrayWithArray:@[
            @[VDTLoc(self.class, @"Rule"), VDTLoc(self.class, @"Enable this saved rule and pin it in the process list. The global switch and valid parameters are also required.")],
            @[VDTLoc(self.class, @"Action"), VDTLoc(self.class, @"Terminate ends the process when its CPU limit is exceeded. Throttle limits CPU time; setting it too low can cause timeouts.")],
            @[VDTLoc(self.class, @"Limits"), VDTLoc(self.class, @"Terminate: 1–100%. Throttle: 1–255%. The interval must be a positive number of seconds and is used only by Terminate. Invalid or empty values disable enforcement.")],
            @[VDTLoc(self.class, @"Scheduling priority (nice)"), VDTLoc(self.class, @"Nice is independent of CPU limits. Turning this switch off restores the captured original value, not necessarily 0. Lower values have higher priority.")],
        ]];
        if (self.vdtConfigurationType == VDTConfigTypeExtension) {
            [topics addObject:@[VDTLoc(self.class, @"Follow containing app CPU"), VDTLoc(self.class, @"Without its own CPU fields, this extension follows its app's CPU rule. Saving CPU settings creates a CPU override; a disabled CPU override removes Vedette CPU limits. Nice and resource rules stay independent.")]];
            [topics addObject:@[VDTLoc(self.class, @"Follow containing app nice"), VDTLoc(self.class, @"Without its own nice fields, this extension follows its app's nice rule. Saving a switch or value creates an independent nice rule; CPU and resource rules are unchanged.")]];
        }
        [topics addObject:@[VDTLoc(self.class, @"Memory"), VDTLoc(self.class, @"Saved memory rules apply when this switch is on. 0 restores the recorded value; -1 on both sides removes the per-process limit; positive pairs are hard MiB limits. Mixed modes are not supported.")]];
        [topics addObject:@[VDTLoc(self.class, @"Reclaim priority"), VDTLoc(self.class, @"Saved reclaim-priority rules apply when this switch is on. 0 = idle; disabling restores recorded values. Reserved and special bands are not applied. Observed effective priority may differ. High priority does not prevent memory-limit termination.")]];
        for (NSArray *topic in topics) {
            [items addObject:[PSSpecifier emptyGroupSpecifier]];
            PSSpecifier *card = [PSSpecifier preferenceSpecifierNamed:topic[0] target:nil set:nil get:nil
                detail:nil cell:PSStaticTextCell edit:nil];
            [card setProperty:VDTHelpTopicCell.class forKey:@"cellClass"];
            [card setProperty:topic[0] forKey:@"vdtTopicTitle"];
            [card setProperty:topic[1] forKey:@"vdtTopicBody"];
            [card setProperty:@YES forKey:@"vdtAutoHeight"];
            [items addObject:card];
        }
        _specifiers = items;
    }
    return _specifiers;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = VDTLoc(self.class, @"About these settings");
    self.view.tintColor = VDTAccentColor();
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    VDTStyleTable(self.table);
}

- (CGFloat)tableView:(UITableView *)tableView heightForRowAtIndexPath:(NSIndexPath *)indexPath {
    if ([[[self specifierAtIndexPath:indexPath] propertyForKey:@"vdtAutoHeight"] boolValue])
        return UITableViewAutomaticDimension;
    return [super tableView:tableView heightForRowAtIndexPath:indexPath];
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [super tableView:tableView cellForRowAtIndexPath:indexPath];
    VDTStyleGroupedCell(cell, tableView, indexPath);
    return cell;
}

VDT_STYLED_TABLE_HOOKS(VDTRuleHelpController)
@end

@interface VDTProcessConfiguration () {
    PSSpecifier *_headerSpecifier;
    PSSpecifier *_policySpecifier;
    PSSpecifier *_percentageSpecifier;
    VDTNavChrome *_chrome;
}
@end

@implementation VDTProcessConfiguration

- (BOOL)vdtIsAdvancedPage {
    return [[[self specifier] propertyForKey:@"vdtAdvancedPage"] boolValue];
}

- (NSString *)vdtDisplayName {
    NSString *name = self.specifier.name;
    return name.length ? name : ([self validIdentifier] ?: @"");
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = [self vdtIsAdvancedPage] ? VDTLoc(self.class, @"Advanced") : VDTLoc(self.class, @"Process rule");
    self.view.tintColor = VDTAccentColor();
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    VDTStyleTable(self.table);
    self.navigationItem.rightBarButtonItem = [VDTCircleButton barItemWithSymbol:@"info"
        accessibilityLabel:VDTLoc(self.class, @"About these settings") target:self action:@selector(vdtShowHelp)];
    // The process name fades in once the centred header has scrolled away.
    if (![self vdtIsAdvancedPage]) _chrome = [[VDTNavChrome alloc] initWithController:self title:[self vdtDisplayName]];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [_checkResults refreshDisplay];
    // The Advanced sub-page may have changed the summary shown on its link.
    if (_advancedLinkSpecifier && [_specifiers containsObject:_advancedLinkSpecifier])
        [self reloadSpecifier:_advancedLinkSpecifier animated:NO];
    [self vdtRefreshHeader];
}

- (void)scrollViewDidScroll:(UIScrollView *)scrollView {
    if ([PSListController instancesRespondToSelector:_cmd]) [super scrollViewDidScroll:scrollView];
    if (!_chrome) return;
    NSIndexPath *indexPath = _headerSpecifier ? [self indexPathForSpecifier:_headerSpecifier] : nil;
    CGFloat maxY = indexPath ? CGRectGetMaxY([self.table rectForRowAtIndexPath:indexPath]) : -1;
    [_chrome updateWithScrollView:scrollView headerMaxY:maxY];
}

- (void)vdtShowHelp {
    VDTRuleHelpController *help = [VDTRuleHelpController new];
    help.vdtConfigurationType = [self configurationType];
    [self pushController:help animate:YES];
}

- (UITableViewStyle)tableViewStyle { return UITableViewStyleInsetGrouped; }

- (CGFloat)tableView:(UITableView *)tableView heightForRowAtIndexPath:(NSIndexPath *)indexPath {
    PSSpecifier *specifier = [self specifierAtIndexPath:indexPath];
    if ([[specifier propertyForKey:@"vdtHeader"] boolValue] ||
        [[specifier propertyForKey:@"vdtCheckResult"] boolValue])
        return UITableViewAutomaticDimension;
    if ([[specifier propertyForKey:@"vdtSlider"] boolValue]) return VDTSliderRowHeight;
    CGFloat height = [super tableView:tableView heightForRowAtIndexPath:indexPath];
    return height > 0 && height < VDTRowMinHeight ? VDTRowMinHeight : height;
}

- (void)traitCollectionDidChange:(UITraitCollection *)previous {
    [super traitCollectionDidChange:previous];
    if (previous && ![previous.preferredContentSizeCategory isEqualToString:self.traitCollection.preferredContentSizeCategory]) {
        [self.table reloadData];
    }
}

static UITextField *VDTFindTextField(UIView *view) {
    if ([view isKindOfClass:UITextField.class]) return (UITextField *)view;
    for (UIView *child in view.subviews) {
        UITextField *field = VDTFindTextField(child);
        if (field) return field;
    }
    return nil;
}

// Memory + reclaim summary for the Advanced link: a chip, never plain text.
- (void)vdtApplyAdvancedChipToCell:(UITableViewCell *)cell {
    BOOL memory = VDTStrictSwitchOn(valueForProcessResourceRuleKey([self validIdentifier], @"enabled", @NO,
        [self configurationType], @"memoryRules"));
    BOOL reclaim = VDTStrictSwitchOn(valueForProcessResourceRuleKey([self validIdentifier], @"enabled", @NO,
        [self configurationType], @"jetsamRules"));
    NSString *text = memory && reclaim ? VDTLoc(self.class, @"Memory · Reclaim")
        : memory ? VDTLoc(self.class, @"Memory") : reclaim ? VDTLoc(self.class, @"Reclaim short") : VDTLoc(self.class, @"Off");
    VDTApplyChipAccessory(cell, text, (memory || reclaim) ? VDTToneAccent : VDTToneNeutral, YES);
}

- (void)vdtDecorateCell:(UITableViewCell *)cell atIndexPath:(NSIndexPath *)indexPath tableView:(UITableView *)tableView {
    VDTStyleGroupedCell(cell, tableView, indexPath);
    PSSpecifier *specifier = [self specifierAtIndexPath:indexPath];
    id enabled = [specifier propertyForKey:@"enabled"];
    BOOL active = !enabled || [enabled boolValue];
    // Follow-app buttons remove a saved override: danger while available,
    // tertiary text with a muted tile when there is nothing to remove.
    if ([[specifier propertyForKey:@"vdtDestructive"] boolValue]) {
        UIImage *tile = VDTTile(@"arrow.uturn.backward", active ? VDTToneDanger : VDTToneMuted, VDTTileSide);
        [specifier setProperty:tile forKey:@"iconImage"];
        cell.imageView.image = tile;
        cell.textLabel.textColor = active ? VDTToneColor(VDTToneDanger) : VDTColorTertiary();
    } else if (!active) {
        cell.textLabel.textColor = VDTColorTertiary();
    }
    if (specifier == _advancedLinkSpecifier) [self vdtApplyAdvancedChipToCell:cell];
    if (specifier.cellType == PSEditTextCell) {
        // Values sit on the right like Settings, followed by their unit.
        UITextField *field = VDTFindTextField(cell.contentView);
        NSString *unit = [specifier propertyForKey:@"vdtUnit"];
        field.textAlignment = NSTextAlignmentRight;
        field.font = VDTFont(VDTTextInput);
        field.adjustsFontForContentSizeCategory = YES;
        field.textColor = active ? VDTColorText() : VDTColorTertiary();
        if (unit.length) {
            UILabel *suffix = [field.rightView isKindOfClass:UILabel.class] ? (UILabel *)field.rightView : [UILabel new];
            suffix.text = [@" " stringByAppendingString:unit];
            suffix.font = VDTFont(VDTTextRowValue);
            suffix.adjustsFontForContentSizeCategory = YES;
            suffix.textColor = VDTColorSecondary();
            [suffix sizeToFit];
            field.rightView = suffix;
            field.rightViewMode = UITextFieldViewModeAlways;
        } else {
            field.rightView = nil;
        }
    }
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    // PSListController may omit optional willDisplayCell on iOS 15.
    UITableViewCell *cell = [super tableView:tableView cellForRowAtIndexPath:indexPath];
    [self vdtDecorateCell:cell atIndexPath:indexPath tableView:tableView];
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

// Progressive disclosure: a switch carries the parameter rows it governs in
// "vdtDisclosureRows"; they are shown only while the saved switch is on.
- (BOOL)vdtToggleIsOn:(PSSpecifier *)toggle {
    id value = [toggle performGetter];
    return ([value isKindOfClass:NSNumber.class] || [value isKindOfClass:NSString.class]) && [value boolValue];
}

- (void)vdtHideDisabledParameterRows:(NSMutableArray *)specifiers {
    // No folding (Dome, 2026-12-12): parameter rows always stay visible;
    // only mark them as child rows for indentation.
    for (PSSpecifier *toggle in [specifiers copy]) {
        NSArray *rows = [toggle propertyForKey:@"vdtDisclosureRows"];
        for (PSSpecifier *row in rows) [row setProperty:@YES forKey:@"vdtChildRow"];
    }
}

- (void)vdtSyncDisclosureForToggle:(PSSpecifier *)toggle {
    // Rows never fold; a toggle change only needs the cards restyled.
    (void)toggle;
    [self vdtRedecorateVisibleCells];
}

- (void)vdtRedecorateVisibleCells {
    if (!self.isViewLoaded) return;
    for (UITableViewCell *cell in self.table.visibleCells) {
        NSIndexPath *indexPath = [self.table indexPathForCell:cell];
        if (indexPath) [self vdtDecorateCell:cell atIndexPath:indexPath tableView:self.table];
    }
}

- (void)reloadSpecifier:(PSSpecifier *)specifier animated:(BOOL)animated {
    [super reloadSpecifier:specifier animated:animated];
    // PSListController refreshes a visible cell in place without
    // cellForRowAtIndexPath, which resets its background: restyle the cards.
    [self vdtRedecorateVisibleCells];
    // Every save path rereads its switch through here, including failures.
    [self vdtSyncDisclosureForToggle:specifier];
}


-(void)presentConsentPromptForProcess:(NSString *)process block:(void (^)(void))understoodBlock{
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:VDTLoc(self.class, @"Essential process") message:[NSString stringWithFormat:VDTLoc(self.class, @"%@ is one of the essential processes for iOS to function properly, if it were to be throttled or terminated, your system might crash. Proceed?"), process] preferredStyle:UIAlertControllerStyleAlert];
    UIAlertAction *yesAction = [UIAlertAction actionWithTitle:VDTLoc(self.class, @"I Understand") style:UIAlertActionStyleDefault handler:^(UIAlertAction *action){
        (void)action;
        understoodBlock();
    }];

    UIAlertAction *noAction = [UIAlertAction actionWithTitle:VDTLoc(self.class, @"Cancel") style:UIAlertActionStyleCancel handler:^(UIAlertAction *action){
        (void)action;
        [self reloadSpecifier:self->_enabledSpecifier animated:YES];
    }];

    [alert addAction:yesAction];
    [alert addAction:noAction];

    [self presentViewController:alert animated:YES completion:nil];
}

-(BOOL)shouldAskForConsent:(NSString *)process{
    NSArray *consensualProcess = @[
        @"xpcproxy",
        @"backboardd",
        @"SpringBoard",
        @"launchd",
        @"sshd"
    ];
    return [consensualProcess containsObject:process];
}

- (NSString*)validIdentifier{
    switch ([self configurationType]) {
        case VDTConfigTypeApp: return [[self specifier] propertyForKey:@"applicationIdentifier"];
        case VDTConfigTypeDaemon: return [[self specifier] propertyForKey:@"daemonName"];
        case VDTConfigTypeExtension: return [[self specifier] propertyForKey:@"extensionIdentifier"];
        default: return nil;
    }
}

-(VDTConfigType)configurationType{
    return [[[self specifier] propertyForKey:@"configurationType"] unsignedLongValue];
}

// CPU limits are never applied to the Settings app (it hosts this page), to
// launchd or to runningboardd (the tweak's own host). The runtime refuses
// these targets too; the page shows them as locked instead of pretending.
- (BOOL)vdtCPULocked {
    NSString *identifier = [self validIdentifier];
    VDTConfigType type = [self configurationType];
    if (type == VDTConfigTypeApp) return [identifier isEqualToString:@"com.apple.Preferences"];
    if (type == VDTConfigTypeDaemon) return [@[@"runningboardd", @"launchd"] containsObject:identifier ?: @""];
    return NO;
}

- (BOOL)vdtIsCriticalProcess {
    NSString *identifier = [self validIdentifier] ?: @"";
    return [self shouldAskForConsent:identifier] || [identifier isEqualToString:@"runningboardd"];
}

- (NSString *)vdtNiceIdentifier { return [self validIdentifier]; }
- (VDTConfigType)vdtNiceConfigurationType { return [self configurationType]; }

- (VDTNicePreferences *)vdtNicePreferences {
    if (!_nicePreferences) _nicePreferences = [[VDTNicePreferences alloc] initWithOwner:self];
    return _nicePreferences;
}

- (NSArray *)vdtCheckResultSpecifiers {
    if (!_checkResults) _checkResults = [[VDTCheckResultsPreferences alloc] initWithOwner:self];
    return [_checkResults specifiers];
}
- (void)vdtMarkNiceCheckPending { [_checkResults markNicePending]; }
- (void)vdtNiceCheckDidRefresh { [_checkResults niceResultDidChange]; }
- (void)vdtRefreshCheckResults { [_checkResults refreshDisplay]; }

#pragma mark - Header

// Saved-state chips only: which mechanisms have their switch on, plus
// critical/follow badges. Never a live "applied" claim.
- (NSArray<NSDictionary *> *)vdtHeaderChips {
    NSString *identifier = [self validIdentifier];
    VDTConfigType type = [self configurationType];
    if (!identifier.length) return @[];
    NSDictionary *prefs = getPrefs();
    NSMutableArray<NSString *> *enabled = [NSMutableArray array];
    if (VDTLegacySwitchOn(valueForProcessConfigKeyWithPrefs(identifier, @"enabled", nil, type, prefs)) && ![self vdtCPULocked])
        [enabled addObject:@"CPU"];
    if (VDTStrictSwitchOn(valueForProcessConfigKeyWithPrefs(identifier, VDT_NICE_ENABLED_KEY, nil, type, prefs)))
        [enabled addObject:@"nice"];
    if (VDTStrictSwitchOn(valueForProcessResourceRuleKeyWithPrefs(identifier, @"enabled", nil, type, @"memoryRules", prefs)))
        [enabled addObject:VDTLoc(self.class, @"Memory")];
    if (VDTStrictSwitchOn(valueForProcessResourceRuleKeyWithPrefs(identifier, @"enabled", nil, type, @"jetsamRules", prefs)))
        [enabled addObject:VDTLoc(self.class, @"Reclaim short")];
    NSMutableArray *chips = [NSMutableArray array];
    if (enabled.count) {
        NSString *list = [enabled componentsJoinedByString:VDTLoc(self.class, @"list.separator")];
        [chips addObject:@{@"text": [NSString stringWithFormat:VDTLoc(self.class, @"Enabled · %@"), list],
            @"tone": @(VDTToneAccent), @"dot": @YES}];
    } else {
        [chips addObject:@{@"text": VDTLoc(self.class, @"Not enabled"), @"tone": @(VDTToneNeutral), @"dot": @YES}];
    }
    if ([self vdtCPULocked])
        [chips addObject:@{@"text": VDTLoc(self.class, @"CPU protected"), @"tone": @(VDTToneNeutral), @"dot": @NO}];
    else if ([self vdtIsCriticalProcess])
        [chips addObject:@{@"text": VDTLoc(self.class, @"Critical process"), @"tone": @(VDTToneWarning), @"dot": @NO}];
    if (type == VDTConfigTypeExtension &&
        !VDTHasProcessConfig(identifier, type, prefs) && !VDTNiceHasIndependentRule(identifier, type, prefs) &&
        !VDTHasProcessResourceRule(identifier, type, @"memoryRules", prefs) &&
        !VDTHasProcessResourceRule(identifier, type, @"jetsamRules", prefs))
        [chips addObject:@{@"text": VDTLoc(self.class, @"Follows app"), @"tone": @(VDTToneNeutral), @"dot": @NO}];
    return chips;
}

- (PSSpecifier *)vdtBuildHeaderSpecifier {
    NSString *identifier = [self validIdentifier];
    VDTConfigType type = [self configurationType];
    NSString *symbol = @"gearshape.2.fill";
    if (type == VDTConfigTypeDaemon && [identifier isEqualToString:@"SpringBoard"]) symbol = @"house.fill";
    else if (type == VDTConfigTypeExtension) symbol = @"puzzlepiece.fill";
    else if (type == VDTConfigTypeApp) symbol = @"app.fill";
    PSSpecifier *header = VDTHeaderSpecifier([self vdtDisplayName], identifier, symbol);
    NSString *iconOwner = type == VDTConfigTypeApp ? identifier
        : type == VDTConfigTypeExtension ? [[self specifier] propertyForKey:@"containingAppIdentifier"] : nil;
    if ([iconOwner isKindOfClass:NSString.class] && iconOwner.length)
        [header setProperty:iconOwner forKey:@"headerIconBundleIdentifier"];
    [header setProperty:[self vdtHeaderChips] forKey:@"headerChips"];
    return header;
}

- (void)vdtRefreshHeader {
    if (!_headerSpecifier) return;
    [_headerSpecifier setProperty:[self vdtHeaderChips] forKey:@"headerChips"];
    if (self.isViewLoaded && [_specifiers containsObject:_headerSpecifier])
        [self reloadSpecifier:_headerSpecifier animated:NO];
}

- (NSArray *)specifiers {
    if (!_specifiers) {
        NSMutableArray *rootSpecifiers = [[NSMutableArray alloc] init];

        NSString *validIdentifier = [self validIdentifier];
        BOOL cpuLocked = [self vdtCPULocked];
        // Memory and reclaim priority live on an Advanced sub-page: this same
        // controller and store, flagged on the pushed specifier. A flat page
        // (host fixtures only) keeps every row of both pages visible at once.
        BOOL advancedPage = [[[self specifier] propertyForKey:@"vdtAdvancedPage"] boolValue];
        BOOL flatPage = [[[self specifier] propertyForKey:@"vdtFlatRulePage"] boolValue];
        if (advancedPage) {
            NSMutableArray *advanced = [[self vdtResourceRuleSpecifiers] mutableCopy];
            if (!flatPage) [self vdtHideDisabledParameterRows:advanced];
            _specifiers = advanced;
            return _specifiers;
        }

        // Centred header: icon, name, identifier, saved-state chips.
        [rootSpecifiers addObject:[PSSpecifier emptyGroupSpecifier]];
        _headerSpecifier = [self vdtBuildHeaderSpecifier];
        [rootSpecifiers addObject:_headerSpecifier];

        if ([self configurationType] == VDTConfigTypeExtension) {
            // The group name states the current state, the footer explains following.
            BOOL cpuOwn = VDTHasProcessConfig(validIdentifier, VDTConfigTypeExtension, nil);
            PSSpecifier *inheritanceGroup = [PSSpecifier preferenceSpecifierNamed:
                VDTLoc(self.class, cpuOwn ? @"Independent CPU rule" : @"CPU follows containing app")
                target:nil set:nil get:nil detail:nil cell:PSGroupCell edit:nil];
            [inheritanceGroup setProperty:VDTLoc(self.class,
                @"Without its own CPU settings, this extension follows its app.") forKey:@"footerText"];
            [rootSpecifiers addObject:inheritanceGroup];
            PSSpecifier *inheritance = [PSSpecifier preferenceSpecifierNamed:VDTLoc(self.class, @"Follow containing app CPU")
                target:self set:nil get:nil detail:nil cell:PSButtonCell edit:nil];
            [inheritance setButtonAction:@selector(confirmFollowContainingApp)];
            [inheritance setProperty:@YES forKey:@"vdtDestructive"];
            [inheritance setProperty:@(cpuOwn) forKey:@"enabled"];
            [rootSpecifiers addObject:inheritance];
        }

        // CPU limits
        PSSpecifier *monitorEnabledGroupSpec = [PSSpecifier preferenceSpecifierNamed:VDTLoc(self.class, @"CPU limits") target:nil set:nil get:nil detail:nil cell:PSGroupCell edit:nil];
        [monitorEnabledGroupSpec setProperty:cpuLocked
            ? VDTLoc(self.class, @"Vedette never changes CPU limits for this process.")
            : [NSString stringWithFormat:@"%@\n%@",
                VDTLoc(self.class, @"Terminate: 1–100%, Throttle: 1–255%; the interval applies to Terminate only."),
                VDTLoc(self.class, @"Takes effect only while Vedette is on and the values are valid.")] forKey:@"footerText"];
        [rootSpecifiers addObject:monitorEnabledGroupSpec];

        PSSpecifier *monitorEnabledSpec = [PSSpecifier preferenceSpecifierNamed:VDTLoc(self.class, @"Enable CPU limits") target:self set:@selector(setProcessConfigValue:specifier:) get:@selector(readProcessConfigValue:) detail:nil cell:PSSwitchCell edit:nil];
        [monitorEnabledSpec setProperty:VDTLoc(self.class, @"Enable CPU limits") forKey:@"label"];
        [monitorEnabledSpec setProperty:@"enabled" forKey:@"key"];
        [monitorEnabledSpec setProperty:@NO forKey:@"default"];
        [monitorEnabledSpec setProperty:@(!cpuLocked) forKey:@"enabled"];
        [monitorEnabledSpec setProperty:VEDETTE_IDENTIFIER forKey:@"defaults"];
        [monitorEnabledSpec setProperty:PREFS_CHANGED_NN forKey:@"PostNotification"];
        [monitorEnabledSpec setProperty:VDTTile(@"cpu", cpuLocked ? VDTToneMuted : VDTToneAccent, VDTTileSide) forKey:@"iconImage"];
        _enabledSpecifier = monitorEnabledSpec;
        [rootSpecifiers addObject:monitorEnabledSpec];

        // Parameters stay in the switch's card (no group of their own).
        VDTTone cpuTone = cpuLocked ? VDTToneMuted : VDTToneAccent;

        PSSpecifier *violationPolicySelectionSpec = [PSSpecifier preferenceSpecifierNamed:VDTLoc(self.class, @"Action") target:self set:@selector(setProcessConfigValue:specifier:) get:@selector(readProcessConfigValue:) detail:[VDTActionListController class] cell:PSLinkListCell edit:nil];
        [violationPolicySelectionSpec setValues:@[@(VDTViolationPolicyMonitorAndTerminate), @(VDTViolationPolicyThrottle)] titles:@[VDTLoc(self.class, @"Terminate"), VDTLoc(self.class, @"Throttle")]];
        [violationPolicySelectionSpec setProperty:@(VDTViolationPolicyMonitorAndTerminate) forKey:@"default"];
        [violationPolicySelectionSpec setProperty:@"violationPolicy" forKey:@"key"];
        [violationPolicySelectionSpec setProperty:VEDETTE_IDENTIFIER forKey:@"defaults"];
        [violationPolicySelectionSpec setProperty:PREFS_CHANGED_NN forKey:@"PostNotification"];
        [violationPolicySelectionSpec setProperty:@(!cpuLocked) forKey:@"enabled"];
        [violationPolicySelectionSpec setProperty:VDTTile(@"slider.horizontal.3", cpuTone, VDTTileSide) forKey:@"iconImage"];
        _policySpecifier = violationPolicySelectionSpec;
        [rootSpecifiers addObject:violationPolicySelectionSpec];

        PSTextFieldSpecifier* maxCPUUsageSpec = [PSTextFieldSpecifier preferenceSpecifierNamed:VDTLoc(self.class, @"CPU limit") target:self set:@selector(setProcessConfigValue:specifier:) get:@selector(readProcessConfigValue:) detail:nil cell:PSEditTextCell edit:nil];
        [maxCPUUsageSpec setKeyboardType:UIKeyboardTypeNumberPad autoCaps:UITextAutocapitalizationTypeNone autoCorrection:UITextAutocorrectionTypeNo];
        [maxCPUUsageSpec setProperty:@(!cpuLocked) forKey:@"enabled"];
        [maxCPUUsageSpec setPlaceholder:@"80"];
        [maxCPUUsageSpec setProperty:@"percentage" forKey:@"key"];
        [maxCPUUsageSpec setProperty:VDTLoc(self.class, @"CPU limit") forKey:@"label"];
        [maxCPUUsageSpec setProperty:@"%" forKey:@"vdtUnit"];
        [maxCPUUsageSpec setProperty:PREFS_CHANGED_NN forKey:@"PostNotification"];
        [maxCPUUsageSpec setProperty:VEDETTE_IDENTIFIER forKey:@"defaults"];
        [maxCPUUsageSpec setProperty:VDTTile(@"percent", cpuTone, VDTTileSide) forKey:@"iconImage"];
        _percentageSpecifier = maxCPUUsageSpec;
        [rootSpecifiers addObject:maxCPUUsageSpec];

        PSTextFieldSpecifier* intervalSpec = [PSTextFieldSpecifier preferenceSpecifierNamed:VDTLoc(self.class, @"Interval") target:self set:@selector(setProcessConfigValue:specifier:) get:@selector(readProcessConfigValue:) detail:nil cell:PSEditTextCell edit:nil];
        [intervalSpec setKeyboardType:UIKeyboardTypeNumberPad autoCaps:UITextAutocapitalizationTypeNone autoCorrection:UITextAutocorrectionTypeNo];
        [intervalSpec setPlaceholder:@"120"];
        [intervalSpec setProperty:@"interval" forKey:@"key"];
        [intervalSpec setProperty:VDTLoc(self.class, @"Interval") forKey:@"label"];
        [intervalSpec setProperty:VDTLoc(self.class, @"sec") forKey:@"vdtUnit"];
        [intervalSpec setProperty:PREFS_CHANGED_NN forKey:@"PostNotification"];
        [intervalSpec setProperty:VEDETTE_IDENTIFIER forKey:@"defaults"];
        [intervalSpec setProperty:VDTTile(@"timer", cpuTone, VDTTileSide) forKey:@"iconImage"];
        _intervalSpecifier = intervalSpec;
        [self vdtUpdateIntervalAvailabilityForPolicy:valueForProcessConfigKey(validIdentifier, @"violationPolicy",
            @(VDTViolationPolicyMonitorAndTerminate), [self configurationType]) reload:NO];
        [rootSpecifiers addObject:intervalSpec];
        [monitorEnabledSpec setProperty:@[violationPolicySelectionSpec,
            maxCPUUsageSpec, intervalSpec] forKey:@"vdtDisclosureRows"];

        // Keep the nice controls independent from the legacy CPU rule editor.
        if ([self configurationType] == VDTConfigTypeApp || [self configurationType] == VDTConfigTypeDaemon ||
            [self configurationType] == VDTConfigTypeExtension) {
            [rootSpecifiers addObjectsFromArray:[[self vdtNicePreferences] specifiers]];
        }

        if (flatPage) [rootSpecifiers addObjectsFromArray:[self vdtResourceRuleSpecifiers]];
        else [rootSpecifiers addObjectsFromArray:[self vdtAdvancedLinkSpecifiers]];
        [rootSpecifiers addObjectsFromArray:[self vdtCheckResultSpecifiers]];
        if (!flatPage) [self vdtHideDisabledParameterRows:rootSpecifiers];

        _specifiers = rootSpecifiers;
    }

    return _specifiers;
}

// Memory and reclaim-priority editors (Advanced page, or the flat host page).
- (NSArray *)vdtResourceRuleSpecifiers {
        NSMutableArray *rootSpecifiers = [NSMutableArray array];
        BOOL locked = [self vdtCPULocked];

        //Memory rule
        PSSpecifier *memoryGroupSpec = [PSSpecifier preferenceSpecifierNamed:VDTLoc(self.class, @"Memory") target:nil set:nil get:nil detail:nil cell:PSGroupCell edit:nil];
        [memoryGroupSpec setProperty:VDTLoc(self.class, @"Hard limits in MiB; 0 restores the recorded value, -1 on both removes the limit.") forKey:@"footerText"];
        [rootSpecifiers addObject:memoryGroupSpec];

        PSSpecifier *memoryEnabledSpec = [PSSpecifier preferenceSpecifierNamed:VDTLoc(self.class, @"Enable memory rule") target:self set:@selector(setResourceRuleValue:specifier:) get:@selector(readResourceRuleValue:) detail:nil cell:PSSwitchCell edit:nil];
        [memoryEnabledSpec setProperty:@(!locked) forKey:@"enabled"];
        [memoryEnabledSpec setProperty:@NO forKey:@"default"];
        [memoryEnabledSpec setProperty:@"enabled" forKey:@"key"];
        [memoryEnabledSpec setProperty:@"memoryRules" forKey:@"vdtRuleSection"];
        [memoryEnabledSpec setProperty:VDTTile(@"memorychip", locked ? VDTToneMuted : VDTToneAccent, VDTTileSide) forKey:@"iconImage"];
        [rootSpecifiers addObject:memoryEnabledSpec];

        PSTextFieldSpecifier* memoryActiveSpec = [PSTextFieldSpecifier preferenceSpecifierNamed:VDTLoc(self.class, @"Active limit") target:self set:@selector(setResourceRuleValue:specifier:) get:@selector(readResourceRuleValue:) detail:nil cell:PSEditTextCell edit:nil];
        [memoryActiveSpec setKeyboardType:UIKeyboardTypeNumbersAndPunctuation autoCaps:UITextAutocapitalizationTypeNone autoCorrection:UITextAutocorrectionTypeNo];
        [memoryActiveSpec setProperty:@(!locked) forKey:@"enabled"];
        [memoryActiveSpec setPlaceholder:@"0"];
        [memoryActiveSpec setProperty:@"active" forKey:@"key"];
        [memoryActiveSpec setProperty:@"memoryRules" forKey:@"vdtRuleSection"];
        [memoryActiveSpec setProperty:VDTLoc(self.class, @"Active limit") forKey:@"label"];
        [memoryActiveSpec setProperty:@"MiB" forKey:@"vdtUnit"];
        [rootSpecifiers addObject:memoryActiveSpec];

        PSTextFieldSpecifier* memoryInactiveSpec = [PSTextFieldSpecifier preferenceSpecifierNamed:VDTLoc(self.class, @"Inactive limit") target:self set:@selector(setResourceRuleValue:specifier:) get:@selector(readResourceRuleValue:) detail:nil cell:PSEditTextCell edit:nil];
        [memoryInactiveSpec setKeyboardType:UIKeyboardTypeNumbersAndPunctuation autoCaps:UITextAutocapitalizationTypeNone autoCorrection:UITextAutocorrectionTypeNo];
        [memoryInactiveSpec setProperty:@(!locked) forKey:@"enabled"];
        [memoryInactiveSpec setPlaceholder:@"0"];
        [memoryInactiveSpec setProperty:@"inactive" forKey:@"key"];
        [memoryInactiveSpec setProperty:@"memoryRules" forKey:@"vdtRuleSection"];
        [memoryInactiveSpec setProperty:VDTLoc(self.class, @"Inactive limit") forKey:@"label"];
        [memoryInactiveSpec setProperty:@"MiB" forKey:@"vdtUnit"];
        [rootSpecifiers addObject:memoryInactiveSpec];
        [memoryActiveSpec setProperty:VDTTile(@"bolt.fill", locked ? VDTToneMuted : VDTToneAccent, VDTTileSide) forKey:@"iconImage"];
        [memoryInactiveSpec setProperty:VDTTile(@"moon.fill", locked ? VDTToneMuted : VDTToneAccent, VDTTileSide) forKey:@"iconImage"];
        [memoryEnabledSpec setProperty:@[memoryActiveSpec, memoryInactiveSpec] forKey:@"vdtDisclosureRows"];

        //Reclaim priority rule
        PSSpecifier *jetsamGroupSpec = [PSSpecifier preferenceSpecifierNamed:VDTLoc(self.class, @"Reclaim priority") target:nil set:nil get:nil detail:nil cell:PSGroupCell edit:nil];
        [jetsamGroupSpec setProperty:VDTLoc(self.class, @"Only the bands iOS really defines are offered. Higher bands are reclaimed later; 0 = idle.") forKey:@"footerText"];
        [rootSpecifiers addObject:jetsamGroupSpec];

        PSSpecifier *jetsamEnabledSpec = [PSSpecifier preferenceSpecifierNamed:VDTLoc(self.class, @"Enable reclaim priority rule") target:self set:@selector(setResourceRuleValue:specifier:) get:@selector(readResourceRuleValue:) detail:nil cell:PSSwitchCell edit:nil];
        [jetsamEnabledSpec setProperty:@(!locked) forKey:@"enabled"];
        [jetsamEnabledSpec setProperty:@NO forKey:@"default"];
        [jetsamEnabledSpec setProperty:@"enabled" forKey:@"key"];
        [jetsamEnabledSpec setProperty:@"jetsamRules" forKey:@"vdtRuleSection"];
        [jetsamEnabledSpec setProperty:VDTTile(@"arrow.3.trianglepath", locked ? VDTToneMuted : VDTToneAccent, VDTTileSide) forKey:@"iconImage"];
        [rootSpecifiers addObject:jetsamEnabledSpec];

        // Stop slider (same cell as nice): only the named bands the engine
        // applies on this iOS (VDTJetsamSelectableBands); saved on release.
        PSSpecifier *jetsamBandSpec = [PSSpecifier preferenceSpecifierNamed:VDTLoc(self.class, @"Priority band") target:self set:@selector(setResourceRuleValue:specifier:) get:@selector(readResourceRuleValue:) detail:nil cell:PSStaticTextCell edit:nil];
        [jetsamBandSpec setProperty:@(!locked) forKey:@"enabled"];
        [jetsamBandSpec setProperty:@"priority" forKey:@"key"];
        [jetsamBandSpec setProperty:@"jetsamRules" forKey:@"vdtRuleSection"];
        [jetsamBandSpec setProperty:VDTLoc(self.class, @"Priority band") forKey:@"label"];
        [self vdtConfigureJetsamBandSlider:jetsamBandSpec];
        [rootSpecifiers addObject:jetsamBandSpec];
        [jetsamEnabledSpec setProperty:@[jetsamBandSpec] forKey:@"vdtDisclosureRows"];

        if ([self configurationType] == VDTConfigTypeExtension) {
            // The group name states the current state, the footer explains following.
            BOOL memoryOwn = VDTHasProcessResourceRule([self validIdentifier], VDTConfigTypeExtension, @"memoryRules", nil);
            PSSpecifier *memoryGroup = [PSSpecifier preferenceSpecifierNamed:
                VDTLoc(self.class, memoryOwn ? @"Independent memory rule" : @"Memory follows containing app")
                target:nil set:nil get:nil detail:nil cell:PSGroupCell edit:nil];
            [memoryGroup setProperty:VDTLoc(self.class,
                @"Without its own memory settings, this extension follows its app.") forKey:@"footerText"];
            [rootSpecifiers addObject:memoryGroup];
            PSSpecifier *memoryFollow = [PSSpecifier preferenceSpecifierNamed:VDTLoc(self.class, @"Follow containing app memory")
                target:self set:nil get:nil detail:nil cell:PSButtonCell edit:nil];
            [memoryFollow setButtonAction:@selector(vdtFollowMemoryApp)];
            [memoryFollow setProperty:@YES forKey:@"vdtDestructive"];
            [memoryFollow setProperty:@(memoryOwn) forKey:@"enabled"];
            [rootSpecifiers addObject:memoryFollow];
            BOOL jetsamOwn = VDTHasProcessResourceRule([self validIdentifier], VDTConfigTypeExtension, @"jetsamRules", nil);
            PSSpecifier *jetsamGroup = [PSSpecifier preferenceSpecifierNamed:
                VDTLoc(self.class, jetsamOwn ? @"Independent reclaim priority rule" : @"Reclaim priority follows containing app")
                target:nil set:nil get:nil detail:nil cell:PSGroupCell edit:nil];
            [jetsamGroup setProperty:VDTLoc(self.class,
                @"Without its own reclaim priority settings, this extension follows its app.") forKey:@"footerText"];
            [rootSpecifiers addObject:jetsamGroup];
            PSSpecifier *priorityFollow = [PSSpecifier preferenceSpecifierNamed:VDTLoc(self.class, @"Follow containing app reclaim priority")
                target:self set:nil get:nil detail:nil cell:PSButtonCell edit:nil];
            [priorityFollow setButtonAction:@selector(vdtFollowJetsamApp)];
            [priorityFollow setProperty:@YES forKey:@"vdtDestructive"];
            [priorityFollow setProperty:@(jetsamOwn) forKey:@"enabled"];
            [rootSpecifiers addObject:priorityFollow];
        }
        return rootSpecifiers;
}

// Link from the rule page to its Advanced page: same identity, same store.
- (NSArray *)vdtAdvancedLinkSpecifiers {
    PSSpecifier *group = [PSSpecifier preferenceSpecifierNamed:VDTLoc(self.class, @"Advanced")
        target:nil set:nil get:nil detail:nil cell:PSGroupCell edit:nil];
    [group setProperty:VDTLoc(self.class, @"Memory limits and reclaim priority.") forKey:@"footerText"];
    PSSpecifier *link = [PSSpecifier preferenceSpecifierNamed:VDTLoc(self.class, @"Memory & reclaim priority")
        target:self set:nil get:@selector(vdtAdvancedSummary:) detail:VDTProcessConfiguration.class
        cell:PSLinkListCell edit:nil];
    for (NSString *key in @[@"configurationType", @"applicationIdentifier", @"daemonName", @"extensionIdentifier",
                            @"vdtExtensionMetadata", @"containingAppIdentifier", @"containingAppName"]) {
        id value = [[self specifier] propertyForKey:key];
        if (value) [link setProperty:value forKey:key];
    }
    [link setProperty:@YES forKey:@"vdtAdvancedPage"];
    [link setProperty:VDTTile(@"memorychip", VDTToneAccent, VDTTileSide) forKey:@"iconImage"];
    _advancedLinkSpecifier = link;
    return @[group, link];
}

// The summary is drawn as a chip (vdtApplyAdvancedChipToCell:); keep the
// native value label empty so the two never disagree.
- (id)vdtAdvancedSummary:(PSSpecifier *)specifier {
    (void)specifier;
    return @"";
}

- (void)vdtFollowMemoryApp { [self vdtFollowResourceSection:@"memoryRules"]; }
- (void)vdtFollowJetsamApp { [self vdtFollowResourceSection:@"jetsamRules"]; }
- (void)vdtFollowResourceSection:(NSString *)section {
    if ([self configurationType] != VDTConfigTypeExtension || ![@[@"memoryRules", @"jetsamRules"] containsObject:section]) return;
    NSString *title = [section isEqual:@"memoryRules"] ? @"Follow containing app memory" : @"Follow containing app reclaim priority";
    NSString *question = [section isEqual:@"memoryRules"] ? VDTLoc(self.class, @"Follow the app's memory rule?")
        : VDTLoc(self.class, @"Follow the app's reclaim priority rule?");
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:question
        message:VDTLoc(self.class, @"Remove only this resource override? CPU, nice and the other resource are unchanged.")
        preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:VDTLoc(self.class, @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:VDTLoc(self.class, title) style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
        (void)action;
        VDTProcessConfiguration *owner = weakSelf; if (!owner) return;
        BOOL saved = VDTResourceFollowApp([owner validIdentifier], section);
        if (!saved) [owner presentResourceRuleError:VDTLoc(owner.class, @"Resource rule save failed")
            message:VDTLoc(owner.class, @"The rule could not be saved. The previous saved value has been restored.")];
        else [owner vdtReloadIndependentRules];
        [owner reloadSpecifiers];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)confirmFollowContainingApp {
    if ([self configurationType] != VDTConfigTypeExtension) return;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:VDTLoc(self.class, @"Follow the app's CPU rule?")
        message:VDTLoc(self.class, @"Remove only this extension's CPU settings and follow its app? Nice, memory and reclaim priority rules are kept.")
        preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:VDTLoc(self.class, @"Cancel")
        style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:VDTLoc(self.class, @"Follow containing app CPU")
        style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
            (void)action;
            VDTProcessConfiguration *owner = weakSelf;
            if (!owner) return;
            BOOL saved = VDTRemoveExtensionCPUConfigReportingResult([owner validIdentifier]);
            if (!saved) {
                [owner reloadSpecifiers];
                [owner presentResourceRuleError:VDTLoc(owner.class, @"CPU rule save failed")
                    message:VDTLoc(owner.class, @"The rule could not be saved. The previous saved value has been restored.")];
                return;
            }
            UIViewController *parent = (UIViewController *)[owner valueForKey:@"_parentController"];
            if ([parent isKindOfClass:VDTExtensionListController.class])
                [(VDTExtensionListController *)parent reloadExtensionRule:[owner validIdentifier]];
            [owner reloadSpecifiers];
        }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)vdtPresentNotice:(NSString *)title message:(NSString *)message {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title message:message
        preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:VDTLoc(self.class, @"OK")
        style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)presentResourceRuleError:(NSString *)title message:(NSString *)message {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title message:message
        preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:VDTLoc(self.class, @"OK")
        style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
    VDTHaptic(UINotificationFeedbackTypeError);
}

- (void)vdtReloadIndependentRules {
    // Every list rebuilds from a fresh saved snapshot; do not reuse a selected
    // index path after a switch moves the row between enabled/other groups.
    id parent = [self valueForKey:@"_parentController"];
    // The Advanced page forwards to its rule page, which refreshes the list.
    if ([parent isKindOfClass:VDTProcessConfiguration.class])
        [(VDTProcessConfiguration *)parent vdtReloadIndependentRules];
    else if ([parent respondsToSelector:@selector(reloadSpecifiers)])
        [(PSListController *)parent reloadSpecifiers];
    [self vdtRefreshHeader];
}

- (void)setResourceRuleValue:(id)value specifier:(PSSpecifier*)specifier{
    NSString *key = [specifier propertyForKey:@"key"];
    NSString *section = [specifier propertyForKey:@"vdtRuleSection"];
    NSNumber *parsed = VDTResourceRuleInput(value, key, section);
    if (!parsed) {
        [self reloadSpecifier:specifier animated:NO];
        [self presentResourceRuleError:VDTLoc(self.class, @"Invalid resource rule")
            message:VDTLoc(self.class, @"Enter a whole number from -1 to 2147483647 for memory, or a signed 32-bit raw priority band. Switches require a Boolean value.")];
        return;
    }
    BOOL saved = [section isEqual:@"jetsamRules"] && [key isEqual:@"priority"]
        ? VDTResourceSavePriority([self validIdentifier], [self configurationType], parsed)
        : setValueForProcessResourceRuleKey([self validIdentifier], key, parsed, [self configurationType], section);
    // Reload through the getter even on failure; never leave an optimistic edit
    // displayed, post our own notification, or claim the saved rule was applied.
    [self reloadSpecifier:specifier animated:NO];
    if (!saved) {
        [self presentResourceRuleError:VDTLoc(self.class, @"Resource rule save failed")
            message:VDTLoc(self.class, @"The rule could not be saved. The previous saved value has been restored.")];
    } else {
        [self vdtReloadIndependentRules];
        [self vdtRefreshCheckResults];
    }
}

// Reclaim priority slider stops for the running kernel. The kernel scale
// differs (iOS 15: 0-21, iOS 16+: 0-210), so the stops come from the same
// policy table the engine plans with; a saved value off these stops is shown
// as such and is never rewritten until the user moves the slider.
static int32_t VDTCurrentDarwinMajor(void) {
    char release[96] = {}; size_t length = sizeof(release);
    if (sysctlbyname("kern.osrelease", release, &length, NULL, 0) || length < 2 || length > sizeof(release)) return 0;
    release[sizeof(release) - 1] = 0;
    long major = strtol(release, NULL, 10);
    return major > 0 && major < INT32_MAX ? (int32_t)major : 0;
}

static NSString *VDTJetsamBandTitleKey(VDTJetsamNamedBand name) {
    switch (name) {
        case VDTJetsamNamedIdle: return @"Idle band";
        case VDTJetsamNamedBackground: return @"Background band";
        case VDTJetsamNamedMail: return @"Mail band";
        case VDTJetsamNamedPhone: return @"Phone band";
        case VDTJetsamNamedUISupport: return @"UI support band";
        case VDTJetsamNamedForegroundSupport: return @"Foreground support band";
        case VDTJetsamNamedForeground: return @"Foreground band";
        case VDTJetsamNamedAudioAndAccessory: return @"Audio and accessory band";
        case VDTJetsamNamedConductor: return @"Conductor band";
        case VDTJetsamNamedDriverApple: return @"Apple driver band";
        case VDTJetsamNamedHome: return @"Home band";
        case VDTJetsamNamedExecutive: return @"Executive band";
        case VDTJetsamNamedImportant: return @"Important band";
        case VDTJetsamNamedCritical: return @"Critical band";
        case VDTJetsamNamedMaximum: return @"Maximum band";
        default: return nil;
    }
}

- (void)vdtConfigureJetsamBandSlider:(PSSpecifier *)specifier {
    int32_t bands[32]; VDTJetsamNamedBand names[32];
    size_t count = VDTJetsamSelectableBands(VDTCurrentDarwinMajor(), bands, names, 32);
    if (count == 0 || count > 32) return; // unknown kernel: no stops, row stays read-only
    NSMutableArray<NSNumber *> *stops = [NSMutableArray arrayWithCapacity:count];
    NSMutableArray<NSString *> *titles = [NSMutableArray arrayWithCapacity:count];
    NSNumber *home = nil;
    for (size_t i = 0; i < count; i++) {
        [stops addObject:@(bands[i])];
        NSString *key = VDTJetsamBandTitleKey(names[i]);
        [titles addObject:key ? VDTLoc(self.class, key) : @""];
        if (names[i] == VDTJetsamNamedHome) home = @(bands[i]);
    }
    [specifier setProperty:VDTSliderCell.class forKey:@"cellClass"];
    [specifier setProperty:@YES forKey:@"vdtSlider"];
    [specifier setProperty:stops forKey:@"vdtSliderStops"];
    [specifier setProperty:titles forKey:@"vdtSliderStopTitles"];
    if (home) [specifier setProperty:home forKey:@"vdtSliderUnsetStop"];
    [specifier setProperty:VDTLoc(self.class, @"Not set") forKey:@"vdtSliderUnsetTitle"];
    [specifier setProperty:VDTLoc(self.class, @"%ld · not a real band") forKey:@"vdtSliderOffStopFormat"];
    [specifier setProperty:VDTLoc(self.class, @"Reclaimed sooner") forKey:@"vdtSliderLeft"];
    [specifier setProperty:VDTLoc(self.class, @"Reclaimed later") forKey:@"vdtSliderRight"];
}

- (id)readResourceRuleValue:(PSSpecifier*)specifier{
    NSString *key = [specifier propertyForKey:@"key"];
    NSString *section = [specifier propertyForKey:@"vdtRuleSection"];
    if (!VDTResourceRuleFieldIsValid(key, section)) return [specifier propertyForKey:@"default"];
    return valueForProcessResourceRuleKey([self validIdentifier], key, [specifier propertyForKey:@"default"], [self configurationType], section);
}

- (BOOL)vdtPolicyIsThrottle:(id)policy {
    return [policy respondsToSelector:@selector(integerValue)]
        && [policy integerValue] == (NSInteger)VDTViolationPolicyThrottle;
}

// CPU text fields: empty clears the value (enforcement off, as before); any
// other input must be a whole number in the range of the saved action.
- (NSString *)vdtCPUFieldError:(NSString *)key value:(id)value {
    if (!value || ([value isKindOfClass:NSString.class] && [value length] == 0)) return nil;
    NSNumber *number = VDTResourceRuleInteger(value, 1);
    if ([key isEqualToString:@"interval"])
        return number ? nil : VDTLoc(self.class, @"Enter a whole number of seconds greater than 0.");
    id policy = valueForProcessConfigKey([self validIdentifier], @"violationPolicy",
        @(VDTViolationPolicyMonitorAndTerminate), [self configurationType]);
    BOOL throttle = [self vdtPolicyIsThrottle:policy];
    NSInteger maximum = throttle ? 255 : 100;
    if (number && number.integerValue <= maximum) return nil;
    return throttle ? VDTLoc(self.class, @"Throttle accepts a whole number from 1 to 255.")
        : VDTLoc(self.class, @"Terminate accepts a whole number from 1 to 100.");
}

// No getter side effects: availability is computed when the page is built
// and whenever the action changes, never from inside readProcessConfigValue.
- (void)vdtUpdateIntervalAvailabilityForPolicy:(id)policy reload:(BOOL)reload {
    BOOL enabled = ![self vdtCPULocked] && ![self vdtPolicyIsThrottle:policy];
    [_intervalSpecifier setProperty:@(enabled) forKey:@"enabled"];
    if (reload && _intervalSpecifier && [_specifiers containsObject:_intervalSpecifier])
        [self reloadSpecifier:_intervalSpecifier animated:YES];
}

// Terminate accepts 1–100 %, Throttle up to 255 %. Switching the action must
// not leave a saved limit the runtime would silently treat as invalid.
- (void)vdtClampPercentageForPolicy:(id)policy {
    if ([self vdtPolicyIsThrottle:policy]) return;
    id stored = valueForProcessConfigKey([self validIdentifier], @"percentage", nil, [self configurationType]);
    NSNumber *number = stored ? VDTResourceRuleInteger(stored, 1) : nil;
    if (!number || number.integerValue <= 100) return;
    BOOL saved = VDTSetProcessConfigValueChecked([self validIdentifier], @"percentage", @"100", [self configurationType]);
    if (_percentageSpecifier && [_specifiers containsObject:_percentageSpecifier])
        [self reloadSpecifier:_percentageSpecifier animated:NO];
    if (saved) {
        [self vdtPresentNotice:VDTLoc(self.class, @"CPU limit adjusted")
            message:[NSString stringWithFormat:VDTLoc(self.class, @"Terminate accepts at most 100%%. The saved limit of %@%% was changed to 100%%."), number]];
    } else {
        [self presentResourceRuleError:VDTLoc(self.class, @"CPU rule save failed")
            message:VDTLoc(self.class, @"The saved limit is above 100% and is not valid for Terminate. Enter a value from 1 to 100.")];
    }
}

- (void)setProcessConfigValue:(id)value specifier:(PSSpecifier*)specifier{
    NSString *key = [specifier propertyForKey:@"key"];
    if ([self vdtCPULocked]) {
        [self reloadSpecifier:specifier animated:NO];
        return;
    }

    if ([key isEqualToString:@"percentage"] || [key isEqualToString:@"interval"]) {
        NSString *problem = [self vdtCPUFieldError:key value:value];
        if (problem) {
            // Same pattern as resource rules: nothing is saved, the field rereads the stored value.
            [self reloadSpecifier:specifier animated:NO];
            [self presentResourceRuleError:VDTLoc(self.class, @"Invalid value") message:problem];
            return;
        }
        // Save the canonical digits ("080" -> "80"); empty stays empty.
        NSNumber *number = VDTResourceRuleInteger(value, 1);
        if (number) value = number.stringValue;
    }

    void (^setValueBlock)(void) = ^{
        BOOL saved = VDTSetProcessConfigValueChecked([self validIdentifier], key, value, [self configurationType]);
        if (!saved) {
            [self reloadSpecifier:specifier animated:NO];
            [self presentResourceRuleError:VDTLoc(self.class, @"CPU rule save failed")
                message:VDTLoc(self.class, @"The saved settings could not be read or written. Nothing was changed.")];
            return;
        }
        if ([key isEqualToString:@"enabled"]) [self vdtSyncDisclosureForToggle:self->_enabledSpecifier];

        UIViewController *parentController = (UIViewController *)[self valueForKey:@"_parentController"];

        switch ([self configurationType]) {
            case VDTConfigTypeApp:{
                if ([parentController isKindOfClass:VDTApplicationListSubcontrollerController.class])
                    [(VDTApplicationListSubcontrollerController *)parentController reloadSpecifier:[(VDTApplicationListSubcontrollerController *)parentController specifierForApplicationWithIdentifier:[self validIdentifier]] animated:NO];
                break;
            }
            case VDTConfigTypeDaemon:{
                if ([parentController isKindOfClass:VDTDaemonListController.class])
                    [(VDTDaemonListController *)parentController reloadValueOfSelectedSpecifier];
                break;
            }
            case VDTConfigTypeExtension:{
                if ([parentController isKindOfClass:VDTExtensionListController.class])
                    [(VDTExtensionListController *)parentController reloadExtensionRule:[self validIdentifier]];
                break;
            }
            default:
                break;
        }
        [self vdtRefreshHeader];
        if ([key isEqualToString:@"violationPolicy"]) {
            [self vdtUpdateIntervalAvailabilityForPolicy:value reload:YES];
            [self vdtClampPercentageForPolicy:value];
        }
    };

    if ([key isEqualToString:@"enabled"] && [self shouldAskForConsent:[self validIdentifier]] && [value boolValue]) {
        [self presentConsentPromptForProcess:[self validIdentifier] block:setValueBlock];
        return;
    }
    setValueBlock();
}

- (id)readProcessConfigValue:(PSSpecifier*)specifier{
    NSString *key = [specifier propertyForKey:@"key"];
    id value = valueForProcessConfigKey([self validIdentifier], key, [specifier propertyForKey:@"default"], [self configurationType]);
    // Text fields display strings; older saves may hold numbers.
    if (([key isEqualToString:@"percentage"] || [key isEqualToString:@"interval"]) && [value isKindOfClass:NSNumber.class])
        return [value stringValue];
    return value;
}

@end
