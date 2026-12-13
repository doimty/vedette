//  Copyright (c) 2021 udevs
//
//  This file is subject to the terms and conditions defined in
//  file 'LICENSE', which is part of this source code package.

#import "Common.h"
#import "VDTProcessManager.h"
#import "VDTShared.h"
#import "VDTProbe.h"
#import "VDTProcessIdentity.h"
#import "VDTNiceRuntime.h"
#import "VDTNiceShared.h"
#import "VDTResourceRuntime.h"
#import "VDTResourceShared.h"

#include <limits.h>
#include <notify.h>
#include <objc/message.h>
#include <errno.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#pragma mark - Serial queue for prefs/monitoring work
// All prefs reload and process scanning work is serialized here to prevent
// concurrent reloadPrefs calls from racing on PID lookups and syscalls.

static dispatch_queue_t vedette_serial_queue(){
    static dispatch_once_t once;
    static dispatch_queue_t q;
    dispatch_once(&once, ^{
        q = dispatch_queue_create("com.udevs.vedette.serial", DISPATCH_QUEUE_SERIAL);
    });
    return q;
}

#pragma mark - Darwin notification helpers

// PID state is only a fast path. Darwin notifications may coalesce, so
// runningboardd also performs a debounced scan for configured instances that
// were not represented by the last state value.
static void notify_new_pid(const char *notificationName, uint64_t pid){
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_HIGH, 0), ^{
        int token = 0;
        if (notify_register_check(notificationName, &token) == NOTIFY_STATUS_OK) {
            // State is optional acceleration. The name-only post still triggers
            // runningboardd's full catch-up scan if state storage fails.
            notify_set_state(token, pid);
            notify_cancel(token);
        }
        notify_post(notificationName);
    });
}

#pragma mark - RunningBoard state forwarding

static void enqueue_process_state_pid(pid_t pid);

// The hook runs inside runningboardd, the same process as the engine, so the
// PID goes straight into the engine queue's pending set: no Darwin notify
// state, which holds one value and lost PIDs in a burst.
static void forward_process_state(pid_t pid){
    if (pid <= 1) return;
    enqueue_process_state_pid(pid);
}

static pid_t rb_process_pid(id process){
    static SEL selector;
    if (!selector) selector = sel_registerName("rbs_pid");
    if (!process || ![process respondsToSelector:selector]) return 0;
    return ((pid_t (*)(id, SEL))objc_msgSend)(process, selector);
}

// Optional runningboardd hook. The class and selector can differ on newer
// systems; the periodic drift check remains the fallback.
%group VDTRunningBoardStateForwarder
%hook RBProcess
- (void)_applyState:(id)state {
    %orig;
    @try {
        forward_process_state(rb_process_pid(self));
    } @catch (NSException *exception) {
        // State forwarding must never affect RunningBoard.
    }
}
%end
%end

static void install_runningboard_state_forwarder(void){
    Class processClass = objc_getClass("RBProcess");
    SEL applyState = sel_registerName("_applyState:");
    Method method = processClass ? class_getInstanceMethod(processClass, applyState) : NULL;
    const char *types = method ? method_getTypeEncoding(method) : NULL;
    if (types && types[0] == 'v' &&
        method_getNumberOfArguments(method) == 3 &&
        [processClass instancesRespondToSelector:sel_registerName("rbs_pid")]) {
        %init(VDTRunningBoardStateForwarder);
    } else {
        NSLog(@"Vedette: RunningBoard state hook unavailable; drift checks remain active.");
    }
}

#pragma mark runningboardd

static int notify_pid_token;
static BOOL launch_catch_up_scheduled;
static BOOL reported_pid_drain_scheduled;
static BOOL state_pid_drain_scheduled;

static NSMutableSet<NSNumber *> *pending_reported_pids(){
    static dispatch_once_t once;
    static NSMutableSet<NSNumber *> *pids;
    dispatch_once(&once, ^{ pids = [NSMutableSet set]; });
    return pids;
}

static NSMutableSet<NSNumber *> *pending_state_pids(){
    static dispatch_once_t once;
    static NSMutableSet<NSNumber *> *pids;
    dispatch_once(&once, ^{ pids = [NSMutableSet set]; });
    return pids;
}

static NSMutableSet<NSString *> *state_seen_instances(){
    static dispatch_once_t once;
    static NSMutableSet<NSString *> *instances;
    dispatch_once(&once, ^{ instances = [NSMutableSet set]; });
    return instances;
}

static NSMutableSet<NSString *> *tracked_process_instances(){
    static dispatch_once_t once;
    static NSMutableSet<NSString *> *instances;
    dispatch_once(&once, ^{
        instances = [NSMutableSet set];
    });
    return instances;
}

static NSMutableDictionary<NSString *, NSDictionary *> *managed_process_targets(){
    static dispatch_once_t once;
    static NSMutableDictionary<NSString *, NSDictionary *> *targets;
    dispatch_once(&once, ^{
        targets = [NSMutableDictionary dictionary];
    });
    return targets;
}

static NSMutableDictionary<NSString *, NSNumber *> *launch_reapply_times(){
    static dispatch_once_t once;
    static NSMutableDictionary<NSString *, NSNumber *> *times;
    dispatch_once(&once, ^{ times = [NSMutableDictionary dictionary]; });
    return times;
}

// This snapshot is confined to vedette_serial_queue. It contains only the
// validated configuration, never a PID-lifetime proof; target identity is
// still rechecked immediately before each policy syscall.
static NSArray<NSDictionary *> *normalized_configs_snapshot;
static NSArray<NSDictionary *> *normalized_resource_rules_snapshot;
static NSDictionary<NSString *, NSDictionary *> *normalized_nice_rules_snapshot;

static NSArray<NSDictionary *> *current_normalized_configs_sync(void){
    if (!normalized_configs_snapshot){
        normalized_configs_snapshot = [vdt_configs_from_prefs(VDTGetPrefs()) copy];
    }
    return normalized_configs_snapshot;
}

static NSArray<NSDictionary *> *current_normalized_resource_rules_sync(void){
    if (!normalized_resource_rules_snapshot){
        normalized_resource_rules_snapshot = [vdt_resource_rules_from_prefs(VDTResourceReadPreferences()) copy];
    }
    return normalized_resource_rules_snapshot;
}

static NSDictionary<NSString *, NSDictionary *> *current_normalized_nice_rules_sync(void){
    if (!normalized_nice_rules_snapshot){
        normalized_nice_rules_snapshot = [VDTNiceRulesFromPrefs(VDTGetPrefs()) copy];
    }
    return normalized_nice_rules_snapshot;
}

// Identity of the prefs file the snapshots above were built from. Darwin
// notifications are only a hint: timer passes compare this with the file and
// reload when it differs, so one missed or late PREFS_CHANGED cannot leave a
// stale rule set in place until the user happens to save again.
typedef struct { BOOL valid, missing; dev_t dev; ino_t ino; off_t size; struct timespec mtime, ctime; } VDTPrefsFingerprint;
static VDTPrefsFingerprint loaded_prefs_fingerprint;
static BOOL prefs_reload_retry_needed;
static void reloadPrefsSync();

static VDTPrefsFingerprint prefs_fingerprint_now(void){
    VDTPrefsFingerprint fp = {};
    struct stat st;
    if (stat(PREFS_PATH.fileSystemRepresentation, &st) == 0) {
        fp.valid = YES; fp.dev = st.st_dev; fp.ino = st.st_ino; fp.size = st.st_size;
        fp.mtime = st.st_mtimespec; fp.ctime = st.st_ctimespec;
    } else if (errno == ENOENT) {
        fp.valid = YES; fp.missing = YES;
    }
    return fp;
}
static BOOL prefs_fingerprint_equal(VDTPrefsFingerprint a, VDTPrefsFingerprint b){
    if (!a.valid || !b.valid) return NO;
    if (a.missing || b.missing) return a.missing == b.missing;
    return a.dev == b.dev && a.ino == b.ino && a.size == b.size &&
        a.mtime.tv_sec == b.mtime.tv_sec && a.mtime.tv_nsec == b.mtime.tv_nsec &&
        a.ctime.tv_sec == b.ctime.tv_sec && a.ctime.tv_nsec == b.ctime.tv_nsec;
}
// Missing file = empty configuration (first install). Unreadable or corrupt
// is NOT empty: getPrefs() used to turn it into @{} and drop every rule.
static NSDictionary *read_prefs_for_reload(void){
    NSError *error = nil;
    NSData *data = [NSData dataWithContentsOfFile:PREFS_PATH options:0 error:&error];
    if (!data) return [error.domain isEqual:NSCocoaErrorDomain] && error.code == NSFileReadNoSuchFileError ? @{} : nil;
    id raw = [NSPropertyListSerialization propertyListWithData:data options:NSPropertyListImmutable format:NULL error:nil];
    return [raw isKindOfClass:[NSDictionary class]] ? raw : nil;
}
// Must run on vedette_serial_queue. Returns YES when a full reload ran.
static BOOL reload_prefs_if_changed_sync(void){
    if (!prefs_reload_retry_needed &&
        prefs_fingerprint_equal(loaded_prefs_fingerprint, prefs_fingerprint_now())) return NO;
    reloadPrefsSync();
    return YES;
}

static NSString *target_instance_key(NSDictionary *target){
    NSNumber *pid = [target[VDTTargetPidKey] isKindOfClass:[NSNumber class]] ? target[VDTTargetPidKey] : nil;
    NSNumber *seconds = [target[VDTTargetStartSecondsKey] isKindOfClass:[NSNumber class]] ? target[VDTTargetStartSecondsKey] : nil;
    NSNumber *microseconds = [target[VDTTargetStartMicrosecondsKey] isKindOfClass:[NSNumber class]] ? target[VDTTargetStartMicrosecondsKey] : nil;
    NSString *identity = [target[VDTTargetExecutablePathKey] isKindOfClass:[NSString class]] ? target[VDTTargetExecutablePathKey] : nil;
    if (!identity) {
        identity = [target[VDTTargetProcCommKey] isKindOfClass:[NSString class]] ? target[VDTTargetProcCommKey] : nil;
    }
    if (pid.intValue <= 0 || !seconds || !microseconds || identity.length == 0) return nil;

    return [NSString stringWithFormat:@"%d:%llu:%llu:%@",
            pid.intValue,
            seconds.unsignedLongLongValue,
            microseconds.unsignedLongLongValue,
            identity];
}

static BOOL target_has_enabled_policy(NSDictionary *target){
    NSNumber *policy = [target[VDTConfigPolicyKey] isKindOfClass:[NSNumber class]] ? target[VDTConfigPolicyKey] : nil;
    if (!policy) return NO;

    VDTViolationPolicy value = (VDTViolationPolicy)policy.unsignedLongValue;
    return value == VDTViolationPolicyMonitorAndTerminate ||
        value == VDTViolationPolicyThrottle;
}

static BOOL launch_reapply_is_throttled(NSDictionary *target){
    NSNumber *pid = [target[VDTTargetPidKey] isKindOfClass:[NSNumber class]] ? target[VDTTargetPidKey] : nil;
    if (!pid) return YES;
    NSString *pidKey = pid.stringValue;
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    NSNumber *last = launch_reapply_times()[pidKey];
    if (last && now - last.doubleValue < 1.0) return YES;
    if (launch_reapply_times().count > 4096) [launch_reapply_times() removeAllObjects];
    launch_reapply_times()[pidKey] = @(now);
    return NO;
}

static void apply_launch_target_sync(NSDictionary *target, BOOL reapply){
    // CPU/resource dedup stays independent of the nice target pipeline. A
    // launch is once per instance; RunningBoard state changes may re-assert a
    // managed enabled rule, at most once per PID per second.
    NSString *instanceKey = target_instance_key(target);
    if (!instanceKey) return;
    BOOL tracked = [tracked_process_instances() containsObject:instanceKey];
    BOOL enabled = target_has_enabled_policy(target);
    if (tracked && (!reapply || !enabled)) return;
    if (tracked && launch_reapply_is_throttled(target)) return;

    // A newly launched disabled target starts from system defaults. If this
    // instance was previously managed, however, explicitly retire that policy.
    if (!enabled) {
        if (!managed_process_targets()[instanceKey] || vdt_apply_target(target)) {
            [managed_process_targets() removeObjectForKey:instanceKey];
            [tracked_process_instances() addObject:instanceKey];
        }
        return;
    }

    // Record every target that may have been touched, including a partial
    // transition, so deleting its config can still trigger a later restore.
    managed_process_targets()[instanceKey] = target;
    if (vdt_apply_target(target)) {
        [tracked_process_instances() addObject:instanceKey];
    }
}

static void apply_launch_target_if_needed(NSDictionary *target){
    apply_launch_target_sync(target, NO);
}

static void reapply_launch_target_for_state_sync(NSDictionary *target){
    apply_launch_target_sync(target, YES);
}

static NSString *config_identity_key(NSNumber *type, NSString *identifier){
    if (![type isKindOfClass:[NSNumber class]] ||
        ![identifier isKindOfClass:[NSString class]] || identifier.length == 0) {
        return nil;
    }
    return [NSString stringWithFormat:@"%lu:%@", (unsigned long)type.unsignedLongValue, identifier];
}

static NSSet<NSString *> *active_config_keys(NSArray<NSDictionary *> *configs){
    NSMutableSet<NSString *> *keys = [NSMutableSet set];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (NSDictionary *config in configs) {
        NSString *key = config_identity_key(config[VDTConfigTypeKey], config[VDTConfigIdentifierKey]);
        if (!key || [seen containsObject:key]) continue;
        [seen addObject:key];

        NSNumber *enabled = [config[VDTConfigEnabledKey] isKindOfClass:[NSNumber class]] ?
            config[VDTConfigEnabledKey] : nil;
        if (enabled.boolValue) [keys addObject:key];
    }
    return keys;
}

static void retire_targets_without_active_config(NSArray<NSDictionary *> *configs){
    NSSet<NSString *> *activeKeys = active_config_keys(configs);
    for (NSString *instanceKey in [managed_process_targets().allKeys copy]) {
        NSDictionary *oldTarget = managed_process_targets()[instanceKey];
        if (!vdt_target_instance_is_current(oldTarget)) {
            [managed_process_targets() removeObjectForKey:instanceKey];
            [tracked_process_instances() removeObject:instanceKey];
            continue;
        }

        NSString *configKey = config_identity_key(oldTarget[VDTConfigTypeKey],
                                                   oldTarget[VDTTargetNameKey]);
        if (configKey && [activeKeys containsObject:configKey]) continue;

        if (!vdt_target_is_current(oldTarget)) {
            // The PID lifetime still matches, but identity is temporarily
            // unavailable or changed. Keep the record and retry; never clean a
            // target whose bound executable cannot be proved current.
            continue;
        }

        NSMutableDictionary *restoreTarget = [oldTarget mutableCopy];
        // Resource intents are not re-applied from a retire pass. Revert
        // records arrive with the write channel (M6 enablement); until then
        // the resource stage settles as a no-op instead of guessing a restore.
        [restoreTarget removeObjectForKey:VDTTargetMemoryRuleKey];
        [restoreTarget removeObjectForKey:VDTTargetJetsamRuleKey];
        restoreTarget[VDTConfigPercentageKey] = @0;
        restoreTarget[VDTConfigIntervalKey] = @0;
        restoreTarget[VDTConfigPolicyKey] = @(VDTViolationPolicyNone);
        if (vdt_apply_target(restoreTarget)) {
            [managed_process_targets() removeObjectForKey:instanceKey];
            [tracked_process_instances() removeObject:instanceKey];
        }
    }
}

// One coalesced retry task, never a resident timer or repeated PID scan.
static BOOL nice_retry_scheduled;
static NSUInteger nice_retry_generation;
static void invalidate_nice_retry_sync(void){
    ++nice_retry_generation;
    nice_retry_scheduled = NO;
}
static void schedule_nice_retry_sync(void){
    NSTimeInterval delay = vdt_nice_next_retry_delay();
    if (nice_retry_scheduled || delay < 0) return;
    nice_retry_scheduled = YES;
    NSUInteger generation = nice_retry_generation;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(MAX(0.25, delay) * NSEC_PER_SEC)),
                   vedette_serial_queue(), ^{
        if (generation != nice_retry_generation) return;
        nice_retry_scheduled = NO;
        vdt_nice_reconcile();
        vdt_nice_publish();
        schedule_nice_retry_sync();
    });
}

static void apply_nice_targets_sync(NSArray<NSDictionary *> *targets){
    // Never send these identity-only targets through vdt_apply_target: a
    // nice-only rule must neither clear CPU limits nor replace CPU inheritance.
    for (NSDictionary *target in targets) vdt_nice_apply(target);
    schedule_nice_retry_sync();
}

// Resource work never passes through CPU's launch dedup. Retries reuse only
// resolved metadata; every backend operation still proves the live identity.
static NSArray<NSDictionary *> *resource_retry_targets;
static BOOL resource_retry_scheduled;
static NSUInteger resource_retry_generation;
static void invalidate_resource_retry_sync(void){
    ++resource_retry_generation;
    resource_retry_scheduled = NO;
    resource_retry_targets = nil; // never replay target intents from an earlier configuration
}
static void schedule_resource_retry_sync(void){
    NSTimeInterval delay = vdt_resource_next_retry_delay();
    if (resource_retry_scheduled || delay < 0) return;
    resource_retry_scheduled = YES;
    NSUInteger generation = resource_retry_generation;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(MAX(0.25, delay) * NSEC_PER_SEC)),
                   vedette_serial_queue(), ^{
        if (generation != resource_retry_generation) return;
        resource_retry_scheduled = NO;
        // A retry is a partial pass: no full batch, no latestCheck change, and
        // only targets that own an expired deadline are applied again.
        NSArray<NSDictionary *> *due = vdt_resource_due_targets(resource_retry_targets ?: @[]);
        vdt_resource_reconcile(resource_retry_targets ?: @[]);
        for (NSDictionary *target in due) vdt_apply_resource_target(target);
        vdt_resource_publish();
        schedule_resource_retry_sync();
    });
}
static void apply_resource_targets_sync(NSArray<NSDictionary *> *targets, BOOL fullSnapshot, BOOL enumerationComplete, int scanError){
    // Only a full snapshot opens a full batch. A single-process pass (launch,
    // RunningBoard state) updates just its own rows in an implicit partial batch.
    if (fullSnapshot) vdt_resource_begin_check(targets, enumerationComplete, scanError);
    if (fullSnapshot && enumerationComplete) {
        resource_retry_targets = [targets copy];
    } else {
        // An incomplete scan does not prove earlier targets are gone: merge it
        // like a partial pass instead of emptying the retry set.
        NSMutableDictionary *byInstance = [NSMutableDictionary dictionary];
        for (NSDictionary *target in resource_retry_targets) {
            NSString *key = target_instance_key(target); if (key) byInstance[key] = target;
        }
        for (NSDictionary *target in targets) {
            NSString *key = target_instance_key(target); if (key) byInstance[key] = target;
        }
        resource_retry_targets = byInstance.allValues;
    }
    if (fullSnapshot) vdt_resource_reconcile(targets);
    for (NSDictionary *target in targets) vdt_apply_resource_target(target);
    vdt_resource_publish();
    schedule_resource_retry_sync();
}

static NSString *live_instance_token(pid_t pid){
    struct vdt_proc_bsdinfo info = {};
    if (pid <= 1 || proc_pidinfo(pid, VDT_PROC_PIDTBSDINFO, 0, &info, sizeof(info)) != (int)sizeof(info) ||
        info.pbi_pid != (uint32_t)pid) return nil;
    return [NSString stringWithFormat:@"%d:%llu:%llu", pid,
            (unsigned long long)info.pbi_start_tvsec, (unsigned long long)info.pbi_start_tvusec];
}

static BOOL engine_manages_pid(pid_t pid){
    if (vdt_resource_manages_pid(pid)) return YES;
    NSString *prefix = [NSString stringWithFormat:@"%d:", pid];
    for (NSString *key in managed_process_targets()) if ([key hasPrefix:prefix]) return YES;
    for (NSDictionary *target in resource_retry_targets)
        if ([target[VDTTargetPidKey] intValue] == pid) return YES;
    return NO;
}

// RunningBoard applied a new state to this PID (role, jetsam band or memory
// limit). Re-assert the rules for this exact validated instance.
static void handle_process_state_pid_sync(pid_t pid){
    if (pid <= 1 || pid == getpid()) return;
    NSString *instance = live_instance_token(pid);
    if (!instance) return;
    BOOL firstSighting = ![state_seen_instances() containsObject:instance];
    if (firstSighting) {
        if (state_seen_instances().count > 4096) [state_seen_instances() removeAllObjects];
        [state_seen_instances() addObject:instance];
    } else if (!engine_manages_pid(pid)) {
        return;
    }

    // First sighting also covers processes that never self-report. Later state
    // changes are limited to instances already managed by an engine pipeline.
    NSArray<NSDictionary *> *configs = current_normalized_configs_sync();
    NSArray<NSDictionary *> *targets = vdt_targets_for_pid(pid, configs,
        current_normalized_resource_rules_sync());
    NSArray<NSDictionary *> *niceTargets = vdt_nice_targets_for_pid_from_rules(pid,
        current_normalized_nice_rules_sync());
    if (!targets.count && !niceTargets.count) return;
    apply_nice_targets_sync(niceTargets);
    if (targets.count) {
        if (firstSighting) apply_launch_target_if_needed(targets.firstObject);
        else reapply_launch_target_for_state_sync(targets.firstObject);
    }
    apply_resource_targets_sync(targets, NO, NO, 0);
    vdt_nice_publish();
}

static void reconcile_unreported_processes_sync(){
    // The 120 s scan must not keep resolving with a stale rule snapshot.
    if (reload_prefs_if_changed_sync()) return; // the reload already ran the full pass
    NSArray<NSDictionary *> *configs = current_normalized_configs_sync();
    BOOL scanComplete = NO; int scanError = 0;
    NSArray<NSDictionary *> *targets = vdt_resolve_targets_checked(configs, current_normalized_resource_rules_sync(), &scanComplete, &scanError);
    NSMutableSet<NSString *> *liveInstances = [NSMutableSet set];

    retire_targets_without_active_config(configs);
    vdt_nice_reconcile();
    apply_nice_targets_sync(vdt_nice_resolve_targets_from_rules(current_normalized_nice_rules_sync()));
    for (NSDictionary *target in targets) {
        NSString *instanceKey = target_instance_key(target);
        if (instanceKey) [liveInstances addObject:instanceKey];
        apply_launch_target_if_needed(target);
    }

    // Forget exited instances so a reused PID with a new start-time token is
    // independently eligible on the next launch signal.
    [tracked_process_instances() intersectSet:liveInstances];
    apply_resource_targets_sync(targets, YES, scanComplete, scanError);
    vdt_nice_publish();
}

static void drift_check_sync(void){
    // Every 30 s: the saved file is the authority, PREFS_CHANGED only a hint.
    reload_prefs_if_changed_sync();
    vdt_nice_verify_managed();
    vdt_nice_publish();
    schedule_nice_retry_sync();
    NSUInteger executions = vdt_resource_verify_managed(resource_retry_targets ?: @[],
        ^BOOL(NSDictionary *target) { return vdt_apply_resource_target(target); });
    if (executions) vdt_resource_publish();
    schedule_resource_retry_sync();
}

static dispatch_source_t drift_timer;
static dispatch_source_t fallback_scan_timer;

static dispatch_source_t start_engine_timer(int64_t seconds, dispatch_block_t work){
    dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0,
        vedette_serial_queue());
    if (!timer) return nil;
    uint64_t interval = (uint64_t)seconds * NSEC_PER_SEC;
    dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, (int64_t)interval),
        interval, interval / 10);
    dispatch_source_set_event_handler(timer, work);
    dispatch_resume(timer);
    return timer;
}

static void install_engine_timers(void){
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        drift_timer = start_engine_timer(30, ^{ drift_check_sync(); });
        fallback_scan_timer = start_engine_timer(120, ^{ reconcile_unreported_processes_sync(); });
    });
}

static void schedule_launch_catch_up_sync(){
    if (launch_catch_up_scheduled) return;
    launch_catch_up_scheduled = YES;

    // The reported PID was already handled by the fast path. One trailing scan
    // covers PIDs whose shared state was overwritten and launches coalesced
    // during this burst; a second, immediate full scan per launch only doubled
    // proc_listpids + LaunchServices work inside runningboardd.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC),
                   vedette_serial_queue(), ^{
        launch_catch_up_scheduled = NO;
        reconcile_unreported_processes_sync();
    });
}

static void handle_reported_pid_sync(pid_t pid){
    NSArray<NSDictionary *> *configs = current_normalized_configs_sync();
    NSArray<NSDictionary *> *targets = vdt_targets_for_pid(pid, configs, current_normalized_resource_rules_sync());
    NSArray<NSDictionary *> *niceTargets = vdt_nice_targets_for_pid_from_rules(pid, current_normalized_nice_rules_sync());
    apply_nice_targets_sync(niceTargets);

    if (targets.count == 0 && niceTargets.count == 0) {
        VDTProbeRecord(@"runningboardd.receivedNewProcSkipped", @{
            @"pid": @(pid),
            @"reason": @"notConfigured"
        });
    } else if (targets.count) {
        apply_launch_target_if_needed(targets.firstObject);
    }
    apply_resource_targets_sync(targets, NO, NO, 0);
    schedule_launch_catch_up_sync();
}

static void schedule_reported_pid_drain_sync(void){
    if (reported_pid_drain_scheduled) return;
    reported_pid_drain_scheduled = YES;
    dispatch_async(vedette_serial_queue(), ^{
        reported_pid_drain_scheduled = NO;
        NSArray<NSNumber *> *pids = pending_reported_pids().allObjects;
        [pending_reported_pids() removeAllObjects];
        for (NSNumber *pid in pids) handle_reported_pid_sync((pid_t)pid.intValue);
        if (!pids.count) schedule_launch_catch_up_sync();
    });
}

static void schedule_state_pid_drain_sync(void){
    if (state_pid_drain_scheduled) return;
    state_pid_drain_scheduled = YES;
    dispatch_async(vedette_serial_queue(), ^{
        state_pid_drain_scheduled = NO;
        NSArray<NSNumber *> *pids = pending_state_pids().allObjects;
        [pending_state_pids() removeAllObjects];
        for (NSNumber *pid in pids) handle_process_state_pid_sync((pid_t)pid.intValue);
    });
}

static void enqueue_process_state_pid(pid_t pid){
    dispatch_async(vedette_serial_queue(), ^{
        // Bounded: a flood falls back to one full reconciliation scan.
        if (pending_state_pids().count >= 512) {
            [pending_state_pids() removeAllObjects];
            schedule_launch_catch_up_sync();
            return;
        }
        [pending_state_pids() addObject:@(pid)];
        schedule_state_pid_drain_sync();
    });
}

// Core prefs reload logic. Must be called on vedette_serial_queue.
static void reloadPrefsSync(){
    // Taken BEFORE the read: a file replaced in between only costs one extra reload.
    VDTPrefsFingerprint fingerprint = prefs_fingerprint_now();
    NSDictionary *newPrefs = read_prefs_for_reload();
    if (!newPrefs) {
        // Unreadable, corrupt or mid-replacement: keep the loaded rules and
        // retry on the next timer pass instead of applying an empty set.
        prefs_reload_retry_needed = YES;
        return;
    }
    prefs_reload_retry_needed = NO;
    loaded_prefs_fingerprint = fingerprint;
    NSArray<NSDictionary *> *configs = vdt_configs_from_prefs(newPrefs);
    NSDictionary *resourcePrefs = VDTResourceReadPreferences();
    NSArray<NSDictionary *> *resourceRules = vdt_resource_rules_from_prefs(resourcePrefs);
    VDTSetPrefs(newPrefs);
    normalized_configs_snapshot = [configs copy];
    normalized_resource_rules_snapshot = [resourceRules copy];
    normalized_nice_rules_snapshot = [VDTNiceRulesFromPrefs(newPrefs) copy];
    invalidate_nice_retry_sync();
    vdt_nice_reload(newPrefs);
    invalidate_resource_retry_sync();
    vdt_resource_reload(resourcePrefs);

    BOOL scanComplete = NO; int scanError = 0;
    NSArray<NSDictionary *> *targets = vdt_resolve_targets_checked(configs, resourceRules, &scanComplete, &scanError);
    HBLogDebug(@"Vedette configs: %@", configs);
    HBLogDebug(@"Vedette targets: %@", targets);

    retire_targets_without_active_config(configs);
    vdt_nice_reconcile();
    apply_nice_targets_sync(vdt_nice_resolve_targets_from_rules(current_normalized_nice_rules_sync()));
    [tracked_process_instances() removeAllObjects];
    for (NSDictionary *target in targets) {
        NSString *instanceKey = target_instance_key(target);
        if (!instanceKey) continue;

        BOOL enabled = target_has_enabled_policy(target);
        BOOL success = YES;
        if (enabled) {
            managed_process_targets()[instanceKey] = target;
            success = vdt_apply_target(target);
        } else if (managed_process_targets()[instanceKey]) {
            success = vdt_apply_target(target);
            if (success) [managed_process_targets() removeObjectForKey:instanceKey];
        }
        if (success) [tracked_process_instances() addObject:instanceKey];
    }
    apply_resource_targets_sync(targets, YES, scanComplete, scanError);
    vdt_nice_publish();
}

// Bursts (switch + slider, several rows) collapse into one trailing reload.
// It reads the file when it runs, so it covers every notification before it.
static BOOL prefs_reload_scheduled;
static void schedule_prefs_reload_sync(void){
    if (prefs_reload_scheduled) return;
    prefs_reload_scheduled = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 150 * NSEC_PER_MSEC), vedette_serial_queue(), ^{
        prefs_reload_scheduled = NO;
        reloadPrefsSync();
    });
}
// Async wrapper — safe to call from any context.
static void reloadPrefs(){
    dispatch_async(vedette_serial_queue(), ^{
        schedule_prefs_reload_sync();
    });
}

static void restoreAllMonitors(){
    dispatch_async(vedette_serial_queue(), ^{
        // Nice restore follows the CURRENT saved settings, never a public
        // notification alone. Its durable records do not depend on the CPU temp file.
        NSDictionary *prefs = getPrefs();
        invalidate_nice_retry_sync();
        vdt_nice_reload(prefs);
        vdt_nice_reconcile();
        apply_nice_targets_sync(vdt_nice_resolve_targets(prefs));
        vdt_nice_publish();
        // Force every entry from the uninstall snapshot to disabled, so each
        // resolved target takes the restore path and hands the process back to
        // the system. The previous implementation inferred app-vs-daemon from an
        // index comparison that mis-typed daemon entries whenever both sections
        // were populated.
        NSArray<NSDictionary *> *configs = vdt_configs_from_prefs(getTempPrefs());
        NSMutableArray<NSDictionary *> *restoreConfigs = [NSMutableArray array];
        for (NSDictionary *config in configs){
            NSMutableDictionary *restore = [config mutableCopy];
            restore[VDTConfigEnabledKey] = @NO;
            [restoreConfigs addObject:restore];
        }

        vdt_apply_targets(vdt_resolve_targets(restoreConfigs, vdt_resource_rules_from_prefs(getTempPrefs())));
        [tracked_process_instances() removeAllObjects];
        [managed_process_targets() removeAllObjects];
        // CPU stays restored until the saved settings change again. Package
        // removal (vedette-nicectl cpu-restore-for-removal) requests this and
        // the process is killed afterwards; a launch in between must not pick
        // the limits back up from the old in-memory snapshot. Reset has
        // already reloaded an empty configuration, so nothing is lost there.
        normalized_configs_snapshot = @[];
        invalidate_resource_retry_sync();
        NSDictionary *resourcePrefs = VDTResourceReadPreferences();
        vdt_resource_reload(resourcePrefs);
        BOOL scanComplete = NO; int scanError = 0;
        NSArray *resourceTargets = vdt_resolve_targets_checked(vdt_configs_from_prefs(prefs),
            vdt_resource_rules_from_prefs(resourcePrefs), &scanComplete, &scanError);
        apply_resource_targets_sync(resourceTargets, YES, scanComplete, scanError);

        // Removing the snapshot is also the acknowledgement vedette-nicectl
        // waits for during package removal.
        [[NSFileManager defaultManager] removeItemAtPath:PREFS_PATH_TMP error:nil];
    });
}

static void prefsChangedCallback(CFNotificationCenterRef center,
                                 void *observer,
                                 CFStringRef name,
                                 const void *object,
                                 CFDictionaryRef userInfo){
    (void)center;
    (void)observer;
    (void)name;
    (void)object;
    (void)userInfo;
    reloadPrefs();
}

static void restoreAllMonitorsCallback(CFNotificationCenterRef center,
                                       void *observer,
                                       CFStringRef name,
                                       const void *object,
                                       CFDictionaryRef userInfo){
    (void)center;
    (void)observer;
    (void)name;
    (void)object;
    (void)userInfo;
    restoreAllMonitors();
}

// Explicit nice-only retry. One bounded event debounce; never a polling loop,
// and never calls the CPU policy execution path.
static BOOL nice_refresh_scheduled;
static void niceRefreshCallback(CFNotificationCenterRef center, void *observer,
                                CFStringRef name, const void *object, CFDictionaryRef userInfo){
    (void)center; (void)observer; (void)name; (void)object; (void)userInfo;
    dispatch_async(vedette_serial_queue(), ^{
        if (nice_refresh_scheduled) return;
        nice_refresh_scheduled = YES;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC), vedette_serial_queue(), ^{
            nice_refresh_scheduled = NO;
            // An explicit check first makes the writer catch up with the saved
            // file (full reload, every snapshot together). Otherwise it reuses
            // the SAME nice snapshot the scans use: the old code reloaded the
            // coordinator from a private getPrefs() copy and left
            // normalized_nice_rules_snapshot stale for every later scan.
            if (!reload_prefs_if_changed_sync()) {
                invalidate_nice_retry_sync();
                vdt_nice_reload(VDTGetPrefs() ?: @{});
                vdt_nice_reconcile();
                for (NSDictionary *target in vdt_nice_resolve_targets_from_rules(current_normalized_nice_rules_sync()))
                    vdt_nice_apply(target);
            }
            vdt_nice_publish();
            schedule_nice_retry_sync();
        });
    });
}

// A public notification is not removal authority: the runtime requires the
// root-owned request's current-boot nonce before pausing and restoring.
static void resourceRemovalCallback(CFNotificationCenterRef center, void *observer,
                                    CFStringRef name, const void *object, CFDictionaryRef userInfo){
    (void)center; (void)observer; (void)name; (void)object; (void)userInfo;
    dispatch_async(vedette_serial_queue(), ^{
        invalidate_resource_retry_sync();
        vdt_resource_reload(VDTResourceReadPreferences());
        vdt_resource_restore_all();
        vdt_resource_publish();
        schedule_resource_retry_sync();
    });
}

// Engine notifications are delivered straight onto the engine's serial queue,
// like NOTIFY_PID_NN, instead of through CFNotificationCenter's Darwin center,
// which first hands every callback to runningboardd's main thread. The CF
// observer remains only as a fallback if registration fails.
static int engine_notify_tokens[5];
static void register_engine_notification(const char *name, int *token, CFNotificationCallback callback){
    int status = notify_register_dispatch(name, token, vedette_serial_queue(), ^(int t){
        (void)t;
        callback(NULL, NULL, NULL, NULL, NULL); // every callback here ignores its arguments
    });
    if (status == NOTIFY_STATUS_OK) return;
    CFStringRef cfName = CFStringCreateWithCString(kCFAllocatorDefault, name, kCFStringEncodingUTF8);
    if (!cfName) return;
    CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL, callback, cfName, NULL,
        CFNotificationSuspensionBehaviorDeliverImmediately);
    CFRelease(cfName);
}

static NSString *current_executable_path(pid_t pid){
    char path[PROC_PIDPATHINFO_MAXSIZE];
    if (!VDTCopyProcessInfoString(pid, path, sizeof(path), proc_pidpath)) return nil;
    return [NSString stringWithUTF8String:path];
}

// Defer launch setup instead of starting its worker during loader initializers.
// Reynard Helper's crash records notify_set_state -> libxpc -> free -> abort
// while the main thread is still running libmozglue initializers. Allocator
// interference is a hypothesis, not an established allocation/free history.
// The main-queue path runs after normal loader startup. The timed fallback is
// best effort for processes without a draining main queue; elapsed time alone
// does not prove that all initialization finished. Both paths share one guard.
static void vdt_launch_setup_once(void){
    static int setup_done;
    if (__atomic_exchange_n(&setup_done, 1, __ATOMIC_RELAXED) != 0) return;

    @autoreleasepool {
        pid_t pid = getpid();
        NSString *executablePath = current_executable_path(pid);
        BOOL isRunningBoard = [executablePath isEqualToString:@"/usr/libexec/runningboardd"];

        if (isRunningBoard) {
            // Register BEFORE the first read: a save landing between the initial
            // read and registration was otherwise lost until the next save.
            register_engine_notification(PREFS_CHANGED_NN.UTF8String, &engine_notify_tokens[0], prefsChangedCallback);
            register_engine_notification(RESTORE_ALL_MONITORS_NN.UTF8String, &engine_notify_tokens[1], restoreAllMonitorsCallback);
            register_engine_notification(VDT_RESOURCE_RESTORE_NN, &engine_notify_tokens[2], resourceRemovalCallback);
            register_engine_notification(VDT_NICE_RETRY_NOTIFICATION, &engine_notify_tokens[3], niceRefreshCallback);
            register_engine_notification(VDT_NICE_RESTORE_NOTIFICATION, &engine_notify_tokens[4], niceRefreshCallback);
            reloadPrefs();
            install_runningboard_state_forwarder();
            install_engine_timers();
            notify_register_dispatch(NOTIFY_PID_NN,
                                     &notify_pid_token,
                                     dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0),
                                     ^(int token) {
                uint64_t reportedPid = 0;
                uint32_t stateStatus = notify_get_state(token, &reportedPid);
                dispatch_async(vedette_serial_queue(), ^{
                    // Notify state holds one value, so a burst can overwrite
                    // PIDs. Queue every PID read here (no early return), and
                    // let the trailing scan pick up any that were overwritten.
                    // A public Darwin-name flood is bounded by the set cap.
                    if (stateStatus == NOTIFY_STATUS_OK && reportedPid > 0 && reportedPid <= INT_MAX &&
                        pending_reported_pids().count < 512) {
                        [pending_reported_pids() addObject:@((pid_t)reportedPid)];
                        schedule_reported_pid_drain_sync();
                    } else {
                        schedule_launch_catch_up_sync();
                    }
                });
            });
            return;
        }

        // Every other injected process self-reports. runningboardd owns the
        // trusted prefs snapshot and decides whether this PID is configured.
        if ([[NSBundle mainBundle].bundleIdentifier isEqualToString:@"com.apple.Preferences"]) {
            return;
        }
        HBLogDebug(@"Notify new pid: %d", pid);
        notify_new_pid(NOTIFY_PID_NN, (uint64_t)pid);
    }
}

%ctor{
    dispatch_async(dispatch_get_main_queue(), ^{
        vdt_launch_setup_once();
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2 * NSEC_PER_SEC)),
                   dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0),
                   ^{
        vdt_launch_setup_once();
    });
}
