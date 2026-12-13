// Copyright (c) 2026 Vedette contributors. SPDX-License-Identifier: GPL-3.0-only
#import "VDTResourceRuntime.h"
#import "VDTResourceShared.h"
#import "VDTResourceSystemBackend.h"
#import "VDTNiceShared.h"
#import "VDTStateStore.h"
#import "VDTBundleIdentity.h"
#include "VDTResourceSummary.h"
#include "VDTSpringBoardIdentity.h"
#include <errno.h>
#include <limits.h>
#include <math.h>
#include <notify.h>
#include <sys/sysctl.h>
#include <stdlib.h>
#include <string.h>

static NSMutableDictionary *resourceRowsByInstance;
static NSMutableDictionary *resourceRecords, *resourceRows, *resourceAttempts, *resourceDue;
static NSDictionary *resourceConfiguration;
static NSString *resourceBoot, *resourceRestoreNonce;
static BOOL resourceLoaded, resourceWrites, resourcePaused;
static NSDictionary *resourceCurrentPrefs;
// Display batches. begin_check opens a FULL batch; any row written outside an
// open batch (retry, RunningBoard state change, drift check) opens a PARTIAL
// one. Rows are never cleared per batch: a pass replaces only the rows it
// touches, and only a full batch over a complete process list may mark the
// untouched rows historicalOnly (at publish).
static BOOL resourceBatchOpen, resourceBatchFull;
static NSMutableSet<NSString *> *resourceBatchTouched;
static uint32_t resourceLatestFullBatch;
// Due keys already expired when the latest retry pass started.
static NSSet<NSString *> *resourceRetrySweep;
static double resourceRetrySweepAt;
static NSDictionary *resourceLastPublishedStable;
static NSData *resourceLastPublishedData;
static BOOL resourceGlobalConfigurationValid, resourceEnumerationComplete;
static uint32_t resourceCheckBatch;
static int resourceScanError;
static NSNumber *resourceLastCheckAttempt;
static int resourceStoreError, resourceControlError;
static int32_t resourceDarwin;
// Counters let periodic verification publish only when an operation ran.
static NSUInteger resourceExecutions, resourceDriftCorrections;
static NSData *resourceLastPersisted;
static int32_t resourceDarwinMajor(void);
static double resourceNow(void) { return NSProcessInfo.processInfo.systemUptime; }
static BOOL resourceInteger(id value, long long low, long long high) {
    if (![value isKindOfClass:NSNumber.class] || CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID()) return NO;
    double d = [value doubleValue];
    return isfinite(d) && floor(d) == d && d >= (double)low && d <= (double)high &&
        [value longLongValue] >= low && [value longLongValue] <= high;
}
static BOOL resourceText(id value, NSUInteger limit) {
    return [value isKindOfClass:NSString.class] && [value length] > 0 && [value length] <= limit &&
        [value rangeOfString:[NSString stringWithFormat:@"%C", (unichar)0]].location == NSNotFound;
}
static NSDictionary *resourceBound(id raw) {
    if (![raw isKindOfClass:NSDictionary.class]) return nil;
    NSDictionary *target = raw;
    if (!resourceInteger(target[VDTTargetPidKey], 2, INT_MAX) ||
        !resourceInteger(target[VDTConfigTypeKey], VDTConfigTypeApp, VDTConfigTypeExtension) ||
        !resourceInteger(target[VDTTargetStartSecondsKey], 1, LLONG_MAX) ||
        !resourceInteger(target[VDTTargetStartMicrosecondsKey], 0, 999999) ||
        !resourceText(target[VDTTargetNameKey], 1024)) return nil;
    id path = target[VDTTargetExecutablePathKey], comm = target[VDTTargetProcCommKey];
    if (path ? (!resourceText(path, 4096) || ![path hasPrefix:@"/"]) : !resourceText(comm, 255)) return nil;
    if ([target[VDTConfigTypeKey] unsignedIntegerValue] == VDTConfigTypeExtension &&
        (!path || !VDTNearestBundlePath(path, @"appex"))) return nil;
    NSMutableDictionary *bound = [NSMutableDictionary dictionary];
    for (NSString *key in @[VDTTargetPidKey, VDTConfigTypeKey, VDTTargetNameKey, VDTTargetStartSecondsKey,
        VDTTargetStartMicrosecondsKey, VDTTargetExecutablePathKey, VDTTargetProcCommKey])
        if (target[key]) bound[key] = target[key];
    id resourceType = target[VDTTargetResourceTypeKey], resourceName = target[VDTTargetResourceNameKey];
    if (resourceType || resourceName) {
        if (!resourceInteger(resourceType, VDTConfigTypeApp, VDTConfigTypeExtension) ||
            !resourceText(resourceName, 1024) || !VDTNiceRuleKey((VDTConfigType)[resourceType unsignedIntegerValue], resourceName)) return nil;
        if ([resourceType unsignedIntegerValue] == VDTConfigTypeExtension &&
            (!path || !VDTNearestBundlePath(path, @"appex"))) return nil;
        bound[VDTConfigTypeKey] = resourceType; bound[VDTTargetNameKey] = resourceName;
    }
    return bound;
}
static NSString *resourceInstance(NSDictionary *target) {
    return [NSString stringWithFormat:@"%d:%llu:%llu:%@", [target[VDTTargetPidKey] intValue],
        [target[VDTTargetStartSecondsKey] unsignedLongLongValue], [target[VDTTargetStartMicrosecondsKey] unsignedLongLongValue],
        target[VDTTargetExecutablePathKey] ?: target[VDTTargetProcCommKey]];
}
static id resourcePair(VDTMemlimitPair pair) { return @[@(pair.active), @(pair.activeAttrs), @(pair.inactive), @(pair.inactiveAttrs)]; }
static BOOL resourcePriorityValid(id value, int32_t minimum) {
    int32_t maximum = 0;
    return VDTJetsamMaxBand(resourceDarwin, &maximum) && resourceInteger(value, minimum, maximum);
}
static BOOL resourceValueValid(id value, BOOL memory) {
    if (!memory) return resourcePriorityValid(value, 0);
    if (![value isKindOfClass:NSArray.class] || [value count] != 4) return NO;
    return resourceInteger(value[0], 1, INT32_MAX) && resourceInteger(value[2], 1, INT32_MAX) &&
        resourceInteger(value[1], 0, 1) && resourceInteger(value[3], 0, 1);
}
static VDTMemlimitPair resourcePairCore(NSArray *value) {
    return (VDTMemlimitPair){[value[0] intValue], [value[1] intValue], [value[2] intValue], [value[3] intValue]};
}
static BOOL resourceSideValid(id raw, BOOL memory) {
    if (![raw isKindOfClass:NSDictionary.class]) return NO;
    NSDictionary *side = raw;
    if (!resourceValueValid(side[@"original"], memory) || !resourceValueValid(side[@"last"], memory) ||
        ![@[@"pending", @"verified", @"unverified", @"restore-pending", @"conflict"] containsObject:side[@"phase"]]) return NO;
    id wanted = side[@"wanted"];
    NSString *phase = side[@"phase"];
    if (!wanted && ![phase isEqual:@"verified"] && ![phase isEqual:@"conflict"]) return NO;
    if ([phase isEqual:@"restore-pending"] && ![wanted isEqual:side[@"original"]]) return NO;
    // SET(-1) is a request, not a GET value. Never store it as an original/last.
    return !wanted || (memory ? resourceValueValid(wanted, YES) : resourcePriorityValid(wanted, -1));
}
static BOOL resourceRecordsValid(NSDictionary *journal) {
    id major = journal[@"darwinMajor"], records = journal[@"records"];
    if (!resourceInteger(major, 21, INT32_MAX) || [major intValue] != resourceDarwin ||
        ![records isKindOfClass:NSDictionary.class] || [records count] > 2048) return NO;
    for (id key in records) {
        id raw = records[key]; NSDictionary *target = [raw isKindOfClass:NSDictionary.class] ? resourceBound(raw[@"target"]) : nil;
        if (!target || ![key isEqual:resourceInstance(target)] || (!raw[@"memory"] && !raw[@"priority"]) ||
            (raw[@"memory"] && !resourceSideValid(raw[@"memory"], YES)) ||
            (raw[@"priority"] && !resourceSideValid(raw[@"priority"], NO))) return NO;
    }
    return YES;
}
static BOOL resourcePersist(void) {
    if (!resourceBoot || !VDTPolicyDarwinMajorIsKnown(resourceDarwin)) { resourceStoreError = ENOTSUP; return NO; }
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:@{@"version": @1, @"boot": resourceBoot,
        @"darwinMajor": @(resourceDarwin), @"records": resourceRecords ?: @{}} format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil];
    if (!data || data.length > VDT_NICE_STORE_LIMIT) { resourceStoreError = EFBIG; return NO; }
    // A periodic verification that matched every value must not rewrite an
    // identical journal each tick.
    if (!resourceStoreError && resourceLastPersisted && [data isEqual:resourceLastPersisted]) return YES;
    VDTNiceStore store;
    int error = VDTOpenStateStore(VDTResourceStateDirectory(), YES, &store);
    if (!error) { error = VDTNiceStoreWrite(&store, VDT_NICE_JOURNAL, data.bytes, data.length); VDTNiceStoreClose(&store); }
    resourceLastPersisted = error ? nil : data;
    resourceStoreError = error; return !error;
}
static void resourceLoad(BOOL restoreLegacy = NO) {
    if (resourceLoaded) { if (resourceStoreError) resourcePersist(); return; }
    resourceBoot = VDTNiceBootToken(); resourceDarwin = resourceDarwinMajor();
    resourceLastPersisted = nil;
    resourceRecords = [NSMutableDictionary dictionary];
    if (!resourceBoot || !VDTPolicyDarwinMajorIsKnown(resourceDarwin)) { resourceStoreError = ENOTSUP; return; }
    static BOOL migrationChecked;
    VDTNiceStore store;
    int error = VDTOpenStateStore(VDTResourceStateDirectory(), YES, &store);
    if (error) { resourceStoreError = error; return; }
    if (!migrationChecked || restoreLegacy) {
        error = VDTMigrateState(&store, resourceBoot, YES, restoreLegacy, resourceRecordsValid);
        if (error) { VDTNiceStoreClose(&store); resourceStoreError = error; return; }
        migrationChecked = YES;
    }
    NSDictionary *journal = VDTReadState(&store, VDT_NICE_JOURNAL, &error);
    VDTNiceStoreClose(&store);
    if (error == ENOENT) { resourceLoaded = resourcePersist(); return; }
    if (error || ![journal[@"version"] isEqual:@1] || !resourceText(journal[@"boot"], 80)) {
        resourceStoreError = error ?: EINVAL; return;
    }
    // Lifetime tokens from another boot cannot authorize restoration.
    if (![journal[@"boot"] isEqual:resourceBoot]) { resourceLoaded = resourcePersist(); return; }
    if (!resourceRecordsValid(journal)) { resourceStoreError = EINVAL; return; }
    id records = journal[@"records"];
    NSMutableDictionary *checked = [NSMutableDictionary dictionary];
    for (id key in records) checked[key] = [records[key] mutableCopy];
    resourceRecords = checked; resourceLoaded = YES; resourceStoreError = 0;
}
// Only an observed different start token or ESRCH proves an old lifetime gone.
// An unavailable path/permission read must retain pending restoration evidence.
static BOOL resourceGone(NSDictionary *target) {
    struct vdt_proc_bsdinfo info = {}; errno = 0;
    pid_t pid = [target[VDTTargetPidKey] intValue];
    int size = proc_pidinfo(pid, VDT_PROC_PIDTBSDINFO, 0, &info, sizeof(info));
    VDTProcessInstanceToken observed = {info.pbi_start_tvsec, info.pbi_start_tvusec};
    if (size == sizeof(info)) return info.pbi_pid == (uint32_t)pid && VDTProcessInstanceTokenIsValid(observed) &&
        (observed.seconds != [target[VDTTargetStartSecondsKey] unsignedLongLongValue] ||
         observed.microseconds != [target[VDTTargetStartMicrosecondsKey] unsignedLongLongValue]);
    return size <= 0 && errno == ESRCH;
}
// Receipt-only helpers. They never change recovery records or retry state.
static NSNumber *resourceReceiptTime(void) {
    int saved = errno;
    NSNumber *value = @(NSDate.date.timeIntervalSince1970);
    errno = saved; return value;
}
static void resourceReceiptRead(NSMutableDictionary *detail, NSString *name, id value,
    NSNumber *startedAt, NSNumber *recordedAt, NSString *evidence) {
    int saved = errno;
    detail[[name stringByAppendingString:@"Observed"]] = value;
    detail[[name stringByAppendingString:@"ObservedAt"]] = recordedAt;
    detail[[name stringByAppendingString:@"ReadStartedAt"]] = startedAt;
    detail[[name stringByAppendingString:@"Evidence"]] = evidence;
    errno = saved;
}
static NSUInteger resourceReceiptRank(NSDictionary *row, NSString *side) {
    if ([row[@"state"] isEqual:@"store-error"]) return 0;
    NSString *state = row[side];
    NSArray *failures = @[@"store-error", @"conflict", @"read-failed", @"unverified", @"restore-pending", @"pending"];
    NSUInteger rank = [failures indexOfObject:state ?: @""];
    if (rank != NSNotFound) return rank;
    if ([state isEqual:@"applied"] || [state isEqual:@"restored"]) return 20;
    NSInteger skip = [row[[side stringByAppendingString:@"Skip"]] integerValue];
    if (skip == VDTApplySkipConflict) return 1;
    if (skip == VDTApplySkipReadbackFailed || skip == VDTApplySkipIdentity) return 2;
    if (skip != VDTApplySkipNone && skip != VDTApplySkipNoWrite) return 6;
    if ([row[@"state"] isEqual:@"pending"] || [row[@"state"] isEqual:@"partial"] ||
        [row[@"state"] isEqual:@"unsupported"]) return 7;
    return 10; // missing evidence must not be hidden behind another instance's success
}
static NSDictionary *resourceSideReceipt(NSDictionary *row, NSString *side) {
    NSMutableDictionary *value = [NSMutableDictionary dictionary];
    for (NSString *key in @[@"state", @"pid", @"checkedAt", @"startSeconds", @"startMicroseconds"])
        if (row[key]) value[key] = row[key];
    if (row[side]) value[side] = row[side];
    for (NSString *suffix in @[@"Skip", @"PlanSkip", @"ExecutionSkip", @"ExecutionOutcome", @"ExecutorRan",
        @"Target", @"Action", @"CheckedAt", @"Observed", @"ObservedAt", @"ReadStartedAt", @"Evidence", @"Error"] ) {
        NSString *key = [side stringByAppendingString:suffix];
        if (row[key]) value[key] = row[key];
    }
    return value;
}
// Comparison form of a row/receipt: drops batch numbers and timestamps,
// which change on every pass even when the result itself did not.
static id resourceStable(id value) {
    if ([value isKindOfClass:NSDictionary.class]) {
        NSMutableDictionary *result = [NSMutableDictionary dictionary];
        for (id key in value) {
            if ([key isKindOfClass:NSString.class] && ([key isEqual:@"checkBatch"] || [key isEqual:@"batch"] ||
                [key isEqual:@"attemptedAt"] || [key hasSuffix:@"checkedAt"] || [key hasSuffix:@"CheckedAt"] ||
                [key hasSuffix:@"ObservedAt"] || [key hasSuffix:@"ReadStartedAt"])) continue;
            result[key] = resourceStable(value[key]);
        }
        return result;
    }
    if ([value isKindOfClass:NSArray.class]) {
        NSMutableArray *result = [NSMutableArray arrayWithCapacity:[value count]];
        for (id item in value) [result addObject:resourceStable(item)];
        return result;
    }
    return value;
}
static void resourceAdvanceBatch(void) { resourceCheckBatch = resourceCheckBatch == UINT32_MAX ? 1 : resourceCheckBatch + 1; }
static void resourceOpenPartialBatch(void) {
    resourceAdvanceBatch(); resourceBatchOpen = YES; resourceBatchFull = NO; resourceBatchTouched = nil;
    if (!resourceRows) resourceRows = [NSMutableDictionary dictionary];
    if (!resourceRowsByInstance) resourceRowsByInstance = [NSMutableDictionary dictionary];
}
static NSDictionary *resourceSummary(NSDictionary *instances, NSString *side) {
    VDTResourceSummaryCounts counts = {};
    BOOL memory = [side isEqual:@"memory"];
    for (NSDictionary *row in instances.allValues) {
        // Every live instance of the rule, each with its own latest result.
        // A partial pass updates one instance without dropping its siblings.
        ++counts.total;
        NSString *state = row[side];
        if ([row[@"state"] isEqual:@"store-error"] || [row[@"state"] isEqual:@"configuration-invalid"]) {
            ++counts.failed; continue;
        }
        if ([state isEqual:@"applied"] || [state isEqual:@"restored"]) {
            NSString *evidence = row[[side stringByAppendingString:@"Evidence"]];
            BOOL valid = resourceValueValid(row[[side stringByAppendingString:@"Observed"]], memory) &&
                ([evidence isEqual:@"written-verified"] || [evidence isEqual:@"matched-without-set"] ||
                 ([state isEqual:@"restored"] && [evidence isEqual:@"read-before-execution"]));
            if (!valid) ++counts.unknown;
            else if ([state isEqual:@"restored"]) ++counts.restored;
            else ++counts.applied;
            continue;
        }
        if ([@[@"conflict", @"read-failed", @"unverified", @"store-error"] containsObject:state ?: @""]) {
            ++counts.failed; continue;
        }
        if ([@[@"pending", @"restore-pending"] containsObject:state ?: @""]) { ++counts.pending; continue; }
        NSNumber *rawSkip = row[[side stringByAppendingString:@"ExecutionSkip"]] ?:
            row[[side stringByAppendingString:@"PlanSkip"]] ?: row[[side stringByAppendingString:@"Skip"]];
        NSInteger skip = rawSkip ? rawSkip.integerValue : VDTApplySkipNone;
        if (skip == VDTApplySkipNoWrite) ++counts.disabled;
        else if (skip == VDTApplySkipRestorePending) ++counts.pending;
        else if (skip != VDTApplySkipNone || [row[@"state"] isEqual:@"unsupported"]) ++counts.failed;
        else ++counts.unknown;
    }
    return @{@"version": @1, @"batch": @(resourceCheckBatch), @"scope": @"identified-targets",
        @"enumerationComplete": @(resourceEnumerationComplete), @"total": @(counts.total),
        @"applied": @(counts.applied), @"restored": @(counts.restored), @"failed": @(counts.failed),
        @"pending": @(counts.pending), @"unknown": @(counts.unknown), @"disabled": @(counts.disabled)};
}
static void resourceRow(NSDictionary *target, NSString *state, NSDictionary *detail) {
    NSString *key = VDTNiceRuleKey((VDTConfigType)[target[VDTConfigTypeKey] unsignedIntegerValue], target[VDTTargetNameKey]);
    if (!key) return;
    if (!resourceBatchOpen) resourceOpenPartialBatch();
    NSMutableDictionary *row = [@{@"state": state, @"pid": target[VDTTargetPidKey],
        @"checkedAt": resourceReceiptTime(), @"boot": resourceBoot ?: @"",
        @"type": target[VDTConfigTypeKey], @"identifier": target[VDTTargetNameKey],
        @"startSeconds": target[VDTTargetStartSecondsKey], @"startMicroseconds": target[VDTTargetStartMicrosecondsKey]} mutableCopy];
    if (detail) [row addEntriesFromDictionary:detail];
    if (resourceCheckBatch) row[@"checkBatch"] = @(resourceCheckBatch);
    // Same-instance recovery replaces its own error. Successful sibling
    // instances cannot conceal an unresolved error from another lifetime.
    if (!resourceRowsByInstance) resourceRowsByInstance = [NSMutableDictionary dictionary];
    NSMutableDictionary *instances = resourceRowsByInstance[key];
    if (!instances) { instances = [NSMutableDictionary dictionary]; resourceRowsByInstance[key] = instances; }
    NSString *instance = resourceInstance(target);
    if ([state isEqual:@"gone"]) [instances removeObjectForKey:instance];
    else instances[instance] = row;
    NSDictionary *selected = instances[instance] ?: instances.allValues.firstObject ?: row;
    NSArray *severity = @[@"store-error", @"conflict", @"partial", @"unverified", @"pending", @"unsupported"];
    NSUInteger rank = [severity indexOfObject:selected[@"state"]];
    for (NSDictionary *candidate in instances.allValues) {
        NSUInteger candidateRank = [severity indexOfObject:candidate[@"state"]];
        if (candidateRank < rank) { selected = candidate; rank = candidateRank; }
    }
    NSMutableDictionary *aggregate = [selected mutableCopy];
    if (instances.count > 1) aggregate[@"multipleInstances"] = @YES;
    aggregate[@"instanceCount"] = @(instances.count);
    // Keep the legacy overall representative, but select each side separately.
    // An instance with a priority conflict cannot conceal a sibling's memory failure.
    NSMutableDictionary *sides = [NSMutableDictionary dictionary];
    NSArray *ordered = [instances.allKeys sortedArrayUsingSelector:@selector(compare:)];
    for (NSString *side in @[@"memory", @"priority"]) {
        NSDictionary *worst = nil;
        NSUInteger worstRank = NSNotFound;
        for (NSString *key in ordered) {
            NSDictionary *candidate = instances[key];
            NSUInteger candidateRank = resourceReceiptRank(candidate, side);
            if (!worst || candidateRank < worstRank) { worst = candidate; worstRank = candidateRank; }
        }
        sides[side] = resourceSideReceipt(worst ?: row, side);
    }
    if (instances.count > 1) aggregate[@"sideReceipts"] = sides;
    // Readback schema v2: every live instance with its own readback, and per
    // side how many of them read back exactly what was asked for.
    NSMutableArray *liveInstances = [NSMutableArray arrayWithCapacity:ordered.count];
    NSMutableDictionary *readback = [NSMutableDictionary dictionary];
    for (NSString *side in @[@"memory", @"priority"]) {
        NSString *observedKey = [side stringByAppendingString:@"Observed"];
        NSUInteger observedCount = 0, mismatchCount = 0;
        for (NSString *key in ordered) {
            NSDictionary *candidate = instances[key];
            id observed = candidate[observedKey];
            if (!observed) continue;
            ++observedCount;
            // Match the way apply itself judged the readback (its evidence),
            // not a raw compare: memory pairs and jetsam bands are normalized there.
            NSString *evidence = candidate[[side stringByAppendingString:@"Evidence"]];
            BOOL matched = [evidence isEqual:@"written-verified"] || [evidence isEqual:@"matched-without-set"] ||
                ([candidate[side] isEqual:@"restored"] && [evidence isEqual:@"read-before-execution"]);
            if (!matched) ++mismatchCount;
        }
        readback[side] = @{@"live": @(ordered.count), @"readback": @(observedCount),
            @"mismatchCount": @(mismatchCount),
            @"allEqual": @(ordered.count > 0 && observedCount == ordered.count && mismatchCount == 0)};
    }
    for (NSString *key in ordered) {
        NSDictionary *candidate = instances[key];
        NSMutableDictionary *entry = [NSMutableDictionary dictionary];
        for (NSString *field in @[@"pid", @"startSeconds", @"startMicroseconds", @"state", @"checkedAt",
                                  @"memory", @"memoryObserved", @"memoryObservedAt", @"memoryTarget",
                                  @"priority", @"priorityObserved", @"priorityObservedAt", @"priorityTarget"])
            if (candidate[field]) entry[field] = candidate[field];
        [liveInstances addObject:entry];
    }
    aggregate[@"schema"] = @2;
    aggregate[@"ruleKey"] = key;
    aggregate[@"instances"] = liveInstances;
    aggregate[@"readback"] = readback;
    aggregate[@"checkBatch"] = @(resourceCheckBatch);
    aggregate[@"summaries"] = @{@"memory": resourceSummary(instances, @"memory"),
        @"priority": resourceSummary(instances, @"priority")};
    [resourceBatchTouched addObject:key];
    // An unchanged result keeps the row already published: its own batch, times
    // and summaries stay mutually consistent, and status.plist is not rewritten.
    NSDictionary *existing = resourceRows[key];
    if (existing && !existing[@"historicalOnly"] &&
        [resourceStable(existing) isEqual:resourceStable(aggregate)]) return;
    resourceRows[key] = aggregate;
}
static void resourceForgetRetries(NSString *instance) {
    NSString *prefix = [instance stringByAppendingString:@":"];
    for (NSString *key in resourceAttempts.allKeys)
        if ([key hasPrefix:prefix]) [resourceAttempts removeObjectForKey:key];
    for (NSString *key in resourceDue.allKeys)
        if ([key hasPrefix:prefix]) [resourceDue removeObjectForKey:key];
}
static NSString *resourceAttemptKey(NSString *instance, NSString *side, VDTOpKind kind) {
    return [NSString stringWithFormat:@"%@:%@:%d", instance, side, (int)kind];
}
// Inverse of resourceAttemptKey: side and kind never contain ':', the
// instance (pid:seconds:micros:path) may.
static NSString *resourceDueInstance(NSString *key) {
    NSRange kind = [key rangeOfString:@":" options:NSBackwardsSearch];
    if (kind.location == NSNotFound) return nil;
    NSRange side = [key rangeOfString:@":" options:NSBackwardsSearch range:NSMakeRange(0, kind.location)];
    return side.location == NSNotFound ? nil : [key substringToIndex:side.location];
}
static void resourceSuspendUnobservedDue(NSString *instance, VDTResourceRestoreSelection selection) {
    // Keep durable recovery and attempt budgets. Do not leave an obsolete APPLY
    // deadline spinning when no currently resolved target can execute it.
    NSString *prefix = [instance stringByAppendingString:@":"];
    NSString *memoryRestore = resourceAttemptKey(instance, @"memory", VDTOpKindRestoreMemory);
    NSString *priorityRestore = resourceAttemptKey(instance, @"priority", VDTOpKindRestorePriority);
    for (NSString *key in resourceDue.allKeys) {
        if (![key hasPrefix:prefix]) continue;
        if (selection.memory && [key isEqual:memoryRestore]) continue;
        if (selection.priority && [key isEqual:priorityRestore]) continue;
        [resourceDue removeObjectForKey:key];
    }
}
// Exponential backoff (0.5s doubling, capped at 60s) with no permanent give-up:
// a side keeps retrying until its instance exits or the configuration reloads.
static double resourceBackoffDelay(NSUInteger count) {
    double delay = 0.5;
    for (NSUInteger step = 1; step < count && delay < 60.0; ++step) delay *= 2;
    return MIN(delay, 60.0);
}
static void resourceRetry(NSString *key, int error) {
    (void)error;
    NSUInteger count = MAX((NSUInteger)1, [resourceAttempts[key] unsignedIntegerValue]);
    resourceDue[key] = @(resourceNow() + resourceBackoffDelay(count));
}
static NSUInteger resourceNextAttemptCount(NSUInteger count) { return MIN(count + 1, (NSUInteger)64); }
static id resourceObserve(const VDTResourceBackend *backend, VDTResourceSystemContext *context, pid_t pid, BOOL memory) {
    if (memory) {
        VDTMemlimitPair pair = {};
        if (backend->getMemlimit && backend->getMemlimit(context, pid, &pair)) {
            id value = resourcePair(pair); return resourceValueValid(value, YES) ? value : nil;
        }
    } else {
        VDTJetsamObservation observation = {};
        if (backend->getPriority && backend->getPriority(context, pid, &observation)) {
            id value = @(observation.effectivePriority); return resourceValueValid(value, NO) ? value : nil;
        }
    }
    return nil;
}
static BOOL resourceExecuteSide(NSDictionary *target, NSMutableDictionary *record,
    const VDTApplyOp *op, NSString *name, NSString *instance, const VDTResourceBackend *backend,
    VDTResourceSystemContext *context, NSMutableDictionary *detail) {
    BOOL memory = [name isEqual:@"memory"], restore = op->kind == VDTOpKindRestoreMemory || op->kind == VDTOpKindRestorePriority;
    NSString *attemptKey = resourceAttemptKey(instance, name, op->kind);
    detail[[name stringByAppendingString:@"CheckedAt"]] = resourceReceiptTime();
    detail[[name stringByAppendingString:@"ExecutorRan"]] = @NO;
    detail[[name stringByAppendingString:@"Action"]] = restore ? @"restore" : @"apply";
    id receiptTarget = restore ? record[name][@"original"] : (memory ? resourcePair(op->pair) : @(op->priorityBand));
    if (receiptTarget) detail[[name stringByAppendingString:@"Target"]] = receiptTarget;
    NSUInteger count = [resourceAttempts[attemptKey] unsignedIntegerValue];
    if ([resourceDue[attemptKey] doubleValue] > resourceNow()) { detail[name] = @"pending"; return NO; }
    [resourceDue removeObjectForKey:attemptKey];
    NSNumber *readStartedAt = resourceReceiptTime();
    pid_t pid = [target[VDTTargetPidKey] intValue]; errno = 0;
    id current = resourceObserve(backend, context, pid, memory);
    int readError = errno;
    NSNumber *readRecordedAt = resourceReceiptTime();
    if (!current) {
        resourceAttempts[attemptKey] = @(resourceNextAttemptCount(count));
        resourceRetry(attemptKey, readError ?: EIO);
        ++resourceExecutions;
        detail[name] = @"read-failed";
        detail[[name stringByAppendingString:@"Error"]] = @(readError ?: EIO);
        detail[[name stringByAppendingString:@"ExecutionSkip"]] = @(VDTApplySkipReadbackFailed);
        return NO;
    }
    resourceReceiptRead(detail, name, current, readStartedAt, readRecordedAt, @"read-before-execution");
    NSMutableDictionary *side = [record[name] mutableCopy];
    if (side) {
        BOOL atLast = [current isEqual:side[@"last"]];
        BOOL atWanted = side[@"wanted"] && [current isEqual:side[@"wanted"]];
        if (restore && [side[@"phase"] isEqual:@"restore-pending"] && atWanted) {
            [record removeObjectForKey:name]; resourceRecords[instance] = record;
            if (!record[@"memory"] && !record[@"priority"]) [resourceRecords removeObjectForKey:instance];
            [resourceAttempts removeObjectForKey:attemptKey];
            detail[name] = @"restored"; return resourcePersist();
        }
        if (restore && !atLast && !atWanted) {
            detail[[name stringByAppendingString:@"ExecutionSkip"]] = @(VDTApplySkipConflict);
            detail[[name stringByAppendingString:@"Evidence"]] = @"read-before-conflict";
            side[@"phase"] = @"conflict"; record[name] = side; resourceRecords[instance] = record;
            resourcePersist(); detail[name] = @"conflict"; return NO;
        }
        // RESTORE reconciles a crash only at last/wanted, never an unknown
        // coercion. APPLY may write after drift, but its pre-SET observation
        // must not become owned last if WAL/SET fails. Keep the first original
        // and the unverified same-wanted guard below unchanged.
        if (atLast || atWanted) side[@"last"] = current;
    } else if (restore) { detail[name] = @"restore-pending"; return NO; }
    else side = [@{@"original": current, @"last": current, @"phase": @"verified"} mutableCopy];
    id wanted = restore ? side[@"original"] : (memory ? resourcePair(op->pair) : @(op->priorityBand));
    if (!restore && ![current isEqual:wanted] && [side[@"phase"] isEqual:@"unverified"] && [side[@"wanted"] isEqual:wanted]) {
        // A confirmed SET followed by a coerced/unavailable readback is never
        // retried on ordinary lifecycle events, including manager restart.
        detail[name] = @"unverified";
        detail[[name stringByAppendingString:@"Observed"]] = current;
        return NO;
    }
    if ([current isEqual:wanted]) {
        if (restore) [record removeObjectForKey:name];
        else { side[@"last"] = current; side[@"phase"] = @"verified"; [side removeObjectForKey:@"wanted"]; record[name] = side; }
        if (record[@"memory"] || record[@"priority"]) resourceRecords[instance] = record;
        else [resourceRecords removeObjectForKey:instance];
        detail[name] = restore ? @"restored" : @"applied"; detail[[name stringByAppendingString:@"Observed"]] = current;
        detail[[name stringByAppendingString:@"Evidence"]] = @"matched-without-set";
        [resourceAttempts removeObjectForKey:attemptKey]; return resourcePersist();
    }
    resourceAttempts[attemptKey] = @(resourceNextAttemptCount(count));
    // A verified side that moved away from what this engine wrote (RunningBoard
    // re-banding, for example) is drift and is re-applied. The first original
    // remains the restore baseline.
    if (!restore && [side[@"phase"] isEqual:@"verified"] && side[@"last"] && ![current isEqual:side[@"last"]]) {
        detail[[name stringByAppendingString:@"DriftObserved"]] = current;
        ++resourceDriftCorrections;
    }
    ++resourceExecutions;
    // Write-ahead journal: keep the first original across rule changes. If the
    // durable save fails, neither SET may run. Power-loss atomicity is not CAS.
    side[@"phase"] = restore ? @"restore-pending" : @"pending"; side[@"wanted"] = wanted;
    record[name] = side; resourceRecords[instance] = record;
    if (!resourcePersist()) { detail[name] = @"store-error"; return NO; }
    VDTApplyTarget bound = {};
    bound.pid = pid; bound.hasExpectedToken = true;
    bound.expected = (VDTProcessInstanceToken){[target[VDTTargetStartSecondsKey] unsignedLongLongValue],
        [target[VDTTargetStartMicrosecondsKey] unsignedLongLongValue]};
    if (memory) {
        bound.hasPriorPair = true; bound.priorPair = resourcePairCore(side[@"original"]);
        bound.hasLastPair = true; bound.lastPair = resourcePairCore(current);
    } else {
        bound.hasPriorPriority = true; bound.priorPriority = [side[@"original"] intValue];
        bound.hasLastPriority = true; bound.lastPriority = [current intValue];
    }
    VDTApplyProgram program = {}; program.pid = pid; program.opCount = 1; program.ops[0] = *op;
    NSNumber *executionStartedAt = resourceReceiptTime();
    errno = 0; VDTApplyReport report = VDTApplyExecute(&program, &bound, backend, context); int error = errno;
    NSNumber *executionRecordedAt = resourceReceiptTime();
    VDTApplyOutcome outcome = memory ? report.memoryOutcome : report.jetsamOutcome;
    VDTApplySkip skip = memory ? report.memorySkip : report.jetsamSkip;
    detail[[name stringByAppendingString:@"ExecutorRan"]] = @YES;
    detail[[name stringByAppendingString:@"ExecutionSkip"]] = @(skip);
    detail[[name stringByAppendingString:@"ExecutionOutcome"]] = @(outcome);
    detail[[name stringByAppendingString:@"Error"]] = @(error);
    BOOL hasAfter = memory ? report.afterMemlimit.hasValue : report.afterPriority.hasValue;
    id after = hasAfter ? (memory ? resourcePair(report.afterMemlimit.pair) : @(report.afterPriority.priority)) : nil;
    BOOL identity = report.identityPostMatched;
    BOOL validAfter = after && identity && resourceValueValid(after, memory);
    BOOL good = (outcome == VDTApplyOutcomeApplied || outcome == VDTApplyOutcomeRestored) &&
        validAfter && (!restore || [after isEqual:side[@"original"]]);
    if (good) {
        if (restore) [record removeObjectForKey:name];
        else { side[@"last"] = after; side[@"phase"] = @"verified"; [side removeObjectForKey:@"wanted"]; record[name] = side; }
        detail[name] = restore ? @"restored" : @"applied";
        [resourceAttempts removeObjectForKey:attemptKey];
    } else {
        if (after && identity && resourceValueValid(after, memory)) side[@"last"] = after;
        if (skip == VDTApplySkipConflict) { side[@"phase"] = @"conflict"; detail[name] = @"conflict"; }
        else if (outcome == VDTApplyOutcomeAppliedUnverified || outcome == VDTApplyOutcomeRestoreUnconfirmed ||
            outcome == VDTApplyOutcomeApplied || outcome == VDTApplyOutcomeRestored) {
            side[@"phase"] = restore ? @"restore-pending" : @"unverified"; detail[name] = @"unverified";
            // A successful write with mismatched readback is not an invitation
            // to force the requested band repeatedly over a system coercion.
        } else { detail[name] = @"pending"; resourceRetry(attemptKey, error ?: EIO); }
        record[name] = side;
    }
    if (skip == VDTApplySkipIdentity) {
        // Do not attach an operation's readback to an instance whose identity was lost.
        for (NSString *suffix in @[@"Observed", @"ObservedAt", @"ReadStartedAt"])
            [detail removeObjectForKey:[name stringByAppendingString:suffix]];
        detail[[name stringByAppendingString:@"Evidence"]] = @"identity-unavailable";
    } else if (validAfter) {
        resourceReceiptRead(detail, name, after, executionStartedAt, executionRecordedAt,
            good ? @"written-verified" : @"written-unconfirmed");
    } else {
        BOOL hasBefore = memory ? report.beforeMemlimit.hasValue : report.beforePriority.hasValue;
        id before = hasBefore ? (memory ? resourcePair(report.beforeMemlimit.pair) : @(report.beforePriority.priority)) : nil;
        if (before && report.identityPreMatched && resourceValueValid(before, memory))
            resourceReceiptRead(detail, name, before, executionStartedAt, executionRecordedAt,
                skip == VDTApplySkipConflict ? @"read-before-conflict" : @"read-before-execution");
    }
    if (record[@"memory"] || record[@"priority"]) resourceRecords[instance] = record;
    else [resourceRecords removeObjectForKey:instance];
    return resourcePersist() && good && identity;
}
static int32_t resourceDarwinMajor(void) {
    char release[96] = {}; size_t size = sizeof(release);
    if (sysctlbyname("kern.osrelease", release, &size, NULL, 0) || size < 2 || size > sizeof(release) || release[size - 1]) return 0;
    errno = 0; char *end = NULL; long major = strtol(release, &end, 10);
    return !errno && major > 0 && major <= INT32_MAX && end && *end == '.' ? (int32_t)major : 0;
}
static BOOL resourceSectionValid(NSString *section) {
    id rows = resourceCurrentPrefs[section];
    if (!rows) return YES;
    if (![rows isKindOfClass:NSArray.class] || [rows count] > 4096) return NO;
    for (id raw in rows) {
        if (![raw isKindOfClass:NSDictionary.class]) return NO;
        BOOL identified = NO;
        NSArray *keys = @[@"bundleIdentifier", @"daemonName", @"extensionIdentifier"];
        const VDTConfigType types[] = {VDTConfigTypeApp, VDTConfigTypeDaemon, VDTConfigTypeExtension};
        for (NSUInteger index = 0; index < keys.count; ++index) {
            id identifier = raw[keys[index]];
            if (!identifier) continue;
            if (!resourceText(identifier, 4096) || !VDTNiceRuleKey(types[index], identifier)) return NO;
            identified = YES;
        }
        if (!identified) return NO;
    }
    return YES;
}
static NSDictionary *resourceSavedRule(NSString *section, NSString *identifier, VDTConfigType type) {
    NSString *key = type == VDTConfigTypeApp ? @"bundleIdentifier" :
        type == VDTConfigTypeDaemon ? @"daemonName" : @"extensionIdentifier";
    for (NSDictionary *row in resourceCurrentPrefs[section])
        if ([row[key] isEqual:identifier]) return row;
    return nil;
}
static VDTPolicyInteger resourceIntentInteger(id value) {
    if (!value) return (VDTPolicyInteger){VDTPolicyInputNull, 0};
    if (!resourceInteger(value, INT32_MIN, INT32_MAX)) return (VDTPolicyInteger){VDTPolicyInputInvalid, 0};
    return (VDTPolicyInteger){VDTPolicyInputInteger, [value longLongValue]};
}
static VDTResourceCurrentIntent resourceCurrentIntent(NSDictionary *target, NSString *section) {
    // A failed/truncated PID list and a failed identity lookup say nothing about
    // rule removal. Inspect the saved intent separately, failing closed if its
    // identifier namespace or extension inheritance cannot be proved.
    if (!resourceGlobalConfigurationValid || !resourceSectionValid(section)) return VDTResourceIntentUnknown;
    VDTConfigType type = (VDTConfigType)[target[VDTConfigTypeKey] unsignedIntegerValue];
    NSString *identifier = target[VDTTargetNameKey];
    NSString *executable = target[VDTTargetExecutablePathKey];
    // Old journals may carry the inherited CPU App identity for an extension.
    // Without newly validated canonical resource metadata, absence in that App
    // namespace is UNKNOWN, not permission to undo an enabled extension rule.
    if (VDTNearestBundlePath(executable, @"appex") && type != VDTConfigTypeExtension) return VDTResourceIntentUnknown;
    NSDictionary *rule = nil;
    if (VDTSpringBoardPathMatches(executable.UTF8String)) {
        rule = resourceSavedRule(section, @VDT_SPRINGBOARD_RULE_NAME, VDTConfigTypeDaemon);
        if (!rule && type != VDTConfigTypeApp) {
            NSString *app = VDTNearestBundlePath(executable, @"app");
            NSDictionary *info = app ? [NSDictionary dictionaryWithContentsOfFile:[app stringByAppendingPathComponent:@"Info.plist"]] : nil;
            NSString *host = info[@"CFBundleIdentifier"];
            if (!VDTNiceRuleKey(VDTConfigTypeApp, host)) return VDTResourceIntentUnknown;
            rule = resourceSavedRule(section, host, VDTConfigTypeApp);
        }
    }
    if (!rule && !(VDTSpringBoardPathMatches(executable.UTF8String) && type != VDTConfigTypeApp))
        rule = resourceSavedRule(section, identifier, type);
    if (!rule && type == VDTConfigTypeExtension) {
        NSString *path = target[VDTTargetExecutablePathKey];
        NSDictionary *extension = VDTReadExtensionBundleInfo(VDTNearestBundlePath(path, @"appex"), path);
        if (![extension[@"extensionIdentifier"] isEqual:identifier]) return VDTResourceIntentUnknown;
        NSString *container = extension[@"containingAppPath"];
        if (!container) return VDTResourceIntentUnknown;
        NSDictionary *info = [NSDictionary dictionaryWithContentsOfFile:[container stringByAppendingPathComponent:@"Info.plist"]];
        NSString *host = info[@"CFBundleIdentifier"];
        if (!VDTNiceRuleKey(VDTConfigTypeApp, host)) return VDTResourceIntentUnknown;
        rule = resourceSavedRule(section, host, VDTConfigTypeApp);
    }
    if (!rule) return VDTResourceIntentRevoke;
    id enabled = rule[@"enabled"];
    if (enabled && (![enabled isKindOfClass:NSNumber.class] ||
        CFGetTypeID((__bridge CFTypeRef)enabled) != CFBooleanGetTypeID())) return VDTResourceIntentUnknown;
    if (![enabled boolValue]) return VDTResourceIntentRevoke;
    if ([section isEqual:@"memoryRules"]) {
        VDTMemoryRuleInput input = {VDTPolicyRecordEnabled, resourceIntentInteger(rule[@"schema"]),
            resourceIntentInteger(rule[@"active"]), resourceIntentInteger(rule[@"inactive"])};
        VDTMemoryRule parsed = VDTParseMemoryRule(&input);
        if (parsed.parseStatus != VDTPolicyParseOK) return VDTResourceIntentUnknown;
        VDTMemoryPlan plan = VDTPlanMemoryRule(&parsed, resourceDarwin, YES);
        if (plan.status == VDTPolicyPlanRestoreRequired) return VDTResourceIntentRevoke; // enabled 0 / 0
        if (plan.status == VDTPolicyPlanReady || (parsed.active.mode == VDTMemoryModeUnlimited &&
            parsed.inactive.mode == VDTMemoryModeUnlimited)) return VDTResourceIntentKeep;
        return VDTResourceIntentUnknown;
    }
    VDTJetsamRuleInput input = {}; input.state = VDTPolicyRecordEnabled;
    input.schema = resourceIntentInteger(rule[@"schema"]); input.mode = VDTJetsamModeRaw;
    input.rawBand = resourceIntentInteger(rule[@"priority"]);
    input.rawSourceDarwinMajor = resourceIntentInteger(rule[@"sourceDarwinMajor"]);
    VDTJetsamRule parsed = VDTParseJetsamRule(&input);
    if (parsed.parseStatus != VDTPolicyParseOK) return VDTResourceIntentUnknown;
    VDTJetsamPlan plan = VDTPlanJetsamRule(&parsed, resourceDarwin, YES);
    if (plan.status == VDTPolicyPlanRestoreRequired) return VDTResourceIntentRevoke;
    return plan.status == VDTPolicyPlanReady ? VDTResourceIntentKeep : VDTResourceIntentUnknown;
}
void vdt_resource_begin_check(NSArray<NSDictionary *> *targets, BOOL enumerationComplete, int scanError) {
    // Display-only generation for a FULL snapshot; never journal/restoration
    // authority. Retries and single-process passes do not call this: they open
    // a partial batch implicitly (resourceRow) and leave other rows alone.
    if (!resourceRows) resourceRows = [NSMutableDictionary dictionary];
    resourceAdvanceBatch(); resourceBatchOpen = YES; resourceBatchFull = YES;
    resourceBatchTouched = [NSMutableSet set]; resourceLatestFullBatch = resourceCheckBatch;
    resourceEnumerationComplete = enumerationComplete;
    resourceScanError = scanError;
    resourceLastCheckAttempt = resourceReceiptTime();
    if (![targets isKindOfClass:NSArray.class]) { resourceEnumerationComplete = NO; resourceScanError = EINVAL; }
    // Only a complete process list proves an unseen instance is not part of
    // this check; an incomplete one keeps the instances recorded earlier.
    if (resourceEnumerationComplete || !resourceRowsByInstance) resourceRowsByInstance = [NSMutableDictionary dictionary];
}
static void resourceCheckRequest(void);
void vdt_resource_reload(NSDictionary *prefs) {
    if (!resourceRows) resourceRows = [NSMutableDictionary dictionary]; else [resourceRows removeAllObjects];
    resourceRowsByInstance = [NSMutableDictionary dictionary];
    resourceBatchOpen = NO; resourceBatchFull = NO; resourceBatchTouched = nil; resourceLatestFullBatch = 0;
    resourceRetrySweep = nil; resourceLastPublishedStable = nil; resourceLastPublishedData = nil;
    resourceCheckBatch = 0; resourceLastCheckAttempt = nil;
    resourceEnumerationComplete = NO; resourceScanError = 0;
    resourceCurrentPrefs = [prefs isKindOfClass:NSDictionary.class] ? [prefs copy] : nil;
    id globalEnabled = resourceCurrentPrefs[@"enabled"];
    resourceGlobalConfigurationValid = resourceCurrentPrefs && (!globalEnabled ||
        ([globalEnabled isKindOfClass:NSNumber.class] && CFGetTypeID((__bridge CFTypeRef)globalEnabled) == CFBooleanGetTypeID()));
    resourceAttempts = [NSMutableDictionary dictionary]; resourceDue = [NSMutableDictionary dictionary];
    resourceConfiguration = VDTResourceConfiguration(prefs); resourceWrites = VDTResourceWriteEnabled(prefs);
    resourceLoad();
    resourceCheckRequest();
}
static void resourceCheckRequest(void) {
    resourceControlError = 0;
    VDTNiceStore store;
    int error = VDTOpenStateStore(VDTResourceStateDirectory(), YES, &store);
    if (error) {
        resourcePaused = YES; resourceRestoreNonce = nil; resourceControlError = error;
        return;
    }
    NSDictionary *request = VDTReadState(&store, VDT_NICE_REQUEST, &error);
    if (error == ENOENT) { resourcePaused = NO; resourceRestoreNonce = nil; }
    else if (!error && VDTStateHeaderValid(request) && resourceText(request[@"boot"], 80) &&
        resourceText(request[@"nonce"], 80) && resourceBoot && ![request[@"boot"] isEqual:resourceBoot]) {
        // A removal request from an earlier boot cannot pause this boot (the
        // nice coordinator applies the same rule): discard it and resume.
        // Otherwise a package that stayed installed after a failed resume
        // would keep every memory/reclaim rule disabled until reinstall.
        int removed = VDTNiceStoreRemove(&store, VDT_NICE_REQUEST);
        resourcePaused = removed != 0; resourceRestoreNonce = nil;
        if (removed) resourceControlError = removed;
    }
    else if (error || !VDTStateHeaderValid(request) || ![request[@"boot"] isEqual:resourceBoot] ||
        !resourceText(request[@"nonce"], 80)) {
        resourcePaused = YES; resourceRestoreNonce = nil;
        resourceControlError = error ?: EINVAL;
    }
    else {
        BOOL newRequest = ![resourceRestoreNonce isEqual:request[@"nonce"]];
        resourcePaused = YES; resourceRestoreNonce = request[@"nonce"];
        if (newRequest && [request[@"restoreLegacy"] isEqual:@YES]) {
            if (resourceLoaded && !resourceStoreError && !resourceRecords.count) {
                resourceLoaded = NO;
                resourceLoad(YES);
            }
            if (!resourceLoaded || resourceStoreError) resourceRestoreNonce = nil;
        }
    }
    VDTNiceStoreClose(&store);
}
static void resourceRetryLoad(void) {
    BOOL wasLoaded = resourceLoaded;
    resourceLoad();
    if (!wasLoaded && resourceLoaded) resourceCheckRequest();
}
static BOOL resourceApply(NSDictionary *rawTarget, const VDTMemoryRule *memory, const VDTJetsamRule *jetsam, BOOL restoreMissing) {
    NSDictionary *target = resourceBound(rawTarget);
    if (!target) return NO;
    resourceRetryLoad();
    if (!resourceLoaded || resourceStoreError || resourceControlError) { resourceRow(target, @"store-error", nil); return NO; }
    if (!resourceGlobalConfigurationValid && !resourcePaused) {
        resourceRow(target, @"configuration-invalid", @{@"memorySkip": @(VDTApplySkipUnsupported),
            @"prioritySkip": @(VDTApplySkipUnsupported)}); return NO;
    }
    NSString *instance = resourceInstance(target);
    if (!resourceRecords[instance] && resourceRecords.count >= 2048) {
        // The writer and loader share one record limit. Reaching capacity must
        // reject only the new target, not poison restoration of existing ones.
        resourceRow(target, @"pending", @{@"recordLimit": @YES}); return NO;
    }
    NSMutableDictionary *record = [resourceRecords[instance] mutableCopy] ?: [@{@"target": target} mutableCopy];
    // A freshly resolved resource identity can correct a legacy CPU namespace
    // for this SAME pid/start/path key, without recapturing either original.
    record[@"target"] = target;
    if (resourceGone(target)) {
        [resourceRecords removeObjectForKey:instance]; resourceForgetRetries(instance);
        resourceRow(target, @"gone", nil); return resourcePersist();
    }
    VDTApplyCapabilities capabilities = VDTResourceSystemCapabilities();
    // Backend access is not pinned to a model/build/kernel. The journal and
    // policy use the same Darwin generation solely for numeric band semantics.
    int32_t darwinMajor = resourceDarwin;
    if (!capabilities.restoreWriteback) { resourceRow(target, @"unsupported", nil); return YES; }
    VDTMemoryRule effectiveMemory = memory ? *memory : (VDTMemoryRule){};
    VDTJetsamRule effectivePriority = jetsam ? *jetsam : (VDTJetsamRule){};
    if (!resourceWrites || resourcePaused) {
        // Revocation is authorized by this lifetime's validated journal, not by
        // whether a newly edited rule still parses. Never let corrupt config
        // prevent a global off/removal request from undoing our own override.
        effectiveMemory = VDTMemoryRule(); effectivePriority = VDTJetsamRule();
        effectiveMemory.state = VDTPolicyRecordDisabled; effectivePriority.state = VDTPolicyRecordDisabled;
    }
    BOOL revokeAll = !resourceWrites || resourcePaused;
    BOOL revokeMissingMemory = !memory && restoreMissing && resourceCurrentIntent(target, @"memoryRules") == VDTResourceIntentRevoke;
    BOOL revokeMissingPriority = !jetsam && restoreMissing && resourceCurrentIntent(target, @"jetsamRules") == VDTResourceIntentRevoke;
    VDTApplyProgram program = VDTApplyBuildProgram([target[VDTTargetPidKey] intValue],
        (memory || revokeMissingMemory || revokeAll) ? &effectiveMemory : NULL,
        (jetsam || revokeMissingPriority || revokeAll) ? &effectivePriority : NULL,
        darwinMajor, record[@"memory"] != nil, record[@"priority"] != nil, capabilities);
    NSMutableDictionary *detail = [@{@"memorySkip": @(program.memorySkip), @"prioritySkip": @(program.jetsamSkip),
        @"memoryPlanSkip": @(program.memorySkip), @"priorityPlanSkip": @(program.jetsamSkip)} mutableCopy];
    if (!program.opCount) {
        NSString *state = (!resourceWrites || resourcePaused) ? @"write-disabled" :
            ((program.memorySkip == VDTApplySkipUnsupported || program.jetsamSkip == VDTApplySkipUnsupported) ? @"unsupported" : @"no-write");
        resourceRow(target, state, detail); return YES;
    }
    const VDTResourceBackend *backend = VDTResourceSystemBackend();
    if (!backend) { resourceRow(target, @"unsupported", detail); return YES; }
    VDTResourceSystemContext context = {target};
    BOOL settled = YES; NSUInteger successes = 0;
    for (unsigned index = 0; index < program.opCount; ++index) {
        NSString *name = program.ops[index].kind == VDTOpKindSetMemory || program.ops[index].kind == VDTOpKindRestoreMemory ? @"memory" : @"priority";
        BOOL success = resourceExecuteSide(target, record, &program.ops[index], name, instance, backend, &context, detail);
        successes += success ? 1 : 0; settled = settled && success;
        if (resourceStoreError) break; // Never continue after a lost durable commit.
    }
    NSString *state = resourceStoreError ? @"store-error" : settled ? @"applied" : successes ? @"partial" : @"pending";
    if (!resourceStoreError) {
        if (!settled && !successes && ([detail[@"memory"] isEqual:@"unverified"] || [detail[@"priority"] isEqual:@"unverified"])) state = @"unverified";
        if ([detail[@"memory"] isEqual:@"conflict"] || [detail[@"priority"] isEqual:@"conflict"]) state = @"conflict";
        if (settled && [(detail[@"memory"] ?: @"restored") isEqual:@"restored"] &&
            [(detail[@"priority"] ?: @"restored") isEqual:@"restored"]) state = @"restored";
    }
    resourceRow(target, state, detail); return settled;
}
BOOL vdt_resource_apply(NSDictionary *target, const VDTMemoryRule *memory, const VDTJetsamRule *jetsam) {
    return resourceApply(target, memory, jetsam, YES);
}
void vdt_resource_reconcile(NSArray<NSDictionary *> *targets) {
    if (!resourceLoaded) resourceRetryLoad();
    NSMutableSet *observed = [NSMutableSet set];
    for (NSDictionary *target in targets) {
        NSDictionary *bound = resourceBound(target);
        if (bound) [observed addObject:resourceInstance(bound)];
    }
    for (NSString *instance in [resourceRecords.allKeys copy]) {
        if ([observed containsObject:instance]) continue; // ordinary apply handles this exact lifetime
        NSDictionary *record = resourceRecords[instance];
        NSDictionary *retiredTarget = resourceBound(record[@"target"]);
        if (!retiredTarget) continue;
        BOOL exited = resourceGone(retiredTarget);
        if (exited) {
            [resourceRecords removeObjectForKey:instance]; resourceForgetRetries(instance);
            resourceRow(retiredTarget, @"gone", nil); resourcePersist(); continue;
        }
        // Missing from even a complete PID enumeration is not rule-revocation
        // evidence: bundle/path resolution may have failed. Restore ONLY the
        // owned resource whose validated saved intent was actually revoked.
        BOOL globalRevocation = resourcePaused || (resourceGlobalConfigurationValid && !resourceWrites);
        VDTResourceRestoreSelection selection = VDTResourceSelectRestores(globalRevocation,
            record[@"memory"] != nil, record[@"priority"] != nil,
            resourceCurrentIntent(retiredTarget, @"memoryRules"),
            resourceCurrentIntent(retiredTarget, @"jetsamRules"));
        resourceSuspendUnobservedDue(instance, selection);
        if (!selection.memory && !selection.priority) continue;
        VDTMemoryRule memory = {}; memory.state = VDTPolicyRecordDisabled;
        VDTJetsamRule priority = {}; priority.state = VDTPolicyRecordDisabled;
        resourceApply(retiredTarget, selection.memory ? &memory : NULL,
            selection.priority ? &priority : NULL, NO);
    }
    // A deadline whose instance has neither a journal record nor a target in
    // this observed set can never be served: typically a first read that failed
    // before any record existed, after which the process left the snapshot.
    // It used to pin vdt_resource_next_retry_delay() at its 0.05 s floor.
    for (NSString *key in [resourceDue.allKeys copy]) {
        NSString *instance = resourceDueInstance(key);
        if (!instance || resourceRecords[instance] || [observed containsObject:instance]) continue;
        [resourceDue removeObjectForKey:key]; [resourceAttempts removeObjectForKey:key];
    }
}
BOOL vdt_resource_restore_all(void) {
    if (!resourcePaused || !resourceRestoreNonce) return NO;
    for (NSString *instance in [resourceRecords.allKeys copy])
        vdt_resource_apply(resourceRecords[instance][@"target"], NULL, NULL);
    return resourceLoaded && !resourceStoreError && !resourceControlError && resourceRecords.count == 0;
}
NSUInteger vdt_resource_verify_managed(NSArray<NSDictionary *> *targets, BOOL (^apply)(NSDictionary *target)) {
    // Drift check: only instances with a durable record are re-read; a side
    // waiting on a backoff deadline is left alone.
    NSUInteger before = resourceExecutions;
    for (NSDictionary *target in targets) {
        NSDictionary *bound = resourceBound(target);
        if (!bound) continue;
        NSString *instance = resourceInstance(bound);
        if (!resourceRecords[instance]) continue;
        BOOL waiting = NO;
        NSString *prefix = [instance stringByAppendingString:@":"];
        for (NSString *key in resourceDue)
            if ([key hasPrefix:prefix] && [resourceDue[key] doubleValue] > resourceNow()) { waiting = YES; break; }
        if (waiting) continue;
        apply(target);
    }
    return resourceExecutions - before;
}
NSUInteger vdt_resource_drift_corrections(void) { return resourceDriftCorrections; }
BOOL vdt_resource_manages_pid(pid_t pid) {
    NSString *prefix = [NSString stringWithFormat:@"%d:", pid];
    for (NSString *instance in resourceRecords) if ([instance hasPrefix:prefix]) return YES;
    return NO;
}
NSTimeInterval vdt_resource_next_retry_delay(void) {
    // Keys that were already due when the latest retry pass started and still
    // carry that same deadline were not served by any operation (the plan no
    // longer produces that op, the target is not resolvable, ...). They kept
    // the minimum in the past, i.e. a pass every 0.05 s. Back them off.
    for (NSString *key in resourceRetrySweep) {
        NSNumber *deadline = resourceDue[key];
        if (!deadline || deadline.doubleValue > resourceRetrySweepAt) continue;
        resourceAttempts[key] = @(resourceNextAttemptCount([resourceAttempts[key] unsignedIntegerValue]));
        resourceRetry(key, 0);
    }
    resourceRetrySweep = nil;
    double minimum = INFINITY;
    for (NSNumber *deadline in resourceDue.allValues) minimum = MIN(minimum, deadline.doubleValue);
    return isfinite(minimum) ? MAX(0.25, minimum - resourceNow()) : -1;
}
// Retry pass entry: records which due keys have expired and returns only the
// targets owning one. Other targets are not re-applied on a retry; the 30 s
// drift check and state/launch events cover them.
NSArray<NSDictionary *> *vdt_resource_due_targets(NSArray<NSDictionary *> *targets) {
    double now = resourceNow();
    NSMutableSet *expired = [NSMutableSet set], *instances = [NSMutableSet set];
    for (NSString *key in resourceDue) {
        if ([resourceDue[key] doubleValue] > now) continue;
        [expired addObject:key];
        NSString *instance = resourceDueInstance(key);
        if (instance) [instances addObject:instance];
    }
    resourceRetrySweep = expired; resourceRetrySweepAt = now;
    NSMutableArray *due = [NSMutableArray array];
    for (NSDictionary *target in targets) {
        NSDictionary *bound = resourceBound(target);
        if (bound && [instances containsObject:resourceInstance(bound)]) [due addObject:target];
    }
    return due;
}
void vdt_resource_publish(void) {
    if (!resourceBoot || !resourceConfiguration) return;
    // Only a full snapshot over a complete process list proves that a row it
    // did not touch was not identified this time. Partial passes (retries,
    // state changes, drift) and incomplete scans leave other rows untouched.
    // The historical row keeps its last actual readback, never this check's counts.
    if (resourceBatchOpen && resourceBatchFull && resourceEnumerationComplete) {
        for (NSString *key in [resourceRows.allKeys copy]) {
            if ([resourceBatchTouched containsObject:key] || resourceRows[key][@"historicalOnly"]) continue;
            NSMutableDictionary *historical = [resourceRows[key] mutableCopy];
            historical[@"historicalOnly"] = @YES; [historical removeObjectForKey:@"summaries"];
            resourceRows[key] = historical;
        }
    }
    resourceBatchOpen = NO; resourceBatchTouched = nil;
    NSMutableDictionary *receipt = [VDTNiceReceiptWithBootSession(@{@"version": @1, @"boot": resourceBoot, @"configuration": resourceConfiguration,
        @"recordCount": @(resourceRecords.count), @"storeError": @(resourceStoreError ?: resourceControlError), @"paused": @(resourcePaused),
        @"configurationValid": @(resourceGlobalConfigurationValid),
        @"restoreNonce": resourceRestoreNonce ?: @"", @"rows": resourceRows ?: @{}}) mutableCopy];
    // latestCheck describes the latest FULL scan attempt only.
    if (resourceLastCheckAttempt) receipt[@"latestCheck"] = @{@"version": @1, @"batch": @(resourceLatestFullBatch),
        @"enumerationComplete": @(resourceEnumerationComplete), @"error": @(resourceScanError),
        @"attemptedAt": resourceLastCheckAttempt};
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:receipt format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil];
    if (!data || data.length > VDT_NICE_STORE_LIMIT) {
        // Keep the status file readable and explicit; never silently publish a
        // truncated receipt or report a success that lost its evidence.
        id bootSession = receipt[@"bootSession"];
        receipt = [@{ @"version": @1, @"boot": resourceBoot, @"configuration": resourceConfiguration,
            @"recordCount": @(resourceRecords.count), @"storeError": @(EFBIG),
            @"paused": @(resourcePaused), @"restoreNonce": resourceRestoreNonce ?: @"", @"rows": @{} } mutableCopy];
        if (bootSession) receipt[@"bootSession"] = bootSession;
        data = [NSPropertyListSerialization dataWithPropertyList:receipt
            format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil];
    }
    if (!data || data.length > VDT_NICE_STORE_LIMIT) return;
    // Same result as the last successful publish (ignoring batch numbers and
    // timestamps): no rewrite, no notification.
    NSDictionary *stable = resourceStable(receipt);
    VDTNiceStore store;
    if (VDTOpenStateStore(VDTResourceStateDirectory(), YES, &store)) return;
    if (resourceLastPublishedStable && [stable isEqual:resourceLastPublishedStable]) {
        void *bytes = NULL; size_t length = 0;
        if (!VDTNiceStoreRead(&store, VDT_NICE_STATUS, &bytes, &length)) {
            BOOL same = resourceLastPublishedData && length == resourceLastPublishedData.length &&
                !memcmp(bytes, resourceLastPublishedData.bytes, length);
            free(bytes);
            if (same) { VDTNiceStoreClose(&store); return; }
        }
    }
    int error = VDTNiceStoreWrite(&store, VDT_NICE_STATUS, data.bytes, data.length);
    VDTNiceStoreClose(&store);
    if (!error) {
        resourceLastPublishedStable = stable; resourceLastPublishedData = data;
        notify_post(VDT_RESOURCE_STATUS_NN);
    }
}
