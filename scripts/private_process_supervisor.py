"""共享的 Bash 监督模板；新文件，无旧版本可备份。"""
from pathlib import Path

SOURCE = Path(__file__).parent / 'device_collection_sources/private-process-supervisor.sh'


def embed_supervisor(runner):
    marker = '# PRIVATE_PROCESS_SUPERVISOR'
    if runner.count(marker) != 1:
        raise ValueError('supervisorTemplateMarker')
    return runner.replace(marker, SOURCE.read_text(encoding='utf-8'))
