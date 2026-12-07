#!/usr/bin/env python3
"""Own distribution IDs; legacy rule storage is migrated once, never reset."""
from pathlib import Path
import plistlib,subprocess,unittest
from extension_projection import projected_bytes
from formal_delta import FORMAL_VERSION
from ui_polish_delta import without_newer_layers as without_backup  # UI polish, then backup
from vedetted_delta import pre_vedetted_bytes, pre_vedetted_text  # 1.2.0 outer layer: historical contracts read 1.1.15 bytes
CANDIDATE_VERSION='1.1.15-1'
assert FORMAL_VERSION=='1.1.14-4'
ROOT=Path(__file__).resolve().parents[1]
BASE='4ac149755d093995ce2b14f7971d8299d4df41ce'

def parse(text):
    return dict((k,v.strip()) for k,v in (l.split(':',1) for l in text.splitlines() if ':' in l))
def require_ids(control,info):
    assert control['Package']=='com.doimty.vedette'
    assert control['Version']==CANDIDATE_VERSION
    assert control['Conflicts']=='com.udevs.vedette'
    assert control['Replaces']=='com.udevs.vedette'
    assert control['Maintainer']=='doimty'
    assert control['Author']=='doimty'
    assert info['CFBundleIdentifier']=='com.doimty.vedetteprefs'
    assert info['CFBundleExecutable']=='VedettePrefs'
    assert info['NSPrincipalClass']=='VDTRootListController'

class OwnIdentifiers(unittest.TestCase):
    def test_package_and_bundle_ids(self):
        require_ids(parse(pre_vedetted_text('control')),plistlib.loads(pre_vedetted_bytes('vedetteprefs/Resources/Info.plist')))
    def test_old_identity_and_missing_replacement_rejected(self):
        info=plistlib.loads(pre_vedetted_bytes('vedetteprefs/Resources/Info.plist'))
        for version in ('1.1.14-5', '1.1.14-6', '1.1.14-9'):
            broken=parse(pre_vedetted_text('control'));broken['Version']=version
            with self.subTest(version=version), self.assertRaises(AssertionError):require_ids(broken,info)
        old=parse(subprocess.check_output(['git','show',BASE+':control'],cwd=ROOT,text=True))
        with self.assertRaises((AssertionError,KeyError)):require_ids(old,info)
        for field in ('Conflicts','Replaces'):
            broken=parse(pre_vedetted_text('control'));del broken[field]
            with self.assertRaises((AssertionError,KeyError)):require_ids(broken,info)
    def test_legacy_configuration_channel_and_loader_paths_preserved(self):
        common=pre_vedetted_bytes('Common.h')
        # Only the reviewed backup layer may change Common.h: rules now live in
        # com.doimty.vedette.plist, copied once from the legacy file.
        self.assertEqual(without_backup('Common.h',common),subprocess.check_output(['git','show',BASE+':Common.h'],cwd=ROOT))
        text=common.decode()
        self.assertIn('@"/var/mobile/Library/Preferences/com.doimty.vedette.plist"',text)
        self.assertIn('@"/var/mobile/Library/Preferences/com.udevs.vedette.plist"',text)
        self.assertIn('fileExistsAtPath:PREFS_PATH] ||',text)  # never overwrite new rules
        for script in ('layout/DEBIAN/postinst','layout-rootless/DEBIAN/postinst'):
            body=pre_vedetted_text(script)
            self.assertIn('[ ! -e "$new" ]',body)
            self.assertLess(body.index('migrate_prefs '),body.index('killall -9 runningboardd'))
        runtime=pre_vedetted_text('VDTEngine.mm')
        self.assertIn('current_normalized_configs_sync()',runtime)
        self.assertIn('PREFS_CHANGED_NN',runtime)
        probe=pre_vedetted_text('VDTProbe.mm')
        self.assertIn('@"/var/mobile/Library/Preferences/com.udevs.vedette.marker.plist"',probe)
        self.assertIn('@"/tmp/com.udevs.vedette.marker.plist"',probe)
        for file in ('VDTShared.h','VDTShared.mm','Makefile','vedetteprefs/Makefile','layout/DEBIAN/postinst','layout/DEBIAN/postrm'):
            with self.subTest(file=file):
                self.assertEqual(projected_bytes(file),subprocess.check_output(['git','show',BASE+':'+file],cwd=ROOT))

if __name__=='__main__':unittest.main(verbosity=2)
