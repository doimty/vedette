// Copyright (c) 2026 Vedette contributors. SPDX-License-Identifier: GPL-3.0-only
#import "VDTCardViews.h"
#import <QuartzCore/QuartzCore.h>

@protocol VDTSpecifierCarrier <NSObject>
- (id)specifier;
- (id)propertyForKey:(NSString *)key;
@end

// Arc-only rounded path (CGPathAddArcToPoint), so the fill and the hairline
// follow exactly the same curve. An open path skips the inner edges between
// adjacent rows of one group.
static CGPathRef VDTCardPath(CGRect rect, CGFloat radius, BOOL top, BOOL bottom, BOOL closed) {
    CGMutablePathRef path = CGPathCreateMutable();
    CGFloat minX = CGRectGetMinX(rect), maxX = CGRectGetMaxX(rect);
    CGFloat minY = CGRectGetMinY(rect), maxY = CGRectGetMaxY(rect);
    CGPathMoveToPoint(path, NULL, minX, maxY - (bottom ? radius : 0));
    CGPathAddLineToPoint(path, NULL, minX, minY + (top ? radius : 0));
    if (top) {
        CGPathAddArcToPoint(path, NULL, minX, minY, maxX, minY, radius);
        CGPathAddArcToPoint(path, NULL, maxX, minY, maxX, maxY, radius);
    } else if (closed) {
        CGPathAddLineToPoint(path, NULL, maxX, minY);
    } else {
        CGPathMoveToPoint(path, NULL, maxX, minY);
    }
    CGPathAddLineToPoint(path, NULL, maxX, maxY - (bottom ? radius : 0));
    if (bottom) {
        CGPathAddArcToPoint(path, NULL, maxX, maxY, minX, maxY, radius);
        CGPathAddArcToPoint(path, NULL, minX, maxY, minX, minY, radius);
    } else if (closed) {
        CGPathAddLineToPoint(path, NULL, minX, maxY);
    }
    if (closed) CGPathCloseSubpath(path);
    return path;
}

@implementation VDTGroupCardBackground {
    UIVisualEffectView *_blur;
    CAShapeLayer *_blurMask;
    CAShapeLayer *_fill;
    CAShapeLayer *_edge;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.userInteractionEnabled = NO;
    self.backgroundColor = UIColor.clearColor;
    // Frosted glass under the tinted fill; masked to the same card path.
    _blur = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemUltraThinMaterial]];
    _blur.userInteractionEnabled = NO;
    _blurMask = [CAShapeLayer layer];
    _blur.layer.mask = _blurMask;
    [self addSubview:_blur];
    _fill = [CAShapeLayer layer];
    _edge = [CAShapeLayer layer];
    _edge.fillColor = nil;
    [self.layer addSublayer:_fill];
    [self.layer addSublayer:_edge];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(accessibilityChanged:)
        name:UIAccessibilityReduceTransparencyStatusDidChangeNotification object:nil];
    return self;
}

- (void)accessibilityChanged:(NSNotification *)notification {
    (void)notification;
    [self setNeedsLayout];
}

- (void)setPosition:(VDTGroupPosition)position {
    if (_position == position) return;
    _position = position;
    [self setNeedsLayout];
}

- (void)setPressed:(BOOL)pressed {
    if (_pressed == pressed) return;
    _pressed = pressed;
    [self setNeedsLayout];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    BOOL top = _position == VDTGroupSingle || _position == VDTGroupFirst;
    BOOL bottom = _position == VDTGroupSingle || _position == VDTGroupLast;
    CGRect bounds = self.bounds;
    CGFloat radius = MAX(0, MIN(VDTRadiusCard, (top && bottom) ? bounds.size.height / 2 : bounds.size.height));
    CGFloat line = VDTHairline();
    CGRect edgeRect = CGRectInset(bounds, line / 2, 0);
    if (top) { edgeRect.origin.y += line / 2; edgeRect.size.height -= line / 2; }
    if (bottom) edgeRect.size.height -= line / 2;
    UITraitCollection *traits = self.traitCollection;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    CGPathRef fill = VDTCardPath(bounds, radius, top, bottom, YES);
    _fill.path = fill;
    _blur.frame = bounds;
    _blurMask.path = fill;
    _blur.hidden = UIAccessibilityIsReduceTransparencyEnabled();
    CGPathRelease(fill);
    CGPathRef edge = VDTCardPath(edgeRect, MAX(0, radius - line / 2), top, bottom, NO);
    _edge.path = edge;
    CGPathRelease(edge);
    _edge.lineWidth = line;
    // CGColor never follows the interface style: resolve on every layout.
    // One stroke colour for every position: a darker top row made the side
    // edges visibly step where the first row meets the next one.
    _edge.strokeColor = [VDTWash(0.08, 0.16) resolvedColorWithTraitCollection:traits].CGColor;
    _fill.fillColor = [(_pressed ? VDTColorCardPressed() : VDTColorCard()) resolvedColorWithTraitCollection:traits].CGColor;
    [CATransaction commit];
}

- (void)traitCollectionDidChange:(UITraitCollection *)previous {
    [super traitCollectionDidChange:previous];
    [self setNeedsLayout];
}
@end

@implementation VDTCardView {
    CAGradientLayer *_fill;
    CAGradientLayer *_edgeGradient;
    CAShapeLayer *_edgeMask;
    CAShapeLayer *_mask;
    CAGradientLayer *_spot;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.userInteractionEnabled = NO;
    _cornerRadius = VDTRadiusHero;
    _fillTop = VDTColorCard();
    _fillBottom = VDTColorCard();
    _fill = [CAGradientLayer layer];
    _fill.startPoint = CGPointMake(0.5, 0);
    _fill.endPoint = CGPointMake(0.5, 1);
    _spot = [CAGradientLayer layer];
    _spot.type = kCAGradientLayerRadial;
    _spot.startPoint = CGPointMake(0.5, 0.5);
    _spot.endPoint = CGPointMake(1, 1);
    _spot.hidden = YES;
    _edgeGradient = [CAGradientLayer layer];
    _edgeGradient.startPoint = CGPointMake(0.5, 0);
    _edgeGradient.endPoint = CGPointMake(0.5, 1);
    _edgeMask = [CAShapeLayer layer];
    _edgeMask.fillColor = nil;
    _edgeMask.strokeColor = UIColor.blackColor.CGColor;
    _edgeGradient.mask = _edgeMask;
    _mask = [CAShapeLayer layer];
    [self.layer addSublayer:_fill];
    [self.layer addSublayer:_spot];
    [self.layer addSublayer:_edgeGradient];
    self.layer.mask = _mask;
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(accessibilityChanged:)
        name:UIAccessibilityReduceTransparencyStatusDidChangeNotification object:nil];
    return self;
}

- (void)accessibilityChanged:(NSNotification *)notification {
    (void)notification;
    [self setNeedsLayout];
}

- (void)setCornerRadius:(CGFloat)cornerRadius { _cornerRadius = cornerRadius; [self setNeedsLayout]; }
- (void)setFillTop:(UIColor *)fillTop { _fillTop = fillTop; [self setNeedsLayout]; }
- (void)setFillBottom:(UIColor *)fillBottom { _fillBottom = fillBottom; [self setNeedsLayout]; }
- (void)setShowsSpot:(BOOL)showsSpot { _showsSpot = showsSpot; [self setNeedsLayout]; }

- (void)layoutSubviews {
    [super layoutSubviews];
    CGRect bounds = self.bounds;
    CGFloat radius = MAX(0, MIN(_cornerRadius, MIN(bounds.size.width, bounds.size.height) / 2));
    CGFloat line = VDTHairline();
    UITraitCollection *traits = self.traitCollection;
    BOOL dark = traits.userInterfaceStyle == UIUserInterfaceStyleDark;
    BOOL opaque = UIAccessibilityIsReduceTransparencyEnabled();
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    CGPathRef shape = VDTCardPath(bounds, radius, YES, YES, YES);
    _mask.path = shape;
    CGPathRelease(shape);
    _fill.frame = bounds;
    UIColor *top = [(_fillTop ?: VDTColorCard()) resolvedColorWithTraitCollection:traits];
    UIColor *bottom = [(_fillBottom ?: VDTColorCard()) resolvedColorWithTraitCollection:traits];
    if (opaque) {
        // Reduce Transparency: same hue, fully opaque card.
        UIColor *card = [VDTColorCard() resolvedColorWithTraitCollection:traits];
        top = card; bottom = card;
    }
    _fill.colors = @[(id)top.CGColor, (id)bottom.CGColor];
    _edgeGradient.frame = bounds;
    CGPathRef edge = VDTCardPath(CGRectInset(bounds, line / 2, line / 2), MAX(0, radius - line / 2), YES, YES, YES);
    _edgeMask.path = edge;
    CGPathRelease(edge);
    _edgeMask.lineWidth = line;
    CGFloat factor = traits.accessibilityContrast == UIAccessibilityContrastHigh ? 2 : 1;
    UIColor *edgeTop = dark ? [UIColor colorWithWhite:1 alpha:0.10 * factor]
        : [[VDTColorAccent() resolvedColorWithTraitCollection:traits] colorWithAlphaComponent:0.16 * factor];
    UIColor *edgeBottom = dark ? [UIColor colorWithWhite:1 alpha:0.04 * factor]
        : [[VDTColorAccent() resolvedColorWithTraitCollection:traits] colorWithAlphaComponent:0.07 * factor];
    _edgeGradient.colors = @[(id)edgeTop.CGColor, (id)edgeBottom.CGColor];
    _spot.hidden = !_showsSpot || opaque;
    if (_showsSpot) {
        CGFloat side = 200;
        _spot.frame = CGRectMake(CGRectGetMaxX(bounds) - side + 60, CGRectGetMaxY(bounds) - side + 80, side, side);
        UIColor *glow = [VDTColorAccentStrong() resolvedColorWithTraitCollection:traits];
        _spot.colors = @[(id)[glow colorWithAlphaComponent:0.08].CGColor, (id)[glow colorWithAlphaComponent:0].CGColor];
    }
    [CATransaction commit];
}

- (void)traitCollectionDidChange:(UITraitCollection *)previous {
    [super traitCollectionDidChange:previous];
    [self setNeedsLayout];
}
@end

@implementation VDTBackdropView {
    CAGradientLayer *_base;
    CAGradientLayer *_glowA;
    CAGradientLayer *_glowB;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.userInteractionEnabled = NO;
    _base = [CAGradientLayer layer];
    _base.startPoint = CGPointZero;
    _base.endPoint = CGPointMake(1, 1);
    _base.locations = @[@0, @0.5, @1];
    _glowA = [CAGradientLayer layer];
    _glowB = [CAGradientLayer layer];
    for (CAGradientLayer *glow in @[_glowA, _glowB]) {
        glow.type = kCAGradientLayerRadial;
        glow.startPoint = CGPointMake(0.5, 0.5);
        glow.endPoint = CGPointMake(1, 1);
    }
    [self.layer addSublayer:_base];
    [self.layer addSublayer:_glowA];
    [self.layer addSublayer:_glowB];
    [self applyColors];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(accessibilityChanged:)
        name:UIAccessibilityReduceTransparencyStatusDidChangeNotification object:nil];
    return self;
}

- (void)accessibilityChanged:(NSNotification *)notification {
    (void)notification;
    [self applyColors];
}

- (void)applyColors {
    UITraitCollection *traits = self.traitCollection;
    BOOL dark = traits.userInterfaceStyle == UIUserInterfaceStyleDark;
    UIColor *accent = [VDTColorAccentStrong() resolvedColorWithTraitCollection:traits];
    UIColor *indigo = [UIColor.systemIndigoColor resolvedColorWithTraitCollection:traits];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _base.colors = dark
        ? @[(id)VDTHex(0x0B0F17, 1).CGColor, (id)VDTHex(0x090C13, 1).CGColor, (id)VDTHex(0x070A10, 1).CGColor]
        : @[(id)VDTHex(0xF6F8FC, 1).CGColor, (id)VDTHex(0xF0F4FA, 1).CGColor, (id)VDTHex(0xEAF0F8, 1).CGColor];
    _glowA.colors = @[(id)[accent colorWithAlphaComponent:dark ? 0.14 : 0.10].CGColor,
        (id)[accent colorWithAlphaComponent:0].CGColor];
    _glowB.colors = @[(id)[indigo colorWithAlphaComponent:0.06].CGColor, (id)[indigo colorWithAlphaComponent:0].CGColor];
    BOOL plain = UIAccessibilityIsReduceTransparencyEnabled();
    _glowA.hidden = plain;
    _glowB.hidden = plain;
    [CATransaction commit];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat width = self.bounds.size.width, height = self.bounds.size.height;
    CGFloat a = width * 1.4, b = width * 1.2;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _base.frame = self.bounds;
    _glowA.frame = CGRectMake(width * 0.85 - a / 2, height * 0.07 - a / 2, a, a);
    _glowB.frame = CGRectMake(width * 0.05 - b / 2, height * 0.61 - b / 2, b, b);
    [CATransaction commit];
}

- (void)traitCollectionDidChange:(UITraitCollection *)previous {
    [super traitCollectionDidChange:previous];
    [self applyColors];
}
@end

@interface VDTClearSelectionView : UIView
@end
@implementation VDTClearSelectionView
- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.backgroundColor = UIColor.clearColor;
    self.userInteractionEnabled = NO;
    return self;
}
@end

void VDTStyleGroupedCell(UITableViewCell *cell, UITableView *table, NSIndexPath *indexPath) {
    if (!cell || [cell conformsToProtocol:@protocol(VDTSelfStyledCell)]) return;
    NSInteger rows = (table && indexPath) ? [table numberOfRowsInSection:indexPath.section] : 1;
    VDTGroupPosition position = rows <= 1 ? VDTGroupSingle
        : indexPath.row == 0 ? VDTGroupFirst : indexPath.row == rows - 1 ? VDTGroupLast : VDTGroupMiddle;
    UIBackgroundConfiguration *configuration = cell.backgroundConfiguration;
    VDTGroupCardBackground *background = [configuration.customView isKindOfClass:VDTGroupCardBackground.class]
        ? (VDTGroupCardBackground *)configuration.customView : [VDTGroupCardBackground new];
    background.position = position;
    background.pressed = cell.isHighlighted || cell.isSelected;
    cell.contentView.backgroundColor = UIColor.clearColor;
    // No system highlight: it drew a grey square-cornered plate behind the
    // rounded card. The card's own pressed fill is the only feedback.
    if (![cell.selectedBackgroundView isKindOfClass:VDTClearSelectionView.class]) {
        cell.selectedBackgroundView = [VDTClearSelectionView new];
        cell.multipleSelectionBackgroundView = [VDTClearSelectionView new];
    }
    cell.backgroundView = nil;
    cell.automaticallyUpdatesBackgroundConfiguration = NO;
    if (configuration.customView != background) {
        cell.backgroundColor = UIColor.clearColor;
        configuration = [UIBackgroundConfiguration clearConfiguration];
        configuration.customView = background;
        cell.backgroundConfiguration = configuration;
        // iOS 15+: keep the card through selection/configuration updates.
        cell.configurationUpdateHandler = ^(UITableViewCell *updatedCell, UICellConfigurationState *state) {
            background.pressed = state.isHighlighted || state.isSelected;
            updatedCell.contentView.backgroundColor = UIColor.clearColor;
            updatedCell.backgroundConfiguration = configuration;
        };
    }
    cell.tintColor = VDTColorAccent();
    // Disclosure rows carry no tile: indent their text to the titles above.
    id<VDTSpecifierCarrier> specifier = [cell respondsToSelector:@selector(specifier)]
        ? [(id<VDTSpecifierCarrier>)cell specifier] : nil;
    BOOL child = [specifier respondsToSelector:@selector(propertyForKey:)]
        && [[specifier propertyForKey:@"vdtChildRow"] boolValue] && !cell.imageView.image;
    cell.indentationWidth = VDTTileSide + 16;
    cell.indentationLevel = child ? 1 : 0;
    cell.textLabel.font = VDTFont(VDTTextRowTitle);
    cell.textLabel.textColor = VDTColorText();
    cell.textLabel.numberOfLines = 0;
    cell.textLabel.adjustsFontForContentSizeCategory = YES;
    cell.detailTextLabel.font = VDTFont(VDTTextRowValue);
    cell.detailTextLabel.textColor = VDTColorSecondary();
    cell.detailTextLabel.adjustsFontForContentSizeCategory = YES;
    if ([cell.accessoryView isKindOfClass:UISwitch.class])
        ((UISwitch *)cell.accessoryView).onTintColor = VDTColorAccentStrong();
}

void VDTRefreshGroupCards(UITableView *table) {
    for (UITableViewCell *cell in table.visibleCells) {
        NSIndexPath *indexPath = [table indexPathForCell:cell];
        if (indexPath) VDTStyleGroupedCell(cell, table, indexPath);
    }
}

void VDTStyleSectionHeaderView(UIView *view) {
    if (![view isKindOfClass:UITableViewHeaderFooterView.class]) return;
    UITableViewHeaderFooterView *header = (UITableViewHeaderFooterView *)view;
    header.textLabel.font = VDTFont(VDTTextSectionCaption);
    header.textLabel.textColor = VDTColorSecondary();
    header.textLabel.adjustsFontForContentSizeCategory = YES;
}

void VDTStyleSectionFooterView(UIView *view) {
    if (![view isKindOfClass:UITableViewHeaderFooterView.class]) return;
    UITableViewHeaderFooterView *footer = (UITableViewHeaderFooterView *)view;
    footer.textLabel.font = VDTFont(VDTTextFooter);
    footer.textLabel.textColor = VDTColorSecondary();
    footer.textLabel.adjustsFontForContentSizeCategory = YES;
}

void VDTStyleSearchBar(UISearchBar *searchBar) {
    UITextField *field = searchBar.searchTextField;
    if (!field) return;
    field.layer.cornerRadius = 18;
    field.layer.cornerCurve = kCACornerCurveContinuous;
    field.clipsToBounds = YES;
    field.backgroundColor = VDTWash(0.08, 0.06);
    field.font = VDTFont(VDTTextInput);
    field.textColor = VDTColorText();
    searchBar.tintColor = VDTColorAccent();
}
