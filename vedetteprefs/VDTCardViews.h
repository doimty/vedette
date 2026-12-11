// Copyright (c) 2026 Vedette contributors. SPDX-License-Identifier: GPL-3.0-only
// Card, grouped-row and page backdrop views. Everything is local to the
// Vedette controllers: no appearance proxies, no navigation bar subviews and
// no content configurations on Preferences cells.
#pragma once
#import <UIKit/UIKit.h>
#import "VDTTheme.h"

// Cells that draw their own card (hero, process header, summary) adopt this
// marker; the grouped-row styling leaves them untouched.
@protocol VDTSelfStyledCell <NSObject>
@end

typedef NS_ENUM(NSInteger, VDTGroupPosition) {
    VDTGroupSingle,
    VDTGroupFirst,
    VDTGroupMiddle,
    VDTGroupLast
};

// Backdrop for a row inside a grouped card. Fill and hairline share one
// arc-only path; rows inside a group draw no edge between each other.
@interface VDTGroupCardBackground : UIView
@property (nonatomic) VDTGroupPosition position;
@property (nonatomic) BOOL pressed;
@end

// Free-standing card (hero, check summary): vertical gradient fill, a
// top-bright/bottom-dim hairline and an optional clipped glow spot.
@interface VDTCardView : UIView
@property (nonatomic) CGFloat cornerRadius;
@property (nonatomic, strong) UIColor *fillTop;
@property (nonatomic, strong) UIColor *fillBottom;
@property (nonatomic) BOOL showsSpot;
@end

// Static page background: three-stop diagonal gradient and two glows.
@interface VDTBackdropView : UIView
@end

#ifdef __cplusplus
extern "C" {
#endif
void VDTStyleGroupedCell(UITableViewCell *cell, UITableView *table, NSIndexPath *indexPath);
// After rows are inserted or removed, recompute first/last rounding for every
// visible cell (their cellForRow is not called again).
void VDTRefreshGroupCards(UITableView *table);
void VDTStyleSectionHeaderView(UIView *view);
void VDTStyleSectionFooterView(UIView *view);
void VDTStyleSearchBar(UISearchBar *searchBar);
#ifdef __cplusplus
}
#endif

// Shared per-controller table hooks: style section captions and footers. CLS is the
// implementing class, used to ask whether its superclass implements a hook.
#define VDT_STYLED_TABLE_HOOKS(CLS) \
- (void)tableView:(UITableView *)tableView willDisplayHeaderView:(UIView *)view forSection:(NSInteger)section { \
    if ([[CLS superclass] instancesRespondToSelector:_cmd]) [super tableView:tableView willDisplayHeaderView:view forSection:section]; \
    VDTStyleSectionHeaderView(view); \
} \
- (void)tableView:(UITableView *)tableView willDisplayFooterView:(UIView *)view forSection:(NSInteger)section { \
    if ([[CLS superclass] instancesRespondToSelector:_cmd]) [super tableView:tableView willDisplayFooterView:view forSection:section]; \
    VDTStyleSectionFooterView(view); \
} \
/* UIKit applies its own inset-grouped background after cellForRow on the */ \
/* first pass; style again here so cards are round before any scrolling. */ \
- (void)tableView:(UITableView *)tableView willDisplayCell:(UITableViewCell *)cell forRowAtIndexPath:(NSIndexPath *)indexPath { \
    if ([[CLS superclass] instancesRespondToSelector:_cmd]) [super tableView:tableView willDisplayCell:cell forRowAtIndexPath:indexPath]; \
    VDTStyleGroupedCell(cell, tableView, indexPath); \
}
