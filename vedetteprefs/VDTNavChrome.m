// Copyright (c) 2026 Vedette contributors. SPDX-License-Identifier: GPL-3.0-only
#import "VDTNavChrome.h"
#import "VDTTheme.h"

@implementation VDTNavChrome {
    __weak UIViewController *_controller;
    UILabel *_label;
    UIView *_box;
    CGFloat _alpha;
}

- (instancetype)initWithController:(UIViewController *)controller title:(NSString *)title {
    if (!(self = [super init])) return nil;
    _controller = controller;
    _alpha = -1;
    _label = [UILabel new];
    _label.font = VDTFont(VDTTextNavTitle);
    _label.textColor = VDTColorText();
    _label.adjustsFontForContentSizeCategory = YES;
    _label.alpha = 0;
    _label.accessibilityTraits = UIAccessibilityTraitHeader;
    // Fade the label, never the titleView: UIKit resets titleView alpha.
    _box = [UIView new];
    [_box addSubview:_label];
    [self setTitle:title];
    controller.navigationItem.titleView = _box;
    UINavigationBarAppearance *edge = [UINavigationBarAppearance new];
    [edge configureWithTransparentBackground];
    UINavigationBarAppearance *bar = [UINavigationBarAppearance new];
    [bar configureWithDefaultBackground];
    bar.backgroundEffect = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemUltraThinMaterial];
    bar.backgroundColor = VDTDyn(VDTHex(0xF6F8FC, 0.60), VDTHex(0x0E1830, 0.55));
    bar.shadowColor = VDTColorSeparator();
    UINavigationItem *item = controller.navigationItem;
    item.standardAppearance = bar;
    item.compactAppearance = bar;
    item.scrollEdgeAppearance = edge;
    if (@available(iOS 15.0, *)) item.compactScrollEdgeAppearance = edge;
    return self;
}

- (void)setTitle:(NSString *)title {
    _label.text = title ?: @"";
    [_label sizeToFit];
    CGRect frame = _label.frame;
    frame.size.width = MIN(frame.size.width, 220);
    _label.frame = frame;
    _box.frame = CGRectMake(0, 0, frame.size.width, frame.size.height);
    _box.accessibilityLabel = _label.text;
}

- (void)updateWithScrollView:(UIScrollView *)scrollView headerMaxY:(CGFloat)headerMaxY {
    CGFloat alpha = 1;
    if (headerMaxY >= 0) {
        CGFloat bottom = headerMaxY - scrollView.contentOffset.y - scrollView.adjustedContentInset.top;
        // Same curve as the libhooker configurator, rounded to 5 % steps.
        alpha = round(MAX(0, MIN(1, (40 - bottom) / 40)) * 20) / 20;
    }
    if (alpha == _alpha) return;
    _alpha = alpha;
    _label.alpha = alpha;
    _label.isAccessibilityElement = alpha > 0;
}
@end

@implementation VDTCircleButton {
    UIView *_disc;
    UIImageView *_glyph;
}

+ (UIBarButtonItem *)barItemWithSymbol:(NSString *)symbol accessibilityLabel:(NSString *)label
    target:(id)target action:(SEL)action {
    VDTCircleButton *button = [[VDTCircleButton alloc] initWithFrame:CGRectMake(0, 0, 44, 44)];
    button->_glyph.image = [[UIImage systemImageNamed:symbol withConfiguration:
        [UIImageSymbolConfiguration configurationWithPointSize:15 weight:UIImageSymbolWeightSemibold]]
        imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
    button.accessibilityLabel = label;
    [button addTarget:target action:action forControlEvents:UIControlEventTouchUpInside];
    UIBarButtonItem *item = [[UIBarButtonItem alloc] initWithCustomView:button];
    item.accessibilityLabel = label;
    return item;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.translatesAutoresizingMaskIntoConstraints = NO;
    [NSLayoutConstraint activateConstraints:@[
        [self.widthAnchor constraintEqualToConstant:44],
        [self.heightAnchor constraintEqualToConstant:44]
    ]];
    _disc = [UIView new];
    _disc.userInteractionEnabled = NO;
    _disc.translatesAutoresizingMaskIntoConstraints = NO;
    _disc.layer.cornerRadius = 18;
    _disc.layer.borderWidth = VDTHairline();
    _disc.backgroundColor = VDTWash(0.08, 0.06);
    [self addSubview:_disc];
    _glyph = [UIImageView new];
    _glyph.tintColor = VDTColorAccent();
    _glyph.contentMode = UIViewContentModeCenter;
    _glyph.translatesAutoresizingMaskIntoConstraints = NO;
    [_disc addSubview:_glyph];
    [NSLayoutConstraint activateConstraints:@[
        [_disc.centerXAnchor constraintEqualToAnchor:self.centerXAnchor],
        [_disc.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
        [_disc.widthAnchor constraintEqualToConstant:36],
        [_disc.heightAnchor constraintEqualToConstant:36],
        [_glyph.centerXAnchor constraintEqualToAnchor:_disc.centerXAnchor],
        [_glyph.centerYAnchor constraintEqualToAnchor:_disc.centerYAnchor]
    ]];
    self.isAccessibilityElement = YES;
    self.accessibilityTraits = UIAccessibilityTraitButton;
    [self applyColors];
    return self;
}

- (CGSize)intrinsicContentSize { return CGSizeMake(44, 44); }

- (void)applyColors {
    _disc.layer.borderColor = [VDTWash(0.16, 0.16) resolvedColorWithTraitCollection:self.traitCollection].CGColor;
}

- (void)setHighlighted:(BOOL)highlighted {
    [super setHighlighted:highlighted];
    CGAffineTransform transform = highlighted && !VDTReduceMotion()
        ? CGAffineTransformMakeScale(0.97, 0.97) : CGAffineTransformIdentity;
    [UIView animateWithDuration:highlighted ? 0.12 : 0.28 delay:0 usingSpringWithDamping:0.9
        initialSpringVelocity:0 options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
        animations:^{
            self->_disc.transform = transform;
            self->_disc.alpha = highlighted ? 0.85 : 1;
        } completion:nil];
}

- (void)setEnabled:(BOOL)enabled {
    [super setEnabled:enabled];
    self.alpha = enabled ? 1 : 0.45;
}

- (void)traitCollectionDidChange:(UITraitCollection *)previous {
    [super traitCollectionDidChange:previous];
    [self applyColors];
}
@end
