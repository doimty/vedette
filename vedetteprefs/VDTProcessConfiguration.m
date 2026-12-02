//  Copyright (c) 2021 udevs
//
//  This file is subject to the terms and conditions defined in
//  file 'LICENSE', which is part of this source code package.

#import "VDTProcessConfiguration.h"
#import "VDTApplicationListSubcontrollerController.h"
#import "../VDTShared.h"
#import "../VDTResourceShared.h"
#import "ChoicyPreferences/CHPDaemonListController.h"
#import "VDTLocalization.h"
#import "VDTStyle.h"
#import "VDTHeaderCell.h"
#import "VDTActionListController.h"
#import "VDTNicePreferences.h"
#import "VDTCheckResultsPreferences.h"
#import "VDTExtensionListController.h"
#import <CoreFoundation/CoreFoundation.h>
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

// Implemented privately by Preferences; declared in categories on the
// superclasses so the compiler does not expect this file to define them.
@interface PSListController (VDTPrivateDisclosure)
- (void)insertContiguousSpecifiers:(NSArray *)specifiers afterSpecifier:(PSSpecifier *)specifier animated:(BOOL)animated;
- (void)removeContiguousSpecifiers:(NSArray *)specifiers animated:(BOOL)animated;
@end

@interface PSViewController (VDTPrivatePush)
- (void)pushController:(PSViewController *)controller animate:(BOOL)animated;
@end

@interface PSSpecifier (VDTPrivateGetter)
- (id)performGetter;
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
            PSSpecifier *group = [PSSpecifier preferenceSpecifierNamed:topic[0] target:nil set:nil get:nil
                detail:nil cell:PSGroupCell edit:nil];
            [group setProperty:topic[1] forKey:@"footerText"];
            [items addObject:group];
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
@end

@implementation VDTProcessConfiguration

- (BOOL)vdtIsAdvancedPage {
    return [[[self specifier] propertyForKey:@"vdtAdvancedPage"] boolValue];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = [self vdtIsAdvancedPage] ? VDTLoc(self.class, @"Advanced") : VDTLoc(self.class, @"Process rule");
    self.view.tintColor = VDTAccentColor();
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    VDTStyleTable(self.table);
    UIBarButtonItem *help = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"info.circle"]
        style:UIBarButtonItemStylePlain target:self action:@selector(vdtShowHelp)];
    help.accessibilityLabel = VDTLoc(self.class, @"About these settings");
    self.navigationItem.rightBarButtonItem = help;
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [_checkResults refreshDisplay];
    // The Advanced sub-page may have changed the summary shown on its link.
    if (_advancedLinkSpecifier && [_specifiers containsObject:_advancedLinkSpecifier])
        [self reloadSpecifier:_advancedLinkSpecifier animated:NO];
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
    return [super tableView:tableView heightForRowAtIndexPath:indexPath];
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

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    // PSListController may omit optional willDisplayCell on iOS 15.
    UITableViewCell *cell = [super tableView:tableView cellForRowAtIndexPath:indexPath];
    VDTStyleCell(cell);
    PSSpecifier *specifier = [self specifierAtIndexPath:indexPath];
    // Destructive rows (follow-app buttons remove a saved override) render
    // red, like Reset on the root page.
    if ([[specifier propertyForKey:@"vdtDestructive"] boolValue])
        cell.textLabel.textColor = UIColor.systemRedColor;
    if (specifier.cellType == PSEditTextCell) {
        // Values sit on the right like Settings, followed by their unit.
        UITextField *field = VDTFindTextField(cell.contentView);
        NSString *unit = [specifier propertyForKey:@"vdtUnit"];
        field.textAlignment = NSTextAlignmentRight;
        if (unit.length) {
            UILabel *suffix = [field.rightView isKindOfClass:UILabel.class] ? (UILabel *)field.rightView : [UILabel new];
            suffix.text = [@" " stringByAppendingString:unit];
            suffix.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
            suffix.adjustsFontForContentSizeCategory = YES;
            suffix.textColor = UIColor.secondaryLabelColor;
            [suffix sizeToFit];
            field.rightView = suffix;
            field.rightViewMode = UITextFieldViewModeAlways;
        } else {
            field.rightView = nil;
        }
    }
    return cell;
}

// Progressive disclosure: a switch carries the parameter rows it governs in
// "vdtDisclosureRows"; they are shown only while the saved switch is on.
- (BOOL)vdtToggleIsOn:(PSSpecifier *)toggle {
    id value = [toggle performGetter];
    return ([value isKindOfClass:NSNumber.class] || [value isKindOfClass:NSString.class]) && [value boolValue];
}

- (void)vdtHideDisabledParameterRows:(NSMutableArray *)specifiers {
    for (PSSpecifier *toggle in [specifiers copy]) {
        NSArray *rows = [toggle propertyForKey:@"vdtDisclosureRows"];
        if (rows.count && ![self vdtToggleIsOn:toggle]) [specifiers removeObjectsInArray:rows];
    }
}

- (void)vdtSyncDisclosureForToggle:(PSSpecifier *)toggle {
    NSArray *rows = [toggle propertyForKey:@"vdtDisclosureRows"];
    if (!rows.count || !_specifiers || ![_specifiers containsObject:toggle]) return;
    BOOL shown = [_specifiers containsObject:rows.firstObject];
    BOOL on = [self vdtToggleIsOn:toggle];
    if (on && !shown) [self insertContiguousSpecifiers:rows afterSpecifier:toggle animated:YES];
    else if (!on && shown) [self removeContiguousSpecifiers:rows animated:YES];
}

- (void)reloadSpecifier:(PSSpecifier *)specifier animated:(BOOL)animated {
    [super reloadSpecifier:specifier animated:animated];
    // Every save path rereads its switch through here, including failures.
    [self vdtSyncDisclosureForToggle:specifier];
}


-(void)presentConsentPromptForProcess:(NSString *)process block:(void (^)())understoodBlock{
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:VDTLoc(self.class, @"Essential process") message:[NSString stringWithFormat:VDTLoc(self.class, @"%@ is one of the essential processes for iOS to function properly, if it were to be throttled or terminated, your system might crash. Proceed?"), process] preferredStyle:UIAlertControllerStyleAlert];
    UIAlertAction *yesAction = [UIAlertAction actionWithTitle:VDTLoc(self.class, @"I Understand") style:UIAlertActionStyleDefault handler:^(UIAlertAction *action){
        understoodBlock();
    }];
    
    UIAlertAction *noAction = [UIAlertAction actionWithTitle:VDTLoc(self.class, @"Cancel") style:UIAlertActionStyleCancel handler:^(UIAlertAction *action){
        [self reloadSpecifier:_enabledSpecifier animated:YES];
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

- (NSArray *)specifiers {
    if (!_specifiers) {
        NSMutableArray *rootSpecifiers = [[NSMutableArray alloc] init];
        
        NSString *validIdentifier = [self validIdentifier];
        BOOL isPreferencesApp = [validIdentifier isEqualToString:@"com.apple.Preferences"];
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
        
        //Enabled
        PSSpecifier *monitorEnabledGroupSpec = [PSSpecifier preferenceSpecifierNamed:VDTLoc(self.class, @"Rule") target:nil set:nil get:nil detail:nil cell:PSGroupCell edit:nil];
        [monitorEnabledGroupSpec setProperty:VDTLoc(self.class, @"Takes effect only while Vedette is on and the values are valid.") forKey:@"footerText"];
        [rootSpecifiers addObject:monitorEnabledGroupSpec];
        [rootSpecifiers addObject:VDTHeaderSpecifier(self.specifier.name ?: validIdentifier,
            validIdentifier, [self configurationType] == VDTConfigTypeExtension ? @"puzzlepiece.extension" :
                ([self configurationType] == VDTConfigTypeApp ? @"app" : @"gearshape.2"))];
    
        PSSpecifier *monitorEnabledSpec = [PSSpecifier preferenceSpecifierNamed:VDTLoc(self.class, @"Enable CPU limits") target:self set:@selector(setProcessConfigValue:specifier:) get:@selector(readProcessConfigValue:) detail:nil cell:PSSwitchCell edit:nil];
        [monitorEnabledSpec setProperty:VDTLoc(self.class, @"Enable CPU limits") forKey:@"label"];
        [monitorEnabledSpec setProperty:@"enabled" forKey:@"key"];
        [monitorEnabledSpec setProperty:@NO forKey:@"default"];
        [monitorEnabledSpec setProperty:(isPreferencesApp?@NO:@YES) forKey:@"enabled"];
        [monitorEnabledSpec setProperty:VEDETTE_IDENTIFIER forKey:@"defaults"];
        [monitorEnabledSpec setProperty:PREFS_CHANGED_NN forKey:@"PostNotification"];
        _enabledSpecifier = monitorEnabledSpec;
        [rootSpecifiers addObject:monitorEnabledSpec];

        //Violation Policy
        PSSpecifier *violationPolicyGroupSpec = [PSSpecifier preferenceSpecifierNamed:@"" target:nil set:nil get:nil detail:nil cell:PSGroupCell edit:nil];
        [violationPolicyGroupSpec setProperty:VDTLoc(self.class, @"Terminate ends the process; Throttle limits its CPU time.") forKey:@"footerText"];
        [rootSpecifiers addObject:violationPolicyGroupSpec];

        PSSpecifier *violationPolicySelectionSpec = [PSSpecifier preferenceSpecifierNamed:VDTLoc(self.class, @"Action") target:self set:@selector(setProcessConfigValue:specifier:) get:@selector(readProcessConfigValue:) detail:[VDTActionListController class] cell:PSLinkListCell edit:nil];
        [violationPolicySelectionSpec setValues:@[@(VDTViolationPolicyMonitorAndTerminate), @(VDTViolationPolicyThrottle)] titles:@[VDTLoc(self.class, @"Terminate"), VDTLoc(self.class, @"Throttle")]];
        [violationPolicySelectionSpec setProperty:@(VDTViolationPolicyMonitorAndTerminate) forKey:@"default"];
        [violationPolicySelectionSpec setProperty:@"violationPolicy" forKey:@"key"];
        [violationPolicySelectionSpec setProperty:VEDETTE_IDENTIFIER forKey:@"defaults"];
        [violationPolicySelectionSpec setProperty:PREFS_CHANGED_NN forKey:@"PostNotification"];
        [rootSpecifiers addObject:violationPolicySelectionSpec];
        
        //CPU Usage Percentage
        PSSpecifier *maxCPUUsageGroupSpec = [PSSpecifier preferenceSpecifierNamed:VDTLoc(self.class, @"Limits") target:nil set:nil get:nil detail:nil cell:PSGroupCell edit:nil];
        [maxCPUUsageGroupSpec setProperty:VDTLoc(self.class, @"Terminate: 1–100%, Throttle: 1–255%; the interval applies to Terminate only.") forKey:@"footerText"];
        [rootSpecifiers addObject:maxCPUUsageGroupSpec];
        
        PSTextFieldSpecifier* maxCPUUsageSpec = [PSTextFieldSpecifier preferenceSpecifierNamed:VDTLoc(self.class, @"CPU limit") target:self set:@selector(setProcessConfigValue:specifier:) get:@selector(readProcessConfigValue:) detail:nil cell:PSEditTextCell edit:nil];
        [maxCPUUsageSpec setKeyboardType:UIKeyboardTypeNumberPad autoCaps:UITextAutocapitalizationTypeNone autoCorrection:UITextAutocorrectionTypeNo];
        [maxCPUUsageSpec setProperty:(isPreferencesApp?@NO:@YES) forKey:@"enabled"];
        [maxCPUUsageSpec setPlaceholder:@"80"];
        [maxCPUUsageSpec setProperty:@"percentage" forKey:@"key"];
        [maxCPUUsageSpec setProperty:VDTLoc(self.class, @"CPU limit") forKey:@"label"];
        [maxCPUUsageSpec setProperty:@"%" forKey:@"vdtUnit"];
        [maxCPUUsageSpec setProperty:PREFS_CHANGED_NN forKey:@"PostNotification"];
        [maxCPUUsageSpec setProperty:VEDETTE_IDENTIFIER forKey:@"defaults"];
        [rootSpecifiers addObject:maxCPUUsageSpec];
        
        //Interval
        PSTextFieldSpecifier* intervalSpec = [PSTextFieldSpecifier preferenceSpecifierNamed:VDTLoc(self.class, @"Interval") target:self set:@selector(setProcessConfigValue:specifier:) get:@selector(readProcessConfigValue:) detail:nil cell:PSEditTextCell edit:nil];
        [intervalSpec setKeyboardType:UIKeyboardTypeNumberPad autoCaps:UITextAutocapitalizationTypeNone autoCorrection:UITextAutocorrectionTypeNo];
        [intervalSpec setProperty:(isPreferencesApp?@NO:@YES) forKey:@"enabled"];
        [intervalSpec setPlaceholder:@"120"];
        [intervalSpec setProperty:@"interval" forKey:@"key"];
        [intervalSpec setProperty:VDTLoc(self.class, @"Interval") forKey:@"label"];
        [intervalSpec setProperty:VDTLoc(self.class, @"sec") forKey:@"vdtUnit"];
        [intervalSpec setProperty:PREFS_CHANGED_NN forKey:@"PostNotification"];
        [intervalSpec setProperty:VEDETTE_IDENTIFIER forKey:@"defaults"];
        _intervalSpecifier = intervalSpec;
        [rootSpecifiers addObject:intervalSpec];
        [monitorEnabledSpec setProperty:@[violationPolicyGroupSpec, violationPolicySelectionSpec,
            maxCPUUsageGroupSpec, maxCPUUsageSpec, intervalSpec] forKey:@"vdtDisclosureRows"];

        // Keep the nice controls independent from the legacy CPU rule editor.
        if ([self configurationType] == VDTConfigTypeApp || [self configurationType] == VDTConfigTypeDaemon ||
            [self configurationType] == VDTConfigTypeExtension) {
            [rootSpecifiers addObjectsFromArray:[[self vdtNicePreferences] specifiers]];
        }
        if ([self configurationType] == VDTConfigTypeExtension) {
            // Same shape as the nice and resource follow sections: the group
            // name states the current state, the footer explains following.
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
            [rootSpecifiers addObject:inheritance];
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
        BOOL isPreferencesApp = [[self validIdentifier] isEqualToString:@"com.apple.Preferences"];

        //Memory rule
        PSSpecifier *memoryGroupSpec = [PSSpecifier preferenceSpecifierNamed:VDTLoc(self.class, @"Memory") target:nil set:nil get:nil detail:nil cell:PSGroupCell edit:nil];
        [memoryGroupSpec setProperty:VDTLoc(self.class, @"Hard limits in MiB; 0 restores the recorded value, -1 on both removes the limit.") forKey:@"footerText"];
        [rootSpecifiers addObject:memoryGroupSpec];

        PSSpecifier *memoryEnabledSpec = [PSSpecifier preferenceSpecifierNamed:VDTLoc(self.class, @"Enable memory rule") target:self set:@selector(setResourceRuleValue:specifier:) get:@selector(readResourceRuleValue:) detail:nil cell:PSSwitchCell edit:nil];
        [memoryEnabledSpec setProperty:(isPreferencesApp?@NO:@YES) forKey:@"enabled"];
        [memoryEnabledSpec setProperty:@NO forKey:@"default"];
        [memoryEnabledSpec setProperty:@"enabled" forKey:@"key"];
        [memoryEnabledSpec setProperty:@"memoryRules" forKey:@"vdtRuleSection"];
        [rootSpecifiers addObject:memoryEnabledSpec];

        PSTextFieldSpecifier* memoryActiveSpec = [PSTextFieldSpecifier preferenceSpecifierNamed:VDTLoc(self.class, @"Active limit") target:self set:@selector(setResourceRuleValue:specifier:) get:@selector(readResourceRuleValue:) detail:nil cell:PSEditTextCell edit:nil];
        [memoryActiveSpec setKeyboardType:UIKeyboardTypeNumbersAndPunctuation autoCaps:UITextAutocapitalizationTypeNone autoCorrection:UITextAutocorrectionTypeNo];
        [memoryActiveSpec setProperty:(isPreferencesApp?@NO:@YES) forKey:@"enabled"];
        [memoryActiveSpec setPlaceholder:@"0"];
        [memoryActiveSpec setProperty:@"active" forKey:@"key"];
        [memoryActiveSpec setProperty:@"memoryRules" forKey:@"vdtRuleSection"];
        [memoryActiveSpec setProperty:VDTLoc(self.class, @"Active limit") forKey:@"label"];
        [memoryActiveSpec setProperty:@"MiB" forKey:@"vdtUnit"];
        [rootSpecifiers addObject:memoryActiveSpec];

        PSTextFieldSpecifier* memoryInactiveSpec = [PSTextFieldSpecifier preferenceSpecifierNamed:VDTLoc(self.class, @"Inactive limit") target:self set:@selector(setResourceRuleValue:specifier:) get:@selector(readResourceRuleValue:) detail:nil cell:PSEditTextCell edit:nil];
        [memoryInactiveSpec setKeyboardType:UIKeyboardTypeNumbersAndPunctuation autoCaps:UITextAutocapitalizationTypeNone autoCorrection:UITextAutocorrectionTypeNo];
        [memoryInactiveSpec setProperty:(isPreferencesApp?@NO:@YES) forKey:@"enabled"];
        [memoryInactiveSpec setPlaceholder:@"0"];
        [memoryInactiveSpec setProperty:@"inactive" forKey:@"key"];
        [memoryInactiveSpec setProperty:@"memoryRules" forKey:@"vdtRuleSection"];
        [memoryInactiveSpec setProperty:VDTLoc(self.class, @"Inactive limit") forKey:@"label"];
        [memoryInactiveSpec setProperty:@"MiB" forKey:@"vdtUnit"];
        [rootSpecifiers addObject:memoryInactiveSpec];
        [memoryEnabledSpec setProperty:@[memoryActiveSpec, memoryInactiveSpec] forKey:@"vdtDisclosureRows"];

        //Reclaim priority rule
        PSSpecifier *jetsamGroupSpec = [PSSpecifier preferenceSpecifierNamed:VDTLoc(self.class, @"Reclaim priority") target:nil set:nil get:nil detail:nil cell:PSGroupCell edit:nil];
        [jetsamGroupSpec setProperty:VDTLoc(self.class, @"Higher bands are reclaimed later; 0 = idle.") forKey:@"footerText"];
        [rootSpecifiers addObject:jetsamGroupSpec];

        PSSpecifier *jetsamEnabledSpec = [PSSpecifier preferenceSpecifierNamed:VDTLoc(self.class, @"Enable reclaim priority rule") target:self set:@selector(setResourceRuleValue:specifier:) get:@selector(readResourceRuleValue:) detail:nil cell:PSSwitchCell edit:nil];
        [jetsamEnabledSpec setProperty:(isPreferencesApp?@NO:@YES) forKey:@"enabled"];
        [jetsamEnabledSpec setProperty:@NO forKey:@"default"];
        [jetsamEnabledSpec setProperty:@"enabled" forKey:@"key"];
        [jetsamEnabledSpec setProperty:@"jetsamRules" forKey:@"vdtRuleSection"];
        [rootSpecifiers addObject:jetsamEnabledSpec];

        PSTextFieldSpecifier* jetsamBandSpec = [PSTextFieldSpecifier preferenceSpecifierNamed:VDTLoc(self.class, @"Priority band") target:self set:@selector(setResourceRuleValue:specifier:) get:@selector(readResourceRuleValue:) detail:nil cell:PSEditTextCell edit:nil];
        [jetsamBandSpec setKeyboardType:UIKeyboardTypeNumbersAndPunctuation autoCaps:UITextAutocapitalizationTypeNone autoCorrection:UITextAutocorrectionTypeNo];
        [jetsamBandSpec setProperty:(isPreferencesApp?@NO:@YES) forKey:@"enabled"];
        [jetsamBandSpec setPlaceholder:@"16"];
        [jetsamBandSpec setProperty:@"priority" forKey:@"key"];
        [jetsamBandSpec setProperty:@"jetsamRules" forKey:@"vdtRuleSection"];
        [jetsamBandSpec setProperty:VDTLoc(self.class, @"Priority band") forKey:@"label"];
        [rootSpecifiers addObject:jetsamBandSpec];
        [jetsamEnabledSpec setProperty:@[jetsamBandSpec] forKey:@"vdtDisclosureRows"];

        if ([self configurationType] == VDTConfigTypeExtension) {
            // Same shape as the CPU and nice follow sections: the group name
            // states the current state, the footer explains following.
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
    _advancedLinkSpecifier = link;
    return @[group, link];
}

- (id)vdtAdvancedSummary:(PSSpecifier *)specifier {
    (void)specifier;
    BOOL on = NO;
    for (NSString *section in @[@"memoryRules", @"jetsamRules"]) {
        id value = valueForProcessResourceRuleKey([self validIdentifier], @"enabled", @NO, [self configurationType], section);
        if ([value isKindOfClass:NSNumber.class] && [value boolValue]) on = YES;
    }
    return on ? VDTLoc(self.class, @"On") : VDTLoc(self.class, @"Off");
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

- (void)presentResourceRuleError:(NSString *)title message:(NSString *)message {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title message:message
        preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:VDTLoc(self.class, @"OK")
        style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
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

- (id)readResourceRuleValue:(PSSpecifier*)specifier{
    NSString *key = [specifier propertyForKey:@"key"];
    NSString *section = [specifier propertyForKey:@"vdtRuleSection"];
    if (!VDTResourceRuleFieldIsValid(key, section)) return [specifier propertyForKey:@"default"];
    return valueForProcessResourceRuleKey([self validIdentifier], key, [specifier propertyForKey:@"default"], [self configurationType], section);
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
    BOOL throttle = [policy respondsToSelector:@selector(integerValue)]
        && [policy integerValue] == (NSInteger)VDTViolationPolicyThrottle;
    NSInteger maximum = throttle ? 255 : 100;
    if (number && number.integerValue <= maximum) return nil;
    return throttle ? VDTLoc(self.class, @"Throttle accepts a whole number from 1 to 255.")
        : VDTLoc(self.class, @"Terminate accepts a whole number from 1 to 100.");
}

- (void)setProcessConfigValue:(id)value specifier:(PSSpecifier*)specifier{
    NSString *key = [specifier propertyForKey:@"key"];

    if ([key isEqualToString:@"percentage"] || [key isEqualToString:@"interval"]) {
        NSString *problem = [self vdtCPUFieldError:key value:value];
        if (problem) {
            // Same pattern as resource rules: nothing is saved, the field rereads the stored value.
            [self reloadSpecifier:specifier animated:NO];
            [self presentResourceRuleError:VDTLoc(self.class, @"Invalid value") message:problem];
            return;
        }
    }
    
    void (^setValueBlock)() = ^{
        setValueForProcessConfigKey([self validIdentifier], key, value, [self configurationType]);
        if ([key isEqualToString:@"enabled"]) [self vdtSyncDisclosureForToggle:self->_enabledSpecifier];
        
        UIViewController *parentController = (UIViewController *)[self valueForKey:@"_parentController"];
        
        switch ([self configurationType]) {
            case VDTConfigTypeApp:{
                [(VDTApplicationListSubcontrollerController *)parentController reloadSpecifier:[(VDTApplicationListSubcontrollerController *)parentController specifierForApplicationWithIdentifier:[self validIdentifier]] animated:NO];
                break;
            }
            case VDTConfigTypeDaemon:{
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
    };
    
    if ([key isEqualToString:@"enabled"]){
        if ([self shouldAskForConsent:[self validIdentifier]] && [value boolValue]){
            [self presentConsentPromptForProcess:[self validIdentifier] block:setValueBlock];
            return;
        }else{
            setValueBlock();
            return;
        }
    }else if ([key isEqualToString:@"violationPolicy"]){
        switch ([value unsignedLongValue]) {
            case VDTViolationPolicyMonitorAndTerminate:
                [_intervalSpecifier setProperty:@YES forKey:@"enabled"];
                break;
            case VDTViolationPolicyThrottle:
                [_intervalSpecifier setProperty:@NO forKey:@"enabled"];
                break;
            default:
                break;
        }
        [self reloadSpecifier:_intervalSpecifier animated:YES];
    }
    setValueBlock();
}

- (id)readProcessConfigValue:(PSSpecifier*)specifier{
    NSString *key = [specifier propertyForKey:@"key"];
    id value = valueForProcessConfigKey([self validIdentifier], key, [specifier propertyForKey:@"default"], [self configurationType]);
    if ([key isEqualToString:@"violationPolicy"]){
        switch ([value unsignedLongValue]) {
            case VDTViolationPolicyMonitorAndTerminate:
                [_intervalSpecifier setProperty:@YES forKey:@"enabled"];
                break;
            case VDTViolationPolicyThrottle:
                [_intervalSpecifier setProperty:@NO forKey:@"enabled"];
                break;
            default:
                break;
        }
        [self reloadSpecifier:_intervalSpecifier animated:YES];
    }
    return value;
}

@end
