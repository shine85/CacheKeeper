"""Reject fake REDs, incomplete suites and bypassed dynamic-framework source tests."""
from pathlib import Path
import sys
import unittest

ROOT=Path(__file__).resolve().parents[1]
sys.path.insert(0,str(ROOT/'tests'))
import run_image_framework_tests as runner

class FrameworkOrchestrationTests(unittest.TestCase):
    def test_matrix_uses_exact_reviewed_revisions(self):
        rows=runner.matrix()['include']
        self.assertEqual({r['version'] for r in rows},{'5.18.7','5.18.8','5.18.11','5.19.1','5.21.1','5.21.3'})
        self.assertEqual(len(rows),6)
        for r in rows:self.assertEqual(r['revision'],runner.releases()[r['version']])

    def red(self):
        return dict(failedTests=1,totalTestCount=1,testFailures=[dict(testName=runner.METHOD,
            failureText='reviewed dynamic framework admission: {source = rejected; failure = unknownSource; stage = source;}')])

    def test_only_actual_source_rejection_counts_as_red(self):
        runner.require_result(65,self.red(),True)
        for change in [dict(failedTests=0),dict(totalTestCount=2),dict(skippedTests=1),dict(testFailures=[]),
                       dict(testFailures=[dict(testName=runner.METHOD,failureText='missingMethod')])]:
            value=self.red();value.update(change)
            with self.subTest(change=change),self.assertRaises(RuntimeError):runner.require_result(65,value,True)
        for code in (0,1,70,124):
            with self.subTest(code=code),self.assertRaises(RuntimeError):runner.require_result(code,self.red(),True)

    def test_skips_or_incomplete_behavior_suite_never_pass(self):
        valid=dict(failedTests=0,totalTestCount=47,skippedTests=0,testFailures=[])
        runner.require_result(0,valid,False,47)
        for change in [dict(failedTests=1),dict(totalTestCount=46),dict(skippedTests=1),dict(testFailures=[{}])]:
            value=dict(valid,**change)
            with self.subTest(change=change),self.assertRaises(RuntimeError):runner.require_result(0,value,False,47)
        with self.assertRaises(RuntimeError):runner.require_result(65,valid,False,47)

    def test_all_actual_methods_must_start_and_pass_once(self):
        log="Test Case '-[ImageCacheIntegrationTests testOne]' started.\nTest Case '-[ImageCacheIntegrationTests testOne]' passed (0.1 seconds)."
        runner.require_methods(log,['testOne'],False)
        for value in (log.replace('started','missing'),log.replace('passed','skipped'),log+log):
            with self.assertRaises(RuntimeError):runner.require_methods(value,['testOne'],False)
        with self.assertRaises(RuntimeError):runner.require_methods(log,['testOne','testTwo'],False)
        runner.require_methods(log.replace('passed','failed'),['testOne'],True)

    def test_generated_spec_uses_real_framework_and_production_source(self):
        framework=ROOT/'tmp/fixture/SDWebImage.framework';candidate=ROOT/'AxsCacheKeeperImageCache.m'
        spec=runner.project_spec(ROOT,framework,candidate,'5.18.7',ROOT/'tmp/fixture')
        target=spec['targets'][runner.TARGET]
        self.assertIn(str(candidate),target['sources'])
        self.assertIn(str(ROOT/'tests/ui/ImageCacheIntegrationTests.m'),target['sources'])
        self.assertIn(str(ROOT/'AxsCacheKeeperInstallation.m'),target['sources'])
        self.assertNotIn('packages',spec)
        self.assertIn(dict(framework=str(framework),embed=False),target['dependencies'])
        self.assertIn(dict(framework=str(framework),embed=True),spec['targets']['ImageFrameworkHarness']['dependencies'])
        self.assertIn('AXS_CACHEKEEPER_IMAGE_FRAMEWORK_TESTING=1',target['settings']['base']['GCC_PREPROCESSOR_DEFINITIONS'])
        self.assertEqual(target['info']['properties']['CacheKeeperSDKVersion'],'5.18.7')

if __name__=='__main__':unittest.main()
