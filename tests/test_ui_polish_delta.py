#!/usr/bin/env python3
"""The UI polish layer inverts exactly to 007fa8a and rejects unknown bytes."""
from pathlib import Path
import subprocess
import unittest

import hashlib

from ui_polish_delta import BASE, FIXTURE, ICON_PATHS, ICON_SHA256, PATHS, baseline, reviewed_regions, without_ui_polish
from vedetted_delta import pre_vedetted_bytes, pre_vedetted_text  # 1.2.0 outer layer: historical contracts read 1.1.15 bytes

ROOT = Path(__file__).resolve().parents[1]


class UIPolishDelta(unittest.TestCase):
    def test_fixture_covers_every_changed_path(self):
        self.assertEqual(set(reviewed_regions()), PATHS)
        changed = subprocess.check_output(['git', 'diff', '--name-only', BASE, '--'] + sorted(PATHS),
                                          cwd=ROOT, text=True).split()
        self.assertEqual(set(changed), PATHS)

    def test_current_sources_invert_to_fixed_base(self):
        for path in sorted(PATHS):
            actual = pre_vedetted_bytes(path)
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
            actual = pre_vedetted_bytes(path)
            with self.subTest(path=path):
                with self.assertRaises(AssertionError):
                    without_ui_polish(path, actual + b'\nunreviewed-ui-polish-edit\n')

    def test_fixture_is_a_forward_diff(self):
        fixture = pre_vedetted_bytes(FIXTURE)
        # git diff sorts paths, so the version-pinned files come first.
        self.assertTrue(fixture.startswith(b'diff --git a/.github/workflows/roothide-build.yml '))
        self.assertIn(b'diff --git a/vedetteprefs/', fixture)
        for path, current in reviewed_regions().items():
            with self.subTest(path=path):
                # Forward direction: every reviewed new region is in the live source.
                for _, new in current:
                    self.assertEqual(pre_vedetted_bytes(path).count(new), 1)

    def test_new_icon_bytes_pinned_and_invert_to_base(self):
        changed = subprocess.check_output(['git', 'diff', '--name-only', BASE, '--', 'vedetteprefs/Resources/'],
                                          cwd=ROOT, text=True).split()
        self.assertEqual({p for p in changed if p.endswith('.png')}, ICON_PATHS)
        for path in sorted(ICON_PATHS):
            actual = pre_vedetted_bytes(path)
            base = baseline(path)
            with self.subTest(path=path):
                self.assertTrue(actual.startswith(b'\x89PNG\r\n\x1a\n'))
                self.assertEqual(hashlib.sha256(actual).hexdigest(), ICON_SHA256[path])
                self.assertNotEqual(actual, base)
                self.assertEqual(without_ui_polish(path, actual), base)
                self.assertIs(without_ui_polish(path, base), base)
                with self.assertRaises(AssertionError):
                    without_ui_polish(path, actual + b'\0')


if __name__ == '__main__':
    unittest.main(verbosity=2)
