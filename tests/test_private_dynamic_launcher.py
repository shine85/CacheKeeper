"""真实 Shell → host native → 独立消费回放；不运行手机或 iOS 二进制。

新文件，无旧版本可备份。只替换安装登记与 plist 命令，读取器使用真实构建产物。
"""
import base64
import hashlib
import json
import os
from pathlib import Path
import shlex
import shutil
import struct
import subprocess
import sys
import tempfile
import unittest
import zipfile

from native_test_batch import _run_process

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'scripts'))
sys.path.insert(0, str(ROOT / 'tests'))
import private_dynamic_receipt as consumer
import prepare_private_dynamic_reader as packager
from private_process_supervisor import embed_supervisor
import test_private_dynamic_reader as native_tests
from test_private_reader_signature import signed_fixture

dynamic_fixture = native_tests.dynamic_fixture

RUNNER = ROOT / 'scripts/device_collection_sources/private-dynamic-run.sh'


def _shell_path(path):
    value = path.resolve().as_posix()
    return '/' + value[0].lower() + value[2:] if len(value) > 1 and value[1] == ':' else value


class DynamicLauncherTests(unittest.TestCase):
    def setUp(self):
        self.shell = shutil.which('bash')
        self.assertIsNotNone(self.shell, '真实启动器回归需要 Bash')
        # Windows 的 timeout.exe 不是 GNU timeout；只在该平台选择 Git Bash 自带工具。
        self.host_utilities = _shell_path(Path(self.shell).parent) if os.name == 'nt' else ''
        self.assertTrue(RUNNER.is_file())
        (ROOT / 'tmp').mkdir(exist_ok=True)
        temporary = tempfile.TemporaryDirectory(dir=ROOT / 'tmp', prefix='dynamic-launcher-')
        self.addCleanup(temporary.cleanup)
        self.work = Path(temporary.name)
        self.package = self.work / 'package with spaces'
        self.package.mkdir()
        self.bin = self.work / 'bin'
        self.bin.mkdir()
        self.app = self.work / 'Current JD.app'
        self.app.mkdir()
        self.image, self.metadata = dynamic_fixture()
        (self.app / 'Main').write_bytes(self.image)
        (self.app / 'Info.plist').write_text('public-installation-fixture\n', encoding='utf-8')
        (self.package / 'run.sh').write_bytes(embed_supervisor(RUNNER.read_text(encoding='utf-8')).encode('utf-8'))
        shutil.copyfile(native_tests.DynamicNativeReaderTests.executable(), self.package / 'ck-private-reader')
        self.write_hashes()
        programs = {
            'uicache': '#!/usr/bin/env bash\nprintf "Path: %s\\n" "$CK_TEST_APP"\n',
            'rootfs': '#!/usr/bin/env bash\nprintf "%s\\n" "$1"\n',
            'jbroot': '#!/usr/bin/env bash\nprintf "%s\\n" "$1"\n',
        }
        for name, content in programs.items():
            (self.bin / name).write_text(content, encoding='utf-8', newline='\n')
        self.write_fields()

    def write_hashes(self):
        rows = ''.join(hashlib.sha256((self.package / name).read_bytes()).hexdigest() +
                       '  ' + name + '\n' for name in ('run.sh', 'ck-private-reader'))
        (self.package / 'SHA256SUMS').write_text(rows, encoding='ascii', newline='\n')

    def write_fields(self, *, version='171265', bundle='com.360buy.jdmobile', failed_key=None):
        values = {'CFBundleIdentifier': bundle, 'CFBundleShortVersionString': version,
                  'CFBundleVersion': '16.1.95', 'CFBundleExecutable': 'Main'}
        rows = ['#!/usr/bin/env bash', 'case "$2" in']
        for key, value in values.items():
            encoded = base64.b64encode((value + '\n').encode()).decode()
            command = "printf '%s' " + shlex.quote(encoded) + ' | base64 -d'
            if key == failed_key:
                command = "printf 'PRIVATE_PLIST_ERROR\\n' >&2; exit 7"
            rows.append(key + ') ' + command + ' ;;')
        rows += ['*) exit 9 ;;', 'esac']
        (self.bin / 'plutil').write_text('\n'.join(rows) + '\n', encoding='utf-8', newline='\n')

    def invoke(self, extra_env=None, *, entry_shell='bash', args=()):
        before = set(self.package.glob('result-*'))
        env = dict(os.environ, CK_TEST_APP=_shell_path(self.app), CK_TEST_BIN=_shell_path(self.bin),
                   CK_TEST_RUN=_shell_path(self.package / 'run.sh'), CK_TEST_ENTRY=entry_shell,
                   CK_TEST_HOST_UTILITIES=self.host_utilities)
        env.update(extra_env or {})
        result = _run_process([self.shell, '--noprofile', '--norc', '-c',
                                 'chmod +x "$CK_TEST_BIN"/*; PATH="$CK_TEST_BIN:${CK_TEST_HOST_UTILITIES:+$CK_TEST_HOST_UTILITIES:}$PATH" "$CK_TEST_ENTRY" "$CK_TEST_RUN" ' + shlex.join(args)],
                             cwd=self.work, env=env, timeout=30)
        created = set(self.package.glob('result-*')) - before
        self.assertEqual(len(created), 1, result.stdout + result.stderr)
        output = created.pop()
        self.assertEqual((output / 'exit-code.txt').read_text(encoding='utf-8').strip(), str(result.returncode))
        self.assertIn(output.name, result.stdout)
        return result, output

    def prepare_archive(self):
        # 完整现代签名夹具仅测试组包与启动校验，不声称实际执行 iOS。
        binary = self.work / 'arm64-structure-fixture'
        binary.write_bytes(signed_fixture())
        artifact = packager.prepare(binary, self.work / 'prepared')
        self.package = self.work / 'from actual archive'
        with zipfile.ZipFile(artifact['archive']) as archive:
            archive.extractall(self.package)
        (self.bin / 'uicache').write_text('#!/usr/bin/env bash\nexit 77\n', encoding='utf-8', newline='\n')

    def test_real_packager_archive_passes_integrity_from_sh_entry(self):
        self.prepare_archive()
        result, output = self.invoke(entry_shell='sh')
        self.assert_not_started(result, output)
        self.assertEqual((output / 'installation.tsv').read_text(encoding='utf-8'),
                         'failure\tregistration-query\n')
        self.assertIn('ck-private-reader: OK',
                      (output / 'payload-verification.txt').read_text(encoding='utf-8'))
        self.assertEqual([line.split('\t')[0] for line in
                          (output / 'reader-integrity.tsv').read_text().splitlines()],
                         ['before-verification', 'after-verification'])
        for name in ('SHA256SUMS', 'run.sh', 'SCOPE.json', 'README.txt'):
            self.assertNotIn(b'\r', (self.package / name).read_bytes(), name)

    def test_real_packager_archive_rejects_changed_reader(self):
        self.prepare_archive()
        with (self.package / 'ck-private-reader').open('ab') as stream:
            stream.write(b'changed')
        result, output = self.invoke(entry_shell='sh')
        self.assert_not_started(result, output)
        self.assertEqual((output / 'installation.tsv').read_text(encoding='utf-8'),
                         'failure\tpayload-verification\n')
        self.assertIn('ck-private-reader: FAILED',
                      (output / 'payload-verification.txt').read_text(encoding='utf-8'))
        self.assertEqual([line.split('\t')[0] for line in
                          (output / 'reader-integrity.tsv').read_text().splitlines()],
                         ['before-verification', 'after-verification-failure'])

    def assert_not_started(self, result, output):
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse((output / 'receipt.bin').exists())
        self.assertFalse((output / 'reader-exit-code.txt').exists())
        self.assertFalse((output / 'progress.json').exists())
        self.assertTrue((output / 'payload-verification.txt').exists())
        execution = json.loads((output / 'execution.json').read_text(encoding='ascii'))
        self.assertFalse(execution['readerStarted'])
        self.assertIsNone(execution['readerCommandStatus'])
        self.assertEqual(execution['finalExitCode'], result.returncode)
        self.assertIn('无需重复运行', result.stdout)

    def test_current_171265_is_recorded_then_native_methods_replay(self):
        result, output = self.invoke()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr +
                         (output / 'installation.tsv').read_text(encoding='utf-8') +
                         (output / 'stderr.txt').read_text(encoding='utf-8'))
        installed = (output / 'installation.tsv').read_text(encoding='utf-8')
        self.assertIn('CFBundleShortVersionString\t171265\n', installed)
        self.assertIn('installation-after\tstable\n', installed)
        self.assertEqual((output / 'reader-exit-code.txt').read_text(encoding='utf-8').strip(), '0')
        progress = json.loads((output / 'progress.json').read_text(encoding='ascii'))
        self.assertEqual(progress['schemaVersion'], 1)
        self.assertEqual(progress['state'], 'complete')
        self.assertEqual(progress['phase'], 'finished')
        self.assertTrue(progress['complete'])
        execution = json.loads((output / 'execution.json').read_text(encoding='ascii'))
        self.assertTrue(execution['readerStarted'])
        self.assertEqual(execution['readerCommandStatus'], 0)
        self.assertEqual(execution['readerCommandStatusSource'], 'timeout-command')
        self.assertEqual(execution['supervisor']['deadlineConfiguredSeconds'], 190)
        self.assertEqual(execution['finalExitCode'], result.returncode)
        self.assertNotIn('timedOut', execution)
        self.assertEqual([line.split('\t')[0] for line in
                          (output / 'reader-integrity.tsv').read_text().splitlines()],
                         ['before-verification', 'after-verification',
                          'after-chmod', 'after-reader-command'])
        replay = consumer.consume((output / 'receipt.bin').read_bytes(), process_exit=0)
        self.assertEqual(replay['state'], 'collectedWithinDeclaredScope', replay['gaps'])
        self.assertEqual(len(replay['methods']), 3)
        self.assertFalse(replay['runtimeABIValidated'])
        self.assertFalse(replay['contractValidated'])

    def test_launcher_keeps_preconfigured_host_utility_precedence(self):
        stat = shutil.which('stat', path=str(Path(self.shell).parent)) if os.name == 'nt' else shutil.which('stat')
        self.assertIsNotNone(stat, '真实启动器回归需要已配置的 stat')
        preferred = self.work / 'preferred-utilities'
        preferred.mkdir()
        marker = self.work / 'preferred-stat-used'
        wrapper = preferred / 'stat'
        wrapper.write_text('#!/usr/bin/env bash\nprintf used > "$CK_TEST_STAT_MARKER"\nexec ' +
                           shlex.quote(_shell_path(Path(stat))) + ' "$@"\n',
                           encoding='utf-8', newline='\n')
        wrapper.chmod(0o755)
        self.host_utilities = _shell_path(preferred) + (':' + self.host_utilities if self.host_utilities else '')
        result, output = self.invoke({'CK_TEST_STAT_MARKER': _shell_path(marker)})
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr +
                         (output / 'installation.tsv').read_text(encoding='utf-8'))
        self.assertTrue(marker.is_file(), '测试入口不能抢先使用系统目录覆盖已选 GNU 工具')

    def test_bundle_mismatch_never_starts_native_reader(self):
        self.write_fields(bundle='com.other.application')
        result, output = self.invoke()
        self.assert_not_started(result, output)
        self.assertIn('failure\tbundle-mismatch\n', (output / 'installation.tsv').read_text(encoding='utf-8'))

    def test_newline_or_control_version_is_rejected_without_echoing_value(self):
        for value in ('171265\nPRIVATE_CANARY', '171265\n', '171265\0', '\r171265'):
            with self.subTest(value=repr(value)):
                self.write_fields(version=value)
                result, output = self.invoke()
                self.assert_not_started(result, output)
                installed = (output / 'installation.tsv').read_text(encoding='utf-8')
                self.assertIn('failure\tinvalid-scalar-CFBundleShortVersionString\n', installed)
                self.assertNotIn('PRIVATE_CANARY', result.stdout + result.stderr + installed)

    def test_plist_failure_is_redacted_and_never_starts_reader(self):
        self.write_fields(failed_key='CFBundleShortVersionString')
        result, output = self.invoke()
        self.assert_not_started(result, output)
        installed = (output / 'installation.tsv').read_text(encoding='utf-8')
        self.assertIn('failure\tquery-failed-CFBundleShortVersionString\n', installed)
        self.assertNotIn('PRIVATE_PLIST_ERROR', result.stdout + result.stderr + installed)

    def test_modified_runtime_payload_is_rejected(self):
        for name in ('run.sh', 'ck-private-reader'):
            with self.subTest(name=name):
                target = self.package / name
                original = target.read_bytes()
                target.write_bytes(original + b'\n')
                result, output = self.invoke()
                self.assert_not_started(result, output)
                self.assertIn('failure\tpayload-verification\n',
                              (output / 'installation.tsv').read_text(encoding='utf-8'))
                target.write_bytes(original)

    def test_missing_readme_is_not_a_runtime_dependency(self):
        self.assertFalse((self.package / 'README.txt').exists())
        result, output = self.invoke()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        replay = consumer.consume((output / 'receipt.bin').read_bytes(), process_exit=0)
        self.assertEqual(replay['state'], 'collectedWithinDeclaredScope', replay['gaps'])

    def test_reader_symlink_cannot_chmod_or_run_external_file(self):
        payload = self.package / 'ck-private-reader'
        external = self.work / 'external-reader'
        payload.rename(external)
        try:
            payload.symlink_to(external)
        except OSError as error:
            external.rename(payload)
            self.fail(f'必需符号链接回归未执行: {error}')
        before = external.stat()
        result, output = self.invoke()
        self.assert_not_started(result, output)
        self.assertEqual(external.stat().st_mode, before.st_mode)
        self.assertIn('failure\tpayload-verification\n',
                      (output / 'installation.tsv').read_text(encoding='utf-8'))

    def test_system_path_roundtrip_failure_stops_before_native(self):
        (self.bin / 'jbroot').write_text('#!/usr/bin/env bash\nprintf "/wrong/system/path\\n"\n',
                                       encoding='utf-8', newline='\n')
        result, output = self.invoke()
        self.assert_not_started(result, output)
        self.assertIn('failure\tsystem-path-roundtrip\n',
                      (output / 'installation.tsv').read_text(encoding='utf-8'))

    def test_nonidentity_system_paths_reach_native_and_replay(self):
        alias = self.work / 'system-view'
        try:
            alias.symlink_to(self.work, target_is_directory=True)
        except OSError as error:
            self.fail(f'必需双视角目录符号链接回归未执行: {error}')
        (self.bin / 'jbroot').write_text(
            '#!/usr/bin/env bash\n'
            'suffix=${1#"$CK_TEST_NATIVE_BASE"}\n'
            '[[ $suffix != "$1" ]] || exit 9\n'
            'printf "%s%s\\n" "$CK_TEST_NATIVE_ALIAS" "$suffix"\n',
            encoding='utf-8', newline='\n')
        (self.bin / 'rootfs').write_text(
            '#!/usr/bin/env bash\n'
            'if [[ $1 == "$CK_TEST_NATIVE_ALIAS"/* ]]; then\n'
            '  printf "%s%s\\n" "$CK_TEST_NATIVE_BASE" "${1#"$CK_TEST_NATIVE_ALIAS"}"\n'
            'else printf "%s\\n" "$1"; fi\n', encoding='utf-8', newline='\n')
        # 只在本地拦截 timeout 的 native 分支记录参数，再运行同一个真实二进制。
        real_timeout = shutil.which('timeout', path=str(Path(self.shell).parent)) if os.name == 'nt' else shutil.which('timeout')
        self.assertIsNotNone(real_timeout)
        (self.bin / 'timeout').write_text(
            '#!/usr/bin/env bash\n'
            'if [[ $1 == -k ]]; then\n'
            '  shift 3\n'
            '  printf "%s\\n%s\\n" "$2" "$3" > "$CK_TEST_NATIVE_ARGS"\n'
            '  exec "$@"\n'
            'fi\nexec ' + shlex.quote(_shell_path(Path(real_timeout))) + ' "$@"\n', encoding='utf-8', newline='\n')
        arguments = self.work / 'native-arguments.txt'
        env = {'CK_TEST_NATIVE_BASE': _shell_path(self.work),
               'CK_TEST_NATIVE_ALIAS': _shell_path(alias),
               'CK_TEST_NATIVE_ARGS': _shell_path(arguments)}
        # resolve() 会消除别名，因此单独保留符号链接路径文本。
        env['CK_TEST_NATIVE_ALIAS'] = env['CK_TEST_NATIVE_BASE'] + '/system-view'
        result, output = self.invoke(env)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr +
                         (output / 'installation.tsv').read_text(encoding='utf-8'))
        passed = arguments.read_text(encoding='utf-8').splitlines()
        self.assertEqual(len(passed), 2)
        self.assertTrue(all(value.startswith(env['CK_TEST_NATIVE_ALIAS'] + '/') for value in passed))
        replay = consumer.consume((output / 'receipt.bin').read_bytes(), process_exit=0)
        self.assertEqual(replay['state'], 'collectedWithinDeclaredScope', replay['gaps'])

    def test_failed_native_keeps_partial_receipt_and_real_exit_code(self):
        image, _ = dynamic_fixture(target_indices=())
        (self.app / 'Main').write_bytes(image)
        result, output = self.invoke()
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual((output / 'reader-exit-code.txt').read_text(encoding='utf-8').strip(),
                         str(result.returncode))
        progress = json.loads((output / 'progress.json').read_text(encoding='ascii'))
        self.assertIn(progress['state'], ('partial', 'error'))
        self.assertFalse(progress['complete'])
        execution = json.loads((output / 'execution.json').read_text(encoding='ascii'))
        self.assertTrue(execution['readerStarted'])
        self.assertEqual(execution['readerCommandStatus'], result.returncode)
        replay = consumer.consume((output / 'receipt.bin').read_bytes(), process_exit=result.returncode)
        self.assertEqual(replay['state'], 'partial')
        self.assertIn('class-not-found', str(replay['gaps']))
        self.assertIn('installation-after\tstable\n', (output / 'installation.tsv').read_text(encoding='utf-8'))
        self.assertIn('无需重复运行', result.stdout)


if __name__ == '__main__':
    unittest.main()
