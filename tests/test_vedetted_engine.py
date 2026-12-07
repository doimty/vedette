#!/usr/bin/env python3
"""1.2.0 engine-daemon contracts: vedetted engine, runningboardd forwarder,
protected targets, the daemon's identity/memlimit/supervisor startup
(vedetted/main.mm) and launch-daemon packaging. Static source contracts with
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
    assert 'publish_heartbeat_sync' not in drift, 'heartbeat must not follow the drift interval'
    tick = function(engine, 'static void heartbeat_tick_sync(void)')
    assert 'publish_heartbeat_sync();' in tick and 'VDTEnginePublishDiagnostic(' in tick
    for required in ('vdt_nice_verify_managed();', 'vdt_resource_verify_managed(',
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
    assert 'heartbeat_timer = start_timer(VDT_ENGINE_HEARTBEAT_SECONDS, 5, VDT_ENGINE_HEARTBEAT_SECONDS, ^{\n                heartbeat_tick_sync();' in start, \
        'independent fixed heartbeat timer'
    diagnostic = function(engine, 'void VDTEnginePublishDiagnostic(VDTEngineDiagnosticState state, int32_t limitMB)')
    assert 'VDT_ENGINE_DIAGNOSTIC_NN' in diagnostic and 'notify_set_state(diagnostic_token, VDTEngineDiagnosticEncode(' in diagnostic
    assert 'VDT_ENGINE_HEARTBEAT_NN' not in diagnostic, 'diagnostic never rides on the heartbeat'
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


def daemon_contract(main):
    """Startup order and lifecycle guards of vedetted/main.mm (static)."""
    body = function(main, 'int main(int argc, char *argv[]) {')
    assert 'return 78' not in main and 'exit(78)' not in main, 'no EX_CONFIG restart loop'
    assert body.index('vlog("start: ') < body.index('if (getuid() != 0 || geteuid() != 0)'), 'start line first'
    root = body[body.index('if (getuid() != 0 || geteuid() != 0)'):]
    assert root.index('dispatch_main();') < root.index('self_check_limits('), 'non-root: diagnostics only, no engine'
    assert 'VDTEngineDiagnosticNeedsRoot' in root[:root.index('self_check_limits(')]
    assert 'VDTEngineStart' not in root[:root.index('self_check_limits(')]
    check = function(main, 'static LimitRoute self_check_limits(int32_t *activeMB)')
    assert check.index('get_limits(&before') < check.index('VDTSelfLimitDecide(') < \
        check.index('VDT_MEMORYSTATUS_CMD_SET_MEMLIMIT_PROPERTIES') < check.index('get_limits(&after') < \
        check.index('VDTSelfLimitVerify('), 'GET 8 -> SET 7 -> GET 8'
    assert 'SET_JETSAM_TASK_LIMIT' not in main and 'memorystatus_control(6' not in main, 'never command 6'
    assert 'VDT_MEMORYSTATUS_CMD_SET_MEMLIMIT_PROPERTIES 7' in main_header_text()
    for line in ('"memlimit: phase=%s cmd=8 rc=0 errno=0 active=%d active_attr=0x%x inactive=%d inactive_attr=0x%x"',
                 'limits=unknown"', '"memlimit: route=existing verified=yes', '"memlimit: route=raise cmd=7 target_active=%d target_inactive=%d rc=%d errno=%d"',
                 '"memlimit: route=raised verified=yes', '"memlimit: route=failed active=%d inactive=%d',
                 '"supervisor: route=child parent_pid=%d child_pid=%d"', '"worker: ready pid=%d band=%d active=%d inactive=%d singleton=acquired"',
                 '"worker: ready pid=%d band=%d limits=unknown', '"identity: uid=%d euid=%d root-required engine=disabled"',
                 'result=unknown(non-authoritative)"', '"singleton: busy holder=%d'):
        assert line in main, 'log line: ' + line
    sup = function(main, 'static void supervise(const char *self) {')
    spawn = sup.index('posix_spawn(&child')
    assert sup.index('sigaction(SIGTERM, &action, NULL);') < spawn, 'handler installed before spawn'
    assert sup.index('sigprocmask(SIG_BLOCK, &forward, &previous);') < spawn, 'signals blocked before spawn'
    assert 'POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF' in sup
    assert 'setpgid' not in main and 'SETPGROUP' not in main and 'setsid' not in main, 'worker stays in the job process group'
    assert 'EVFILT_SIGNAL' in sup and 'kill(child, SIGKILL)' in sup and 'VDTD_TERM_GRACE_SECONDS' in sup
    assert 'if (reaped != child) {' in sup, 'status read only when waitpid returned the worker'
    assert sup.index('if (reaped != child) {') < sup.index('WIFSIGNALED(status)')
    assert 'posix_spawn(' in sup and sup.count('posix_spawn(&child') == 1, 'parent never restarts the worker'
    raise_ = function(main, 'static void reraise(int sig) {')
    assert raise_.index('SIG_DFL') < raise_.index('SIG_UNBLOCK') < raise_.index('kill(getpid(), sig)')
    worker = function(main, 'static void worker_main(const char *parentArg) {')
    assert worker.index('EVFILT_PROC') < worker.index('take_singleton_or_exit();'), 'parent watch active while waiting for the lock'
    assert 'NOTE_EXIT' in worker and 'getppid() != (pid_t)expected' in worker
    lock = function(main, 'static int acquire_singleton(void) {')
    for needle in ('jbroot(@"/var/tmp/com.doimty.vedette.engine")', '@"engine.lock"', 'O_NOFOLLOW', 'O_CLOEXEC', '0600',
                   'LOCK_EX | LOCK_NB', 'VDTD_LOCK_WAIT_SECONDS', 'info.st_nlink != 1'):
        assert needle in lock, 'singleton: ' + needle
    assert 'unlink' not in lock and 'LOCK_UN' not in main, 'the lock file is never unlinked or released'
    take = function(main, 'static void take_singleton_or_exit(void) {')
    assert 'if (lock == -2) exit(0);' in take
    assert 'if (lock < 0) {' in take and take.rstrip().endswith('exit(0);\n    }\n}'), 'never run without the lock'
    assert sup.index('sigprocmask(SIG_BLOCK, &forward, &previous);') < sup.index('sigaction(SIGTERM, &action, NULL);'), 'block before handlers'
    assert 'sigpending(&pending);' in sup and 'waitpid(child, &status, WNOHANG)' in sup, 'early signals + watch fallback'
    assert '#define VDTD_LOCK_WAIT_SECONDS 30' in main and '#define VDTD_TERM_GRACE_SECONDS 5' in main
    # Still-low limits run the engine anyway and report it.
    tail = body[body.index('// Both paths failed'):]
    assert 'run_engine(VDTEngineDiagnosticLowLimit, activeMB);' in tail and 'run_engine(VDTEngineDiagnosticLimitUnknown, 0);' in tail


def main_header_text():
    return (ROOT / 'VDTSelfLimit.h').read_text()


def packaging_contract(files):
    job = plistlib.loads(files['layout/Library/LaunchDaemons/com.doimty.vedetted.plist'].encode())
    assert job['Label'] == 'com.doimty.vedetted' and job['UserName'] == 'root'
    assert job['ProgramArguments'] == ['/usr/libexec/vedetted']
    assert job['RunAtLoad'] is True and job['KeepAlive'] is True
    assert job['Nice'] > 0 and job['LowPriorityIO'] is True, 'low-priority daemon'
    assert job['StandardErrorPath'] == job['StandardOutPath'] == '/var/mobile/Library/Logs/vedetted.log'
    assert 'AbandonProcessGroup' not in job, 'worker must be cleaned up with the job'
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
        load = function(post, 'load_engine() {')
        assert load.index('launchctl bootstrap system "$job"') < load.index('launchctl load -w "$job"'), 'bootstrap system first'
        assert load.index('wait_engine_exit') < load.index('launchctl bootstrap system')
        assert 'prepare_engine_log' in load and 'engine_pid' in load
        assert 'launchctl print "$engine_label"' in post and 'engine_label=system/com.doimty.vedetted' in post
        assert 'engine_log=/var/mobile/Library/Logs/vedetted.log' in post
        unload = function(pre, 'unload_engine() {')
        assert unload.index('pids="$(engine_pids)"') < unload.index('launchctl bootout "$engine_label"') < \
            unload.index('launchctl unload "$job"') < unload.index('wait_engine_exit "$pids"')
        assert 'killall' not in pre, 'prerm never kills by name'
        assert "grep -q 'vedetted$'" in pre and 'kill -9 "$p"' in pre
    assert '/var/jb/Library/LaunchDaemons/com.doimty.vedetted.plist' in files['layout-rootless/DEBIAN/postinst']
    stage = files['ci/stage_release.py']
    assert "'<string>/var/jb/usr/libexec/vedetted</string>'" in stage
    assert "fields.get('Version','').strip()!='1.2.0'" in stage
    assert 'check_engine_job(plistlib.loads(job.read_bytes()))' in stage and "if 'AbandonProcessGroup' in job" in stage
    assert 'Version: 1.2.0\n' in files['control']


class VedettedEngine(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        names = [ENGINE, FORWARDER, 'VDTProcessManager.mm', 'VDTNiceRuntime.mm', 'VDTResourceSystemBackend.mm',
                 'layout/Library/LaunchDaemons/com.doimty.vedetted.plist', 'Makefile', 'vedetted/Makefile',
                 'vedetted/Entitlements.plist', 'layout/DEBIAN/postinst', 'layout/DEBIAN/prerm',
                 'layout-rootless/DEBIAN/postinst', 'layout-rootless/DEBIAN/prerm', 'ci/stage_release.py', 'control',
                 'vedetted/main.mm']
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

    def test_settings_status_line(self):
        root = text('vedetteprefs/VDTRootListController.m')
        line = function(root, 'static NSString *VDTEngineStatusLine(Class owner) {')
        assert 'now - beat' not in line and 'int64_t age =' in line and 'age >= -5' in line, 'no unsigned underflow'
        assert 'VDT_ENGINE_DIAGNOSTIC_NN' in line
        for key in ('Engine: needs root (running as uid %@)', 'Engine: running (child-supervisor mode)',
                    'Engine: running, memory limit still %@ MB (may be killed by jetsam)', 'Engine: running, memory limit unknown',
                    'Engine: running', 'Engine: not responding (vedetted)'):
            self.assertIn('@"' + key + '"', line)
            for lang in ('en', 'zh-Hans'):
                strings = text('vedetteprefs/Resources/%s.lproj/Localizable.strings' % lang)
                self.assertEqual(strings.count('"' + key + '" = '), 1, lang + ': ' + key)
        appear = function(root, '- (void)viewWillAppear:(BOOL)animated {')
        self.assertIn('VDTEnabledFooter(self.class)', appear)
        self.assertIn('[self reloadSpecifier:_enabledGroupSpecifier animated:NO];', appear)

    def test_diagnostic_layout(self):
        header = text('VDTEngine.h')
        self.assertIn('#define VDT_ENGINE_DIAGNOSTIC_NN "com.doimty.vedette.engine-diagnostic.v1"', header)
        self.assertIn('#define VDT_ENGINE_HEARTBEAT_SECONDS 30', header)
        self.assertLess(30 * 2, 90, 'stale threshold covers two missed beats')

    def test_daemon(self):
        daemon_contract(self.files['vedetted/main.mm'])

    def test_daemon_mutations_are_rejected(self):
        main = self.files['vedetted/main.mm']
        for old, new in [
            ('    if (lock == -2) exit(0);', '    if (lock == -2) for (;;) sleep(1);'),
            ('        vlog("singleton: unavailable engine=not-started");\n        exit(0);', '        vlog("singleton: unavailable engine=not-started");'),
            ('    sigpending(&pending);\n', ''),
            ('if (reaped != child) {', 'if (reaped < 0) {'),
            ('flock(fd, LOCK_EX | LOCK_NB)', 'flock(fd, LOCK_EX)'),
            ('    posix_spawnattr_setflags(&attr, POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF);\n',
             '    posix_spawnattr_setflags(&attr, POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETPGROUP);\n'),
            ('        dispatch_main();\n    }\n    int32_t activeMB = 0;', '        return 78;\n    }\n    int32_t activeMB = 0;'),
        ]:
            with self.subTest(mutation=old[:40]):
                self.assertEqual(main.count(old), 1, old)
                with self.assertRaises((AssertionError, ValueError)):
                    daemon_contract(main.replace(old, new, 1))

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
                (tools / 'launchctl').write_text(
                    '#!/bin/sh\necho "launchctl $*" >> "$VDT_TEST_LOG"\n'
                    'if [ "$1" = bootstrap ] && [ -n "${VDT_TEST_BOOTSTRAP_FAIL:-}" ]; then exit 5; fi\n'
                    'if [ "$1" = print ]; then printf "\\tstate = running\\n\\tpid = %s\\n" "${VDT_TEST_PID:-1}"; fi\n'
                    'exit 0\n')
                (tools / 'killall').write_text('#!/bin/sh\necho "killall $*" >> "$VDT_TEST_LOG"\nexit 0\n')
                # ps confirms only pids listed as engine processes (never logs).
                (tools / 'ps').write_text('#!/bin/sh\nif grep -qx "$2" "$VDT_TEST_ENGINE" 2>/dev/null; then '
                                          'echo /usr/libexec/vedetted; else echo /usr/sbin/other; fi\n')
                (tools / 'sleep').write_text('#!/bin/sh\necho "sleep $*" >> "$VDT_TEST_LOG"\nexit 0\n')
                (tools / 'jbroot').write_text('#!/bin/sh\nprintf "%s\\n" "$VDT_TEST_ROOT"\n')
                for path in tools.iterdir():
                    path.chmod(0o755)
                text_ = (ROOT / scheme / 'DEBIAN/postinst').read_text()
                prerm = (ROOT / scheme / 'DEBIAN/prerm').read_text()
                logs = root / 'var/mobile/Library/Logs'
                text_ = text_.replace('engine_log=/var/mobile/Library/Logs/vedetted.log',
                                      'engine_log=' + str(logs) + '/vedetted.log')
                text_ = text_.replace('mkdir -p /var/mobile/Library/Logs', 'mkdir -p ' + str(logs))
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
                       'VDT_TEST_ROOT': str(root), 'VDT_TEST_LOG': str(log), 'VDT_TEST_ALIVE': str(root / 'alive')}
                env['VDT_TEST_ENGINE'] = str(root / 'engine-pids')
                run = lambda name, *args, **extra: subprocess.run([bash, str(root / name), *args],
                                                                  env={**env, **extra}, capture_output=True)
                self.assertEqual(run('postinst', 'configure').returncode, 0)
                calls = log.read_text().splitlines()
                self.assertEqual(calls, ['nicectl resource-resume', 'nicectl resume', 'killall -9 runningboardd',
                                         'launchctl print system/com.doimty.vedetted',
                                         'launchctl bootout system/com.doimty.vedetted',
                                         'launchctl bootstrap system ' + str(job),
                                         'launchctl print system/com.doimty.vedetted'])
                self.assertTrue((logs / 'vedetted.log').is_file(), 'log file pre-created')
                log.unlink()
                # bootstrap refused: legacy load -w is the fallback, pid still verified.
                self.assertEqual(run('postinst', 'configure', VDT_TEST_BOOTSTRAP_FAIL='1').returncode, 0)
                calls = log.read_text().splitlines()
                self.assertEqual(calls[5:], ['launchctl bootstrap system ' + str(job), 'launchctl load -w ' + str(job),
                                             'launchctl print system/com.doimty.vedetted'])
                log.unlink()
                # removal: restore first, then bootout, then wait for the (real,
                # confirmed) engine process; it is SIGKILLed after 10 s.
                stuck = subprocess.Popen(['/bin/sleep', '60'])
                try:
                    (root / 'engine-pids').write_text('%d\n' % stuck.pid)
                    self.assertEqual(run('prerm', 'remove', VDT_TEST_PID=str(stuck.pid)).returncode, 0)
                    self.assertEqual(stuck.wait(timeout=10), -9)
                finally:
                    if stuck.poll() is None:
                        stuck.kill()
                calls = log.read_text().splitlines()
                self.assertEqual(calls[:4], ['nicectl resource-restore-for-removal', 'nicectl restore-for-removal',
                                             'launchctl print system/com.doimty.vedetted',
                                             'launchctl bootout system/com.doimty.vedetted'])
                self.assertEqual(calls[4:], ['sleep 1'] * 10)
                log.unlink()
                # upgrade: a stale lock-file pid that is not vedetted is never waited on or killed.
                lock = (root / 'var/jb' if scheme == 'layout-rootless' else root) / 'var/tmp/com.doimty.vedette.engine/engine.lock'
                lock.parent.mkdir(parents=True)
                other = subprocess.Popen(['/bin/sleep', '60'])
                try:
                    lock.write_text('%d\n' % other.pid)
                    (root / 'engine-pids').write_text('')
                    self.assertEqual(run('prerm', 'upgrade').returncode, 0)
                    self.assertIsNone(other.poll(), 'unconfirmed pid left alone')
                finally:
                    other.kill()
                    other.wait()
                self.assertEqual(log.read_text().splitlines(),
                                 ['launchctl print system/com.doimty.vedetted', 'launchctl bootout system/com.doimty.vedetted'])


if __name__ == '__main__':
    unittest.main(verbosity=2)
