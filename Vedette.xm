//  Copyright (c) 2021 udevs
//
//  This file is subject to the terms and conditions defined in
//  file 'LICENSE', which is part of this source code package.
//
// Since 1.2.0 this dylib is only an event forwarder. The policy engine (prefs,
// CPU/nice/memory/jetsam, journals, receipts) runs in the root launch daemon
// vedetted (VDTEngine.mm). Nothing here reads prefs, scans PIDs or calls a
// policy syscall, so a bug here cannot take a policy decision inside
// runningboardd or any other injected process.

#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <objc/message.h>
#include <libproc/libproc.h>
#include <limits.h>
#include <notify.h>
#include <string.h>
#include <unistd.h>

// Names shared with the engine (Common.h / VDTEngine.h); kept literal here so
// the forwarder links nothing from the engine.
#define NOTIFY_PID_NN "com.udevs.vedette.notify-pid"
#define VDT_PROCESS_STATE_NN "com.doimty.vedette.process-state"
#define VDT_FORWARDER_READY_NN "com.doimty.vedette.forwarder-ready"

#pragma mark - Darwin notification helpers

// PID state is only a fast path. Darwin notifications may coalesce, so the
// engine also performs a debounced scan for configured instances that were
// not represented by the last state value, plus a periodic catch-up scan.
static void notify_new_pid(const char *notificationName, uint64_t pid){
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_HIGH, 0), ^{
        int token = 0;
        if (notify_register_check(notificationName, &token) == NOTIFY_STATUS_OK) {
            // State is optional acceleration. The name-only post still triggers
            // the engine's full catch-up scan if state storage fails.
            notify_set_state(token, pid);
            notify_cancel(token);
        }
        notify_post(notificationName);
    });
}

#pragma mark - runningboardd forwarder

// One private serial queue: the hook never does IPC on RunningBoard's own
// queue/lock, only an async enqueue of a pid.
static dispatch_queue_t forwarder_queue(void){
    static dispatch_once_t once;
    static dispatch_queue_t queue;
    dispatch_once(&once, ^{
        queue = dispatch_queue_create("com.doimty.vedette.forwarder",
            dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0));
    });
    return queue;
}

static int process_state_token = NOTIFY_TOKEN_INVALID;
static pid_t last_forwarded_pid;
static uint64_t last_forwarded_at;

static void forward_process_state(pid_t pid){
    if (pid <= 1 || process_state_token == NOTIFY_TOKEN_INVALID) return;
    dispatch_async(forwarder_queue(), ^{
        // Coalesce bursts for the same pid (several assertions settle in a
        // row); the engine re-reads the kernel anyway.
        uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        if (pid == last_forwarded_pid && now - last_forwarded_at < 50 * NSEC_PER_MSEC) return;
        last_forwarded_pid = pid; last_forwarded_at = now;
        notify_set_state(process_state_token, (uint64_t)pid);
        notify_post(VDT_PROCESS_STATE_NN);
    });
}

static pid_t rb_process_pid(id process){
    static SEL selector;
    if (!selector) selector = sel_registerName("rbs_pid");
    if (!process || ![process respondsToSelector:selector]) return 0;
    return ((int (*)(id, SEL))objc_msgSend)(process, selector);
}

// Optional hook. RunningBoard applies a process's resolved state (role,
// jetsam band, memory limit) in -[RBProcess _applyState:] on iOS 14/15. When
// the class or selector is missing the engine's drift check is the fallback.
%group VDTRunningBoardStateForwarder
%hook RBProcess
- (void)_applyState:(id)state {
    %orig;
    @try {
        forward_process_state(rb_process_pid(self));
    } @catch (NSException *exception) {
        // Never let forwarding affect RunningBoard.
    }
}
%end
%end

static void install_runningboard_forwarder(void){
    if (notify_register_check(VDT_PROCESS_STATE_NN, &process_state_token) != NOTIFY_STATUS_OK) {
        process_state_token = NOTIFY_TOKEN_INVALID;
    }
    Class processClass = objc_getClass("RBProcess");
    SEL applyState = sel_registerName("_applyState:");
    Method method = processClass ? class_getInstanceMethod(processClass, applyState) : NULL;
    const char *types = method ? method_getTypeEncoding(method) : NULL;
    // Hook only the exact shape we expect: void return, one object argument.
    if (process_state_token != NOTIFY_TOKEN_INVALID && types && types[0] == 'v' &&
        method_getNumberOfArguments(method) == 3 &&
        [processClass instancesRespondToSelector:sel_registerName("rbs_pid")]) {
        %init(VDTRunningBoardStateForwarder);
    } else {
        NSLog(@"Vedette: RunningBoard state hook unavailable; engine drift check covers it.");
    }
    // Tell the engine that runningboardd (re)started: it rescans processes.
    notify_post(VDT_FORWARDER_READY_NN);
}

static NSString *current_executable_path(pid_t pid){
    char path[PROC_PIDPATHINFO_MAXSIZE];
    memset(path, 0, sizeof(path));
    int length = proc_pidpath(pid, path, sizeof(path));
    if (length <= 0 || length >= (int)sizeof(path)) return nil;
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
            install_runningboard_forwarder();
            return;
        }
        // The engine itself and Settings never report.
        if ([executablePath.lastPathComponent isEqualToString:@"vedetted"]) return;
        if ([[NSBundle mainBundle].bundleIdentifier isEqualToString:@"com.apple.Preferences"]) {
            return;
        }
        // Every other injected process self-reports. vedetted owns the
        // trusted prefs snapshot and decides whether this PID is configured.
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
