// Copyright (c) 2026 Vedette contributors. SPDX-License-Identifier: GPL-3.0-only
#pragma once
#import <UIKit/UIKit.h>
#import "VDTTheme.h"

// Status pill: tone wash background, darkened tone text and an optional
// glowing dot. Busy shows a small spinner in the dot's place without
// changing the pill's width.
@interface VDTChipView : UIView
- (instancetype)initWithLarge:(BOOL)large;
- (void)setText:(NSString *)text tone:(VDTTone)tone dot:(BOOL)dot busy:(BOOL)busy;
@property (nonatomic, readonly, copy) NSString *text;
@end

#ifdef __cplusplus
extern "C" {
#endif
// Trailing chip + chevron for list rows, installed as the cell's accessory
// view. An empty text restores the plain disclosure accessory.
void VDTApplyChipAccessory(UITableViewCell *cell, NSString *text, VDTTone tone, BOOL chevron);
// The same accessory as a bare chevron, for rows that show no chip.
UIImage *VDTChevronImage(void);
#ifdef __cplusplus
}
#endif
