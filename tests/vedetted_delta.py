#!/usr/bin/env python3
"""Reverse only the reviewed 1.2.0 vedetted changes before older layers.

Outermost literal delta against main @7412ef98 (1.1.15-1): the policy engine
moved from runningboardd into the root launch daemon vedetted (Vedette.xm is
now an event forwarder, VDTEngine.mm/vedetted/ are new files), nice/resource
backoff without a permanent give-up, nice drift re-assert, the boot-session
journal token with one-time legacy migration, drift-verify hooks, protected
targets, the engine status line in the root page, launch-daemon packaging and
the 1.2.0 version pins. Every hunk is anchored to fixed Git bytes; full-file
equality rejects residual unknown edits. Input that does not carry these
regions passes through to the older layers unchanged (ui_polish first), which
still fail closed on unknown bytes. New files have no older layer.
"""
from functools import lru_cache
from pathlib import Path
import re
import subprocess

ROOT = Path(__file__).resolve().parents[1]
BASE = '7412ef9806927d65646eb93bde88f1d266c01888'
PATHS = frozenset({
    '.github/workflows/package-only.yml', '.github/workflows/roothide-build.yml',
    'Makefile', 'control', 'ci/stage_release.py', 'ci/run_host_tests.sh',
    'Vedette.xm', 'VDTNiceAttempt.h', 'VDTNicePolicy.c', 'VDTNicePolicy.h',
    'VDTNiceRuntime.h', 'VDTNiceRuntime.mm', 'VDTNiceShared.h', 'VDTNiceShared.mm',
    'VDTProcessManager.mm', 'VDTResourceRuntime.h', 'VDTResourceRuntime.mm',
    'VDTResourceSystemBackend.mm',
    'layout/DEBIAN/postinst', 'layout/DEBIAN/prerm',
    'layout-rootless/DEBIAN/postinst', 'layout-rootless/DEBIAN/prerm',
    'vedetteprefs/Resources/en.lproj/Localizable.strings',
    'vedetteprefs/Resources/zh-Hans.lproj/Localizable.strings',
    'vedetteprefs/VDTRootListController.m',
})
FIXTURE = 'tests/fixtures/vedetted-120-inverse.patch'
# Files that did not exist at BASE; older layers never see them.
NEW_FILES = frozenset({
    'VDTEngine.h', 'VDTEngine.mm', 'VEDETTED.md',
    'layout/Library/LaunchDaemons/com.doimty.vedetted.plist',
    'vedetted/Entitlements.plist', 'vedetted/Makefile', 'vedetted/main.mm',
})


def lines(data):
    parts = data.split(b'\n')
    return [p + b'\n' for p in parts[:-1]] + ([parts[-1]] if parts[-1] else [])


@lru_cache(maxsize=None)
def baseline(path, revision=BASE):
    assert path in PATHS, 'vedetted scope changed: ' + path
    return subprocess.check_output(['git', 'show', revision + ':' + path], cwd=ROOT)


def parse_regions(patch, base_of=baseline):
    """Validate a fixture against immutable base bytes, never live sources."""
    assert isinstance(patch, bytes) and patch.endswith(b'\n'), 'truncated vedetted fixture'
    rows = lines(patch)
    result = {}
    index = 0
    while index < len(rows):
        match = re.fullmatch(rb'diff --git a/(\S+) b/(\S+)\n', rows[index])
        assert match and match[1] == match[2], 'fixture aliases/renames forbidden'
        path = match[1].decode('utf-8')
        assert path in PATHS and path not in result, 'duplicate/unreviewed delta path: ' + path
        assert index + 3 < len(rows), 'truncated delta file header'
        assert re.fullmatch(rb'index [a-f0-9]{7,40}\.\.[a-f0-9]{7,40} 100(644|755)\n', rows[index + 1]), \
            'unexpected delta mode/header'
        assert rows[index + 2] == b'--- a/' + match[1] + b'\n', 'wrong old delta path'
        assert rows[index + 3] == b'+++ b/' + match[1] + b'\n', 'wrong new delta path'
        index += 4
        base = base_of(path)
        base_rows = lines(base)
        cursor = delta = 0
        pieces = []
        hunks = []
        while index < len(rows) and not rows[index].startswith(b'diff --git '):
            h = re.fullmatch(rb'@@ -(\d+),(\d+) \+(\d+),(\d+) @@[^\n]*\n', rows[index])
            assert h, 'invalid delta hunk header: ' + path
            old_start, old_count, new_start, new_count = map(int, h.groups())
            assert min(old_start, old_count, new_start, new_count) > 0, 'delta needs old/new context'
            index += 1
            old, new = [], []
            while index < len(rows) and not rows[index].startswith((b'@@ ', b'diff --git ')):
                prefix = rows[index][:1]
                assert prefix in (b' ', b'-', b'+'), 'invalid delta hunk data: ' + path
                if prefix in (b' ', b'-'):
                    old.append(rows[index][1:])
                if prefix in (b' ', b'+'):
                    new.append(rows[index][1:])
                index += 1
            assert len(old) == old_count and len(new) == new_count, 'delta hunk count mismatch: ' + path
            previous, current = b''.join(old), b''.join(new)
            start, end = old_start - 1, old_start - 1 + old_count
            assert cursor <= start < end <= len(base_rows), 'overlapping/out-of-range delta: ' + path
            assert new_start == old_start + delta, 'inconsistent delta coordinates: ' + path
            assert previous != current, 'unchanged delta hunk: ' + path
            assert b''.join(base_rows[start:end]) == previous, 'wrong fixed-base delta context: ' + path
            assert base.count(previous) == 1, 'ambiguous old delta context: ' + path
            pieces.extend((b''.join(base_rows[cursor:start]), current))
            cursor = end
            delta += new_count - old_count
            hunks.append((new_start, new_count, previous, current))
        assert hunks, 'missing delta hunks: ' + path
        pieces.append(b''.join(base_rows[cursor:]))
        reviewed = b''.join(pieces)
        reviewed_rows = lines(reviewed)
        for new_start, new_count, _, current in hunks:
            assert b''.join(reviewed_rows[new_start - 1:new_start - 1 + new_count]) == current, \
                'wrong new delta coordinates: ' + path
            assert reviewed.count(current) == 1, 'ambiguous new delta context: ' + path
        result[path] = tuple((previous, current) for _, _, previous, current in hunks)
    assert set(result) == PATHS, 'incomplete vedetted delta scope: ' + repr(sorted(PATHS - set(result)))
    return result


@lru_cache(maxsize=1)
def reviewed_regions():
    return parse_regions((ROOT / FIXTURE).read_bytes())


def without_vedetted(path, source):
    """Inverse the exact 1.2.0 hunks, or pass input lacking them onward."""
    if path not in PATHS:
        return source
    assert isinstance(source, (bytes, str)), 'delta source must be bytes or str'
    data = source.encode('utf-8') if isinstance(source, str) else source
    regions = reviewed_regions()[path]
    if not all(data.count(current) == 1 for _, current in regions):
        return source
    pieces = []
    cursor = 0
    for previous, current in regions:
        start = data.index(current)
        assert start >= cursor, 'reordered/overlapping vedetted regions: ' + path
        pieces.extend((data[cursor:start], previous))
        cursor = start + len(current)
    pieces.append(data[cursor:])
    restored = b''.join(pieces)
    assert restored == baseline(path), 'unknown vedetted source bytes: ' + path
    return restored.decode('utf-8') if isinstance(source, str) else restored


def pre_vedetted_bytes(path):
    """The 1.1.15 bytes of a tracked file as seen through this layer."""
    return without_vedetted(path, (ROOT / path).read_bytes())


def pre_vedetted_text(path):
    return pre_vedetted_bytes(path).decode('utf-8')
