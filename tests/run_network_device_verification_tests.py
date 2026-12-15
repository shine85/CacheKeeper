"""macOS algorithm and Foundation IO tests; the Hook shim is NOT device evidence.

The device target must link its real system Hook library. This runner never
compiles network_cache_tests.m and therefore does not replace production dladdr.
"""
from pathlib import Path
import argparse
import atexit
import hashlib
import json
import shutil
import subprocess
import sys
import tempfile


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--project-root', type=Path)
    parser.add_argument('--check-implementation', action='store_true')
    args = parser.parse_args()
    root = (args.project_root or Path(__file__).resolve().parents[1]).resolve()
    core = root / 'tools/verify/AxsCacheKeeperNetworkVerification.m'
    if args.check_implementation:
        if not core.is_file():
            print('FAIL: network verification: implementation has not been created')
            return 1
        session = (root / 'tools/verify/AxsCacheKeeperVerificationSession.m').read_text(encoding='utf-8')
        required = (
            'ancestorIdentities',
            'fstat(owner,&ancestorMetadata)',
            'axs_cachekeeper_session_matches(ancestorMetadata,ancestorIdentities[j])',
        )
        missing = [token for token in required if token not in session]
        if missing:
            print('FAIL: cleanup ancestor identity guard missing: ' + ','.join(missing))
            return 1
        print('PRESENT: cleanup rechecks every recorded ancestor identity before unlink.')
        print('PRESENT: implementation exists; this is not native behavior validation.')
        return 0
    if sys.platform != 'darwin' or not shutil.which('xcrun'):
        print('UNAVAILABLE: network device verification requires Apple Foundation and xcrun; no native RED/GREEN ran.')
        return 2
    source = subprocess.check_output(['git', 'rev-parse', 'HEAD'], cwd=root, text=True, timeout=15).strip()
    if len(source) != 40 or any(c not in '0123456789abcdef' for c in source):
        raise RuntimeError('a complete source SHA is required')
    (root / 'tmp').mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(prefix='network-verification-tests-', dir=root / 'tmp') as directory:
        work = Path(directory).resolve()
        flags = ['xcrun', 'clang', '@' + str(root / 'CacheKeeperARCFlags.rsp'), '-fblocks', '-Wall', '-Wextra',
                 '-Werror=format', '-Werror=implicit-function-declaration',
                 '-DAXS_CACHEKEEPER_VERIFY_TEST_SHIM=1',
                 '-DAXS_CACHEKEEPER_VERIFY_SOURCE="' + source + '"',
                 '-DAXS_CACHEKEEPER_VERIFY_VERSION="native-test"',
                 '-I' + str(root / 'tests/include'), '-I' + str(root), '-framework', 'Foundation']
        test = root / 'tests/network_device_verification_tests.m'
        missing = work / 'missing-implementation'
        # weak_import preserves a NULL check at runtime; this fixture alone has
        # no library defining the symbol, so permit exactly that unresolved name.
        # Every implementation/CLI/device build retains ordinary strict linking.
        subprocess.run(flags + ['-Wl,-U,_axs_cachekeeper_verify_network', str(test), '-o', str(missing)],
                       check=True, timeout=60)
        red = subprocess.run([str(missing)], capture_output=True, text=True, timeout=15)
        if red.returncode != 1 or red.stdout.strip() or red.stderr.strip() != 'FAIL: network verification: verification implementation is available':
            raise RuntimeError('missing implementation must fail only its result-contract assertion: ' + red.stderr)
        print('PASS: precise missing implementation RED')
        dependencies = [str(core), str(root / 'AxsCacheKeeperNetworkCache.m')]
        binary = work / 'verification-tests'
        subprocess.run(flags + [str(test), *dependencies, '-o', str(binary)], check=True, timeout=60)
        cli = work / 'ckverify'
        subprocess.run(flags + [str(root / 'tools/verify/main.m'), *dependencies, '-o', str(cli)], check=True, timeout=60)
        # /private is stripped only for existing paths. The CLI must compare the
        # caller's output contract without consulting the absent result file.
        private_temporary = tempfile.TemporaryDirectory(prefix='cachekeeper-private-', dir='/private/tmp')
        atexit.register(private_temporary.cleanup)
        private_work = Path(private_temporary.name)
        assert private_work.is_dir() and str(private_work).startswith('/private/tmp/')
        alias_fixture = private_work / 'cachekeeper-verify-cli-private'
        alias_fixture.mkdir(mode=0o700)
        alias_output = alias_fixture / 'phase-control-producer.json'
        baseline = subprocess.check_output(['git', 'show',
            'd594a4fe1210b883c27e2f8b97f60e2e6e76ecce:tools/verify/main.m'], cwd=root, timeout=15)
        assert hashlib.sha256(baseline).hexdigest() == 'cb73006b4cd08c47f84e4c3e926221fa75a179097169c07c5864affec45d66a0'
        old_main = work / 'cli-before.m'
        old_main.write_bytes(baseline)
        old_cli = work / 'ckverify-before'
        subprocess.run(flags + ['-I' + str(root / 'tools/verify'), str(old_main), *dependencies, '-o', str(old_cli)], check=True, timeout=60)
        private_args = ['--phase', 'control-producer', '--fixture', str(alias_fixture),
                        '--initializer', 'path', '--output', str(alias_output)]
        red = subprocess.run([str(old_cli), *private_args], capture_output=True, text=True, timeout=15)
        assert red.returncode == 10 and not red.stdout and red.stderr.startswith('Usage: ckverify '), red
        assert not list(alias_fixture.iterdir()), 'CLI RED must precede every fixture write'
        print('PASS: exact 276.1 existing /private root and absent output CLI RED exit10')
        accepted = subprocess.run([str(cli), *private_args], capture_output=True, text=True, timeout=45)
        assert accepted.returncode == 0, accepted.stdout + accepted.stderr
        assert json.loads(accepted.stdout) == json.loads(alias_output.read_bytes())
        expected_children = {'owner.json', 'phase-control-producer.json', 'control-request', 'control-task'}
        assert {child.name for child in alias_fixture.iterdir()} == expected_children, \
            'real CLI writes only its owner record, result and two dedicated cache directories'
        for cache_name in ('control-request', 'control-task'):
            cache_directory = alias_fixture / cache_name
            assert cache_directory.is_dir() and not cache_directory.is_symlink(), cache_directory
        # Foundation owns the cache contents. Keep the exact, isolated fixture
        # under TemporaryDirectory's cleanup instead of guessing its layout.
        print('PASS: real CLI accepts existing /private root with absent output')

        session = work / 'cli-session'
        subprocess.run(flags + [str(root / 'tests/network_cli_session_tests.m'),
            str(root / 'tools/verify/AxsCacheKeeperVerificationSession.m'), '-o', str(session)], check=True, timeout=60)
        session_home = private_work / 'session-output'
        session_home.mkdir(mode=0o700)
        full = subprocess.run([str(session), str(cli), str(session_home), source, 'passed'],
                              capture_output=True, text=True, timeout=60)
        assert full.returncode == 0, full.stdout + full.stderr
        full_report = json.loads(full.stdout)
        assert full_report['fixtureCleanupPerformed'] and full_report['retention'] == 'cleanedOwnedFixtures'
        assert len({x['spawnedPID'] for x in full_report['phases']}) == 8
        assert all(x['result']['state'] == 'passed' for x in full_report['phases'])
        assert not list(session_home.iterdir())
        print('PASS: actual CLI and supervisor complete eight fresh-process path/url phases under /private')

        # An exec-only argument injector preserves the supervisor's child PID.
        # The failure JSON and its filtering are produced by the real CLI/core.
        injector_source = work / 'invalid-output.c'
        injector_source.write_text('#include <unistd.h>\nint main(int n,char **v){if(n!=9)return 9;'
            'v[8]="/cachekeeper-output-must-never-exist.json";execv(' + json.dumps(str(cli)) + ',v);return 9;}\n')
        injector = work / 'ckverify-invalid-output'
        subprocess.run(['xcrun', 'clang', '-Wall', '-Wextra', str(injector_source), '-o', str(injector)], check=True, timeout=60)
        failure_home = private_work / 'session-invalid-output'
        failure_home.mkdir(mode=0o700)
        failed = subprocess.run([str(session), str(injector), str(failure_home), source, 'invalid-output'],
                                capture_output=True, text=True, timeout=15)
        assert failed.returncode == 0, failed.stdout + failed.stderr
        failure_report = json.loads(failed.stdout)
        assert failure_report['phases'][0]['exitCode'] == 10
        assert failure_report['phases'][0]['resultReadReason'] == 'resultMissing'
        assert not Path('/cachekeeper-output-must-never-exist.json').exists()
        assert len(list(failure_home.iterdir())) == 1
        retained_fixture = next(failure_home.iterdir())
        assert retained_fixture.name.startswith('cachekeeper-verify-') and not list(retained_fixture.iterdir())
        assert 'cachekeeper-output-must-never-exist' not in failed.stdout
        print('PASS: real CLI rejection reaches supervisor as fixed identity-bound reason without a result')
        retained_fixture.rmdir()
        failure_home.rmdir()
        session_home.rmdir()
        production = (root / 'AxsCacheKeeperNetworkCache.m').read_text(encoding='utf-8-sig')
        # Refuse the real shared-cache restore once or persistently. Even a
        # successful cleanup must never convert the first failed phase to green.
        setter = 'axs_cachekeeper_original_set_capacity(cache,@selector(setDiskCapacity:),desired);'
        assert production.count(setter) == 1
        readback = 'observed=cache.diskCapacity;\n            matches=observed==desired;'
        assert production.count(readback) == 1
        reject = '@throw [NSException exceptionWithName:@"Rejected" reason:nil userInfo:nil];'
        restoring = 'desired && cache==NSURLCache.sharedURLCache'
        for fault, target, replacement, outcome, recovered in (
            ('once', setter, f'static unsigned attempts; if ({restoring} && ++attempts==1) {reject}\n{setter}', 'setterException', True),
            ('persistent', setter, f'if ({restoring}) {reject}\n{setter}', 'setterException', False),
            ('getter', readback, f'if ({restoring}) {reject}\n{readback}', 'readbackException', False),
            ('mismatch', setter, setter.replace(',desired);', ',0);'), 'capacityMismatch', False),
        ):
            altered = work / ('reject-' + fault + '.m')
            altered.write_text(production.replace(target, replacement), encoding='utf-8')
            broken = work / ('reject-' + fault)
            subprocess.run(flags + [str(root / 'tools/verify/main.m'), str(core), str(altered), '-o', str(broken)],
                           check=True, timeout=60)
            home = private_work / ('session-reject-' + fault)
            home.mkdir(mode=0o700)
            observed = subprocess.run([str(session), str(broken), str(home), source, 'disable-failed'],
                                      capture_output=True, text=True, timeout=60)
            assert observed.returncode == 0, observed.stdout + observed.stderr
            stopped = json.loads(observed.stdout)
            assert not stopped['fixtureCleanupPerformed'] and len(stopped['fixtures']) == 1
            directory = home / stopped['fixtures'][0]['relativePath']
            failed = stopped['phases'][-1]['result']
            assert failed == json.loads((directory / 'phase-producer.json').read_bytes())
            assert not (directory / 'phase-verifier.json').exists()
            assert failed['reason'] == 'production-hook-disable-failed' and failed['state'] == 'failed'
            assert [(x['stage'], x['entry'], x['storagePolicy']) for x in failed['observations']] == [
                (stage, entry, policy) for stage, policy in [('allowed', 0), ('restricted', 1)]
                for entry in ('request', 'task')]
            assert failed['failureCleanupDisabled'] is recovered
            first = failed['disableEvidence']
            assert first['shared']['pending'] and first['shared']['dirty']
            assert first['shared']['lastWriteOutcome'] == outcome
            assert first['shared']['failed'] == (fault != 'mismatch')
            assert first['shared']['lastReadbackBytes'] == (0 if fault == 'mismatch' else None)
            assert first['shared']['desiredBytes'] == 8388608 and not first['prevent']
            cleanup = failed['cleanupEvidence']['shared']
            assert cleanup['pending'] is not recovered
            assert cleanup['lastWriteOutcome'] == ('matched' if recovered else outcome)
            print('PASS: real CLI retains first disable failure, cleanup:', fault, recovered)
        private_temporary.cleanup()
        atexit.unregister(private_temporary.cleanup)

        def fixture(name):
            path = work / ('cachekeeper-verify-' + name)
            path.mkdir(mode=0o700)
            return path

        def run(path, phase, kind, expected='passed', executable=None):
            result = subprocess.run([str(executable or binary), str(path), phase, kind, expected], capture_output=True, text=True, timeout=45)
            if result.returncode:
                raise RuntimeError(result.stdout + result.stderr)
            report = json.loads(result.stdout)
            print('PASS:', kind, phase, report['state'], report.get('reason', ''))
            return report

        for kind in ('path', 'url'):
            path = fixture(kind)
            for phase in ('control-producer', 'control-verifier', 'producer', 'verifier'):
                report = run(path, phase, kind)
                assert report['evidenceScope'] == 'macos-algorithm-shim'
                persisted = json.loads((path / ('phase-' + phase + '.json')).read_text())
                assert persisted == report
                if phase == 'producer':
                    assert report['sharedDiskCapacity'] == {'allowed': 8388608, 'restricted': 0, 'restored': 8388608}
                    assert [item['storagePolicy'] for item in report['observations']] == [0, 0, 1, 1, 0, 0]
                    assert all(item['taskResumed'] is False for item in report['observations'])
            reads = report['observations']
            assert len(reads) == 6
            assert all(item['outcome'] == ('miss' if item['stage'] == 'restricted' else 'hit') for item in reads)
            run(path, 'verifier', kind, 'failed')
        # A false disable success must fail the capacity check. The two store
        # mutations must still reach and fail independent disk verification.
        mutations = (
            ('unrestricted-store',
             'if (!prevent || response.storagePolicy!=NSURLCacheStorageAllowed) return response;',
             'if (!prevent || response.storagePolicy==NSURLCacheStorageAllowed) return response;',
             'restricted-response-persisted'),
            ('lost-disable',
             'BOOL axs_cachekeeper_configure_network_cache(BOOL prevent) {',
             'BOOL axs_cachekeeper_configure_network_cache(BOOL prevent) { if (!prevent) return YES;',
             'shared-capacity-mismatch'),
            ('lost-store-restore',
             'prevent=axs_cachekeeper_prevent_network; }',
             'prevent=YES; }',
             'expected-cache-hit-missing'),
        )
        for name, before, after, reason in mutations:
            if production.count(before) != 1:
                raise RuntimeError('ambiguous production mutation anchor: ' + name)
            mutated = work / (name + '.m')
            mutated.write_text(production.replace(before, after), encoding='utf-8')
            bad_binary = work / name
            subprocess.run(flags + [str(test), str(core), str(mutated), '-o', str(bad_binary)], check=True, timeout=60)
            path = fixture(name)
            for phase in ('control-producer', 'control-verifier'):
                run(path, phase, 'path', executable=bad_binary)
            if name == 'lost-disable':
                report = run(path, 'producer', 'path', 'failed', bad_binary)
                assert report['sharedDiskCapacity']['restored'] == 0
                assert report['disableEvidence']['prevent'] and len(report['observations']) == 4
            else:
                run(path, 'producer', 'path', executable=bad_binary)
                report = run(path, 'verifier', 'path', 'failed', bad_binary)
            assert report['reason'] == reason, report
            print('PASS: precise production behavior RED:', name, reason)
        # A missing task used to silently run the request path under a task label.
        task_lookup = 'task=tasks[stage];'
        implementation = core.read_text(encoding='utf-8')
        assert implementation.count(task_lookup) == 1
        no_task = work / 'no-task.m'
        no_task.write_text(implementation.replace(task_lookup, 'task=tasks[@"absent"];'), encoding='utf-8')
        no_task_binary = work / 'no-task-test'
        subprocess.run(flags + ['-I' + str(core.parent), str(test), str(no_task), dependencies[1],
                                '-o', str(no_task_binary)], check=True, timeout=60)
        rejected = run(fixture('no-task'), 'control-producer', 'path', 'failed', no_task_binary)
        assert rejected['reason'] == 'task-current-request-unavailable'
        assert [item['entry'] for item in rejected['observations']] == ['request']
        timeout = fixture('timeout')
        run(timeout, 'control-producer', 'path', 'task-read-timeout')
        same_process = fixture('same-process')
        run(same_process, 'control-producer', 'path', 'same-process')
        missing_phase = fixture('missing-phase')
        run(missing_phase, 'verifier', 'path', 'failed')
        unowned = fixture('unowned-content')
        (unowned / 'keep.txt').write_text('preserve', encoding='utf-8')
        run(unowned, 'control-producer', 'path', 'failed')
        assert (unowned / 'keep.txt').read_text() == 'preserve'
        linked = work / 'cachekeeper-verify-link'
        linked.symlink_to(unowned, target_is_directory=True)
        run(linked, 'control-producer', 'path', 'failed')
        linked_parent = work / 'linked-parent'
        linked_parent.symlink_to(work, target_is_directory=True)
        parent_target = fixture('parent-target')
        run(linked_parent / parent_target.name, 'control-producer', 'path', 'failed')
        assert not list(parent_target.iterdir())
        traversal_parent = work / 'traversal-subdir'
        traversal_parent.mkdir()
        traversal = str(linked_parent / traversal_parent.name) + '/../' + parent_target.name
        report = run(traversal, 'control-producer', 'path', 'failed')
        assert report['reason'] == 'fixture-root-traversal'
        assert not list(parent_target.iterdir())
        linked_child = fixture('linked-child')
        run(linked_child, 'control-producer', 'path')
        (linked_child / 'control-request' / 'unexpected-link').symlink_to(unowned)
        run(linked_child, 'control-verifier', 'path', 'failed')
        for name, mutate in (
            ('malformed', lambda p: (p / 'phase-control-producer.json').write_text('{', encoding='utf-8')),
            ('source', lambda p: rewrite(p / 'phase-control-producer.json', 'sourceRevision', '0' * 40)),
            ('platform', lambda p: rewrite(p / 'phase-control-producer.json', 'platform', 'wrong-platform')),
            ('duplicate-entry', lambda p: duplicate_observation(p / 'phase-control-producer.json')),
        ):
            path = fixture(name)
            run(path, 'control-producer', 'path')
            mutate(path)
            run(path, 'control-verifier', 'path', 'failed')
        path = fixture('cli')
        output = path / 'phase-control-producer.json'
        result = subprocess.run([str(cli), '--phase', 'control-producer', '--fixture', str(path),
                                 '--initializer', 'path', '--output', str(output)], capture_output=True, text=True, timeout=45)
        assert result.returncode == 0, result.stdout + result.stderr
        assert json.loads(result.stdout) == json.loads(output.read_text())
        wrong_output = work / 'must-not-exist.json'
        result = subprocess.run([str(cli), '--phase', 'producer', '--fixture', str(path),
                                 '--initializer', 'path', '--output', str(wrong_output)], capture_output=True, text=True, timeout=15)
        assert result.returncode != 0 and not wrong_output.exists()
    print('PASS: real macOS Foundation algorithm; iOS system Hook execution remains unverified.')
    return 0


def rewrite(path, key, value):
    report = json.loads(path.read_text())
    report[key] = value
    path.write_text(json.dumps(report), encoding='utf-8')


def duplicate_observation(path):
    report = json.loads(path.read_text())
    report['observations'][1] = report['observations'][0]
    path.write_text(json.dumps(report), encoding='utf-8')


if __name__ == '__main__':
    raise SystemExit(main())
