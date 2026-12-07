#!/usr/bin/env python3
"""Literal 1.2.0 (vedetted) delta-layer regressions; not runtime equivalence."""
from pathlib import Path
import subprocess
import unittest

import vedetted_delta as delta
from ui_polish_delta import without_ui_polish

ROOT = Path(__file__).resolve().parents[1]


class VedettedDelta(unittest.TestCase):
    def test_fixed_base_is_main_1_1_15(self):
        self.assertEqual(delta.BASE, '7412ef9806927d65646eb93bde88f1d266c01888')
        subprocess.run(['git', 'merge-base', '--is-ancestor', delta.BASE, 'HEAD'], cwd=ROOT, check=True)
        version = subprocess.check_output(['git', 'show', delta.BASE + ':control'], cwd=ROOT, text=True)
        self.assertIn('Version: 1.1.15-1\n', version)

    def test_scope_is_exactly_the_changed_tracked_files(self):
        self.assertEqual(set(delta.reviewed_regions()), delta.PATHS)
        changed = subprocess.check_output(['git', 'diff', '--name-only', delta.BASE, '--'], cwd=ROOT, text=True).split()
        for path in delta.PATHS:
            self.assertIn(path, changed, path)
        for path in delta.NEW_FILES:
            reply = subprocess.run(['git', 'cat-file', '-e', delta.BASE + ':' + path], cwd=ROOT,
                                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            self.assertNotEqual(reply.returncode, 0, 'not new at BASE: ' + path)
            self.assertNotIn(path, delta.PATHS)

    def test_exact_delta_restores_base(self):
        for path in sorted(delta.PATHS):
            current = (ROOT / path).read_bytes()
            base = delta.baseline(path)
            with self.subTest(path=path):
                self.assertNotEqual(current, base)
                self.assertEqual(delta.without_vedetted(path, current), base)
                self.assertEqual(delta.without_vedetted(path, current.decode()), base.decode())
                self.assertIs(delta.without_vedetted(path, base), base)
                self.assertEqual(delta.pre_vedetted_bytes(path), base)

    def test_unknown_edits_fail_closed(self):
        for path, hunks in delta.reviewed_regions().items():
            current = (ROOT / path).read_bytes()
            with self.subTest(path=path):
                with self.assertRaises(AssertionError):
                    delta.without_vedetted(path, current + b'\nunknown-change\n')
                for _, region in hunks:
                    self.assertEqual(current.count(region), 1)
                    offset = len(region) // 2
                    corrupt = region[:offset] + bytes([region[offset] ^ 1]) + region[offset + 1:]
                    # A corrupted region no longer matches this layer, so the
                    # bytes fall through and an older layer or the frozen
                    # base must reject them.
                    altered = current.replace(region, corrupt, 1)
                    self.assertNotEqual(delta.without_vedetted(path, altered), delta.baseline(path))

    def test_layer_is_outermost_in_the_historical_chain(self):
        # ui_polish (the previous outermost layer) subtracts this layer first.
        for path in sorted(delta.PATHS):
            current = (ROOT / path).read_bytes()
            with self.subTest(path=path):
                self.assertEqual(without_ui_polish(path, current),
                                 without_ui_polish(path, delta.baseline(path)))

    def test_fixture_is_a_forward_diff_from_base(self):
        raw = (ROOT / delta.FIXTURE).read_bytes()
        self.assertTrue(raw.startswith(b'diff --git a/.github/workflows/package-only.yml '))
        for path, regions in delta.reviewed_regions().items():
            for previous, current in regions:
                self.assertEqual(delta.baseline(path).count(previous), 1)
                self.assertEqual((ROOT / path).read_bytes().count(current), 1)


if __name__ == '__main__':
    unittest.main(verbosity=2)
