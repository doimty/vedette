// Copyright (c) 2026 Vedette contributors. SPDX-License-Identifier: GPL-3.0-only
#pragma once
#import "VDTCheckResultModel.h"
// Immutable UI identity: identifier, numeric type, optional verified host.
// niceAnswered reports a newer matching load from the same read used for display.
NSArray<NSDictionary *> *VDTReadCheckResultModels(NSDictionary *context, BOOL nicePending,
    BOOL *niceAnswered, VDTCheckLocalizer localize);
