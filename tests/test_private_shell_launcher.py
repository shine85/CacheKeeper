"""真实 sh 批次入口测试；仅系统安装层使用受控替身，无手机执行。

新文件，无旧版本可备份。遗漏完整性验证、安装稳定性或监督回收将使测试失败。
"""
import importlib.util
import hashlib
import os
from pathlib import Path
import shlex
import shutil
import subprocess
import ctypes
import json
import sys
import tempfile
import time
import unittest
import zipfile

from native_test_batch import _run_process

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'scripts'))
sys.path.insert(0, str(ROOT / 'tests'))
from private_dynamic_profiles import BATCH_TARGETS, get_profile
from test_private_dynamic_reader import dynamic_fixture
from test_private_dynamic_targets import multi_owner_fixture


def shell_path(path):
    value = path.resolve().as_posix()
    return '/' + value[0].lower() + value[2:] if len(value) > 1 and value[1] == ':' else value


PR_SET_CHILD_SUBREAPER = 36
PR_GET_CHILD_SUBREAPER = 37


class ShellLauncherTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        if sys.platform != 'linux':
            return
        # timeout 的组终止可留下已退出孤儿；测试作为收养者负责 waitpid。
        cls.libc = ctypes.CDLL(None, use_errno=True)
        cls.previous_subreaper = ctypes.c_int()
        if cls.libc.prctl(PR_GET_CHILD_SUBREAPER, ctypes.byref(cls.previous_subreaper), 0, 0, 0) != 0:
            raise OSError(ctypes.get_errno(), 'PR_GET_CHILD_SUBREAPER')
        cls.initial_children = set(Path('/proc/self/task/' + str(os.getpid()) + '/children').read_text().split())
        if cls.libc.prctl(PR_SET_CHILD_SUBREAPER, 1, 0, 0, 0) != 0:
            raise OSError(ctypes.get_errno(), 'PR_SET_CHILD_SUBREAPER')
        cls.addClassCleanup(cls.restore_child_subreaper)

    @classmethod
    def restore_child_subreaper(cls):
        # 只回收本测试类运行期间收养的已退出子进程，活进程仍失败。
        try:
            children = set(Path('/proc/self/task/' + str(os.getpid()) + '/children').read_text().split()) - cls.initial_children
            for value in children:
                pid = int(value)
                reaped, status = os.waitpid(pid, os.WNOHANG)
                if reaped != pid:
                    raise AssertionError('测试结束仍遗留活子进程 ' + str(pid))
                print('SHELL_LIFECYCLE_CLEANUP ' + json.dumps({'pid': pid, 'waitStatus': status}), flush=True)
        finally:
            if cls.libc.prctl(PR_SET_CHILD_SUBREAPER, cls.previous_subreaper.value, 0, 0, 0) != 0:
                raise OSError(ctypes.get_errno(), 'restore PR_SET_CHILD_SUBREAPER')

    def setUp(self):
        source = ROOT / 'scripts/prepare_private_shell_reader.py'
        self.assertTrue(source.is_file(), '缺少独立 shell 一次入口封装')
        spec = importlib.util.spec_from_file_location('shell_packager_under_test', source)
        packager = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(packager)
        self.shell = shutil.which('bash')
        self.assertIsNotNone(self.shell, '需要真实 Bash')
        temporary = tempfile.TemporaryDirectory(dir=ROOT / 'tmp', prefix='shell-launcher-')
        self.addCleanup(temporary.cleanup)
        self.work = Path(temporary.name)
        built = self.work / 'prepared'
        self.artifact = packager.prepare(built)
        self.package = self.work / 'from actual zip with spaces'
        with zipfile.ZipFile(self.artifact['archive']) as archive:
            archive.extractall(self.package)
        self.bin = self.work / 'bin'
        self.bin.mkdir()
        self.calls = self.work / 'calls'
        self.apps = {}
        registrations = ['#!/bin/bash', 'printf "%s\\n" "$2" >> "$CK_TEST_CALLS"', 'case "$2" in']
        fields = ['#!/bin/bash', 'case "$3" in']
        for target in BATCH_TARGETS:
            profile = get_profile(target)
            app = self.work / (target + '.app')
            app.mkdir()
            (app / 'Info.plist').write_text('installation-fixture\n', encoding='ascii')
            image = app / ('Main' if profile['image'] == 'PRIMARY' else profile['image'])
            image.parent.mkdir(parents=True, exist_ok=True)
            image.write_bytes(dynamic_fixture()[0])
            self.apps[target] = app
            registrations.append(shlex.quote(profile['bundle']) + ') printf "Path: %s\\n" ' +
                                 shlex.quote(shell_path(app)) + ' ;;')
            fields += [shlex.quote(shell_path(app / 'Info.plist')) + ')', 'case "$2" in']
            for key, value in {'CFBundleIdentifier': profile['bundle'], 'CFBundleExecutable': 'Main',
                               'CFBundleShortVersionString': '99.1', 'CFBundleVersion': '987654'}.items():
                fields.append(key + ') printf "%s\\n" ' + shlex.quote(value) + ' ;;')
            fields += ['*) exit 9 ;;', 'esac ;;']
        self.program('uicache', '\n'.join(registrations + ['*) exit 9 ;;', 'esac']) + '\n')
        self.program('plutil', '\n'.join(fields + ['*) exit 9 ;;', 'esac']) + '\n')
        self.program('rootfs', '#!/bin/bash\nprintf "%s\\n" "$1"\n')

    def program(self, name, text):
        (self.bin / name).write_bytes(text.encode('utf-8'))
        (self.bin / name).chmod(0o755)

    def reseal(self):
        rows = ''.join(hashlib.sha256((self.package / name).read_bytes()).hexdigest() +
                       '  ' + name + '\n' for name in ['run.sh'] + [p + '.sh' for p in BATCH_TARGETS])
        (self.package / 'SHA256SUMS').write_bytes(rows.encode('ascii'))

    def control_collectors(self, *, fail_first=False, mutate_first=False):
        # 控制监督器分支；真实解析另由真实入口测试覆盖。
        for target in BATCH_TARGETS:
            text = '#!/bin/bash\nprintf "control\\n" > "$2/receipt.txt"\n'
            if target == BATCH_TARGETS[0] and mutate_first:
                text += 'printf changed >> "$(dirname -- "$1")/../../Info.plist"\n'
            text += 'exit ' + ('7' if fail_first and target == BATCH_TARGETS[0] else '0') + '\n'
            (self.package / (target + '.sh')).write_bytes(text.encode('ascii'))
        self.reseal()

    def invoke(self, env=None):
        before = set(self.package.glob('result-*'))
        variables = dict(os.environ, CK_TEST_BIN=shell_path(self.bin), CK_TEST_CALLS=shell_path(self.calls),
                         CK_TEST_RUN=shell_path(self.package / 'run.sh'))
        variables.update(env or {})
        result = _run_process([self.shell, '--noprofile', '--norc', '-c',
                               'chmod +x "$CK_TEST_BIN"/*; export PATH="$CK_TEST_BIN:/usr/bin:/bin:$PATH"; exec sh "$CK_TEST_RUN"'],
                              cwd=self.work, env=variables, timeout=120)
        created = set(self.package.glob('result-*')) - before
        self.assertEqual(len(created), 1, result.stdout + result.stderr)
        output = created.pop()
        self.assertEqual((output / 'exit-code.txt').read_text().strip(), str(result.returncode))
        return result, output

    def test_actual_archive_sh_entry_reads_current_image_and_keeps_partial(self):
        # 只给京东安装登记；读取器在当前小型真实 Mach-O 中找到三条 own methods。
        jd = self.apps['jd-current']
        self.program('uicache', '#!/bin/bash\nprintf "%s\\n" "$2" >> "$CK_TEST_CALLS"\n'
                     '[[ $2 == com.360buy.jdmobile ]] || exit 7\n'
                     'printf "Path: %s\\n" ' + shlex.quote(shell_path(jd)) + '\n')
        result, output = self.invoke()
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        target = output / 'jd-current'
        raw = (target / 'receipt.txt').read_bytes()
        from private_shell_receipt import consume
        replay = consume(raw, process_exit=int((target / 'collector-exit-code.txt').read_text()), profile_id='jd-current')
        self.assertEqual(len(replay['methods']), 3, replay)
        self.assertEqual(replay['state'], 'partial', replay)
        self.assertIn('installation-after\tstable\n', (target / 'installation.tsv').read_text())
        self.assertIn('CFBundleVersion\t987654\n', (target / 'installation.tsv').read_text())
        self.assertEqual([row.split('\t')[0] for row in (output / 'index.tsv').read_text().splitlines()], list(BATCH_TARGETS))
        for name in ('run.sh', 'SHA256SUMS', 'SCOPE.json', 'README.txt', *(p + '.sh' for p in BATCH_TARGETS)):
            self.assertNotIn(b'\r', (self.package / name).read_bytes(), name)
        self.assertFalse((self.package / 'ck-private-reader').exists())

    def test_actual_archive_sh_entry_collects_all_three_current_profiles(self):
        # 完整 catalog 的小型 Mach-O 只替换安装镜像；ZIP 内三个 collector 原字节执行。
        from private_shell_receipt import consume
        for target in BATCH_TARGETS:
            profile = get_profile(target)
            image = self.apps[target] / ('Main' if profile['image'] == 'PRIMARY' else profile['image'])
            image.write_bytes(multi_owner_fixture([
                (row['owner'], row['selector'], row['classMethod'], '@16@0:8')
                for row in profile['methods']], file_type=profile['fileType'], relative=True))
        result, output = self.invoke()
        receipts = {}
        for target in BATCH_TARGETS:
            directory = output / target
            self.assertEqual((directory / 'exit-code.txt').read_text(), '0\n',
                             (directory / 'stderr.txt').read_text())
            self.assertEqual((directory / 'collector-exit-code.txt').read_text(), '0\n')
            receipts[target] = consume((directory / 'receipt.txt').read_bytes(),
                                       process_exit=0, profile_id=target)
            self.assertEqual(receipts[target]['state'], 'collectedWithinDeclaredScope', receipts[target]['gaps'])
            self.assertEqual(receipts[target]['gaps'], [])
            self.assertIn('installation-after\tstable\n', (directory / 'installation.tsv').read_text())
            self.assertLessEqual(receipts[target]['scanBytes'], 128 * 1024 * 1024)
            self.assertLessEqual(receipts[target]['exportBytes'], 8 * 1024 * 1024)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual([len(receipts[target]['methods']) for target in BATCH_TARGETS], [42, 10, 29])
        index = [row.split('\t') for row in (output / 'index.tsv').read_text().splitlines()]
        self.assertEqual([row[0] for row in index], ['gurd-current', 'qq-current', 'jd-current'])
        self.assertEqual([row[2] for row in index], ['0', '0', '0'])
        self.assertEqual(self.calls.read_text().splitlines(),
                         ['com.ss.iphone.ugc.Aweme', 'com.tencent.mqq', 'com.360buy.jdmobile'])

    def test_tampered_payload_stops_before_installation_queries(self):
        for name in ('run.sh', 'qq-current.sh'):
            with self.subTest(name=name):
                path = self.package / name
                original = path.read_bytes()
                path.write_bytes(original + b'\n')
                result, output = self.invoke()
                self.assertEqual(result.returncode, 1)
                self.assertFalse(self.calls.exists())
                self.assertEqual((output / 'index.tsv').read_bytes(), b'')
                self.assertIn('failure\tpayload-verification', (output / 'installation.tsv').read_text())
                path.write_bytes(original)

    def test_missing_system_tool_fails_before_any_installation_query(self):
        (self.bin / 'rootfs').rename(self.bin / 'rootfs.unavailable')
        result, output = self.invoke()
        self.assertEqual(result.returncode, 1)
        self.assertFalse(self.calls.exists())
        self.assertIn('failure\tmissing-tool-rootfs', (output / 'installation.tsv').read_text())

    def test_failed_subject_retains_exit_and_continues_serially(self):
        self.control_collectors(fail_first=True)
        result, output = self.invoke()
        self.assertEqual(result.returncode, 1)
        self.assertEqual([row.split('\t')[-1] for row in (output / 'index.tsv').read_text().splitlines()], ['7', '0', '0'])
        self.assertEqual(self.calls.read_text().splitlines(), ['com.ss.iphone.ugc.Aweme', 'com.tencent.mqq', 'com.360buy.jdmobile'])
        for target in BATCH_TARGETS:
            self.assertEqual((output / target / 'receipt.txt').read_text(), 'control\n')
            for name in ('stdout.txt', 'stderr.txt', 'collector-exit-code.txt', 'exit-code.txt'):
                self.assertTrue((output / target / name).is_file(), name)

    def test_metadata_change_during_collection_marks_only_subject_failure(self):
        self.control_collectors(mutate_first=True)
        result, output = self.invoke()
        self.assertEqual(result.returncode, 1)
        self.assertIn('failure\tinstallation-changed', (output / 'gurd-current/installation.tsv').read_text())
        self.assertEqual([row.split('\t')[-1] for row in (output / 'index.tsv').read_text().splitlines()], ['1', '0', '0'])

    def test_image_symlink_is_rejected_without_running_collector(self):
        self.control_collectors()
        image = self.apps['qq-current'] / 'Main'
        external = self.work / 'external-image'
        image.rename(external)
        image.symlink_to(external)
        result, output = self.invoke()
        self.assertEqual(result.returncode, 1)
        self.assertFalse((output / 'qq-current/collector-state.txt').exists())
        self.assertIn('failure\texecutable-path', (output / 'qq-current/installation.tsv').read_text())
        self.assertEqual((output / 'jd-current/exit-code.txt').read_text(), '0\n')

    def bounded_supervisor(self, signal=None):
        self.control_collectors()
        executable = shutil.which('timeout', path=str(Path(self.shell).parent)) if os.name == 'nt' else shutil.which('timeout')
        self.assertIsNotNone(executable)
        marker = self.work / 'blocked-preflight'
        stopped = self.work / 'supervisor-stopped'
        self.program('rootfs', '#!/bin/bash\nif [[ $1 == *gurd-current.app ]]; then\n'
                     'printf started > "$CK_TEST_BLOCKED"\ntrap "" INT TERM\nsleep 10 &\n'
                     'sleeper=$!\nprintf "%s %s\\n" "$$" "$sleeper" > "$CK_TEST_PIDS"\nwait "$sleeper"\n'
                     'printf late > "$CK_TEST_LATE"\nfi\nprintf "%s\\n" "$1"\n')
        wrapper = ['#!/bin/bash', 'if [[ ${6:-} != --subject || ${7:-} != gurd-current ]]; then exec ' +
                   shlex.quote(shell_path(Path(executable))) + ' "$@"; fi', 'batch_pid=$PPID']
        if signal:
            wrapper += ['(', 'helper_start=$SECONDS', 'until [[ -f $CK_TEST_BLOCKED ]]; do',
                        '((SECONDS-helper_start<8)) || exit 75', 'kill -0 "$batch_pid" 2>/dev/null || exit 76',
                        'sleep 0.02', 'done', f'kill -{signal} "$batch_pid"', 'sleep 0.05',
                        f'kill -{signal} "$batch_pid" 2>/dev/null || :', ') &', 'signal_helper=$!']
        wrapper += ['trap ":" INT TERM', 'shift 3',
                    shlex.quote(shell_path(Path(executable))) + ' -k 0.2 3 "$@"', 'code=$?',
                    'if [[ -f $5/exit-code.txt || -f $(dirname -- "$5")/exit-code.txt ]]; then',
                    'printf premature > "$CK_TEST_STOPPED"; else printf stopped > "$CK_TEST_STOPPED"; fi',
                    'if [[ -n ${signal_helper:-} ]]; then wait "$signal_helper" || exit 75; fi', 'exit "$code"']
        self.program('timeout', '\n'.join(wrapper) + '\n')
        return {'CK_TEST_BLOCKED': shell_path(marker), 'CK_TEST_STOPPED': shell_path(stopped),
                'CK_TEST_LATE': shell_path(self.work / 'late-background'),
                'CK_TEST_PIDS': shell_path(self.work / 'child-pids')}, stopped

    def assert_no_background_children(self):
        pids = (self.work / 'child-pids').read_text().split()
        self.assertEqual(len(pids), 2)
        for pid in pids:
            if sys.platform == 'linux':
                process = Path('/proc') / pid / 'stat'
                try:
                    stat = process.read_text()
                except FileNotFoundError:
                    print('SHELL_LIFECYCLE ' + json.dumps({'pid': int(pid), 'state': 'absent'}), flush=True)
                else:
                    fields = stat[stat.rindex(')') + 2:].split()
                    state, parent = fields[0], int(fields[1])
                    print('SHELL_LIFECYCLE ' + json.dumps({'pid': int(pid), 'state': state,
                                                          'parentIsTest': parent == os.getpid()}), flush=True)
                    self.assertEqual(state, 'Z', '监督器结束后仍有活采集子进程 ' + pid)
                    self.assertEqual(parent, os.getpid(), '退出进程未归测试收养 ' + pid)
                    reaped, status = os.waitpid(int(pid), os.WNOHANG)
                    self.assertEqual(reaped, int(pid), '未回收已退出采集子进程 ' + pid)
                    self.assertTrue(os.WIFEXITED(status) or os.WIFSIGNALED(status), status)
                    print('SHELL_LIFECYCLE_REAP ' + json.dumps({'pid': reaped, 'waitStatus': status}), flush=True)
            result = _run_process([self.shell, '--noprofile', '--norc', '-c', 'kill -0 "$1" 2>/dev/null',
                                   'check-process', pid], cwd=self.work, env=os.environ.copy(), timeout=5)
            self.assertNotEqual(result.returncode, 0, '监督器结束后不应遗留采集子进程 ' + pid)

    def test_live_children_are_rejected_by_lifecycle_assertion(self):
        child = subprocess.Popen([self.shell, '--noprofile', '--norc', '-c',
                                  'sleep 10 & sleeper=$!; printf "%s %s\n" "$$" "$sleeper" > "$1"; wait "$sleeper"',
                                  'live-child', shell_path(self.work / 'child-pids')],
                                 stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        try:
            ready = _run_process([self.shell, '--noprofile', '--norc', '-c',
                                  'until [[ -s $1 ]]; do sleep 0.01; done',
                                  'wait-live-child', shell_path(self.work / 'child-pids')],
                                 cwd=self.work, env=os.environ.copy(), timeout=5)
            self.assertEqual(ready.returncode, 0, ready.stderr)
            self.assertIsNone(child.poll(), '受控活进程提前退出')
            with self.assertRaisesRegex(AssertionError, '采集子进程'):
                self.assert_no_background_children()
        finally:
            subprocess.run([self.shell, '--noprofile', '--norc', '-c',
                            'read -r parent sleeper < "$1"; kill -KILL "$sleeper" "$parent"',
                            'stop-owned-child', shell_path(self.work / 'child-pids')], check=True,
                           stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=5)
            child.communicate(timeout=5)

    def test_exited_children_are_reaped_before_absence_assertion(self):
        if sys.platform != 'linux':
            # 其他平台没有 PR_SET_CHILD_SUBREAPER；验证真实直接子进程退出并回收。
            children = [subprocess.Popen([self.shell, '--noprofile', '--norc', '-c', 'exit 0']) for _ in range(2)]
            try:
                for child in children:
                    self.assertEqual(child.wait(timeout=5), 0)
                (self.work / 'child-pids').write_text(' '.join(str(child.pid) for child in children))
                self.assert_no_background_children()
            finally:
                for child in children:
                    if child.poll() is None:
                        child.kill()
                        child.wait(timeout=5)
            return
        result = _run_process([self.shell, '--noprofile', '--norc', '-c',
                               'sleep 0.1 & first=$!; sleep 0.1 & second=$!; '
                               'printf "%s %s\n" "$first" "$second" > "$1"',
                               'exited-orphans', shell_path(self.work / 'child-pids')],
                              cwd=self.work, env=os.environ.copy(), timeout=5)
        self.assertEqual(result.returncode, 0, result.stderr)
        # 先证明旧 kill-0 判据会把这两个已退出孤儿判作存在。
        for pid in (self.work / 'child-pids').read_text().split():
            deadline = time.monotonic() + 5
            while True:
                stat = (Path('/proc') / pid / 'stat').read_text()
                fields = stat[stat.rindex(')') + 2:].split()
                if fields[0] == 'Z':
                    break
                self.assertLess(time.monotonic(), deadline, '退出夹具未变成僵尸 ' + pid)
                time.sleep(0.01)
            self.assertEqual(int(fields[1]), os.getpid())
            os.kill(int(pid), 0)
        self.assert_no_background_children()

    def test_whole_preflight_timeout_reaps_before_final_state_then_continues(self):
        env, stopped = self.bounded_supervisor()
        result, output = self.invoke(env)
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertEqual(stopped.read_text(), 'stopped')
        self.assertFalse((self.work / 'late-background').exists())
        self.assert_no_background_children()
        codes = [row.split('\t')[-1] for row in (output / 'index.tsv').read_text().splitlines()]
        self.assertNotEqual(codes[0], '0')
        self.assertEqual(codes[1:], ['0', '0'])

    def test_repeated_int_and_term_reap_before_final_state_and_skip_later_targets(self):
        for signal, expected in (('INT', 130), ('TERM', 143)):
            with self.subTest(signal=signal):
                env, stopped = self.bounded_supervisor(signal)
                result, output = self.invoke(env)
                self.assertEqual(result.returncode, expected, result.stdout + result.stderr)
                self.assertEqual(stopped.read_text(), 'stopped')
                self.assertFalse((self.work / 'late-background').exists())
                self.assert_no_background_children()
                self.assertEqual(len((output / 'index.tsv').read_text().splitlines()), 1)
                self.assertFalse((output / 'qq-current').exists())
                (self.work / 'blocked-preflight').unlink()

    def test_expired_batch_budget_performs_no_installation_read(self):
        runner = self.package / 'run.sh'
        original = runner.read_text(encoding='utf-8')
        runner.write_bytes(original.replace('600-(SECONDS-batch_start)', '2-(SECONDS-batch_start)').encode('utf-8'))
        self.reseal()
        result, output = self.invoke()
        self.assertEqual(result.returncode, 1)
        self.assertFalse(self.calls.exists())
        self.assertEqual((output / 'index.tsv').read_bytes(), b'')
        self.assertIn('failure\tbatch-deadline', (output / 'installation.tsv').read_text())

    def test_interrupt_wait_race_retains_real_reaped_exit(self):
        executable = shutil.which('timeout', path=str(Path(self.shell).parent)) if os.name == 'nt' else shutil.which('timeout')
        self.program('timeout', '#!/bin/bash\nif [[ ${6:-} != --subject ]]; then exec ' +
                     shlex.quote(shell_path(Path(executable))) + ' "$@"; fi\n'
                     'trap ":" TERM\nsleep 0.2\nkill -TERM "$PPID"\nsleep 0.05\nexit 73\n')
        # 在真实 wait/真实终止子进程边界制造已知竞争；不改变生产监督分支。
        runner = self.package / 'run.sh'
        text = runner.read_text(encoding='utf-8').replace('set +v\n',
                    'set +v\nwait() { builtin wait "$@"; local code=$?; '
                    'if [[ ${CK_TEST_WAITED:-} != yes ]]; then CK_TEST_WAITED=yes; '
                    'sleep 0.3; return 143; fi; return "$code"; }\n', 1)
        runner.write_bytes(text.encode('utf-8'))
        self.reseal()
        result, output = self.invoke()
        self.assertEqual(result.returncode, 143)
        self.assertEqual((output / 'gurd-current/exit-code.txt').read_text(), '73\n')
        self.assertTrue((output / 'index.tsv').read_text().endswith('\t73\n'))

    def test_invalid_plist_scalar_is_rejected_without_echoing_private_tail(self):
        self.control_collectors()
        self.program('plutil', '#!/bin/bash\nif [[ $2 == CFBundleIdentifier ]]; then\n'
                     'printf "com.ss.iphone.ugc.Aweme\\nPRIVATE_CANARY\\n"\nelse exit 8; fi\n')
        result, output = self.invoke()
        self.assertEqual(result.returncode, 1)
        for target in BATCH_TARGETS:
            installed = (output / target / 'installation.tsv').read_text()
            self.assertIn('failure\tinvalid-scalar-CFBundleIdentifier', installed)
            self.assertNotIn('PRIVATE_CANARY', installed + result.stdout + result.stderr)
            self.assertFalse((output / target / 'collector-state.txt').exists())


if __name__ == '__main__':
    unittest.main()
