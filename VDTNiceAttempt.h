// Copyright (c) 2026 Vedette contributors. SPDX-License-Identifier: GPL-3.0-only
#ifndef VDT_NICE_ATTEMPT_H
#define VDT_NICE_ATTEMPT_H
#include "VDTNicePolicy.h"
#include <errno.h>
#include <math.h>

// Exponential backoff per instance/action and configuration generation:
// 0.5s, 1s, 2s, 4s ... capped at VDT_NICE_BACKOFF_CAP. A failed instance is
// retried until it exits (Gone) or the rule changes (reload resets the state);
// there is no permanent give-up. Deadlines use monotonic uptime, not wall time.
typedef struct {
    unsigned count;
    bool pending;
    double due;
} VDTNiceAttempt;
// Saturating counter only; the delay is already capped long before this.
enum { VDTNiceAttemptCountCeiling = 64 };
#define VDT_NICE_BACKOFF_INITIAL 0.5
#define VDT_NICE_BACKOFF_CAP 60.0

static inline double VDTNiceBackoffDelay(unsigned count) {
    double delay = VDT_NICE_BACKOFF_INITIAL;
    for (unsigned step = 1; step < count && delay < VDT_NICE_BACKOFF_CAP; ++step) delay *= 2;
    return delay < VDT_NICE_BACKOFF_CAP ? delay : VDT_NICE_BACKOFF_CAP;
}
static inline bool VDTNiceAttemptAllowed(VDTNiceAttempt state, double now) {
    return isfinite(now) && now >= 0 &&
        (state.count == 0 || (state.pending && now >= state.due));
}
static inline bool VDTNiceFailureIsRetryable(VDTNiceOutcome outcome, int error) {
    (void)error; // Permission/transient errors alike back off; none is final.
    switch (outcome) {
        case VDTNiceIdentityUnavailable:
        case VDTNiceReadFailed:
        case VDTNiceWriteFailed:
        case VDTNiceVerifyFailed:
        case VDTNiceStoreFailed:
        case VDTNiceConflict:
            return true;
        default:
            // Applied/Restored/Unmanaged settle; Gone ends the instance;
            // Invalid input never becomes valid by waiting.
            return false;
    }
}
static inline VDTNiceAttempt VDTNiceAttemptFinished(VDTNiceAttempt state, double now,
                                                   VDTNiceOutcome outcome, int error) {
    if (state.count < VDTNiceAttemptCountCeiling) ++state.count;
    state.pending = VDTNiceFailureIsRetryable(outcome, error);
    state.due = state.pending ? now + VDTNiceBackoffDelay(state.count) : 0;
    return state;
}
#endif
