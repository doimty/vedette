#!/usr/bin/env python3
"""Compile and run tests/test_self_limit.c against the production
VDTSelfLimit.c (vedetted memory-limit decisions), then prove that behavioural
mutants of the production source are caught. Host only; no device evidence."""
from pathlib import Path
import os
import resource
import shlex
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
FLAGS = ['-std=c11', '-O1', '-Wall', '-Wextra', '-Werror', '-pedantic']
resource.setrlimit(resource.RLIMIT_CORE, (0, 0))


def build_and_run(source_text):
    cc = shlex.split(os.environ.get('CC', 'cc'))
    with tempfile.TemporaryDirectory(prefix='vdt-self-limit-') as tmp:
        d = Path(tmp)
        shutil.copy(ROOT / 'VDTSelfLimit.h', d / 'VDTSelfLimit.h')
        (d / 'VDTSelfLimit.c').write_text(source_text)
        binary = d / 'test_self_limit'
        subprocess.run(cc + FLAGS + ['-I', str(d), str(d / 'VDTSelfLimit.c'), str(ROOT / 'tests/test_self_limit.c'),
                                     '-o', str(binary)], check=True, capture_output=True)
        return subprocess.run([str(binary)], capture_output=True).returncode


class SelfLimit(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.source = (ROOT / 'VDTSelfLimit.c').read_text()
        if not shutil.which(shlex.split(os.environ.get('CC', 'cc'))[0]):
            raise unittest.SkipTest('no C compiler')

    def test_production_source_passes(self):
        self.assertEqual(build_and_run(self.source), 0)

    def test_mutants_fail(self):
        for old, new in [
            ('if (!getOK || !pair) return false;', '(void)getOK; if (!pair) return false;'),
            ('if (pair->active <= 0 || pair->inactive <= 0) return false;', ''),
            ('bool activeLow = before->active < floorMB, inactiveLow = before->inactive < floorMB;',
             'bool activeLow = before->active < floorMB, inactiveLow = false;'),
            ('if (inactiveLow) next.inactive = targetMB;', 'next.inactive = targetMB;'),
            ('if (activeLow) next.active = targetMB;', 'next.active = targetMB; next.activeAttrs = 1;'),
            ('return (after->active >= floorMB && after->inactive >= floorMB)', 'return (after->active >= floorMB)'),
            ('if (!activeLow && !inactiveLow) return VDTSelfLimitExisting;', ''),
        ]:
            with self.subTest(mutation=old):
                self.assertEqual(self.source.count(old), 1, old)
                self.assertNotEqual(build_and_run(self.source.replace(old, new, 1)), 0)


if __name__ == '__main__':
    unittest.main(verbosity=2)
