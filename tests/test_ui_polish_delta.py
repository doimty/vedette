#!/usr/bin/env python3
"""The UI polish layer inverts exactly to 007fa8a and rejects unknown bytes."""
from pathlib import Path
import subprocess
import unittest

from ui_polish_delta import BASE, FIXTURE, PATHS, baseline, reviewed_regions, without_ui_polish

ROOT = Path(__file__).resolve().parents[1]


class UIPolishDelta(unittest.TestCase):
    def test_fixture_covers_every_changed_path(self):
        self.assertEqual(set(reviewed_regions()), PATHS)
        changed = subprocess.check_output(['git', 'diff', '--name-only', BASE, '--'] + sorted(PATHS),
                                          cwd=ROOT, text=True).split()
        self.assertEqual(set(changed), PATHS)

    def test_current_sources_invert_to_fixed_base(self):
        for path in sorted(PATHS):
            actual = (ROOT / path).read_bytes()
            with self.subTest(path=path):
                self.assertEqual(without_ui_polish(path, actual), baseline(path))
                self.assertEqual(without_ui_polish(path, actual.decode('utf-8')), baseline(path).decode('utf-8'))

    def test_base_and_unrelated_paths_pass_through(self):
        for path in sorted(PATHS):
            base = baseline(path)
            with self.subTest(path=path):
                self.assertIs(without_ui_polish(path, base), base)
        self.assertEqual(without_ui_polish('Common.h', b'x'), b'x')

    def test_unknown_bytes_rejected(self):
        for path in sorted(PATHS):
            actual = (ROOT / path).read_bytes()
            with self.subTest(path=path):
                with self.assertRaises(AssertionError):
                    without_ui_polish(path, actual + b'\nunreviewed-ui-polish-edit\n')

    def test_fixture_is_a_forward_diff(self):
        self.assertTrue((ROOT / FIXTURE).read_bytes().startswith(b'diff --git a/vedetteprefs/'))


if __name__ == '__main__':
    unittest.main(verbosity=2)
