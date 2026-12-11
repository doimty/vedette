#import "VDTNicePreferences.h"
#import "../VDTNiceShared.h"
#import "VDTProcessConfiguration.h"
#import "VDTNiceValueListController.h"
#import "VDTLocalization.h"
#import "VDTStyle.h"
#import "../Common.h"
#import <notify.h>
#import <CoreFoundation/CoreFoundation.h>

// Metadata is populated only by the list's verified background enumeration.
static NSString *VDTNiceContainingAppIdentifier(NSString *identifier, NSDictionary *metadata) {
    if (![metadata isKindOfClass:[NSDictionary class]] ||
        ![identifier isKindOfClass:[NSString class]] || identifier.length == 0 ||
        ![metadata[@"extensionIdentifier"] isEqual:identifier]) return nil;
    id host = metadata[@"containingAppIdentifier"];
    return [host isKindOfClass:[NSString class]] && [host length] > 0 ? host : nil;
}

id VDTNicePreferenceValueWithPrefs(NSString *identifier, VDTConfigType type, NSString *key,
    id fallback, NSDictionary *prefs, NSDictionary *extensionMetadata) {
    if (![key isEqualToString:VDT_NICE_ENABLED_KEY] && ![key isEqualToString:VDT_NICE_VALUE_KEY]) return fallback;
    NSDictionary *snapshot = prefs ?: getPrefs();
    NSString *host = VDTNiceContainingAppIdentifier(identifier, extensionMetadata);
    // Use the same field-presence, duplicate and source rules as execution;
    // requestedEnabled is saved state and deliberately excludes the global switch.
    NSDictionary *rule = VDTNiceEffectiveRule(identifier, type, host, snapshot);
    NSString *field = [key isEqualToString:VDT_NICE_ENABLED_KEY] ? @"requestedEnabled" : @"value";
    return rule[field] ?: fallback;
}

@interface VDTNicePreferences () {
    __weak VDTProcessConfiguration *_owner;
    NSMutableArray<PSSpecifier *> *_specifiers;
    PSSpecifier *_enabledSpecifier;
    PSSpecifier *_valueSpecifier;
    PSSpecifier *_inheritanceSpecifier;
    PSSpecifier *_followSpecifier;
    int _notifyToken;
    BOOL _observerRegistered;
    BOOL _buildingSpecifiers;
}
@end

@implementation VDTNicePreferences

- (instancetype)initWithOwner:(VDTProcessConfiguration *)owner {
    self = [super init];
    if (self) {
        _owner = owner;
        _notifyToken = -1;
        __weak VDTNicePreferences *weakSelf = self;
        int status = notify_register_dispatch(VDT_NICE_RESULTS_NOTIFICATION, &_notifyToken,
            dispatch_get_main_queue(), ^(int token) {
                VDTNicePreferences *strongSelf = weakSelf;
                if (!strongSelf) return;
                [strongSelf setPendingStatusAndReload];
                __weak VDTNicePreferences *deferredSelf = strongSelf;
                dispatch_async(dispatch_get_main_queue(), ^{
                    [deferredSelf refreshMatchingStatus];
                });
            });
        _observerRegistered = (status == NOTIFY_STATUS_OK);
    }
    return self;
}

- (void)dealloc {
    if (_observerRegistered && _notifyToken >= 0) notify_cancel(_notifyToken);
}

- (VDTConfigType)configurationType {
    return (VDTConfigType)[_owner vdtNiceConfigurationType];
}

- (NSString *)identifier {
    return [_owner vdtNiceIdentifier] ?: @"";
}

- (BOOL)isProtectedTarget {
    NSString *identifier = self.identifier.lowercaseString;
    if (self.configurationType == VDTConfigTypeApp)
        return [identifier isEqualToString:@"com.apple.preferences"];
    return [@[@"launchd", @"com.apple.launchd", @"runningboardd", @"com.apple.runningboardd"] containsObject:identifier];
}

- (BOOL)isSensitiveTarget {
    NSString *identifier = self.identifier.lowercaseString;
    return [@[@"springboard", @"sb", @"com.apple.springboard", @"backboardd",
        @"com.apple.backboardd", @"xpcproxy", @"com.apple.xpcproxy", @"sshd"] containsObject:identifier];
}

- (BOOL)isEnabledValue:(id)value {
    return [value isKindOfClass:[NSNumber class]]
        && CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID()
        && CFBooleanGetValue((__bridge CFBooleanRef)value);
}

- (BOOL)storedNiceEnabled {
    id value = VDTNicePreferenceValueWithPrefs(self.identifier, self.configurationType,
        VDT_NICE_ENABLED_KEY, @NO, getPrefs(), [_owner.specifier propertyForKey:@"vdtExtensionMetadata"]);
    return [self isEnabledValue:value];
}

- (void)updateProtectedSwitchAvailability {
    if (!_enabledSpecifier) return;
    [_enabledSpecifier setProperty:@(![self isProtectedTarget] || [self storedNiceEnabled]) forKey:@"enabled"];
}

- (NSArray<PSSpecifier *> *)specifiers {
    if (!_specifiers) {
        _specifiers = [NSMutableArray array];
        _buildingSpecifiers = YES;
        PSSpecifier *niceGroup = [PSSpecifier preferenceSpecifierNamed:VDTLoc(self.class, @"Scheduling priority (nice)")
            target:nil set:nil get:nil detail:nil cell:PSGroupCell edit:nil];
        NSString *footer = [self isProtectedTarget]
            ? VDTLoc(self.class, @"Nice cannot be enabled for this protected process. The value can still be saved.")
            : VDTLoc(self.class, @"Lower values mean higher priority; turning it off restores the original value.");
        [niceGroup setProperty:footer forKey:@"footerText"];
        [_specifiers addObject:niceGroup];

        PSSpecifier *enabled = [PSSpecifier preferenceSpecifierNamed:VDTLoc(self.class, @"Enable nice adjustment")
            target:self set:@selector(setPreferenceValue:specifier:) get:@selector(readPreferenceValue:)
            detail:nil cell:PSSwitchCell edit:nil];
        [enabled setProperty:VDTLoc(self.class, @"Enable nice adjustment") forKey:@"label"];
        [enabled setProperty:VDT_NICE_ENABLED_KEY forKey:@"key"];
        [enabled setProperty:@NO forKey:@"default"];
        [enabled setProperty:@(![self isProtectedTarget]) forKey:@"enabled"];
        [enabled setProperty:VDTTile(@"speedometer", [self isProtectedTarget] ? VDTToneMuted : VDTToneAccent, VDTTileSide)
            forKey:@"iconImage"];
        _enabledSpecifier = enabled;
        [self updateProtectedSwitchAvailability];
        [_specifiers addObject:enabled];

        PSSpecifier *value = [PSSpecifier preferenceSpecifierNamed:VDTLoc(self.class, @"Nice value")
            target:self set:@selector(setPreferenceValue:specifier:) get:@selector(readPreferenceValue:)
            detail:[VDTNiceValueListController class] cell:PSLinkListCell edit:nil];
        NSMutableArray<NSNumber *> *values = [NSMutableArray arrayWithCapacity:41];
        NSMutableArray<NSString *> *titles = [NSMutableArray arrayWithCapacity:41];
        for (NSInteger nice = VDTNiceMinimum; nice <= VDTNiceMaximum; nice++) {
            [values addObject:@(nice)];
            [titles addObject:[NSString stringWithFormat:@"%ld", (long)nice]];
        }
        [value setValues:values titles:titles];
        [value setProperty:@0 forKey:@"default"];
        [value setProperty:VDT_NICE_VALUE_KEY forKey:@"key"];
        [value setProperty:VEDETTE_IDENTIFIER forKey:@"defaults"];
        // Protected targets keep the value editable while the switch stays locked.
        if ([self isProtectedTarget])
            [value setProperty:VDTTile(@"slider.horizontal.3", VDTToneMuted, VDTTileSide) forKey:@"iconImage"];
        _valueSpecifier = value;
        [_specifiers addObject:value];
        // The owner shows the value row only while the saved switch is on. A
        // protected target cannot be switched on, so its value stays editable.
        if (![self isProtectedTarget]) {
            [enabled setProperty:@[value] forKey:@"vdtDisclosureRows"];
            [value setProperty:@YES forKey:@"vdtChildRow"];
        }

        if (self.configurationType == VDTConfigTypeExtension) {
            _inheritanceSpecifier = [PSSpecifier emptyGroupSpecifier];
            [_inheritanceSpecifier setProperty:VDTLoc(self.class,
                @"Without its own nice settings, this extension follows its app.") forKey:@"footerText"];
            [_specifiers addObject:_inheritanceSpecifier];
            _followSpecifier = [PSSpecifier preferenceSpecifierNamed:VDTLoc(self.class, @"Follow containing app nice")
                target:self set:nil get:nil detail:nil cell:PSButtonCell edit:nil];
            [_followSpecifier setButtonAction:@selector(confirmFollowContainingAppNice)];
            // Removes a saved override, like the other follow buttons and
            // Reset: destructive red, rendered by the owner controller.
            [_followSpecifier setProperty:@YES forKey:@"vdtDestructive"];
            [_specifiers addObject:_followSpecifier];
            [self updateInheritancePresentation];
        }

        [self refreshMatchingStatus];
        _buildingSpecifiers = NO;
    }
    return _specifiers;
}

- (void)updateInheritancePresentation {
    if (!_inheritanceSpecifier) return;
    BOOL own = VDTNiceHasIndependentRule(self.identifier, self.configurationType, getPrefs());
    _inheritanceSpecifier.name = VDTLoc(self.class, own ? @"Independent nice rule" : @"Nice follows containing app");
    [_followSpecifier setProperty:@(own) forKey:@"enabled"];
    if (!_buildingSpecifiers) {
        [_owner reloadSpecifier:_inheritanceSpecifier animated:NO];
        [_owner reloadSpecifier:_followSpecifier animated:NO];
    }
}

- (void)confirmFollowContainingAppNice {
    if (self.configurationType != VDTConfigTypeExtension) return;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:VDTLoc(self.class, @"Follow the app's nice rule?")
        message:VDTLoc(self.class, @"Remove only this extension's nice settings and follow its app? CPU, memory and reclaim priority rules are kept.")
        preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:VDTLoc(self.class, @"Cancel")
        style:UIAlertActionStyleCancel handler:nil]];
    __weak VDTNicePreferences *weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:VDTLoc(self.class, @"Follow containing app nice")
        style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
            [weakSelf removeIndependentNiceRule];
        }]];
    [_owner presentViewController:alert animated:YES completion:nil];
}

- (void)removeIndependentNiceRule {
    if (self.configurationType != VDTConfigTypeExtension) return;
    NSError *error = nil;
    BOOL saved = VDTNiceRemoveIndependentRule(self.identifier, self.configurationType, &error);
    if (!saved) [self presentSaveError:error];
    [self updateInheritancePresentation];
    [self updateProtectedSwitchAvailability];
    [_owner reloadSpecifier:_enabledSpecifier animated:NO];
    [_owner reloadSpecifier:_valueSpecifier animated:NO];
    if (saved) {
        [self setPendingStatusAndReload];
        [_owner vdtReloadIndependentRules];
    }
}

- (id)readPreferenceValue:(PSSpecifier *)specifier {
    NSString *key = [specifier propertyForKey:@"key"];
    id fallback = [specifier propertyForKey:@"default"];
    if (![key isEqualToString:VDT_NICE_ENABLED_KEY] && ![key isEqualToString:VDT_NICE_VALUE_KEY])
        return fallback;
    id value = VDTNicePreferenceValueWithPrefs(self.identifier, self.configurationType,
        key, fallback, getPrefs(), [_owner.specifier propertyForKey:@"vdtExtensionMetadata"]);
    if ([key isEqualToString:VDT_NICE_ENABLED_KEY]) return @([self isEnabledValue:value]);
    int parsed = 0;
    return VDTNiceParseValue(value, &parsed) ? @(parsed) : @0;
}

- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier {
    NSString *key = [specifier propertyForKey:@"key"];
    if (![key isEqualToString:VDT_NICE_ENABLED_KEY] && ![key isEqualToString:VDT_NICE_VALUE_KEY]) return;
    BOOL enabling = [self isEnabledValue:value];
    if ([key isEqualToString:VDT_NICE_ENABLED_KEY] && enabling && [self isProtectedTarget]) {
        [_owner reloadSpecifier:specifier animated:YES];
        return;
    }
    if ([key isEqualToString:VDT_NICE_VALUE_KEY]) {
        int parsed = 0;
        if (!VDTNiceParseValue(value, &parsed)) {
            [self presentSaveError:nil];
            [_owner reloadSpecifier:specifier animated:YES];
            return;
        }
        value = @(parsed);
    }
    if ([key isEqualToString:VDT_NICE_ENABLED_KEY] && enabling && [self isSensitiveTarget]) {
        [self presentSensitiveProcessConfirmationForSpecifier:specifier value:value];
        return;
    }
    [self saveValue:value key:key specifier:specifier];
}

- (void)presentSensitiveProcessConfirmationForSpecifier:(PSSpecifier *)specifier value:(id)value {
    NSString *title = VDTLoc(self.class, @"Essential process — nice adjustment");
    NSString *message = [NSString stringWithFormat:VDTLoc(self.class,
        @"Changing the nice value of %@ may affect system responsiveness or stability. Continue?"), self.identifier];
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title message:message
        preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:VDTLoc(self.class, @"Cancel")
        style:UIAlertActionStyleCancel handler:^(UIAlertAction *action) {
            [self->_owner reloadSpecifier:specifier animated:YES];
        }]];
    [alert addAction:[UIAlertAction actionWithTitle:VDTLoc(self.class, @"I Understand")
        style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
            [self saveValue:value key:VDT_NICE_ENABLED_KEY specifier:specifier];
        }]];
    [_owner presentViewController:alert animated:YES completion:nil];
}

- (void)saveValue:(id)value key:(NSString *)key specifier:(PSSpecifier *)specifier {
    NSError *error = nil;
    BOOL saved = VDTNiceSavePreference(self.identifier, self.configurationType, key, value, &error);
    if (!saved) {
        [self presentSaveError:error];
        [_owner reloadSpecifier:specifier animated:YES];
        return;
    }
    // A save is only a request. Do not turn this into an applied-success claim.
    [self setPendingStatusAndReload];
    [self updateInheritancePresentation];
    [self updateProtectedSwitchAvailability];
    [_owner reloadSpecifier:specifier animated:NO];
    [_owner vdtReloadIndependentRules];
}

- (void)presentSaveError:(NSError *)error {
    NSString *reason = error.localizedDescription.length ? error.localizedDescription
        : VDTLoc(self.class, @"The preference could not be saved.");
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:VDTLoc(self.class, @"Nice save failed")
        message:reason preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:VDTLoc(self.class, @"OK") style:UIAlertActionStyleDefault handler:nil]];
    [_owner presentViewController:alert animated:YES completion:nil];
}

- (void)requestRetry:(PSSpecifier *)specifier {
    [self requestRetry];
}

- (void)requestRetry {
    [self setPendingStatusAndReload];
    notify_post(VDT_NICE_RETRY_NOTIFICATION);
}

- (void)setPendingStatusAndReload {
    if (!_buildingSpecifiers) [_owner vdtMarkNiceCheckPending];
}

- (void)refreshMatchingStatus {
    if (!_owner) return;
    [self updateInheritancePresentation];
    [self updateProtectedSwitchAvailability];
    if (!_buildingSpecifiers) [_owner vdtNiceCheckDidRefresh];
}

@end
