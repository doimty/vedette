// Copyright (c) 2019-2021 Lars Fröder

// Permission is hereby granted, free of charge, to any person obtaining a copy
// of this software and associated documentation files (the "Software"), to deal
// in the Software without restriction, including without limitation the rights
// to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
// copies of the Software, and to permit persons to whom the Software is
// furnished to do so, subject to the following conditions:

// The above copyright notice and this permission notice shall be included in all
// copies or substantial portions of the Software.

// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
// IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
// FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
// AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
// LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
// OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
// SOFTWARE.

#import "CHPDaemonListController.h"

#import "CHPDaemonInfo.h"
#import "CHPDaemonList.h"
#import "../VDTProcessConfiguration.h"
#import "../VDTListPresentation.h"
#import "../VDTLocalization.h"
#import "../VDTStyle.h"
#import "../VDTChipView.h"

@interface PSListController()
- (id)controllerForSpecifier:(PSSpecifier*)specifier;
@end

@implementation VDTDaemonListController

- (void)viewDidLoad
{
	[super viewDidLoad];
	// Same as the Applications and App extensions lists: the search bar
	// hides while scrolling.
	[self applySearchControllerHideWhileScrolling:YES];
	[[VDTDaemonList sharedInstance] addObserver:self];
	// Pull to refresh forces a full rescan; opening uses the cached list.
	UIRefreshControl *refresh = [UIRefreshControl new];
	[refresh addTarget:self action:@selector(pullToRefresh:) forControlEvents:UIControlEventValueChanged];
	self.table.refreshControl = refresh;
}

- (void)pullToRefresh:(UIRefreshControl *)control
{
	[self refreshDaemonRecords];
	if (![VDTDaemonList sharedInstance].loading) [control endRefreshing];
}

- (void)dealloc
{
	[[VDTDaemonList sharedInstance] removeObserver:self];
}

- (void)viewWillAppear:(BOOL)animated
{
	_vdtVisible = NO;
	// Keep the live table snapshot until the visible, superclass-managed reload.
	_vdtNeedsReload = YES;
	[super viewWillAppear:animated];
	[[VDTDaemonList sharedInstance] updateDaemonListIfNeeded];
}

- (void)viewDidAppear:(BOOL)animated
{
	[super viewDidAppear:animated];
	_vdtVisible = YES;
	if (_vdtNeedsReload) [self reloadSpecifiers];
}

- (void)viewWillDisappear:(BOOL)animated
{
	_vdtVisible = NO;
	[super viewWillDisappear:animated];
}

- (void)viewDidDisappear:(BOOL)animated
{
	[super viewDidDisappear:animated];
	// Leaving mid-scan must not leave the spinner running on return.
	[self.table.refreshControl endRefreshing];
}

- (void)reloadSpecifiers
{
	_vdtNeedsReload = YES;
	if (!_vdtVisible) return;
	_vdtNeedsReload = NO;
	[super reloadSpecifiers];
}

- (void)refreshDaemonRecords
{
	[[VDTDaemonList sharedInstance] refresh];
}

- (NSString*)topTitle
{
	return VDTLoc(self.class, @"Daemons");
}

- (NSString*)plistName
{
	return nil;
}

- (NSMutableArray*)specifiers
{
	if (!_specifiers)
	{
		NSMutableArray *rows = [NSMutableArray new];
		VDTDaemonList *catalog = [VDTDaemonList sharedInstance];
		// A cached list counts as loaded for display while it is revalidated.
		NSArray<VDTDaemonInfo *> *daemonList = catalog.daemonList;
		if (!daemonList)
		{
			if (catalog.failed) {
				PSSpecifier *status = [PSSpecifier emptyGroupSpecifier];
				[status setProperty:VDTLoc(self.class, @"Unable to load Daemons.") forKey:@"footerText"];
				[rows addObject:status];
				[rows addObject:[self catalogRetrySpecifier]];
			} else {
				PSSpecifier *loading = [PSSpecifier preferenceSpecifierNamed:VDTLoc(self.class, @"Loading…")
					target:self set:nil get:nil detail:nil
					cell:[PSTableCell cellTypeFromString:@"PSSpinnerCell"] edit:nil];
				[rows addObject:loading];
			}
			_specifiers = rows;
		}
		else
		{
			_showsAllDaemons = YES;
			for (VDTDaemonInfo *info in daemonList)
			{
				NSString *name = [info displayName];
				if (![name isKindOfClass:[NSString class]] || name.length == 0) continue;
				PSSpecifier *specifier = [PSSpecifier preferenceSpecifierNamed:name
					target:self set:nil get:@selector(previewStringForSpecifier:)
					detail:[VDTProcessConfiguration class] cell:PSLinkListCell edit:nil];
				[specifier setProperty:@(VDTConfigTypeDaemon) forKey:@"configurationType"];
				[specifier setProperty:@YES forKey:@"enabled"];
				// Same grey gear tile as the root page's Daemons row; daemons
				// have no app icon, so every list row keeps an icon.
				BOOL springBoard = [[info displayName] isEqualToString:@"SpringBoard"];
				[specifier setProperty:VDTTile(springBoard ? @"house.fill" : @"gearshape.2.fill", VDTToneAccent, VDTTileSide)
					forKey:@"iconImage"];
				// Keep the original basename identity, including Apple daemons.
				[specifier setProperty:[info displayName] forKey:@"daemonName"];
				[specifier setProperty:info forKey:@"daemonInfo"];
				[rows addObject:specifier];
			}
			NSString *query = [_searchKey copy] ?: @"";
			_specifiers = VDTGroupedListSpecifiers(rows, @"daemonName", VDTConfigTypeDaemon,
				self.class, ^BOOL(PSSpecifier *specifier) {
					return query.length == 0 || [specifier.name localizedStandardContainsString:query];
				}, query.length ? @"No Results" : @"No Daemons");
			if (catalog.failed) {
				NSMutableArray *withFailure = [_specifiers mutableCopy];
				PSSpecifier *status = [PSSpecifier emptyGroupSpecifier];
				[status setProperty:VDTLoc(self.class, @"Refresh failed. Showing the previous list.") forKey:@"footerText"];
				[withFailure addObject:status];
				[withFailure addObject:[self catalogRetrySpecifier]];
				_specifiers = withFailure;
			}
		}
	}
	return _specifiers;
}

- (PSSpecifier *)catalogRetrySpecifier
{
	PSSpecifier *retry = [PSSpecifier preferenceSpecifierNamed:VDTLoc(self.class, @"Retry")
		target:self set:nil get:nil detail:nil cell:PSButtonCell edit:nil];
	[retry setButtonAction:@selector(refreshDaemonRecords)];
	return retry;
}

// The status is drawn as a chip in cellForRow; the native value stays empty.
- (id)previewStringForSpecifier:(PSSpecifier*)specifier
{
	(void)specifier;
	return @"";
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
	UITableViewCell *cell = [super tableView:tableView cellForRowAtIndexPath:indexPath];
	PSSpecifier *specifier = [self specifierAtIndexPath:indexPath];
	NSString *name = [specifier propertyForKey:@"daemonName"];
	if (name.length) {
		NSDictionary *prefs = [specifier propertyForKey:@"vdtListPrefsSnapshot"];
		BOOL on = VDTListConfigurationEnabled(name, VDTConfigTypeDaemon, [prefs isKindOfClass:NSDictionary.class] ? prefs : nil);
		VDTApplyChipAccessory(cell, on ? VDTLoc(self.class, @"On") : nil, VDTToneAccent, YES);
	}
	return cell;
}

- (void)reloadValueOfSelectedSpecifier
{
	// The previous index path may now belong to another group, or to no row.
	[self reloadSpecifiers];
}

- (void)daemonListDidUpdate:(VDTDaemonList*)list
{
	// The enumerator currently delivers on main; also tolerate an off-main caller.
	if (![NSThread isMainThread])
	{
		dispatch_async(dispatch_get_main_queue(), ^{ [self daemonListDidUpdate:list]; });
		return;
	}
	if (!list.loading) [self.table.refreshControl endRefreshing];
	[self reloadSpecifiers];
}

- (id)controllerForSpecifier:(PSSpecifier*)specifier
{
    if (@available(iOS 11.0, *)){
    }else{
		[UIView performWithoutAnimation:^
		{
			_searchController.active = NO;
		}];
	}

	return [super controllerForSpecifier:specifier];
}

@end
