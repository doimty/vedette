// Copyright (c) 2026 Vedette contributors. SPDX-License-Identifier: GPL-3.0-only
#import "VDTChipView.h"

// Chips are filled with their wash composited over the opaque card colour, so
// the text contrast (≥4.5:1 for every tone, light and dark) no longer depends
// on the page glow or a translucent card underneath.
static UIColor *VDTChipFill(VDTTone tone, UITraitCollection *traits) {
    BOOL dark = traits.userInterfaceStyle == UIUserInterfaceStyleDark;
    UIColor *wash = [VDTToneWash(tone) resolvedColorWithTraitCollection:traits];
    UIColor *base = dark ? VDTHex(0x0E182C, 1) : UIColor.whiteColor;
    CGFloat r = 0, g = 0, b = 0, a = 0, R = 0, G = 0, B = 0, A = 0;
    if (![wash getRed:&r green:&g blue:&b alpha:&a] || ![base getRed:&R green:&G blue:&B alpha:&A]) return wash;
    return [UIColor colorWithRed:r * a + R * (1 - a) green:g * a + G * (1 - a) blue:b * a + B * (1 - a) alpha:1];
}

@implementation VDTChipView {
    BOOL _large;
    UILabel *_label;
    UIView *_dotSlot;
    UIView *_dot;
    UIActivityIndicatorView *_spinner;
    UIStackView *_stack;
    NSLayoutConstraint *_leading;
    VDTTone _tone;
    BOOL _hasDot;
    BOOL _busy;
}

- (instancetype)initWithFrame:(CGRect)frame {
    return [self initWithLarge:NO];
}

- (instancetype)initWithLarge:(BOOL)large {
    if (!(self = [super initWithFrame:CGRectZero])) return nil;
    _large = large;
    self.isAccessibilityElement = YES;
    self.accessibilityTraits = UIAccessibilityTraitStaticText;
    CGFloat dotSide = large ? 8 : 7;
    _label = [UILabel new];
    _label.font = VDTFont(large ? VDTTextChipLarge : VDTTextChip);
    _label.adjustsFontForContentSizeCategory = YES;
    _label.numberOfLines = 1;
    _label.lineBreakMode = NSLineBreakByTruncatingTail;
    [_label setContentCompressionResistancePriority:UILayoutPriorityRequired - 1 forAxis:UILayoutConstraintAxisHorizontal];
    _dotSlot = [UIView new];
    _dotSlot.translatesAutoresizingMaskIntoConstraints = NO;
    [_dotSlot.widthAnchor constraintEqualToConstant:dotSide].active = YES;
    [_dotSlot.heightAnchor constraintEqualToConstant:dotSide].active = YES;
    _dot = [[UIView alloc] initWithFrame:CGRectMake(0, 0, dotSide, dotSide)];
    _dot.layer.cornerRadius = dotSide / 2;
    _dot.layer.shadowOffset = CGSizeZero;
    _dot.layer.shadowRadius = 4;
    [_dotSlot addSubview:_dot];
    _spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
    _spinner.hidesWhenStopped = YES;
    _spinner.transform = CGAffineTransformMakeScale(0.55, 0.55);
    _spinner.translatesAutoresizingMaskIntoConstraints = NO;
    [_dotSlot addSubview:_spinner];
    [NSLayoutConstraint activateConstraints:@[
        [_spinner.centerXAnchor constraintEqualToAnchor:_dotSlot.centerXAnchor],
        [_spinner.centerYAnchor constraintEqualToAnchor:_dotSlot.centerYAnchor]
    ]];
    _stack = [[UIStackView alloc] initWithArrangedSubviews:@[_dotSlot, _label]];
    _stack.axis = UILayoutConstraintAxisHorizontal;
    _stack.alignment = UIStackViewAlignmentCenter;
    _stack.spacing = 6;
    _stack.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:_stack];
    _leading = [_stack.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:10];
    CGFloat vertical = large ? 5 : 4;
    [NSLayoutConstraint activateConstraints:@[
        _leading,
        [_stack.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-10],
        [_stack.topAnchor constraintEqualToAnchor:self.topAnchor constant:vertical],
        [_stack.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-vertical]
    ]];
    [self setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [self setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisVertical];
    [self setText:@"" tone:VDTToneNeutral dot:NO busy:NO];
    return self;
}

- (NSString *)text { return _label.text ?: @""; }

- (void)setText:(NSString *)text tone:(VDTTone)tone dot:(BOOL)dot busy:(BOOL)busy {
    _tone = tone; _hasDot = dot; _busy = busy;
    _label.text = text ?: @"";
    self.accessibilityLabel = _label.text;
    self.hidden = _label.text.length == 0;
    _dotSlot.hidden = !dot && !busy;
    _dot.hidden = busy;
    _leading.constant = (dot || busy) ? 9 : 10;
    if (busy) [_spinner startAnimating]; else [_spinner stopAnimating];
    [self applyColors];
}

- (void)applyColors {
    UIColor *color = VDTToneColor(_tone);
    _label.textColor = color;
    self.backgroundColor = VDTChipFill(_tone, self.traitCollection);
    _dot.backgroundColor = color;
    _dot.layer.shadowColor = [color resolvedColorWithTraitCollection:self.traitCollection].CGColor;
    _dot.layer.shadowOpacity = _hasDot && !_busy ? 0.9 : 0;
    _spinner.color = color;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    self.layer.cornerRadius = self.bounds.size.height / 2;
}

- (void)traitCollectionDidChange:(UITraitCollection *)previous {
    [super traitCollectionDidChange:previous];
    [self applyColors];
}
@end

UIImage *VDTChevronImage(void) {
    UIImage *image = [UIImage systemImageNamed:@"chevron.right" withConfiguration:
        [UIImageSymbolConfiguration configurationWithPointSize:13 weight:UIImageSymbolWeightSemibold]];
    return [image imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
}

void VDTApplyChipAccessory(UITableViewCell *cell, NSString *text, VDTTone tone, BOOL chevron) {
    if (!cell) return;
    if (text.length == 0) {
        cell.accessoryView = nil;
        cell.accessibilityValue = nil;
        return;
    }
    VDTChipView *chip = [[VDTChipView alloc] initWithLarge:NO];
    [chip setText:text tone:tone dot:NO busy:NO];
    NSMutableArray *views = [NSMutableArray arrayWithObject:chip];
    if (chevron) {
        UIImageView *arrow = [[UIImageView alloc] initWithImage:VDTChevronImage()];
        arrow.tintColor = VDTColorTertiary();
        arrow.contentMode = UIViewContentModeCenter;
        [views addObject:arrow];
    }
    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:views];
    stack.axis = UILayoutConstraintAxisHorizontal;
    stack.alignment = UIStackViewAlignmentCenter;
    stack.spacing = 8;
    CGSize size = [stack systemLayoutSizeFittingSize:UILayoutFittingCompressedSize];
    stack.frame = CGRectMake(0, 0, ceil(size.width), MAX(ceil(size.height), 22));
    cell.accessoryView = stack;
    cell.accessibilityValue = text;
}
