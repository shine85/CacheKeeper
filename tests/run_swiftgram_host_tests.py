"""Run real pinned MediaBox behavior and preserve explicit contract limitations."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import sys

from run_image_framework_tests import run_stage, require_result
from run_ui_tests import cancellation_signals
from swiftgram.prepare_sources import SOURCE_REVISION, SCHEME, TARGET, verify_sources, project_spec

ROOT = Path(__file__).resolve().parents[1]
METHODS = (
    'testKeepResourceProtectsBytesUntilDisposedAndWritesResume',
    'testLowLevelRemovalLeavesStorageIndexAndReference',
    'testDisposingSubscriptionDoesNotCancelQueuedDeletion',
    'testCompletionDoesNotProveUnlinkSucceeded',
)
LIMITATIONS = (
    'lowLevelIndexTransaction=absent referenceAloneDoesNotRetainFile=true',
    'subscriptionDisposeCancelsQueuedDeletion=false',
    'completedSignalProvesDeletion=false failedUnlinkRetainsBytes=true',
)


def require_observations(log):
    for method in METHODS:
        for state in ('started', 'passed'):
            pattern = r"Test Case '-\[(?:\w+\.)?MediaBoxContractTests " + method + r"\]' " + state
            if len(re.findall(pattern, log)) != 1:
                raise RuntimeError('missing or duplicate real XCTest outcome: ' + method + ' ' + state)
    for limitation in LIMITATIONS:
        if ('CK_MEDIA_LIMITATION ' + limitation) not in log:
            raise RuntimeError('missing observed contract limitation: ' + limitation)
    if 'CK_MEDIA_OBSERVATION keepResource=preserved release=removed newWrite=readBack' not in log:
        raise RuntimeError('missing real retention and write readback observation')


def run(checkout):
    output = ROOT / 'tmp/swiftgram-host-results'
    output.mkdir(parents=True, exist_ok=True)
    summary = dict(state='running', sourceRevision=SOURCE_REVISION, stages=[],
                   scope='ownSyntheticDirectoryWithRealPinnedPostbox', productionContractComplete=False,
                   installedHostCompatibilityVerified=False, expectedMethods=list(METHODS))
    def save():
        (output / 'summary.json').write_text(json.dumps(summary, indent=2) + '\n', encoding='utf-8')
    def call(name, command, timeout=60, check=True):
        return run_stage(output, summary, name, command, timeout, check)
    save()
    if sys.platform != 'darwin':
        summary.update(state='unavailable', error='macOS with iPhone Simulator is required; no behavior tests ran')
        save()
        return 2
    try:
        test = ROOT / 'tests/swiftgram/MediaBoxContractTests.swift'
        source = verify_sources(checkout, output / 'source-inputs.json')
        summary['sourceFiles'] = len(source['files'])
        summary['testSHA256'] = hashlib.sha256(test.read_bytes()).hexdigest()
        spec = project_spec(checkout, test, output)
        spec_file = output / 'project.json'
        spec_file.write_text(json.dumps(spec, indent=2), encoding='utf-8')
        call('generate', ['xcodegen', 'generate', '--spec', str(spec_file), '--project', str(output), '--project-root', str(output)])
        devices = json.loads(call('devices', ['xcrun', 'simctl', 'list', 'devices', 'available', '-j'], 300).stdout)
        available = [d for runtime, rows in devices['devices'].items() if '.iOS-' in runtime
                     for d in rows if d.get('isAvailable') and d['name'].startswith('iPhone')]
        if not available:
            raise RuntimeError('no available iPhone Simulator')
        device = available[0]['udid']
        summary['device'] = device
        call('boot', ['xcrun', 'simctl', 'boot', device], check=False)
        call('bootstatus', ['xcrun', 'simctl', 'bootstatus', device, '-b'], 420)
        options = ['-project', str(output / (SCHEME + '.xcodeproj')), '-scheme', SCHEME,
                   '-destination', 'platform=iOS Simulator,id=' + device,
                   '-derivedDataPath', str(output / 'DerivedData'), '-only-testing:' + TARGET,
                   'CODE_SIGNING_ALLOWED=YES', 'CODE_SIGN_IDENTITY=-']
        call('build', ['xcodebuild', 'build-for-testing', *options], 1200)
        result_path = output / 'Results.xcresult'
        result = call('behavior', ['xcodebuild', 'test-without-building', *options,
                      '-resultBundlePath', str(result_path), '-parallel-testing-enabled', 'NO'], 600, False)
        actual = json.loads(call('result', ['xcrun', 'xcresulttool', 'get', 'test-results', 'summary',
                                '--path', str(result_path), '--format', 'json']).stdout)
        require_result(result.returncode, actual, False, len(METHODS))
        require_observations(result.stdout + result.stderr)
        summary.update(state='observed', actual=actual, limitations=list(LIMITATIONS))
        save()
        print('OBSERVED: real MediaBox behavior; production transaction, cancellation and error guarantees remain incomplete')
        return 0
    except BaseException as error:
        summary.update(state='failed', error=str(error))
        save()
        raise


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--checkout', type=Path, required=True)
    args = parser.parse_args()
    with cancellation_signals():
        return run(args.checkout.resolve())


if __name__ == '__main__':
    raise SystemExit(main())
