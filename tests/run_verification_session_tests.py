"""Real macOS Foundation/POSIX orchestration; protocol children are not iOS Hook evidence."""
from pathlib import Path
import argparse
import hashlib
import json
import re
import shutil
import subprocess
import sys
import tempfile
import time


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--project-root', type=Path)
    args = parser.parse_args()
    source = Path(__file__).resolve().parents[1]
    root = (args.project_root or source).resolve()
    if sys.platform != 'darwin' or not shutil.which('xcrun'):
        print('UNAVAILABLE: verification session requires macOS Foundation and xcrun; no behavior ran.')
        return 2
    (root / 'tmp').mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(prefix='verification-session-', dir=root / 'tmp') as workspace:
        output = Path(workspace)
        flags = ['xcrun', 'clang', '-fobjc-arc', '-fblocks', '-Wall', '-Wextra',
                 '-Werror=format', '-Werror=implicit-function-declaration',
                 '-DAXS_CACHEKEEPER_HOST_CLIENT_ONLY=1', '-DAXS_CACHEKEEPER_HOST_SERVER_ONLY=1',
                 '-I' + str(root), '-I' + str(root / 'tests'), '-I' + str(root / 'tests/include'),
                 '-I' + str(source / 'tools/diagnose'), '-I' + str(source / 'tools/verify'),
                 '-framework', 'Foundation']
        collector = source / 'tools/diagnose/AxsCacheKeeperStandaloneDiagnostics.m'
        session = source / 'tools/verify/AxsCacheKeeperVerificationSession.m'
        fixture = source / 'tests/verification_session_tests.m'
        dependencies = [root / name for name in (
            'AxsCacheKeeperCapacityService.m', 'AxsCacheKeeperCapacity.m', 'AxsCacheKeeperScanTask.m',
            'AxsCacheKeeperDirectories.m', 'AxsCacheKeeperInstallation.m', 'AxsCacheKeeperHostEvidence.m',
            'AxsCacheKeeperOperationInfo.m', 'AxsCacheKeeperReceipts.m')]
        baseline = subprocess.run(['git', 'show', 'b25062830c198b3504a5da1a771107f1abddd411:tools/diagnose/AxsCacheKeeperStandaloneDiagnostics.m'],
                                  cwd=root, capture_output=True, check=True, timeout=15).stdout
        assert hashlib.sha256(baseline).hexdigest() == 'a6d2e91583d115c99cace959823c05c6eb92a374e9d699fc346b3531b54603c1'
        old = output / 'collector-before.m'
        old.write_bytes(baseline)
        red = output / 'session-red'
        subprocess.run(flags + ['-DAXS_CACHEKEEPER_SESSION_BASELINE=1', str(fixture), str(old), str(session)] +
                       list(map(str, dependencies)) + ['-o', str(red)], check=True, timeout=60)
        home = output / 'red-home'
        home.mkdir()
        result = subprocess.run([str(red), 'collection', str(home)], text=True, capture_output=True, timeout=60)
        assert result.returncode == 1 and not result.stdout.strip() and re.findall(r'^FAIL:.*$', result.stderr, re.MULTILINE) == [
            'FAIL: verification-session: verification preparation runs before observation'], result.stdout + result.stderr
        print('PASS: fixed 252.1 missing verification preparation RED')
        green = output / 'session-tests'
        subprocess.run(flags + list(map(str, [fixture, collector, session] + dependencies)) + ['-o', str(green)],
                       check=True, timeout=60)
        for scenario in ('protocol', 'collection', 'collection-failed'):
            home = output / scenario
            home.mkdir(mode=0o700)
            subprocess.run([str(green), scenario, str(home)], check=True, timeout=60)
        cli = output / 'ckdiagnose'
        cli_identity = ['-DAXS_CACHEKEEPER_DIAGNOSE_SOURCE="' + 'a' * 40 + '"',
                        '-DAXS_CACHEKEEPER_DIAGNOSE_VERSION="test"']
        subprocess.run(flags + cli_identity + list(map(str, [source / 'tools/diagnose/main.m', collector, session] + dependencies)) +
                       ['-o', str(cli)], check=True, timeout=60)
        reports = output / 'cli-reports'
        reports.mkdir(mode=0o700)
        launched = subprocess.run([str(cli), '--background', '--duration', '1', '--output', str(reports),
                                   '--verify-tool', str(output / 'absent-verifier')],
                                  capture_output=True, text=True, timeout=20)
        messages = [json.loads(line) for line in launched.stdout.splitlines()]
        assert launched.returncode == 0 and [row['state'] for row in messages] == ['preparing', 'started'], launched.stderr
        assert messages[1]['phase'] == 'observing' and messages[1]['functionalAcceptanceAllowed'] is False
        assert '可以开始操作' not in launched.stderr and '请勿做功能验收' in launched.stderr
        report = Path(messages[1]['report'])
        current = json.loads(report.read_text())
        assert current['phase'] == 'observing' and current['processWindow']['samples'], current
        deadline = time.monotonic() + 20
        while current['state'] == 'running' and time.monotonic() < deadline:
            time.sleep(.1)
            current = json.loads(report.read_text())
        assert current['state'] == 'partial' and current['phase'] == 'finished', current
        assert current['networkVerification']['state'] == 'failed' and current['functionalAcceptanceAllowed'] is False
        assert current['networkVerification']['reason'] == 'toolUnavailable', current['networkVerification']
        assert current['savedBefore'] and current['faultsAfter'] and current['capacity']
        print('PASS: detached verification failure emits preparing then persisted observing and completes read-only report')
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
