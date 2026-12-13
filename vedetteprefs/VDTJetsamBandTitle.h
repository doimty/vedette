// Copyright (c) 2026 Vedette contributors. SPDX-License-Identifier: GPL-3.0-only
#pragma once
#import <Foundation/Foundation.h>
#include "../VDTJetsamPolicy.h"

static inline NSString *VDTJetsamBandTitleKey(VDTJetsamNamedBand name) {
    switch (name) {
        case VDTJetsamNamedIdle: return @"Idle band";
        case VDTJetsamNamedBackground: return @"Background band";
        case VDTJetsamNamedMail: return @"Mail band";
        case VDTJetsamNamedPhone: return @"Phone band";
        case VDTJetsamNamedUISupport: return @"UI support band";
        case VDTJetsamNamedForegroundSupport: return @"Foreground support band";
        case VDTJetsamNamedForeground: return @"Foreground band";
        case VDTJetsamNamedAudioAndAccessory: return @"Audio and accessory band";
        case VDTJetsamNamedConductor: return @"Conductor band";
        case VDTJetsamNamedDriverApple: return @"Apple driver band";
        case VDTJetsamNamedHome: return @"Home band";
        case VDTJetsamNamedExecutive: return @"Executive band";
        case VDTJetsamNamedImportant: return @"Important band";
        case VDTJetsamNamedCritical: return @"Critical band";
        case VDTJetsamNamedMaximum: return @"Maximum band";
        default: return nil;
    }
}
