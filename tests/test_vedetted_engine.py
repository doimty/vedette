#!/usr/bin/env python3
"""1.2.0 engine-daemon contracts: vedetted engine, runningboardd forwarder,
protected targets and launch-daemon packaging. Static source contracts with
negative mutations plus mocked maintainer-script execution. This is NOT
device or kernel evidence; the executable backoff/drift checks live in
tests/test_nice_attempt.c, tests/test_nice_policy.c and the native suites.
"""
from pathlib import Path
import os
import plistlib
import re
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
ENGINE = 'VDTEngine.mm'
FORWARDER = 'Vedette.xm'


def text(path):
    return (ROOT / path).read_text()


def function(source, signature):
    start = source.index(signature)
    brace = source.index('{', start)
    depth = 0
    for index in range(brace, len(source)):
        if source[index] == '{':
            depth += 1
        elif source[index] == '}':
            depth -= 1
            if depth == 0:
                return source[start:index + 1]
    raise AssertionError('unterminated ' + signature)


def engine_contract(engine):
    assert 'static const int64_t VDTEngineDefaultDriftSeconds = 30;' in engine, 'drift default 30s'
    assert 'static const int64_t VDTEngineDefaultScanSeconds = 120;' in engine, 'scan default 120s'
    timer = function(engine, 'static dispatch_source_t start_timer(')
    assert 'dispatch_source_set_timer(' in timer and '(uint64_t)leewaySeconds * NSEC_PER_SEC' in timer, 'timer leeway'
    timers = function(engine, 'static void restart_timers_sync(void){')
    assert 'drift_check_sync();' in timers and 'reconcile_unreported_processes_sync();' in timers
    assert 'MAX((int64_t)2, drift / 5)' in timers and 'MAX((int64_t)10, scan / 6)' in timers, 'non-zero leeway'
    drift = function(engine, 'static void drift_check_sync(void)')
    for required in ('publish_heartbeat_sync();', 'vdt_nice_verify_managed();', 'vdt_resource_verify_managed(',
                     'resource_retry_targets', 'if (executions) vdt_resource_publish();'):
        assert required in drift, 'drift check: ' + required
    for forbidden in ('vdt_resolve_targets', 'proc_listpids', 'LSApplicationProxy', 'reloadPrefsSync',
                      'vdt_apply_target(', 'getPrefs(', 'reconcile_unreported_processes_sync'):
        assert forbidden not in drift, 'drift check must not scan/reload: ' + forbidden
    state = function(engine, 'static void handle_process_state_pid_sync(pid_t pid)')
    assert 'if (pid <= 1 || pid == getpid()) return;' in state, 'state pid guard'
    assert 'else if (!engine_manages_pid(pid)) {\n        return;' in state, 'unmanaged state changes are free'
    assert state.index('state_seen_instances()') < state.index('vdt_targets_for_pid('), 'seen cache before metadata'
    assert 'vdt_apply_resource_target' not in state or 'apply_resource_targets_sync' in state
    heartbeat = function(engine, 'static void publish_heartbeat_sync(void)')
    assert 'notify_set_state(heartbeat_token, (uint64_t)time(NULL));' in heartbeat
    assert 'notify_post' not in heartbeat, 'heartbeat is state only, never a wake-up'
    start = function(engine, 'void VDTEngineStart(void)')
    for name in ('NOTIFY_PID_NN', 'VDT_PROCESS_STATE_NN', 'VDT_FORWARDER_READY_NN', 'PREFS_CHANGED_NN',
                 'RESTORE_ALL_MONITORS_NN', 'VDT_NICE_RETRY_NOTIFICATION', 'VDT_NICE_RESTORE_NOTIFICATION',
                 'VDT_RESOURCE_RESTORE_NN'):
        assert name in start, 'engine must observe ' + name
    assert 'restart_timers_sync();' in start and 'reloadPrefsSync();' in start
    queue = function(engine, 'static dispatch_queue_t vedette_serial_queue()')
    assert 'QOS_CLASS_UTILITY' in queue and 'DISPATCH_AUTORELEASE_FREQUENCY_WORK_ITEM' in queue
    retire = function(engine, 'static void retire_targets_without_active_config(')
    assert 'vdt_resource_reconcile' in retire, 'deleted-rule resource restoration is documented at the CPU retire'


def forwarder_contract(forwarder):
    for forbidden in ('setpriority', 'getpriority', 'memorystatus_control', 'proc_setcpu_percentage',
                      'proc_set_cpumon', 'proc_listpids', 'getPrefs', 'VDTGetPrefs', 'vdt_apply', 'vdt_nice',
                      'vdt_resource', 'vdt_configs', 'vdt_resolve', 'LSApplicationProxy',
                      'reloadPrefs', 'PREFS_PATH'):
        assert forbidden not in forwarder, 'forwarder must not take policy decisions: ' + forbidden
    assert '#define NOTIFY_PID_NN "com.udevs.vedette.notify-pid"' in forwarder, 'self-report name unchanged'
    hook = forwarder[forwarder.index('%hook RBProcess'):forwarder.index('%end')]
    assert hook.index('%orig;') < hook.index('forward_process_state('), 'RunningBoard runs first'
    assert '@try' in hook and '@catch' in hook
    install = function(forwarder, 'static void install_runningboard_forwarder(void)')
    for guard in ('objc_getClass("RBProcess")', 'class_getInstanceMethod(processClass, applyState)',
                  "types[0] == 'v'", 'method_getNumberOfArguments(method) == 3',
                  'instancesRespondToSelector:sel_registerName("rbs_pid")'):
        assert guard in install, 'optional hook guard: ' + guard
    assert install.index('if (process_state_token != NOTIFY_TOKEN_INVALID && types') < install.index('%init(VDTRunningBoardStateForwarder);')
    assert 'notify_post(VDT_FORWARDER_READY_NN);' in install
    forward = function(forwarder, 'static void forward_process_state(pid_t pid)')
    assert 'dispatch_async(forwarder_queue(),' in forward, 'no IPC on RunningBoard\'s own queue'
    setup = function(forwarder, 'static void vdt_launch_setup_once(void)')
    assert setup.index('install_runningboard_forwarder();') < setup.index('notify_new_pid(NOTIFY_PID_NN')
    assert '[executablePath.lastPathComponent isEqualToString:@"vedetted"]' in setup
    assert '@"com.apple.Preferences"' in setup


def protection_contract(manager, nice, backend):
    guard = function(manager, 'static BOOL vdt_process_is_protected(pid_t pid, NSString *executablePath)')
    for needle in ('pid <= 1 || pid == getpid()', '@"/usr/libexec/runningboardd"', '@"/sbin/launchd"',
                   '@"vedetted"', '@"/Preferences.app/"'):
        assert needle in guard, 'protected target: ' + needle
    assert manager.count('if (vdt_process_is_protected(pid, executablePath)) return nil;') == 1
    assert manager.count('if (vdt_process_is_protected(pid, path)) return nil;') == 1
    identity = function(manager, 'static bool policy_identity_current(pid_t pid, void *context)')
    assert 'vdt_process_is_protected(' in identity, 'CPU syscalls re-check protection'
    assert '[name isEqual:@"vedetted"]' in function(nice, 'static BOOL protectedRule(NSDictionary *rule)')
    assert '[[path lastPathComponent] isEqual:@"vedetted"]' in backend and '@"/sbin/launchd"' in backend


def packaging_contract(files):
    job = plistlib.loads(files['layout/Library/LaunchDaemons/com.doimty.vedetted.plist'].encode())
    assert job['Label'] == 'com.doimty.vedetted' and job['UserName'] == 'root'
    assert job['ProgramArguments'] == ['/usr/libexec/vedetted']
    assert job['RunAtLoad'] is True and job['KeepAlive'] is True
    assert job['Nice'] > 0 and job['LowPriorityIO'] is True, 'low-priority daemon'
    make = files['Makefile']
    assert 'SUBPROJECTS += vedetteprefs nicectl vedetted' in make
    assert re.search(r'^Vedette_FILES = Vedette\.xm VDTProcessIdentity\.c$', make, re.M), 'tweak is only the forwarder'
    daemon = files['vedetted/Makefile']
    assert 'TOOL_NAME = vedetted' in daemon and 'vedetted_INSTALL_PATH = /usr/libexec' in daemon
    assert 'vedetted_CODESIGN_FLAGS = -SEntitlements.plist' in daemon and '../Vedette.xm' not in daemon
    for source in ('../VDTEngine.mm', '../VDTProcessManager.mm', '../VDTNiceRuntime.mm', '../VDTResourceRuntime.mm',
                   '../VDTResourceSystemBackend.mm', '../VDTPolicyTransition.c', '../VDTProcessIdentity.c'):
        assert source in daemon, 'engine source missing from vedetted: ' + source
    rights = plistlib.loads(files['vedetted/Entitlements.plist'].encode())
    for key in ('platform-application', 'com.apple.private.security.no-sandbox', 'com.apple.private.memorystatus',
                'com.apple.private.kernel.jetsam', 'com.apple.private.kernel.override-cpumon'):
        assert rights.get(key) is True, 'missing entitlement: ' + key
    for scheme in ('layout', 'layout-rootless'):
        post = files[scheme + '/DEBIAN/postinst']
        assert post.index('killall -9 runningboardd') < post.index('\nload_engine\n'), 'old engine stops first'
        assert post.index('migrate_prefs ') < post.index('killall -9 runningboardd')
        pre = files[scheme + '/DEBIAN/prerm']
        remove = pre[pre.index('remove|deconfigure)'):pre.index('    upgrade)\n')]
        assert remove.index('restore-for-removal') < remove.index('unload_engine'), 'restore through the engine first'
        assert 'upgrade)\n        unload_engine' in pre
    assert '/var/jb/Library/LaunchDaemons/com.doimty.vedetted.plist' in files['layout-rootless/DEBIAN/postinst']
    stage = files['ci/stage_release.py']
    assert "'<string>/var/jb/usr/libexec/vedetted</string>'" in stage
    assert "fields.get('Version','').strip()!='1.2.0'" in stage
    assert 'Version: 1.2.0\n' in files['control']


class VedettedEngine(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        names = [ENGINE, FORWARDER, 'VDTProcessManager.mm', 'VDTNiceRuntime.mm', 'VDTResourceSystemBackend.mm',
                 'layout/Library/LaunchDaemons/com.doimty.vedetted.plist', 'Makefile', 'vedetted/Makefile',
                 'vedetted/Entitlements.plist', 'layout/DEBIAN/postinst', 'layout/DEBIAN/prerm',
                 'layout-rootless/DEBIAN/postinst', 'layout-rootless/DEBIAN/prerm', 'ci/stage_release.py', 'control']
        cls.files = {name: text(name) for name in names}

    def test_engine(self):
        engine_contract(self.files[ENGINE])

    def test_forwarder(self):
        forwarder_contract(self.files[FORWARDER])

    def test_protected_targets(self):
        protection_contract(self.files['VDTProcessManager.mm'], self.files['VDTNiceRuntime.mm'],
                            self.files['VDTResourceSystemBackend.mm'])

    def test_packaging(self):
        packaging_contract(self.files)

    def test_engine_mutations_are_rejected(self):
        engine = self.files[ENGINE]
        for old, new in [
            ('(uint64_t)leewaySeconds * NSEC_PER_SEC', '0'),
            ('static const int64_t VDTEngineDefaultDriftSeconds = 30;', 'static const int64_t VDTEngineDefaultDriftSeconds = 1;'),
            ('    vdt_nice_verify_managed();\n', '    reconcile_unreported_processes_sync();\n'),
            ('else if (!engine_manages_pid(pid)) {\n        return;', 'else if (false) {\n        return;'),
            ('if (pid <= 1 || pid == getpid()) return;\n    NSString *instance', 'NSString *instance'),
            ('notify_register_dispatch(VDT_PROCESS_STATE_NN,', 'notify_register_dispatch("other",'),
        ]:
            with self.subTest(mutation=old):
                self.assertEqual(engine.count(old), 1)
                with self.assertRaises((AssertionError, ValueError)):
                    engine_contract(engine.replace(old, new, 1))

    def test_forwarder_mutations_are_rejected(self):
        forwarder = self.files[FORWARDER]
        for old, new in [
            ('    %orig;\n    @try {\n        forward_process_state(rb_process_pid(self));\n    } @catch (NSException *exception) {\n        // Never let forwarding affect RunningBoard.\n    }\n',
             '    @try {\n        forward_process_state(rb_process_pid(self));\n    } @catch (NSException *exception) {\n        // Never let forwarding affect RunningBoard.\n    }\n    %orig;\n'),
            ("types[0] == 'v' &&", ''),
            ('    notify_post(VDT_FORWARDER_READY_NN);\n}', '}'),
            ('static void forward_process_state(pid_t pid){', 'static void forward_process_state(pid_t pid){\n    setpriority(0, pid, 0);'),
        ]:
            with self.subTest(mutation=old[:40]):
                self.assertEqual(forwarder.count(old), 1)
                with self.assertRaises((AssertionError, ValueError)):
                    forwarder_contract(forwarder.replace(old, new, 1))

    def test_protection_mutations_are_rejected(self):
        manager = self.files['VDTProcessManager.mm']
        for old, new in [('@"vedetted"', '@"vedetted-x"'),
                         ('    if (vdt_process_is_protected(pid, executablePath)) return nil;\n', '')]:
            with self.subTest(mutation=old):
                with self.assertRaises(AssertionError):
                    protection_contract(manager.replace(old, new, 1), self.files['VDTNiceRuntime.mm'],
                                        self.files['VDTResourceSystemBackend.mm'])

    def test_packaging_mutations_are_rejected(self):
        for name, old, new in [
            ('layout/Library/LaunchDaemons/com.doimty.vedetted.plist', '<key>KeepAlive</key>\n\t<true/>', '<key>KeepAlive</key>\n\t<false/>'),
            ('Makefile', 'Vedette_FILES = Vedette.xm VDTProcessIdentity.c', 'Vedette_FILES = $(wildcard *.xm) $(wildcard *.mm)'),
            ('vedetted/Entitlements.plist', '<key>com.apple.private.memorystatus</key>\n    <true/>', '<key>com.apple.private.memorystatus</key>\n    <false/>'),
            ('layout/DEBIAN/prerm', '        unload_engine\n        ;;\n    upgrade)', '        ;;\n    upgrade)'),
        ]:
            with self.subTest(file=name):
                files = dict(self.files)
                self.assertEqual(files[name].count(old), 1, old)
                files[name] = files[name].replace(old, new, 1)
                with self.assertRaises((AssertionError, ValueError)):
                    packaging_contract(files)

    def test_maintainer_scripts_order_with_mocked_commands(self):
        bash = shutil.which('bash')
        self.assertIsNotNone(bash)
        for scheme in ('layout', 'layout-rootless'):
            with self.subTest(scheme=scheme), tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp)
                tools = root / 'tools'
                tools.mkdir()
                log = root / 'calls'
                body = '#!/bin/sh\necho "{name} $*" >> "$VDT_TEST_LOG"\n'
                for name in ('launchctl', 'killall'):
                    (tools / name).write_text(body.format(name=name))
                (tools / 'jbroot').write_text('#!/bin/sh\nprintf "%s\\n" "$VDT_TEST_ROOT"\n')
                for path in tools.iterdir():
                    path.chmod(0o755)
                text_ = (ROOT / scheme / 'DEBIAN/postinst').read_text()
                prerm = (ROOT / scheme / 'DEBIAN/prerm').read_text()
                if scheme == 'layout-rootless':
                    # Re-root the fixed /var/jb prefix into the sandbox; nothing else changes.
                    text_ = text_.replace('/var/jb', str(root) + '/var/jb')
                    prerm = prerm.replace('/var/jb', str(root) + '/var/jb')
                    prefix = root / 'var/jb'
                else:
                    prefix = root
                (prefix / 'usr/libexec').mkdir(parents=True)
                ctl = prefix / 'usr/libexec/vedette-nicectl'
                ctl.write_text('#!/bin/sh\necho "nicectl $1" >> "$VDT_TEST_LOG"\n')
                ctl.chmod(0o755)
                job = prefix / 'Library/LaunchDaemons/com.doimty.vedetted.plist'
                job.parent.mkdir(parents=True)
                job.write_bytes((ROOT / 'layout/Library/LaunchDaemons/com.doimty.vedetted.plist').read_bytes())
                (root / 'postinst').write_text(text_)
                (root / 'prerm').write_text(prerm)
                env = {**os.environ, 'PATH': str(tools) + os.pathsep + os.environ['PATH'],
                       'VDT_TEST_ROOT': str(root), 'VDT_TEST_LOG': str(log)}
                run = lambda name, *args: subprocess.run([bash, str(root / name), *args], env=env, capture_output=True)
                self.assertEqual(run('postinst', 'configure').returncode, 0)
                calls = log.read_text().splitlines()
                self.assertEqual([c.split()[0] + ' ' + c.split()[1] for c in calls],
                                 ['nicectl resource-resume', 'nicectl resume', 'killall -9',
                                  'launchctl unload', 'launchctl load', 'launchctl list'])
                self.assertIn(str(job), calls[4])
                log.unlink()
                self.assertEqual(run('prerm', 'remove').returncode, 0)
                self.assertEqual(log.read_text().splitlines()[:2],
                                 ['nicectl resource-restore-for-removal', 'nicectl restore-for-removal'])
                self.assertTrue(log.read_text().splitlines()[2].startswith('launchctl unload ' + str(job)))
                log.unlink()
                self.assertEqual(run('prerm', 'upgrade').returncode, 0)
                self.assertEqual(log.read_text().splitlines(), ['launchctl unload ' + str(job)])


if __name__ == '__main__':
    unittest.main(verbosity=2)
