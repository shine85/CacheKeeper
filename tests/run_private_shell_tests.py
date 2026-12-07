"""Run the required Shell route regressions; no empty or skipped green suite."""
from pathlib import Path
import sys
import unittest

TESTS = Path(__file__).resolve().parent
sys.path.insert(0, str(TESTS))
from run_private_dynamic_tests import run_suite

MODULES = ('test_private_shell_reader', 'test_private_shell_receipt', 'test_private_shell_function_stream', 'test_private_shell_resume',
           'test_private_function_followup',
           'test_private_shell_launcher', 'test_chained_fixups')


if __name__ == '__main__':
    (TESTS.parent / 'tmp').mkdir(exist_ok=True)
    raise SystemExit(run_suite(unittest.defaultTestLoader.loadTestsFromNames(MODULES)))
