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

#import "../VDTPrefsStore.h"
#import "CHPListController.h"
#import "../../VDTShared.h"
#import "../VDTLocalization.h"
#import "../VDTStyle.h"

@implementation VDTListController

- (UITableViewStyle)tableViewStyle { return UITableViewStyleInsetGrouped; }

- (void)viewDidLoad
{
	[super viewDidLoad];
	if ([self topTitle]) self.title = [self topTitle];
	self.view.tintColor = VDTAccentColor();
	self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
	VDTStyleTable(self.table);
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
	UITableViewCell *cell = [super tableView:tableView cellForRowAtIndexPath:indexPath];
	VDTStyleGroupedCell(cell, tableView, indexPath);
	return cell;
}

VDT_STYLED_TABLE_HOOKS(VDTListController)

//Must be overwritten by subclass
- (NSString*)topTitle
{
	return nil;
}

//Must be overwritten by subclass
- (NSString*)plistName
{
	return nil;
}

- (void)applySearchControllerHideWhileScrolling:(BOOL)hideWhileScrolling
{
	if (_searchController) return;
	_searchController = [[UISearchController alloc] initWithSearchResultsController:nil];
	_searchController.searchResultsUpdater = self;
	_searchController.searchBar.placeholder = VDTLoc(self.class, @"Search");
	VDTStyleSearchBar(_searchController.searchBar);
	self.definesPresentationContext = YES;
	if (@available(iOS 9.1, *)) _searchController.obscuresBackgroundDuringPresentation = NO;

	if (@available(iOS 11.0, *))
	{
		self.navigationItem.searchController = _searchController;
		self.navigationItem.hidesSearchBarWhenScrolling = hideWhileScrolling;
	}
	else
	{
		self.table.tableHeaderView = _searchController.searchBar;
		[self.table setContentOffset:CGPointMake(0,44) animated:NO];
	}

	_searchKey = @"";
}

- (void)updateSearchResultsForSearchController:(UISearchController *)searchController
{
	NSString *query = [searchController.searchBar.text copy] ?: @"";
	if ([_searchKey isEqualToString:query]) return;
	_searchKey = query;
	[self reloadSpecifiers];
}

- (NSMutableArray*)specifiers
{
	if(!_specifiers)
	{
		NSString* plistName = [self plistName];

		if(plistName)
		{
			_specifiers = [self loadSpecifiersFromPlistName:plistName target:self];
			[self parseLocalizationsForSpecifiers:_specifiers];
		}
	}

	NSString* title = [self topTitle];
	if(title)
	{
		[(UINavigationItem *)self.navigationItem setTitle:title];
	}

	return _specifiers;
}

- (void)parseLocalizationsForSpecifiers:(NSArray*)specifiers
{
	//Localize specifiers
	NSMutableArray* mutableSpecifiers = (NSMutableArray*)specifiers;
	for(PSSpecifier* specifier in mutableSpecifiers)
	{
		HBLogDebug(@"title:%@",specifier.properties[@"label"]);
		specifier.name = specifier.properties[@"label"];
		[specifier setProperty:specifier.properties[@"footerText"] forKey:@"footerText"];
	}
}

- (id)readPreferenceValue:(PSSpecifier*)specifier {
    return valueForKey(specifier.properties[@"key"]) ?: specifier.properties[@"default"];
}

- (void)setPreferenceValue:(id)value specifier:(PSSpecifier*)specifier {
    // A refused write (unreadable settings) must not leave an optimistic value.
    if (!VDTSetValueForKeyChecked(specifier.properties[@"key"], value)) [self reloadSpecifier:specifier animated:YES];
}

@end
