// Copyright (c) 2026 Vedette contributors. SPDX-License-Identifier: GPL-3.0-only
#pragma once
#import <Foundation/Foundation.h>

// Policy engine hosted by the root launch daemon vedetted (1.2.0+). It owns the
// prefs snapshot, the CPU/nice/memory/jetsam pipelines, their journals and
// receipts. runningboardd only forwards process state changes to it.

// Published by vedetted's own 30 s heartbeat timer (independent of the drift
// interval): notify state = UNIX time (seconds). A pure timestamp; status bits
// never ride on it (see VDT_ENGINE_DIAGNOSTIC_NN).
#define VDT_ENGINE_HEARTBEAT_NN "com.doimty.vedette.engine-heartbeat"
#define VDT_ENGINE_HEARTBEAT_SECONDS 30
// Posted by the runningboardd forwarder; notify state = pid whose RunningBoard
// state was just applied (foreground/background, jetsam band, memlimit).
#define VDT_PROCESS_STATE_NN "com.doimty.vedette.process-state"
// Posted once by the forwarder when it loads into a (re)started runningboardd.
#define VDT_FORWARDER_READY_NN "com.doimty.vedette.forwarder-ready"

// A heartbeat older than this means the engine is not running.
#define VDT_ENGINE_HEARTBEAT_STALE_SECONDS 90

// Startup diagnostic published by vedetted (main/worker), refreshed with every
// heartbeat (and every 30 s in the root-required diagnostic mode, where no
// heartbeat exists). notify state layout (uint64):
//   bits  0-31 UNIX time (seconds, low 32 bits) of the last publication
//   bits 32-47 euid (clamped to 0xFFFF)
//   bits 48-51 state (VDTEngineDiagnosticState)
//   bits 52-59 lowest memory-limit tier in MB as last read back, clamped to 255;
//              0 = unknown. Only meaningful for the low-limit state.
//   bits 60-63 layout version (1)
#define VDT_ENGINE_DIAGNOSTIC_NN "com.doimty.vedette.engine-diagnostic.v1"
#define VDT_ENGINE_DIAGNOSTIC_VERSION 1u
typedef enum {
    VDTEngineDiagnosticNone = 0,
    VDTEngineDiagnosticRunning = 1,         // limits verified (raised or already high)
    VDTEngineDiagnosticChildSupervisor = 2, // engine runs in the supervised worker
    VDTEngineDiagnosticLowLimit = 3,        // engine runs, but a tier is still below the floor
    VDTEngineDiagnosticLimitUnknown = 4,    // engine runs, limit readback failed
    VDTEngineDiagnosticNeedsRoot = 5,       // uid/euid != 0: diagnostics only, engine disabled
} VDTEngineDiagnosticState;

static inline uint64_t VDTEngineDiagnosticEncode(uint32_t now, uint32_t euid, uint32_t state, int32_t limitMB) {
    uint64_t mb = limitMB <= 0 ? 0 : limitMB > 255 ? 255 : (uint64_t)limitMB;
    uint64_t uid = euid > 0xFFFF ? 0xFFFF : euid;
    return (uint64_t)now | (uid << 32) | ((uint64_t)(state & 0xF) << 48) | (mb << 52) |
        ((uint64_t)VDT_ENGINE_DIAGNOSTIC_VERSION << 60);
}
static inline uint32_t VDTEngineDiagnosticTime(uint64_t v) { return (uint32_t)(v & 0xFFFFFFFFu); }
static inline uint32_t VDTEngineDiagnosticEuid(uint64_t v) { return (uint32_t)((v >> 32) & 0xFFFF); }
static inline uint32_t VDTEngineDiagnosticStateOf(uint64_t v) { return (uint32_t)((v >> 48) & 0xF); }
static inline uint32_t VDTEngineDiagnosticLimitMB(uint64_t v) { return (uint32_t)((v >> 52) & 0xFF); }
static inline uint32_t VDTEngineDiagnosticVersion(uint64_t v) { return (uint32_t)(v >> 60); }

#ifdef __cplusplus
extern "C" {
#endif
// Registers every notification observer and timer and loads the prefs.
// Call once from vedetted's main(); everything then runs on the engine queue.
void VDTEngineStart(void);
// Diagnostic state the heartbeat timer republishes (see layout above). Safe to
// call before or after VDTEngineStart; limitMB <= 0 means unknown.
void VDTEngineSetDiagnostic(VDTEngineDiagnosticState state, int32_t limitMB);
// Publishes one diagnostic value now (also used without the engine, in the
// root-required diagnostic mode).
void VDTEnginePublishDiagnostic(VDTEngineDiagnosticState state, int32_t limitMB);
#ifdef __cplusplus
}
#endif
