#!/usr/bin/env python3
"""Extension integration + exact legacy source freezes (not UIKit/device tests).

Evidence assertions are function-scoped. Mutants must change real source once
and be rejected by the relevant evidence gate, not merely by a missing field
or a self-hash. Old CPU/UI logic also remains byte-equal after exact projection.
"""
import json
import re
import subprocess
import unittest
from vedetted_delta import pre_vedetted_text
from extension_projection import (
    ROOT, APPEX_BASE, RELEASE_BASE, REVIEWED_PATHS, CI_PATH, baseline_bytes,
    assert_ui21_freeze, assert_release_freeze,
    function_source, projected_bytes, reviewed_regions,
)

SHARED = 'VDTShared.mm'
MANAGER = 'VDTProcessManager.mm'
DETAIL = 'vedetteprefs/VDTProcessConfiguration.m'
LIST = 'vedetteprefs/VDTExtensionListController.m'
METADATA = 'VDTBundleIdentity.mm'
SOURCES = [SHARED, 'VDTShared.h', MANAGER, DETAIL, LIST, METADATA,
           'vedetteprefs/VDTExtensionCatalog.m',
           'Vedette.xm', 'vedetteprefs/VDTRootListController.m', 'vedetteprefs/VDTListPresentation.m']


def has(text, *tokens):
    for token in tokens:
        assert token in text, 'missing extension evidence: ' + token


def storage_contract(sources):
    h = sources['VDTShared.h']
    has(h, 'VDTConfigTypeApp = 0,', 'VDTConfigTypeDaemon = 1,', 'VDTConfigTypeExtension = 2')
    shared = sources[SHARED]
    for signature, pairs in (
        ('static NSString *VDTConfigIdentifier', [('App', 'bundleIdentifier'), ('Daemon', 'daemonName'), ('Extension', 'extensionIdentifier')]),
        ('static NSString *VDTConfigSection', [('App', 'appConfigs'), ('Daemon', 'daemonConfigs'), ('Extension', 'extensionConfigs')]),
    ):
        body = function_source(shared, signature)
        for kind, key in pairs: has(body, 'case VDTConfigType' + kind + ': return @"' + key + '";')
        has(body, 'default: return nil;')
    getter = function_source(shared, 'id valueForProcessConfigKeyWithPrefs')
    setter = function_source(shared, 'void setValueForProcessConfigKeyWithPrefs')
    has(getter, 'if (!identifierKey || !sectionKey) return defaultValue;', 'VDTConfigArray(source[sectionKey])')
    has(setter, 'if (!identifierKey || !sectionKey) return;', 'setValueForKeyWithPrefs(sectionKey, configs, source);')
    presence = function_source(shared, 'BOOL VDTHasProcessConfig')
    has(presence, 'if (!sectionKey || !identifierKey) return NO;',
        '[value isEqualToString:identifier]',
        '(type != VDTConfigTypeExtension || VDTProcessConfigHasCPUFields(raw))) return YES;')
    assert '@"enabled"' not in presence, 'disabled override must still be present'
    remove = function_source(shared, 'void VDTRemoveProcessConfig')
    has(remove, 'if (!sectionKey || !identifierKey) return;', 'for (id raw in VDTConfigArray(source[sectionKey]))',
        'removed = YES;', '[remaining addObject:raw];', 'if (removed) setValueForKeyWithPrefs(sectionKey, remaining, source);')
    assert 'break;' not in remove, 'inheritance must remove ALL duplicate overrides'
    has(remove, '(void)VDTRemoveExtensionCPUConfigReportingResult(identifier);')
    cpu_remove = function_source(shared, 'BOOL VDTRemoveExtensionCPUConfigReportingResult')
    has(cpu_remove, 'for (id raw in rawSection)', 'entry.count > 1',
        '[entry removeObjectForKey:key];', 'return VDTSavePrefsReportingResult(prefs);')
    assert 'break;' not in cpu_remove, 'CPU Follow must clear every duplicate CPU override'
    save = function_source(shared, 'void setValueForKeyWithPrefs')
    has(save, '[newPrefs writeToFile:PREFS_PATH atomically:YES];',
        'CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),', '(CFStringRef)PREFS_CHANGED_NN,')


def resolution_contract(sources):
    pm = sources[MANAGER]
    normalized = function_source(pm, 'NSArray<NSDictionary *>* vdt_configs_from_prefs')
    has(normalized, 'configs_from_section(validatedPrefs, @"extensionConfigs", @"extensionIdentifier",\n                                                     VDTConfigTypeExtension, globallyEnabled)')
    split = function_source(pm, 'static void split_configs')
    has(split, 'else if (type == VDTConfigTypeExtension)', 'if (!extensionConfigsById[identifier]) extensionConfigsById[identifier] = config;',
        'else if (type == VDTConfigTypeDaemon)')
    assert not re.search(r'else\s*\{', split), 'unknown types cannot become daemons'
    target = function_source(pm, 'static NSDictionary *target_for_pid')
    has(target, 'NSString *extensionPath', 'if (ruleChoice == VDTBundleRuleDaemon && daemonConfigs.count > 0)')
    classification = target[target.index('NSString *extensionPath'):target.index('if (ruleChoice == VDTBundleRuleDaemon')]
    has(classification, 'VDTNearestBundlePath(executablePath, @"appex")', 'VDTReadExtensionBundleInfo(extensionPath, executablePath)',
        'vdt_nonEmptyString(extensionInfo[@"extensionIdentifier"])',
        'extensionIdentifier ? extensionConfigsById[extensionIdentifier] : nil',
        '(!extensionPath || (extensionIdentifier && !extensionConfig))',
        'VDTChooseBundleRule(bundlePath != nil, extensionPath != nil,\n        extensionIdentifier != nil, extensionConfig != nil, appConfig != nil)',
        'if (ruleChoice == VDTBundleRuleExtension)', 'matched = extensionConfig;', 'matchedName = extensionIdentifier;',
        'else if (ruleChoice == VDTBundleRuleApp)')
    assert 'VDTConfigEnabledKey' not in classification, 'explicit off/invalid cannot fall back to App'
    has(target, 'if (ruleChoice == VDTBundleRuleDaemon && daemonConfigs.count > 0)',
        'if (!matched && !hasResourceIntent) return nil;', 'NSNumber *policy = enabled ? vdt_number(matched[VDTConfigPolicyKey]) : @(VDTViolationPolicyNone);')
    for signature in ('NSArray<NSDictionary *>* vdt_resolve_targets', 'NSArray<NSDictionary *>* vdt_targets_for_pid'):
        scan = function_source(pm, signature)
        has(scan, 'NSMutableDictionary<NSString *, NSDictionary *> *extensionConfigsById = [NSMutableDictionary dictionary];',
            'split_configs(configs, appConfigsById, extensionConfigsById, daemonConfigs);',
            'target_for_pid(pid, appConfigsById, extensionConfigsById, daemonConfigs, resourceMaps)')
        assert 'if (appConfigsById.count == 0 && daemonConfigs.count == 0)' not in scan, 'extension-only configs must reach PID matching'
    scan = function_source(pm, 'NSArray<NSDictionary *>* vdt_resolve_targets')
    has(scan, 'if (appConfigsById.count == 0 && extensionConfigsById.count == 0 && daemonConfigs.count == 0 &&\n        resource_maps_empty(resourceMaps)) return @[];')
    one = function_source(pm, 'NSArray<NSDictionary *>* vdt_targets_for_pid')
    has(one, 'return target ? @[target] : @[];')


def metadata_contract(sources):
    info = function_source(sources[METADATA], 'NSDictionary<NSString *, NSString *> *VDTReadExtensionBundleInfo')
    has(info, '[bundlePath hasPrefix:@"/"]', '[bundlePath.pathExtension caseInsensitiveCompare:@"appex"] != NSOrderedSame',
        '[raw isKindOfClass:[NSDictionary class]]', 'valid_string(info[@"CFBundleIdentifier"])',
        '!VDTBundleExecutableNameIsValid(name.UTF8String)', '![extension isKindOfClass:[NSDictionary class]]',
        '!valid_string(((NSDictionary *)extension)[@"NSExtensionPointIdentifier"])',
        'fileExistsAtPath:expectedPath isDirectory:&isDirectory] || isDirectory',
        '![expectedPath isEqualToString:executablePath]', '@"extensionIdentifier": identifier', '@"executablePath": expectedPath')


def ui_contract(sources):
    source = sources[LIST]
    catalog = sources['vedetteprefs/VDTExtensionCatalog.m']
    records = function_source(catalog, 'static NSArray *VDTScanExtensions')
    has(records, 'respondsToSelector:@selector(defaultWorkspace)', 'respondsToSelector:@selector(allApplications)',
        'respondsToSelector:@selector(bundleURL)', 'stringByAppendingPathComponent:@"PlugIns"',
        'contentsOfDirectoryAtPath:pluginsPath', 'VDTReadExtensionBundleInfo(path, nil)',
        'if (!identifier || byIdentifier[identifier]) continue;', 'byIdentifier[identifier] = [record copy];')
    for token in ('enumeratorAtPath:', 'enumeratorAtURL:', 'subpathsAtPath:'): assert token not in catalog, 'no recursive scanning'
    refresh = function_source(catalog, '- (void)beginScanWithFallback:')
    stages = ['VDTListCatalogEnsure(', 'dispatch_async(dispatch_get_global_queue(', 'VDTScanExtensions();',
              'dispatch_async(dispatch_get_main_queue(),', 'VDTListCatalogComplete(', 'self->_records = [records copy];']
    has(refresh, *stages)
    positions = [refresh.index(stage) for stage in stages]
    assert positions == sorted(positions), 'enumeration must be background, publication main'
    has(catalog, 'VDTListCatalogInvalidate(&_state)', 'applicationsDidInstall:', 'applicationsDidUninstall:')
    marshal = function_source(catalog, '- (void)refresh')
    has(marshal, 'if (!NSThread.isMainThread)', 'dispatch_async(dispatch_get_main_queue(), ^{ [self refresh]; }); return;')
    appear = function_source(source, '- (void)viewWillAppear:')
    has(appear, 'ensureLoaded]')
    assert 'refreshExtensionRecords' not in appear, 'warm opening must not force a directory refresh'
    display = function_source(source, '- (void)reloadSpecifiers')
    has(display, 'if (!self.catalogVisible) return;', '[super reloadSpecifiers];')
    specifiers = function_source(source, '- (NSArray *)specifiers')
    has(specifiers, 'VDTGroupedListSpecifiers(rows, @"extensionIdentifier", VDTConfigTypeExtension,',
        'setProperty:@(VDTConfigTypeExtension) forKey:@"configurationType"',
        '[row.name localizedStandardContainsString:query]',
        '[[row propertyForKey:@"extensionIdentifier"] localizedStandardContainsString:query]',
        '[[row propertyForKey:@"containingAppName"] localizedStandardContainsString:query]')
    preview = function_source(source, '- (id)previewStringForSpecifier')
    has(preview, 'VDTListExtensionSubtitleKey(identifier, prefs)')
    subtitle = function_source(sources['vedetteprefs/VDTListPresentation.m'], 'NSString *VDTListExtensionSubtitleKey')
    has(subtitle, 'VDTHasProcessConfig(identifier, VDTConfigTypeExtension, snapshot)',
        'VDTListConfigurationEnabled(identifier, VDTConfigTypeExtension, snapshot)',
        '@"Follows app"', '@"Independent · Off"', '@"Independent · On"',
        '@"Follows app · On"', '@"Follows app · Off"')
    detail = sources[DETAIL]
    button = function_source(detail, '- (void)confirmFollowContainingApp')
    has(button, 'if ([self configurationType] != VDTConfigTypeExtension) return;', 'UIAlertActionStyleDestructive',
        'BOOL saved = VDTRemoveExtensionCPUConfigReportingResult([owner validIdentifier]);',
        'if (!saved)', '@"CPU rule save failed"',
        'reloadExtensionRule:[owner validIdentifier]', '[owner reloadSpecifiers];')
    has(detail, '[inheritance setButtonAction:@selector(confirmFollowContainingApp)];', 'case VDTConfigTypeExtension:',
        'propertyForKey:@"extensionIdentifier"')
    root = sources['vedetteprefs/VDTRootListController.m']
    has(root, 'detail:VDTExtensionListController.class cell:PSLinkCell edit:nil]', '[rootSpecifiers addObject:extensionListSpec];')
    for forbidden in ('scheduledTimer', 'dispatch_source_create', 'NSURLSession', ' appearance]'):
        assert forbidden not in source, 'no polling/network/global UI change'


def parse_strings(source):
    pattern = r'("(?:[^"\\]|\\.)*")\s*=\s*("(?:[^"\\]|\\.)*")\s*;'
    pairs = re.findall(pattern, source)
    assert not re.sub(pattern, '', source).strip(), 'invalid strings syntax'
    result = {}
    for key, value in pairs:
        key, value = json.loads(key), json.loads(value)
        assert key not in result, 'duplicate translation key'
        result[key] = value
    return result


def localization_contract(path, source):
    old = parse_strings(baseline_bytes(path).decode())
    now = parse_strings(source)
    # These two labels are used as Boolean answers in diagnostics, not as
    # confirmation buttons. Keep the exception explicit; every other legacy
    # value remains frozen against the original baseline.
    reviewed = {'No': '否', 'Yes': '是'} if '/zh-Hans.lproj/' in path else {}
    # UI polish: the search placeholder is a plain verb, units use full-width
    # parentheses and Jetsam is called 回收优先级 in every visible string.
    if '/zh-Hans.lproj/' in path:
        reviewed.update({
            'Search': '搜索',
            'Active limit (MiB)': '活跃上限（MiB）',
            'Inactive limit (MiB)': '非活跃上限（MiB）',
            "Remove only this extension's CPU settings and follow its app? Nice, memory and Jetsam rules will be kept.":
                '仅删除此扩展的 CPU 设置并恢复跟随所属 App？nice、内存和回收优先级规则将保留。',
            "Remove only this extension's nice settings and follow its app? CPU, memory and Jetsam rules will be kept.":
                '仅删除此扩展的 nice 设置并恢复跟随所属 App？CPU、内存和回收优先级规则将保留。',
        })
    # About page: the upstream credit lines are no longer shown, so their
    # now-unused keys were removed on review. They must stay absent.
    removed = frozenset({
        'Built on Vedette by udevs. Interface by doimty.',
        'Created by udevs',
        'Vedette by udevs. App lists use AltList; daemon discovery is based on Choicy. This interface is maintained by doimty.',
    })
    for key, value in old.items():
        if key in removed:
            assert key not in now, 'removed credit key returned: ' + key
            continue
        assert now.get(key) == reviewed.get(key, value), 'legacy translation changed: ' + key
    assert 'App extensions' in now and 'Follow containing app' in now, 'extension labels missing'


def extension_evidence(sources):
    storage_contract(sources)
    resolution_contract(sources)
    metadata_contract(sources)
    ui_contract(sources)


class ExtensionContracts(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.sources = {name: (ROOT / name).read_text() for name in SOURCES}

    def test_reviewed_regions_preserve_release_and_legacy_ui21(self):
        self.assertGreaterEqual(sum(len(v) for v in reviewed_regions().values()), 15)
        for name in REVIEWED_PATHS:
            with self.subTest(file=name):
                assert_release_freeze(name)
                if not name.endswith('Localizable.strings'):
                    assert_ui21_freeze(name)
        assert_ui21_freeze(CI_PATH)
        assert_release_freeze('ci/stage_release.py')

    def test_storage_types_and_presence_remove_notifications(self): storage_contract(self.sources)
    def test_two_pid_entries_precedence_and_no_daemon_fallback(self): resolution_contract(self.sources)
    def test_validated_extension_metadata_and_executable(self): metadata_contract(self.sources)
    def test_native_ui_enumeration_search_and_inheritance_wiring(self): ui_contract(self.sources)

    def test_every_published_production_source_preserves_release(self):
        names = subprocess.check_output(['git', 'ls-tree', '-r', '--name-only', RELEASE_BASE], cwd=ROOT, text=True).splitlines()
        for name in names:
            if name.startswith('tests/'): continue
            if name.endswith(('.h', '.c', '.m', '.mm', '.xm', '.plist', '.strings')) or name in (
                    'control', 'Makefile', 'vedetteprefs/Makefile', 'ci/stage_release.py') or name.startswith(('layout/', 'layout-rootless/')):
                with self.subTest(file=name): assert_release_freeze(name)

    def test_legacy_english_chinese_keys_and_values_cannot_change(self):
        for language in ('en', 'zh-Hans'):
            path = 'vedetteprefs/Resources/' + language + '.lproj/Localizable.strings'
            source = (ROOT / path).read_text()
            localization_contract(path, source)
            broken = source.replace('"Enable Vedette" = ', '"Changed old key" = ', 1)
            self.assertNotEqual(broken, source)
            with self.assertRaises(AssertionError): localization_contract(path, broken)
            marker = re.search(r'"Enable Vedette"\s*=\s*"[^"]*";', source)[0]
            broken = source.replace(marker, '"Enable Vedette" = "changed old value";', 1)
            with self.assertRaises(AssertionError): localization_contract(path, broken)
            if language == 'zh-Hans':
                for label, correct, wrong in (('No', '否', '取消'), ('Yes', '是', '确定')):
                    current = '"' + label + '" = "' + correct + '";'
                    self.assertEqual(source.count(current), 1)
                    broken = source.replace(current, '"' + label + '" = "' + wrong + '";', 1)
                    with self.assertRaises(AssertionError): localization_contract(path, broken)

    def test_source_mutations_are_rejected_by_extension_evidence(self):
        mutations = [
            ('VDTShared.h', 'VDTConfigTypeExtension = 2', 'VDTConfigTypeExtension = 3'),
            (SHARED, 'default: return nil;', 'default: return @"daemonName";'),
            (SHARED, 'if (!identifierKey || !sectionKey) return defaultValue;', 'if (!identifierKey && !sectionKey) return defaultValue;'),
            (SHARED, 'removed = YES;', 'removed = YES; break;'),
            (MANAGER, 'if (!extensionConfigsById[identifier]) extensionConfigsById[identifier] = config;', 'extensionConfigsById[identifier] = config;'),
            (MANAGER, 'VDTNearestBundlePath(executablePath, @"appex")', 'VDTNearestBundlePath(executablePath, @"app")'),
            (MANAGER, 'extensionIdentifier != nil, extensionConfig != nil, appConfig != nil)', 'extensionIdentifier != nil, extensionConfig && [extensionConfig[VDTConfigEnabledKey] boolValue], appConfig != nil)'),
            (MANAGER, 'if (ruleChoice == VDTBundleRuleDaemon && daemonConfigs.count > 0)', 'if (daemonConfigs.count > 0)'),
            (METADATA, '![expectedPath isEqualToString:executablePath]', '![expectedPath hasPrefix:executablePath]'),
            ('vedetteprefs/VDTExtensionCatalog.m', 'dispatch_async(dispatch_get_main_queue(),', 'dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0),'),
            ('vedetteprefs/VDTExtensionCatalog.m', 'if (!identifier || byIdentifier[identifier]) continue;', 'if (!identifier) continue;'),
            (DETAIL, 'BOOL saved = VDTRemoveExtensionCPUConfigReportingResult([owner validIdentifier]);', 'BOOL saved = YES;'),
        ]
        for name, old, new in mutations:
            with self.subTest(file=name, mutant=old):
                altered = dict(self.sources)
                self.assertIn(old, altered[name])
                altered[name] = altered[name].replace(old, new, 1)
                self.assertNotEqual(altered[name], self.sources[name])
                with self.assertRaises(AssertionError): extension_evidence(altered)

    def test_old_logic_mutations_cannot_hide_in_projection(self):
        for name, old, new in [
            (MANAGER, 'percentage <= UINT8_MAX : percentage <= 100', 'percentage <= UINT8_MAX : percentage <= 1000'),
            ('Vedette.xm', 'DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC),\n', 'DISPATCH_TIME_NOW, 1000 * NSEC_PER_MSEC),\n'),
            ('VDTShared.mm', '[newPrefs writeToFile:PREFS_PATH atomically:YES];', '[newPrefs writeToFile:PREFS_PATH atomically:NO];'),
        ]:
            with self.subTest(file=name):
                # Vedette.xm is a 1.2.0 forwarder; mutate its pre-1.2.0 bytes.
                original = pre_vedetted_text(name)
                self.assertEqual(original.count(old), 1)
                with self.assertRaises(AssertionError): assert_ui21_freeze(name, original.replace(old, new, 1))

if __name__ == '__main__':
    unittest.main(verbosity=2)
