"""macOS algorithm and Foundation IO tests; the Hook shim is NOT device evidence.

The device target must link its real system Hook library. This runner never
compiles network_cache_tests.m and therefore does not replace production dladdr.
"""
from pathlib import Path
import argparse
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
        flags = ['xcrun', 'clang', '-fobjc-arc', '-fblocks', '-Wall', '-Wextra',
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
            reads = report['observations']
            assert len(reads) == 6
            assert all(item['outcome'] == ('miss' if item['stage'] == 'restricted' else 'hit') for item in reads)
            run(path, 'verifier', kind, 'failed')
        # These mutations break the actual production store boundary or disable
        # transition. The new oracle must fail on disk behavior, not a mock call.
        production = (root / 'AxsCacheKeeperNetworkCache.m').read_text(encoding='utf-8-sig')
        mutations = (
            ('unrestricted-store',
             'if (!prevent || response.storagePolicy!=NSURLCacheStorageAllowed) return response;',
             'if (!prevent || response.storagePolicy==NSURLCacheStorageAllowed) return response;',
             'restricted-response-persisted'),
            ('lost-disable',
             'BOOL axs_cachekeeper_configure_network_cache(BOOL prevent) {',
             'BOOL axs_cachekeeper_configure_network_cache(BOOL prevent) { if (!prevent) return YES;',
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
            for phase in ('control-producer', 'control-verifier', 'producer'):
                run(path, phase, 'path', executable=bad_binary)
            report = run(path, 'verifier', 'path', 'failed', bad_binary)
            assert report['reason'] == reason, report
            print('PASS: precise production behavior RED:', name, reason)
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
