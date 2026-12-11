#!/usr/bin/env python3
"""Host resource/source contracts, NOT UIKit runtime tests.
The C suite separately executes the production ordering kernel.
"""
import json
import plistlib
import re
import subprocess
import unittest
from pathlib import Path
from extension_projection import projected_bytes, baseline_bytes, APPEX_BASE

ROOT = Path(__file__).resolve().parents[1]
PREFS = ROOT / 'vedetteprefs'
BASELINE = 'd54fc36cb03e75fbe8699099abc747199ae570b6'
# About now lists only the project's own link; the original author's
# PayPal/Twitter/Reddit rows were removed in the UI polish.
DYNAMIC_KEYS = {'Project source', 'Search', 'Follow containing app memory',
                'Follow containing app reclaim priority',
                'Enabled Configurations', 'Other', 'No Results', 'No Applications', 'No Daemons',
                'Unable to load App extensions.', 'Unable to load Daemons.',
                'Refresh failed. Showing the previous list.'}

# These backend bug fixes were reviewed together with the UI change. Pin their
# exact committed bytes, then project the pre-fix source through the historical
# packaging chain. Any later edit to a frozen backend file fails first.
REVIEWED_CORE_BASE = '7412ef9806927d65646eb93bde88f1d266c01888'
REVIEWED_CORE_REVISION = '91872f0b79838e90d18f039468339925ac76929e'
REVIEWED_CORE_PATHS = frozenset({
    'VDTNiceRuntime.mm', 'VDTNiceShared.mm', 'VDTProcessManager.mm',
    'VDTResourceRuntime.mm', 'Vedette.xm', 'layout/DEBIAN/prerm',
    'layout-rootless/DEBIAN/prerm', 'nicectl/main.mm',
    'VDTNicePolicy.c', 'VDTNicePolicy.h', 'VDTNiceRuntime.h', 'VDTResourceRuntime.h',
})
REVIEWED_PREFS_PATHS = frozenset({
    'vedetteprefs/ChoicyPreferences/CHPDaemonList.m',
})
REFRESHED_ENGLISH_OVERRIDES = {
    'Process rules',
    'Remove saved rules and request restoration of system CPU limits.',
    'Enable CPU limits',
    'Check / retry nice',
    'Reclaim short',
    'list.separator',
}


def strip_strings_comments(content):
    result = []
    index = 0
    quoted = False
    escaped = False
    while index < len(content):
        character = content[index]
        if quoted:
            result.append(character)
            if escaped:
                escaped = False
            elif character == '\\':
                escaped = True
            elif character == '"':
                quoted = False
            index += 1
        elif character == '"':
            quoted = True
            result.append(character)
            index += 1
        elif content.startswith('/*', index):
            end = content.find('*/', index + 2)
            assert end >= 0, 'unterminated strings comment'
            result.append('\n' * content[index:end].count('\n'))
            index = end + 2
        elif content.startswith('//', index):
            end = content.find('\n', index + 2)
            if end < 0:
                break
            result.append('\n')
            index = end + 1
        else:
            result.append(character)
            index += 1
    assert not quoted, 'unterminated strings literal'
    return ''.join(result)


def read_strings(path):
    content = strip_strings_comments(path.read_text())
    pattern = r'("(?:[^"\\]|\\.)*")\s*=\s*("(?:[^"\\]|\\.)*")\s*;'
    pairs = re.findall(pattern, content)
    if re.sub(pattern, '', content).strip():
        raise ValueError('Invalid strings syntax')
    result = {}
    for key, value in pairs:
        key, value = json.loads(key), json.loads(value)
        if key in result:
            raise ValueError('Duplicate key: ' + key)
        result[key] = value
    return result


def validate_keys(required, english, chinese, require_english_fallback=True):
    assert set(english) == set(chinese), 'language keys differ'
    assert required <= set(english), 'missing UI translations'
    for key in english:
        assert english[key], 'empty English fallback'
        if require_english_fallback:
            assert english[key] == key, 'English fallback differs'
        assert chinese[key], 'empty translation'
        assert re.findall(r'%(?:\d+\$)?(?:@|lu|ld|d|u)', key) == re.findall(
            r'%(?:\d+\$)?(?:@|lu|ld|d|u)', chinese[key]), 'format placeholder mismatch'
class PreferencesUIContracts(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.base_en = read_strings(PREFS / 'Resources/en.lproj/Localizable.strings')
        cls.base_zh = read_strings(PREFS / 'Resources/zh-Hans.lproj/Localizable.strings')
        cls.refreshed_en = read_strings(PREFS / 'Resources/en.lproj/VedetteUI.strings')
        cls.refreshed_zh = read_strings(PREFS / 'Resources/zh-Hans.lproj/VedetteUI.strings')
        cls.en = {**cls.base_en, **cls.refreshed_en}
        cls.zh = {**cls.base_zh, **cls.refreshed_zh}
        cls.sources = '\n'.join(p.read_text() for p in PREFS.rglob('*.m'))
        cls.required = set(re.findall(r'VDTLoc\([^,]+,\s*@"([^"\n]+)"\)', cls.sources)) | DYNAMIC_KEYS

    def test_localization_keys_and_placeholders(self):
        for table, english, chinese in (
            ('Localizable', self.base_en, self.base_zh),
            ('VedetteUI', self.refreshed_en, self.refreshed_zh),
        ):
            with self.subTest(table=table):
                self.assertEqual(set(english), set(chinese), table + ' language keys differ')
        validate_keys(self.required, self.en, self.zh, require_english_fallback=False)
        # Existing fallbacks remain byte-for-byte identical; only the new table
        # intentionally contains the refreshed, shorter English wording.
        for key, value in self.base_en.items():
            self.assertEqual(value, key, 'English fallback differs')
        self.assertEqual(
            {key for key, value in self.refreshed_en.items() if value != key},
            REFRESHED_ENGLISH_OVERRIDES,
        )

    def test_ui_polish_chinese_copy(self):
        self.assertEqual(self.zh['Search'], '搜索')
        self.assertEqual(self.zh['Per-process CPU, priority and memory control.'], '按进程管理 CPU、优先级与内存')
        self.assertEqual(self.zh['Independent · On'], '独立 · 开启')
        self.assertEqual(self.zh['Follows app · On'], '跟随 App · 开启')
        self.assertEqual(self.zh['Active limit (MiB)'], '活跃上限（MiB）')
        for key, value in self.zh.items():
            with self.subTest(key=key):
                self.assertNotIn('Jetsam', value)  # 回收优先级 in user-visible Chinese
                self.assertNotRegex(value, r'[()]')  # full-width parentheses only

    def test_missing_translation_is_rejected(self):
        broken = dict(self.zh)
        del broken['Enable Vedette']
        with self.assertRaises(AssertionError):
            validate_keys(self.required, self.en, broken, require_english_fallback=False)

    def test_broken_format_is_rejected(self):
        broken = dict(self.zh)
        broken['Failed to reset. %@'] = '错误'
        with self.assertRaises(AssertionError):
            validate_keys(self.required, self.en, broken, require_english_fallback=False)

    def test_bundle_languages(self):
        info = plistlib.loads((PREFS / 'Resources/Info.plist').read_bytes())
        self.assertEqual(info['CFBundleDevelopmentRegion'], 'en')
        self.assertEqual(set(info['CFBundleLocalizations']), {'en', 'zh-Hans'})
        self.assertEqual(info['NSPrincipalClass'], 'VDTRootListController')

    def test_backend_filter_packaging_frozen(self):
        paths = subprocess.check_output(['git', 'ls-tree', '-r', '--name-only', BASELINE], cwd=ROOT, text=True).splitlines()
        for name in paths:
            if name.startswith('vedetteprefs/') or name.startswith('tests/'):
                continue
            expected = subprocess.check_output(['git', 'show', BASELINE + ':' + name], cwd=ROOT)
            if name in REVIEWED_CORE_PATHS:
                reviewed = subprocess.check_output(['git', 'show', REVIEWED_CORE_REVISION + ':' + name], cwd=ROOT)
                self.assertEqual((ROOT / name).read_bytes(), reviewed, 'unreviewed core change: ' + name)
                candidate = subprocess.check_output(['git', 'show', REVIEWED_CORE_BASE + ':' + name], cwd=ROOT)
            else:
                candidate = (ROOT / name).read_bytes()
            actual = projected_bytes(name, candidate)
            # The candidate first reverses exact reviewed additions to release,
            # then the unchanged historical delta chain to the real UI21 blob.
            self.assertEqual(actual, baseline_bytes(name, APPEX_BASE), name)
            if name == 'control':
                wanted = expected.replace(b'Version: 1.1.10\n', b'Version: 1.1.10-1+ui21\n')
                wanted = wanted.replace(b'Package: com.udevs.vedette\n', b'Package: com.doimty.vedette\n')
                wanted = wanted.replace(b'Maintainer: udevs\n', b'Conflicts: com.udevs.vedette\nReplaces: com.udevs.vedette\nMaintainer: doimty\n')
                self.assertEqual(actual, wanted, name)
            elif name == '.github/workflows/roothide-build.yml':
                # Only reviewed build-metadata and added test gates may differ.
                wanted = expected.replace(b'# v4.4.0\n', b'# v4.4.0\n        with:\n          fetch-depth: 0\n', 1)
                wanted = wanted.replace(b'          brew install dpkg ldid make\n',
                    b'          brew_prefix="$(brew --prefix)"\n          if [ -L "$brew_prefix/bin/openssl" ] && [ "$(readlink "$brew_prefix/bin/openssl")" = "$brew_prefix/opt/openssl@1.1/bin/openssl" ]; then\n            unlink "$brew_prefix/bin/openssl"\n          fi\n          brew install dpkg ldid make\n', 1)
                wanted = wanted.replace(b'com.udevs.vedette', b'com.doimty.vedette')
                wanted = wanted.replace(b'1.1.10', b'1.1.10-1+ui21')
                wanted = wanted.replace(b'          python3 tests/check_auto_monitor_path.py\n',
                    b'          python3 tests/check_auto_monitor_path.py\n          sh tests/run_list_order_tests.sh\n          python3 -B tests/test_preferences_ui.py\n          python3 -B tests/test_ios15_cell_lifecycle.py\n          python3 -B tests/test_ui21_baseline.py\n          python3 -B tests/test_process_action_ui21.py\n          python3 -B tests/test_section_text.py\n          python3 -B tests/test_efficiency_contracts.py\n          python3 -B tests/test_diagnostic_preprocess.py\n', 1)
                wanted = wanted.replace(b'          dpkg-deb -e "$deb" /tmp/vedette-control\n',
                    b'          python3 -B tests/verify_preferences_resources.py /tmp/vedette-package\n          dpkg-deb -e "$deb" /tmp/vedette-control\n', 1)
                wanted = wanted.replace(b'          test "$(dpkg-deb -f "$deb" Package)" = "com.doimty.vedette"\n          test "$(dpkg-deb -f "$deb" Version)" = "1.1.10-1+ui21"\n          test "$(dpkg-deb -f "$deb" Architecture)" = "iphoneos-arm64e"\n',
                    b'          test "$(dpkg-deb -f "$deb" Package)" = "com.doimty.vedette"\n          test "$(dpkg-deb -f "$deb" Version)" = "1.1.10-1+ui21"\n          test "$(dpkg-deb -f "$deb" Conflicts)" = "com.udevs.vedette"\n          test "$(dpkg-deb -f "$deb" Replaces)" = "com.udevs.vedette"\n          test "$(dpkg-deb -f "$deb" Maintainer)" = "doimty"\n          test "$(dpkg-deb -f "$deb" Architecture)" = "iphoneos-arm64e"\n', 1)
                self.assertEqual(actual, wanted, name)
            elif name == 'VDTProbe.h':
                self.assertEqual(actual, expected.replace(b'#import <Foundation/Foundation.h>\n', b'#import <Foundation/Foundation.h>\n#import "VDTDiagnostics.h"\n', 1).replace(b'// Diagnostic probe logging for debug builds.\nvoid VDTProbeRecord(NSString *label, NSDictionary *info);', b'// Diagnostic payloads are call-site lazy: Release does not construct dictionaries.\nvoid VDTProbeRecordImpl(NSString *label, NSDictionary *info);\n#define VDTProbeRecord(label, ...) \\\n    VDT_DIAGNOSTIC_CALL(VDTProbeRecordImpl, label, __VA_ARGS__)', 1), name)
            elif name == 'VDTProbe.mm':
                self.assertEqual(actual, expected.replace(b'void VDTProbeRecord(NSString *label, NSDictionary *info){\n    HBLogDebug(@"[VDTProbe] %@: %@", label, info);\n}', b'#if VDT_DIAGNOSTICS_ENABLED\nvoid VDTProbeRecordImpl(NSString *label, NSDictionary *info){\n    HBLogDebug(@"[VDTProbe] %@: %@", label, info);\n}\n#endif', 1), name)
            elif name == 'Vedette.xm':
                wanted = expected.replace(b'static NSString *target_instance_key(NSDictionary *target){', b'// This snapshot is confined to vedette_serial_queue. It contains only the\n// validated configuration, never a PID-lifetime proof; target identity is\n// still rechecked immediately before each policy syscall.\nstatic NSArray<NSDictionary *> *normalized_configs_snapshot;\n\nstatic NSArray<NSDictionary *> *current_normalized_configs_sync(void){\n    if (!normalized_configs_snapshot){\n        normalized_configs_snapshot = [vdt_configs_from_prefs(VDTGetPrefs()) copy];\n    }\n    return normalized_configs_snapshot;\n}\n\nstatic NSString *target_instance_key(NSDictionary *target){', 1)
                marker = b'static void reconcile_unreported_processes_sync(){'
                prefix, suffix = wanted.split(marker, 1)
                suffix = suffix.replace(b'NSArray<NSDictionary *> *configs = vdt_configs_from_prefs(VDTGetPrefs());', b'NSArray<NSDictionary *> *configs = current_normalized_configs_sync();', 1)
                wanted = prefix + marker + suffix
                wanted = wanted.replace(b'    NSDictionary *prefs = VDTGetPrefs();\n    NSArray<NSDictionary *> *configs = vdt_configs_from_prefs(prefs);', b'    NSArray<NSDictionary *> *configs = current_normalized_configs_sync();', 1)
                wanted = wanted.replace(b'    NSDictionary *newPrefs = getPrefs();\n    VDTSetPrefs(newPrefs);\n\n    NSArray<NSDictionary *> *configs = vdt_configs_from_prefs(newPrefs);', b'    NSDictionary *newPrefs = getPrefs();\n    NSArray<NSDictionary *> *configs = vdt_configs_from_prefs(newPrefs);\n    VDTSetPrefs(newPrefs);\n    normalized_configs_snapshot = [configs copy];', 1)
                wanted = wanted.replace(b'normalized_configs_snapshot = [configs copy];\n    NSArray<NSDictionary *> *targets', b'normalized_configs_snapshot = [configs copy];\n    NSArray<NSDictionary *> *targets', 1)
                actual = actual.replace(b'normalized_configs_snapshot = [configs copy];\n\n    NSArray<NSDictionary *> *targets', b'normalized_configs_snapshot = [configs copy];\n    NSArray<NSDictionary *> *targets', 1)
                self.assertEqual(actual, wanted, name)
            elif name == 'VDTProcessManager.mm':
                wanted = expected.replace(b'    int operationErrno = errno;',
                    b'#if VDT_DIAGNOSTICS_ENABLED\n    int operationErrno = errno;\n#endif', 1)
                self.assertEqual(actual, wanted, name)
            else:
                self.assertEqual(actual, expected, name)
        for name in ['vedetteprefs/Makefile', 'vedetteprefs/ChoicyPreferences/CHPDaemonList.m']:
            expected = subprocess.check_output(['git', 'show', BASELINE + ':' + name], cwd=ROOT)
            if name in REVIEWED_PREFS_PATHS:
                reviewed = subprocess.check_output(['git', 'show', REVIEWED_CORE_REVISION + ':' + name], cwd=ROOT)
                self.assertEqual((ROOT / name).read_bytes(), reviewed, 'unreviewed prefs change: ' + name)
                candidate = subprocess.check_output(['git', 'show', REVIEWED_CORE_BASE + ':' + name], cwd=ROOT)
            else:
                candidate = (ROOT / name).read_bytes()
            self.assertEqual(projected_bytes(name, candidate), expected, name)

    def test_native_cards_not_global_appearance(self):
        for path in ['VDTRootListController.m', 'VDTProcessConfiguration.m', 'VDTAboutListController.m',
                     'VDTApplicationListSubcontrollerController.m', 'ChoicyPreferences/CHPListController.m']:
            self.assertIn('tableViewStyle { return UITableViewStyleInsetGrouped; }', (PREFS / path).read_text())
        self.assertNotIn(' appearance]', self.sources)
        # The root page uses its native hero card; the process page keeps the
        # inline header card. Both remain table rows, never tableHeaderView.
        for name, factory in (('VDTRootListController.m', 'VDTHeroSpecifier('),
                              ('VDTProcessConfiguration.m', 'VDTHeaderSpecifier(')):
            source = (PREFS / name).read_text()
            self.assertIn(factory, source)
            self.assertIn('return UITableViewAutomaticDimension;', source)
            self.assertNotIn('tableHeaderView', source)
        self.assertIn('[hero setProperty:VDTHeroCell.class forKey:@"cellClass"];',
                      (PREFS / 'VDTHeroCell.m').read_text())
        self.assertIn('[header setProperty:VDTHeaderCell.class forKey:@"cellClass"];',
                      (PREFS / 'VDTHeaderCell.m').read_text())
        header = (PREFS / 'VDTHeaderCell.m').read_text()
        self.assertIn('self.brandTitle.font = VDTFont(VDTTextPageTitle);', header)
        self.assertIn('self.brandTitle.adjustsFontForContentSizeCategory = YES;', header)
        self.assertNotIn('tableWidth - 40', header)
        self.assertIn('[self.column.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-16]', header)
        self.assertIn('self.brandTitle.numberOfLines = 2;', header)
        self.assertNotRegex(self.sources, r'monospaced(?:Digit)?SystemFont|fontWithName:@"(?:Courier|Menlo)')

    def test_list_identity_and_query_wiring(self):
        app = (PREFS / 'VDTApplicationListSubcontrollerController.m').read_text()
        daemon = (PREFS / 'ChoicyPreferences/CHPDaemonListController.m').read_text()
        self.assertIn('VDTGroupedListSpecifiers(filtered, @"applicationIdentifier"', app)
        self.assertIn('VDTGroupedListSpecifiers(rows, @"daemonName"', daemon)
        self.assertNotIn('_allSpecifiers =', app)
        for source in (app, daemon):
            self.assertIn('viewWillAppear:', source)
            self.assertIn('[self reloadSpecifiers]', source)
        helper = (PREFS / 'VDTListPresentation.m').read_text()
        enabled = helper[helper.index('BOOL VDTListConfigurationEnabled'):helper.index('static int VDTCompare')]
        self.assertIn('valueForProcessConfigKeyWithPrefs', enabled)
        self.assertNotIn('valueForKeyWithPrefs', enabled)

    def test_reentry_preserves_snapshot_until_superclass_reload(self):
        for path, visible, dirty in (
            ('ChoicyPreferences/CHPDaemonListController.m', '_vdtVisible', '_vdtNeedsReload'),
            ('VDTExtensionListController.m', 'self.catalogVisible', 'self.catalogNeedsReload'),
        ):
            with self.subTest(file=path):
                source = (PREFS / path).read_text()
                appear = source[source.index('- (void)viewWillAppear:'):source.index('- (void)viewDidAppear:')]
                displayed = source[source.index('- (void)viewDidAppear:'):source.index('- (void)viewWillDisappear:')]
                reload = source[source.index('- (void)reloadSpecifiers'):].split('\n- (', 1)[0]
                self.assertNotIn('_specifiers', appear)
                self.assertNotIn('_specifiers', reload)
                self.assertIn(visible + ' = NO;', appear)
                self.assertIn(dirty + ' = YES;', appear)
                self.assertIn(visible + ' = YES;', displayed)
                self.assertIn('if (' + dirty + ') [self reloadSpecifiers];', displayed)
                stages = [dirty + ' = YES;', 'if (!' + visible + ') return;',
                          dirty + ' = NO;', '[super reloadSpecifiers];']
                positions = [reload.index(stage) for stage in stages]
                self.assertEqual(positions, sorted(positions))

    def test_settings_keys_defaults_and_actions_unchanged(self):
        source = (PREFS / 'VDTProcessConfiguration.m').read_text()
        for key in ('enabled', 'percentage', 'interval', 'violationPolicy', 'applicationIdentifier', 'daemonName'):
            self.assertIn('@"' + key + '"', source)
        self.assertIn('setProperty:@NO forKey:@"default"', source)
        self.assertIn('VDTSetProcessConfigValueChecked([self validIdentifier], key, value, [self configurationType])', source)
        self.assertNotIn('setValueForProcessConfigKey([self validIdentifier], key, value, [self configurationType])', source)
        self.assertIn('@[VDTLoc(self.class, @"Terminate"), VDTLoc(self.class, @"Throttle")]', source)

    def test_no_new_polling_or_network(self):
        new_sources = '\n'.join(p.read_text() for p in PREFS.glob('VDT*.m'))
        for forbidden in ['scheduledTimer', 'dispatch_source_create', 'NSURLSession', 'UIAppearance']:
            self.assertNotIn(forbidden, new_sources)


if __name__ == '__main__':
    unittest.main(verbosity=2)
