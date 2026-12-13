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
from host_shell_environment import HOST_TOOLS_PREFIX, shell_environment

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'scripts'))
sys.path.insert(0, str(ROOT / 'tests'))
from private_dynamic_profiles import BATCH_TARGETS, get_profile
from test_private_dynamic_reader import dynamic_fixture
from test_private_dynamic_targets import multi_owner_fixture


def shell_path(path):
    value = path.resolve().as_posix()
    return '/' + value[0].lower() + value[2:] if len(value) > 1 and value[1] == ':' else value


def timeout_wrapper_prefix(executable, *, target=None, self_check=False):
    """按 timeout 选项和被执行命令解析，不依赖监督进程的参数层级。"""
    test = '[[ $self_check == yes ]]' if self_check else '[[ $target == ' + shlex.quote(target or '*') + ' ]]'
    if target is None and not self_check:
        test = '[[ -n $target ]]'
    return ['#!/usr/bin/env bash', 'original=("$@")', 'foreground=()',
            'if [[ $1 == --foreground ]]; then foreground=(--foreground); shift; fi',
            'if [[ $1 == -k ]]; then shift 2; fi', 'shift', 'command=("$@")',
            "target='' output='' self_check=no", 'for ((i=0;i<$#;i++)); do',
            'if [[ ${command[i]} == --subject ]]; then target=${command[i+1]}; output=${command[i+2]}; fi',
            'if [[ ${command[i]} == --self-check ]]; then self_check=yes; output=$(dirname -- "${command[0]}"); fi',
            'done', 'if ! ' + test + '; then exec ' + shlex.quote(shell_path(Path(executable))) + ' "${original[@]}"; fi']


def wait_for_signal_helper():
    """只在 trap 打断 wait 时继续等，保留辅助进程的真实失败码。"""
    return ['helper_code=0', 'if [[ -n ${signal_helper:-} ]]; then',
            '  while :; do before=$wait_epoch; wait "$signal_helper"; helper_code=$?',
            '    ((helper_code>128 && wait_epoch!=before)) || break', '  done', 'fi']


def mark_batch_pid(runner):
    text = runner.read_text(encoding='utf-8').replace('set +v\n',
           'set +v\nif [[ ${1:-} != --supervisor && ${1:-} != --subject ]]; then export CK_TEST_BATCH_PID=$$; fi\n', 1)
    runner.write_bytes(text.encode('utf-8'))


PR_SET_CHILD_SUBREAPER = 36
PR_GET_CHILD_SUBREAPER = 37


class SupervisorProtocolTests(unittest.TestCase):
    def test_timer_cleanup_cannot_leave_function_wrapper_children(self):
        shell = shutil.which('bash')
        self.assertIsNotNone(shell)
        with tempfile.TemporaryDirectory(dir=ROOT / 'tmp', prefix='timer-direct-control-') as temporary:
            marker = shell_path(Path(temporary) / 'worker-pid')
            direct = _run_process([shell, '--noprofile', '--norc', '-c',
                HOST_TOOLS_PREFIX + 'set -m; '
                'command timeout --foreground -k 1.5 1 bash -c \'trap "exit 143" TERM; '
                'printf "%s\\n" "$$" > "$1"; while :; do command sleep 0.05; done\' worker "$1" & timer=$!; '
                'set +m; until [[ -s $1 ]]; do command sleep 0.01; done; '
                'kill -TERM "$timer"; wait "$timer"', 'direct-timer', marker],
                cwd=ROOT, env=shell_environment(), timeout=6)
            self.assertNotEqual(direct.returncode, 0, direct.stdout + direct.stderr)
        for mode in ('clock-function', 'clock-function-cancel'):
            with self.subTest(mode=mode):
                self.check_protocol_failure(mode, expected=0 if mode == 'clock-function' else direct.returncode)

    def test_command_status_does_not_require_bash4_pid_variable(self):
        self.check_protocol_failure('without-bashpid', expected=0)

    def test_terminal_signal_during_job_query_keeps_live_owner(self):
        shell = shutil.which('bash')
        self.assertIsNotNone(shell)
        with tempfile.TemporaryDirectory(dir=ROOT / 'tmp', prefix='supervisor-job-query-') as temporary:
            runner = Path(temporary) / 'query.sh'
            source = ROOT / 'scripts/device_collection_sources/private-process-supervisor.sh'
            runner.write_text('#!/usr/bin/env bash\nset -euo pipefail\nsource ' + shlex.quote(shell_path(source)) + '\n'
                              'trap ":" INT TERM HUP\nset -m\nsleep 10 & owner=$!\n'
                              'bash -c \'sleep 0.1; kill -"$1" -- -"$2"\' signal "$1" "$$" & notifier=$!\n'
                              'set +m\njobs() { command sleep 0.5; builtin jobs "$@"; }\n'
                              'if ck_job_is_active "$owner"; then printf owned; else printf lost; fi\n'
                              'kill -KILL "$owner"; wait "$owner" || :; wait "$notifier" || :\n',
                              encoding='utf-8', newline='\n')
            for signal in ('INT', 'TERM', 'HUP'):
                with self.subTest(signal=signal):
                    result = _run_process([shell, '--noprofile', '--norc', '-c',
                                           'set -m; bash "$1" "$2" & root=$!; set +m; wait "$root"',
                                           'owner-query', shell_path(runner), signal],
                                          cwd=ROOT, env=os.environ.copy(), timeout=6)
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertEqual(result.stdout, 'owned', result.stderr)

    def test_lost_owner_identity_does_not_signal_unrelated_process(self):
        shell = shutil.which('bash')
        self.assertIsNotNone(shell)
        with tempfile.TemporaryDirectory(dir=ROOT / 'tmp', prefix='supervisor-stale-owner-') as temporary:
            work = Path(temporary)
            sentinel = subprocess.Popen([shell, '--noprofile', '--norc', '-c',
                                         'printf "%s\\n" "$$" > "$1"; exec sleep 20',
                                         'unrelated', shell_path(work / 'sentinel-pid')],
                                        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            try:
                deadline = time.monotonic() + 5
                while not (work / 'sentinel-pid').exists():
                    self.assertLess(time.monotonic(), deadline)
                    time.sleep(0.01)
                pid = (work / 'sentinel-pid').read_text().strip()
                source = ROOT / 'scripts/device_collection_sources/private-process-supervisor.sh'
                result = _run_process([shell, '--noprofile', '--norc', '-c',
                                       'set -euo pipefail; source "$1"; result=$2; active_pid=$3; '
                                       'active_state=$2/missing; active_clock= cancel_clock= interrupted=0 interrupt_epoch=0; '
                                       'wait_supervisor; printf "%s %s\\n" "$supervisor_code" "$supervisor_cleanup_confirmed"',
                                       'stale-owner', shell_path(source), shell_path(work), pid],
                                      cwd=ROOT, env=os.environ.copy(), timeout=6)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(result.stdout.strip(), '125 0')
                self.assertIsNone(sentinel.poll(), '丢失进程归属后仍向复用的 PID 发信号')
            finally:
                sentinel.terminate()
                sentinel.wait(timeout=5)

    def test_missing_completion_is_bounded_and_failed(self):
        self.check_protocol_failure('missing')

    def test_malformed_completion_is_bounded_and_failed(self):
        self.check_protocol_failure('malformed')

    def test_early_owner_exit_cannot_become_success(self):
        self.check_protocol_failure('early')

    def test_truncated_completion_cannot_become_success(self):
        self.check_protocol_failure('truncated')

    def test_multiple_completion_rows_cannot_become_success(self):
        self.check_protocol_failure('multiple')

    def test_completion_trailing_bytes_cannot_become_success(self):
        self.check_protocol_failure('trailing')

    def test_ready_trailing_bytes_cannot_become_success(self):
        self.check_protocol_failure('ready-trailing')

    def test_parent_cancel_during_owner_startup_is_bounded(self):
        self.check_protocol_failure('cancel')

    def test_atomic_publication_failure_keeps_cleanup_anchor(self):
        self.check_protocol_failure('publish-failure')

    def test_real_timeout_kill_after_preserves_command_status(self):
        shell = shutil.which('bash')
        direct = _run_process([shell, '--noprofile', '--norc', '-c',
                               HOST_TOOLS_PREFIX + 'timeout --foreground -k 1.5 1 bash -c \'trap "" TERM; while :; do :; done\''],
                               cwd=ROOT, env=shell_environment(), timeout=6)
        self.assertIn(direct.returncode, (124, 137), direct.stdout + direct.stderr)
        self.check_protocol_failure('kill-after', expected=direct.returncode)

    def test_owner_killed_after_start_is_explicitly_unconfirmed(self):
        self.check_protocol_failure('owner-killed')

    def check_protocol_failure(self, mode, expected=125):
        shell = shutil.which('bash')
        self.assertIsNotNone(shell)
        with tempfile.TemporaryDirectory(dir=ROOT / 'tmp', prefix='supervisor-protocol-') as temporary:
            work = Path(temporary)
            result = work / 'result-12345678' / 'probe'
            result.mkdir(parents=True)
            commands = work / 'bin'
            commands.mkdir()
            real_mv = shutil.which('mv', path=str(Path(shell).parent)) if os.name == 'nt' else shutil.which('mv')
            self.assertIsNotNone(real_mv)
            move_command = shlex.quote(shell_path(Path(real_mv)))
            # 只替换原子发布边界：真实 owner 已写 ready，并保持组锚点。
            mv = commands / 'mv'
            mv.write_text('#!/usr/bin/env bash\ncase "$CK_PROTOCOL_MODE" in\n'
                          'malformed) printf "CK_SUPERVISOR_V1 broken 0\\n" > "$3" ;;\n'
                          'truncated) printf "CK_SUPERVISOR_V1 %s 0" "$PPID" > "$3" ;;\n'
                          'multiple) cat "$2" "$2" > "$3" ;;\n'
                          'trailing) cat "$2" > "$3"; printf TRAILING >> "$3" ;;\n'
                          'ready-trailing) cat "$2" > "$3"; printf TRAILING >> "$(dirname -- "$3")/ready" ;;\n'
                          'publish-failure) exit 7 ;;\n'
                          'clock-function-cancel) command sleep 0.2; exec ' + move_command + ' "$@" ;;\n'
                          'kill-after|owner-killed|without-bashpid|clock-function*) exec ' + move_command + ' "$@" ;;\nesac\nexit 0\n',
                          encoding='utf-8', newline='\n')
            mv.chmod(0o755)
            source = (ROOT / 'scripts/device_collection_sources/private-process-supervisor.sh').read_text(encoding='utf-8')
            if mode == 'clock-function-cancel':
                # 失败时保留同一次判定的事实，不用第二次 jobs 查询推测前一次状态。
                source = source.replace('    [[ $owned ==',
                    '    printf "job-check pid=%s target=%s owned=%q\\n" "$$" "$1" "$owned" >> "$work/signal-trace"\n'
                    '    [[ $owned ==', 1)
                source = source.replace('        pending=1',
                    '        printf "owner-signal pid=%s command=%s\\n" "$$" "$command_pid" >> "$work/signal-trace"\n'
                    '        pending=1', 1)
                source = source.replace('kill -"$signal" "$pid" 2>/dev/null || :;',
                    'if kill -"$signal" "$pid" 2>/dev/null; then '
                    'printf "signal-sent target=%s\\n" "$pid" >> "$work/signal-trace"; else '
                    'printf "signal-failed target=%s code=%s\\n" "$pid" "$?" >> "$work/signal-trace"; fi;', 1)
                source = source.replace("        command_pid=''",
                    '        printf "command-reaped code=%s\\n" "$command_code" >> "$work/signal-trace"\n'
                    "        command_pid=''", 1)
            runner = work / 'run.sh'
            runner.write_text('#!/usr/bin/env bash\nset -euo pipefail\n'
                              'if [[ $CK_PROTOCOL_MODE == without-bashpid ]]; then unset BASHPID; fi\n'
                              'work=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P)\n'
                              'if [[ $CK_PROTOCOL_MODE == clock-function* ]]; then\n'
                              'sleep() { if [[ $1 == 2 || $1 == 3 ]]; then\n'
                              'command sleep 20 >/dev/null 2>&1 & local child=$!; '
                              'printf "%s\\n" "$child" >> "$work/clock-children"; wait "$child"; '
                              'else command sleep "$@"; fi; }\nfi\n'
                              'if [[ $' + '{1:-} == --supervisor ]]; then\n'
                              'if [[ $CK_PROTOCOL_MODE == early ]]; then exit 73; fi\n'
                              'if [[ $CK_PROTOCOL_MODE == cancel ]]; then sleep 0.1; fi\nfi\n' + source +
                              '\nresult="$work/result-12345678/probe"\ninterrupted=0 interrupt_epoch=0 active_pid=\n'
                              'printf "%s\\n" "$$" > "$work/root-pid"\n'
                              "trap 'interrupted=143; interrupt_epoch=$((interrupt_epoch+1)); printf \"root-signal owner=%s\\n\" \"$active_pid\" >> \"$work/signal-trace\"; if [[ -n $active_pid ]]; then kill -TERM $active_pid 2>/dev/null || :; fi' TERM\n"
                              'if [[ $CK_PROTOCOL_MODE == cancel ]]; then root=$$; (sleep 0.02; kill -TERM "$root") & fi\n'
                              'if [[ $CK_PROTOCOL_MODE == clock-function-cancel ]]; then root=$$; '
                              '(until [[ -s $work/worker-pid ]]; do command sleep 0.01; done; kill -TERM "$root") & fi\n'
                              'if [[ $CK_PROTOCOL_MODE == kill-after || $CK_PROTOCOL_MODE == owner-killed ]]; then\n'
                              'ck_start_supervisor "$result" 1 "$BASH" -c \'trap "" TERM; printf "%s\\n" "$$" > "$1"; while :; do :; done\' worker "$work/worker-pid" > /dev/null 2>&1\n'
                              'elif [[ $CK_PROTOCOL_MODE == clock-function-cancel ]]; then\n'
                              'ck_start_supervisor "$result" 1 "$BASH" -c \'trap "exit 143" TERM; '
                              'printf "%s\\n" "$$" > "$1"; while :; do command sleep 0.05; done\' worker "$work/worker-pid" > /dev/null 2>&1\n'
                              'else ck_start_supervisor "$result" 1 "$BASH" -c "exit 0"; fi\n'
                              'if [[ $CK_PROTOCOL_MODE == owner-killed ]]; then until [[ -s $work/worker-pid ]]; do sleep 0.01; done; kill -KILL "$active_pid"; fi\n'
                              'wait_supervisor\nprintf "%s\\n" "$supervisor_code" > "$work/observed"\n'
                              'if [[ $CK_PROTOCOL_MODE == clock-function-cancel && -n $cancel_clock && $interrupted == 143 ]]; then printf yes > "$work/cancel-observed"; fi\n'
                              'printf "%s\\n" "$supervisor_cleanup_confirmed" > "$work/cleanup-confirmed"\n',
                              encoding='utf-8', newline='\n')
            environment = dict(shell_environment(), CK_PROTOCOL_MODE=mode)
            environment['CK_PROTOCOL_BIN'] = shell_path(commands)
            process = subprocess.Popen([shell, '--noprofile', '--norc', '-c',
                                        HOST_TOOLS_PREFIX + 'export PATH="$CK_PROTOCOL_BIN:$PATH"; exec bash "$1"',
                                        'protocol-test', shell_path(runner)],
                                       env=environment, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
            sentinel = subprocess.Popen([shell, '--noprofile', '--norc', '-c', 'sleep 20'],
                                        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            timed_out = False
            try:
                process.communicate(timeout=6)
                self.assertIsNone(sentinel.poll(), '监督收尾误杀无关进程组')
                if (work / 'clock-children').exists():
                    for pid in (work / 'clock-children').read_text().split():
                        probe = _run_process([shell, '--noprofile', '--norc', '-c',
                                              'kill -0 "$1" 2>/dev/null', 'clock-child', pid],
                                             cwd=ROOT, env=os.environ.copy(), timeout=5)
                        self.assertNotEqual(probe.returncode, 0, '计时器回收后仍有包装函数的活子进程')
            except subprocess.TimeoutExpired:
                timed_out = True
            finally:
                identifiers = []
                for path, group in ((result / 'supervisor/ready', True), (work / 'root-pid', False), (work / 'worker-pid', False)):
                    if path.exists() and path.read_text().strip().isdigit():
                        identifiers.append(('-' if group else '') + path.read_text().strip())
                if (work / 'clock-children').exists():
                    identifiers.extend((work / 'clock-children').read_text().split())
                subprocess.run([shell, '--noprofile', '--norc', '-c',
                                'for pid; do kill -KILL -- "$pid" 2>/dev/null || :; done', 'cleanup', *identifiers],
                               stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=5)
                if process.poll() is None:
                    process.kill()
                process_stdout, process_stderr = process.communicate(timeout=5)
                sentinel.terminate()
                sentinel.wait(timeout=5)
            self.assertFalse(timed_out, '监督协议异常后无限等待 owner')
            self.assertEqual(process.returncode, 0)
            signal_trace = (work / 'signal-trace').read_text() if (work / 'signal-trace').exists() else ''
            protocol_evidence = {str(path.relative_to(result)): path.read_text(errors='replace')
                                 for path in (result / 'installation.tsv', result / 'supervisor/ready',
                                              result / 'supervisor/complete') if path.is_file()}
            self.assertEqual((work / 'observed').read_text(), str(expected) + '\n',
                             (signal_trace, protocol_evidence, process_stdout, process_stderr))
            if mode == 'clock-function-cancel':
                self.assertEqual((work / 'cancel-observed').read_text(), 'yes')
            if expected == 125:
                self.assertIn('failure\tsupervisor-', (result / 'installation.tsv').read_text())
            if mode == 'owner-killed':
                self.assertEqual((work / 'cleanup-confirmed').read_text(), '0\n')
                self.assertIn('supervisor-cleanup-unconfirmed', (result / 'installation.tsv').read_text())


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
        registrations = ['#!/usr/bin/env bash', 'printf "%s\\n" "$2" >> "$CK_TEST_CALLS"', 'case "$2" in']
        fields = ['#!/usr/bin/env bash', 'case "$3" in']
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
        self.program('rootfs', '#!/usr/bin/env bash\nprintf "%s\\n" "$1"\n')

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
            text = '#!/usr/bin/env bash\nprintf "control\\n" > "$2/receipt.txt"\n'
            if target == BATCH_TARGETS[0] and mutate_first:
                text += 'printf changed >> "$(dirname -- "$1")/../../Info.plist"\n'
            text += 'exit ' + ('7' if fail_first and target == BATCH_TARGETS[0] else '0') + '\n'
            (self.package / (target + '.sh')).write_bytes(text.encode('ascii'))
        self.reseal()

    def invoke(self, env=None):
        before = set(self.package.glob('result-*'))
        variables = dict(shell_environment(), CK_TEST_BIN=shell_path(self.bin), CK_TEST_CALLS=shell_path(self.calls),
                         CK_TEST_RUN=shell_path(self.package / 'run.sh'),
                         CK_TEST_ROOT_LOG=shell_path(self.work / 'group-root.log'))
        variables.update(env or {})
        launch = ('set -m; bash "$CK_TEST_RUN" > "$CK_TEST_ROOT_LOG" 2>&1 & batch=$!; '
                  'set +m; wait "$batch"; code=$?; cat "$CK_TEST_ROOT_LOG"; exit "$code"'
                  if variables.get('CK_TEST_GROUP_SIGNAL') == 'yes' else 'exec sh "$CK_TEST_RUN"')
        result = _run_process([self.shell, '--noprofile', '--norc', '-c',
                               HOST_TOOLS_PREFIX + 'chmod +x "$CK_TEST_BIN"/*; export PATH="$CK_TEST_BIN:$PATH"; ' + launch],
                              cwd=self.work, env=variables,
                              timeout=20 if variables.get('CK_TEST_GROUP_SIGNAL') == 'yes' else 120)
        created = set(self.package.glob('result-*')) - before
        self.assertEqual(len(created), 1, result.stdout + result.stderr)
        output = created.pop()
        self.assertEqual((output / 'exit-code.txt').read_text().strip(), str(result.returncode))
        return result, output

    def test_actual_archive_sh_entry_reads_current_image_and_keeps_partial(self):
        # 只给京东安装登记；读取器在当前小型真实 Mach-O 中找到三条 own methods。
        jd = self.apps['jd-current']
        self.program('uicache', '#!/usr/bin/env bash\nprintf "%s\\n" "$2" >> "$CK_TEST_CALLS"\n'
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

    def test_posix_bash_sh_entry_reexecutes_native_bash(self):
        self.control_collectors()
        # macOS /bin/sh 是 POSIX 模式 Bash；版本变量存在不代表入口已切换。
        self.program('sh', '#!/usr/bin/env bash\nexec bash --posix "$@"\n')
        self.program('bash', '#!/bin/sh\ncase "$1" in */run.sh) printf selected >> "$CK_TEST_SELECTED_BASH" ;; esac\nexec ' +
                     shlex.quote(shell_path(Path(self.shell))) + ' "$@"\n')
        selected = self.work / 'selected-bash'
        result, _ = self.invoke({'CK_TEST_SELECTED_BASH': shell_path(selected)})
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertTrue(selected.is_file(), 'POSIX sh 入口未重新执行选定 Bash')
        self.assertEqual(selected.read_text(), 'selected')

    def test_exported_posix_options_do_not_repeat_launcher_exec(self):
        with tempfile.TemporaryDirectory(dir=ROOT / 'tmp', prefix='launcher-posix-') as temporary:
            work = Path(temporary)
            for name in ('private-shell-run.sh', 'private-dynamic-run.sh'):
                source = (ROOT / 'scripts/device_collection_sources' / name).read_text(encoding='utf-8')
                preamble = source[:source.index('set -euo pipefail')]
                runner = work / 'run.sh'
                # Bound re-entry in the runner itself; a sh wrapper would re-enable POSIX.
                guard = ('count=${CK_TEST_EXEC_COUNT:-0}; count=$((count+1)); '
                         'export CK_TEST_EXEC_COUNT=$count\n[ "$count" -le 2 ] || exit 77\n')
                runner.write_text(guard + preamble + 'printf reached\n', encoding='utf-8', newline='\n')
                for variable in ('POSIXLY_CORRECT', 'SHELLOPTS'):
                    with self.subTest(launcher=name, inherited=variable):
                        environment = shell_environment()
                        environment[variable] = '1' if variable == 'POSIXLY_CORRECT' else 'posix'
                        result = _run_process([self.shell, '--noprofile', '--norc', '-c',
                                               HOST_TOOLS_PREFIX +
                                               'exec bash --posix run.sh'],
                                              cwd=work, env=environment, timeout=5)
                        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                        self.assertEqual(result.stdout, 'reached')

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

    def bounded_supervisor(self, signal=None, group_signal=False):
        self.control_collectors()
        mark_batch_pid(self.package / 'run.sh')
        if group_signal:
            runner = self.package / 'run.sh'
            # 只阻塞一次目标快照；后续查询不能累加假延迟并耗尽子进程寿命。
            boundary = ('jobs() { '
                        'if [[ $$ == ${CK_TEST_BATCH_PID:-} && -s $CK_TEST_PIDS ]] && '
                        'mkdir "$CK_TEST_POLL.claim" 2>/dev/null; then '
                        'printf waiting > "$CK_TEST_POLL"; local started=$SECONDS; '
                        'until [[ -f $CK_TEST_POLL.sent ]]; do '
                        'if ((SECONDS-started>=3)); then printf timeout > "$CK_TEST_POLL.timeout"; return 75; fi; '
                        'command sleep 0.01; done; '
                        'fi; builtin jobs "$@"; }\n'
                        if group_signal == 'jobs' else 'sleep() { '
                   'if [[ $1 == 0.02 && $$ == ${CK_TEST_BATCH_PID:-} && -s $CK_TEST_PIDS ]]; then '
                   'printf waiting > "$CK_TEST_POLL"; command sleep 1; else command sleep "$@"; fi; }\n')
            text = runner.read_text(encoding='utf-8').replace('set +v\n', 'set +v\n' + boundary, 1)
            runner.write_bytes(text.encode('utf-8'))
        self.reseal()
        executable = shutil.which('timeout', path=str(Path(self.shell).parent)) if os.name == 'nt' else shutil.which('timeout')
        self.assertIsNotNone(executable)
        marker = self.work / 'blocked-preflight'
        stopped = self.work / 'supervisor-stopped'
        self.program('rootfs', '#!/usr/bin/env bash\nif [[ $1 == *gurd-current.app ]]; then\n'
                     'trap "" INT TERM\nsleep 10 &\n'
                     'sleeper=$!\nprintf "%s %s\\n" "$$" "$sleeper" > "$CK_TEST_PIDS"\n'
                     'printf started > "$CK_TEST_BLOCKED"\nwait "$sleeper"\n'
                     'printf late > "$CK_TEST_LATE"\nfi\nprintf "%s\\n" "$1"\n')
        wrapper = timeout_wrapper_prefix(executable, target='gurd-current') + ['batch_pid=$CK_TEST_BATCH_PID']
        if signal:
            signal_target = '-- -"$batch_pid"' if group_signal else '"$batch_pid"'
            ready = '$CK_TEST_POLL' if group_signal else '$CK_TEST_BLOCKED'
            signal_failure = '{ printf failed > "$CK_TEST_POLL.signal-failed"; exit 76; }'
            wrapper += ['(', 'helper_start=$SECONDS', 'until [[ -f ' + ready + ' ]]; do',
                        '((SECONDS-helper_start<8)) || exit 75', 'kill -0 "$batch_pid" 2>/dev/null || exit 76',
                        'sleep 0.02', 'done', 'sleep 0.1',
                        f'kill -{signal} {signal_target} || {signal_failure}', 'sleep 0.05',
                        f'kill -{signal} {signal_target} 2>/dev/null || {signal_failure}',
                        'printf sent > "$CK_TEST_POLL.sent"',
                        'sleep 1',
                        'if [[ ${CK_TEST_HELPER_FAIL:-no} == yes ]]; then ',
                        'printf failed > "$CK_TEST_POLL.helper-failed"; exit 1; fi', ') &', 'signal_helper=$!']
        wrapper += ['child_pid= pending=no wait_epoch=0',
                    'cancel() { wait_epoch=$((wait_epoch+1)); pending=yes; if [[ -n $child_pid ]]; then kill -TERM "$child_pid" 2>/dev/null || :; fi; }',
                    'trap cancel INT TERM',
                    shlex.quote(shell_path(Path(executable))) + ' "${foreground[@]}" -k 0.2 3 "${command[@]}" &',
                    'child_pid=$!', 'if [[ $pending == yes ]]; then kill -TERM "$child_pid" 2>/dev/null || :; fi',
                    'while :; do before=$wait_epoch; wait "$child_pid"; code=$?; '
                    '((code>128 && wait_epoch!=before)) || break; done',
                    'if kill -0 "$child_pid" 2>/dev/null; then printf live-child > "$CK_TEST_STOPPED"; exit 77; fi',
                    *wait_for_signal_helper(),
                    'if [[ -f $output/exit-code.txt || -f $(dirname -- "$output")/exit-code.txt ]]; then',
                    'printf premature > "$CK_TEST_STOPPED"; else printf stopped > "$CK_TEST_STOPPED"; fi',
                    'if ((helper_code!=0)); then printf "%s\n" "$helper_code" > "$CK_TEST_POLL.wrapper-helper-failed"; exit 75; fi',
                    'exit "$code"']
        self.program('timeout', '\n'.join(wrapper) + '\n')
        return {'CK_TEST_BLOCKED': shell_path(marker), 'CK_TEST_STOPPED': shell_path(stopped),
                'CK_TEST_LATE': shell_path(self.work / 'late-background'),
                'CK_TEST_GROUP_SIGNAL': 'yes' if group_signal else 'no',
                'CK_TEST_POLL': shell_path(self.work / 'poll-waiting'),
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

    def test_returned_collector_cannot_leave_live_descendants(self):
        self.control_collectors()
        helper = self.work / 'lingering-helper.sh'
        helper.write_text('#!/usr/bin/env bash\ntrap "" INT TERM\nsleep 10 &\n'
                          'sleeper=$!\nprintf "%s %s\\n" "$$" "$sleeper" > "$CK_TEST_PIDS"\n'
                          'wait "$sleeper"\nprintf late > "$CK_TEST_LATE"\n',
                          encoding='utf-8', newline='\n')
        collector = self.package / (BATCH_TARGETS[0] + '.sh')
        collector.write_text('#!/usr/bin/env bash\nbash "$CK_TEST_HELPER" > /dev/null 2>&1 &\n'
                             'until [[ -s $CK_TEST_PIDS ]]; do sleep 0.01; done\nexit 7\n',
                             encoding='utf-8', newline='\n')
        self.reseal()
        env = {'CK_TEST_HELPER': shell_path(helper),
               'CK_TEST_PIDS': shell_path(self.work / 'child-pids'),
               'CK_TEST_LATE': shell_path(self.work / 'late-background')}
        try:
            result, output = self.invoke(env)
            self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
            self.assertEqual([row.split('\t')[-1] for row in (output / 'index.tsv').read_text().splitlines()],
                             ['7', '0', '0'])
            self.assert_no_background_children()
            self.assertFalse((self.work / 'late-background').exists())
        finally:
            pids = (self.work / 'child-pids').read_text().split()
            subprocess.run([self.shell, '--noprofile', '--norc', '-c',
                            'for pid; do kill -KILL "$pid" 2>/dev/null || :; done', 'cleanup', *pids],
                           stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=5)

    def test_signal_helper_failure_is_recorded_after_wrapped_child_stops(self):
        env, stopped = self.bounded_supervisor('TERM')
        env['CK_TEST_HELPER_FAIL'] = 'yes'
        result, output = self.invoke(env)
        self.assertTrue((self.work / 'poll-waiting.helper-failed').is_file())
        self.assertEqual(result.returncode, 143, result.stdout + result.stderr)
        self.assertTrue(stopped.is_file(), 'helper status must not bypass wrapped-child stop evidence')
        self.assertEqual(stopped.read_text(), 'stopped')
        self.assertTrue((self.work / 'poll-waiting.sent').is_file())
        self.assertTrue((self.work / 'poll-waiting.helper-failed').is_file())
        self.assertTrue((self.work / 'poll-waiting.wrapper-helper-failed').is_file())
        self.assertFalse((self.work / 'late-background').exists())
        self.assert_no_background_children()
        self.assertEqual(len((output / 'index.tsv').read_text().splitlines()), 1)

    def test_repeated_int_and_term_reap_before_final_state_and_skip_later_targets(self):
        runner = self.package / 'run.sh'
        original = runner.read_bytes()
        for signal, expected in (('INT', 130), ('TERM', 143)):
            with self.subTest(signal=signal):
                runner.write_bytes(original)
                for name in ('blocked-preflight', 'supervisor-stopped', 'late-background',
                             'child-pids', 'poll-waiting.sent', 'poll-waiting.signal-failed'):
                    (self.work / name).unlink(missing_ok=True)
                env, stopped = self.bounded_supervisor(signal)
                result, output = self.invoke(env)
                self.assertEqual(result.returncode, expected, result.stdout + result.stderr)
                self.assertEqual(stopped.read_text(), 'stopped')
                self.assertTrue((self.work / 'poll-waiting.sent').is_file(), '未完成两次信号注入')
                self.assertFalse((self.work / 'poll-waiting.signal-failed').exists())
                self.assertFalse((self.work / 'late-background').exists())
                self.assert_no_background_children()
                self.assertEqual(len((output / 'index.tsv').read_text().splitlines()), 1)
                self.assertFalse((output / 'qq-current').exists())
                (self.work / 'blocked-preflight').unlink()

    def test_terminal_group_signals_reap_children_before_final_state(self):
        self.check_terminal_group_signals('sleep')

    def test_terminal_group_signals_cannot_destroy_owner_identity_snapshot(self):
        self.check_terminal_group_signals('jobs')

    def check_terminal_group_signals(self, boundary):
        runner = self.package / 'run.sh'
        original = runner.read_bytes()
        for signal, expected in (('INT', 130), ('TERM', 143), ('HUP', 129)):
            with self.subTest(signal=signal):
                runner.write_bytes(original)
                before = set(self.package.glob('result-*'))
                env, stopped = self.bounded_supervisor(signal, group_signal=boundary)
                try:
                    result, output = self.invoke(env)
                    self.assertEqual(result.returncode, expected, result.stdout + result.stderr)
                    self.assertTrue(stopped.is_file(), '终态前未确认受控命令已停止')
                    self.assertEqual(stopped.read_text(), 'stopped')
                    self.assertTrue((self.work / 'poll-waiting.sent').is_file(), '未完成目标边界信号注入')
                    self.assertFalse((self.work / 'poll-waiting.timeout').exists(), '信号屏障超时后继续执行')
                    self.assertFalse((self.work / 'poll-waiting.signal-failed').exists(), '目标边界信号发送失败')
                    self.assert_no_background_children()
                    self.assertFalse((self.work / 'late-background').exists())
                    self.assertEqual(len((output / 'index.tsv').read_text().splitlines()), 1)
                    self.assertFalse((output / 'qq-current').exists())
                finally:
                    paths = [path / 'gurd-current/supervisor/ready'
                             for path in set(self.package.glob('result-*')) - before
                             if (path / 'gurd-current/supervisor/ready').is_file()]
                    pids = [path.read_text().strip() for path in paths if path.read_text().strip().isdigit()]
                    subprocess.run([self.shell, '--noprofile', '--norc', '-c',
                                    'for pid; do kill -KILL -- -"$pid" 2>/dev/null || :; done', 'cleanup', *pids],
                                   stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=5)
                    for name in ('blocked-preflight', 'poll-waiting', 'poll-waiting.sent', 'child-pids',
                                 'poll-waiting.timeout', 'poll-waiting.signal-failed',
                                 'supervisor-stopped', 'late-background'):
                        (self.work / name).unlink(missing_ok=True)
                    claim = self.work / 'poll-waiting.claim'
                    if claim.exists():
                        claim.rmdir()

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
        self.program('timeout', '\n'.join(timeout_wrapper_prefix(executable)) + '\n'
                     'trap ":" TERM\nsleep 0.2\nkill -TERM "$CK_TEST_BATCH_PID"\nsleep 0.05\nexit 73\n')
        # 在真实 wait/真实终止子进程边界制造已知竞争；不改变生产监督分支。
        runner = self.package / 'run.sh'
        text = runner.read_text(encoding='utf-8').replace('set +v\n',
                    'set +v\nwait() { '
                    'if [[ ${CK_TEST_WAITED:-} != yes ]]; then CK_TEST_WAITED=yes; '
                    'kill -TERM "$$"; return 143; fi; builtin wait "$@"; }\n', 1)
        runner.write_bytes(text.encode('utf-8'))
        mark_batch_pid(runner)
        self.reseal()
        result, output = self.invoke()
        self.assertEqual(result.returncode, 143)
        self.assertEqual((output / 'gurd-current/exit-code.txt').read_text(), '73\n')
        self.assertTrue((output / 'index.tsv').read_text().endswith('\t73\n'))

    def test_invalid_plist_scalar_is_rejected_without_echoing_private_tail(self):
        self.control_collectors()
        self.program('plutil', '#!/usr/bin/env bash\nif [[ $2 == CFBundleIdentifier ]]; then\n'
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
