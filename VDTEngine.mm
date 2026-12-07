// Copyright (c) 2021 udevs; 2026 Vedette contributors.
//
//  This file is subject to the terms and conditions defined in
//  file 'LICENSE', which is part of this source code package.
//
// Policy engine. Until 1.1.15 this code ran inside runningboardd (Vedette.xm);
// since 1.2.0 it runs in the root launch daemon vedetted. The event pipeline
// below is the 1.1.15 one, moved verbatim where possible; what is new is the
// low-frequency drift check, the periodic catch-up scan, the RunningBoard
// state-change re-apply and the 30 s heartbeat (see "Resident engine" at the end).

#import "Common.h"
#import "VDTEngine.h"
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
#include <time.h>
#include <unistd.h>

#pragma mark - Serial queue for prefs/monitoring work
// All prefs reload and process scanning work is serialized here to prevent
// concurrent reloadPrefs calls from racing on PID lookups and syscalls.

static dispatch_queue_t vedette_serial_queue(){
    static dispatch_once_t once;
    static dispatch_queue_t q;
    dispatch_once(&once, ^{
        dispatch_queue_attr_t attributes = dispatch_queue_attr_make_with_autorelease_frequency(
            DISPATCH_QUEUE_SERIAL, DISPATCH_AUTORELEASE_FREQUENCY_WORK_ITEM);
        attributes = dispatch_queue_attr_make_with_qos_class(attributes, QOS_CLASS_UTILITY, 0);
        q = dispatch_queue_create("com.doimty.vedetted.engine", attributes);
    });
    return q;
}

#pragma mark - Engine state (confined to vedette_serial_queue)

static int notify_pid_token;
static BOOL launch_catch_up_scheduled;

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

static void apply_launch_target_if_needed(NSDictionary *target){
    // CPU/resource dedup stays independent of the nice target pipeline.
    NSString *instanceKey = target_instance_key(target);
    if (!instanceKey || [tracked_process_instances() containsObject:instanceKey]) return;

    // A newly launched disabled target starts from system defaults. If this
    // instance was previously managed, however, explicitly retire that policy.
    if (!target_has_enabled_policy(target)) {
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
        // This pass retires CPU only. Memory/jetsam restoration of a deleted
        // rule is owned by the resource journal: vdt_resource_reconcile (run by
        // every full snapshot, reload and catch-up scan) restores each captured
        // original whose saved intent was revoked, and an observed target with
        // a removed section takes the revoke path in vdt_resource_apply.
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
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(MAX(0.05, delay) * NSEC_PER_SEC)),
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
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(MAX(0.05, delay) * NSEC_PER_SEC)),
                   vedette_serial_queue(), ^{
        if (generation != resource_retry_generation) return;
        resource_retry_scheduled = NO;
        vdt_resource_begin_check(resource_retry_targets ?: @[], NO, 0);
        vdt_resource_reconcile(resource_retry_targets ?: @[]);
        for (NSDictionary *target in resource_retry_targets) vdt_apply_resource_target(target);
        vdt_resource_publish();
        schedule_resource_retry_sync();
    });
}
static void apply_resource_targets_sync(NSArray<NSDictionary *> *targets, BOOL fullSnapshot, BOOL enumerationComplete, int scanError){
    if (fullSnapshot || targets.count || scanError) vdt_resource_begin_check(targets, enumerationComplete, scanError);
    if (fullSnapshot) {
        resource_retry_targets = [targets copy];
        vdt_resource_reconcile(targets);
    } else {
        NSMutableDictionary *byInstance = [NSMutableDictionary dictionary];
        for (NSDictionary *target in resource_retry_targets) {
            NSString *key = target_instance_key(target); if (key) byInstance[key] = target;
        }
        for (NSDictionary *target in targets) {
            NSString *key = target_instance_key(target); if (key) byInstance[key] = target;
        }
        resource_retry_targets = byInstance.allValues;
    }
    for (NSDictionary *target in targets) vdt_apply_resource_target(target);
    vdt_resource_publish();
    schedule_resource_retry_sync();
}

static void reconcile_unreported_processes_sync(){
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

// Core prefs reload logic. Must be called on vedette_serial_queue.
static void reloadPrefsSync(){
    NSDictionary *newPrefs = getPrefs();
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

static void restart_timers_sync(void);

// Async wrapper — safe to call from any context (CFNotificationCallback, etc.)
static void reloadPrefs(){
    dispatch_async(vedette_serial_queue(), ^{
        reloadPrefsSync();
        restart_timers_sync();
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
        invalidate_resource_retry_sync();
        NSDictionary *resourcePrefs = VDTResourceReadPreferences();
        vdt_resource_reload(resourcePrefs);
        BOOL scanComplete = NO; int scanError = 0;
        NSArray *resourceTargets = vdt_resolve_targets_checked(vdt_configs_from_prefs(prefs),
            vdt_resource_rules_from_prefs(resourcePrefs), &scanComplete, &scanError);
        apply_resource_targets_sync(resourceTargets, YES, scanComplete, scanError);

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
            NSDictionary *prefs = getPrefs();
            invalidate_nice_retry_sync();
            vdt_nice_reload(prefs);
            vdt_nice_reconcile();
            for (NSDictionary *target in vdt_nice_resolve_targets(prefs))
                vdt_nice_apply(target);
            vdt_nice_publish();
            schedule_nice_retry_sync();
            nice_refresh_scheduled = NO;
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

#pragma mark - Resident engine (vedetted)

// Low-frequency, read-mostly maintenance. Both timers use generous leeway so
// the kernel can coalesce wake-ups; neither one does work when nothing is
// managed. The drift check never enumerates PIDs or queries LaunchServices.
static const int64_t VDTEngineDefaultDriftSeconds = 30;
static const int64_t VDTEngineDefaultScanSeconds = 120;
static dispatch_source_t drift_timer, scan_timer;
static int heartbeat_token = NOTIFY_TOKEN_INVALID;
static int process_state_token = NOTIFY_TOKEN_INVALID;
static int forwarder_ready_token = NOTIFY_TOKEN_INVALID;

// Optional hidden tuning keys; bounded so a bad value cannot spin the engine.
static int64_t engine_interval(NSString *key, int64_t fallback, int64_t minimum, int64_t maximum){
    id raw = VDTGetPrefs()[key];
    if (![raw isKindOfClass:[NSNumber class]] || CFGetTypeID((__bridge CFTypeRef)raw) == CFBooleanGetTypeID()) return fallback;
    long long value = [raw longLongValue];
    return value < minimum ? minimum : value > maximum ? maximum : value;
}

static void publish_heartbeat_sync(void){
    if (heartbeat_token == NOTIFY_TOKEN_INVALID &&
        notify_register_check(VDT_ENGINE_HEARTBEAT_NN, &heartbeat_token) != NOTIFY_STATUS_OK) {
        heartbeat_token = NOTIFY_TOKEN_INVALID;
        return;
    }
    // State only: readers poll it when they draw; no wake-up per tick.
    notify_set_state(heartbeat_token, (uint64_t)time(NULL));
}

// Startup diagnostic (identity / memory-limit route) set once by main.mm and
// republished with every heartbeat so the settings page can tell "running"
// from "running, memory limit still low" or "child-supervisor mode".
static volatile int32_t diagnostic_state = VDTEngineDiagnosticNone;
static volatile int32_t diagnostic_limit_mb = 0;
static int diagnostic_token = NOTIFY_TOKEN_INVALID;

void VDTEnginePublishDiagnostic(VDTEngineDiagnosticState state, int32_t limitMB){
    if (state == VDTEngineDiagnosticNone) return;
    static dispatch_once_t once;
    static dispatch_queue_t queue;
    dispatch_once(&once, ^{ queue = dispatch_queue_create("com.doimty.vedette.diagnostic", DISPATCH_QUEUE_SERIAL); });
    dispatch_sync(queue, ^{
        if (diagnostic_token == NOTIFY_TOKEN_INVALID &&
            notify_register_check(VDT_ENGINE_DIAGNOSTIC_NN, &diagnostic_token) != NOTIFY_STATUS_OK) {
            diagnostic_token = NOTIFY_TOKEN_INVALID;
            return;
        }
        notify_set_state(diagnostic_token, VDTEngineDiagnosticEncode((uint32_t)time(NULL), (uint32_t)geteuid(),
                                                                     (uint32_t)state, limitMB));
    });
}

void VDTEngineSetDiagnostic(VDTEngineDiagnosticState state, int32_t limitMB){
    diagnostic_limit_mb = limitMB;
    diagnostic_state = state;
    VDTEnginePublishDiagnostic(state, limitMB);
}

// Independent fixed 30 s tick: liveness must not follow engineDriftInterval
// (up to 600 s) while the settings page judges staleness at 90 s.
static dispatch_source_t heartbeat_timer;
static void heartbeat_tick_sync(void){
    publish_heartbeat_sync();
    VDTEnginePublishDiagnostic((VDTEngineDiagnosticState)diagnostic_state, diagnostic_limit_mb);
}

// Instances whose RunningBoard state changes were already resolved once, so a
// state-change burst costs one proc_pidinfo per event, never a LaunchServices
// lookup per event. Bounded; a reset only costs one extra resolution each.
static NSMutableSet<NSString *> *state_seen_instances(){
    static dispatch_once_t once;
    static NSMutableSet<NSString *> *instances;
    dispatch_once(&once, ^{ instances = [NSMutableSet set]; });
    return instances;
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

// RunningBoard just applied a new state to this PID (role, jetsam band,
// memory limit). Re-assert resource and nice rules for it; identity guards in
// every backend still prove pid + start time + executable before each write.
static void handle_process_state_pid_sync(pid_t pid){
    if (pid <= 1 || pid == getpid()) return;
    NSString *instance = live_instance_token(pid);
    if (!instance) return;
    BOOL firstSighting = ![state_seen_instances() containsObject:instance];
    if (firstSighting) {
        if (state_seen_instances().count > 4096) [state_seen_instances() removeAllObjects];
        [state_seen_instances() addObject:instance];
    } else if (!engine_manages_pid(pid)) {
        return; // the common case: an unmanaged process changing state
    }
    // First sighting doubles as a launch signal for processes that never
    // self-report (no Security.framework, roothide-blacklisted apps).
    NSArray<NSDictionary *> *configs = current_normalized_configs_sync();
    NSArray<NSDictionary *> *targets = vdt_targets_for_pid(pid, configs, current_normalized_resource_rules_sync());
    NSArray<NSDictionary *> *niceTargets = vdt_nice_targets_for_pid_from_rules(pid, current_normalized_nice_rules_sync());
    if (!targets.count && !niceTargets.count) return;
    apply_nice_targets_sync(niceTargets);
    if (targets.count) apply_launch_target_if_needed(targets.firstObject);
    apply_resource_targets_sync(targets, NO, NO, 0);
    vdt_nice_publish();
}

static void drift_check_sync(void){
    // Nice: re-read only journal-backed instances with an enabled rule.
    vdt_nice_verify_managed();
    vdt_nice_publish();          // writes only when an outcome changed
    schedule_nice_retry_sync();
    // Memory/jetsam: re-read only instances with a durable resource record.
    NSArray<NSDictionary *> *targets = resource_retry_targets ?: @[];
    NSUInteger executions = vdt_resource_verify_managed(targets, ^BOOL(NSDictionary *target) {
        return vdt_apply_resource_target(target);
    });
    if (executions) vdt_resource_publish();
    schedule_resource_retry_sync();
}

static dispatch_source_t start_timer(int64_t seconds, int64_t leewaySeconds, int64_t firstDelaySeconds, dispatch_block_t work){
    dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, vedette_serial_queue());
    if (!timer) return nil;
    dispatch_source_set_timer(timer,
                              dispatch_time(DISPATCH_TIME_NOW, firstDelaySeconds * (int64_t)NSEC_PER_SEC),
                              (uint64_t)seconds * NSEC_PER_SEC,
                              (uint64_t)leewaySeconds * NSEC_PER_SEC);
    dispatch_source_set_event_handler(timer, work);
    dispatch_resume(timer);
    return timer;
}

static int64_t active_drift_seconds, active_scan_seconds;
static void restart_timers_sync(void){
    int64_t drift = engine_interval(@"engineDriftInterval", VDTEngineDefaultDriftSeconds, 10, 600);
    int64_t scan = engine_interval(@"engineScanInterval", VDTEngineDefaultScanSeconds, 60, 3600);
    if (drift_timer && scan_timer && drift == active_drift_seconds && scan == active_scan_seconds) return;
    active_drift_seconds = drift; active_scan_seconds = scan;
    if (drift_timer) dispatch_source_cancel(drift_timer);
    if (scan_timer) dispatch_source_cancel(scan_timer);
    drift_timer = start_timer(drift, MAX((int64_t)2, drift / 5), MIN(drift, (int64_t)5), ^{
        drift_check_sync();
    });
    // The full catch-up scan (proc_listpids + metadata) is the slower net for
    // processes that never reported and whose state change was missed.
    scan_timer = start_timer(scan, MAX((int64_t)10, scan / 6), scan, ^{
        reconcile_unreported_processes_sync();
    });
}

void VDTEngineStart(void){
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        CFNotificationCenterRef darwin = CFNotificationCenterGetDarwinNotifyCenter();
        CFNotificationCenterAddObserver(darwin, NULL, resourceRemovalCallback, CFSTR(VDT_RESOURCE_RESTORE_NN), NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
        CFNotificationCenterAddObserver(darwin, NULL, niceRefreshCallback, CFSTR(VDT_NICE_RETRY_NOTIFICATION), NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
        CFNotificationCenterAddObserver(darwin, NULL, niceRefreshCallback, CFSTR(VDT_NICE_RESTORE_NOTIFICATION), NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
        // Self-reports from every injected process (unchanged name/format).
        notify_register_dispatch(NOTIFY_PID_NN,
                                 &notify_pid_token,
                                 dispatch_get_global_queue(QOS_CLASS_UTILITY, 0),
                                 ^(int token) {
            uint64_t reportedPid = 0;
            uint32_t stateStatus = notify_get_state(token, &reportedPid);
            dispatch_async(vedette_serial_queue(), ^{
                // One fast path plus the trailing scan is enough for a
                // notification burst. Bound public Darwin-name floods
                // to one reconciliation cycle per debounce window.
                if (launch_catch_up_scheduled) return;
                if (stateStatus == NOTIFY_STATUS_OK && reportedPid > 0 && reportedPid <= INT_MAX) {
                    handle_reported_pid_sync((pid_t)reportedPid);
                } else {
                    schedule_launch_catch_up_sync();
                }
            });
        });
        // RunningBoard state applications forwarded by the runningboardd hook.
        notify_register_dispatch(VDT_PROCESS_STATE_NN,
                                 &process_state_token,
                                 dispatch_get_global_queue(QOS_CLASS_UTILITY, 0),
                                 ^(int token) {
            uint64_t statePid = 0;
            if (notify_get_state(token, &statePid) != NOTIFY_STATUS_OK || statePid <= 1 || statePid > INT_MAX) return;
            dispatch_async(vedette_serial_queue(), ^{
                handle_process_state_pid_sync((pid_t)statePid);
            });
        });
        // A restarted runningboardd usually means relaunched processes.
        notify_register_dispatch(VDT_FORWARDER_READY_NN,
                                 &forwarder_ready_token,
                                 dispatch_get_global_queue(QOS_CLASS_UTILITY, 0),
                                 ^(int token) {
            (void)token;
            dispatch_async(vedette_serial_queue(), ^{
                [state_seen_instances() removeAllObjects];
                schedule_launch_catch_up_sync();
            });
        });
        CFNotificationCenterAddObserver(darwin, NULL, prefsChangedCallback, (CFStringRef)PREFS_CHANGED_NN, NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
        CFNotificationCenterAddObserver(darwin, NULL, restoreAllMonitorsCallback, (CFStringRef)RESTORE_ALL_MONITORS_NN, NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
        dispatch_async(vedette_serial_queue(), ^{
            reloadPrefsSync();
            heartbeat_tick_sync();
            restart_timers_sync();
            heartbeat_timer = start_timer(VDT_ENGINE_HEARTBEAT_SECONDS, 5, VDT_ENGINE_HEARTBEAT_SECONDS, ^{
                heartbeat_tick_sync();
            });
        });
    });
}
