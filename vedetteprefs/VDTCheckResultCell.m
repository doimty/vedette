// Copyright (c) 2026 Vedette contributors. SPDX-License-Identifier: GPL-3.0-only
#import "VDTCheckResultCell.h"
#import "VDTCheckDetailsController.h"
#import "VDTCheckSummaryCell.h"
#import "VDTChipView.h"
#import "VDTStyle.h"
#import "VDTLocalization.h"

UIColor *VDTCheckStateColor(NSString *tone) {
    // Success is green, never the brand accent; all tones pass 4.5:1.
    if ([tone isEqual:@"ok"]) return VDTToneColor(VDTToneOK);
    if ([tone isEqual:@"warning"]) return VDTToneColor(VDTToneWarning);
    if ([tone isEqual:@"plain"]) return VDTColorText();
    return VDTColorSecondary();
}

PSSpecifier *VDTCheckResultSpecifier(NSDictionary *model) {
    NSString *title = [model[@"title"] isKindOfClass:NSString.class] ? model[@"title"] : @"";
    PSSpecifier *row = [PSSpecifier preferenceSpecifierNamed:title target:nil set:nil get:nil
        detail:VDTCheckDetailsController.class cell:PSLinkCell edit:nil];
    [row setProperty:VDTCheckResultCell.class forKey:@"cellClass"];
    [row setProperty:@YES forKey:@"vdtCheckResult"];
    [row setProperty:[model copy] forKey:@"vdtCheckModel"];
    return row;
}

@interface VDTCheckResultCell ()
@property(nonatomic, strong) UIImageView *tile;
@property(nonatomic, strong) UILabel *checkTitle;
@property(nonatomic, strong) VDTChipView *chip;
@property(nonatomic, strong) UIView *statusSpacer;
@property(nonatomic, strong) UIStackView *heading;
@property(nonatomic, strong) UIStackView *row;
@end

@implementation VDTCheckResultCell
- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)identifier specifier:(PSSpecifier *)specifier {
    self = [super initWithStyle:style reuseIdentifier:identifier specifier:specifier];
    if (!self) return nil;
    self.selectionStyle = UITableViewCellSelectionStyleDefault;
    self.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    self.contentView.preservesSuperviewLayoutMargins = YES;
    self.textLabel.hidden = YES;
    self.detailTextLabel.hidden = YES;
    self.tile = [UIImageView new];
    self.tile.translatesAutoresizingMaskIntoConstraints = NO;
    self.tile.isAccessibilityElement = NO;
    [NSLayoutConstraint activateConstraints:@[
        [self.tile.widthAnchor constraintEqualToConstant:VDTTileSide],
        [self.tile.heightAnchor constraintEqualToConstant:VDTTileSide]
    ]];
    self.checkTitle = [UILabel new];
    self.checkTitle.numberOfLines = 0;
    self.checkTitle.adjustsFontForContentSizeCategory = YES;
    self.checkTitle.isAccessibilityElement = NO;
    self.checkTitle.font = VDTFont(VDTTextRowTitle);
    self.checkTitle.textColor = VDTColorText();
    [self.checkTitle setContentHuggingPriority:UILayoutPriorityDefaultHigh forAxis:UILayoutConstraintAxisHorizontal];
    self.chip = [[VDTChipView alloc] initWithLarge:NO];
    self.chip.isAccessibilityElement = NO;
    self.statusSpacer = [UIView new];
    self.statusSpacer.isAccessibilityElement = NO;
    [self.statusSpacer setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
    self.heading = [[UIStackView alloc] initWithArrangedSubviews:@[self.checkTitle, self.statusSpacer, self.chip]];
    self.heading.spacing = 12;
    self.heading.alignment = UIStackViewAlignmentCenter;
    self.row = [[UIStackView alloc] initWithArrangedSubviews:@[self.tile, self.heading]];
    self.row.axis = UILayoutConstraintAxisHorizontal;
    self.row.alignment = UIStackViewAlignmentCenter;
    self.row.spacing = 12;
    self.row.translatesAutoresizingMaskIntoConstraints = NO;
    [self.contentView addSubview:self.row];
    UILayoutGuide *margins = self.contentView.layoutMarginsGuide;
    [NSLayoutConstraint activateConstraints:@[
        [self.row.leadingAnchor constraintEqualToAnchor:margins.leadingAnchor],
        [self.row.trailingAnchor constraintEqualToAnchor:margins.trailingAnchor],
        [self.row.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:11],
        [self.row.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-11]
    ]];
    [self updateHeadingLayout];
    [self updateCheck:specifier];
    return self;
}
- (void)updateHeadingForWidth:(CGFloat)width {
    CGFloat available = MAX(0, width - self.contentView.directionalLayoutMargins.leading
        - self.contentView.directionalLayoutMargins.trailing - VDTTileSide - 12);
    CGFloat needed = [self.checkTitle sizeThatFits:CGSizeMake(CGFLOAT_MAX, CGFLOAT_MAX)].width
        + [self.chip systemLayoutSizeFittingSize:UILayoutFittingCompressedSize].width + 12;
    // Accessibility sizes (or a heading that cannot fit) stack the chip below.
    BOOL large = UIContentSizeCategoryIsAccessibilityCategory(self.traitCollection.preferredContentSizeCategory)
        || (available > 0 && needed > available);
    self.heading.axis = large ? UILayoutConstraintAxisVertical : UILayoutConstraintAxisHorizontal;
    self.heading.alignment = large ? UIStackViewAlignmentLeading : UIStackViewAlignmentCenter;
    self.heading.spacing = large ? 6 : 12;
    self.statusSpacer.hidden = large;
}
- (void)updateHeadingLayout { [self updateHeadingForWidth:self.contentView.bounds.size.width]; }
- (void)layoutSubviews {
    [super layoutSubviews];
    [self updateHeadingLayout];
}
- (CGSize)systemLayoutSizeFittingSize:(CGSize)size withHorizontalFittingPriority:(UILayoutPriority)horizontal
    verticalFittingPriority:(UILayoutPriority)vertical {
    // UIKit reserves space for its native disclosure accessory. Use that
    // measured reservation when estimating whether the heading must wrap.
    CGFloat accessoryWidth = self.contentView.bounds.size.width > 0
        ? MAX(0, self.bounds.size.width - self.contentView.bounds.size.width) : 0;
    [self updateHeadingForWidth:MAX(0, size.width - accessoryWidth)];
    return [super systemLayoutSizeFittingSize:size withHorizontalFittingPriority:horizontal verticalFittingPriority:vertical];
}
- (void)traitCollectionDidChange:(UITraitCollection *)previous {
    [super traitCollectionDidChange:previous];
    [self updateHeadingLayout];
}
- (void)updateCheck:(PSSpecifier *)specifier {
    NSDictionary *model = [specifier propertyForKey:@"vdtCheckModel"];
    if (![model isKindOfClass:NSDictionary.class]) model = @{};
    NSString *symbol = [specifier propertyForKey:@"vdtCheckSymbol"];
    self.tile.image = VDTTile(symbol.length ? symbol : @"checkmark.seal", VDTToneAccent, VDTTileSide);
    self.checkTitle.text = [model[@"title"] isKindOfClass:NSString.class] ? model[@"title"] : @"";
    NSString *state = [model[@"compactState"] isKindOfClass:NSString.class] ? model[@"compactState"] : @"";
    NSString *chipText = VDTSummaryChipText(model, self.class);
    [self.chip setText:chipText tone:VDTCheckToneForModel(model) dot:YES busy:[model[@"compactBusy"] boolValue]];
    [self updateHeadingLayout];
    self.isAccessibilityElement = YES;
    self.accessibilityLabel = self.checkTitle.text;
    self.accessibilityValue = state.length && ![chipText isEqual:state]
        ? [NSString stringWithFormat:@"%@, %@", chipText, state] : chipText;
    self.accessibilityHint = VDTLoc(self.class, @"Check details");
    self.accessibilityTraits = UIAccessibilityTraitButton;
}
- (void)prepareForReuse {
    [super prepareForReuse];
    self.checkTitle.text = @"";
    [self.chip setText:@"" tone:VDTToneNeutral dot:NO busy:NO];
    self.accessibilityLabel = nil; self.accessibilityValue = nil;
}
- (void)refreshCellContentsWithSpecifier:(PSSpecifier *)specifier {
    [super refreshCellContentsWithSpecifier:specifier];
    [self updateCheck:specifier];
}
@end
