"""Reject unrelated ownership REDs and verify the actual source mutation."""
from pathlib import Path
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
import run_search_ownership_tests as runner


class SearchOwnershipOrchestrationTests(unittest.TestCase):
    def red(self):
        return dict(totalTestCount=1, failedTests=1, skippedTests=0,
            testFailures=[dict(testName=runner.METHOD, failureText='weakProbe nonnil ' + runner.TAG)])

    def test_only_exact_single_ownership_assertion_is_accepted(self):
        runner.require_red(65, self.red())
        for change in [dict(totalTestCount=0), dict(totalTestCount=2), dict(failedTests=0), dict(skippedTests=1),
                       dict(testFailures=[]), dict(testFailures=[dict(testName=runner.METHOD, failureText='ancestry')]),
                       dict(testFailures=[dict(testName='different', failureText=runner.TAG)])]:
            with self.subTest(change=change), self.assertRaises(RuntimeError):
                runner.require_red(65, dict(self.red(), **change))
        for code in [0, 1, 70, 124]:
            with self.subTest(code=code), self.assertRaises(RuntimeError):
                runner.require_red(code, self.red())

    def test_mutation_changes_only_actual_root_weak_property(self):
        (runner.ROOT / 'tmp').mkdir(exist_ok=True)
        with tempfile.TemporaryDirectory(dir=runner.ROOT / 'tmp', prefix='ownership-prepare-') as directory:
            output = Path(directory)
            tree = runner.mutation(output)
            changed = []
            for path in tree.rglob('*'):
                if path.is_file():
                    relative = path.relative_to(tree)
                    if path.read_bytes() != (runner.ROOT / relative).read_bytes():
                        changed.append(relative.as_posix())
            self.assertEqual(changed, ['Prefs/SearchDiagnostics.h'])
            header = (tree / changed[0]).read_text(encoding='utf-8')
            self.assertIn('@property(nonatomic,strong) AxsCacheKeeperSearchDiagnostics *axs_cachekeeper_diagnostics;', header)
            spec = runner.spec_for(output, tree).read_text(encoding='utf-8')
            for source in ['Prefs/Settings.m', 'Prefs/SearchDiagnostics.m', 'tests/ui/SearchProbeTests.m']:
                self.assertIn((tree / source).as_posix(), spec)
            self.assertIn('@$(SRCROOT)/../../CacheKeeperARCFlags.rsp', spec)

    def test_actual_method_outcomes_cannot_be_missing_duplicated_or_skipped(self):
        log = "Test Case '-[AxsCacheKeeperSearchProbeTests testOne]' started.\nTest Case '-[AxsCacheKeeperSearchProbeTests testOne]' passed."
        runner.require_methods(log, ['testOne'], False)
        for bad in [log + log, log.replace('passed', 'skipped'), log.replace('started', 'missing')]:
            with self.assertRaises(RuntimeError):
                runner.require_methods(bad, ['testOne'], False)

    def test_current_probe_requires_empty_weak_after_pool_and_keeps_geometry(self):
        source = (runner.ROOT / 'tests/ui/SearchProbeTests.m').read_text(encoding='utf-8')
        start = source.index('- (void)' + runner.METHOD + ' {')
        block = source[start:source.index('- (void)testSnapshotDoesNotRetainUIKitOwners', start)]
        self.assertEqual(block.count('XCTAssertNil(weakProbe,'), 1)
        self.assertIn('@autoreleasepool {', block)
        self.assertIn('weakProbe=self.probe;self.probe=nil;\n    }\n    XCTAssertNil', block)
        for field in ['ancestors', 'ancestorsTruncated', 'hitAncestors', 'hitAncestorsTruncated']:
            self.assertIn('@"' + field + '"', block)


if __name__ == '__main__':
    unittest.main()
