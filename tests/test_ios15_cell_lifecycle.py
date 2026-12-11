#!/usr/bin/env python3
"""Regression for device-proven iOS15 optional-delegate super-send crash.
Source contract only; actual UIKit behaviour still requires device verification.
"""
from pathlib import Path
import subprocess
import unittest

ROOT = Path(__file__).resolve().parents[1]
BAD = 'tableView:willDisplayCell:forRowAtIndexPath:'
BASE = '3b2182c824ad1c0f7cfda968f30d68f765d9043c'
STYLE = 'VDTStyleGroupedCell(cell, tableView, indexPath);'
DATA_SOURCE = '- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath'
LIFECYCLES = {
    'VDTRootListController.m': (
        '[self decorateCell:cell atIndexPath:indexPath tableView:tableView];',
        '- (void)decorateCell:(UITableViewCell *)cell atIndexPath:(NSIndexPath *)indexPath tableView:(UITableView *)tableView',
    ),
    'VDTProcessConfiguration.m': (
        '[self vdtDecorateCell:cell atIndexPath:indexPath tableView:tableView];',
        '- (void)vdtDecorateCell:(UITableViewCell *)cell atIndexPath:(NSIndexPath *)indexPath tableView:(UITableView *)tableView',
    ),
    'VDTAboutListController.m': (STYLE, None),
}


def method_body(source, signature, required):
    start = 0
    while True:
        start = source.find(signature, start)
        if start < 0:
            raise AssertionError('missing lifecycle method: ' + signature)
        end = source.index('\n}', start)
        body = source[start:end]
        if required in body:
            return body
        start = end


def assert_safe(source, decoration, helper=None):
    assert BAD not in source, 'optional willDisplayCell delegate dependency'
    body = method_body(source, DATA_SOURCE, decoration)
    inherited = 'UITableViewCell *cell = [super tableView:tableView cellForRowAtIndexPath:indexPath];'
    assert inherited in body, 'style not attached to inherited cell creation'
    assert decoration in body, 'cell decoration missing from required data source method'
    assert body.index(decoration) < body.index('return cell;'), 'cell returned before decoration'
    if helper:
        assert STYLE in method_body(source, helper, STYLE), 'decoration helper does not apply grouped style'

class IOS15CellLifecycle(unittest.TestCase):
    def test_current_controllers_use_required_data_source_method(self):
        for file, (decoration, helper) in LIFECYCLES.items():
            with self.subTest(file=file):
                assert_safe((ROOT/'vedetteprefs'/file).read_text(), decoration, helper)

    def test_actual_crashing_sources_rejected(self):
        for file, (decoration, helper) in LIFECYCLES.items():
            source = subprocess.check_output(['git', 'show', BASE + ':vedetteprefs/' + file], cwd=ROOT, text=True)
            with self.subTest(file=file), self.assertRaises(AssertionError):
                assert_safe(source, decoration, helper)


if __name__ == '__main__':
    unittest.main(verbosity=2)
