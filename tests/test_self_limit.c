// Host unit tests for vedetted's memory-limit self-check decisions
// (VDTSelfLimit.c). No syscalls: main.mm feeds GET/SET results in.
#include "VDTSelfLimit.h"
#include <assert.h>
#include <stdio.h>

#define F VDT_MEMLIMIT_ATTR_FATAL
static VDTSelfLimitPair P(int32_t a, uint32_t aa, int32_t i, uint32_t ia) { VDTSelfLimitPair p = {a, aa, i, ia}; return p; }

int main(void) {
    VDTSelfLimitPair raise, before;
    // launchd's daemon default (6/6 fatal): both tiers raised, attrs kept.
    before = P(6, F, 6, F);
    assert(VDTSelfLimitDecide(true, &before, 64, 512, &raise) == VDTSelfLimitRaise);
    assert(raise.active == 512 && raise.inactive == 512 && raise.activeAttrs == F && raise.inactiveAttrs == F);
    // GET failed: unknown, never a write, even if the buffer holds zeros.
    before = P(0, 0, 0, 0);
    raise = P(-7, 9, -7, 9);
    assert(VDTSelfLimitDecide(false, &before, 64, 512, &raise) == VDTSelfLimitUnknown);
    assert(raise.active == -7); // untouched
    // GET "succeeded" but values <= 0: unknown (GET 8 converts -1 itself).
    before = P(0, F, 6, F);
    assert(VDTSelfLimitDecide(true, &before, 64, 512, &raise) == VDTSelfLimitUnknown);
    before = P(-1, F, -1, F);
    assert(VDTSelfLimitDecide(true, &before, 64, 512, &raise) == VDTSelfLimitUnknown);
    // Unknown attribute bits: unknown, never written back.
    before = P(6, 0x4, 6, F);
    assert(VDTSelfLimitDecide(true, &before, 64, 512, &raise) == VDTSelfLimitUnknown);
    // Already high (both >= floor): nothing written; a 1024 MB limit is never lowered.
    before = P(1024, 0, 2048, F);
    raise = P(1, 1, 1, 1);
    assert(VDTSelfLimitDecide(true, &before, 64, 512, &raise) == VDTSelfLimitExisting);
    assert(raise.active == 1);
    before = P(64, F, 64, F);
    assert(VDTSelfLimitDecide(true, &before, 64, 512, &raise) == VDTSelfLimitExisting);
    // Only inactive low: raise inactive only; active value and soft attr kept.
    before = P(1024, 0, 6, F);
    assert(VDTSelfLimitDecide(true, &before, 64, 512, &raise) == VDTSelfLimitRaise);
    assert(raise.active == 1024 && raise.activeAttrs == 0 && raise.inactive == 512 && raise.inactiveAttrs == F);
    // Only active low with soft attr: soft attr preserved on the raised tier.
    before = P(6, 0, 700, F);
    assert(VDTSelfLimitDecide(true, &before, 64, 512, &raise) == VDTSelfLimitRaise);
    assert(raise.active == 512 && raise.activeAttrs == 0 && raise.inactive == 700 && raise.inactiveAttrs == F);
    // Bad parameters fail closed.
    before = P(6, F, 6, F);
    assert(VDTSelfLimitDecide(true, &before, 0, 512, &raise) == VDTSelfLimitUnknown);
    assert(VDTSelfLimitDecide(true, &before, 64, 32, &raise) == VDTSelfLimitUnknown);
    assert(VDTSelfLimitDecide(true, NULL, 64, 512, &raise) == VDTSelfLimitUnknown);
    assert(VDTSelfLimitDecide(true, &before, 64, 512, NULL) == VDTSelfLimitUnknown);

    // Verification checks both tiers; failed readback is not success.
    VDTSelfLimitPair after = P(512, F, 512, F);
    assert(VDTSelfLimitVerify(true, &after, 64) == VDTSelfLimitVerified);
    assert(VDTSelfLimitVerify(false, &after, 64) == VDTSelfLimitVerifyUnknown);
    after = P(0, 0, 0, 0);
    assert(VDTSelfLimitVerify(true, &after, 64) == VDTSelfLimitVerifyUnknown);
    // SET returned 0 but the readback disagrees: inactive still 6 MB.
    after = P(512, F, 6, F);
    assert(VDTSelfLimitVerify(true, &after, 64) == VDTSelfLimitStillLow);
    after = P(6, F, 512, F);
    assert(VDTSelfLimitVerify(true, &after, 64) == VDTSelfLimitStillLow);
    after = P(6, F, 6, F);
    assert(VDTSelfLimitVerify(true, &after, 64) == VDTSelfLimitStillLow);
    // Kernel clamped but above floor: verified (the log records exact=no).
    after = P(300, F, 300, F);
    assert(VDTSelfLimitVerify(true, &after, 64) == VDTSelfLimitVerified);
    assert(VDTSelfLimitVerify(true, NULL, 64) == VDTSelfLimitVerifyUnknown);
    assert(!VDTSelfLimitPairKnown(true, NULL));
    puts("self-limit: all cases passed");
    return 0;
}
