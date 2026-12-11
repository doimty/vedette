// Copyright (c) 2026 Vedette contributors. SPDX-License-Identifier: GPL-3.0-only
#pragma once
#import <UIKit/UIKit.h>
#import <Preferences/PSSpecifier.h>

// Root page colophon, attached to the last group through footerCellClass.
// "Vedette <version> · GPLv3 · by doimty" (long press copies diagnostics)
// and the links Repository · Developer. No source-code link.
@interface VDTColophonView : UIView
- (instancetype)initWithSpecifier:(PSSpecifier *)specifier;
- (CGFloat)preferredHeightForWidth:(CGFloat)width;
- (CGFloat)preferredHeightForWidth:(CGFloat)width inTableView:(UITableView *)tableView;
@end
