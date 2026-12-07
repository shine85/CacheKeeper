"""Run the production QQ source against owned Foundation objects; never a host-compatibility claim."""
from pathlib import Path
import shutil,subprocess,sys,tempfile
ROOT=Path(__file__).resolve().parents[1]
def main():
    compiler=shutil.which('xcrun')
    if sys.platform!='darwin' or not compiler:
        print('UNAVAILABLE: QQ source Foundation behavior requires macOS/xcrun; no tests ran.');return 2
    with tempfile.TemporaryDirectory(prefix='qq-source-',dir=ROOT/'tmp') as folder:
        out=Path(folder);home=out/'home';home.mkdir();binary=out/'source'
        subprocess.run([compiler,'clang','-fobjc-arc','-fblocks','-Wall','-Wextra','-Werror=format','-I'+str(ROOT),'-framework','Foundation',str(ROOT/'tests/qq_image_source_tests.m'),str(ROOT/'AxsCacheKeeperCleanupRules.m'),str(ROOT/'AxsCacheKeeperOperationInfo.m'),'-o',str(binary)],check=True,timeout=60)
        subprocess.run([str(binary),str(home)],check=True,timeout=30)
    return 0
if __name__=='__main__':raise SystemExit(main())
