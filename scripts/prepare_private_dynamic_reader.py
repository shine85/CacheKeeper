"""封装已构建的固定目标原生读取器；不连接或执行手机。"""
import argparse
import hashlib
import json
from pathlib import Path
import zipfile
import shlex

from private_dynamic_profiles import BATCH_TARGETS, get_profile, profile_digest
from private_reader_signature import inspect_reader_signature
from private_process_supervisor import embed_supervisor

SOURCE = Path(__file__).parent / 'device_collection_sources'


def prepare(binary, output, *, batch=False, self_check_only=False):
    if batch and self_check_only:
        raise ValueError('batch and self_check_only are mutually exclusive')
    raw = binary.read_bytes()
    signature = inspect_reader_signature(raw)
    output.mkdir(parents=True, exist_ok=False)
    (output / 'ck-private-reader').write_bytes(raw)
    runner = embed_supervisor((SOURCE / 'private-dynamic-run.sh').read_text(encoding='utf-8'))
    if batch or self_check_only:
        runner = runner.replace('batch_mode=false', 'batch_mode=true', 1)
    if self_check_only:
        runner = runner.replace('sealed_self_check_only=false', 'sealed_self_check_only=true', 1)
    if batch:
        cases = []
        for target in BATCH_TARGETS:
            profile = get_profile(target)
            values = (target, profile['bundle'], profile['image'], profile_digest(profile))
            cases.append('    ' + shlex.quote(target) + ') ' +
                         '; '.join(name + '=' + shlex.quote(value) for name, value in
                                   zip(('target_id', 'target_bundle', 'target_image', 'target_digest'), values)) + ' ;;')
        runner = runner.replace('# SEALED_TARGET_CASES', '\n'.join(cases))
        runner = runner.replace('batch_targets=()', 'batch_targets=(' +
                                ' '.join(shlex.quote(target) for target in BATCH_TARGETS) + ')', 1)
    (output / 'run.sh').write_text(runner, encoding='utf-8', newline='\n')
    rows = {name: hashlib.sha256((output / name).read_bytes()).hexdigest()
            for name in ('run.sh', 'ck-private-reader')}
    (output / 'SHA256SUMS').write_text(''.join(f'{digest}  {name}\n' for name, digest in rows.items()),
                                      encoding='ascii', newline='\n')
    scope = {
        'schemaVersion': 1, 'bundle': 'com.360buy.jdmobile', 'owner': 'JDImageCache',
        'versionPolicy': 'recordCurrentVersionNoPinnedOffsets',
        'sourceReadLimit': 100000, 'previousSourceRangeLimit': 4096,
        'actualExecutableReadByteLimit': 8388608, 'seconds': 180,
        'functionCount': 3, 'functionByteLimit': 8192,
        'methods': ['+sharedImageCache', '-storeImage:imageData:forKey:toDisk:completion:',
                    '-storeImageDataToDisk:forKey:'],
        'unsupported': ['arm64e image', 'chained fixups', 'encrypted required range'],
        'runtimeABIValidated': False, 'cacheContractValidated': False,
        'executionEnvironment': 'RootHide bootstrap /Library user-selected dedicated directory',
        'readerEntitlements': ['platform-application', 'com.apple.private.security.no-sandbox',
                               'com.apple.private.security.storage.AppBundles'],
        'appDataContainersEntitlement': False,
        'resultArtifacts': ['exit-code.txt', 'execution.json', 'installation.tsv',
                            'reader-exit-code.txt', 'reader-stdout.txt', 'stderr.txt',
                            'receipt.bin', 'progress.json', 'payload-verification.txt',
                            'reader-integrity.tsv', 'execution-integrity.tsv', 'reader-execution'],
        'readerExecutionPolicy': 'sealedOriginalNeverExecuted;sha256VerifiedCopyPerExecution',
        'resultArtifactCondition': 'reader outputs require the corresponding process stage to be reached',
        'failureEvidence': 'stage checkpoints and recorded command exits; no inferred signal or timeout cause',
        'readerSignature': signature,
        'deviceExecuted': False, 'files': rows,
    }
    if batch:
        for key in ('bundle', 'owner', 'functionCount', 'methods'):
            scope.pop(key)
        scope.update(kind='sealedStaticBatch', targets=[dict(get_profile(target),
                     profileDigest=profile_digest(get_profile(target))) for target in BATCH_TARGETS],
                     batchSeconds=600, subjectOuterSeconds=190, subjectKillGraceSeconds=2,
                     batchDeadlineScope='subject scheduling begins after global payload/tool verification and startup self-check',
                     totalExecutableReadByteLimit=3 * 8388608, totalSourceReadLimit=3 * 100000,
                     rootArtifacts=['index.tsv', 'exit-code.txt', 'stderr.txt',
                                    'payload-verification.txt', 'reader-integrity.tsv'],
                     startupSelfCheck=dict(seconds=10, killGraceSeconds=2, appImagesRead=False,
                                           failureStopsBeforeAppQueries=True,
                                           onlyCommand=['sh', 'run.sh', '--self-check-only'],
                                           onlyMode='self-check-only-v1',
                                           onlyModeArtifact='mode.txt',
                                           artifacts=['startup/exit-code.txt', 'startup/stdout.txt',
                                                      'startup/stderr.txt', 'startup/reader-execution',
                                                      'startup/execution-integrity.tsv']),
                     resultArtifactCondition='each target has its own directory; missing target means not attempted',
                     uncollectedSubjects=['Baidu primary storage transaction', 'Swiftgram active-account ABI'])
    if self_check_only:
        scope = dict(schemaVersion=1, kind='sealedReaderSelfCheck', command=['sh', 'run.sh'],
                     argumentsAccepted=False, appQueries=0, appImageReadByteLimit=0,
                     seconds=10, killGraceSeconds=2, mode='self-check-only-v1',
                     systemLogsRead=False, deviceExecuted=False,
                     runtimeABIValidated=False, cacheContractValidated=False,
                     readerEntitlements=scope['readerEntitlements'],
                     appDataContainersEntitlement=False,
                     executionEnvironment=scope['executionEnvironment'],
                     readerExecutionPolicy=scope['readerExecutionPolicy'],
                     failureEvidence=scope['failureEvidence'],
                     resultArtifacts=['mode.txt', 'index.tsv', 'exit-code.txt', 'stderr.txt',
                                      'payload-verification.txt', 'reader-integrity.tsv',
                                      'startup/exit-code.txt', 'startup/stdout.txt',
                                      'startup/stderr.txt', 'startup/reader-execution',
                                      'startup/execution-integrity.tsv'],
                     readerSignature=signature, files=rows)
    (output / 'SCOPE.json').write_text(json.dumps(scope, ensure_ascii=False, indent=2) + '\n',
                                     encoding='utf-8', newline='\n')
    if self_check_only:
        readme = (
            'CacheKeeper 读取器启动自检\n\n'
            '全部在手机上操作：将 ZIP 中五个文件放在 RootHide 越狱根 Library 下的新目录，沿用原方式执行一次 run.sh，无需添加参数。\n'
            '保留旧结果目录；这里不是系统 /Library，也不是 /var/jb，不照抄其他设备的随机 .jbroot 后缀。\n'
            '这份包只运行读取器 --self-check，最多 10 秒加 2 秒终止宽限；成功或失败都立即结束。不要打开 APP，也不用切插件设置。\n'
            '不查询安装信息、不读取任何 APP 镜像/数据或系统日志；不连接网络、不附加进程、不改插件。传入任何参数会直接拒绝。\n'
            '封存读取器只校验，实际运行本次目录内的独立副本；执行前后摘要、stdout/stderr 和监督命令返回码均保留。\n'
            '结束后交回整个 result-XXXXXXXX 文件夹，务必包括 startup；失败也交整份，不要重复运行，不需要等待完成.txt。\n'
            '监督命令返回 137 不能单独证明哪个进程被终止或终止原因；缺少自检标记表示尚无进入 main 的证据。\n'
            '包内 reader 沿用已交叉编译并检查 XML+DER 的候选，当前手机启动仍未验证，不能据此宣称 137 已修复或五主体适配完成。\n')
    elif batch:
        readme = (
            'Gurd、QQ、京东集中静态技术读取工具\n\n'
            '下面全部在手机上操作。将 ZIP 内五个文件放在 RootHide 越狱根的 Library 下新建目录中，沿用原方式执行一次 run.sh；脚本自行进入 Bash。\n'
            '这不是系统 /Library，也不是 /var/jb。需要查实际路径时，在手机 RootHide 终端执行 jbroot /Library；其输出才是文件管理器的目录，不照抄随机 .jbroot 后缀。\n'
            '不必启动任何 APP，也无需切换插件设置。工具固定依次读取抖音 Gurd、QQ、京东当前安装镜像，分别最多 42、10、29 个已封存候选方法。\n'
            '程序先检查工具自身能否启动，最多 10 秒加 2 秒终止宽限；这一步不查询 APP。失败就停止并保留 startup 目录，不会再重复尝试三个 APP。\n'
            '只验证工具启动时，使用 sh run.sh --self-check-only；无论成功或失败都在自检后结束，不查询安装信息、不读取 APP。结果内 mode.txt 为 self-check-only-v1；不要将它当成完整采集。\n'
            '每目标从安装预检到读取最多 190 秒，终止宽限 2 秒；读取器内部 180 秒、8 MiB、100000 次读取、每方法 8192 B。全局文件校验和启动自检后开始整批 600 秒调度预算，后项按剩余额度缩短时限。\n'
            '每项目开始与结束都会显示进度。一项目失败会保留其部分结果并继续后项；校验失败或手动中断停止整批。超限方法不会截断冒充完整正文。\n'
            '结束后只需交回整个 result-XXXXXXXX 目录，包括 startup、index.tsv 和已尝试的目标子目录；失败也交整份，不需要等待完成.txt或重复运行。\n'
            '封存读取器原件只用于校验；实际运行本轮目录里的独立副本。副本与执行前后摘要一起保留，便于开发侧核对 RootHide 启动改写，不要求你手工改清单或签名。\n'
            '当前版本自动记录，通过当前类表定位，不复用历史偏移。只读安装镜像中的技术结构和指定方法正文，不读缓存、照片、聊天，不附加进程、不清理、不改插件。\n'
            '此工具尚不能闭合百度主体淘汰事务或 Swiftgram 活账号 ABI；它不是五主体适配已完成的证明。\n'
            '签名权限仍仅 platform-application、no-sandbox、AppBundles，不含 AppDataContainers。只创建并设置本次执行副本权限，保存本包结果。\n'
            '已完成的桌面合成镜像验证、iOS 交叉编译与手机实际运行分开记录；本包尚未验证手机运行，137 来源仍未知。\n')
    else:
        readme = (
        '京东当前版本技术读取工具\n\n'
        '下面全部在手机上操作，不需要电脑终端或 SSH。沿用你之前在手机上运行 run.sh 的方式，只执行一次；脚本会自行进入 Bash。\n'
        f'放置位置：RootHide 的越狱根目录 → Library → 新建 {output.name} 文件夹，把 ZIP 内五个文件放在这一层，run.sh 就在其中。不要多套一层同名目录，也不要覆盖旧 result 目录。\n'
        '这里不是手机系统根目录下的 /Library，也不是 Rootless 的 /var/jb。RootHide 根的真实名称带随机 .jbroot- 后缀，不能照抄其他设备或旧报告的路径。\n'
        '若需要确认文件管理器使用的真实目录，可在手机已有 RootHide 终端输入命令 jbroot /Library；这是一条显示路径的命令，不是目录名称。按它输出的完整路径放置上述文件夹即可，之后仍按原来的方式运行 run.sh。\n'
        '不要求文件管理器一定有 RootHide 快捷入口；不能直接从 Downloads、RootHide /var 或 /tmp 加载本包原生程序。脚本不会自动搬目录或创建系统目录。\n'
        '不必启动京东，不需要切换插件设置。结束后将整个 result-XXXXXXXX 文件夹交回原采集报告目录。\n'
        '本包包含读取阶段进度 progress.json 与执行记录 execution.json；只有进入对应阶段才会生成读取器文件。不要只取其中一个文件，也不需要等待完成.txt。\n'
        '退出码 137 的来源尚未确定。新增记录区分命令是否发起、读取器是否写出进度、最后读取阶段和外层 timeout 命令状态；不能仅凭 137 推断终止原因。\n'
        '版本自动记录；不沿用旧版本 offset，不因版本不同提前拒绝。\n'
        '读取当前安装镜像的类、方法、ABI 与指定三方法正文，不读缓存/照片/聊天内容，不附加进程，不清理，不更改插件。\n'
        '来源片段上限由旧 4096 明确扩为 100000 次；每次真实读取累计计费，上限仍为 8 MiB、180 秒、每方法 8192 B。\n'
        '原生工具签名仅含 platform-application、no-sandbox、AppBundles，用于 RootHide 独立工具启动与读取已安装程序镜像；不含 AppDataContainers 权限。\n'
        '包仅修改自身执行权限并在本包目录保存结果。启动器校验 RootHide 和系统路径映射；不修改系统配置，也不安装常驻服务。\n'
        '已完成本地交叉编译及签名页核验；手机启动尚未验证。旧工具 SIGBUS 的原因仍未知，本包不宣称已修复该故障。\n'
        '可跨版本自动定位不等于当前手机已验证；当前目标是否存在及缓存语义仍待实际报告。\n'
        '失败也交回整个结果目录，无需重复运行或手工找类名。\n')
    (output / 'README.txt').write_text(readme, encoding='utf-8', newline='\n')
    archive = output.with_suffix('.zip')
    with zipfile.ZipFile(archive, 'x', zipfile.ZIP_DEFLATED) as zf:
        for item in sorted(output.iterdir()):
            zf.write(item, item.name)
    return {'directory': str(output), 'archive': str(archive),
            'archiveSHA256': hashlib.sha256(archive.read_bytes()).hexdigest(), 'files': rows,
            'signature': signature}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--binary', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    modes = parser.add_mutually_exclusive_group()
    modes.add_argument('--batch', action='store_true')
    modes.add_argument('--self-check-only', action='store_true')
    args = parser.parse_args()
    print(json.dumps(prepare(args.binary, args.output, batch=args.batch,
                             self_check_only=args.self_check_only), ensure_ascii=False, indent=2))


if __name__ == '__main__':
    main()
