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

#pragma mark runningboardd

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

// Async wrapper — safe to call from any context (CFNotificationCallback, etc.)
static void reloadPrefs(){
    dispatch_async(vedette_serial_queue(), ^{
        reloadPrefsSync();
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
            reloadPrefs();
            CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL, resourceRemovalCallback, CFSTR(VDT_RESOURCE_RESTORE_NN), NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
            CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL, niceRefreshCallback, CFSTR(VDT_NICE_RETRY_NOTIFICATION), NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
            CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL, niceRefreshCallback, CFSTR(VDT_NICE_RESTORE_NOTIFICATION), NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
            notify_register_dispatch(NOTIFY_PID_NN,
                                     &notify_pid_token,
                                     dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0),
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
            CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL, prefsChangedCallback, (CFStringRef)PREFS_CHANGED_NN, NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
            CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL, restoreAllMonitorsCallback, (CFStringRef)RESTORE_ALL_MONITORS_NN, NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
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
