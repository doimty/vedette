// Copyright (c) 2026 Vedette contributors.
// SPDX-License-Identifier: MIT

#import "VDTListPresentation.h"
#import "VDTListOrder.h"
#import "VDTLocalization.h"
#import "../VDTNiceShared.h"
#import <CoreFoundation/CoreFoundation.h>

static BOOL VDTListStrictEnabled(id value) {
    return [value isKindOfClass:[NSNumber class]]
        && CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID()
        && CFBooleanGetValue((__bridge CFBooleanRef)value);
}

BOOL VDTListConfigurationEnabled(NSString *identifier, VDTConfigType type, NSDictionary *prefs) {
    if (![identifier isKindOfClass:[NSString class]] || identifier.length == 0 ||
        (type != VDTConfigTypeApp && type != VDTConfigTypeDaemon && type != VDTConfigTypeExtension)) return NO;
    // Even a caller without a snapshot must not mix four disk generations.
    NSDictionary *snapshot = prefs ?: getPrefs();
    id value = valueForProcessConfigKeyWithPrefs(identifier, @"enabled", nil, type, snapshot);
    // Preserve the legacy CPU switch's NSNumber/NSString boolValue semantics.
    BOOL cpuEnabled = ([value isKindOfClass:[NSNumber class]] || [value isKindOfClass:[NSString class]])
        ? [value boolValue] : NO;
    // These are independent saved switches, not inherited or applied state.
    BOOL niceEnabled = VDTListStrictEnabled(valueForProcessConfigKeyWithPrefs(
        identifier, VDT_NICE_ENABLED_KEY, @NO, type, snapshot));
    BOOL memoryEnabled = VDTListStrictEnabled(valueForProcessResourceRuleKeyWithPrefs(
        identifier, @"enabled", @NO, type, @"memoryRules", snapshot));
    BOOL jetsamEnabled = VDTListStrictEnabled(valueForProcessResourceRuleKeyWithPrefs(
        identifier, @"enabled", @NO, type, @"jetsamRules", snapshot));
    return cpuEnabled || niceEnabled || memoryEnabled || jetsamEnabled;
}

NSString *VDTListExtensionSubtitleKey(NSString *identifier, NSDictionary *prefs) {
    NSDictionary *snapshot = prefs ?: getPrefs();
    BOOL cpuOwn = VDTHasProcessConfig(identifier, VDTConfigTypeExtension, snapshot);
    BOOL enabled = VDTListConfigurationEnabled(identifier, VDTConfigTypeExtension, snapshot);
    // Any rule of the extension's own (CPU, nice, memory or reclaim priority)
    // makes it independent, matching the detail page's "Follows app" chip;
    // CPU alone used to decide, so a nice-only extension read "Follows app".
    BOOL own = cpuOwn || VDTNiceHasIndependentRule(identifier, VDTConfigTypeExtension, snapshot)
        || VDTHasProcessResourceRule(identifier, VDTConfigTypeExtension, @"memoryRules", snapshot)
        || VDTHasProcessResourceRule(identifier, VDTConfigTypeExtension, @"jetsamRules", snapshot);
    // Short status labels; the list groups enabled rules separately.
    if (enabled) return own ? @"Independent · On" : @"Follows app · On";
    return own ? @"Independent · Off" : @"Follows app";
}

NSUInteger VDTListEnabledRuleCount(VDTConfigType type, NSDictionary *prefs) {
    NSDictionary *snapshot = [prefs isKindOfClass:[NSDictionary class]] ? prefs : getPrefs();
    NSString *section = type == VDTConfigTypeApp ? @"appConfigs" : type == VDTConfigTypeDaemon ? @"daemonConfigs" : @"extensionConfigs";
    NSString *key = type == VDTConfigTypeApp ? @"bundleIdentifier" : type == VDTConfigTypeDaemon ? @"daemonName" : @"extensionIdentifier";
    NSMutableSet<NSString *> *identifiers = [NSMutableSet set];
    for (NSString *name in @[section, @"memoryRules", @"jetsamRules"]) {
        id rows = snapshot[name];
        if (![rows isKindOfClass:[NSArray class]]) continue;
        for (id row in (NSArray *)rows) {
            if (![row isKindOfClass:[NSDictionary class]]) continue;
            id identifier = ((NSDictionary *)row)[key];
            if ([identifier isKindOfClass:[NSString class]] && [identifier length]) [identifiers addObject:identifier];
        }
    }
    NSUInteger count = 0;
    for (NSString *identifier in identifiers)
        if (VDTListConfigurationEnabled(identifier, type, snapshot)) ++count;
    return count;
}

static int VDTCompareListNames(size_t left, size_t right, void *context) {
    NSArray<PSSpecifier *> *rows = (__bridge NSArray *)context;
    NSString *leftName = rows[left].name ?: @"";
    NSString *rightName = rows[right].name ?: @"";
    return (int)[leftName localizedCaseInsensitiveCompare:rightName];
}

NSMutableArray<PSSpecifier *> *VDTGroupedListSpecifiers(
    NSArray<PSSpecifier *> *source, NSString *identityKey, VDTConfigType type,
    Class localizationClass, BOOL (^matchesSearch)(PSSpecifier *), NSString *emptyTextKey) {
    NSMutableArray<PSSpecifier *> *rows = [NSMutableArray new];
    for (PSSpecifier *specifier in source) {
        if (specifier.cellType == PSGroupCell) continue;
        id identifier = [specifier propertyForKey:identityKey];
        if (![identifier isKindOfClass:[NSString class]] || [identifier length] == 0) continue;
        [rows addObject:specifier];
    }

    // One disk snapshot per rebuild, so sorting cannot mix old/new settings.
    NSDictionary *prefs = getPrefs();
    NSMutableData *itemsData = [NSMutableData dataWithLength:rows.count * sizeof(VDTListOrderItem)];
    NSMutableData *orderData = [NSMutableData dataWithLength:rows.count * sizeof(size_t)];
    VDTListOrderItem *items = itemsData.mutableBytes;
    size_t *order = orderData.mutableBytes;
    for (NSUInteger index = 0; index < rows.count; ++index) {
        PSSpecifier *specifier = rows[index];
        NSString *identifier = [specifier propertyForKey:identityKey];
        [specifier setProperty:prefs forKey:@"vdtListPrefsSnapshot"];
        items[index] = (VDTListOrderItem){identifier.UTF8String,
            VDTListConfigurationEnabled(identifier, type, prefs),
            matchesSearch ? matchesSearch(specifier) : YES};
    }
    size_t enabledCount = 0;
    size_t count = VDTListBuildOrder(items, rows.count, order, &enabledCount,
                                    VDTCompareListNames, (__bridge void *)rows);
    NSMutableArray<PSSpecifier *> *result = [NSMutableArray new];
    for (size_t index = 0; index < count; ++index) {
        if (index == 0 || index == enabledCount) {
            PSSpecifier *group = [PSSpecifier emptyGroupSpecifier];
            group.name = index < enabledCount
                ? [NSString stringWithFormat:VDTLoc(localizationClass, @"Enabled · %lu"), (unsigned long)enabledCount]
                : VDTLoc(localizationClass, @"Other");
            [result addObject:group];
        }
        [result addObject:rows[order[index]]];
    }
    if (count == 0) {
        PSSpecifier *emptyGroup = [PSSpecifier emptyGroupSpecifier];
        [emptyGroup setProperty:VDTLoc(localizationClass, emptyTextKey) forKey:@"footerText"];
        [result addObject:emptyGroup];
    }
    return result;
}
