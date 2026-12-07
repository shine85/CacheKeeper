"""Run the production root gate with real threads and precise negative controls."""
import argparse
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]

def main():
    parser=argparse.ArgumentParser();parser.add_argument('--cc');args=parser.parse_args()
    compiler=args.cc or shutil.which('clang') or shutil.which('cc')
    if not compiler:
        print('UNAVAILABLE: QQ gate requires a C compiler; no tests ran.');return 2
    source=(ROOT/'AxsCacheKeeperImageRootGate.h').read_text(encoding='utf-8')
    tests=(('wrong-root','return relative && !strcmp(relative,"Library/Caches/QMusic/ImageCache");','return relative!=NULL;','child cannot expand host whole-root scope'),
           ('wrong-build','!strcmp(version,"9.3.90") && !strcmp(build,"9.3.90.610");','!strcmp(version,"9.3.90");','upgrade is not inherited'),
           ('green',None,None,None))
    with tempfile.TemporaryDirectory(prefix='qq-image-gate-',dir=ROOT/'tmp') as folder:
        out=Path(folder)
        for name,old,new,expected in tests:
            current=out/name;current.mkdir()
            if old and source.count(old)!=1:raise ValueError('negative control mismatch')
            (current/'AxsCacheKeeperImageRootGate.h').write_text(source.replace(old,new) if old else source,encoding='utf-8')
            binary=current/('gate.exe' if sys.platform=='win32' else 'gate')
            command=[compiler]+(['cc'] if Path(compiler).stem=='zig' else [])
            command+=['-std=c11','-D_DEFAULT_SOURCE','-Wall','-Wextra','-Werror','-I'+str(current),str(ROOT/'tests/qq_image_gate_tests.c'),'-o',str(binary)]
            if sys.platform!='win32':command+=['-pthread']
            subprocess.run(command,check=True,timeout=60)
            result=subprocess.run([str(binary)],capture_output=True,text=True,timeout=10)
            if expected:
                if result.returncode!=1 or result.stdout or result.stderr.strip()!='FAIL: qq-image-gate: '+expected:
                    raise RuntimeError(f'{name}: unexpected result {result.returncode}: {result.stdout}{result.stderr}')
                print('PASS: QQ precise negative control '+name)
            elif result.returncode or result.stderr:raise RuntimeError(result.stdout+result.stderr)
            else:print(result.stdout,end='')
    return 0

if __name__=='__main__':raise SystemExit(main())
