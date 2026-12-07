// Copyright (c) 2026 Vedette contributors. SPDX-License-Identifier: GPL-3.0-only
#include "VDTSelfLimit.h"
#include <stddef.h>

_Static_assert(sizeof(VDTSelfLimitPair) == 16, "memlimit properties ABI");
_Static_assert(offsetof(VDTSelfLimitPair, inactive) == 8, "memlimit field order");

bool VDTSelfLimitPairKnown(bool getOK, const VDTSelfLimitPair *pair) {
    if (!getOK || !pair) return false;
    if (pair->active <= 0 || pair->inactive <= 0) return false;
    if ((pair->activeAttrs & ~VDT_MEMLIMIT_ATTR_FATAL) || (pair->inactiveAttrs & ~VDT_MEMLIMIT_ATTR_FATAL)) return false;
    return true;
}

VDTSelfLimitAction VDTSelfLimitDecide(bool getOK, const VDTSelfLimitPair *before,
                                      int32_t floorMB, int32_t targetMB, VDTSelfLimitPair *raise) {
    if (floorMB <= 0 || targetMB < floorMB || !VDTSelfLimitPairKnown(getOK, before)) return VDTSelfLimitUnknown;
    bool activeLow = before->active < floorMB, inactiveLow = before->inactive < floorMB;
    if (!activeLow && !inactiveLow) return VDTSelfLimitExisting;
    if (!raise) return VDTSelfLimitUnknown;
    VDTSelfLimitPair next = *before; // attributes of both tiers preserved
    if (activeLow) next.active = targetMB;
    if (inactiveLow) next.inactive = targetMB;
    *raise = next;
    return VDTSelfLimitRaise;
}

VDTSelfLimitVerdict VDTSelfLimitVerify(bool getOK, const VDTSelfLimitPair *after, int32_t floorMB) {
    if (floorMB <= 0 || !VDTSelfLimitPairKnown(getOK, after)) return VDTSelfLimitVerifyUnknown;
    return (after->active >= floorMB && after->inactive >= floorMB) ? VDTSelfLimitVerified : VDTSelfLimitStillLow;
}
