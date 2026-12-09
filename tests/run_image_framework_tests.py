"""Exercise fixed real dynamic SDKs through production admission and all image behavior tests."""
import argparse
from collections import Counter
import hashlib
import json
from pathlib import Path
import plistlib
import re
import subprocess
import sys

from run_ui_tests import cancellation_signals, run_command

ROOT=Path(__file__).resolve().parents[1]
BASELINE='3c3ad110c8d70344b8a9eafe4827e3d1f794f594'
PRIOR_VERSIONS={'5.15.5','5.21.7'}
METHOD='testFrameworkSourceAdmissionWithoutPinnedContract'
TARGET='ImageCacheIntegrationTests'

def releases(root=ROOT):
    source=(root/'AxsCacheKeeperImageFrameworkSource.h').read_text(encoding='utf-8')
    pairs=re.findall(r'\{"([0-9]+(?:\.[0-9]+){2})","([a-f0-9]{40})"\}',source)
    if len(pairs)!=8 or len({v for v,_ in pairs})!=8 or not PRIOR_VERSIONS <= {v for v,_ in pairs}:
        raise ValueError('reviewed SDK source catalogue malformed')
    return dict(pairs)

def matrix():
    return {'include':[dict(version=v,revision=r) for v,r in releases().items() if v not in PRIOR_VERSIONS]}

def require_result(code, summary, red, expected_count=None):
    failures=summary.get('testFailures',[])
    if red:
        if (code!=65 or summary.get('failedTests')!=1 or summary.get('totalTestCount')!=1 or summary.get('skippedTests',0)!=0 or len(failures)!=1 or
            METHOD not in str(failures[0]) or 'reviewed dynamic framework admission' not in failures[0].get('failureText','') or
            not re.search(r'failure\s*=\s*unknownSource',failures[0].get('failureText','')) or
            not re.search(r'source\s*=\s*rejected',failures[0].get('failureText','')) or
            not re.search(r'stage\s*=\s*source',failures[0].get('failureText',''))):
            raise RuntimeError('released source did not fail solely at the unknown framework source assertion')
    elif (code!=0 or summary.get('failedTests')!=0 or failures or summary.get('skippedTests',0)!=0 or
          expected_count is None or summary.get('totalTestCount')!=expected_count):
        raise RuntimeError('full real framework image behavior suite did not pass without skips')

def require_methods(log, methods, red):
    events=re.findall(r"Test Case '-\[ImageCacheIntegrationTests (test\w+)\]' (started|passed|failed|skipped)",log)
    expected=Counter(methods)
    started=Counter(name for name,state in events if state=='started')
    completed=Counter(name for name,state in events if state==('failed' if red else 'passed'))
    unexpected=[state for _,state in events if state not in ('started','failed' if red else 'passed')]
    if started!=expected or completed!=expected or unexpected:
        raise RuntimeError('actual XCTest method starts/outcomes do not match the complete requested set')

def project_spec(root, framework, candidate, version, output):
    sources=[root/'tests/ui/ImageCacheIntegrationTests.m',root/'AxsCacheKeeperQQImageSource.m',candidate,root/'AxsCacheKeeperImageCacheRuntime.m',
             root/'AxsCacheKeeperImageCoordinator.m',root/'AxsCacheKeeperCleanupRules.m',root/'AxsCacheKeeperOperationInfo.m',
             root/'AxsCacheKeeperInstallation.m']
    common={'CODE_SIGNING_ALLOWED':'YES','CODE_SIGN_IDENTITY':'-','CLANG_ENABLE_OBJC_ARC':'YES',
            'OTHER_CFLAGS':['$(inherited)','@'+str(root/'CacheKeeperARCFlags.rsp')],
            'GENERATE_INFOPLIST_FILE':'YES','TARGETED_DEVICE_FAMILY':'1,2','WARNING_CFLAGS':'$(inherited) -Werror=format'}
    return dict(name='CacheKeeperImageFrameworkTests',options=dict(bundleIdPrefix='dev.local.cachekeeper.tests',deploymentTarget={'iOS':'16.0'}),
        settings={'base':common},targets={
            'ImageFrameworkHarness':dict(type='application',platform='iOS',sources=[str(root/'tests/ui/ImageFrameworkHarness.m')],
                dependencies=[dict(framework=str(framework),embed=True)],
                settings={'base':{'INFOPLIST_KEY_UILaunchScreen_Generation':'YES'}}),
            TARGET:dict(type='bundle.unit-test',platform='iOS',sources=[str(p) for p in sources],
                info=dict(path=str(output/'ImageCacheTests-Info.plist'),properties={'CacheKeeperSDKVersion':version}),
                dependencies=[dict(target='ImageFrameworkHarness'),dict(framework=str(framework),embed=False),dict(sdk='ImageIO.framework')],
                settings={'base':{'HEADER_SEARCH_PATHS':f'"{root}" "{root}/tests/ui/include" "{root}/tests/include"',
                    'GCC_PREPROCESSOR_DEFINITIONS':['$(inherited)','AXS_CACHEKEEPER_IMAGE_TESTING=1',
                        'AXS_CACHEKEEPER_IMAGE_FRAMEWORK_TESTING=1']}})},
        schemes={'ImageFrameworkHarness':{'build':{'targets':{'ImageFrameworkHarness':'all'}},'test':{'targets':[TARGET]}}})

def run_stage(output,summary,name,command,timeout=60,check=True):
    def save(): (output/'summary.json').write_text(json.dumps(summary,indent=2),encoding='utf-8')
    row=dict(name=name,state='running');summary['stages'].append(row);save()
    try:
        result=run_command(command,timeout=timeout,check=False,capture_output=True,text=True)
    except subprocess.TimeoutExpired as error:
        # communicate supplies partial output as bytes even with text=True.
        # Keep its evidence after the shared supervisor has settled the group.
        captured=[]
        for value in (error.stdout,error.stderr):
            captured.append(value.decode('utf-8',errors='replace') if isinstance(value,bytes) else value or '')
        (output/(name+'.log')).write_text(''.join(captured),encoding='utf-8')
        row.update(state='timeout',timeoutSeconds=timeout);save()
        raise
    (output/(name+'.log')).write_text(result.stdout+result.stderr,encoding='utf-8')
    row.update(state='passed' if result.returncode==0 else 'nonzero',returncode=result.returncode);save()
    if check and result.returncode:raise RuntimeError(name+' failed; inspect '+str(output/(name+'.log')))
    print(name+': '+str(result.returncode),flush=True);return result

def run(version, sdk):
    revision=releases()[version]
    if version in PRIOR_VERSIONS:raise ValueError('baseline must reject this newly supported SDK version')
    if sys.platform!='darwin':
        print('UNAVAILABLE: real dynamic framework tests require macOS Simulator; no tests ran.');return 2
    output=ROOT/'tmp/image-framework-results'/version;output.mkdir(parents=True,exist_ok=True)
    summary=dict(version=version,revision=revision,baseline=BASELINE,state='running',stages=[])
    def save(): (output/'summary.json').write_text(json.dumps(summary,indent=2),encoding='utf-8')
    def call(name,command,timeout=60,check=True):
        return run_stage(output,summary,name,command,timeout,check)
    save()
    try:
        actual=call('sdk-revision',['git','-C',str(sdk),'rev-parse','HEAD']).stdout.strip()
        if actual!=revision:raise RuntimeError('actual SDK checkout differs from fixed reviewed revision')
        if call('sdk-clean',['git','-C',str(sdk),'status','--porcelain','--untracked-files=no']).stdout.strip():
            raise RuntimeError('SDK checkout has modified tracked sources')
        info=plistlib.loads((sdk/'WebImage/Info.plist').read_bytes())
        if info.get('CFBundleShortVersionString')!=version:raise RuntimeError('upstream framework metadata version differs')
        devices=json.loads(call('devices',['xcrun','simctl','list','devices','available','-j'],300).stdout)
        candidates=[d for runtime,rows in devices['devices'].items() if '.iOS-' in runtime for d in rows if d.get('isAvailable') and d['name'].startswith('iPhone')]
        if not candidates:raise RuntimeError('no available iPhone Simulator')
        device=candidates[0]['udid'];summary['device']=device
        call('boot',['xcrun','simctl','boot',device],check=False)
        call('bootstatus',['xcrun','simctl','bootstatus',device,'-b'],420)
        destination='platform=iOS Simulator,id='+device
        sdk_derived=output/'SDKDerived'
        call('sdk-build',['xcodebuild','build','-project',str(sdk/'SDWebImage.xcodeproj'),'-scheme','SDWebImage',
                         '-configuration','Debug','-destination',destination,'-derivedDataPath',str(sdk_derived),
                         'CODE_SIGNING_ALLOWED=NO'],600)
        framework=sdk_derived/'Build/Products/Debug-iphonesimulator/SDWebImage.framework'
        built=plistlib.loads((framework/'Info.plist').read_bytes())
        if built.get('CFBundleShortVersionString')!=version:raise RuntimeError('built dynamic framework lost original version')
        summary['frameworkSHA256']=hashlib.sha256((framework/'SDWebImage').read_bytes()).hexdigest()
        baseline=output/'baseline';baseline.mkdir(exist_ok=True)
        old=call('baseline-source',['git','show',BASELINE+':AxsCacheKeeperImageCache.m']).stdout
        if '[@[@"5.15.5",@"5.21.7"] containsObject:version]' not in old:raise RuntimeError('released baseline source gate changed')
        (baseline/'AxsCacheKeeperImageCache.m').write_text(old,encoding='utf-8')
        summary['baselineSourceSHA256']=hashlib.sha256(old.encode()).hexdigest()
        summary['currentSourceSHA256']=hashlib.sha256((ROOT/'AxsCacheKeeperImageCache.m').read_bytes()).hexdigest()
        test_source=(ROOT/'tests/ui/ImageCacheIntegrationTests.m').read_bytes()
        summary['testSourceSHA256']=hashlib.sha256(test_source).hexdigest()
        summary['expectedTestMethods']=re.findall(r'-\s*\(void\)(test\w+)\s*\{',test_source.decode('utf-8'))
        if len(summary['expectedTestMethods'])<30 or len(summary['expectedTestMethods'])!=len(set(summary['expectedTestMethods'])):
            raise RuntimeError('complete image behavior test manifest is malformed')
        for role,candidate in [('red',baseline/'AxsCacheKeeperImageCache.m'),('green',ROOT/'AxsCacheKeeperImageCache.m')]:
            project=output/role;project.mkdir(exist_ok=True)
            spec=project/'project.json';spec.write_text(json.dumps(project_spec(ROOT,framework,candidate,version,project),indent=2),encoding='utf-8')
            call(role+'-generate',['xcodegen','generate','--spec',str(spec),'--project',str(project),'--project-root',str(project)])
            options=['-project',str(project/'CacheKeeperImageFrameworkTests.xcodeproj'),'-scheme','ImageFrameworkHarness',
                     '-destination',destination,'-derivedDataPath',str(project/'DerivedData'),
                     '-only-testing:'+TARGET+('/'+TARGET+'/'+METHOD if role=='red' else ''),
                     'CODE_SIGNING_ALLOWED=YES','CODE_SIGN_IDENTITY=-']
            call(role+'-build',['xcodebuild','build-for-testing',*options],600)
            result_path=project/'Results.xcresult'
            result=call(role+'-test',['xcodebuild','test-without-building',*options,'-resultBundlePath',str(result_path),'-parallel-testing-enabled','NO'],600,False)
            result_summary=json.loads(call(role+'-result',['xcrun','xcresulttool','get','test-results','summary','--path',str(result_path),'--format','json']).stdout)
            require_result(result.returncode,result_summary,role=='red',len(summary['expectedTestMethods']))
            require_methods(result.stdout+result.stderr,[METHOD] if role=='red' else summary['expectedTestMethods'],role=='red')
            summary[role]=result_summary;save()
        summary['state']='passed';save();print('PASS: real dynamic framework '+version+' production-source RED and complete behavior GREEN',flush=True);return 0
    except BaseException as error:
        summary.update(state='failed',error=str(error));save();raise

def main():
    parser=argparse.ArgumentParser(description=__doc__);parser.add_argument('--matrix',action='store_true');parser.add_argument('--version');parser.add_argument('--sdk-source',type=Path)
    args=parser.parse_args()
    if args.matrix:print(json.dumps(matrix(),separators=(',',':')));return 0
    if not args.version or args.version not in releases() or not args.sdk_source:parser.error('known --version and --sdk-source required')
    with cancellation_signals():return run(args.version,args.sdk_source.resolve())

if __name__=='__main__':raise SystemExit(main())
