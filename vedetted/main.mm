// Copyright (c) 2026 Vedette contributors. SPDX-License-Identifier: GPL-3.0-only
// vedetted: root launch daemon hosting the Vedette policy engine (1.2.0+).
// launchd keeps it alive (KeepAlive/RunAtLoad); all state is journaled, so a
// restart resumes from disk. It never needs runningboardd to be injected.
//
// Startup (VEDETTED.md, "Identity and memory limit"):
//  1. start:/domain: lines. uid or euid != 0 -> diagnostics-only resident mode
//     (engine disabled, no exit loop).
//  2. Memory limit: launchd gives daemon-category jobs 6 MB. GET 8 reads both
//     tiers; only a tier below 64 MB is raised (SET 7, attributes preserved),
//     then GET 8 verifies both. A failed readback is "unknown", never success.
//  3. If the limit could not be verified, re-spawn this binary as a supervised
//     worker (--vedetted-worker <ppid>) and run the engine there. The parent
//     forwards TERM/INT/HUP, never restarts the worker (launchd's
//     ThrottleInterval stays in charge) and exits when the worker exits.
//  4. The process that runs the engine holds the non-blocking singleton lock
//     jbroot(/var/tmp/com.doimty.vedette.engine)/engine.lock.
// Every decision is written as one fixed-format line to stderr, which the
// launch job sends to /var/mobile/Library/Logs/vedetted.log. Lines are only
// written on state changes, never per tick (launchd does not rotate the file).
#import <Foundation/Foundation.h>
#import "../Common.h"
#import "../VDTEngine.h"
#include "../VDTSelfLimit.h"
#include <errno.h>
#include <fcntl.h>
#include "../libproc/libproc.h"
#include <pthread.h>
#include <signal.h>
#include <spawn.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/event.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

extern "C" int memorystatus_control(uint32_t, int32_t, uint32_t, void *, size_t);
extern char **environ;

#define VDTD_WORKER_FLAG "--vedetted-worker"
#define VDTD_LOCK_WAIT_SECONDS 30
#define VDTD_TERM_GRACE_SECONDS 5
#define VDTD_VERSION "1.2.0"

#pragma mark - Log

static void vlog(const char *format, ...) __attribute__((format(printf, 1, 2)));
static void vlog(const char *format, ...) {
    char line[512];
    va_list args;
    va_start(args, format);
    int length = vsnprintf(line, sizeof(line) - 1, format, args);
    va_end(args);
    if (length < 0) return;
    if ((size_t)length > sizeof(line) - 2) length = (int)sizeof(line) - 2;
    line[length] = '\n';
    // One write(2) per line so parent and worker lines never interleave mid-line.
    char out[560];
    int total = snprintf(out, sizeof(out), "[vedetted] %.*s", length + 1, line);
    if (total > 0) (void)!write(STDERR_FILENO, out, (size_t)(total < (int)sizeof(out) ? total : (int)sizeof(out) - 1));
}

#pragma mark - Memory limit

static bool get_limits(VDTSelfLimitPair *out, int *error) {
    VDTSelfLimitPair value = {0, 0, 0, 0};
    errno = 0;
    int rc = memorystatus_control(VDT_MEMORYSTATUS_CMD_GET_MEMLIMIT_PROPERTIES, getpid(), 0, &value, sizeof(value));
    *error = rc == 0 ? 0 : errno;
    *out = value;
    return rc == 0;
}

static void log_limits(const char *phase, bool ok, int error, const VDTSelfLimitPair *pair) {
    if (VDTSelfLimitPairKnown(ok, pair)) {
        vlog("memlimit: phase=%s cmd=8 rc=0 errno=0 active=%d active_attr=0x%x inactive=%d inactive_attr=0x%x",
             phase, pair->active, pair->activeAttrs, pair->inactive, pair->inactiveAttrs);
    } else {
        // A failed or nonsensical readback is never read as "still 6 MB".
        vlog("memlimit: phase=%s cmd=8 rc=%d errno=%d raw_active=%d raw_inactive=%d limits=unknown",
             phase, ok ? 0 : -1, error, pair->active, pair->inactive);
    }
}

// Own jetsam band via GET_PRIORITY_LIST for this pid; -1 when unreadable.
static int32_t own_band(void) {
    struct { int32_t pid, priority; uint64_t userData; int32_t limit; uint32_t state; } entry = {0, 0, 0, 0, 0};
    int length = memorystatus_control(VDT_MEMORYSTATUS_CMD_GET_PRIORITY_LIST, getpid(), 0, &entry, sizeof(entry));
    return (length == (int)sizeof(entry) && entry.pid == getpid()) ? entry.priority : -1;
}

typedef enum { RouteExisting, RouteRaised, RouteFailed, RouteUnknown } LimitRoute;

static int32_t lowest_tier(const VDTSelfLimitPair *pair) {
    return pair->active < pair->inactive ? pair->active : pair->inactive;
}

// GET 8 -> (raise low tiers with SET 7) -> GET 8. *limitMB receives the lowest
// tier of the last trustworthy readback (0 when unknown).
static LimitRoute self_check_limits(int32_t *activeMB) {
    VDTSelfLimitPair before, raise = {0, 0, 0, 0}, after;
    int error = 0;
    bool ok = get_limits(&before, &error);
    log_limits("before", ok, error, &before);
    *activeMB = VDTSelfLimitPairKnown(ok, &before) ? lowest_tier(&before) : 0;
    switch (VDTSelfLimitDecide(ok, &before, VDT_SELF_LIMIT_FLOOR_MB, VDT_SELF_LIMIT_TARGET_MB, &raise)) {
    case VDTSelfLimitExisting:
        vlog("memlimit: route=existing verified=yes active=%d inactive=%d", before.active, before.inactive);
        return RouteExisting;
    case VDTSelfLimitUnknown:
        vlog("memlimit: route=failed reason=before-unknown errno=%d limits=unknown", error);
        return RouteUnknown;
    case VDTSelfLimitRaise:
        break;
    }
    VDTSelfLimitPair payload = raise;
    errno = 0;
    int rc = memorystatus_control(VDT_MEMORYSTATUS_CMD_SET_MEMLIMIT_PROPERTIES, getpid(), 0, &payload, sizeof(payload));
    int setError = rc == 0 ? 0 : errno;
    vlog("memlimit: route=raise cmd=7 target_active=%d target_inactive=%d rc=%d errno=%d",
         raise.active, raise.inactive, rc, setError);
    ok = get_limits(&after, &error);
    log_limits("after", ok, error, &after);
    switch (VDTSelfLimitVerify(ok, &after, VDT_SELF_LIMIT_FLOOR_MB)) {
    case VDTSelfLimitVerified:
        *activeMB = lowest_tier(&after);
        vlog("memlimit: route=raised verified=yes active=%d inactive=%d exact=%s", after.active, after.inactive,
             (after.active == raise.active && after.inactive == raise.inactive) ? "yes" : "no");
        return RouteRaised;
    case VDTSelfLimitStillLow:
        *activeMB = lowest_tier(&after);
        vlog("memlimit: route=failed active=%d inactive=%d set_rc=%d set_errno=%d", after.active, after.inactive,
             rc, setError);
        return RouteFailed;
    case VDTSelfLimitVerifyUnknown:
        break;
    }
    vlog("memlimit: route=failed verified=unknown set_rc=%d set_errno=%d errno=%d limits=unknown", rc, setError, error);
    return RouteUnknown;
}

#pragma mark - Singleton lock

// Non-blocking flock on a root-owned file; retried for ~30 s. Never unlinked.
// Returns the held fd (kept open for the process lifetime), -2 when another
// instance holds it (caller exits 0 so launchd throttles), -1 on setup errors.
static int acquire_singleton(void) {
    NSString *dir = jbroot(@"/var/tmp/com.doimty.vedette.engine");
    const char *dirPath = dir.fileSystemRepresentation;
    if (mkdir(dirPath, 0700) != 0 && errno != EEXIST) {
        vlog("singleton: error step=mkdir errno=%d", errno);
        return -1;
    }
    struct stat info;
    if (lstat(dirPath, &info) != 0 || !S_ISDIR(info.st_mode) || info.st_uid != 0 || (info.st_mode & 022)) {
        vlog("singleton: error step=dir-check errno=%d", errno);
        return -1;
    }
    NSString *path = [dir stringByAppendingPathComponent:@"engine.lock"];
    int fd = open(path.fileSystemRepresentation, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0600);
    if (fd < 0) {
        vlog("singleton: error step=open errno=%d", errno);
        return -1;
    }
    if (fstat(fd, &info) != 0 || !S_ISREG(info.st_mode) || info.st_uid != 0 || info.st_nlink != 1) {
        vlog("singleton: error step=file-check errno=%d", errno);
        close(fd);
        return -1;
    }
    for (int attempt = 0;; attempt++) {
        if (flock(fd, LOCK_EX | LOCK_NB) == 0) break;
        if (errno != EWOULDBLOCK && errno != EINTR) {
            vlog("singleton: error step=flock errno=%d", errno);
            close(fd);
            return -1;
        }
        if (attempt >= VDTD_LOCK_WAIT_SECONDS) {
            char holder[24] = {0};
            ssize_t got = pread(fd, holder, sizeof(holder) - 1, 0);
            if (got < 0) got = 0;
            holder[got] = 0;
            vlog("singleton: busy holder=%d waited=%ds", atoi(holder), VDTD_LOCK_WAIT_SECONDS);
            close(fd);
            return -2;
        }
        sleep(1);
    }
    char pid[24];
    int length = snprintf(pid, sizeof(pid), "%d\n", getpid());
    if (ftruncate(fd, 0) == 0) (void)!pwrite(fd, pid, (size_t)length, 0);
    return fd;
}

#pragma mark - Engine

static void domain_evidence(void) {
    // In-process hints only. The launchd domain can only be read from outside
    // (launchctl print system/com.doimty.vedetted); never decided here.
    const char *service = getenv("XPC_SERVICE_NAME");
    vlog("domain: evidence ppid=%d xpc_service=%s result=unknown(non-authoritative)", getppid(),
         service && *service ? service : "-");
}

[[noreturn]] static void run_engine(VDTEngineDiagnosticState state, int32_t limitMB) {
    signal(SIGPIPE, SIG_IGN);
    @autoreleasepool {
        VDTEngineSetDiagnostic(state, limitMB);
        VDTEngineStart();
    }
    dispatch_main();
}

// Returns only when the lock is held. Busy or unusable: exit 0 and let
// launchd's ThrottleInterval retry; the engine never runs without the lock,
// since two engines would overwrite each other's restore journals.
static void take_singleton_or_exit(void) {
    int lock = acquire_singleton();
    if (lock == -2) exit(0);
    if (lock < 0) {
        vlog("singleton: unavailable engine=not-started");
        exit(0);
    }
}

#pragma mark - Worker

static int parent_watch_kq = -1;
static pid_t parent_watch_pid;
static void *watch_parent(void *unused) {
    (void)unused;
    for (;;) {
        struct kevent event;
        int n = kevent(parent_watch_kq, NULL, 0, &event, 1, NULL);
        if (n > 0 && event.filter == EVFILT_PROC && (event.fflags & NOTE_EXIT)) {
            vlog("worker: exit reason=parent-exited parent_pid=%d", parent_watch_pid);
            _exit(0);
        }
        if (n < 0 && errno != EINTR) {
            // Cannot watch any more: fall back to polling the parent pid.
            while (getppid() == parent_watch_pid) sleep(2);
            vlog("worker: exit reason=parent-exited parent_pid=%d via=poll", parent_watch_pid);
            _exit(0);
        }
    }
}

[[noreturn]] static void worker_main(const char *parentArg) {
    char *end = NULL;
    long expected = strtol(parentArg ? parentArg : "", &end, 10);
    vlog("start: pid=%d ppid=%d uid=%d euid=%d pgid=%d role=worker version=" VDTD_VERSION " time=%ld",
         getpid(), getppid(), getuid(), geteuid(), getpgrp(), (long)time(NULL));
    if (!end || *end || expected <= 1 || expected != getppid()) {
        vlog("worker: exit reason=parent-mismatch expected=%ld ppid=%d", expected, getppid());
        exit(0);
    }
    // iOS has no PDEATHSIG: watch the supervisor with kqueue EVFILT_PROC/NOTE_EXIT.
    int kq = kqueue();
    struct kevent change;
    EV_SET(&change, (uintptr_t)expected, EVFILT_PROC, EV_ADD | EV_ONESHOT, NOTE_EXIT, 0, NULL);
    if (kq < 0 || kevent(kq, &change, 1, NULL, 0, NULL) != 0 || getppid() != (pid_t)expected) {
        vlog("worker: exit reason=parent-gone errno=%d", errno);
        exit(0);
    }
    (void)fcntl(kq, F_SETFD, FD_CLOEXEC);
    // A dedicated thread blocks in kevent(); nothing else shares this kqueue.
    parent_watch_kq = kq;
    parent_watch_pid = (pid_t)expected;
    pthread_t thread;
    int threadError = pthread_create(&thread, NULL, watch_parent, NULL);
    if (threadError != 0) {
        vlog("worker: exit reason=watch-thread error=%d", threadError);
        exit(0);
    }
    pthread_detach(thread);

    if (getuid() != 0 || geteuid() != 0) {
        vlog("identity: uid=%d euid=%d root-required engine=disabled role=worker", getuid(), geteuid());
        exit(0);
    }
    int32_t activeMB = 0;
    LimitRoute route = self_check_limits(&activeMB);
    take_singleton_or_exit();
    VDTSelfLimitPair now;
    int error = 0;
    bool ok = get_limits(&now, &error);
    bool known = VDTSelfLimitPairKnown(ok, &now);
    VDTEngineDiagnosticState state = VDTEngineDiagnosticChildSupervisor;
    if (!known) {
        vlog("worker: ready pid=%d band=%d limits=unknown errno=%d singleton=acquired", getpid(), own_band(), error);
        state = VDTEngineDiagnosticLimitUnknown;
        activeMB = 0;
    } else {
        vlog("worker: ready pid=%d band=%d active=%d inactive=%d singleton=acquired", getpid(), own_band(),
             now.active, now.inactive);
        activeMB = lowest_tier(&now);
        if (VDTSelfLimitVerify(ok, &now, VDT_SELF_LIMIT_FLOOR_MB) != VDTSelfLimitVerified) {
            vlog("memlimit: route=failed role=worker active=%d inactive=%d engine=running-anyway", now.active, now.inactive);
            state = VDTEngineDiagnosticLowLimit;
        }
    }
    (void)route;
    run_engine(state, activeMB);
}

#pragma mark - Supervisor

static volatile sig_atomic_t supervisor_signal = 0;
static void supervisor_record_signal(int sig) { supervisor_signal = sig; }

// Exit the way the worker (or the forwarded signal) ended. A signal is
// re-raised with its default disposition so launchd sees the real cause.
[[noreturn]] static void reraise(int sig) {
    struct sigaction dfl;
    memset(&dfl, 0, sizeof(dfl));
    dfl.sa_handler = SIG_DFL;
    sigemptyset(&dfl.sa_mask);
    sigaction(sig, &dfl, NULL);
    sigset_t set;
    sigemptyset(&set);
    sigaddset(&set, sig);
    sigprocmask(SIG_UNBLOCK, &set, NULL);
    kill(getpid(), sig);
    _exit(128 + sig); // only reached for signals whose default is not fatal
}

// Undo supervise()'s signal setup when no worker runs: default dispositions
// first, then the old mask (a pending TERM then terminates as it should).
static void restore_supervisor_signals(const sigset_t *previous) {
    struct sigaction dfl;
    memset(&dfl, 0, sizeof(dfl));
    dfl.sa_handler = SIG_DFL;
    sigemptyset(&dfl.sa_mask);
    sigaction(SIGTERM, &dfl, NULL);
    sigaction(SIGINT, &dfl, NULL);
    sigaction(SIGHUP, &dfl, NULL);
    sigprocmask(SIG_SETMASK, previous, NULL);
}

// Returns only when the worker could not be started.
static void supervise(const char *self) {
    // Install handlers and block TERM/INT/HUP BEFORE spawning: a signal that
    // arrives in between stays pending and is forwarded by the loop below.
    sigset_t forward;
    sigemptyset(&forward);
    sigaddset(&forward, SIGTERM);
    sigaddset(&forward, SIGINT);
    sigaddset(&forward, SIGHUP);
    // Block first, then install the handlers: a signal can never run the
    // handler and be lost; it stays pending and is picked up below.
    sigset_t previous;
    sigprocmask(SIG_BLOCK, &forward, &previous);
    struct sigaction action;
    memset(&action, 0, sizeof(action));
    action.sa_handler = supervisor_record_signal;
    sigemptyset(&action.sa_mask);
    sigaction(SIGTERM, &action, NULL);
    sigaction(SIGINT, &action, NULL);
    sigaction(SIGHUP, &action, NULL);
    struct sigaction dfl;
    memset(&dfl, 0, sizeof(dfl));
    dfl.sa_handler = SIG_DFL;
    sigemptyset(&dfl.sa_mask);
    sigaction(SIGCHLD, &dfl, NULL); // never auto-reap the worker

    int kq = kqueue();
    if (kq < 0) {
        vlog("supervisor: route=failed step=kqueue errno=%d", errno);
        restore_supervisor_signals(&previous);
        return;
    }
    (void)fcntl(kq, F_SETFD, FD_CLOEXEC);
    struct kevent changes[3];
    EV_SET(&changes[0], SIGTERM, EVFILT_SIGNAL, EV_ADD, 0, 0, NULL);
    EV_SET(&changes[1], SIGINT, EVFILT_SIGNAL, EV_ADD, 0, 0, NULL);
    EV_SET(&changes[2], SIGHUP, EVFILT_SIGNAL, EV_ADD, 0, 0, NULL);
    kevent(kq, changes, 3, NULL, 0, NULL);

    char parent[24];
    snprintf(parent, sizeof(parent), "%d", getpid());
    char *const args[] = {(char *)self, (char *)VDTD_WORKER_FLAG, parent, NULL};
    posix_spawnattr_t attr;
    posix_spawnattr_init(&attr);
    sigset_t empty, defaults;
    sigemptyset(&empty);
    sigemptyset(&defaults);
    sigaddset(&defaults, SIGTERM);
    sigaddset(&defaults, SIGINT);
    sigaddset(&defaults, SIGHUP);
    sigaddset(&defaults, SIGCHLD);
    sigaddset(&defaults, SIGPIPE);
    posix_spawnattr_setsigmask(&attr, &empty);
    posix_spawnattr_setsigdefault(&attr, &defaults);
    // No process-group change: the worker stays in launchd's process group.
    posix_spawnattr_setflags(&attr, POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF);
    pid_t child = 0;
    int spawnError = posix_spawn(&child, self, NULL, &attr, args, environ);
    posix_spawnattr_destroy(&attr);
    if (spawnError != 0) {
        vlog("supervisor: route=failed step=spawn error=%d", spawnError);
        close(kq);
        restore_supervisor_signals(&previous);
        return;
    }
    vlog("supervisor: route=child parent_pid=%d child_pid=%d", getpid(), child);

    struct kevent watch;
    EV_SET(&watch, (uintptr_t)child, EVFILT_PROC, EV_ADD | EV_ONESHOT, NOTE_EXIT, 0, NULL);
    bool watching = kevent(kq, &watch, 1, NULL, 0, NULL) == 0;
    // ESRCH (already exited) or any other error: poll with WNOHANG instead.
    if (!watching) vlog("supervisor: watch errno=%d fallback=poll", errno);
    int received = 0;
    time_t killAt = 0;
    int status = 0;
    pid_t reaped = 0;
    // Signals that arrived before their EVFILT_SIGNAL filters existed are
    // still pending (blocked); forward them now.
    sigset_t pending;
    sigemptyset(&pending);
    sigpending(&pending);
    static const int forwarded[] = {SIGTERM, SIGINT, SIGHUP};
    for (int sig : forwarded) {
        if (!sigismember(&pending, sig) && supervisor_signal != sig) continue;
        received = sig;
        kill(child, sig);
        vlog("supervisor: forward signal=%d child_pid=%d early=yes", sig, child);
        if (!killAt && sig == SIGTERM) killAt = time(NULL) + VDTD_TERM_GRACE_SECONDS;
    }
    bool exited = false;
    // The worker is reaped only by this thread, and no signal is forwarded
    // after it was reaped, so a forwarded kill can never hit a recycled pid.
    while (!exited) {
        struct timespec timeout = {1, 0};
        struct kevent event;
        int n = kevent(kq, NULL, 0, &event, 1, (killAt || !watching) ? &timeout : NULL);
        if (n < 0 && errno != EINTR) {
            vlog("supervisor: kevent errno=%d", errno);
            watching = false; // degrade to polling below
            struct timespec pause = {1, 0};
            nanosleep(&pause, NULL);
        }
        if (n > 0 && event.filter == EVFILT_SIGNAL) {
            int sig = (int)event.ident;
            received = sig;
            kill(child, sig);
            vlog("supervisor: forward signal=%d child_pid=%d", sig, child);
            if (!killAt && sig == SIGTERM) killAt = time(NULL) + VDTD_TERM_GRACE_SECONDS;
        } else if (n > 0 && event.filter == EVFILT_PROC) {
            exited = true;
        }
        if (!watching && !exited) {
            pid_t r = waitpid(child, &status, WNOHANG);
            if (r == child) {
                reaped = child;
                exited = true;
            } else if (r < 0 && errno != EINTR) {
                reaped = -1;
                exited = true;
            }
        }
        if (killAt && !exited && time(NULL) >= killAt) {
            vlog("supervisor: escalate signal=9 child_pid=%d after=%ds", child, VDTD_TERM_GRACE_SECONDS);
            kill(child, SIGKILL);
            killAt = 0;
        }
    }
    if (reaped == 0) {
        do {
            reaped = waitpid(child, &status, 0);
        } while (reaped < 0 && errno == EINTR);
    }
    if (supervisor_signal && !received) received = supervisor_signal;
    if (reaped != child) {
        // Never read status unless waitpid returned the worker.
        vlog("supervisor: wait failed child_pid=%d rc=%d errno=%d", child, reaped, errno);
        if (received) reraise(received);
        _exit(70); // EX_SOFTWARE
    }
    if (WIFSIGNALED(status)) {
        vlog("supervisor: child exited signal=%d child_pid=%d", WTERMSIG(status), child);
    } else {
        vlog("supervisor: child exited status=%d child_pid=%d", WIFEXITED(status) ? WEXITSTATUS(status) : -1, child);
    }
    // No internal restart: launchd's KeepAlive/ThrottleInterval decide.
    if (received) reraise(received);
    if (WIFSIGNALED(status)) reraise(WTERMSIG(status));
    _exit(WIFEXITED(status) ? WEXITSTATUS(status) : 70);
}

#pragma mark - main

int main(int argc, char *argv[]) {
    if (argc == 3 && strcmp(argv[1], VDTD_WORKER_FLAG) == 0) worker_main(argv[2]);
    vlog("start: pid=%d ppid=%d uid=%d euid=%d pgid=%d role=daemon version=" VDTD_VERSION " time=%ld",
         getpid(), getppid(), getuid(), geteuid(), getpgrp(), (long)time(NULL));
    domain_evidence();
    if (getuid() != 0 || geteuid() != 0) {
        // Diagnostics-only resident mode: no engine, no exit loop. The
        // settings page shows "needs root" from the diagnostic notification.
        vlog("identity: uid=%d euid=%d root-required engine=disabled", getuid(), geteuid());
        signal(SIGPIPE, SIG_IGN);
        static dispatch_source_t timer;
        timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));
        dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, 0),
                                  (uint64_t)VDT_ENGINE_HEARTBEAT_SECONDS * NSEC_PER_SEC, 5 * NSEC_PER_SEC);
        dispatch_source_set_event_handler(timer, ^{
            VDTEnginePublishDiagnostic(VDTEngineDiagnosticNeedsRoot, 0);
        });
        dispatch_resume(timer);
        dispatch_main();
    }
    int32_t activeMB = 0;
    LimitRoute route = self_check_limits(&activeMB);
    if (route == RouteExisting || route == RouteRaised) {
        take_singleton_or_exit();
        run_engine(VDTEngineDiagnosticRunning, activeMB);
    }
    // Second path: the supervised worker (the only method proven on device,
    // sh -c '... & wait'). supervise() returns only if the worker never started.
    char self[PROC_PIDPATHINFO_MAXSIZE] = {0};
    if (proc_pidpath(getpid(), self, sizeof(self)) > 0) {
        supervise(self);
    } else {
        vlog("supervisor: route=failed step=pidpath errno=%d", errno);
    }
    // Both paths failed: run the engine anyway and say so.
    take_singleton_or_exit();
    if (route == RouteUnknown) {
        vlog("memlimit: route=failed engine=running-anyway limits=unknown");
        run_engine(VDTEngineDiagnosticLimitUnknown, 0);
    }
    vlog("memlimit: route=failed engine=running-anyway lowest=%d jetsam=possible", activeMB);
    run_engine(VDTEngineDiagnosticLowLimit, activeMB);
}
