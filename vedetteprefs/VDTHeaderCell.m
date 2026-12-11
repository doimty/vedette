// GPLv3, like Vedette. Native header-cell composition informed by the
// GPLv3 Kayoko / PullOver X preferences from mlgm66; see UI_REFERENCES.md.
// Vedette implementation: centred process header, scalable type, measured
// text height, system font only.
#import "VDTHeaderCell.h"
#import "VDTStyle.h"
#import "VDTChipView.h"
#import "VDTLocalization.h"
#import "../Common.h"
#import <QuartzCore/QuartzCore.h>

// Private UIKit icon lookup, the same call AltList 9db09f9 uses for app rows.
@interface UIImage (VDTHeaderApplicationIcon)
+ (instancetype)_applicationIconImageForBundleIdentifier:(NSString *)bundleIdentifier format:(int)format scale:(CGFloat)scale;
@end

static const CGFloat VDTHeaderIconSide = 84;

PSSpecifier *VDTHeaderSpecifier(NSString *title, NSString *subtitle, NSString *symbol) {
    PSSpecifier *header = [PSSpecifier preferenceSpecifierNamed:@"" target:nil set:nil get:nil
        detail:nil cell:PSStaticTextCell edit:nil];
    [header setProperty:VDTHeaderCell.class forKey:@"cellClass"];
    [header setProperty:@YES forKey:@"vdtHeader"];
    [header setProperty:title ?: @"" forKey:@"headerTitle"];
    [header setProperty:subtitle ?: @"" forKey:@"headerSubtitle"];
    [header setProperty:symbol ?: @"gearshape.2.fill" forKey:@"headerSymbol"];
    return header;
}

PSSpecifier *VDTStandaloneHeaderSpecifier(NSString *title, NSString *subtitle, NSString *symbol) {
    return VDTHeaderSpecifier(title, subtitle, symbol);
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

static NSCache<NSString *, UIImage *> *VDTHeaderIconCache(void) {
    static NSCache *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ cache = [NSCache new]; });
    return cache;
}

@interface VDTHeaderCell ()
@property(nonatomic, strong) UIImageView *brandIcon;
@property(nonatomic, strong) UILabel *brandTitle;
@property(nonatomic, strong) UILabel *brandSubtitle;
@property(nonatomic, strong) UIStackView *chipRow;
@property(nonatomic, strong) UIStackView *column;
@property(nonatomic, copy) NSString *iconIdentifier;
@end

@implementation VDTHeaderCell
- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)identifier specifier:(PSSpecifier *)specifier {
    self = [super initWithStyle:style reuseIdentifier:identifier specifier:specifier];
    if (!self) return nil;
    self.selectionStyle = UITableViewCellSelectionStyleNone;
    self.backgroundConfiguration = [UIBackgroundConfiguration clearConfiguration];
    self.backgroundColor = UIColor.clearColor;
    self.separatorInset = UIEdgeInsetsMake(0, 10000, 0, 0);
    self.textLabel.hidden = YES;
    self.detailTextLabel.hidden = YES;

    self.brandIcon = [UIImageView new];
    self.brandIcon.contentMode = UIViewContentModeScaleAspectFill;
    self.brandIcon.layer.cornerRadius = VDTHeaderIconSide * 0.225;
    self.brandIcon.layer.cornerCurve = kCACornerCurveContinuous;
    self.brandIcon.clipsToBounds = YES;
    self.brandIcon.isAccessibilityElement = NO;
    self.brandIcon.translatesAutoresizingMaskIntoConstraints = NO;
    [NSLayoutConstraint activateConstraints:@[
        [self.brandIcon.widthAnchor constraintEqualToConstant:VDTHeaderIconSide],
        [self.brandIcon.heightAnchor constraintEqualToConstant:VDTHeaderIconSide]
    ]];

    self.brandTitle = [UILabel new];
    self.brandTitle.font = VDTFont(VDTTextPageTitle);
    self.brandTitle.textColor = VDTColorText();
    self.brandTitle.textAlignment = NSTextAlignmentCenter;
    self.brandTitle.numberOfLines = 2;
    self.brandTitle.adjustsFontForContentSizeCategory = YES;
    self.brandTitle.accessibilityTraits = UIAccessibilityTraitHeader;

    self.brandSubtitle = [UILabel new];
    self.brandSubtitle.font = VDTFont(VDTTextSubtitle);
    self.brandSubtitle.textColor = VDTColorSecondary();
    self.brandSubtitle.textAlignment = NSTextAlignmentCenter;
    self.brandSubtitle.numberOfLines = 1;
    self.brandSubtitle.lineBreakMode = NSLineBreakByTruncatingMiddle;
    self.brandSubtitle.adjustsFontForContentSizeCategory = YES;
    self.brandSubtitle.userInteractionEnabled = YES;
    self.brandSubtitle.accessibilityHint = VDTLoc(VDTHeaderCell.class, @"Long press to copy");
    UILongPressGestureRecognizer *copy = [[UILongPressGestureRecognizer alloc] initWithTarget:self
        action:@selector(copyIdentifier:)];
    [self.brandSubtitle addGestureRecognizer:copy];

    self.chipRow = [UIStackView new];
    self.chipRow.axis = UILayoutConstraintAxisHorizontal;
    self.chipRow.alignment = UIStackViewAlignmentCenter;
    self.chipRow.spacing = 6;

    self.column = [[UIStackView alloc] initWithArrangedSubviews:@[self.brandIcon, self.brandTitle,
        self.brandSubtitle, self.chipRow]];
    self.column.axis = UILayoutConstraintAxisVertical;
    self.column.alignment = UIStackViewAlignmentCenter;
    self.column.spacing = 0;
    [self.column setCustomSpacing:12 afterView:self.brandIcon];
    [self.column setCustomSpacing:3 afterView:self.brandTitle];
    [self.column setCustomSpacing:10 afterView:self.brandSubtitle];
    self.column.translatesAutoresizingMaskIntoConstraints = NO;
    [self.contentView addSubview:self.column];
    [NSLayoutConstraint activateConstraints:@[
        [self.column.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:16],
        [self.column.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-16],
        [self.column.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:12],
        [self.column.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-16],
        [self.brandTitle.widthAnchor constraintLessThanOrEqualToAnchor:self.column.widthAnchor],
        [self.brandSubtitle.widthAnchor constraintLessThanOrEqualToAnchor:self.column.widthAnchor],
        [self.chipRow.widthAnchor constraintLessThanOrEqualToAnchor:self.column.widthAnchor]
    ]];
    [self updateHeader:specifier];
    return self;
}

- (void)setBackgroundColor:(UIColor *)color {
    (void)color;
    [super setBackgroundColor:UIColor.clearColor];
}

- (void)copyIdentifier:(UILongPressGestureRecognizer *)gesture {
    if (gesture.state != UIGestureRecognizerStateBegan || self.brandSubtitle.text.length == 0) return;
    UIPasteboard.generalPasteboard.string = self.brandSubtitle.text;
    VDTHaptic(UINotificationFeedbackTypeSuccess);
    UIAccessibilityPostNotification(UIAccessibilityAnnouncementNotification, VDTLoc(self.class, @"Copied"));
}

- (BOOL)copyIdentifierAction {
    if (self.brandSubtitle.text.length == 0) return NO;
    UIPasteboard.generalPasteboard.string = self.brandSubtitle.text;
    UIAccessibilityPostNotification(UIAccessibilityAnnouncementNotification, VDTLoc(self.class, @"Copied"));
    return YES;
}

- (UIImage *)fallbackIconForSymbol:(NSString *)symbol {
    if ([symbol isEqualToString:@"vedette"]) {
        // 512 px source: the 28/56/84 px PNGs are list-icon sizes and blur at hero size.
        UIImage *brand = [UIImage imageNamed:@"Vedette512" inBundle:[NSBundle bundleForClass:self.class]
            compatibleWithTraitCollection:nil] ?: [UIImage imageNamed:@"Vedette" inBundle:[NSBundle bundleForClass:self.class]
            compatibleWithTraitCollection:nil];
        return brand ?: VDTBrandIcon(VDTHeaderIconSide);
    }
    return VDTTile(symbol.length ? symbol : @"gearshape.2.fill", VDTToneAccent, VDTHeaderIconSide);
}

- (void)loadApplicationIcon:(NSString *)bundleIdentifier fallback:(UIImage *)fallback {
    self.iconIdentifier = bundleIdentifier;
    UIImage *cached = [VDTHeaderIconCache() objectForKey:bundleIdentifier];
    if (cached) { self.brandIcon.image = cached; return; }
    self.brandIcon.image = fallback;
    if (![UIImage respondsToSelector:@selector(_applicationIconImageForBundleIdentifier:format:scale:)]) return;
    CGFloat scale = self.traitCollection.displayScale > 0 ? self.traitCollection.displayScale : 2.0;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        UIImage *icon = nil;
        @autoreleasepool {
            // Format 2 is the 60 pt home-screen icon; drawn down to 84 pt × scale.
            icon = [UIImage _applicationIconImageForBundleIdentifier:bundleIdentifier format:2 scale:scale];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!icon) return;
            [VDTHeaderIconCache() setObject:icon forKey:bundleIdentifier];
            VDTHeaderCell *strongSelf = weakSelf;
            if (strongSelf && [strongSelf.iconIdentifier isEqualToString:bundleIdentifier])
                strongSelf.brandIcon.image = icon;
        });
    });
}

- (void)updateChips:(NSArray *)chips {
    for (UIView *view in [self.chipRow.arrangedSubviews copy]) {
        [self.chipRow removeArrangedSubview:view];
        [view removeFromSuperview];
    }
    BOOL large = UIContentSizeCategoryIsAccessibilityCategory(self.traitCollection.preferredContentSizeCategory);
    self.chipRow.axis = large ? UILayoutConstraintAxisVertical : UILayoutConstraintAxisHorizontal;
    for (id raw in [chips isKindOfClass:NSArray.class] ? chips : @[]) {
        if (![raw isKindOfClass:NSDictionary.class]) continue;
        NSString *text = [raw[@"text"] isKindOfClass:NSString.class] ? raw[@"text"] : nil;
        if (!text.length) continue;
        VDTChipView *chip = [[VDTChipView alloc] initWithLarge:NO];
        [chip setText:text tone:(VDTTone)[raw[@"tone"] integerValue] dot:[raw[@"dot"] boolValue] busy:NO];
        [self.chipRow addArrangedSubview:chip];
    }
    self.chipRow.hidden = self.chipRow.arrangedSubviews.count == 0;
}

- (void)updateHeader:(PSSpecifier *)specifier {
    self.brandTitle.text = [specifier propertyForKey:@"headerTitle"];
    self.brandSubtitle.text = [specifier propertyForKey:@"headerSubtitle"];
    self.brandSubtitle.hidden = self.brandSubtitle.text.length == 0;
    NSString *symbol = [specifier propertyForKey:@"headerSymbol"];
    UIImage *fallback = [self fallbackIconForSymbol:symbol];
    NSString *bundleIdentifier = [specifier propertyForKey:@"headerIconBundleIdentifier"];
    if ([bundleIdentifier isKindOfClass:NSString.class] && bundleIdentifier.length) {
        [self loadApplicationIcon:bundleIdentifier fallback:fallback];
    } else {
        self.iconIdentifier = nil;
        self.brandIcon.image = fallback;
    }
    [self updateChips:[specifier propertyForKey:@"headerChips"]];
    NSMutableArray *parts = [NSMutableArray array];
    if (self.brandTitle.text.length) [parts addObject:self.brandTitle.text];
    if (self.brandSubtitle.text.length) [parts addObject:self.brandSubtitle.text];
    for (UIView *chip in self.chipRow.arrangedSubviews)
        if (chip.accessibilityLabel.length) [parts addObject:chip.accessibilityLabel];
    self.isAccessibilityElement = YES;
    self.accessibilityTraits = UIAccessibilityTraitHeader;
    self.accessibilityLabel = [parts componentsJoinedByString:@", "];
    self.accessibilityCustomActions = self.brandSubtitle.text.length ? @[[[UIAccessibilityCustomAction alloc]
        initWithName:VDTLoc(self.class, @"Copy identifier") target:self selector:@selector(copyIdentifierAction)]] : nil;
}

- (void)refreshCellContentsWithSpecifier:(PSSpecifier *)specifier {
    [super refreshCellContentsWithSpecifier:specifier];
    [self updateHeader:specifier];
}

- (void)traitCollectionDidChange:(UITraitCollection *)previous {
    [super traitCollectionDidChange:previous];
    if (previous && ![previous.preferredContentSizeCategory isEqualToString:self.traitCollection.preferredContentSizeCategory])
        [self updateHeader:self.specifier];
}
@end
