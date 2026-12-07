"""动态取证必需测试不能因环境缺失、跳过或空套件变绿。

新文件，无旧版本可备份。编排反例只验证门禁，合成镜像行为由原三套测试执行。
"""
import contextlib
import importlib
import io
import json
import os
from pathlib import Path
import shlex
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

import test_private_dynamic_reader as native_tests
import test_private_dynamic_launcher as launcher_tests
import run_native_tests

ROOT = Path(__file__).resolve().parents[1]


def _fallback_compiler(directory):
    host_cc = shutil.which('cc') or shutil.which('clang')
    if host_cc:
        return host_cc
    project_root = ROOT.parent.parent if ROOT.name == 'final-landing-candidate' else ROOT
    bundled_zig = project_root / 'tmp/release-evidence-toolchain/zig-windows-x86_64-0.13.0/zig.exe'
    zig = shutil.which('zig') or (str(bundled_zig) if os.name == 'nt' and bundled_zig.is_file() else None)
    if not zig:
        raise AssertionError('C compiler unavailable for actual fallback compilation')
    # 仅给测试提供 cc 命令入口，编译仍由真实 Zig 完成。
    compiler = Path(directory) / ('cc.cmd' if os.name == 'nt' else 'cc')
    content = f'@"{zig}" cc %*\n' if os.name == 'nt' else '#!/bin/sh\nexec ' + shlex.quote(zig) + ' cc "$@"\n'
    compiler.write_text(content, encoding='utf-8', newline='\n')
    if os.name != 'nt':
        compiler.chmod(0o755)
    return str(compiler)


class DynamicOrchestrationTests(unittest.TestCase):
    def test_path_zig_backend_is_forwarded_by_the_cc_fixture(self):
        (ROOT / 'tmp').mkdir(exist_ok=True)
        with tempfile.TemporaryDirectory(prefix='dynamic-path-zig-', dir=ROOT / 'tmp') as directory:
            work = Path(directory)
            backend = work / ('zig backend.cmd' if os.name == 'nt' else 'zig backend')
            if os.name == 'nt':
                backend.write_text('@echo PATH_ZIG_BACKEND %*\n', encoding='utf-8')
            else:
                backend.write_text('#!/bin/sh\nprintf "PATH_ZIG_BACKEND %s %s\\n" "$1" "$2"\n', encoding='utf-8')
                backend.chmod(0o755)
            with patch.object(shutil, 'which', side_effect=lambda name: str(backend) if name == 'zig' else None), \
                    patch.object(Path, 'is_file', return_value=False):
                compiler = _fallback_compiler(work)
            result = subprocess.run([compiler, '--version'], capture_output=True, text=True, timeout=10)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(result.stdout.strip(), 'PATH_ZIG_BACKEND cc --version')

    def run_selected_group(self, code, budget):
        (ROOT / 'tmp').mkdir(exist_ok=True)
        temporary = tempfile.TemporaryDirectory(prefix='dynamic-selected-', dir=ROOT / 'tmp')
        self.addCleanup(temporary.cleanup)
        work = Path(temporary.name)
        script = work / 'selected.py'
        script.write_text(code, encoding='utf-8')
        poison = work / 'poison.py'
        poison.write_text("raise RuntimeError('unselected suite ran')\n", encoding='utf-8')
        driver = work / 'driver.py'
        driver.write_text(
            'import sys\n'
            f'sys.path.insert(0, {str(ROOT / "tests")!r})\n'
            'import run_native_tests\n'
            'run_native_tests.__file__ = __file__\n'
            f'run_native_tests.SCRIPT_GROUPS = (("private-dynamic", {str(script)!r}, {budget}), '
            f'("package-version", {str(poison)!r}, 5))\n'
            'run_native_tests.CORE_GROUPS = ()\n'
            'raise SystemExit(run_native_tests.main())\n', encoding='utf-8')
        output = work / 'results'
        result = subprocess.run([sys.executable, '-B', str(driver), '--only', 'private-dynamic',
                                 '--output', str(output)], capture_output=True, text=True, timeout=15)
        self.assertTrue((output / 'summary.json').is_file(), result.stdout + result.stderr)
        return result, json.loads((output / 'summary.json').read_text(encoding='utf-8')), output

    def test_only_selected_group_keeps_batch_log_and_summary(self):
        result, summary, output = self.run_selected_group("print('selected evidence', flush=True)\n", 5)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual([row['name'] for row in summary['suites']], ['private-dynamic'])
        self.assertEqual(summary['suites'][0]['status'], 'PASS')
        self.assertIn('selected evidence', (output / summary['suites'][0]['log']).read_text(encoding='utf-8'))

    def test_only_selected_group_applies_registered_timeout(self):
        result, summary, output = self.run_selected_group(
            "import time\nprint('before deadline', flush=True)\ntime.sleep(5)\n", .25)
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertEqual([row['name'] for row in summary['suites']], ['private-dynamic'])
        self.assertEqual(summary['suites'][0]['status'], 'TIMEOUT')
        self.assertIn('before deadline', (output / summary['suites'][0]['log']).read_text(encoding='utf-8'))

    def test_only_cannot_be_combined_with_internal_group(self):
        result = subprocess.run([sys.executable, '-B', str(ROOT / 'tests/run_native_tests.py'),
                                 '--only', 'private-dynamic', '--group', 'private-dynamic'],
                                capture_output=True, text=True, timeout=10)
        self.assertEqual(result.returncode, 2)
        self.assertIn('not allowed with argument', result.stderr)

    def test_missing_compiler_fails_ordinary_unittest_instead_of_skipping(self):
        case = native_tests.DynamicNativeReaderTests('test_image_open_failure_is_recorded_as_error')
        real_is_file = Path.is_file
        with patch.object(native_tests.DynamicNativeReaderTests, 'executable_path', None), \
                patch.dict(os.environ, {}, clear=True), \
                patch.object(native_tests.shutil, 'which', return_value=None), \
                patch.object(Path, 'is_file', lambda path: False if path.name == 'zig.exe' else real_is_file(path)):
            result = unittest.TestResult()
            case.run(result)
        self.assertEqual(result.testsRun, 1)
        self.assertFalse(result.wasSuccessful(), '缺编译器时不得把原生行为记为通过')
        self.assertEqual(result.skipped, [])
        self.assertIn('C compiler unavailable', ''.join(trace for _, trace in result.errors + result.failures))

    def test_missing_bash_fails_ordinary_unittest(self):
        case = launcher_tests.DynamicLauncherTests('test_current_171265_is_recorded_then_native_methods_replay')
        with patch.object(launcher_tests.shutil, 'which', return_value=None):
            result = unittest.TestResult()
            case.run(result)
        self.assertFalse(result.wasSuccessful())
        self.assertEqual(result.skipped, [])
        self.assertIn('Bash', ''.join(trace for _, trace in result.errors + result.failures))

    def test_available_cc_is_used_when_no_zig_is_present(self):
        # 工具发现替身只控制名字；选中的命令实际编译并执行合成镜像。
        (ROOT / 'tmp').mkdir(exist_ok=True)
        with tempfile.TemporaryDirectory(prefix='dynamic-compiler-', dir=ROOT / 'tmp') as directory:
            compiler = _fallback_compiler(directory)
            real_is_file = Path.is_file
            with patch.object(native_tests.DynamicNativeReaderTests, 'executable_path', None), \
                    patch.dict(os.environ, {'CK_DYNAMIC_READER': ''}), \
                    patch.object(native_tests.shutil, 'which', side_effect=lambda name: compiler if name == 'cc' else None), \
                    patch.object(Path, 'is_file', lambda path: False if path.name == 'zig.exe' else real_is_file(path)):
                case = native_tests.DynamicNativeReaderTests('test_relative_indirect_entries_and_class_method_resolve')
                result = unittest.TestResult()
                case.run(result)
            self.assertTrue(result.wasSuccessful(), str(result.errors + result.failures + result.skipped))
            self.assertEqual(result.skipped, [], '发现 cc 时必须真正执行读取器')

    def test_strict_runner_rejects_empty_skipped_and_failed_suites(self):
        runner = importlib.import_module('run_private_dynamic_tests')
        class Passing(unittest.TestCase):
            def runTest(self):
                pass
        class Skipped(unittest.TestCase):
            def runTest(self):
                self.skipTest('missing required runtime')
        class Failed(unittest.TestCase):
            def runTest(self):
                self.fail('actual failure')
        for case, expected in ((None, 1), (Skipped(), 1), (Failed(), 1), (Passing(), 0)):
            with self.subTest(case=case), contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
                suite = unittest.TestSuite([] if case is None else [case])
                self.assertEqual(runner.run_suite(suite), expected)

    def test_dynamic_group_is_in_the_unified_native_entry(self):
        groups = {name: (script, budget) for name, script, budget in run_native_tests.SCRIPT_GROUPS}
        self.assertIn('private-dynamic', groups)
        self.assertEqual(groups['private-dynamic'][0], 'run_private_dynamic_tests.py')
        with patch.object(run_native_tests.shutil, 'which', return_value=None), \
                patch.object(run_native_tests.sys, 'platform', 'win32'), \
                patch.object(run_native_tests.runpy, 'run_path', return_value={}) as dispatch:
            self.assertEqual(run_native_tests.run_group('private-dynamic'), 0)
        dispatch.assert_called_once()
        self.assertEqual(Path(dispatch.call_args.args[0]).name, 'run_private_dynamic_tests.py')

    def test_sealed_targets_and_batch_launcher_are_required_by_the_same_runner(self):
        runner = importlib.import_module('run_private_dynamic_tests')
        required = {'test_private_dynamic_targets', 'test_private_dynamic_profiles',
                    'test_private_dynamic_batch_launcher'}
        self.assertTrue(required.issubset(runner.MODULES),
                        f'missing mandatory modules: {sorted(required - set(runner.MODULES))}')
        self.assertEqual(len(runner.MODULES), len(set(runner.MODULES)))


if __name__ == '__main__':
    unittest.main()
