"""Reject incomplete behavior evidence without pretending to run Swift on Windows."""
from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
import run_swiftgram_host_tests as runner


class SwiftgramHostRunnerTests(unittest.TestCase):
    def transcript(self):
        rows = [f"Test Case '-[MediaBoxContractTests {method}]' {state}"
                for method in runner.METHODS for state in ('started', 'passed')]
        rows += ['CK_MEDIA_LIMITATION ' + limitation for limitation in runner.LIMITATIONS]
        rows.append('CK_MEDIA_OBSERVATION keepResource=preserved release=removed newWrite=readBack')
        return '\n'.join(rows)

    def test_every_real_outcome_and_explicit_limitation_is_required(self):
        transcript = self.transcript()
        runner.require_observations(transcript)
        for row in transcript.splitlines():
            with self.subTest(missing=row), self.assertRaises(RuntimeError):
                runner.require_observations(transcript.replace(row, ''))
        with self.assertRaises(RuntimeError):
            runner.require_observations(transcript + '\n' + transcript)
        with self.assertRaises(RuntimeError):
            runner.require_observations(transcript.replace('passed', 'skipped', 1))

    def test_exact_xctest_count_no_failure_and_no_skip_are_required(self):
        correct = dict(failedTests=0, totalTestCount=4, skippedTests=0, testFailures=[])
        runner.require_result(0, correct, False, 4)
        for change in [dict(failedTests=1), dict(totalTestCount=0), dict(totalTestCount=3),
                       dict(skippedTests=1), dict(testFailures=[{'failureText': 'storage missing'}])]:
            with self.subTest(change=change), self.assertRaises(RuntimeError):
                runner.require_result(0, dict(correct, **change), False, 4)
        with self.assertRaises(RuntimeError):
            runner.require_result(65, correct, False, 4)


if __name__ == '__main__':
    unittest.main()
