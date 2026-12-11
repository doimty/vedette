// Copyright (c) 2026 Vedette contributors. SPDX-License-Identifier: GPL-3.0-only
#import "VDTSliderCell.h"
#import "VDTStyle.h"
#import "VDTTheme.h"
#include <math.h>

const CGFloat VDTSliderRowHeight = 104;
static const CGFloat VDTSliderTrack = 4, VDTSliderThumb = 24, VDTSliderTick = 4, VDTSliderEdge = 20;

@interface VDTTrackSlider : UISlider
@property (nonatomic) BOOL centerOrigin;
@property (nonatomic) NSInteger tickStep;
@end

@implementation VDTTrackSlider
- (CGRect)trackRectForBounds:(CGRect)bounds {
    CGRect rect = [super trackRectForBounds:bounds];
    rect.origin.y = (bounds.size.height - VDTSliderTrack) / 2;
    rect.size.height = VDTSliderTrack;
    return rect;
}
- (void)drawRect:(CGRect)rect {
    (void)rect;
    CGRect track = [self trackRectForBounds:self.bounds];
    [UIColor.tertiarySystemFillColor setFill];
    [[UIBezierPath bezierPathWithRoundedRect:track cornerRadius:VDTSliderTrack / 2] fill];
    CGFloat range = MAX(1, self.maximumValue - self.minimumValue);
    CGFloat current = CGRectGetMidX([self thumbRectForBounds:self.bounds trackRect:track value:self.value]);
    CGFloat origin = self.centerOrigin
        ? CGRectGetMidX([self thumbRectForBounds:self.bounds trackRect:track value:0]) : CGRectGetMinX(track);
    [VDTAccentColor() setFill];
    [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(MIN(origin, current), track.origin.y,
        fabs(current - origin), track.size.height) cornerRadius:VDTSliderTrack / 2] fill];
    if (self.tickStep <= 0) return;
    [UIColor.secondarySystemGroupedBackgroundColor setFill];
    for (NSInteger value = (NSInteger)self.minimumValue; value <= (NSInteger)self.maximumValue; value += self.tickStep) {
        CGFloat x = track.origin.x + VDTSliderThumb / 2
            + (value - self.minimumValue) / range * (track.size.width - VDTSliderThumb);
        [[UIBezierPath bezierPathWithOvalInRect:CGRectMake(x - VDTSliderTick / 2,
            CGRectGetMidY(track) - VDTSliderTick / 2, VDTSliderTick, VDTSliderTick)] fill];
    }
}
- (void)setValue:(float)value { [super setValue:value]; [self setNeedsDisplay]; }
- (void)accessibilityIncrement {
    self.value = MIN(self.maximumValue, roundf(self.value) + 1);
    [self sendActionsForControlEvents:UIControlEventValueChanged];
    [self sendActionsForControlEvents:UIControlEventTouchUpInside];
}
- (void)accessibilityDecrement {
    self.value = MAX(self.minimumValue, roundf(self.value) - 1);
    [self sendActionsForControlEvents:UIControlEventValueChanged];
    [self sendActionsForControlEvents:UIControlEventTouchUpInside];
}
- (void)traitCollectionDidChange:(UITraitCollection *)previous {
    [super traitCollectionDidChange:previous];
    [self setNeedsDisplay];
}
@end

@interface VDTSliderCell ()
@property (nonatomic, strong) PSSpecifier *row;
@property (nonatomic, strong) VDTTrackSlider *slider;
@property (nonatomic, strong) UILabel *heading, *valueLabel, *left, *right;
@property (nonatomic) NSInteger lastStep;
@end

@implementation VDTSliderCell
- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)identifier specifier:(PSSpecifier *)specifier {
    self = [super initWithStyle:style reuseIdentifier:identifier specifier:specifier];
    if (!self) return nil;
    self.selectionStyle = UITableViewCellSelectionStyleNone;
    _heading = [UILabel new]; _valueLabel = [UILabel new]; _left = [UILabel new]; _right = [UILabel new];
    _valueLabel.textAlignment = NSTextAlignmentRight; _right.textAlignment = NSTextAlignmentRight;
    _heading.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    _heading.textColor = UIColor.labelColor;
    UIFontDescriptor *body = [UIFontDescriptor preferredFontDescriptorWithTextStyle:UIFontTextStyleBody];
    _valueLabel.font = [UIFont systemFontOfSize:body.pointSize weight:UIFontWeightSemibold];
    _valueLabel.textColor = VDTAccentColor();
    _left.font = _right.font = [UIFont preferredFontForTextStyle:UIFontTextStyleCaption1];
    _left.textColor = _right.textColor = UIColor.secondaryLabelColor;
    _slider = [VDTTrackSlider new];
    // Native tracking and accessibility; UIKit's own track is hidden by empty images.
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat preferredFormat];
    format.opaque = NO;
    UIImage *empty = [[[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(1, 1) format:format]
        imageWithActions:^(UIGraphicsImageRendererContext *context) { (void)context; }];
    [_slider setMinimumTrackImage:empty forState:UIControlStateNormal];
    [_slider setMaximumTrackImage:empty forState:UIControlStateNormal];
    UIImage *thumb = [[[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(VDTSliderThumb + 6, VDTSliderThumb + 6)
        format:format] imageWithActions:^(UIGraphicsImageRendererContext *context) {
        CGContextSetShadowWithColor(context.CGContext, CGSizeMake(0, 1), 3,
            [UIColor colorWithWhite:0 alpha:0.25].CGColor);
        [UIColor.whiteColor setFill];
        [[UIBezierPath bezierPathWithOvalInRect:CGRectMake(3, 2, VDTSliderThumb, VDTSliderThumb)] fill];
    }];
    [_slider setThumbImage:thumb forState:UIControlStateNormal];
    [_slider setThumbImage:thumb forState:UIControlStateHighlighted];
    [_slider addTarget:self action:@selector(valueChanged) forControlEvents:UIControlEventValueChanged];
    [_slider addTarget:self action:@selector(saveValue)
        forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside];
    [_slider addTarget:self action:@selector(cancelValue) forControlEvents:UIControlEventTouchCancel];
    UIStackView *top = [[UIStackView alloc] initWithArrangedSubviews:@[_heading, _valueLabel]];
    top.spacing = 8;
    [_heading setContentCompressionResistancePriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
    UIStackView *ends = [[UIStackView alloc] initWithArrangedSubviews:@[_left, _right]];
    ends.distribution = UIStackViewDistributionFillEqually;
    UIStackView *column = [[UIStackView alloc] initWithArrangedSubviews:@[top, _slider, ends]];
    column.axis = UILayoutConstraintAxisVertical;
    column.spacing = 6;
    column.translatesAutoresizingMaskIntoConstraints = NO;
    [self.contentView addSubview:column];
    [NSLayoutConstraint activateConstraints:@[
        [column.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:VDTSliderEdge],
        [column.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-VDTSliderEdge],
        [column.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor],
    ]];
    [self updateSlider:specifier];
    return self;
}

// The native label and value stay hidden: the stack draws both.
- (void)layoutSubviews {
    [super layoutSubviews];
    self.textLabel.hidden = YES;
    self.detailTextLabel.hidden = YES;
    self.imageView.hidden = YES;
    self.accessoryType = UITableViewCellAccessoryNone;
    self.accessoryView = nil;
}

- (void)updateSlider:(PSSpecifier *)specifier {
    if (!specifier) return;
    self.row = specifier;
    self.heading.text = specifier.name;
    self.left.text = [specifier propertyForKey:@"vdtSliderLeft"];
    self.right.text = [specifier propertyForKey:@"vdtSliderRight"];
    self.slider.minimumValue = [[specifier propertyForKey:@"min"] floatValue];
    self.slider.maximumValue = [[specifier propertyForKey:@"max"] floatValue];
    self.slider.centerOrigin = [[specifier propertyForKey:@"vdtCenterOrigin"] boolValue];
    self.slider.tickStep = [[specifier propertyForKey:@"vdtTickStep"] integerValue];
    BOOL enabled = ![specifier propertyForKey:@"enabled"] || [[specifier propertyForKey:@"enabled"] boolValue];
    self.slider.enabled = enabled;
    self.contentView.alpha = enabled ? 1 : 0.45;
    id value = [specifier performGetter] ?: [specifier propertyForKey:@"default"];
    self.slider.value = [value respondsToSelector:@selector(floatValue)] ? [value floatValue] : 0;
    self.slider.accessibilityLabel = specifier.name;
    [self valueChanged];
    self.lastStep = (NSInteger)lroundf(self.slider.value);
}

- (void)valueChanged {
    NSInteger value = (NSInteger)lroundf(self.slider.value);
    self.slider.value = value;
    self.valueLabel.text = self.slider.centerOrigin && value > 0
        ? [NSString stringWithFormat:@"+%ld", (long)value] : [NSString stringWithFormat:@"%ld", (long)value];
    self.slider.accessibilityValue = self.valueLabel.text;
    if (self.slider.isTracking && value != self.lastStep) {
        self.lastStep = value;
        if (@available(iOS 10.0, *)) [[UISelectionFeedbackGenerator new] selectionChanged];
    }
    [self.slider setNeedsDisplay];
}

- (void)saveValue {
    NSNumber *number = @((NSInteger)lroundf(self.slider.value));
    id current = [self.row performGetter];
    if (![current respondsToSelector:@selector(integerValue)] || [current integerValue] != number.integerValue)
        [self.row performSetterWithValue:number];
    [self updateSlider:self.row];
}

- (void)cancelValue { [self updateSlider:self.row]; }

- (void)refreshCellContentsWithSpecifier:(PSSpecifier *)specifier {
    [super refreshCellContentsWithSpecifier:specifier];
    [self updateSlider:specifier];
}
@end
