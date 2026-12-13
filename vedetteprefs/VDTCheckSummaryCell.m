// Copyright (c) 2026 Vedette contributors. SPDX-License-Identifier: GPL-3.0-only
#import "VDTCheckSummaryCell.h"
#import "VDTChipView.h"
#import "VDTLocalization.h"
#import <QuartzCore/QuartzCore.h>

PSSpecifier *VDTCheckSummarySpecifier(NSDictionary *model, NSString *symbol) {
    PSSpecifier *row = [PSSpecifier preferenceSpecifierNamed:@"" target:nil set:nil get:nil
        detail:nil cell:PSStaticTextCell edit:nil];
    [row setProperty:VDTCheckSummaryCell.class forKey:@"cellClass"];
    [row setProperty:@YES forKey:@"vdtHeader"];
    [row setProperty:[model copy] ?: @{} forKey:@"vdtCheckModel"];
    [row setProperty:symbol ?: @"checkmark.seal" forKey:@"vdtCheckSymbol"];
    return row;
}

VDTTone VDTCheckToneForModel(NSDictionary *model) {
    NSString *tone = [model isKindOfClass:NSDictionary.class] && [model[@"compactTone"] isKindOfClass:NSString.class]
        ? model[@"compactTone"] : @"neutral";
    if ([tone isEqualToString:@"ok"]) return VDTToneOK;
    if ([tone isEqualToString:@"warning"]) return VDTToneWarning;
    return VDTToneNeutral;
}

static NSString *VDTSummaryFieldValue(NSDictionary *model, NSString *identifier) {
    id fields = [model isKindOfClass:NSDictionary.class] ? model[@"coreFields"] : nil;
    if (![fields isKindOfClass:NSArray.class]) return nil;
    for (id field in fields) {
        if (![field isKindOfClass:NSDictionary.class] || ![field[@"id"] isEqual:identifier]) continue;
        return [field[@"value"] isKindOfClass:NSString.class] ? field[@"value"] : nil;
    }
    return nil;
}

// xnu JETSAM_PRIORITY_* numbers mapped to the existing band strings.
static NSString *VDTSummaryBandKey(long long band) {
    switch (band) {
        case 0: return @"Idle band";
        case 3: return @"Background band";
        case 4: return @"Mail band";
        case 5: return @"Phone band";
        case 8: return @"UI support band";
        case 9: return @"Foreground support band";
        case 10: return @"Foreground band";
        case 12: return @"Audio and accessory band";
        case 13: return @"Conductor band";
        case 15: return @"Apple driver band";
        case 16: return @"Home band";
        case 17: return @"Executive band";
        case 18: return @"Important band";
        case 19: return @"Critical band";
        case 21: return @"Maximum band";
        default: return nil;
    }
}

// Home-page chip: the saved value itself ("Nice -5", "RAM · 512/256 MiB",
// "Jetsam · Foreground 10"). The dot colour still carries the confirmation tone.
static NSString *VDTSummaryChipText(NSDictionary *model, Class owner) {
    NSString *compact = [model[@"compactState"] isKindOfClass:NSString.class] && [model[@"compactState"] length]
        ? model[@"compactState"] : VDTLoc(owner, @"Not recorded");
    NSString *kind = [model[@"chipKind"] isKindOfClass:NSString.class] ? model[@"chipKind"] : nil;
    if (!kind) return compact; // model without chip fields: keep the old text
    NSString *prefix = [kind isEqual:@"nice"] ? @"Nice" : [kind isEqual:@"memory"] ? @"RAM" : @"Jetsam";
    NSString *chipState = model[@"chipState"]; id value = model[@"chipValue"];
    if ([chipState isEqual:@"off"])
        return [NSString stringWithFormat:VDTLoc(owner, @"%@ · %@"), prefix, VDTLoc(owner, @"Not enabled")];
    if ([chipState isEqual:@"value"]) {
        if ([kind isEqual:@"nice"] && [value isKindOfClass:NSNumber.class])
            return [NSString stringWithFormat:VDTLoc(owner, @"Nice %@"), value];
        if ([kind isEqual:@"memory"] && [value isKindOfClass:NSArray.class] && [value count] == 2) {
            long long active = [value[0] longLongValue], inactive = [value[1] longLongValue];
            if (active == -1 && inactive == -1)
                return [NSString stringWithFormat:VDTLoc(owner, @"RAM · %@"), VDTLoc(owner, @"Unlimited")];
            if (active == 0 && inactive == 0)
                return [NSString stringWithFormat:VDTLoc(owner, @"RAM · %@"), VDTLoc(owner, @"System default")];
            return [NSString stringWithFormat:VDTLoc(owner, @"RAM · %@/%@ MiB"), value[0], value[1]];
        }
        if ([kind isEqual:@"priority"] && [value isKindOfClass:NSNumber.class]) {
            if ([value longLongValue] == -1)
                return [NSString stringWithFormat:VDTLoc(owner, @"Jetsam · %@"), VDTLoc(owner, @"System default")];
            NSString *band = VDTSummaryBandKey([value longLongValue]);
            return band ? [NSString stringWithFormat:VDTLoc(owner, @"Jetsam · %@ %@"), VDTLoc(owner, band), value]
                : [NSString stringWithFormat:VDTLoc(owner, @"Jetsam · %@"), value];
        }
    }
    return [NSString stringWithFormat:VDTLoc(owner, @"%@ · %@"), prefix, compact];
}

@interface VDTCheckSummaryBox : UIView
@property (nonatomic, strong) UILabel *title;
@property (nonatomic, strong) UILabel *value;
@end

@implementation VDTCheckSummaryBox
- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.layer.cornerRadius = VDTRadiusInner;
    self.layer.cornerCurve = kCACornerCurveContinuous;
    self.backgroundColor = VDTWash(0.10, 0.06);
    self.title = [UILabel new];
    self.title.font = VDTFont(VDTTextBoxTitle);
    self.title.textColor = VDTColorSecondary();
    self.title.adjustsFontForContentSizeCategory = YES;
    self.title.numberOfLines = 1;
    self.value = [UILabel new];
    self.value.font = VDTFont(VDTTextBoxValue);
    self.value.textColor = VDTColorText();
    self.value.adjustsFontForContentSizeCategory = YES;
    self.value.numberOfLines = 1;
    self.value.lineBreakMode = NSLineBreakByTruncatingMiddle;
    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[self.title, self.value]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 2;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [stack.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:12],
        [stack.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-12],
        [stack.topAnchor constraintEqualToAnchor:self.topAnchor constant:10],
        [stack.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-10]
    ]];
    self.isAccessibilityElement = NO;
    return self;
}
@end

@interface VDTCheckSummaryCell ()
@property (nonatomic, strong) VDTCardView *card;
@property (nonatomic, strong) UIImageView *tile;
@property (nonatomic, strong) UILabel *name;
@property (nonatomic, strong) VDTChipView *chip;
@property (nonatomic, strong) VDTCheckSummaryBox *targetBox;
@property (nonatomic, strong) VDTCheckSummaryBox *readbackBox;
@property (nonatomic, strong) UIStackView *heading;
@property (nonatomic, strong) UIStackView *boxes;
@property (nonatomic, strong) UILabel *note;
@end

@implementation VDTCheckSummaryCell
- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)identifier specifier:(PSSpecifier *)specifier {
    self = [super initWithStyle:style reuseIdentifier:identifier specifier:specifier];
    if (!self) return nil;
    self.selectionStyle = UITableViewCellSelectionStyleNone;
    self.backgroundConfiguration = [UIBackgroundConfiguration clearConfiguration];
    self.backgroundColor = UIColor.clearColor;
    self.separatorInset = UIEdgeInsetsMake(0, 10000, 0, 0);
    self.textLabel.hidden = YES;
    self.detailTextLabel.hidden = YES;

    self.card = [VDTCardView new];
    self.card.cornerRadius = VDTRadiusHero;
    self.card.translatesAutoresizingMaskIntoConstraints = NO;
    [self.contentView addSubview:self.card];

    self.tile = [UIImageView new];
    self.tile.translatesAutoresizingMaskIntoConstraints = NO;
    [NSLayoutConstraint activateConstraints:@[
        [self.tile.widthAnchor constraintEqualToConstant:40],
        [self.tile.heightAnchor constraintEqualToConstant:40]
    ]];
    self.name = [UILabel new];
    self.name.font = VDTFont(VDTTextSummaryTitle);
    self.name.textColor = VDTColorText();
    self.name.adjustsFontForContentSizeCategory = YES;
    self.name.numberOfLines = 0;
    [self.name setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
    self.chip = [[VDTChipView alloc] initWithLarge:YES];
    self.heading = [[UIStackView alloc] initWithArrangedSubviews:@[self.tile, self.name, self.chip]];
    self.heading.axis = UILayoutConstraintAxisHorizontal;
    self.heading.alignment = UIStackViewAlignmentCenter;
    self.heading.spacing = 12;

    self.targetBox = [VDTCheckSummaryBox new];
    self.readbackBox = [VDTCheckSummaryBox new];
    self.boxes = [[UIStackView alloc] initWithArrangedSubviews:@[self.targetBox, self.readbackBox]];
    self.boxes.axis = UILayoutConstraintAxisHorizontal;
    self.boxes.distribution = UIStackViewDistributionFillEqually;
    self.boxes.spacing = 8;

    self.note = [UILabel new];
    self.note.font = VDTFont(VDTTextCaption);
    self.note.textColor = VDTColorTertiary();
    self.note.adjustsFontForContentSizeCategory = YES;
    self.note.numberOfLines = 0;
    self.note.text = VDTLoc(self.class, @"Historical receipt, not live monitoring. Refresh only reloads saved results.");

    UIStackView *column = [[UIStackView alloc] initWithArrangedSubviews:@[self.heading, self.boxes, self.note]];
    column.axis = UILayoutConstraintAxisVertical;
    column.spacing = 16;
    [column setCustomSpacing:12 afterView:self.boxes];
    column.translatesAutoresizingMaskIntoConstraints = NO;
    [self.contentView addSubview:column];
    [NSLayoutConstraint activateConstraints:@[
        [self.card.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor],
        [self.card.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor],
        [self.card.topAnchor constraintEqualToAnchor:self.contentView.topAnchor],
        [self.card.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor],
        [column.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:20],
        [column.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-20],
        [column.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:20],
        [column.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-20]
    ]];
    self.isAccessibilityElement = YES;
    self.accessibilityTraits = UIAccessibilityTraitStaticText;
    [self updateSummary:specifier];
    return self;
}

- (void)setBackgroundColor:(UIColor *)color {
    (void)color;
    [super setBackgroundColor:UIColor.clearColor];
}

- (void)updateLayoutForTraits {
    BOOL large = UIContentSizeCategoryIsAccessibilityCategory(self.traitCollection.preferredContentSizeCategory);
    self.boxes.axis = large ? UILayoutConstraintAxisVertical : UILayoutConstraintAxisHorizontal;
    self.heading.axis = large ? UILayoutConstraintAxisVertical : UILayoutConstraintAxisHorizontal;
    self.heading.alignment = large ? UIStackViewAlignmentLeading : UIStackViewAlignmentCenter;
}

- (void)updateSummary:(PSSpecifier *)specifier {
    NSDictionary *model = [specifier propertyForKey:@"vdtCheckModel"];
    if (![model isKindOfClass:NSDictionary.class]) model = @{};
    NSString *symbol = [specifier propertyForKey:@"vdtCheckSymbol"];
    VDTTone tone = VDTCheckToneForModel(model);
    BOOL busy = [model[@"compactBusy"] boolValue];
    self.tile.image = VDTTile(symbol.length ? symbol : @"checkmark.seal", tone == VDTToneNeutral ? VDTToneAccent : tone, 40);
    self.name.text = [model[@"title"] isKindOfClass:NSString.class] ? model[@"title"] : VDTLoc(self.class, @"Check details");
    // Value first; compactTone still decides the dot colour (confirmed or not).
    [self.chip setText:VDTSummaryChipText(model, self.class) tone:tone dot:YES busy:busy];
    NSString *notRecorded = VDTLoc(self.class, @"Not recorded");
    self.targetBox.title.text = VDTLoc(self.class, @"Saved target");
    self.targetBox.value.text = VDTSummaryFieldValue(model, @"target") ?: notRecorded;
    self.readbackBox.title.text = VDTLoc(self.class, @"Last readback");
    self.readbackBox.value.text = VDTSummaryFieldValue(model, @"observed") ?: notRecorded;
    [self updateLayoutForTraits];
    self.accessibilityLabel = [@[self.name.text ?: @"", self.chip.text,
        [NSString stringWithFormat:@"%@ %@", self.targetBox.title.text, self.targetBox.value.text],
        [NSString stringWithFormat:@"%@ %@", self.readbackBox.title.text, self.readbackBox.value.text],
        self.note.text ?: @""] componentsJoinedByString:@", "];
}

- (void)refreshCellContentsWithSpecifier:(PSSpecifier *)specifier {
    [super refreshCellContentsWithSpecifier:specifier];
    [self updateSummary:specifier];
}

- (void)traitCollectionDidChange:(UITraitCollection *)previous {
    [super traitCollectionDidChange:previous];
    [self updateLayoutForTraits];
}
@end
