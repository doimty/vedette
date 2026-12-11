// Copyright (c) 2026 Vedette contributors. SPDX-License-Identifier: GPL-3.0-only
#import "VDTColophonView.h"
#import "VDTTheme.h"
#import "VDTLocalization.h"
#import "VDTHeaderCell.h"
#include <sys/utsname.h>

static NSString *const VDTRepositoryURL = @"https://doimty.github.io/";
static NSString *const VDTDeveloperURL = @"https://github.com/doimty";

static void VDTOpenURLString(NSString *string) {
    NSURL *url = [NSURL URLWithString:string];
    if (url) [[UIApplication sharedApplication] openURL:url options:@{} completionHandler:nil];
}

@implementation VDTColophonView {
    UILabel *_caption;
    UIStackView *_stack;
    NSString *_version;
}

- (instancetype)initWithSpecifier:(PSSpecifier *)specifier {
    (void)specifier;
    if (!(self = [super initWithFrame:CGRectZero])) return nil;
    _caption = [UILabel new];
    _caption.font = VDTFont(VDTTextCaption);
    _caption.textColor = VDTColorTertiary();
    _caption.textAlignment = NSTextAlignmentCenter;
    _caption.numberOfLines = 0;
    _caption.adjustsFontForContentSizeCategory = YES;
    _caption.userInteractionEnabled = YES;
    _caption.isAccessibilityElement = YES;
    _caption.accessibilityHint = VDTLoc(self.class, @"Long press to copy diagnostic info");
    [_caption addGestureRecognizer:[[UILongPressGestureRecognizer alloc] initWithTarget:self
        action:@selector(copyDiagnostics:)]];
    _caption.accessibilityCustomActions = @[[[UIAccessibilityCustomAction alloc]
        initWithName:VDTLoc(self.class, @"Copy diagnostic info") target:self selector:@selector(copyDiagnosticsAction)]];

    UIButton *repository = [self linkButtonWithTitle:VDTLoc(self.class, @"Repository")];
    repository.menu = [self repositoryMenu];
    repository.showsMenuAsPrimaryAction = YES;
    UIButton *developer = [self linkButtonWithTitle:VDTLoc(self.class, @"Developer")];
    [developer addTarget:self action:@selector(openDeveloper) forControlEvents:UIControlEventTouchUpInside];
    UILabel *separator = [UILabel new];
    separator.text = @"·";
    separator.font = VDTFont(VDTTextLink);
    separator.textColor = VDTColorTertiary();
    separator.isAccessibilityElement = NO;
    UIStackView *links = [[UIStackView alloc] initWithArrangedSubviews:@[repository, separator, developer]];
    links.axis = UILayoutConstraintAxisHorizontal;
    links.alignment = UIStackViewAlignmentCenter;
    links.spacing = 4;

    _stack = [[UIStackView alloc] initWithArrangedSubviews:@[_caption, links]];
    _stack.axis = UILayoutConstraintAxisVertical;
    _stack.alignment = UIStackViewAlignmentCenter;
    _stack.spacing = 2;
    _stack.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:_stack];
    [NSLayoutConstraint activateConstraints:@[
        [_stack.leadingAnchor constraintGreaterThanOrEqualToAnchor:self.layoutMarginsGuide.leadingAnchor],
        [_stack.trailingAnchor constraintLessThanOrEqualToAnchor:self.layoutMarginsGuide.trailingAnchor],
        [_stack.centerXAnchor constraintEqualToAnchor:self.centerXAnchor],
        [_stack.topAnchor constraintEqualToAnchor:self.topAnchor constant:24],
        [_stack.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-24],
        [_caption.widthAnchor constraintLessThanOrEqualToAnchor:self.widthAnchor constant:-32]
    ]];
    [self applyVersion:nil];
    __weak typeof(self) weakSelf = self;
    VDTLoadPackageVersion(^(NSString *version) {
        [weakSelf applyVersion:version];
    });
    return self;
}

- (UIButton *)linkButtonWithTitle:(NSString *)title {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    [button setTitle:title forState:UIControlStateNormal];
    button.titleLabel.font = VDTFont(VDTTextLink);
    button.titleLabel.adjustsFontForContentSizeCategory = YES;
    button.tintColor = VDTColorAccent();
    [button setTitleColor:VDTColorAccent() forState:UIControlStateNormal];
    button.translatesAutoresizingMaskIntoConstraints = NO;
    // 44 pt minimum hit target in both directions.
    [NSLayoutConstraint activateConstraints:@[
        [button.heightAnchor constraintGreaterThanOrEqualToConstant:44],
        [button.widthAnchor constraintGreaterThanOrEqualToConstant:44]
    ]];
    return button;
}

- (UIMenu *)repositoryMenu {
    NSString *encoded = VDTRepositoryURL;
    UIAction *sileo = [UIAction actionWithTitle:VDTLoc(self.class, @"Add to Sileo") image:nil identifier:nil
        handler:^(__kindof UIAction *action) { (void)action; VDTOpenURLString([@"sileo://source/" stringByAppendingString:encoded]); }];
    UIAction *zebra = [UIAction actionWithTitle:VDTLoc(self.class, @"Add to Zebra") image:nil identifier:nil
        handler:^(__kindof UIAction *action) { (void)action; VDTOpenURLString([@"zbra://sources/add/" stringByAppendingString:encoded]); }];
    UIAction *safari = [UIAction actionWithTitle:VDTLoc(self.class, @"Open in Safari")
        image:[UIImage systemImageNamed:@"safari"] identifier:nil
        handler:^(__kindof UIAction *action) { (void)action; VDTOpenURLString(encoded); }];
    UIAction *copy = [UIAction actionWithTitle:VDTLoc(self.class, @"Copy Address")
        image:[UIImage systemImageNamed:@"doc.on.doc"] identifier:nil
        handler:^(__kindof UIAction *action) {
            (void)action;
            UIPasteboard.generalPasteboard.string = encoded;
            VDTHaptic(UINotificationFeedbackTypeSuccess);
        }];
    return [UIMenu menuWithTitle:VDTRepositoryURL children:@[sileo, zebra, safari, copy]];
}

- (void)openDeveloper {
    VDTOpenURLString(VDTDeveloperURL);
}

- (void)applyVersion:(NSString *)version {
    _version = [version copy];
    NSString *label = version.length ? [NSString stringWithFormat:@"Vedette %@", version] : @"Vedette";
    _caption.text = [NSString stringWithFormat:VDTLoc(self.class, @"%@ · GPLv3 · by doimty"), label];
    _caption.accessibilityLabel = _caption.text;
    [self setNeedsLayout];
}

- (NSString *)diagnosticText {
    struct utsname info = {};
    NSString *machine = uname(&info) == 0 ? [NSString stringWithUTF8String:info.machine] : nil;
    return [NSString stringWithFormat:@"Vedette %@ · iOS %@ · %@", _version ?: @"?",
        UIDevice.currentDevice.systemVersion ?: @"?", machine ?: UIDevice.currentDevice.model];
}

- (BOOL)copyDiagnosticsAction {
    UIPasteboard.generalPasteboard.string = [self diagnosticText];
    VDTHaptic(UINotificationFeedbackTypeSuccess);
    UIAccessibilityPostNotification(UIAccessibilityAnnouncementNotification, VDTLoc(self.class, @"Copied diagnostic info"));
    return YES;
}

- (void)copyDiagnostics:(UILongPressGestureRecognizer *)gesture {
    if (gesture.state == UIGestureRecognizerStateBegan) [self copyDiagnosticsAction];
}

- (CGFloat)preferredHeightForWidth:(CGFloat)width {
    CGSize fitted = [self systemLayoutSizeFittingSize:CGSizeMake(MAX(width, 1), UILayoutFittingCompressedSize.height)
        withHorizontalFittingPriority:UILayoutPriorityRequired verticalFittingPriority:UILayoutPriorityFittingSizeLevel];
    return ceil(MAX(fitted.height, 24 + 17 + 2 + 44 + 24));
}

- (CGFloat)preferredHeightForWidth:(CGFloat)width inTableView:(UITableView *)tableView {
    (void)tableView;
    return [self preferredHeightForWidth:width];
}
@end
