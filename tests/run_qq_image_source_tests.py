"""Run the production QQ source against owned Foundation objects; never a host-compatibility claim."""
from pathlib import Path
import shutil,subprocess,sys,tempfile
ROOT=Path(__file__).resolve().parents[1]
def main():
    compiler=shutil.which('xcrun')
    if sys.platform!='darwin' or not compiler:
        print('UNAVAILABLE: QQ source Foundation behavior requires macOS/xcrun; no tests ran.');return 2
    with tempfile.TemporaryDirectory(prefix='qq-source-',dir=ROOT/'tmp') as folder:
        out=Path(folder)
        current=(ROOT/'AxsCacheKeeperQQImageSource.m').read_text(encoding='utf-8')
        regressions=(
            ('large-immutable-missing', 'NSArray *datas=@[data,[data mutableCopy],NSData.data,large,largeImmutable];',
             'NSArray *datas=@[data,[data mutableCopy],NSData.data,large]; (void)largeImmutable;',
             'large immutable Foundation payload has a recorded shape'),
            ('sync-unproven', 'axs_cachekeeper_qq_blocked(owner,0,AxsCacheKeeperQQWritePayloadUnknown)',
             'axs_cachekeeper_qq_blocked(owner,0,AxsCacheKeeperQQWritePayloadNonempty)',
             'sync image object cannot claim nonempty payload bytes'),
            ('async-unclassified', 'if (axs_cachekeeper_qq_blocked(owner,1,payload)) return;',
             'if (axs_qq_test_restricted(owner)) { if (axs_cachekeeper_qq_blocked(owner,1,payload)) return; } else { axs_cachekeeper_qq_forwarded(owner,1,AxsCacheKeeperQQWritePayloadUnknown); }',
             'disabled async known payload retains nonempty allowed evidence'),
        )
        variants=[('current',ROOT/'AxsCacheKeeperQQImageSource.m',None)]
        for name,before,after,expected in regressions:
            if current.count(before)!=1:raise RuntimeError('QQ regression boundary changed: '+name)
            source=out/(name+'.m');source.write_text(current.replace(before,after),encoding='utf-8')
            variants.append((name,source,expected))
        variants.append(('arc-unwind',ROOT/'AxsCacheKeeperQQImageSource.m',
                         'prior negative owner is released before recovery begins'))
        fixture_text=(ROOT/'tests/qq_image_source_tests.m').read_text(encoding='utf-8')
        for name,source,expected in variants:
            home=out/(name+'-home');home.mkdir();binary=out/name
            fixture=out/(name+'-fixture.m')
            fixture.write_text(fixture_text.replace('../AxsCacheKeeperQQImageSource.m',source.as_posix())
                               .replace('../AxsCacheKeeperImageDiscovery.h',(ROOT/'AxsCacheKeeperImageDiscovery.h').as_posix())
                               .replace('../AxsCacheKeeperImageCache.m',(ROOT/'AxsCacheKeeperImageCache.m').as_posix()),encoding='utf-8')
            flags=['@'+str(ROOT/'CacheKeeperARCFlags.rsp')]
            if name=='arc-unwind':flags.append('-fno-objc-arc-exceptions')
            subprocess.run([compiler,'clang',*flags,'-fblocks','-Wall','-Wextra','-Werror=format','-I'+str(ROOT),'-framework','Foundation',str(fixture),str(ROOT/'AxsCacheKeeperCleanupRules.m'),str(ROOT/'AxsCacheKeeperOperationInfo.m'),'-o',str(binary)],check=True,timeout=60)
            result=subprocess.run([str(binary),str(home)],capture_output=True,text=True,timeout=30)
            if expected:
                if result.returncode!=1 or result.stderr.strip()!='FAIL: qq-source: '+expected:
                    raise RuntimeError(name+' did not fail at its exact assertion: '+result.stdout+result.stderr)
                print(result.stdout,end='',flush=True)
                print('RED: '+name+' rejected at '+expected,flush=True)
            else:
                print(result.stdout,end='',flush=True)
                if result.returncode:raise RuntimeError('QQ source regression failed: '+result.stderr)
    return 0
if __name__=='__main__':raise SystemExit(main())
