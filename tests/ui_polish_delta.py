#!/usr/bin/env python3
"""Reverse only the reviewed preferences UI polish before older layers.

Outermost literal delta against the backup/prefs-identity head (007fa8a):
standalone root header with version, Settings-style icon tiles, About page
with only the project link, version, license and Respring, rule-page
progressive disclosure with an Advanced sub-page and help page, unit
suffixes and CPU field validation, short status copy, extension app icons,
pull to refresh, the persistent daemon-list cache and the 1.1.15-1 version
pins in control, the build workflow and ci/stage_release.py. Every hunk is anchored
to fixed Git bytes; full-file equality rejects residual unknown edits. Input
that does not carry these regions passes through to the older layers
(backup_delta first) unchanged, which still fail closed on unknown bytes.
"""
from functools import lru_cache
from pathlib import Path
import re
import subprocess

ROOT = Path(__file__).resolve().parents[1]
BASE = '007fa8addb111bb2d73dce63168c3b7cb3dc4a1e'
PATHS = frozenset({
    # 1.1.15-1 release version pins (single field each).
    '.github/workflows/roothide-build.yml', 'ci/stage_release.py', 'control',
    'vedetteprefs/ChoicyPreferences/CHPDaemonList.h',
    'vedetteprefs/ChoicyPreferences/CHPDaemonList.m',
    'vedetteprefs/ChoicyPreferences/CHPDaemonListController.m',
    'vedetteprefs/ChoicyPreferences/CHPListController.m',
    'vedetteprefs/Resources/en.lproj/Localizable.strings',
    'vedetteprefs/Resources/zh-Hans.lproj/Localizable.strings',
    'vedetteprefs/VDTAboutListController.m',
    'vedetteprefs/VDTActionListController.m',
    'vedetteprefs/VDTApplicationListSubcontrollerController.m',
    'vedetteprefs/VDTCheckResultsPreferences.m',
    'vedetteprefs/VDTExtensionListController.m',
    'vedetteprefs/VDTNiceValueListController.m',
    'vedetteprefs/VDTHeaderCell.h', 'vedetteprefs/VDTHeaderCell.m',
    'vedetteprefs/VDTListPresentation.m', 'vedetteprefs/VDTNicePreferences.m',
    'vedetteprefs/VDTProcessConfiguration.h', 'vedetteprefs/VDTProcessConfiguration.m',
    'vedetteprefs/VDTRootListController.m',
    'vedetteprefs/VDTStyle.h', 'vedetteprefs/VDTStyle.m',
})
FIXTURE = 'tests/fixtures/ui-polish-inverse.patch'


def lines(data):
    parts = data.split(b'\n')
    return [p + b'\n' for p in parts[:-1]] + ([parts[-1]] if parts[-1] else [])


@lru_cache(maxsize=None)
def baseline(path, revision=BASE):
    assert path in PATHS, 'ui polish scope changed: ' + path
    return subprocess.check_output(['git', 'show', revision + ':' + path], cwd=ROOT)


def parse_regions(patch):
    """Validate a new fixture against immutable base bytes, never live sources."""
    assert isinstance(patch, bytes) and patch.endswith(b'\n'), 'truncated ui polish fixture'
    rows = lines(patch)
    result = {}
    index = 0
    while index < len(rows):
        match = re.fullmatch(rb'diff --git a/(\S+) b/(\S+)\n', rows[index])
        assert match and match[1] == match[2], 'fixture aliases/renames forbidden'
        path = match[1].decode('utf-8')
        assert path in PATHS and path not in result, 'duplicate/unreviewed delta path: ' + path
        assert index + 3 < len(rows), 'truncated delta file header'
        assert re.fullmatch(rb'index [a-f0-9]{7,40}\.\.[a-f0-9]{7,40} 10064[4]\n|index [a-f0-9]{7,40}\.\.[a-f0-9]{7,40} 100755\n', rows[index + 1]), \
            'unexpected delta mode/header'
        assert rows[index + 2] == b'--- a/' + match[1] + b'\n', 'wrong old delta path'
        assert rows[index + 3] == b'+++ b/' + match[1] + b'\n', 'wrong new delta path'
        index += 4
        base = baseline(path)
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
    assert set(result) == PATHS, 'incomplete ui polish delta scope'
    return result


@lru_cache(maxsize=1)
def reviewed_regions():
    return parse_regions((ROOT / FIXTURE).read_bytes())


def without_ui_polish(path, source):
    """Inverse the exact UI polish hunks, or pass input lacking them onward."""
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
        assert start >= cursor, 'reordered/overlapping ui polish regions: ' + path
        pieces.extend((data[cursor:start], previous))
        cursor = start + len(current)
    pieces.append(data[cursor:])
    restored = b''.join(pieces)
    assert restored == baseline(path), 'unknown ui polish source bytes: ' + path
    return restored.decode('utf-8') if isinstance(source, str) else restored


def without_newer_layers(path, source):
    """Subtract UI polish, then the backup layer: every layer above 285ef18."""
    from backup_delta import without_backup
    return without_backup(path, without_ui_polish(path, source))
