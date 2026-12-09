"""Prove real root strong-ownership rejection and the current complete probe suite."""
import json
from collections import Counter
from pathlib import Path
import re
import shutil
import sys

from run_image_framework_tests import run_stage, require_result
from run_ui_tests import cancellation_signals

ROOT = Path(__file__).resolve().parents[1]
CLASS = 'AxsCacheKeeperSearchProbeTests'
METHOD = 'testAncestorDepthAndWeakOwnership'
TAG = 'SEARCH_WEAK_OWNERSHIP:'


def require_red(code, summary):
    failures = summary.get('testFailures', [])
    if (code != 65 or summary.get('totalTestCount') != 1 or summary.get('failedTests') != 1
            or summary.get('skippedTests', 0) != 0 or len(failures) != 1
            or METHOD not in str(failures[0]) or TAG not in failures[0].get('failureText', '')):
        raise RuntimeError('strong root mutation did not fail solely at the real weak ownership assertion')


def require_methods(log, methods, red):
    events = re.findall(r"Test Case '-\[" + CLASS + r" (test\w+)\]' (started|passed|failed|skipped)", log)
    expected = Counter(methods)
    outcome = 'failed' if red else 'passed'
    if (Counter(name for name, state in events if state == 'started') != expected
            or Counter(name for name, state in events if state == outcome) != expected
            or any(state not in ('started', outcome) for _, state in events)):
        raise RuntimeError('actual SearchProbe methods do not match requested complete outcomes')


def mutation(output):
    # Keep original include depths and real implementation; change only the root's ownership qualifier.
    tree = output / 'red-source'
    prefs = tree / 'Prefs'
    tests = tree / 'tests/ui'
    prefs.mkdir(parents=True)
    tests.mkdir(parents=True)
    for path in (ROOT / 'Prefs').iterdir():
        if path.is_file():
            shutil.copy2(path, prefs / path.name)
    for path in ROOT.glob('*.h'):
        shutil.copy2(path, tree / path.name)
    for path in (ROOT / 'tests/ui').iterdir():
        if path.is_file():
            shutil.copy2(path, tests / path.name)
    header = prefs / 'SearchDiagnostics.h'
    old = '@property(nonatomic,weak) AxsCacheKeeperSearchDiagnostics *axs_cachekeeper_diagnostics;'
    source = header.read_text(encoding='utf-8')
    if source.count(old) != 1:
        raise ValueError('ambiguous actual root ownership property')
    header.write_text(source.replace(old, old.replace('nonatomic,weak', 'nonatomic,strong')), encoding='utf-8')
    return tree


def spec_for(output, tree=None):
    spec = (ROOT / 'tests/ui/project.yml').read_text(encoding='utf-8')
    # Both variants live at the original project depth (tmp/<directory>).
    if tree:
        for relative in ['Prefs/Settings.m', 'Prefs/SearchInput.m', 'Prefs/SearchDiagnostics.m', 'Prefs/SearchHitRouting.m',
                         'tests/ui/SearchProbeTests.m']:
            old = '../../' + relative
            replacement = str(tree / relative).replace('\\', '/')
            if spec.count(old) != 1:
                raise ValueError('ambiguous real source input: ' + relative)
            spec = spec.replace(old, replacement)
    path = output / 'project.yml'
    path.write_text(spec, encoding='utf-8')
    return path


def main():
    if sys.platform != 'darwin':
        print('UNAVAILABLE: search ownership requires macOS Simulator; no tests ran')
        return 2
    output = ROOT / 'tmp/search-ownership-results'
    output.mkdir(parents=True, exist_ok=True)
    summary = dict(state='running', stages=[])
    def save():
        (output / 'summary.json').write_text(json.dumps(summary, indent=2), encoding='utf-8')
    def call(name, command, timeout=60, check=True):
        return run_stage(output, summary, name, command, timeout, check)
    save()
    try:
        methods = re.findall(r'-\s*\(void\)(test\w+)\s*\{', (ROOT / 'tests/ui/SearchProbeTests.m').read_text(encoding='utf-8'))
        if len(methods) < 33 or len(set(methods)) != len(methods):
            raise ValueError('complete SearchProbe method manifest is invalid')
        summary['expectedCurrentMethods'] = methods
        devices = json.loads(call('devices', ['xcrun', 'simctl', 'list', 'devices', 'available', '-j'], 300).stdout)
        device = next(d['udid'] for runtime, rows in devices['devices'].items() if '.iOS-' in runtime
                      for d in rows if d.get('isAvailable') and d['name'].startswith('iPhone'))
        call('boot', ['xcrun', 'simctl', 'boot', device], check=False)
        call('bootstatus', ['xcrun', 'simctl', 'bootstatus', device, '-b'], 420)
        tree = mutation(output)
        for role in ['red', 'green']:
            project = ROOT / ('tmp/search-ownership-' + role)
            project.mkdir(parents=True, exist_ok=True)
            spec = spec_for(project, tree if role == 'red' else None)
            call(role + '-generate', ['xcodegen', 'generate', '--spec', str(spec), '--project', str(project), '--project-root', str(project)])
            options = ['-project', str(project / 'CacheKeeperInputTests.xcodeproj'), '-scheme', 'InputHarness',
                       '-destination', 'platform=iOS Simulator,id=' + device, '-derivedDataPath', str(project / 'DerivedData'),
                       '-only-testing:SearchProbeTests/' + CLASS + ('/' + METHOD if role == 'red' else ''),
                       '-skipPackageUpdates', 'CODE_SIGNING_ALLOWED=YES', 'CODE_SIGN_IDENTITY=-']
            call(role + '-build', ['xcodebuild', 'build-for-testing', *options], 600)
            result_path = output / (role + '.xcresult')
            result = call(role + '-test', ['xcodebuild', 'test-without-building', *options, '-resultBundlePath',
                          str(result_path), '-parallel-testing-enabled', 'NO'], 600, False)
            actual = json.loads(call(role + '-summary', ['xcrun', 'xcresulttool', 'get', 'test-results', 'summary',
                                          '--path', str(result_path), '--format', 'json']).stdout)
            if role == 'red':
                require_red(result.returncode, actual)
            else:
                require_result(result.returncode, actual, False, len(methods))
            require_methods(result.stdout + result.stderr, [METHOD] if role == 'red' else methods, role == 'red')
            summary[role] = actual
            save()
        summary['state'] = 'passed'
        save()
        print('PASS: actual root strong ownership precise RED and complete current SearchProbe GREEN')
        return 0
    except BaseException as error:
        summary.update(state='failed', error=str(error))
        save()
        raise


if __name__ == '__main__':
    with cancellation_signals():
        raise SystemExit(main())
