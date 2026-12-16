// Copyright (c) 2026 Vedette contributors. SPDX-License-Identifier: GPL-3.0-only
#import "VDTHeroCell.h"
#import "VDTChipView.h"
#import "VDTLocalization.h"
#import <QuartzCore/QuartzCore.h>

PSSpecifier *VDTHeroSpecifier(void) {
    PSSpecifier *hero = [PSSpecifier preferenceSpecifierNamed:@"" target:nil set:nil get:nil
        detail:nil cell:PSStaticTextCell edit:nil];
    [hero setProperty:VDTHeroCell.class forKey:@"cellClass"];
    [hero setProperty:@YES forKey:@"vdtHeader"];
    return hero;
}

@interface VDTHeroCell ()
@property (nonatomic, strong) VDTCardView *card;
@property (nonatomic, strong) UIView *iconShadow;
@property (nonatomic, strong) UIImageView *vdtBrandIcon;
@property (nonatomic, strong) UILabel *vdtTitle;
@property (nonatomic, strong) VDTChipView *versionChip;
@property (nonatomic, strong) UIView *statusDot;
@property (nonatomic, strong) UILabel *statusLabel;
@property (nonatomic, strong) UILabel *countLabel;
@property (nonatomic, strong) UIStackView *outer;
@property (nonatomic, strong) UIStackView *titleRow;
@property (nonatomic) VDTTone statusTone;
@property (nonatomic) BOOL vdtPaused;
@end

@implementation VDTHeroCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)identifier specifier:(PSSpecifier *)specifier {
    self = [super initWithStyle:style reuseIdentifier:identifier specifier:specifier];
    if (!self) return nil;
    self.selectionStyle = UITableViewCellSelectionStyleNone;
    self.backgroundConfiguration = [UIBackgroundConfiguration clearConfiguration];
    self.backgroundColor = UIColor.clearColor;
    self.textLabel.hidden = YES;
    self.detailTextLabel.hidden = YES;
    // A single-row group: never draw a separator through the hero.
    self.separatorInset = UIEdgeInsetsMake(0, 10000, 0, 0);

    self.card = [VDTCardView new];
    self.card.cornerRadius = VDTRadiusHero;
    self.card.fillTop = VDTDyn(VDTHex(0xFFFFFF, 0.92), VDTHex(0x14284E, 0.42));
    self.card.fillBottom = VDTDyn(VDTHex(0xEEF4FE, 0.88), VDTHex(0x0F1E3C, 0.34));
    self.card.showsSpot = YES;
    self.card.translatesAutoresizingMaskIntoConstraints = NO;
    [self.contentView addSubview:self.card];

    // Shadow lives on a wrapper so the icon itself can clip to its squircle.
    self.iconShadow = [UIView new];
    self.iconShadow.translatesAutoresizingMaskIntoConstraints = NO;
    self.iconShadow.layer.shadowOffset = CGSizeMake(0, 4);
    self.iconShadow.layer.shadowRadius = 10;
    self.vdtBrandIcon = [UIImageView new];
    self.vdtBrandIcon.translatesAutoresizingMaskIntoConstraints = NO;
    self.vdtBrandIcon.contentMode = UIViewContentModeScaleAspectFill;
    self.vdtBrandIcon.layer.cornerRadius = 14;
    self.vdtBrandIcon.layer.cornerCurve = kCACornerCurveContinuous;
    // No layer border: the PNG carries its own squircle, whose corner is rounder than any
    // CALayer radius, so a border drew a translucent ring outside the art at the corners.
    self.vdtBrandIcon.clipsToBounds = YES;
    // 512 px source: the 28/56/84 px PNGs are list-icon sizes and blur at hero size.
    UIImage *brand = [UIImage imageNamed:@"Vedette512" inBundle:[NSBundle bundleForClass:self.class]
        compatibleWithTraitCollection:nil]
        ?: [UIImage imageNamed:@"Vedette" inBundle:[NSBundle bundleForClass:self.class]
        compatibleWithTraitCollection:nil];
    self.vdtBrandIcon.image = brand ?: VDTBrandIcon(60);
    [self.iconShadow addSubview:self.vdtBrandIcon];

    self.vdtTitle = [UILabel new];
    self.vdtTitle.text = @"Vedette";
    self.vdtTitle.font = VDTFont(VDTTextHeroTitle);
    self.vdtTitle.textColor = VDTColorText();
    self.vdtTitle.adjustsFontForContentSizeCategory = YES;
    self.vdtTitle.numberOfLines = 1;
    self.versionChip = [[VDTChipView alloc] initWithLarge:NO];
    self.titleRow = [[UIStackView alloc] initWithArrangedSubviews:@[self.vdtTitle, self.versionChip]];
    self.titleRow.axis = UILayoutConstraintAxisHorizontal;
    self.titleRow.alignment = UIStackViewAlignmentCenter;
    self.titleRow.spacing = 8;

    self.statusDot = [UIView new];
    self.statusDot.translatesAutoresizingMaskIntoConstraints = NO;
    self.statusDot.layer.cornerRadius = 4;
    self.statusDot.layer.shadowOffset = CGSizeZero;
    self.statusDot.layer.shadowRadius = 4;
    self.statusDot.layer.shadowOpacity = 0.9;
    [NSLayoutConstraint activateConstraints:@[
        [self.statusDot.widthAnchor constraintEqualToConstant:8],
        [self.statusDot.heightAnchor constraintEqualToConstant:8]
    ]];
    self.statusLabel = [UILabel new];
    self.statusLabel.font = VDTFont(VDTTextStatus);
    self.statusLabel.textColor = VDTColorSecondary();
    self.statusLabel.adjustsFontForContentSizeCategory = YES;
    self.statusLabel.numberOfLines = 0;
    UIStackView *statusRow = [[UIStackView alloc] initWithArrangedSubviews:@[self.statusDot, self.statusLabel]];
    statusRow.axis = UILayoutConstraintAxisHorizontal;
    statusRow.alignment = UIStackViewAlignmentCenter;
    statusRow.spacing = 6;

    self.countLabel = [UILabel new];
    self.countLabel.font = VDTFont(VDTTextSubtitle);
    self.countLabel.textColor = VDTColorSecondary();
    self.countLabel.adjustsFontForContentSizeCategory = YES;
    self.countLabel.numberOfLines = 0;

    UIStackView *text = [[UIStackView alloc] initWithArrangedSubviews:@[self.titleRow, statusRow, self.countLabel]];
    text.axis = UILayoutConstraintAxisVertical;
    text.alignment = UIStackViewAlignmentLeading;
    text.spacing = 4;

    self.outer = [[UIStackView alloc] initWithArrangedSubviews:@[self.iconShadow, text]];
    self.outer.axis = UILayoutConstraintAxisHorizontal;
    self.outer.alignment = UIStackViewAlignmentCenter;
    self.outer.spacing = 14;
    self.outer.translatesAutoresizingMaskIntoConstraints = NO;
    [self.contentView addSubview:self.outer];

    [NSLayoutConstraint activateConstraints:@[
        [self.card.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor],
        [self.card.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor],
        [self.card.topAnchor constraintEqualToAnchor:self.contentView.topAnchor],
        [self.card.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor],
        [self.iconShadow.widthAnchor constraintEqualToConstant:60],
        [self.iconShadow.heightAnchor constraintEqualToConstant:60],
        [self.vdtBrandIcon.leadingAnchor constraintEqualToAnchor:self.iconShadow.leadingAnchor],
        [self.vdtBrandIcon.trailingAnchor constraintEqualToAnchor:self.iconShadow.trailingAnchor],
        [self.vdtBrandIcon.topAnchor constraintEqualToAnchor:self.iconShadow.topAnchor],
        [self.vdtBrandIcon.bottomAnchor constraintEqualToAnchor:self.iconShadow.bottomAnchor],
        [self.outer.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:20],
        [self.outer.trailingAnchor constraintLessThanOrEqualToAnchor:self.contentView.trailingAnchor constant:-20],
        [self.outer.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:20],
        [self.outer.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-20]
    ]];
    self.isAccessibilityElement = YES;
    self.accessibilityTraits = UIAccessibilityTraitHeader;
    [self updateLayoutForTraits];
    [self updateHero:specifier];
    return self;
}

- (void)setBackgroundColor:(UIColor *)color {
    // Preferences may restyle the cell before display; the card draws itself.
    (void)color;
    [super setBackgroundColor:UIColor.clearColor];
}

- (void)updateLayoutForTraits {
    BOOL large = UIContentSizeCategoryIsAccessibilityCategory(self.traitCollection.preferredContentSizeCategory);
    self.outer.axis = large ? UILayoutConstraintAxisVertical : UILayoutConstraintAxisHorizontal;
    self.outer.alignment = large ? UIStackViewAlignmentLeading : UIStackViewAlignmentCenter;
    self.titleRow.axis = large ? UILayoutConstraintAxisVertical : UILayoutConstraintAxisHorizontal;
    self.titleRow.alignment = large ? UIStackViewAlignmentLeading : UIStackViewAlignmentCenter;
    UITraitCollection *traits = self.traitCollection;
    BOOL dark = traits.userInterfaceStyle == UIUserInterfaceStyleDark;
    self.iconShadow.layer.shadowColor = [VDTColorAccentStrong() resolvedColorWithTraitCollection:traits].CGColor;
    self.iconShadow.layer.shadowOpacity = (dark ? 0.40 : 0.25) * (self.vdtPaused ? 0.4 : 1);
    UIColor *dot = [VDTToneColor(self.statusTone) resolvedColorWithTraitCollection:traits];
    self.statusDot.backgroundColor = dot;
    self.statusDot.layer.shadowColor = dot.CGColor;
}

- (void)updateHero:(PSSpecifier *)specifier {
    NSString *version = [specifier propertyForKey:@"heroVersion"];
    [self.versionChip setText:version.length ? version : nil tone:VDTToneNeutral dot:NO busy:NO];
    VDTHeroStatus status = (VDTHeroStatus)[[specifier propertyForKey:@"heroStatus"] integerValue];
    NSInteger count = [[specifier propertyForKey:@"heroRuleCount"] integerValue];
    NSString *statusText = nil;
    switch (status) {
        case VDTHeroStatusActive: statusText = VDTLoc(self.class, @"Rules are active"); self.statusTone = VDTToneOK; break;
        case VDTHeroStatusPaused: statusText = VDTLoc(self.class, @"Paused"); self.statusTone = VDTToneWarning; break;
        case VDTHeroStatusEmpty: statusText = VDTLoc(self.class, @"No rules enabled"); self.statusTone = VDTToneNeutral; break;
    }
    self.statusLabel.text = statusText;
    // Like libhooker's hero: the brand icon dims while Vedette is paused.
    BOOL paused = status == VDTHeroStatusPaused;
    self.vdtBrandIcon.alpha = paused ? 0.75 : 1;
    self.vdtPaused = paused;
    self.countLabel.text = [NSString stringWithFormat:VDTLoc(self.class, @"%ld rules enabled"), (long)count];
    self.countLabel.hidden = count <= 0;
    [self updateLayoutForTraits];
    NSMutableArray *parts = [NSMutableArray arrayWithObject:@"Vedette"];
    if (version.length) [parts addObject:[NSString stringWithFormat:VDTLoc(self.class, @"Version %@"), version]];
    if (statusText.length) [parts addObject:statusText];
    if (!self.countLabel.hidden) [parts addObject:self.countLabel.text];
    self.accessibilityLabel = [parts componentsJoinedByString:@", "];
}

- (void)refreshCellContentsWithSpecifier:(PSSpecifier *)specifier {
    [super refreshCellContentsWithSpecifier:specifier];
    [self updateHero:specifier];
}

- (void)traitCollectionDidChange:(UITraitCollection *)previous {
    [super traitCollectionDidChange:previous];
    [self updateLayoutForTraits];
}
@end
