#!/usr/bin/env python3
"""Check actual staged/deb preference resources against reviewed source tables."""
import json
import plistlib
import subprocess
import sys
from pathlib import Path
from test_preferences_ui import ROOT, read_strings, validate_keys, DYNAMIC_KEYS


def load_plist(path):
    raw = path.read_bytes()
    if raw.startswith((b'bplist', b'<?xml', b'<plist')):
        return plistlib.loads(raw)
    # .strings may be source text on Linux or compiled plist in Theos output.
    try:
        return read_strings(path)
    except (UnicodeError, ValueError):
        return json.loads(subprocess.check_output(['plutil', '-convert', 'json', '-o', '-', str(path)]))


def verify(package):
    bundle = package / 'Library/PreferenceBundles/VedettePrefs.bundle'
    assert bundle.is_dir(), 'Missing preference bundle'
    info = load_plist(bundle / 'Info.plist')
    assert info['CFBundleIdentifier'] == 'com.doimty.vedetteprefs'
    assert info['NSPrincipalClass'] == 'VDTRootListController'
    assert info['CFBundleDevelopmentRegion'] == 'en'
    assert set(info['CFBundleLocalizations']) == {'en', 'zh-Hans'}
    tables = {}
    for locale in ('en', 'zh-Hans'):
        tables[locale] = load_plist(bundle / (locale + '.lproj') / 'Localizable.strings')
        expected = read_strings(ROOT / 'vedetteprefs/Resources' / (locale + '.lproj') / 'Localizable.strings')
        assert tables[locale] == expected, 'Packaged translation differs: ' + locale
    validate_keys(DYNAMIC_KEYS, tables['en'], tables['zh-Hans'])
    binary = (bundle / 'VedettePrefs').read_bytes()
    assert b'tableView:willDisplayCell:forRowAtIndexPath:' not in binary, 'Crashing optional-delegate selector remains in UI binary'
    assert b'VDTCompactSectionLabel' not in binary, 'Compact-only custom section view must not reappear in ui2.1 baseline'
    assert b'VDTProbeRecordImpl' not in binary, 'Release diagnostic-only implementation remains in Preferences bundle'
    tweak = package / 'Library/MobileSubstrate/DynamicLibraries/Vedette.dylib'
    assert tweak.is_file(), 'Missing injected CPU-control library'
    assert b'VDTProbeRecordImpl' not in tweak.read_bytes(), 'Release diagnostic-only logger remains in injected library'
    # 1.2.0: the policy engine (and with it the extension rule store/backend)
    # lives in the vedetted launch daemon; Vedette.dylib is only a forwarder.
    engine = package / 'usr/libexec/vedetted'
    assert engine.is_file(), 'Missing vedetted engine daemon'
    engine_bytes = engine.read_bytes()
    assert b'VDTProbeRecordImpl' not in engine_bytes, 'Release diagnostic-only logger remains in engine daemon'
    for marker in (b'extensionConfigs', b'extensionIdentifier'):
        assert marker in binary and marker in engine_bytes, 'Missing extension storage/backend marker: ' + repr(marker)
        assert marker not in tweak.read_bytes(), 'Forwarder dylib must not carry the rule store: ' + repr(marker)
    for symbol in (b'VDTHeaderCell', b'VDTAboutListController', b'VDTApplicationListSubcontrollerController', b'VDTDaemonListController', b'vdtHeader', b'Enabled Configurations', b'VDTActionListController', b'VDTExtensionListController'):
        assert symbol in binary, 'Missing UI implementation marker: ' + repr(symbol)
    for name in (b'CHPDaemonListController', b'CHPDaemonInfo', b'CHPDaemonList', b'CHPListController', b'CHPDaemonListObserver'):
        assert name + b'\x00' not in binary, 'Legacy Choicy runtime metadata remains: ' + repr(name)
    for name in (b'VDTDaemonListController', b'VDTDaemonInfo', b'VDTDaemonList', b'VDTListController', b'VDTExtensionCatalog'):
        assert name + b'\x00' in binary, 'Missing independently named runtime metadata: ' + repr(name)
    assert (bundle / 'Vedette@3x.png').is_file(), 'Missing own icon'
    print('Actual preferences resources: en/zh-Hans', len(tables['en']), 'keys each, bundle info/icon/UI markers passed')


if __name__ == '__main__':
    verify(Path(sys.argv[1]))
