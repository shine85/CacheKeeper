"""Run the actual production version selector as native C, without Foundation claims."""
from pathlib import Path
import shutil
import subprocess
import sys

ROOT=Path(__file__).resolve().parents[1]

def run():
    zig=ROOT/'tmp/release-evidence-toolchain/zig-windows-x86_64-0.13.0/zig.exe'
    cc=str(zig) if zig.is_file() else (shutil.which('cc') or shutil.which('clang'))
    if not cc:
        print('UNAVAILABLE: native C compiler missing; no tests ran.');return 2
    output=ROOT/'tmp/remaining-core-sdk-20261129/source-tests';output.mkdir(parents=True,exist_ok=True)
    binary=output/('source.exe' if sys.platform=='win32' else 'source')
    command=[cc]+(['cc'] if Path(cc).stem=='zig' else [])
    subprocess.run(command+['-std=c11','-Wall','-Wextra','-Werror','-I'+str(ROOT),str(ROOT/'tests/image_framework_source_tests.c'),'-o',str(binary)],check=True,timeout=60)
    result=subprocess.run([str(binary)],timeout=10)
    return result.returncode

if __name__=='__main__':raise SystemExit(run())
