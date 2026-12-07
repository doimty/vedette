// Executes the production backoff helper. No kernel or Foundation.
#include "VDTNiceAttempt.h"
#include <assert.h>
#include <stdio.h>
int main(void) {
    VDTNiceAttempt s = {0};
    assert(VDTNiceAttemptAllowed(s, 10));
    assert(!VDTNiceAttemptAllowed(s, -1) && !VDTNiceAttemptAllowed(s, NAN));
    s = VDTNiceAttemptFinished(s, 10, VDTNiceWriteFailed, EAGAIN);
    assert(s.count == 1 && s.pending && s.due == 10.5);
    assert(!VDTNiceAttemptAllowed(s, 10.49) && VDTNiceAttemptAllowed(s, 10.5));
    s = VDTNiceAttemptFinished(s, 10.5, VDTNiceReadFailed, EIO);
    assert(s.count == 2 && s.pending && s.due == 11.5);
    s = VDTNiceAttemptFinished(s, 11.5, VDTNiceIdentityUnavailable, 0);
    assert(s.count == 3 && s.pending && s.due == 13.5);
    // The old three-attempt cap is gone: keep backing off, capped at 60s.
    double now = 13.5, previous = 2;
    for (unsigned i = 0; i < 200; ++i) {
        s = VDTNiceAttemptFinished(s, now, VDTNiceVerifyFailed, 0);
        double delay = s.due - now;
        assert(s.pending && delay >= previous && delay <= 60.0);
        assert(!VDTNiceAttemptAllowed(s, now + delay - 0.01) && VDTNiceAttemptAllowed(s, now + delay));
        previous = delay; now = s.due;
    }
    assert(s.due - now == 0 || previous == 60.0);
    assert(VDTNiceBackoffDelay(1) == 0.5 && VDTNiceBackoffDelay(4) == 4.0 &&
           VDTNiceBackoffDelay(8) == 60.0 && VDTNiceBackoffDelay(64) == 60.0);
    // Conflict and permission errors back off too; nothing is permanent.
    s = VDTNiceAttemptFinished((VDTNiceAttempt){0}, 10, VDTNiceConflict, 0);
    assert(s.pending && s.due == 10.5);
    int denied[] = {EPERM, EACCES, EINVAL, ENOTSUP, E2BIG, EFBIG};
    for (unsigned i = 0; i < sizeof(denied)/sizeof(*denied); ++i) {
        s = VDTNiceAttemptFinished((VDTNiceAttempt){0}, 10, VDTNiceWriteFailed, denied[i]);
        assert(s.pending && VDTNiceAttemptAllowed(s, 10.5));
    }
    VDTNiceOutcome terminal[] = {VDTNiceApplied, VDTNiceRestored, VDTNiceGone,
        VDTNiceInvalid, VDTNiceUnmanaged};
    for (unsigned i = 0; i < sizeof(terminal)/sizeof(*terminal); ++i) {
        s = VDTNiceAttemptFinished((VDTNiceAttempt){0}, 10, terminal[i], EAGAIN);
        assert(!s.pending && !VDTNiceAttemptAllowed(s, 10000));
    }
    s = VDTNiceAttemptFinished((VDTNiceAttempt){0}, 10, VDTNiceStoreFailed, EIO);
    assert(s.pending);
    s = VDTNiceAttemptFinished(s, 10.5, VDTNiceApplied, 0);
    assert(!s.pending && !VDTNiceAttemptAllowed(s, 10000));
    puts("PASS production attempt policy: deadline, exponential backoff capped at 60s, no permanent give-up, reset/success");
    return 0;
}
