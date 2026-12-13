"""真实 sh → Bash 批次 → native → consumer；新文件，无旧版本可备份。"""
import base64
import hashlib
import json
import os
from pathlib import Path
import shlex
import struct
import shutil
import unittest
import zipfile

import test_private_dynamic_launcher as legacy
from test_private_shell_launcher import mark_batch_pid, timeout_wrapper_prefix, wait_for_signal_helper
from test_private_dynamic_targets import multi_owner_fixture
import private_dynamic_profiles as profiles


class DynamicBatchLauncherTests(unittest.TestCase):
    def setUp(self):
        self.fixture = legacy.DynamicLauncherTests()
        self.fixture.setUp()
        self.addCleanup(self.fixture.doCleanups)
        fixture = self.fixture
        binary = fixture.work / 'structure-only'
        binary.write_bytes(legacy.signed_fixture())
        self.prepared = legacy.packager.prepare(binary, fixture.work / 'batch-prepared', batch=True)
        fixture.package = fixture.work / 'batch from zip'
        with zipfile.ZipFile(self.prepared['archive']) as archive:
            archive.extractall(fixture.package)
        # ZIP layout is actual; replace only its non-executable iOS structure fixture by host C.
        (fixture.package / 'ck-private-reader').write_bytes(
            legacy.native_tests.DynamicNativeReaderTests.executable().read_bytes())
        fixture.write_hashes()
        self.apps = {}
        registrations = ['#!/usr/bin/env bash', 'printf "%s\\n" "$2" >> "$CK_TEST_CALLS"', 'case "$2" in']
        fields = ['#!/usr/bin/env bash', 'case "$3" in']
        for target in profiles.BATCH_TARGETS:
            profile = profiles.get_profile(target)
            app = fixture.work / (target + '.app')
            app.mkdir()
            (app / 'Info.plist').write_text('technical fixture\n', encoding='ascii')
            relative = 'Main' if profile['image'] == 'PRIMARY' else profile['image']
            image = app / relative
            image.parent.mkdir(parents=True, exist_ok=True)
            image.write_bytes(multi_owner_fixture([
                (m['owner'], m['selector'], m['classMethod'], '@16@0:8')
                for m in profile['methods']], file_type=profile['fileType']))
            self.apps[target] = image
            registrations.append(shlex.quote(profile['bundle']) + ') printf "Path: %s\\n" ' +
                                 shlex.quote(legacy._shell_path(app)) + ' ;;')
            fields += [shlex.quote(legacy._shell_path(app / 'Info.plist')) + ')', 'case "$2" in']
            for key, value in {'CFBundleIdentifier': profile['bundle'], 'CFBundleExecutable': 'Main',
                               'CFBundleShortVersionString': '1.0', 'CFBundleVersion': '2'}.items():
                fields.append(key + ') printf "%s\\n" ' + shlex.quote(value) + ' ;;')
            fields += ['*) exit 9 ;;', 'esac ;;']
        registrations += ['*) exit 9 ;;', 'esac']
        fields += ['*) exit 9 ;;', 'esac']
        (fixture.bin / 'uicache').write_text('\n'.join(registrations) + '\n', encoding='utf-8', newline='\n')
        (fixture.bin / 'plutil').write_text('\n'.join(fields) + '\n', encoding='utf-8', newline='\n')
        self.calls = fixture.work / 'calls'

    def invoke(self, env=None, *, args=()):
        return self.fixture.invoke(dict(CK_TEST_CALLS=legacy._shell_path(self.calls), **(env or {})),
                                   entry_shell='sh', args=args)

    def test_self_check_only_success_never_queries_or_reads_any_target(self):
        result, output = self.invoke(args=('--self-check-only',))
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertFalse(self.calls.exists())
        self.assertEqual((output / 'mode.txt').read_text(), 'self-check-only-v1\n')
        self.assertEqual((output / 'index.tsv').read_bytes(), b'')
        self.assertEqual((output / 'startup/stdout.txt').read_bytes(), b'CK_PRIVATE_READER_SELF_CHECK_V1\n')
        self.assertEqual((output / 'startup/exit-code.txt').read_text(), '0\n')
        self.assertEqual((output / 'startup/reader-execution').read_bytes(),
                         (self.fixture.package / 'ck-private-reader').read_bytes())
        for target in profiles.BATCH_TARGETS:
            self.assertFalse((output / target).exists())
        replay = legacy.consumer.consume_batch(output)
        self.assertEqual(replay['kind'], 'cachekeeper.dynamicPrivateTechnicalSelfCheck')
        self.assertEqual(replay['state'], 'readerSelfCheckPassed', replay)
        self.assertEqual([row['state'] for row in replay['targets']], ['notAttempted'] * 3)
        self.assertFalse(replay['contractValidated'])

    def test_self_check_only_mode_cannot_hide_target_artifacts_or_invalid_mode(self):
        result, output = self.invoke(args=('--self-check-only',))
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        (output / profiles.BATCH_TARGETS[0]).mkdir()
        replay = legacy.consumer.consume_batch(output)
        self.assertEqual(replay['state'], 'partial')
        self.assertIn('selfCheckOnly:unexpectedTargetEvidence', replay['gaps'])
        (output / 'mode.txt').write_text('self-check-only-v1\nchanged\n', encoding='ascii')
        self.assertIn('mode:invalid', legacy.consumer.consume_batch(output)['gaps'])

    def test_self_check_only_does_not_require_app_query_utilities(self):
        for name in ('uicache', 'rootfs', 'jbroot', 'plutil'):
            (self.fixture.bin / name).rename(self.fixture.bin / (name + '.unused'))
        result, output = self.invoke(args=('--self-check-only',))
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertFalse(self.calls.exists())
        self.assertEqual((output / 'index.tsv').read_bytes(), b'')

    def test_self_check_only_failure_retains_exit_and_copy_without_queries(self):
        reader = self.fixture.package / 'ck-private-reader'
        reader.write_text('#!/usr/bin/env bash\nexit 137\n', encoding='ascii', newline='\n')
        self.fixture.write_hashes()
        result, output = self.invoke(args=('--self-check-only',))
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertFalse(self.calls.exists())
        self.assertEqual((output / 'startup/exit-code.txt').read_text(), '137\n')
        self.assertEqual((output / 'startup/reader-execution').read_bytes(), reader.read_bytes())
        self.assertEqual((output / 'installation.tsv').read_text(), 'failure\treader-self-check\n')

    def test_self_check_only_tamper_stops_before_reader_and_app_queries(self):
        with (self.fixture.package / 'ck-private-reader').open('ab') as stream:
            stream.write(b'changed')
        result, output = self.invoke(args=('--self-check-only',))
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertFalse(self.calls.exists())
        self.assertFalse((output / 'startup').exists())
        self.assertEqual((output / 'installation.tsv').read_text(), 'failure\tpayload-verification\n')

    def test_real_archive_runs_three_targets_in_order_and_replays_complete(self):
        result, output = self.invoke()
        replay = legacy.consumer.consume_batch(output)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr + str(replay))
        self.assertEqual(replay['state'], 'collectedWithinDeclaredScope', replay)
        self.assertEqual([len(row['methods']) for row in replay['targets']], [42, 10, 29])
        self.assertEqual(self.calls.read_text().splitlines(),
                         ['com.ss.iphone.ugc.Aweme', 'com.tencent.mqq', 'com.360buy.jdmobile'])

    def test_reader_mutation_after_first_target_is_preserved_as_per_target_evidence(self):
        package_reader = self.fixture.package / 'ck-private-reader'
        real_timeout = shutil.which('timeout', path=str(Path(self.fixture.shell).parent)) if os.name == 'nt' else shutil.which('timeout')
        self.assertIsNotNone(real_timeout)
        wrapper = self.fixture.bin / 'timeout'
        wrapper.write_text('\n'.join(timeout_wrapper_prefix(real_timeout, target='gurd-current')) + '\n' +
            f'  {shlex.quote(legacy._shell_path(Path(real_timeout)))} "${{original[@]}}"\n'
            '  code=$?\n'
            f'  printf changed >> {shlex.quote(legacy._shell_path(package_reader))}\n'
            '  exit "$code"\n',
            encoding='utf-8', newline='\n')

        result, output = self.invoke()

        self.assertEqual(result.returncode, 1, result.stdout + result.stderr +
                         (output / 'qq-current/payload-verification.txt').read_text() +
                         (output / 'qq-current/reader-integrity.tsv').read_text())
        replay = legacy.consumer.consume_batch(output)
        self.assertIn('batch:readerChangedBetweenTargets', replay['gaps'],
                      result.stdout + result.stderr + json.dumps(replay, indent=2))
        self.assertEqual([row['state'] for row in replay['targets']],
                         ['collectedWithinDeclaredScope', 'partial', 'partial'])
        self.assertIn('readerIntegrity:changedSincePreviousTarget', replay['targets'][1]['gaps'])
        first_validation = (output / 'gurd-current/payload-verification.txt').read_text()
        second_validation = (output / 'qq-current/payload-verification.txt').read_text()
        self.assertIn('ck-private-reader: OK', first_validation)
        self.assertIn('ck-private-reader: FAILED', second_validation)
        self.assertRegex(second_validation, r'WARNING: 1 computed checksum did NOT match')
        first_digests = (output / 'gurd-current/reader-integrity.tsv').read_text().splitlines()
        second_digests = (output / 'qq-current/reader-integrity.tsv').read_text().splitlines()
        self.assertEqual([line.split('\t')[0] for line in first_digests],
                         ['before-verification', 'after-verification',
                          'after-chmod', 'after-reader-command'])
        self.assertEqual([line.split('\t')[0] for line in second_digests],
                         ['before-verification', 'after-verification-failure'])
        self.assertEqual(first_digests[0].split('\t')[1], first_digests[-1].split('\t')[1])
        self.assertNotEqual(second_digests[0].split('\t')[1], first_digests[-1].split('\t')[1])
        self.assertEqual(second_digests[0].split('\t')[1], second_digests[-1].split('\t')[1])

    def test_failed_first_target_keeps_partial_and_runs_remaining_two(self):
        self.apps['gurd-current'].write_bytes(b'broken')
        result, output = self.invoke()
        replay = legacy.consumer.consume_batch(output)
        self.assertEqual(result.returncode, 1)
        self.assertEqual([row['state'] for row in replay['targets']],
                         ['partial', 'collectedWithinDeclaredScope', 'collectedWithinDeclaredScope'], replay)
        self.assertEqual(len(self.calls.read_text().splitlines()), 3)

    def test_startup_failure_stops_before_any_installation_query(self):
        reader = self.fixture.package / 'ck-private-reader'
        reader.write_text('#!/usr/bin/env bash\nexit 137\n', encoding='ascii', newline='\n')
        self.fixture.write_hashes()
        original = reader.read_bytes()
        result, output = self.invoke()
        self.assertEqual(result.returncode, 1)
        self.assertFalse(self.calls.exists(), 'reader must enter main before any APP query')
        self.assertEqual(reader.read_bytes(), original)
        startup = output / 'startup'
        self.assertEqual((startup / 'exit-code.txt').read_text().strip(), '137')
        self.assertTrue((startup / 'reader-execution').is_file())
        replay = legacy.consumer.consume_batch(output)
        self.assertEqual([row['state'] for row in replay['targets']], ['notAttempted'] * 3)
        self.assertEqual(replay['readerStartup']['commandExit'], 137)

    def test_self_check_requires_exact_marker_and_zero_exit(self):
        reader = self.fixture.package / 'ck-private-reader'
        reader.write_text('#!/usr/bin/env bash\nprintf wrong-marker\\n\nexit 0\n', encoding='ascii', newline='\n')
        self.fixture.write_hashes()
        result, output = self.invoke()
        self.assertEqual(result.returncode, 1)
        self.assertFalse(self.calls.exists())
        self.assertIn('reader-self-check-output', legacy.consumer.consume_batch(output)['failures'])

    def test_every_execution_uses_a_verified_copy_and_preserves_sealed_reader(self):
        reader = self.fixture.package / 'ck-private-reader'
        original = reader.read_bytes()
        result, output = self.invoke()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(reader.read_bytes(), original)
        for target in ('startup',) + profiles.BATCH_TARGETS:
            with self.subTest(target=target):
                copied = output / target / 'reader-execution'
                self.assertTrue(copied.is_file())
                self.assertEqual(copied.read_bytes(), original)
                lines = (output / target / 'execution-integrity.tsv').read_text().splitlines()
                self.assertEqual([line.split('\t')[0] for line in lines], ['before-execution', 'after-execution'])
        self.assertTrue(legacy.consumer.consume_batch(output)['readerStartup']['enteredMain'])

    def test_changed_execution_copy_does_not_poison_later_payload_checks(self):
        reader = self.fixture.package / 'ck-private-reader'
        native = self.fixture.work / 'native-reader'
        shutil.copyfile(reader, native)
        native.chmod(0o755)
        reader.write_text('#!/usr/bin/env bash\nprintf changed >> "$0"\nexec "$CK_TEST_REAL_READER" "$@"\n',
                          encoding='ascii', newline='\n')
        self.fixture.write_hashes()
        original = reader.read_bytes()
        result, output = self.invoke({'CK_TEST_REAL_READER': legacy._shell_path(native)})
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(reader.read_bytes(), original)
        replay = legacy.consumer.consume_batch(output)
        self.assertEqual(replay['state'], 'partial', 'unknown execution change must require independent review')
        self.assertTrue(replay['readerStartup']['executionCopy']['changed'])
        for row in replay['targets']:
            self.assertEqual(row['payloadVerification']['readerHashStatus'], 'ok')
            self.assertTrue(row['executionCopy']['changed'])
            self.assertIn('evidence:executionCopy:changedRequiresReview', row['gaps'])
            self.assertNotIn('readerIntegrity:changedSincePreviousTarget', row['gaps'])

    def test_interrupt_during_self_check_reaps_before_final_batch_status(self):
        fixture = self.fixture
        mark_batch_pid(fixture.package / 'run.sh')
        fixture.write_hashes()
        real_timeout = shutil.which('timeout', path=str(Path(fixture.shell).parent)) if os.name == 'nt' else shutil.which('timeout')
        stopped = fixture.work / 'startup-reaped'
        wrapper = ('\n'.join(timeout_wrapper_prefix(real_timeout, self_check=True)) + '\n'
                   'trap ":" TERM\nsleep 0.1\nkill -TERM "$CK_TEST_BATCH_PID"\nsleep 0.15\n'
                   'if [[ -e $(dirname -- "$output")/exit-code.txt ]]; then '
                   'printf premature > "$CK_STARTUP_REAPED"; else printf stopped > "$CK_STARTUP_REAPED"; fi\n'
                   'exit 73\n')
        (fixture.bin / 'timeout').write_text(wrapper, encoding='ascii', newline='\n')
        result, output = self.invoke({'CK_STARTUP_REAPED': legacy._shell_path(stopped)})
        self.assertEqual(result.returncode, 143, result.stdout + result.stderr)
        self.assertEqual(stopped.read_text(), 'stopped')
        self.assertEqual((output / 'startup/exit-code.txt').read_text().strip(), '73')
        self.assertFalse(self.calls.exists())

    def test_global_payload_failure_does_not_query_any_installation(self):
        with (self.fixture.package / 'ck-private-reader').open('ab') as target:
            target.write(b'tampered')
        result, output = self.invoke()
        self.assertEqual(result.returncode, 1)
        self.assertFalse(self.calls.exists())
        replay = legacy.consumer.consume_batch(output)
        self.assertEqual([row['state'] for row in replay['targets']], ['notAttempted'] * 3)
        self.assertIn('payload-verification', replay['failures'])

    def bounded_supervisor(self, *, signal=None):
        """只缩短测试的真实 GNU timeout；生产入口与监督分支不替换。"""
        fixture = self.fixture
        mark_batch_pid(fixture.package / 'run.sh')
        fixture.write_hashes()
        timeout = shutil.which('timeout', path=str(Path(fixture.shell).parent)) if os.name == 'nt' else shutil.which('timeout')
        self.assertIsNotNone(timeout)
        marker = fixture.work / 'blocked-preflight'
        stopped = fixture.work / 'supervisor-stopped'
        rootfs = ('#!/usr/bin/env bash\nif [[ $1 == *gurd-current.app ]]; then\n'
                  '  trap "" INT TERM\n  printf started > "$CK_TEST_BLOCKED"\n'
                  '  sleep 10\nfi\nprintf "%s\\n" "$1"\n')
        (fixture.bin / 'rootfs').write_text(rootfs, encoding='utf-8', newline='\n')
        wrapper = timeout_wrapper_prefix(timeout, target='gurd-current') + ['batch_pid=$CK_TEST_BATCH_PID']
        if signal:
            # 让第二次信号落在回收辅助进程期间。双方握手，避免定时猜测和两次信号合并。
            wrapper += ['(', '  helper_start=$SECONDS',
                        '  until [[ -f $CK_TEST_BLOCKED ]]; do',
                        '    ((SECONDS-helper_start<8)) || exit 75',
                        '    kill -0 "$batch_pid" 2>/dev/null || exit 76',
                        '    sleep 0.02', '  done',
                        f'  kill -{signal} "$batch_pid" || exit 76',
                        '  until [[ -f $CK_TEST_BLOCKED.wait ]]; do',
                        '    ((SECONDS-helper_start<8)) || exit 75',
                        '    sleep 0.01', '  done',
                        f'  kill -{signal} "$batch_pid" 2>/dev/null || exit 76',
                        '  printf sent > "$CK_TEST_BLOCKED.sent"',
                        '  until [[ -f $CK_TEST_BLOCKED.ack ]]; do',
                        '    ((SECONDS-helper_start<8)) || exit 75',
                        '    sleep 0.01', '  done',
                        '  exit "${CK_TEST_HELPER_EXIT:-0}"', ') &',
                        'signal_helper=$!']
        # Trap defers until GNU timeout is reaped; marker reveals parent early finalization.
        wrapper += ['child_pid= pending=no wait_epoch=0',
                    'cancel() {', '  wait_epoch=$((wait_epoch+1)); pending=yes',
                    '  if [[ -n $child_pid ]]; then kill -TERM "$child_pid" 2>/dev/null || :',
                    '  elif [[ -f $CK_TEST_BLOCKED.wait ]]; then printf ack > "$CK_TEST_BLOCKED.ack"; fi', '}',
                    'trap cancel INT TERM',
                    shlex.quote(legacy._shell_path(Path(timeout))) + ' "${foreground[@]}" -k 0.2 5 "${command[@]}" &',
                    'child_pid=$!', 'if [[ $pending == yes ]]; then kill -TERM "$child_pid" 2>/dev/null || :; fi',
                    'while :; do before=$wait_epoch; wait "$child_pid"; code=$?; '
                    '((code>128 && wait_epoch!=before)) || break; done',
                    'if kill -0 "$child_pid" 2>/dev/null; then printf live-child > "$CK_TEST_STOPPED"; exit 77; fi',
                    'if [[ -n ${signal_helper:-} ]]; then',
                    '  if [[ ! -f $CK_TEST_BLOCKED ]]; then kill "$signal_helper" 2>/dev/null || :; fi',
                    '  child_pid=; printf waiting > "$CK_TEST_BLOCKED.wait"',
                    'fi', *wait_for_signal_helper(),
                    'if [[ -f $(dirname -- "$output")/exit-code.txt ]]; then printf premature > "$CK_TEST_STOPPED"; else printf stopped > "$CK_TEST_STOPPED"; fi',
                    'if [[ -n ${signal_helper:-} ]]; then printf "%s" "$helper_code" > "$CK_TEST_BLOCKED.status"; fi',
                    'if ((helper_code!=0)); then exit 75; fi',
                    'exit "$code"']
        (fixture.bin / 'timeout').write_text('\n'.join(wrapper) + '\n', encoding='utf-8', newline='\n')
        return {'CK_TEST_BLOCKED': legacy._shell_path(marker),
                'CK_TEST_STOPPED': legacy._shell_path(stopped)}, stopped

    def test_whole_preflight_timeout_keeps_failure_and_continues_other_targets(self):
        env, stopped = self.bounded_supervisor()
        result, output = self.invoke(env)
        replay = legacy.consumer.consume_batch(output)
        self.assertEqual(result.returncode, 1)
        self.assertTrue(stopped.is_file())
        self.assertEqual([row['state'] for row in replay['targets']],
                         ['partial', 'collectedWithinDeclaredScope', 'collectedWithinDeclaredScope'], replay)
        self.assertFalse(json.loads((output / 'gurd-current/execution.json').read_text())['readerStarted'])

    def test_repeated_interrupt_signals_wait_for_supervisor_and_skip_later_targets(self):
        runner = self.fixture.package / 'run.sh'
        original = runner.read_bytes()
        for signal, expected in (('INT', 130), ('TERM', 143)):
            with self.subTest(signal=signal):
                runner.write_bytes(original)
                env, stopped = self.bounded_supervisor(signal=signal)
                if stopped.exists():
                    stopped.unlink()
                marker = self.fixture.work / 'blocked-preflight'
                if marker.exists():
                    marker.unlink()
                for suffix in ('sent', 'wait', 'ack', 'status'):
                    (self.fixture.work / ('blocked-preflight.' + suffix)).unlink(missing_ok=True)
                self.calls.write_text('', encoding='utf-8')
                result, output = self.invoke(env)
                self.assertEqual(result.returncode, expected, result.stdout + result.stderr)
                evidence = {path.name: path.read_text(errors='replace') for path in
                            (output / 'gurd-current/supervisor/complete', output / 'gurd-current/installation.tsv',
                             output / 'index.tsv', *self.fixture.work.glob('blocked-preflight.*')) if path.is_file()}
                self.assertTrue(stopped.is_file(), ('终态发布前必须真正回收当前 supervisor', evidence, result.stderr))
                self.assertEqual(evidence.get('blocked-preflight.status'), '0', evidence)
                self.assertEqual(evidence.get('blocked-preflight.ack'), 'ack', evidence)
                self.assertEqual(stopped.read_text(), 'stopped', 'supervisor 存活期间父入口已提前发布终态')
                self.assertTrue((self.fixture.work / 'blocked-preflight.sent').is_file(), '未完成两次信号注入')
                replay = legacy.consumer.consume_batch(output)
                self.assertEqual([row['state'] for row in replay['targets']],
                                 ['partial', 'notAttempted', 'notAttempted'], replay)
                self.assertEqual(self.calls.read_text().splitlines(), ['com.ss.iphone.ugc.Aweme'])

    def test_helper_failure_after_repeated_term_preserves_reaping_and_reports_failure(self):
        env, stopped = self.bounded_supervisor(signal='TERM')
        result, output = self.invoke(dict(env, CK_TEST_HELPER_EXIT='23'))
        self.assertEqual(result.returncode, 143, result.stdout + result.stderr)
        self.assertEqual(stopped.read_text(), 'stopped')
        self.assertEqual((self.fixture.work / 'blocked-preflight.status').read_text(), '23')
        self.assertEqual((output / 'gurd-current/exit-code.txt').read_text().strip(), '75')
        self.assertEqual(self.calls.read_text().splitlines(), ['com.ss.iphone.ugc.Aweme'])

    def test_expired_batch_budget_reports_not_attempted_without_installation_reads(self):
        runner = self.fixture.package / 'run.sh'
        original = runner.read_text(encoding='utf-8')
        self.assertEqual(original.count('600-(SECONDS-batch_start)'), 1)
        runner.write_text(original.replace('600-(SECONDS-batch_start)', '2-(SECONDS-batch_start)'),
                          encoding='utf-8', newline='\n')
        self.fixture.write_hashes()
        result, output = self.invoke()
        self.assertEqual(result.returncode, 1)
        self.assertFalse(self.calls.exists())
        replay = legacy.consumer.consume_batch(output)
        self.assertEqual([row['state'] for row in replay['targets']], ['notAttempted'] * 3, replay)

    def test_internal_subject_rejects_unknown_target_and_outside_result(self):
        fixture = self.fixture
        outside = fixture.work / 'outside'
        outside.mkdir()
        for target in ('unknown', 'gurd-current'):
            result = legacy._run_process([fixture.shell, '--noprofile', '--norc',
                                         legacy._shell_path(fixture.package / 'run.sh'),
                                         '--subject', target, legacy._shell_path(outside), '190'],
                                        cwd=fixture.work, env=os.environ.copy(), timeout=5)
            self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
        self.assertEqual(list(outside.iterdir()), [])

    def test_interrupt_wait_race_records_reaped_supervisor_exit(self):
        fixture = self.fixture
        timeout = shutil.which('timeout', path=str(Path(fixture.shell).parent)) if os.name == 'nt' else shutil.which('timeout')
        wrapper = ('\n'.join(timeout_wrapper_prefix(timeout)) + '\n'
                   'trap ":" TERM\nsleep 0.2\nkill -TERM "$CK_TEST_BATCH_PID"\nsleep 0.05\nexit 73\n')
        (fixture.bin / 'timeout').write_text(wrapper, encoding='utf-8', newline='\n')
        # Deterministic boundary adapter: a real terminated child remains waitable,
        # while the first wait reports the trap's interrupted status.
        runner = fixture.package / 'run.sh'
        runner.write_text(runner.read_text(encoding='utf-8').replace('set +v\n',
                          'set +v\nwait() { '
                          'if [[ $active_state == */gurd-current/supervisor && ${CK_TEST_WAITED:-} != yes ]]; then CK_TEST_WAITED=yes; '
                          'kill -TERM "$$"; return 143; fi; builtin wait "$@"; }\n', 1),
                          encoding='utf-8', newline='\n')
        fixture.write_hashes()
        mark_batch_pid(runner)
        fixture.write_hashes()
        result, output = self.invoke()
        self.assertEqual(result.returncode, 143)
        execution = json.loads((output / 'gurd-current/execution.json').read_text())
        self.assertEqual(execution['finalExitCode'], 73, 'wait 中断码不能代替已退出 supervisor 的实际终码')
        self.assertTrue((output / 'index.tsv').read_text().endswith('\t73\n'))


if __name__ == '__main__':
    unittest.main()
