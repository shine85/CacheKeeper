"""运行动态取证的同一套真实桌面回归，空套件或任何跳过均不算通过。

新文件，无旧版本可备份。外层超时、日志及结果汇总沿用 native_test_batch。
"""
from pathlib import Path
import sys
import unittest

TESTS = Path(__file__).resolve().parent
sys.path.insert(0, str(TESTS))
MODULES = ('test_private_dynamic_reader', 'test_private_dynamic_targets',
           'test_private_dynamic_profiles', 'test_private_dynamic_launcher',
           'test_private_dynamic_batch_launcher', 'test_private_dynamic_receipt',
           'test_private_dynamic_orchestration', 'test_private_reader_signature',
           'test_private_dynamic_selfcheck_package')


def run_suite(suite):
    result = unittest.TextTestRunner(verbosity=2).run(suite)
    if not result.testsRun or result.skipped:
        print(f'FAIL: required dynamic tests ran={result.testsRun} skipped={len(result.skipped)}')
        return 1
    return 0 if result.wasSuccessful() else 1


def main():
    (TESTS.parent / 'tmp').mkdir(exist_ok=True)
    suite = unittest.defaultTestLoader.loadTestsFromNames(MODULES)
    return run_suite(suite)


if __name__ == '__main__':
    raise SystemExit(main())
