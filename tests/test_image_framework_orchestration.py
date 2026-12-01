"""Reject fake REDs, incomplete suites and bypassed dynamic-framework source tests."""
from pathlib import Path
import sys
import json
import os
import subprocess
import tempfile
from unittest.mock import patch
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

    def test_timed_out_stage_preserves_failure_and_partial_output(self):
        # A timeout must remain failed and leave the captured compiler evidence.
        error=subprocess.TimeoutExpired(['compiler'],2,output=b'compile stdout\n',stderr=b'compile stderr\n')
        with tempfile.TemporaryDirectory(dir=ROOT/'tmp',prefix='sdk-timeout-') as folder:
            output=Path(folder);summary=dict(state='running',stages=[])
            with patch.object(runner,'run_command',side_effect=error):
                with self.assertRaises(subprocess.TimeoutExpired):
                    runner.run_stage(output,summary,'sdk-build',['compiler'],timeout=2)
            self.assertTrue((output/'sdk-build.log').is_file(),'timed out compiler output must remain available')
            self.assertEqual((output/'sdk-build.log').read_text(encoding='utf-8'),'compile stdout\ncompile stderr\n')
            row=json.loads((output/'summary.json').read_text())['stages'][0]
            self.assertEqual(row['state'],'timeout');self.assertEqual(row['timeoutSeconds'],2)
            self.assertNotEqual(row.get('returncode'),0)

    def test_real_child_timeout_persists_stage_and_posix_output(self):
        with tempfile.TemporaryDirectory(dir=ROOT/'tmp',prefix='sdk-real-timeout-') as folder:
            output=Path(folder);summary=dict(state='running',stages=[])
            command=[sys.executable,'-u','-c',
                'import sys,time;print("actual stdout",flush=True);print("actual stderr",file=sys.stderr,flush=True);time.sleep(30)']
            with self.assertRaises(subprocess.TimeoutExpired):
                runner.run_stage(output,summary,'actual-timeout',command,timeout=1)
            row=json.loads((output/'summary.json').read_text())['stages'][0]
            self.assertEqual(row['state'],'timeout');self.assertNotEqual(row.get('returncode'),0)
            log=(output/'actual-timeout.log').read_text(encoding='utf-8')
            if os.name=='posix':
                self.assertIn('actual stdout',log);self.assertIn('actual stderr',log)

    def test_real_success_and_nonzero_stage_keep_outputs(self):
        with tempfile.TemporaryDirectory(dir=ROOT/'tmp',prefix='sdk-stage-') as folder:
            output=Path(folder);summary=dict(state='running',stages=[])
            result=runner.run_stage(output,summary,'success',[sys.executable,'-c','print("compiled")'])
            self.assertEqual(result.returncode,0);self.assertEqual((output/'success.log').read_text(),'compiled\n')
            with self.assertRaises(RuntimeError):
                runner.run_stage(output,summary,'failure',[sys.executable,'-c','import sys;print("error");sys.exit(7)'])
            rows=json.loads((output/'summary.json').read_text())['stages']
            self.assertEqual([(r['state'],r['returncode']) for r in rows],[('passed',0),('nonzero',7)])
            self.assertEqual((output/'failure.log').read_text(),'error\n')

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
