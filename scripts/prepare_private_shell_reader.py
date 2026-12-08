"""封装当前三目标的独立 shell 读取入口；仅生成本地文件，不连接设备。

新文件，无旧版本可备份。catalog 是目标身份、方法和摘要的唯一维护源。
"""
import argparse
import hashlib
import json
from pathlib import Path
import shlex
import zipfile

from private_dynamic_profiles import BATCH_TARGETS, get_profile, profile_digest
from private_shell_reader import build_script, SCAN_LIMIT
from private_shell_resume import build_script as build_resume_script
from private_process_supervisor import embed_supervisor

SOURCE = Path(__file__).parent / 'device_collection_sources/private-shell-run.sh'


def prepare(output, *, targets=BATCH_TARGETS, resume_recipe=None):
    output = Path(output).resolve()
    archive = output.with_suffix('.zip')
    if output.exists() or archive.exists():
        raise FileExistsError('输出目录或 ZIP 已存在；不覆盖原文件')
    targets = tuple(targets)
    if not targets or len(set(targets)) != len(targets) or any(target not in BATCH_TARGETS for target in targets):
        raise ValueError('targetSubset')
    if resume_recipe is not None and 'qq-current' not in targets:
        raise ValueError('resumeTargetMissing')
    profiles = [get_profile(target) for target in targets]
    cases = []
    for profile in profiles:
        values = {'target_id': profile['id'], 'target_bundle': profile['bundle'],
                  'target_image': profile['image'], 'target_digest': profile_digest(profile)}
        assignments = '; '.join(key + '=' + shlex.quote(value) for key, value in values.items())
        cases.append('        ' + shlex.quote(profile['id']) + ') ' + assignments + ' ;;')
    runner = embed_supervisor(SOURCE.read_text(encoding='utf-8')).replace('@TARGETS@', shlex.join(targets))
    runner = runner.replace('        # TARGET_CASES', '\n'.join(cases))
    files = {'run.sh': runner}
    files.update({target + '.sh': build_resume_script(resume_recipe)
                  if target == 'qq-current' and resume_recipe is not None else build_script(target)
                  for target in targets})
    output.mkdir(parents=True)
    hashes = {}
    for name, text in files.items():
        raw = text.replace('\r\n', '\n').encode('utf-8')
        (output / name).write_bytes(raw)
        hashes[name] = hashlib.sha256(raw).hexdigest()
    (output / 'SHA256SUMS').write_bytes(''.join(digest + '  ' + name + '\n'
                                               for name, digest in hashes.items()).encode('ascii'))
    scope = {
        'schemaVersion': 1,
        'kind': 'cachekeeper.shellPrivateTechnicalCollection',
        'deviceValidation': 'notRun',
        'targets': [dict(profile, profileDigest=profile_digest(profile)) for profile in profiles],
        'budgets': {'scanBytesPerTarget': SCAN_LIMIT,
                    'exportBytesPerTarget': 8 * 1024 * 1024,
                    'bodyBytesPerMethod': 8 * 1024, 'bodyBytesPerTarget': 64 * 1024,
                    'readerSeconds': 180,
                    'subjectSecondsIncludingPreflight': 190, 'killGraceSeconds': 2,
                    'batchSeconds': 600},
        'reads': ['当前安装登记和 Info.plist 的四个标量',
                  '当前指定镜像的有限元数据、目标 own methods 及有边界的正文'],
        'scanSections': ['__objc_classname', '__objc_const', '__objc_data',
                         '__objc_classlist', '__objc_methname', '__objc_selrefs'],
        'sourceIdentity': '当前 UUID、完整 Mach-O 头前后逐字相同、文件身份/时间及安装元数据前后稳定',
        'exports': '只保留固定目标的类链、选择器槽、own method 表、ABI、函数边界表及有界正文；未命中的区段不导出',
        'scopeChangeFromNative': '仅流式读取命名技术区段；当前 Gurd 头所列六节、函数表和链元数据已达 133962066 字节。为明确受限的链页证明读取将本地扫描上限设为 160 MiB，导出上限仍为 8 MiB，180 秒时限不变。',
        'uniquenessEvidence': '完整区段扫描由封存脚本执行；桌面复验保留的固定目标原字节，不将扫描声明当成运行时契约证明',
        'limitations': ['当前手机尚未验证；合成镜像通过不代表当前安装已适配',
                        '仅技术证据；不证明清理、禁止缓存、恢复或数据保留能力'],
    }
    if resume_recipe is not None:
        target = resume_recipe['targets'][0]
        scope['resume'] = dict(profile='qq-current', receiptFormat='CK_PRIVATE_BEGIN',
            sourceReceiptSHA256=target['sourceReceiptSHA256'], uuid=target['uuid'],
            bodyBytes=sum(row['length'] for row in target['ranges']),
            metadataBytesCheckedBeforeAndAfter=sum(row['length'] for row in target['metadataChecks']))
        (output / 'resume-recipe.json').write_bytes((json.dumps(resume_recipe, ensure_ascii=False,
                                                              indent=2) + '\n').encode('utf-8'))
    (output / 'SCOPE.json').write_bytes((json.dumps(scope, ensure_ascii=False, indent=2) + '\n').encode('utf-8'))
    readme = '''CacheKeeper 三目标有限 shell 技术读取候选

当前手机尚未运行或验证。只使用设备已有 shell 与工具，不带新原生可执行文件。
将完整解压目录放在 RootHide 环境可读写的位置，在该目录执行一次：
    sh run.sh
无参数；无需打开 APP。结束后交回整个 result-* 目录，失败也保留原目录，不必重复运行。

依次处理当前安装的抖音 Gurd、QQ、京东。身份来自当前登记和 Info.plist，旧版本与 UUID 不作准入条件。
每项含预检最多 190 秒，终止宽限 2 秒；整批预算 600 秒，任一 partial 继续后续项目。
每目标本地技术扫描最多 160 MiB，导出原始字节最多 8 MiB；单方法正文最多 8 KiB，总正文最多 64 KiB。
只读取指定安装镜像和安装元数据；不启动 APP，不读取业务数据容器，不调用清理或写入限制接口。
所需工具缺失或 SHA256 校验失败会在安装查询前明确退出；不要自行安装替代工具后反复试跑。

结果根有 index.tsv 与 exit-code.txt。每目标保留 installation.tsv、receipt.txt（若已开始）、
stdout.txt、stderr.txt、progress.tsv、collector-exit-code.txt（若正常返回）和 exit-code.txt。
目标方法缺失、边界不足、超限或中断均不是成功；保留下来的片段仅供开发侧分析。
'''
    if targets != tuple(BATCH_TARGETS):
        readme = readme.replace('三目标', '指定目标').replace(
            '依次处理当前安装的抖音 Gurd、QQ、京东。身份来自当前登记和 Info.plist，旧版本与 UUID 不作准入条件。',
            '本包只处理：' + '、'.join(targets) + '。京东此前已成功，本包不重复查询或读取。')
    if resume_recipe is not None:
        readme += ('\nQQ 仅补读前次回执缺失的正文，不重扫函数表。固定原 UUID 与完整头摘要，'
                   '正文前后核对已存类链元数据；版本或元数据变化时停止该项。'
                   '保留原 result 及本次 result，开发侧合并验证，不覆盖旧报告。\n')
    (output / 'README.txt').write_bytes(readme.encode('utf-8'))
    with zipfile.ZipFile(archive, 'x', zipfile.ZIP_DEFLATED) as zipped:
        for path in sorted(output.iterdir()):
            zipped.write(path, path.name)
    return {'directory': str(output), 'archive': str(archive),
            'archiveSHA256': hashlib.sha256(archive.read_bytes()).hexdigest(), 'files': hashes}


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description='生成本地三目标有限 shell 读取候选')
    parser.add_argument('output', type=Path)
    print(json.dumps(prepare(parser.parse_args().output), ensure_ascii=False, indent=2))
