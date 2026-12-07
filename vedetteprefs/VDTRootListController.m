//  Copyright (c) 2021 udevs
//
//  This file is subject to the terms and conditions defined in
//  file 'LICENSE', which is part of this source code package.

#import "VDTRootListController.h"
#import "../VDTShared.h"
#import "VDTLocalization.h"
#import "VDTStyle.h"
#import "VDTHeaderCell.h"
#import "VDTAboutListController.h"
#import "VDTExtensionListController.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import "../VDTEngine.h"
#include <notify.h>
#include <time.h>

// Exported backups larger than this are rejected rather than parsed.
#define VDT_RULES_IMPORT_LIMIT (4 * 1024 * 1024)

// Implemented privately by PSListController; declared in a category so the
// compiler does not expect this class to define it.
@interface PSListController (VDTPrivateIndexPath)
- (NSIndexPath *)indexPathForSpecifier:(PSSpecifier *)specifier;
@end

@interface VDTRootListController () <UIDocumentPickerDelegate> {
    PSSpecifier *_headerSpecifier;
    PSSpecifier *_exportSpecifier;
    PSSpecifier *_enabledGroupSpecifier;
}
@end

static void VDTPostPrefsChanged(void) {
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), (CFStringRef)PREFS_CHANGED_NN, NULL, NULL, YES);
}

// A backup must be a dictionary keyed by strings, carry at least one section
// Vedette writes, and keep every rule section an array.
static BOOL VDTLooksLikeVedetteRules(id rules) {
    if (![rules isKindOfClass:[NSDictionary class]] || [rules count] == 0) return NO;
    NSSet *known = [NSSet setWithArray:@[@"enabled", @"appConfigs", @"daemonConfigs", @"extensionConfigs", @"memoryRules", @"jetsamRules"]];
    BOOL recognized = NO;
    for (id key in (NSDictionary *)rules) {
        if (![key isKindOfClass:[NSString class]]) return NO;
        if ([known containsObject:key]) recognized = YES;
    }
    for (NSString *section in @[@"appConfigs", @"daemonConfigs", @"extensionConfigs", @"memoryRules", @"jetsamRules"]) {
        id value = ((NSDictionary *)rules)[section];
        if (value && ![value isKindOfClass:[NSArray class]]) return NO;
    }
    return recognized;
}

// One-line engine status from vedetted's heartbeat (notify state = UNIX time
// of its last 30 s tick) and its startup diagnostic (VDTEngine.h layout).
// Read when the page is built and again on every appearance; never polled.
static BOOL VDTNotifyState(const char *name, uint64_t *value) {
    int token = NOTIFY_TOKEN_INVALID; uint64_t state = 0;
    BOOL ok = NO;
    if (notify_register_check(name, &token) == NOTIFY_STATUS_OK) {
        ok = notify_get_state(token, &state) == NOTIFY_STATUS_OK;
        notify_cancel(token);
    }
    *value = ok ? state : 0;
    return ok;
}

static NSString *VDTEngineStatusLine(Class owner) {
    uint64_t beat = 0, diagnostic = 0;
    VDTNotifyState(VDT_ENGINE_HEARTBEAT_NN, &beat);
    VDTNotifyState(VDT_ENGINE_DIAGNOSTIC_NN, &diagnostic);
    // Signed ages: a beat a few seconds ahead of this clock must not wrap
    // around to a huge unsigned age and read as "not responding".
    int64_t now = (int64_t)time(NULL);
    int64_t age = beat > 0 && beat < (uint64_t)INT64_MAX ? now - (int64_t)beat : INT64_MAX;
    BOOL alive = age >= -5 && age <= VDT_ENGINE_HEARTBEAT_STALE_SECONDS;
    BOOL diagnosed = diagnostic != 0 && VDTEngineDiagnosticVersion(diagnostic) == VDT_ENGINE_DIAGNOSTIC_VERSION;
    int64_t diagnosticAge = (int64_t)(uint32_t)now - (int64_t)VDTEngineDiagnosticTime(diagnostic);
    BOOL fresh = diagnosed && diagnosticAge >= -5 && diagnosticAge <= VDT_ENGINE_HEARTBEAT_STALE_SECONDS;
    uint32_t state = fresh ? VDTEngineDiagnosticStateOf(diagnostic) : VDTEngineDiagnosticNone;
    if (state == VDTEngineDiagnosticNeedsRoot)
        return [NSString stringWithFormat:VDTLoc(owner, @"Engine: needs root (running as uid %@)"),
                @(VDTEngineDiagnosticEuid(diagnostic))];
    if (!alive) return VDTLoc(owner, @"Engine: not responding (vedetted)");
    switch (state) {
        case VDTEngineDiagnosticChildSupervisor:
            return VDTLoc(owner, @"Engine: running (child-supervisor mode)");
        case VDTEngineDiagnosticLowLimit: {
            uint32_t mb = VDTEngineDiagnosticLimitMB(diagnostic);
            return mb ? [NSString stringWithFormat:VDTLoc(owner, @"Engine: running, memory limit still %@ MB (may be killed by jetsam)"), @(mb)]
                      : VDTLoc(owner, @"Engine: running, memory limit unknown");
        }
        case VDTEngineDiagnosticLimitUnknown:
            return VDTLoc(owner, @"Engine: running, memory limit unknown");
        default:
            return VDTLoc(owner, @"Engine: running");
    }
}

static NSString *VDTEnabledFooter(Class owner) {
    return [NSString stringWithFormat:@"%@\n%@",
        VDTLoc(owner, @"Only individually enabled rules are applied. Turning this off keeps your saved rules."),
        VDTEngineStatusLine(owner)];
}

// Same predicate the export action uses: an empty or missing file has nothing to export.
static BOOL VDTHasSavedRules(void) {
    id rules = [NSDictionary dictionaryWithContentsOfFile:PREFS_PATH];
    return [rules isKindOfClass:[NSDictionary class]] && [rules count] > 0;
}

@implementation VDTRootListController

+ (void)initialize {
    if (self != [VDTRootListController class]) return;
    // Settings runs as mobile and owns the Preferences directory, so it can
    // finish the com.udevs -> com.doimty rename if postinst could not.
    if (VDTMigrateLegacyPrefsIfNeeded()) VDTPostPrefsChanged();
}

- (NSArray *)specifiers {
    if (!_specifiers) {
        NSMutableArray *rootSpecifiers = [[NSMutableArray alloc] init];

        // Inline header (icon left, text right), like the rule page: the
        // standalone centred header took too much vertical space.
        [rootSpecifiers addObject:[PSSpecifier emptyGroupSpecifier]];
        _headerSpecifier = VDTHeaderSpecifier(@"Vedette",
            VDTLoc(self.class, @"Per-process CPU, priority and memory control."), @"vedette");
        [self applyVersionToHeader];
        [rootSpecifiers addObject:_headerSpecifier];

        //Tweak
        PSSpecifier *tweakEnabledGroupSpec = [PSSpecifier preferenceSpecifierNamed:@"" target:nil set:nil get:nil detail:nil cell:PSGroupCell edit:nil];
        [tweakEnabledGroupSpec setProperty:VDTEnabledFooter(self.class) forKey:@"footerText"];
        _enabledGroupSpecifier = tweakEnabledGroupSpec;
        [rootSpecifiers addObject:tweakEnabledGroupSpec];

        PSSpecifier *tweakEnabledSpec = [PSSpecifier preferenceSpecifierNamed:VDTLoc(self.class, @"Enable Vedette") target:self set:@selector(setPreferenceValue:specifier:) get:@selector(readPreferenceValue:) detail:nil cell:PSSwitchCell edit:nil];
        [tweakEnabledSpec setProperty:VDTLoc(self.class, @"Enable Vedette") forKey:@"label"];
        [tweakEnabledSpec setProperty:@"enabled" forKey:@"key"];
        [tweakEnabledSpec setProperty:@YES forKey:@"default"];
        [tweakEnabledSpec setProperty:VEDETTE_IDENTIFIER forKey:@"defaults"];
        [tweakEnabledSpec setProperty:PREFS_CHANGED_NN forKey:@"PostNotification"];
        [tweakEnabledSpec setProperty:VDTIconTile(@"power", VDTAccentColor()) forKey:@"iconImage"];
        [rootSpecifiers addObject:tweakEnabledSpec];

        //Manage
        PSSpecifier *manageGroupSpec = [PSSpecifier preferenceSpecifierNamed:VDTLoc(self.class, @"Process rules") target:nil set:nil get:nil detail:nil cell:PSGroupCell edit:nil];
        [manageGroupSpec setProperty:VDTLoc(self.class, @"Enabled rules are listed first. Status shows saved settings, not live activity.") forKey:@"footerText"];
        [rootSpecifiers addObject:manageGroupSpec];

        //Apps
        PSSpecifier *altListSpec = [PSSpecifier preferenceSpecifierNamed:VDTLoc(self.class, @"Applications") target:nil set:@selector(setPreferenceValue:specifier:) get:@selector(readPreferenceValue:) detail:NSClassFromString(@"VDTApplicationListSubcontrollerController") cell:PSLinkListCell edit:nil];
        [altListSpec setProperty:@"VDTProcessConfiguration" forKey:@"subcontrollerClass"];
        [altListSpec setProperty:VDTLoc(self.class, @"Applications") forKey:@"label"];
        [altListSpec setProperty:@[
            @{@"sectionType":@"All"},
        ] forKey:@"sections"];
        [altListSpec setProperty:@YES forKey:@"useSearchBar"];
        [altListSpec setProperty:@YES forKey:@"hideSearchBarWhileScrolling"];
        [altListSpec setProperty:@NO forKey:@"alphabeticIndexingEnabled"];
        [altListSpec setProperty:@NO forKey:@"showIdentifiersAsSubtitle"];
        [altListSpec setProperty:@(VDTConfigTypeApp) forKey:@"configurationType"];
        [altListSpec setProperty:VDTIconTile(@"square.grid.2x2.fill", UIColor.systemBlueColor) forKey:@"iconImage"];
        [rootSpecifiers addObject:altListSpec];

        //App extensions
        PSSpecifier *extensionListSpec = [PSSpecifier preferenceSpecifierNamed:VDTLoc(self.class, @"App extensions")
            target:nil set:nil get:nil detail:VDTExtensionListController.class cell:PSLinkCell edit:nil];
        [extensionListSpec setProperty:VDTIconTile(@"puzzlepiece.extension.fill", UIColor.systemPurpleColor) forKey:@"iconImage"];
        [rootSpecifiers addObject:extensionListSpec];

        //Daemons
        PSSpecifier *daemonListSpec = [PSSpecifier preferenceSpecifierNamed:VDTLoc(self.class, @"Daemons") target:nil set:nil get:nil detail:NSClassFromString(@"VDTDaemonListController") cell:PSLinkCell edit:nil];
        [daemonListSpec setProperty:VDTIconTile(@"gearshape.2.fill", UIColor.systemGrayColor) forKey:@"iconImage"];
        [rootSpecifiers addObject:daemonListSpec];

        //Backup
        PSSpecifier *backupGroupSpec = [PSSpecifier preferenceSpecifierNamed:VDTLoc(self.class, @"Backup") target:nil set:nil get:nil detail:nil cell:PSGroupCell edit:nil];
        [backupGroupSpec setProperty:VDTLoc(self.class, @"Export saves every rule to a file you can keep in Files or share. Importing replaces the current rules; the previous rules are kept as a backup.") forKey:@"footerText"];
        [rootSpecifiers addObject:backupGroupSpec];

        PSSpecifier *exportSpec = [PSSpecifier preferenceSpecifierNamed:VDTLoc(self.class, @"Export rules") target:self set:nil get:nil detail:nil cell:PSButtonCell edit:nil];
        [exportSpec setButtonAction:@selector(exportRules:)];
        [exportSpec setProperty:VDTIconTile(@"square.and.arrow.up", UIColor.systemGreenColor) forKey:@"iconImage"];
        // Greyed out until there is something to export.
        [exportSpec setProperty:@(VDTHasSavedRules()) forKey:@"enabled"];
        _exportSpecifier = exportSpec;
        [rootSpecifiers addObject:exportSpec];

        PSSpecifier *importSpec = [PSSpecifier preferenceSpecifierNamed:VDTLoc(self.class, @"Import rules") target:self set:nil get:nil detail:nil cell:PSButtonCell edit:nil];
        [importSpec setButtonAction:@selector(importRules:)];
        [importSpec setProperty:VDTIconTile(@"square.and.arrow.down", UIColor.systemGreenColor) forKey:@"iconImage"];
        [rootSpecifiers addObject:importSpec];

        //reset: alone in its own group, destructive.
        PSSpecifier *resetGroupSpec = [PSSpecifier preferenceSpecifierNamed:@"" target:nil set:nil get:nil detail:nil cell:PSGroupCell edit:nil];
        [resetGroupSpec setProperty:VDTLoc(self.class, @"Remove saved rules and request restoration of system CPU limits.") forKey:@"footerText"];
        [rootSpecifiers addObject:resetGroupSpec];

        PSSpecifier *resetSpec = [PSSpecifier preferenceSpecifierNamed:VDTLoc(self.class, @"Reset settings") target:self set:nil get:nil detail:nil cell:PSButtonCell edit:nil];
        [resetSpec setProperty:VDTLoc(self.class, @"Reset settings") forKey:@"label"];
        [resetSpec setButtonAction:@selector(reset)];
        [resetSpec setProperty:@YES forKey:@"vdtDestructive"];
        [resetSpec setProperty:VDTIconTile(@"arrow.counterclockwise", UIColor.systemRedColor) forKey:@"iconImage"];
        [rootSpecifiers addObject:resetSpec];

        // About carries the source link, version, license and Respring.
        [rootSpecifiers addObject:[PSSpecifier emptyGroupSpecifier]];
        PSSpecifier *about = [PSSpecifier preferenceSpecifierNamed:VDTLoc(self.class, @"About Vedette")
            target:nil set:nil get:nil detail:VDTAboutListController.class cell:PSLinkCell edit:nil];
        [about setProperty:VDTIconTile(@"info.circle.fill", VDTSlateColor()) forKey:@"iconImage"];
        [rootSpecifiers addObject:about];

        _specifiers = rootSpecifiers;
    }
    
    return _specifiers;
}

- (void)applyVersionToHeader {
    __weak typeof(self) weakSelf = self;
    VDTLoadPackageVersion(^(NSString *version) {
        VDTRootListController *strongSelf = weakSelf;
        PSSpecifier *header = strongSelf ? strongSelf->_headerSpecifier : nil;
        if (!header || version.length == 0) return;
        NSString *line = [NSString stringWithFormat:VDTLoc(VDTRootListController.class, @"Version %@"), version];
        if ([[header propertyForKey:@"headerVersion"] isEqualToString:line]) return;
        [header setProperty:line forKey:@"headerVersion"];
        if (strongSelf.isViewLoaded && [strongSelf->_specifiers containsObject:header])
            [strongSelf reloadSpecifier:header animated:NO];
    });
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    // Rules may have been created or removed on a sub-page.
    NSNumber *hasRules = @(VDTHasSavedRules());
    if (_exportSpecifier && ![[_exportSpecifier propertyForKey:@"enabled"] isEqual:hasRules]) {
        [_exportSpecifier setProperty:hasRules forKey:@"enabled"];
        [self reloadSpecifier:_exportSpecifier animated:NO];
    }
    // The engine may have started, stopped or changed mode since the footer
    // was built: refresh only its text, never the layout.
    NSString *footer = VDTEnabledFooter(self.class);
    if (_enabledGroupSpecifier && ![[_enabledGroupSpecifier propertyForKey:@"footerText"] isEqual:footer]) {
        [_enabledGroupSpecifier setProperty:footer forKey:@"footerText"];
        [self reloadSpecifier:_enabledGroupSpecifier animated:NO];
    }
}

-(void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Vedette";
    self.view.tintColor = VDTAccentColor();
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    VDTStyleTable(self.table);
}

- (UITableViewStyle)tableViewStyle { return UITableViewStyleInsetGrouped; }

- (CGFloat)tableView:(UITableView *)tableView heightForRowAtIndexPath:(NSIndexPath *)indexPath {
    PSSpecifier *specifier = [self specifierAtIndexPath:indexPath];
    if ([[specifier propertyForKey:@"vdtHeader"] boolValue])
        return UITableViewAutomaticDimension;
    return [super tableView:tableView heightForRowAtIndexPath:indexPath];
}

- (void)traitCollectionDidChange:(UITraitCollection *)previous {
    [super traitCollectionDidChange:previous];
    if (previous && ![previous.preferredContentSizeCategory isEqualToString:self.traitCollection.preferredContentSizeCategory]) {
        [self.table reloadData];
    }
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    // PSListController may omit optional willDisplayCell on iOS 15.
    UITableViewCell *cell = [super tableView:tableView cellForRowAtIndexPath:indexPath];
    VDTStyleCell(cell);
    if ([[[self specifierAtIndexPath:indexPath] propertyForKey:@"vdtDestructive"] boolValue])
        cell.textLabel.textColor = UIColor.systemRedColor;
    return cell;
}

- (id)readPreferenceValue:(PSSpecifier*)specifier {
    return valueForKey(specifier.properties[@"key"]) ?: specifier.properties[@"default"];
}

- (void)setPreferenceValue:(id)value specifier:(PSSpecifier*)specifier {
    setValueForKey(specifier.properties[@"key"], value);
}

-(void)reset{
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:VDTLoc(self.class, @"Restore default settings?")
        message:VDTLoc(self.class, @"All saved rules are removed and system defaults are requested.")
        preferredStyle:UIAlertControllerStyleAlert];

    UIAlertAction *yesAction = [UIAlertAction actionWithTitle:VDTLoc(self.class, @"Reset") style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action){
        NSError *error = nil;
        [[NSFileManager defaultManager] removeItemAtPath:PREFS_PATH_TMP error:nil];

        // Nothing saved yet is already the default state, not a failure.
        if (![[NSFileManager defaultManager] fileExistsAtPath:PREFS_PATH]) {
            VDTPostPrefsChanged();
            [self reloadSpecifiers];
            return;
        }

        [[NSFileManager defaultManager] copyItemAtPath:PREFS_PATH toPath:PREFS_PATH_TMP error:&error];

        void (^errorAlert)(NSError *) = ^(NSError *err){
            [self presentNoticeWithTitle:VDTLoc(self.class, @"Reset failed") message:err.localizedDescription];
        };

        if (error){
            errorAlert(error);
            return;
        }

        [[NSFileManager defaultManager] removeItemAtPath:PREFS_PATH error:&error];

        if (error){
            errorAlert(error);
            return;
        }else{
            CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), (CFStringRef)PREFS_CHANGED_NN, NULL, NULL, YES);
            CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), (CFStringRef)RESTORE_ALL_MONITORS_NN, NULL, NULL, YES);
            [self reloadSpecifiers];
        }
    }];

    UIAlertAction *noAction = [UIAlertAction actionWithTitle:VDTLoc(self.class, @"Cancel") style:UIAlertActionStyleCancel handler:nil];

    [alert addAction:yesAction];
    [alert addAction:noAction];

    [self presentViewController:alert animated:YES completion:nil];
}

#pragma mark - Backup

// Alert titles state the outcome or question itself, never just the app name.
- (void)presentNoticeWithTitle:(NSString *)title message:(NSString *)message {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title message:message.length ? message : nil preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:VDTLoc(self.class, @"OK") style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)anchorPopover:(UIViewController *)controller toSpecifier:(PSSpecifier *)specifier {
    UIPopoverPresentationController *popover = controller.popoverPresentationController;
    if (!popover) return;
    NSIndexPath *indexPath = specifier ? [self indexPathForSpecifier:specifier] : nil;
    UITableViewCell *cell = indexPath ? [self.table cellForRowAtIndexPath:indexPath] : nil;
    popover.sourceView = cell ?: self.view;
    popover.sourceRect = cell ? cell.bounds : CGRectMake(CGRectGetMidX(self.view.bounds), CGRectGetMidY(self.view.bounds), 1, 1);
}

- (void)exportRules:(PSSpecifier *)specifier {
    id rules = [NSDictionary dictionaryWithContentsOfFile:PREFS_PATH];
    if (![rules isKindOfClass:[NSDictionary class]] || [rules count] == 0) {
        [self presentNoticeWithTitle:VDTLoc(self.class, @"Nothing to export") message:VDTLoc(self.class, @"There are no saved rules to export yet.")];
        return;
    }
    NSDateFormatter *formatter = [NSDateFormatter new];
    formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    formatter.dateFormat = @"yyyyMMdd-HHmm";
    NSString *name = [NSString stringWithFormat:@"Vedette-rules-%@.plist", [formatter stringFromDate:[NSDate date]]];
    NSURL *url = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:name]];
    NSError *error = nil;
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:rules format:NSPropertyListXMLFormat_v1_0 options:0 error:&error];
    if (!data || ![data writeToURL:url options:NSDataWritingAtomic error:&error]) {
        [self presentNoticeWithTitle:VDTLoc(self.class, @"Export failed") message:error.localizedDescription];
        return;
    }
    UIActivityViewController *share = [[UIActivityViewController alloc] initWithActivityItems:@[url] applicationActivities:nil];
    share.completionWithItemsHandler = ^(UIActivityType type, BOOL completed, NSArray *items, NSError *shareError) {
        [[NSFileManager defaultManager] removeItemAtURL:url error:nil];
    };
    [self anchorPopover:share toSpecifier:specifier];
    [self presentViewController:share animated:YES completion:nil];
}

- (void)importRules:(PSSpecifier *)specifier {
    UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[UTTypePropertyList] asCopy:YES];
    picker.delegate = self;
    picker.allowsMultipleSelection = NO;
    [self presentViewController:picker animated:YES completion:nil];
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    NSURL *url = urls.firstObject;
    if (!url) return;
    BOOL scoped = [url startAccessingSecurityScopedResource];
    NSNumber *size = nil;
    [url getResourceValue:&size forKey:NSURLFileSizeKey error:nil];
    NSData *data = (size && size.unsignedLongLongValue <= VDT_RULES_IMPORT_LIMIT) ?
        [NSData dataWithContentsOfURL:url options:0 error:nil] : nil;
    if (scoped) [url stopAccessingSecurityScopedResource];
    id rules = (data.length > 0 && data.length <= VDT_RULES_IMPORT_LIMIT) ?
        [NSPropertyListSerialization propertyListWithData:data options:NSPropertyListImmutable format:NULL error:nil] : nil;
    if (!VDTLooksLikeVedetteRules(rules)) {
        [self presentNoticeWithTitle:VDTLoc(self.class, @"Can't import this file") message:VDTLoc(self.class, @"This file is not a Vedette rules backup.")];
        return;
    }
    UIAlertController *confirm = [UIAlertController alertControllerWithTitle:VDTLoc(self.class, @"Replace current rules?")
        message:VDTLoc(self.class, @"Your current rules are kept as a backup.")
        preferredStyle:UIAlertControllerStyleAlert];
    [confirm addAction:[UIAlertAction actionWithTitle:VDTLoc(self.class, @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [confirm addAction:[UIAlertAction actionWithTitle:VDTLoc(self.class, @"Import") style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
        [self applyImportedRules:rules];
    }]];
    [self presentViewController:confirm animated:YES completion:nil];
}

- (void)applyImportedRules:(NSDictionary *)rules {
    NSFileManager *fm = [NSFileManager defaultManager];
    if ([fm fileExistsAtPath:PREFS_PATH]) {
        NSString *previous = [PREFS_PATH.stringByDeletingPathExtension stringByAppendingString:@".before-import.plist"];
        [fm removeItemAtPath:previous error:nil];
        [fm copyItemAtPath:PREFS_PATH toPath:previous error:nil];
    }
    if (![rules writeToFile:PREFS_PATH atomically:YES]) {
        [self presentNoticeWithTitle:VDTLoc(self.class, @"Import failed") message:VDTLoc(self.class, @"The current rules were not changed.")];
        return;
    }
    // runningboardd reloads and retires targets whose rules disappeared.
    VDTPostPrefsChanged();
    // Success needs no OK alert: a haptic and the refreshed list confirm it.
    UINotificationFeedbackGenerator *feedback = [UINotificationFeedbackGenerator new];
    [feedback notificationOccurred:UINotificationFeedbackTypeSuccess];
    [self reloadSpecifiers];
}
@end
