"""独立启动器的真实 Shell 回归；新文件，无旧版本可备份。"""
import hashlib
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch
import zipfile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'scripts'))
sys.path.insert(0, str(ROOT / 'tests'))

import private_contract_candidate as candidate
from test_private_contract_candidate import fixture_recipe


RUNNER = ROOT / 'scripts/device_collection_sources/private-contract-run.sh'
SIGNED_FILES = ('recipe.json', 'collect.sh', 'run.sh')
RESULT_FILES = {'receipt.txt', 'stderr.txt', 'exit-code.txt'}
RECEIPT = 'FIXTURE_RECEIPT_BEGIN\nFIXTURE_RECEIPT_END\n'
DIAGNOSTIC = 'FIXTURE_DIAGNOSTIC\n'


class PrivateContractLauncherTests(unittest.TestCase):
    def setUp(self):
        self.shell = shutil.which('sh')
        self.assertIsNotNone(self.shell, '启动器回归需要真实 sh')
        self.assertTrue(RUNNER.is_file(), '必须提供独立 private-contract-run.sh 启动器')
        self.temporary = tempfile.TemporaryDirectory(dir=ROOT / 'tmp', prefix='private-launcher-')
        self.addCleanup(self.temporary.cleanup)
        self.work = Path(self.temporary.name)

    def package(self, exit_code=0):
        package = self.work / 'package with spaces'
        package.mkdir()
        shutil.copyfile(RUNNER, package / 'run.sh')
        # 只替换采集进程：此回归不运行原 reader、不接触手机或安装 APP。
        collector = ('#!/bin/bash\n'
                     '[[ -n "$BASH_VERSION" ]] || exit 93\n'
                     "printf 'FIXTURE_RECEIPT_BEGIN\\nFIXTURE_RECEIPT_END\\n'\n"
                     "printf 'FIXTURE_DIAGNOSTIC\\n' >&2\n"
                     f'exit {exit_code}\n')
        (package / 'collect.sh').write_text(collector, encoding='utf-8', newline='\n')
        (package / 'recipe.json').write_text('{}\n', encoding='utf-8', newline='\n')
        (package / 'README.md').write_text('仅本地启动器夹具。\n', encoding='utf-8', newline='\n')
        (package / 'SHA256SUMS').write_text(''.join(
            f'{hashlib.sha256((package / name).read_bytes()).hexdigest()}  {name}\n'
            for name in SIGNED_FILES), encoding='utf-8', newline='\n')
        return package

    def invoke(self, package, cwd=None, shell=None):
        before = set(package.glob('result-*'))
        result = subprocess.run([shell or self.shell, str(package / 'run.sh')], cwd=cwd or package,
                                capture_output=True, text=True, encoding='utf-8', timeout=30)
        created = set(package.glob('result-*')) - before
        self.assertEqual(len(created), 1, result.stdout + result.stderr)
        output = created.pop()
        self.assertTrue(output.is_dir())
        self.assertEqual({path.name for path in output.iterdir()}, RESULT_FILES)
        self.assertEqual((output / 'exit-code.txt').read_text(encoding='utf-8').strip(),
                         str(result.returncode))
        self.assertGreaterEqual(len(result.stdout.strip().splitlines()), 2,
                                '终端应显示开始和结束提示')
        self.assertIn(output.name, result.stdout)
        return result, output

    def assert_collected(self, result, output, exit_code):
        self.assertEqual(result.returncode, exit_code, result.stdout + result.stderr)
        self.assertEqual((output / 'receipt.txt').read_text(encoding='utf-8'), RECEIPT)
        self.assertEqual((output / 'stderr.txt').read_text(encoding='utf-8'), DIAGNOSTIC)

    def test_prepare_pins_recipe_collector_runner_and_readme(self):
        recipe, _ = fixture_recipe()
        output = self.work / 'prepared'
        manifest = candidate.prepare(output, recipe)
        self.assertEqual((output / 'run.sh').read_bytes(), RUNNER.read_bytes())
        signed = {}
        for row in (output / 'SHA256SUMS').read_text(encoding='utf-8').splitlines():
            digest, name = row.split('  ', 1)
            signed[name] = digest
        for name in SIGNED_FILES:
            expected = hashlib.sha256((output / name).read_bytes()).hexdigest()
            self.assertEqual(signed[name], expected)
            self.assertEqual(manifest['files'][name]['sha256'], expected)
        verified = subprocess.run([self.shell, '-c', 'sha256sum -c SHA256SUMS'], cwd=output,
                                  capture_output=True, text=True, encoding='utf-8', timeout=30)
        self.assertEqual(verified.returncode, 0, verified.stdout + verified.stderr)

    def test_prepared_package_runs_without_readme(self):
        recipe, _ = fixture_recipe()
        original = self.package()
        with patch.object(candidate, 'script_for', return_value=(original / 'collect.sh').read_text(encoding='utf-8')):
            candidate.prepare(self.work / 'prepared', recipe)
        package = self.work / 'prepared'
        (package / 'README.md').rename(self.work / 'README.held')
        result, output = self.invoke(package)
        self.assert_collected(result, output, 0)

    def test_archive_round_trip_runs_without_optional_document_paths(self):
        # 变异：把人读说明加入启动必需清单，会在移走或改名后阻止真实 Shell 启动。
        recipe, _ = fixture_recipe()
        original = self.package()
        collector = (original / 'collect.sh').read_text(encoding='utf-8')
        scope = self.work / '读取范围与运行.md'
        scope.write_text('本地夹具，无手机读取。\n', encoding='utf-8')
        archive = self.work / 'prepared.zip'
        with patch.object(candidate, 'script_for', return_value=collector):
            candidate.prepare(self.work / 'prepared', recipe, scope=scope, archive=archive)
        with zipfile.ZipFile(archive) as saved:
            self.assertIsNone(saved.testzip())
            self.assertTrue(all(info.filename.isascii() for info in saved.infolist()))
        unzip = shutil.which('unzip')
        self.assertIsNotNone(unzip, '归档回归需要真实 unzip')
        for state in ('complete', 'missing', 'renamed'):
            with self.subTest(state=state):
                extracted = self.work / state
                extracted.mkdir()
                unpack = subprocess.run([unzip, '-q', str(archive), '-d', str(extracted)],
                                        capture_output=True, text=True, encoding='utf-8', timeout=30)
                self.assertEqual(unpack.returncode, 0, unpack.stderr)
                package = next(extracted.glob('*/run.sh')).parent
                for name in ('README.md', 'SCOPE.md'):
                    if state == 'missing':
                        (package / name).rename(self.work / (state + '-' + name))
                    elif state == 'renamed':
                        (package / name).rename(package / (name + '-乱码说明'))
                result, output = self.invoke(package)
                self.assert_collected(result, output, 0)

    def test_required_payload_missing_or_changed_never_runs_collector(self):
        package = self.package()
        for name in ('recipe.json', 'collect.sh', 'run.sh'):
            original = (package / name).read_bytes()
            for state in ('missing', 'changed'):
                if name == 'run.sh' and state == 'missing':
                    continue  # 没有入口时 Shell 本身无法启动，不是入口内部的校验路径。
                with self.subTest(name=name, state=state):
                    if state == 'missing':
                        (package / name).rename(package / (name + '.held'))
                    else:
                        (package / name).write_bytes(original + b'\n')
                    result, output = self.invoke(package)
                    self.assertNotEqual(result.returncode, 0)
                    self.assertEqual((output / 'receipt.txt').read_bytes(), b'')
                    self.assertNotIn(DIAGNOSTIC.strip(), (output / 'stderr.txt').read_text(encoding='utf-8'))
                    if state == 'missing':
                        (package / (name + '.held')).rename(package / name)
                    else:
                        (package / name).write_bytes(original)

    def test_checksum_list_cannot_omit_required_payload_or_add_other_paths(self):
        # 变异：仅调用 sha256sum -c 会接受漏掉配方、重复已知项或仅校验无关文件的清单。
        package = self.package()
        manifest = package / 'SHA256SUMS'
        rows = manifest.read_text(encoding='utf-8').splitlines(keepends=True)
        unrelated = hashlib.sha256((package / 'README.md').read_bytes()).hexdigest() + '  README.md\n'
        cases = [('empty', ''), ('missing-recipe', ''.join(rows[1:])),
                 ('duplicate', ''.join(rows) + rows[0]), ('unrelated', unrelated),
                 ('extra-path', ''.join(rows) + unrelated), ('malformed', 'bad\n')]
        for name, content in cases:
            with self.subTest(name=name):
                manifest.write_text(content, encoding='utf-8', newline='\n')
                result, output = self.invoke(package)
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual((output / 'receipt.txt').read_bytes(), b'')
                self.assertNotIn(DIAGNOSTIC.strip(), (output / 'stderr.txt').read_text(encoding='utf-8'))
        manifest.rename(package / 'SHA256SUMS.held')
        result, output = self.invoke(package)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual((output / 'receipt.txt').read_bytes(), b'')

    def test_sh_entry_saves_success_without_mixing_prompts_into_receipt(self):
        package = self.package()
        result, output = self.invoke(package)
        self.assert_collected(result, output, 0)

    def test_partial_collector_exit_and_streams_are_preserved(self):
        package = self.package(exit_code=1)
        result, output = self.invoke(package)
        self.assert_collected(result, output, 1)
        self.assertIn('未完整采集', result.stdout)
        self.assertIn('整个结果目录', result.stdout)
        self.assertIn('无需重复运行', result.stdout)

    def test_non_bash_shell_entry_switches_to_bash(self):
        shell = shutil.which('dash')
        if shell is None:
            self.skipTest('本机无独立 dash，sh 入口仍由其他场景覆盖')
        package = self.package()
        result, output = self.invoke(package, shell=shell)
        self.assert_collected(result, output, 0)

    def test_changed_collector_is_rejected_before_it_runs(self):
        package = self.package()
        with (package / 'collect.sh').open('a', encoding='utf-8', newline='\n') as stream:
            stream.write('# 内容被修改，不能执行\n')
        result, output = self.invoke(package)
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertEqual((output / 'receipt.txt').read_bytes(), b'')
        diagnostic = (output / 'stderr.txt').read_text(encoding='utf-8')
        self.assertTrue(diagnostic.strip())
        self.assertNotIn('FIXTURE_DIAGNOSTIC', diagnostic)
        self.assertNotIn('FIXTURE_RECEIPT', result.stdout + result.stderr)

    def test_two_runs_keep_distinct_result_directories_and_previous_output(self):
        package = self.package()
        (package / 'preserve-canary').write_text('KEEP', encoding='utf-8')
        first, first_output = self.invoke(package)
        self.assert_collected(first, first_output, 0)
        previous = {path.name: path.read_bytes() for path in first_output.iterdir()}
        second, second_output = self.invoke(package)
        self.assert_collected(second, second_output, 0)
        self.assertNotEqual(first_output, second_output)
        self.assertEqual(previous, {path.name: path.read_bytes() for path in first_output.iterdir()})
        self.assertEqual((package / 'preserve-canary').read_text(encoding='utf-8'), 'KEEP')

    def test_invocation_from_other_directory_uses_package_directory(self):
        package = self.package()
        caller = self.work / 'unrelated caller'
        caller.mkdir()
        result, output = self.invoke(package, cwd=caller)
        self.assert_collected(result, output, 0)
        self.assertEqual(output.parent, package)
        self.assertEqual(list(caller.iterdir()), [])


if __name__ == '__main__':
    unittest.main()
