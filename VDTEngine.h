// Copyright (c) 2026 Vedette contributors. SPDX-License-Identifier: GPL-3.0-only
#pragma once
#import <Foundation/Foundation.h>

// Policy engine hosted by the root launch daemon vedetted (1.2.0+). It owns the
// prefs snapshot, the CPU/nice/memory/jetsam pipelines, their journals and
// receipts. runningboardd only forwards process state changes to it.

// Published by vedetted on every drift tick: notify state = UNIX time (seconds).
#define VDT_ENGINE_HEARTBEAT_NN "com.doimty.vedette.engine-heartbeat"
// Posted by the runningboardd forwarder; notify state = pid whose RunningBoard
// state was just applied (foreground/background, jetsam band, memlimit).
#define VDT_PROCESS_STATE_NN "com.doimty.vedette.process-state"
// Posted once by the forwarder when it loads into a (re)started runningboardd.
#define VDT_FORWARDER_READY_NN "com.doimty.vedette.forwarder-ready"

// A heartbeat older than this means the engine is not running.
#define VDT_ENGINE_HEARTBEAT_STALE_SECONDS 90

#ifdef __cplusplus
extern "C" {
#endif
// Registers every notification observer and timer and loads the prefs.
// Call once from vedetted's main(); everything then runs on the engine queue.
void VDTEngineStart(void);
#ifdef __cplusplus
}
#endif
