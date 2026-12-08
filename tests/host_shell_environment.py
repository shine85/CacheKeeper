"""保留 CI 的 GNU 工具优先级；Windows 只补已选 Bash 的工具目录。新文件，无旧版。"""
import os
from pathlib import Path
import shutil


def shell_environment():
    environment = os.environ.copy()
    if os.name == 'nt':
        shell = shutil.which('bash')
        if not shell:
            raise RuntimeError('Bash required for real shell tests')
        directory = Path(shell).resolve().parent.as_posix()
        directory = '/' + directory[0].lower() + directory[2:]
        environment['CK_TEST_HOST_TOOLS'] = directory
    else:
        environment['CK_TEST_HOST_TOOLS'] = ''
    return environment


HOST_TOOLS_PREFIX = 'export PATH="${CK_TEST_HOST_TOOLS:+$CK_TEST_HOST_TOOLS:}$PATH"; '
