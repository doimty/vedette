#!/usr/bin/env python3
"""Required cloud gate: real Foundation model + compiled, targeted mutants.
The Preferences adapter is source-checked; this is NOT UIKit/device validation.
Non-Darwin exits 77 (or 1 with --require-native), without invoking any build.
"""
import argparse
import json
import os
from pathlib import Path
import platform
import re
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
PREFS = ROOT / 'vedetteprefs'
BASE = 'ad627d5'
MODEL = PREFS / 'VDTCheckResultModel.m'


def source_contracts():
    from test_resource_preferences_native import function_source
    from test_preferences_ui import read_strings, validate_keys
    from test_check_result_navigation import source_contracts as navigation_source_contracts
    from test_check_result_summary_model import source_contracts as summary_source_contracts
    owner = (PREFS / 'VDTProcessConfiguration.m').read_text()
    adapter = (PREFS / 'VDTCheckResultsPreferences.m').read_text()
    reader = (PREFS / 'VDTCheckResultReader.m').read_text()
    nice = (PREFS / 'VDTNicePreferences.m').read_text()
    cell = (PREFS / 'VDTCheckResultCell.m').read_text()
    model = MODEL.read_text()
    insertion = '[rootSpecifiers addObjectsFromArray:[self vdtCheckResultSpecifiers]];'
    assert owner.count(insertion) == 1 and owner.index(insertion) > owner.index('[rootSpecifiers addObjectsFromArray:[self vdtResourceRuleSpecifiers]];')
    assert 'vdtResourceReceiptText' not in owner
    assert 'Nice execution status' not in nice and 'Check / retry nice' not in nice
    assert adapter.count('VDTLoc(self.class, @"Check / retry nice")') == 1
    assert 'index < 3' in adapter and 'VDTCheckResultSpecifier(@{})' in adapter
    # Reuse the focused selected-link/detail/footer/cached-row contracts rather
    # than forbidding the comfortable native navigation they now implement.
    navigation_source_contracts()
    summary_source_contracts()
    assert '[refresh setButtonAction:' not in adapter
    assert 'compactState' in cell and 'VDTCheckToneForModel(model)' in cell
    for removed in ('checkSummary', 'checkTime', 'checkScope', 'model[@"state"]', 'model[@"summary"]'):
        assert removed not in cell, 'expanded result content returned: ' + removed
    assert cell.count('[UILabel new]') == 1 and 'VDTSummaryChipText(model, self.class)' in cell
    assert 'VDTCheckResultSpecifier(@{}, NO)' not in adapter
    assert 'VDTNiceMatchingStatusWithHost(' in reader and 'VDTResourceMatchingStatus(' in reader
    assert 'VDTCheckResultModels(' in reader
    assert 'cellClass' in cell and 'VDTCheckResultCell.class' in cell
    assert 'self.checkTitle.numberOfLines = 0' in cell and 'adjustsFontForContentSizeCategory = YES' in cell
    assert 'UIContentSizeCategoryIsAccessibilityCategory' in cell
    assert 'vdtMarkNiceCheckPendingSince:stamp' in nice and 'vdtRefreshCheckResults' in nice
    pending = '- (void)vdtMarkNiceCheckPendingSince:(NSTimeInterval)stamp'
    for header, implementation in (
            (PREFS / 'VDTProcessConfiguration.h', owner),
            (ROOT / 'tests/independent_rules_stubs/PreferencesHost.h',
             (ROOT / 'tests/test_independent_rules_native.mm').read_text())):
        assert pending + ';' in header.read_text() and pending + ' {' in implementation
    assert '[_checkResults markNicePendingSince:stamp]' in function_source(owner, pending)
    assert '- (void)markNicePendingSince:(NSTimeInterval)stamp;' in (PREFS / 'VDTCheckResultsPreferences.h').read_text()
    assert '- (void)markNicePendingSince:(NSTimeInterval)stamp {' in adapter
    observer = function_source(nice, '- (instancetype)initWithOwner:')
    assert '[weakSelf refreshMatchingStatus];' in observer and 'dispatch_async' not in observer and 'Pending' not in observer
    assert 'notify_cancel(_resourceToken)' in adapter and '__weak VDTCheckResultsPreferences' in adapter
    for forbidden in ('notify_post(', 'memorystatus_control(', 'setpriority(', 'VDTResourceSetWriteEnabled', '_specifiers = nil'):
        assert forbidden not in adapter + model + reader, 'read-only display violated: ' + forbidden
    for prefix in ('- (void)refreshDisplay', '- (void)reloadModels'):
        assert 'requestRetry' not in function_source(adapter, prefix)
    assert '[[_owner vdtNicePreferences] requestRetry]' in function_source(adapter, '- (void)requestNiceRetry')
    assert 'notify_post(VDT_NICE_RETRY_NOTIFICATION)' in function_source(nice, '- (void)requestRetry {')
    assert '$(wildcard *.m)' in (PREFS / 'Makefile').read_text(), 'new UI files not built'
    # Independent, exact CPU and settings checks: do not rely on regenerated
    # formal projections to rubber-stamp changed CPU behavior.
    previous = subprocess.check_output(['git', 'show', BASE + ':vedetteprefs/VDTProcessConfiguration.m'], cwd=ROOT).decode()
    for prefix in ('- (void)setProcessConfigValue:', '- (id)readProcessConfigValue:'):
        assert function_source(owner, prefix) == function_source(previous, prefix), 'CPU behavior changed'
    def cpu_rows(text):
        start = text.index('        NSString *validIdentifier = [self validIdentifier];')
        end = text.index('        // Keep the nice controls independent', start)
        return text[start:end]
    assert cpu_rows(owner) == cpu_rows(previous), 'original CPU layout changed'
    old_nice = subprocess.check_output(['git', 'show', BASE + ':vedetteprefs/VDTNicePreferences.m'], cwd=ROOT).decode()
    for prefix in ('- (void)setPreferenceValue:', '- (id)readPreferenceValue:'):
        assert function_source(nice, prefix) == function_source(old_nice, prefix), 'nice action changed'
    for prefix, request in (('- (void)requestRetry {', 'notify_post(VDT_NICE_RETRY_NOTIFICATION)'),
                            ('- (void)saveValue:', 'VDTNiceSavePreference('),
                            ('- (void)removeIndependentNiceRule', 'VDTNiceRemoveIndependentRule(')):
        body = function_source(nice, prefix)
        assert body.index('VDTNiceLastReceiptStamp()') < body.index(request) < body.index('setPendingStatusAndReloadSince:stamp')
    en = read_strings(PREFS / 'Resources/en.lproj/Localizable.strings')
    zh = read_strings(PREFS / 'Resources/zh-Hans.lproj/Localizable.strings')
    required = set(re.findall(r'VDTCheckText\(localize,\s*@"([^"\n]+)"', model))
    for prefix in ('static NSString *VDTCheckNiceState(', 'static NSString *VDTCheckResourceState('):
        body = function_source(model, prefix)
        required |= set(re.findall(r'return @"([^"\n]+)"', body))
        required |= set(re.findall(r'@"[^"\n]+": @"([^"\n]+)"', body))
    required |= {'nice', 'Memory', 'Reclaim priority', 'Recent check results', 'Check details', 'Refresh display',
                 'Check / retry nice', 'Multiple instances; selected instance only',
                 'Multiple instances; individual readbacks unavailable', 'Recorded instances: %@',
                 'Original: %@', 'errno: %@', 'Pending targets: %@', 'Selected PID: %@', 'Skip code: %@',
                 'Nice receipt exceeds size limit', 'Nice receipt unavailable', 'Receipt saved at'}
    required |= {'Last apply result', 'Applied', 'Restored', 'Not enabled', 'Pending', 'Not confirmed', 'Not applied', 'Partly confirmed'}
    validate_keys(required, en, zh)
    print('PASS check-result source wiring, summary/reader/localization, selected navigation, compact rows, CPU/nice freeze (source only; not UIKit/Foundation)')


def mutants(source):
    changes = [
        ('compact-unknown-as-success', 'NSString *compactState = @"Not confirmed", *compactTone = @"neutral";',
         'NSString *compactState = @"Confirmed", *compactTone = @"ok";', 'compact-missing-not-success'),
        ('policy-is-success', 'case VDTApplySkipUnsupported: return @"Rule not applied";',
         'case VDTApplySkipUnsupported: return @"Rule readback matched";', 'skip-not-success'),
        ('unlimited-active-attrs', '[pair[1] longLongValue] == VDT_APPLY_UNLIMITED_ATTRS &&',
         'YES &&', 'reject-partial-unlimited'),
        ('unlimited-inactive-attrs', '[pair[3] longLongValue] == VDT_APPLY_UNLIMITED_ATTRS)',
         'YES)', 'reject-partial-unlimited'),
        ('borrow-overall-state', 'return @"Side result not recorded";',
         'return @"Rule readback matched";', 'no-overall-fallback'),
        ('invent-missing-readback', 'NSString *observed = memory ? VDTCheckMemoryReadback(rawObserved, localize)\n        : (VDTCheckNumber(rawObserved) ?: VDTCheckText(localize, @"Not recorded"));',
         'NSString *observed = memory ? VDTCheckMemoryReadback(rawObserved, localize)\n        : (VDTCheckNumber(rawObserved) ?: target);', 'missing-readback'),
        ('forget-oldest-check', '(receipt[@"oldestCheckedAt"] ?: receipt[@"checkedAt"])',
         'receipt[@"checkedAt"]', 'receipt-time'),
        ('receipt-error-as-applied', '? @"Nice receipt exceeds size limit" : @"Nice receipt unavailable";',
         '? @"Nice state applied" : @"Nice receipt unavailable";', 'nice-status-limit'),
        ('receipt-save-time-as-check', '(receipt[@"oldestCheckedAt"] ?: receipt[@"checkedAt"])',
         '(receipt[@"oldestCheckedAt"] ?: receipt[@"checkedAt"] ?: receipt[@"receiptUpdatedAt"])', 'nice-status-no-check-time'),
        ('summary-confirmed-as-partial', 'VDTCheckText(localize, @"Confirmed (%@/%@)")',
         'VDTCheckText(localize, @"Partly confirmed (%@/%@)")', 'summary-all-confirmed'),
        ('summary-ignore-row-batch', ' || ![batch isEqual:rowBatch]', '', 'summary-stale-row'),
        ('summary-force-latest-batch', '([batch isEqual:latest[@"batch"]] &&', '(![batch isEqual:latest[@"batch"]] ||', 'summary-other-batch'),
        ('summary-ignore-enumeration', '![summary[@"enumerationComplete"] isEqual:latest[@"enumerationComplete"]]',
         'NO', 'summary-enumeration-disagrees'),
        ('drop-local-pending', 'else if (localPending) compactState = @"Checking…";',
         'else if (localPending) compactState = @"Confirmed";', 'nice-local-pending'),
        ('diagnostic-target-expands', 'memory ? VDTCheckRawPair(executionTarget) : VDTCheckNumber(executionTarget)',
         'memory ? (VDTCheckPair(executionTarget) ? [executionTarget description] : nil) : VDTCheckNumber(executionTarget)', 'target-pair-compact'),
        ('partial-coverage-looks-complete', 'counts.applied == counts.total',
         'counts.applied > 0', 'summary-partial-coverage'),
    ]
    for name, old, new, expected in changes:
        assert source.count(old) == 1, 'non-unique mutation: ' + name
        yield name, source.replace(old, new, 1), expected


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--require-native', action='store_true')
    p.add_argument('--source-only', action='store_true', help='Run source contracts only, never a native pass')
    args = p.parse_args()
    if args.source_only:
        if args.require_native:
            p.error('--source-only cannot satisfy --require-native')
        source_contracts()
        return 0
    if platform.system() != 'Darwin':
        print('SKIP check-result native gate: requires Darwin Foundation; no local build performed')
        return 1 if args.require_native else 77
    source_contracts()
    source = MODEL.read_text()
    with tempfile.TemporaryDirectory(prefix='vdt-check-model-') as directory:
        root = Path(directory)
        def build(text):
            src = root / 'VDTCheckResultModel.m'; src.write_text(text)
            binary = root / 'check-model'
            command = ['xcrun', 'clang', '-std=gnu11', '-fobjc-arc', '-fblocks', '-O1',
                       '-Wall', '-Wextra', '-Werror', '-I' + str(PREFS), '-I' + str(ROOT),
                       str(src), str(ROOT / 'tests/test_check_result_model_native.m'),
                       '-framework', 'Foundation', '-framework', 'CoreFoundation', '-o', str(binary)]
            subprocess.run(command, cwd=ROOT, check=True)
            return binary
        binary = build(source)
        subprocess.run([str(binary)], cwd=root, check=True)
        import resource
        resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
        for name, altered, expected in mutants(source):
            binary = build(altered)  # compile errors fail, never count as mutant kills
            result = subprocess.run([str(binary)], cwd=root, capture_output=True, text=True)
            assert result.returncode != 0 and 'CHECK_MODEL_FAIL:' + expected in result.stderr, \
                'mutant survived or failed off-target: ' + name + '\n' + result.stderr
            print('KILLED compiled display-model mutant:', name)
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
