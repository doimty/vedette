// Copyright (c) 2026 Vedette contributors. SPDX-License-Identifier: GPL-3.0-only
// vedetted's own memory-limit self-check (1.2.0). Pure decision logic, no
// syscalls: main.mm performs GET 8 / SET 7 / GET 8 and feeds the results here,
// so the decisions are unit-tested on the host (tests/test_self_limit.c).
#pragma once
#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// memorystatus_control commands (kern_memorystatus.h, iOS 15).
#define VDT_MEMORYSTATUS_CMD_GET_PRIORITY_LIST 1
#define VDT_MEMORYSTATUS_CMD_SET_MEMLIMIT_PROPERTIES 7
#define VDT_MEMORYSTATUS_CMD_GET_MEMLIMIT_PROPERTIES 8
#define VDT_MEMLIMIT_ATTR_FATAL 0x1u

// launchd gives daemon-category jobs 6 MB (active and inactive). The engine
// needs far more; a tier below the floor is raised to the target.
#define VDT_SELF_LIMIT_FLOOR_MB 64
#define VDT_SELF_LIMIT_TARGET_MB 512

// Byte-compatible with memorystatus_memlimit_properties_t (16 bytes).
typedef struct {
    int32_t active;
    uint32_t activeAttrs;
    int32_t inactive;
    uint32_t inactiveAttrs;
} VDTSelfLimitPair;

typedef enum {
    VDTSelfLimitExisting = 0, // both tiers already >= floor: write nothing
    VDTSelfLimitRaise = 1,    // *raise holds the SET 7 payload
    VDTSelfLimitUnknown = 2,  // GET failed or returned values we cannot trust
} VDTSelfLimitAction;

typedef enum {
    VDTSelfLimitVerified = 0, // readback succeeded and both tiers >= floor
    VDTSelfLimitStillLow = 1, // readback succeeded but a tier is below floor
    VDTSelfLimitVerifyUnknown = 2, // readback failed / non-positive: NOT success
} VDTSelfLimitVerdict;

// A readback is usable only when GET returned 0 and both values are positive
// (GET 8 converts the -1 sentinel to the system-wide limit, so <= 0 means the
// call did not report a limit) and no attribute bit other than FATAL is set.
bool VDTSelfLimitPairKnown(bool getOK, const VDTSelfLimitPair *pair);

// Decide what to write after the "before" GET 8. Only tiers below floorMB are
// raised to targetMB; their attribute bits are kept, and the other tier's
// value and attributes are copied back verbatim (SET 7 always writes both).
VDTSelfLimitAction VDTSelfLimitDecide(bool getOK, const VDTSelfLimitPair *before,
                                      int32_t floorMB, int32_t targetMB, VDTSelfLimitPair *raise);

// Judge the "after" GET 8. Both tiers are checked; a failed readback is
// VerifyUnknown, never success.
VDTSelfLimitVerdict VDTSelfLimitVerify(bool getOK, const VDTSelfLimitPair *after, int32_t floorMB);

#ifdef __cplusplus
}
#endif
