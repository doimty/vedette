// Copyright (c) 2026 Vedette contributors. SPDX-License-Identifier: GPL-3.0-only
// vedetted: root launch daemon hosting the Vedette policy engine (1.2.0+).
// launchd keeps it alive (KeepAlive/RunAtLoad); all state is journaled, so a
// restart resumes from disk. It never needs runningboardd to be injected.
#import <Foundation/Foundation.h>
#import "../VDTEngine.h"
#include <signal.h>
#include <stdio.h>
#include <unistd.h>

int main(int argc, char *argv[]) {
    (void)argc; (void)argv;
    @autoreleasepool {
        if (geteuid() != 0) {
            fputs("vedetted: must run as root (launchd job com.doimty.vedetted)\n", stderr);
            return 78; // EX_CONFIG: launchd throttles instead of spinning
        }
        signal(SIGPIPE, SIG_IGN);
        VDTEngineStart();
    }
    dispatch_main();
}
