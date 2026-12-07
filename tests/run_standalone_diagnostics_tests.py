"""Actual Foundation/POSIX collector and detached CLI; never claims device execution."""
from pathlib import Path
import argparse
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time

def main():
    parser=argparse.ArgumentParser()
    parser.add_argument('--project-root',type=Path)
    args=parser.parse_args()
    source=Path(__file__).resolve().parents[1]
    root=(args.project_root or source).resolve()
    if sys.platform!='darwin' or not shutil.which('xcrun'):
        print('UNAVAILABLE: standalone behavior requires macOS Foundation and xcrun; no behavior ran.')
        return 2
    subprocess.run([sys.executable,str(source/'tests/test_standalone_launcher.py')],check=True,timeout=30)
    (root/'tmp').mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(prefix='standalone-',dir=root/'tmp') as workspace:
        output=Path(workspace)
        flags=['xcrun','clang','-fobjc-arc','-fblocks','-Wall','-Wextra','-Werror=format','-Werror=implicit-function-declaration',
            '-DAXS_CACHEKEEPER_HOST_CLIENT_ONLY=1','-DAXS_CACHEKEEPER_HOST_SERVER_ONLY=1',
            '-I'+str(root),'-I'+str(root/'tests'),'-I'+str(root/'tests/include'),'-I'+str(source/'tools/diagnose'),'-framework','Foundation']
        dependencies=[source/'tools/diagnose/AxsCacheKeeperStandaloneDiagnostics.m']+[root/name for name in (
            'AxsCacheKeeperCapacityService.m','AxsCacheKeeperCapacity.m','AxsCacheKeeperScanTask.m','AxsCacheKeeperDirectories.m',
            'AxsCacheKeeperInstallation.m','AxsCacheKeeperHostEvidence.m','AxsCacheKeeperOperationInfo.m','AxsCacheKeeperReceipts.m')]
        fixture=output/'fixture';fixture.mkdir()
        old=subprocess.run(['git','show','d05e5ef4383e0d729795a292031ca8782f1ac917:tools/diagnose/AxsCacheKeeperStandaloneDiagnostics.m'],cwd=root,capture_output=True,check=True,timeout=15).stdout
        import hashlib,re
        assert hashlib.sha256(old).hexdigest()=='8e3ca1d4df52342d0ddd5d8145cfbfec9619efa89bd724ad93cada4e1a78731b'
        baseline=output/'StandaloneBeforeAggregate.m';baseline.write_bytes(old)
        red_sources=[baseline]+dependencies[1:]
        red=output/'aggregate-red'
        subprocess.run(flags+[str(source/'tests/standalone_diagnostics_tests.m')]+list(map(str,red_sources))+['-o',str(red)],check=True,timeout=60)
        red_home=output/'aggregate-red-home';red_home.mkdir()
        result=subprocess.run([str(red),str(red_home)],capture_output=True,text=True,timeout=30)
        assert result.returncode==1 and result.stdout.strip()=='' and re.findall(r'^FAIL:.*$',result.stderr,re.MULTILINE)==['FAIL: standalone: invalid saved record makes aggregate partial'],result.stdout+result.stderr
        print('PASS: fixed 232.1 invalid saved record aggregation RED')
        test_source=(source/'tests/standalone_diagnostics_tests.m').read_text(encoding='utf-8')
        assertion='    axs_cachekeeper_standalone_require([read[@"state"] isEqual:@"partial"],"invalid saved record makes aggregate partial");'
        assert test_source.count(assertion)==1
        fault_fixture=output/'fault-aggregate-fixture.m';fault_fixture.write_text(test_source.replace(assertion,''),encoding='utf-8')
        fault_red=output/'fault-aggregate-red'
        subprocess.run(flags+[str(fault_fixture)]+list(map(str,red_sources))+['-o',str(fault_red)],check=True,timeout=60)
        fault_home=output/'fault-aggregate-red-home';fault_home.mkdir()
        result=subprocess.run([str(fault_red),str(fault_home)],capture_output=True,text=True,timeout=30)
        assert result.returncode==1 and result.stdout.strip()=='' and re.findall(r'^FAIL:.*$',result.stderr,re.MULTILINE)==['FAIL: standalone: fault source read error makes aggregate partial'],result.stdout+result.stderr
        print('PASS: fixed 232.1 failed fault source aggregation RED')
        fault_assertion='    axs_cachekeeper_standalone_require([mixed[@"state"] isEqual:@"partial"] && [mixed[@"sources"][1][@"state"] isEqual:@"readError"],"fault source read error makes aggregate partial");'
        assert test_source.count(fault_assertion)==1
        eof_fixture=output/'fault-eof-fixture.m';eof_fixture.write_text(test_source.replace(assertion,'').replace(fault_assertion,''),encoding='utf-8')
        eof_red=output/'fault-eof-red'
        subprocess.run(flags+[str(eof_fixture)]+list(map(str,red_sources))+['-o',str(eof_red)],check=True,timeout=60)
        eof_home=output/'fault-eof-red-home';eof_home.mkdir()
        result=subprocess.run([str(eof_red),str(eof_home)],capture_output=True,text=True,timeout=30)
        assert result.returncode==1 and result.stdout.strip()=='' and re.findall(r'^FAIL:.*$',result.stderr,re.MULTILINE)==['FAIL: standalone: directory EOF preserves earlier metadata lookup error'],result.stdout+result.stderr
        print('PASS: fixed 232.1 metadata error lost at EOF RED')


        tests=output/'tests'
        subprocess.run(flags+[str(source/'tests/standalone_diagnostics_tests.m')]+list(map(str,dependencies))+['-o',str(tests)],check=True,timeout=60)
        subprocess.run([str(tests),str(fixture)],check=True,timeout=60)
        timeline_before=subprocess.run(['git','show','092718250d6e79dc32edafad865f0037f4d30bf1:tools/diagnose/AxsCacheKeeperStandaloneDiagnostics.m'],cwd=root,capture_output=True,check=True,timeout=15).stdout
        assert hashlib.sha256(timeline_before).hexdigest()=='0886023565d2c3ba470d0b465e402ddcf943c1cb7554c4ac05d552ad08b7c8f8'
        timeline_source=output/'timeline-before.m';timeline_source.write_bytes(timeline_before)
        timeline_red=output/'timeline-red'
        subprocess.run(flags+['-DAXS_CACHEKEEPER_TIMELINE_BASELINE=1',str(source/'tests/standalone_timeline_tests.m'),str(timeline_source)]+list(map(str,dependencies[1:]))+['-o',str(timeline_red)],check=True,timeout=60)
        timeline_red_home=output/'timeline-red-home';timeline_red_home.mkdir()
        result=subprocess.run([str(timeline_red),str(timeline_red_home)],capture_output=True,text=True,timeout=60)
        assert result.returncode==1 and not result.stdout.strip() and re.findall(r'^FAIL:.*$',result.stderr,re.MULTILINE)==['FAIL: standalone: one run records configuration and published state timeline'],result.stdout+result.stderr
        print('PASS: fixed 250.1 absent transition timeline RED')
        timeline=output/'timeline'
        subprocess.run(flags+[str(source/'tests/standalone_timeline_tests.m')]+list(map(str,dependencies))+['-o',str(timeline)],check=True,timeout=60)
        timeline_home=output/'timeline-home';timeline_home.mkdir()
        subprocess.run([str(timeline),str(timeline_home)],check=True,timeout=60)
        timeline_budget_home=output/'timeline-budgets';timeline_budget_home.mkdir()
        subprocess.run([str(timeline),str(timeline_budget_home),'budgets'],check=True,timeout=60)
        failures=[]
        def run_scenario(label,args,timeout=60):
            try:result=subprocess.run(args,timeout=timeout)
            except subprocess.TimeoutExpired:
                failures.append(label+': timeout '+str(timeout));return
            if result.returncode:failures.append(label+': exit '+str(result.returncode))
        reader=output/'reader'
        subprocess.run(flags+[str(source/'tests/standalone_reader_tests.m'),'-o',str(reader)],check=True,timeout=60)
        reader_home=output/'reader-home';reader_home.mkdir()
        run_scenario('reader',[str(reader),str(reader_home)],30)
        coverage=output/'coverage'
        coverage_dependencies=dependencies[:-1]+[source/'tests/standalone_receipts_probe.m']
        subprocess.run(flags+[str(source/'tests/standalone_coverage_tests.m')]+list(map(str,coverage_dependencies))+['-o',str(coverage)],check=True,timeout=60)
        for scenario in ('saved','large-auto','process','single-run','ready','budget'):
            home=output/('coverage-'+scenario);home.mkdir()
            run_scenario('coverage '+scenario,[str(coverage),scenario,str(home)])
        # Compile only the system-call boundary under the test name; use the actual atomic writer.
        failed_core=output/'failed-core.o'
        compile_flags=[flag for flag in flags if flag not in ('-framework','Foundation')]
        subprocess.run(compile_flags+['-Drenameat=axs_cachekeeper_standalone_test_renameat','-Dfsync=axs_cachekeeper_standalone_test_fsync','-c',str(dependencies[0]),'-o',str(failed_core)],check=True,timeout=60)
        failure=output/'output-failure'
        subprocess.run(flags+[str(source/'tests/standalone_output_failure_tests.m'),str(failed_core)]+list(map(str,dependencies[1:]))+['-o',str(failure)],check=True,timeout=60)
        failure_home=output/'output-failure-home';failure_home.mkdir()
        run_scenario('output-failure',[str(failure),str(failure_home)])
        for scenario in ('capacity-output','capacity-progress','observation-progress','capacity-start','capacity-start-persistent','target-type','parent-identity'):
            capacity_failure_home=output/scenario;capacity_failure_home.mkdir()
            run_scenario(scenario,[str(failure),str(capacity_failure_home),scenario])
        # Reintroduce the former early return at the point where the capacity request has failed.
        collector_source=dependencies[0].read_text(encoding='utf-8')
        decision='BOOL capacityOutputFailed=[capacity[@"state"] isEqual:@"outputError"];'
        assert collector_source.count(decision)==1
        early_source=output/'capacity-early-return.m'
        publication='    if(publicationStage){'
        assert collector_source.count(publication)==1
        premature=collector_source.replace(decision,decision+' if(capacityOutputFailed)return 22;')
        premature=premature.replace(publication,publication+' return 22;')
        early_source.write_text(premature,encoding='utf-8')
        early_object=output/'capacity-early-return.o'
        subprocess.run(compile_flags+['-Drenameat=axs_cachekeeper_standalone_test_renameat','-Dfsync=axs_cachekeeper_standalone_test_fsync','-c',str(early_source),'-o',str(early_object)],check=True,timeout=60)
        early_tool=output/'capacity-early-return'
        subprocess.run(flags+[str(source/'tests/standalone_output_failure_tests.m'),str(early_object)]+list(map(str,dependencies[1:]))+['-o',str(early_tool)],check=True,timeout=60)
        red_cases={'capacity-output':'capacity output failure publishes terminal partial report and marker',
                   'observation-progress':'publication failure after launch must preserve observations and finish partial',
                   'capacity-start':'publication failure after launch must preserve observations and finish partial'}
        for scenario, assertion in red_cases.items():
            early_home=output/('early-return-'+scenario);early_home.mkdir()
            result=subprocess.run([str(early_tool),str(early_home),scenario],capture_output=True,text=True,timeout=60)
            assert result.returncode==1 and not result.stdout.strip() and re.findall(r'^FAIL:.*$',result.stderr,re.MULTILINE)==['FAIL: standalone: '+assertion],result.stdout+result.stderr
        old_coverage=subprocess.run(['git','show','adc83634f0d0038f086bdefb82e1095dba6d4a14:tools/diagnose/AxsCacheKeeperStandaloneDiagnostics.m'],cwd=root,capture_output=True,check=True,timeout=15).stdout
        assert hashlib.sha256(old_coverage).hexdigest()=='b12e3092acc7d11535bb8f7ddbc80d77deea0d897305117c92f5449f39fcf564'
        coverage_source=output/'coverage-before.m';coverage_source.write_bytes(old_coverage)
        coverage_red=output/'coverage-red'
        subprocess.run(flags+['-DAXS_CACHEKEEPER_COVERAGE_BASELINE=1',str(source/'tests/standalone_coverage_tests.m'),str(coverage_source)]+list(map(str,coverage_dependencies[1:]))+['-o',str(coverage_red)],check=True,timeout=60)
        for scenario,message in [('saved','all 126 configured apps are covered in one invocation'),('large-auto','valid large cleanup receipt remains readable through compact projection')]:
            home=output/('coverage-red-'+scenario);home.mkdir()
            try:result=subprocess.run([str(coverage_red),scenario,str(home)],capture_output=True,text=True,timeout=60)
            except subprocess.TimeoutExpired:
                failures.append('coverage RED '+scenario+': timeout 60');continue
            exact=result.returncode==1 and not result.stdout.strip() and re.findall(r'^FAIL:.*$',result.stderr,re.MULTILINE)==['FAIL: standalone: '+message]
            if exact:print('PASS: fixed 233.1 standalone coverage RED '+scenario)
            else:
                failures.append('coverage RED '+scenario+': unexpected failure or success')
                print(result.stdout+result.stderr,file=sys.stderr)
        cli=output/'ckdiagnose'
        subprocess.run(flags+[str(source/'tools/diagnose/main.m'),str(source/'tools/verify/AxsCacheKeeperVerificationSession.m')]+list(map(str,dependencies))+['-o',str(cli)],check=True,timeout=60)
        def detached_behavior():
            reports=output/'reports';reports.mkdir()
            began=time.monotonic()
            launched=subprocess.run([str(cli),'--background','--duration','2','--output',str(reports)],text=True,capture_output=True,timeout=15)
            assert launched.returncode==0,launched.stderr
            ready=json.loads(launched.stdout)
            assert ready['state']=='started' and time.monotonic()-began<10
            report=Path(ready['report']);assert report.is_file()
            data=json.loads(report.read_text())
            assert data['state']=='running','ready handshake must precede terminal status'
            deadline=time.monotonic()+20
            marker=report.parent/'完成.txt'
            while (data['state']=='running' or not marker.is_file()) and time.monotonic()<deadline:
                time.sleep(.1);data=json.loads(report.read_text())
            assert data['state'] in ('complete','partial'),data
            assert (report.parent/'完成.txt').is_file()
            assert data['capacity']['startedAt']>=data['processWindow']['finishedAt']
            assert len(data['processWindow']['samples'])>=2
            assert data['safety']['processMemoryRead'] is False
            blocked=output/'not-directory';blocked.write_text('canary')
            failed=subprocess.run([str(cli),'--background','--duration','1','--output',str(blocked)],text=True,capture_output=True,timeout=15)
            assert failed.returncode!=0 and 'started' not in failed.stdout
            assert blocked.read_text()=='canary'
            print('PASS: detached worker survives launcher exit; failed output never acknowledges ready')
        try:detached_behavior()
        except (AssertionError,subprocess.SubprocessError,ValueError,OSError) as error:
            failures.append('detached CLI: '+repr(error))
        if failures:raise AssertionError('; '.join(failures))
    return 0

if __name__=='__main__':raise SystemExit(main())
