// GPLv3, like Vedette. Native header-cell composition informed by the
// GPLv3 Kayoko / PullOver X preferences from mlgm66; see UI_REFERENCES.md.
// Vedette implementation: scalable type and unbounded, measured text height.
#import "VDTHeaderCell.h"
#import "VDTStyle.h"
#import "../Common.h"
#import <QuartzCore/QuartzCore.h>

static UIFont *VDTTitleFont(BOOL standalone) {
    return [[UIFontMetrics metricsForTextStyle:standalone ? UIFontTextStyleTitle1 : UIFontTextStyleTitle2]
        scaledFontForFont:[UIFont systemFontOfSize:standalone ? 28 : 22 weight:UIFontWeightSemibold]];
}
static UIFont *VDTSubtitleFont(BOOL standalone) {
    return [UIFont preferredFontForTextStyle:standalone ? UIFontTextStyleSubheadline : UIFontTextStyleFootnote];
}

PSSpecifier *VDTHeaderSpecifier(NSString *title, NSString *subtitle, NSString *symbol) {
    PSSpecifier *header = [PSSpecifier preferenceSpecifierNamed:@"" target:nil set:nil get:nil
        detail:nil cell:PSStaticTextCell edit:nil];
    [header setProperty:VDTHeaderCell.class forKey:@"cellClass"];
    [header setProperty:@YES forKey:@"vdtHeader"];
    [header setProperty:title ?: @"" forKey:@"headerTitle"];
    [header setProperty:subtitle ?: @"" forKey:@"headerSubtitle"];
    [header setProperty:symbol ?: @"shield.lefthalf.filled" forKey:@"headerSymbol"];
    return header;
}

PSSpecifier *VDTStandaloneHeaderSpecifier(NSString *title, NSString *subtitle, NSString *symbol) {
    PSSpecifier *header = VDTHeaderSpecifier(title, subtitle, symbol);
    [header setProperty:@YES forKey:@"headerStandalone"];
    return header;
}

// dpkg's status database is the source of truth for the installed package;
// the bundle's Info.plist version is only a fallback.
static NSString *VDTInstalledPackageVersion(void) {
    NSData *status = [NSData dataWithContentsOfFile:VDT_JBROOT_PATH("/var/lib/dpkg/status")
        options:NSDataReadingMappedIfSafe error:nil];
    NSData *stanza = [@"Package: com.doimty.vedette\n" dataUsingEncoding:NSUTF8StringEncoding];
    NSRange found = status.length ? [status rangeOfData:stanza options:0 range:NSMakeRange(0, status.length)]
        : NSMakeRange(NSNotFound, 0);
    // A match must start a stanza, not be the tail of a longer package name.
    while (found.location != NSNotFound && found.location > 0 &&
           ((const char *)status.bytes)[found.location - 1] != '\n') {
        NSUInteger next = NSMaxRange(found);
        found = [status rangeOfData:stanza options:0 range:NSMakeRange(next, status.length - next)];
    }
    if (found.location != NSNotFound) {
        NSUInteger start = NSMaxRange(found);
        NSRange end = [status rangeOfData:[@"\n\n" dataUsingEncoding:NSUTF8StringEncoding] options:0
            range:NSMakeRange(start, status.length - start)];
        NSUInteger length = (end.location == NSNotFound ? status.length : end.location) - start;
        NSString *fields = [[NSString alloc] initWithData:[status subdataWithRange:NSMakeRange(start, length)]
            encoding:NSUTF8StringEncoding];
        for (NSString *line in [fields componentsSeparatedByString:@"\n"]) {
            if (![line hasPrefix:@"Version:"]) continue;
            NSString *version = [[line substringFromIndex:8]
                stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
            if (version.length) return version;
        }
    }
    id bundleVersion = [NSBundle bundleForClass:VDTHeaderCell.class].infoDictionary[@"CFBundleShortVersionString"];
    return [bundleVersion isKindOfClass:NSString.class] && [bundleVersion length] ? bundleVersion : nil;
}

void VDTLoadPackageVersion(void (^completion)(NSString *version)) {
    static NSString *resolved;
    static BOOL done;
    if (done) {
        if (completion) completion(resolved);
        return;
    }
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSString *version = nil;
        @autoreleasepool { version = VDTInstalledPackageVersion(); }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!done) {
                resolved = [version copy];
                done = YES;
            }
            if (completion) completion(resolved);
        });
    });
}

@interface VDTHeaderCell ()
@property(nonatomic, strong) UILabel *brandTitle;
@property(nonatomic, strong) UILabel *brandSubtitle;
@property(nonatomic, strong) UILabel *brandVersion;
@property(nonatomic, strong) UIImageView *brandIcon;
@property(nonatomic, strong) UIStackView *textStack;
@property(nonatomic, strong) UIStackView *row;
@property(nonatomic, strong) NSLayoutConstraint *iconWidth;
@property(nonatomic, strong) NSLayoutConstraint *iconHeight;
@property(nonatomic) BOOL standalone;
@end

@implementation VDTHeaderCell
- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)identifier specifier:(PSSpecifier *)specifier {
    self = [super initWithStyle:style reuseIdentifier:identifier specifier:specifier];
    if (!self) return nil;
    self.selectionStyle = UITableViewCellSelectionStyleNone;
    self.textLabel.hidden = YES;
    self.brandIcon = [UIImageView new];
    self.brandIcon.contentMode = UIViewContentModeScaleAspectFit;
    self.brandIcon.layer.cornerCurve = kCACornerCurveContinuous;
    self.brandIcon.clipsToBounds = YES;
    self.brandIcon.isAccessibilityElement = NO;
    self.iconWidth = [self.brandIcon.widthAnchor constraintEqualToConstant:48];
    self.iconHeight = [self.brandIcon.heightAnchor constraintEqualToConstant:48];
    self.iconWidth.active = YES;
    self.iconHeight.active = YES;
    self.brandTitle = [UILabel new];
    self.brandSubtitle = [UILabel new];
    self.brandVersion = [UILabel new];
    for (UILabel *label in @[self.brandTitle, self.brandSubtitle, self.brandVersion]) {
        label.numberOfLines = 0;
        label.adjustsFontForContentSizeCategory = YES;
    }
    self.brandTitle.textColor = UIColor.labelColor;
    self.brandTitle.accessibilityTraits |= UIAccessibilityTraitHeader;
    self.brandSubtitle.textColor = UIColor.secondaryLabelColor;
    self.brandVersion.textColor = UIColor.tertiaryLabelColor;
    self.brandVersion.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    UIStackView *text = [[UIStackView alloc] initWithArrangedSubviews:@[self.brandTitle, self.brandSubtitle, self.brandVersion]];
    text.axis = UILayoutConstraintAxisVertical;
    text.spacing = 4;
    self.textStack = text;
    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[self.brandIcon, text]];
    row.axis = UILayoutConstraintAxisHorizontal;
    row.alignment = UIStackViewAlignmentCenter;
    row.spacing = 14;
    row.translatesAutoresizingMaskIntoConstraints = NO;
    self.row = row;
    [self.contentView addSubview:row];
    [NSLayoutConstraint activateConstraints:@[
        [row.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:16],
        [row.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-16],
        [row.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:20],
        [row.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-20]
    ]];
    [self updateHeader:specifier];
    return self;
}

- (void)applyLayout:(BOOL)standalone {
    self.standalone = standalone;
    CGFloat side = standalone ? 64 : 48;
    self.iconWidth.constant = side;
    self.iconHeight.constant = side;
    // Same continuous squircle proportion as a home screen icon.
    self.brandIcon.layer.cornerRadius = side * 0.225;
    self.row.axis = standalone ? UILayoutConstraintAxisVertical : UILayoutConstraintAxisHorizontal;
    self.row.spacing = standalone ? 12 : 14;
    self.textStack.alignment = standalone ? UIStackViewAlignmentCenter : UIStackViewAlignmentFill;
    NSTextAlignment alignment = standalone ? NSTextAlignmentCenter : NSTextAlignmentNatural;
    for (UILabel *label in @[self.brandTitle, self.brandSubtitle, self.brandVersion]) label.textAlignment = alignment;
    self.brandTitle.font = VDTTitleFont(standalone);
    self.brandSubtitle.font = VDTSubtitleFont(standalone);
    // The root header floats on the grouped background instead of a card.
    self.backgroundConfiguration = standalone ? [UIBackgroundConfiguration clearConfiguration] : nil;
    self.backgroundColor = standalone ? UIColor.clearColor : UIColor.secondarySystemGroupedBackgroundColor;
}

- (void)setBackgroundColor:(UIColor *)color {
    // Preferences may restyle cells before display; keep the standalone header clear.
    [super setBackgroundColor:self.standalone ? UIColor.clearColor : color];
}

- (void)updateHeader:(PSSpecifier *)specifier {
    [self applyLayout:[[specifier propertyForKey:@"headerStandalone"] boolValue]];
    self.brandTitle.text = [specifier propertyForKey:@"headerTitle"];
    self.brandSubtitle.text = [specifier propertyForKey:@"headerSubtitle"];
    NSString *version = [specifier propertyForKey:@"headerVersion"];
    self.brandVersion.text = version.length ? version : nil;
    self.brandVersion.hidden = version.length == 0;
    NSString *symbol = [specifier propertyForKey:@"headerSymbol"];
    UIImage *image = nil;
    if ([symbol isEqualToString:@"vedette"]) {
        image = [UIImage imageNamed:@"Vedette" inBundle:[NSBundle bundleForClass:self.class] compatibleWithTraitCollection:nil];
    }
    self.brandIcon.image = image ?: VDTSettingsSymbol(symbol);
    self.brandIcon.tintColor = VDTAccentColor();
}

- (void)refreshCellContentsWithSpecifier:(PSSpecifier *)specifier {
    [super refreshCellContentsWithSpecifier:specifier];
    [self updateHeader:specifier];
}
@end
