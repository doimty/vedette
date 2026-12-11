// Copyright (c) 2026 Vedette contributors. SPDX-License-Identifier: GPL-3.0-only
// Per-page navigation chrome. Only the page's own navigationItem is changed:
// transparent at the scroll edge, ultra-thin material once scrolled, and a
// small title that fades in after the page header has scrolled away.
#pragma once
#import <UIKit/UIKit.h>

@interface VDTNavChrome : NSObject
- (instancetype)initWithController:(UIViewController *)controller title:(NSString *)title;
- (void)setTitle:(NSString *)title;
// headerMaxY: maxY of the header row in table coordinates; < 0 shows the title.
- (void)updateWithScrollView:(UIScrollView *)scrollView headerMaxY:(CGFloat)headerMaxY;
@end

// Round 36 pt navigation button inside a 44 × 44 pt hit target.
@interface VDTCircleButton : UIButton
+ (UIBarButtonItem *)barItemWithSymbol:(NSString *)symbol accessibilityLabel:(NSString *)label
    target:(id)target action:(SEL)action;
@end
