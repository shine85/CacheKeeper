"""Prepare and consume a fixed technical-image reader; no transport or device execution.

New source; no previous file. Reads are executable technical bytes, not merely
metadata. Collected code intervals never establish runtime ABI or a full call graph.
"""
import argparse
import base64
import copy
import hashlib
import json
from pathlib import Path
import re
import shlex
import struct
import zipfile

from device_collection_sources.technical_macho import parse_layout, SparseImage

SOURCES = Path(__file__).resolve().parent / 'device_collection_sources'
LABEL = re.compile(r'[A-Za-z0-9_.-]{1,80}')
HEX = re.compile(r'[0-9a-f]{64}')
IDENTITY_FIELDS = {'CFBundleIdentifier': ('bundle', re.compile(r'[A-Za-z0-9_.-]{1,255}')),
                   'CFBundleShortVersionString': ('version', re.compile(r'[0-9.]{1,128}')),
                   'CFBundleVersion': ('build', re.compile(r'[0-9.]{1,128}'))}
AUDIT_SCHEMA_VERSION = 2
AUDIT_TARGETS = {
    'gurd': ('com.ss.iphone.ugc.Aweme', '41.3.0', '413036'),
    'qq': ('com.tencent.mqq', '9.3.90', '9.3.90.610'),
    'jd': ('com.360buy.jdmobile', '171240', '16.1.90'),
    'swiftgram': ('app.swiftgram.ios', '13.0', '319'),
    'baidu': ('com.baidu.netdisk', '13.37.5', '13.37.5.10'),
}
# Each label denotes a specific saved observation. Unmapped business semantics
# require independent evidence, even in a batch whose own reads all completed.
AUDIT_STATIC_LABELS = {
    'gurd': {'currentImageHeader': ('header',), 'currentOwner': (), 'ordinaryCacheRoot': (),
             'clearSelectorAndBody': (), 'retentionBoundary': ()},
    'qq': {'sharedGetterCode': ('sharedImageCache.code',), 'ordinaryPathGetterCode': ('imageCachePath.code',),
           'writerImportSymbols': ('writerImport1.index', 'writerImport1.nlist', 'writerImport1.string',
                                   'writerImport2.index', 'writerImport2.nlist', 'writerImport2.string'),
           'ordinaryCacheRoot': (), 'allDiskWriters': (), 'clearSelectorAndBody': ()},
    'jd': {'sharedOwnerName': ('sharedOwner.name',), 'sharedGetterBody': ('sharedGetterBody.code',),
           'diskWriterBodies': ('imageWriterBody.code', 'dataWriterBody.code'),
           'clearSelector': ('clearEntry.string',), 'clearBody': (), 'ordinaryCacheRoot': ()},
    'swiftgram': {field: () for field in
                  ('liveABI', 'accountContext', 'mediaBoxOwnership', 'referenceIndex', 'cancellationAndResult')},
    'baidu': {field: () for field in
              ('resourceOwner', 'resourceIdentity', 'evictionTransaction', 'preserveFilter', 'recoverySource')},
}


def require(value, reason):
    if not value: raise ValueError(reason)


def serialized(value):
    return json.dumps(value, sort_keys=True, ensure_ascii=False, separators=(',', ':')).encode('utf-8')


def recipe_sha(recipe):
    return hashlib.sha256(serialized(recipe)).hexdigest()


def decode(value):
    try: data = base64.b64decode(value, validate=True)
    except (ValueError, TypeError) as error: raise ValueError('base64') from error
    require(base64.b64encode(data).decode() == value, 'base64Canonical')
    return data


def integer(value, maximum=2**53-1):
    require(type(value) is int and 0 <= value <= maximum, 'integerBounds')
    return value


def decode_objc_stub(code, vm):
    require(type(code) is bytes and 12 <= len(code) <= 32 and len(code)%4==0, 'objcStubExtent')
    stage=0;page=None;slot=None
    for index in range(0,len(code),4):
        word=struct.unpack_from('<I',code,index)[0];pc=vm+index
        if stage==0 and word in (0xd503201f,0xd503245f,0xd503249f,0xd50324df):continue
        if stage==0 and word&0x9f00001f==0x90000001:
            imm=((word>>5)&0x7ffff)*4+((word>>29)&3)
            if imm>=1<<20:imm-=1<<21
            page=(pc&~4095)+(imm<<12);stage=1
        elif stage==1 and word&0xffc003ff==0xf9400021:
            slot=page+((word>>10)&0xfff)*8;stage=2
        elif stage==2 and word&0xfc000000==0x14000000:
            require(index+4==len(code),'objcStubTrailingBytes')
            imm=word&0x3ffffff
            if imm>=1<<25:imm-=1<<26
            return dict(selectorVM=slot,terminalTargetVM=pc+imm*4,terminalTargetMeaning='notInferred')
        else:raise ValueError('objcStubInstruction')
    raise ValueError('objcStubIncomplete')


def mapped_offset(layout,vm,length):
    matches=[s['file_offset']+vm-s['vm_address'] for s in layout['segments'] if s['vm_address']<=vm and vm+length<=s['vm_address']+s['file_size']]
    require(len(matches)==1,'pointerMapping');return matches[0]


def validate_recipe(recipe):
    require(type(recipe) is dict and recipe.get('schemaVersion') == 1 and
            recipe.get('kind') == 'cachekeeper.privateTechnicalCandidate', 'recipeSchema')
    budgets = recipe.get('budgets', {})
    # These values are the implemented limits in the reviewed shell template.
    require(budgets == dict(executableReadBytes=8388608, appSeconds=180, totalSeconds=600,
                           functionBytes=8192, functionTotalBytes=65536, stringBytes=256), 'recipeBudgets')
    targets = recipe.get('targets')
    require(type(targets) is list and 1 <= len(targets) <= 3, 'targetCount')
    ids = set(); layouts = {}
    for target in targets:
        require(type(target) is dict and LABEL.fullmatch(target.get('id', '')) and target['id'] not in ids, 'targetID')
        ids.add(target['id'])
        require(re.fullmatch(r'[A-Za-z0-9]+(?:[.-][A-Za-z0-9]+)+', target.get('bundle', '')), 'bundle')
        require(all(re.fullmatch(r'[0-9]+(?:\.[0-9]+){0,5}', target.get(k, '')) for k in ('version', 'build')), 'version')
        require(target.get('image') == 'PRIMARY' or re.fullmatch(r'Frameworks/[A-Za-z0-9_-]+\.framework/[A-Za-z0-9_-]+', target.get('image', '')), 'imageRelativePath')
        require(target.get('mode') in ('pinned', 'header'), 'targetMode')
        for kind in ('functions', 'pointers', 'indirect', 'ranges'):
            require(type(target.get(kind)) is list and len(target[kind]) <= 32, 'targetActions')
        for kind in ('objcStubs','objcClassrefs'):
            require(type(target.get(kind,[])) is list and len(target.get(kind,[]))<=4,'objcActions')
        labels = [r.get('label', '') for kind in ('functions', 'pointers', 'indirect', 'ranges','objcStubs','objcClassrefs') for r in target.get(kind,[])]
        require(all(LABEL.fullmatch(v) and v != 'header' for v in labels) and len(set(labels)) == len(labels), 'actionLabels')
        if target['mode'] == 'header':
            require(not labels, 'headerOnlyActions'); layouts[target['id']] = None; continue
        header = decode(target.get('headerBase64', ''))
        layout = parse_layout(header, integer(target.get('size')))
        require(layout['uuid'] == target.get('uuid') and layout['header_sha256'] == target.get('headerSHA256'), 'pinnedHeaderIdentity')
        require(len(header) == layout['header_size'], 'exactHeaderExtent')
        layouts[target['id']] = layout
        if 'functionStartsSHA256' in target:
            require(type(target['functionStartsSHA256']) is str and
                    HEX.fullmatch(target['functionStartsSHA256']) and layout['function_starts'] and
                    target['functions'], 'functionStartsPin')
        for r in target.get('objcStubs',[]):
            vm=integer(r.get('vm'));require(any(s['name']=='__objc_stubs' and s['address']<=vm< s['address']+s['size'] for s in layout['sections']),'objcStubSection')
        for r in target.get('objcClassrefs',[]):
            off=integer(r.get('offset'));require(any(s['name']=='__objc_classrefs' and s['offset']<=off and off+8<=s['offset']+s['size'] for s in layout['sections']),'objcClassrefSection')
        choices=target.get('methodChoices',[])
        require(type(choices) is list and len(choices)<=148,'methodChoices')
        seen_choices=set()
        for row in choices:
            key=(row.get('owner'),row.get('selector'),row.get('classMethod'))
            require(key not in seen_choices and LABEL.fullmatch(row.get('owner','')) and re.fullmatch(r'[A-Za-z_][A-Za-z0-9_:]*',row.get('selector','')) and type(row.get('classMethod')) is bool,'methodChoiceIdentity')
            seen_choices.add(key);vm=integer(row.get('vm'));length=integer(row.get('length'),8192)
            require(length>0 and integer(row.get('offset'))==mapped_offset(layout,vm,length) and type(row.get('abi')) is str and 0<len(row['abi'])<=128,'methodChoiceBounds')
            require(any(s['name']=='__text' and s['address']<=vm and vm+length<=s['address']+s['size'] for s in layout['sections']),'methodChoiceSection')
        follows=target.get('followMethods',[])
        require(type(follows) is list and len(follows)<=3,'followCount')
        for follow in follows:
            require(LABEL.fullmatch(follow.get('label','')) and follow.get('classref') in {x['label'] for x in target.get('objcClassrefs',[])} and follow.get('stub') in {x['label'] for x in target.get('objcStubs',[])} and type(follow.get('classMethod')) is bool,'followBinding')
        all_labels = labels + [f['label'] for f in follows]
        require(len(set(all_labels)) == len(all_labels) and not any(a != b and a.startswith(b+'.') for a in all_labels for b in all_labels), 'actionNamespaceCollision')
        for follow in follows:
            if 'dynamicOwner' in follow:
                require(LABEL.fullmatch(follow['dynamicOwner']) and re.fullmatch(r'[A-Za-z_][A-Za-z0-9_:]*', follow.get('selector','')), 'dynamicMethodPin')
                mapped_offset(layout, integer(follow.get('selectorNameVM')), len(follow['selector'])+1)
                require(layout['function_starts'], 'dynamicFunctionTable')
        if target.get('objcClassrefs'):
            require(not layout['chained_fixups'] and 1<=len(target.get('knownRO',[]))<=6,'objcClassRO')
            for ro in target['knownRO']:
                require(integer(ro.get('vm'))%8==0 and LABEL.fullmatch(ro.get('name','')) and HEX.fullmatch(ro.get('sha256','')),'knownROPin')
                mapped_offset(layout,ro['vm'],72)
            require(any(s['name']=='__objc_const' for s in layout['sections']),'objcROSection')
        for r in target['ranges']:
            off, length = integer(r.get('offset')), integer(r.get('length'), 8192)
            require(length > 0 and off + length <= target['size'], 'rangeBounds')
        checks = target.get('metadataChecks', [])
        require(type(checks) is list and len(checks) <= 256, 'metadataCheckCount')
        require(sum(integer(r.get('length'), 8192) for r in checks) <= 65536, 'metadataCheckBudget')
        for r in checks:
            off, length = integer(r.get('offset')), integer(r.get('length'), 8192)
            require(length > 0 and off + length <= target['size'] and HEX.fullmatch(r.get('sha256', '')),
                    'metadataCheckBounds')
        for r in target['pointers']:
            require(not layout['chained_fixups'], 'chainedPointerUnsupported')
            require(integer(r.get('offset')) + 8 <= target['size'], 'pointerBounds')
        for r in target['functions']:
            vm = integer(r.get('vm'))
            require(layout['function_starts'] and any(s['segment'] == '__TEXT' and s['name'] == '__text' and s['address'] <= vm < s['address'] + s['size'] for s in layout['sections']), 'functionSection')
        for r in target['indirect']:
            result = SparseImage(layout, [], layout['uuid']).resolve_indirect(integer(r.get('stubOffset')))
            require(result['state'] == 'missing' and result['reason'] == 'indirectEntry', 'indirectStub')
    return layouts


def declared_labels(target):
    expected = ['header'] + [r['label'] for r in target['ranges']] + [r['label']+'.code' for r in target['functions']]
    if target['functions'] or any('dynamicOwner' in f for f in target.get('followMethods', [])): expected.append('functionStarts')
    expected += [r['label']+suffix for kind, suffixes in [('pointers', ('.slot','.string')), ('indirect', ('.index','.nlist','.string'))] for r in target[kind] for suffix in suffixes]
    expected += [r['label']+suffix for kind,suffixes in [('objcStubs',('.code','.slot','.string')),('objcClassrefs',('.slot','.class','.ro','.name'))] for r in target.get(kind,[]) for suffix in suffixes]
    expected += [r['label']+'.code' for r in target.get('followMethods',[])]
    return expected


def coverage_audit(recipe, receipt_raw):
    """Replay saved input, distinguishing receipt identity, observation and acceptance."""
    if isinstance(receipt_raw, str):
        receipt_raw = receipt_raw.encode('utf-8')
    require(type(receipt_raw) is bytes and len(receipt_raw) <= 32*1024*1024, 'auditReceiptSize')
    consumed = consume(recipe, receipt_raw.decode('utf-8'))
    targets = {target['id']: target for target in recipe['targets']}
    results = {app['id']: app for app in consumed['apps']}
    subjects = []
    for subject, fields in AUDIT_STATIC_LABELS.items():
        expected = dict(zip(('bundle', 'version', 'build'), AUDIT_TARGETS[subject]))
        target = targets.get(subject)
        app = results.get(subject, {})
        recipe_identity = {key: target[key] for key in expected} if target else None
        recipe_matches = recipe_identity == expected
        observed_identity = app.get('identity')
        identity_matches = bool(observed_identity and all(observed_identity[key] == value
                                                          for key, value in expected.items()))
        round_state = app.get('state', 'notAttempted')
        requested_labels = set(declared_labels(target)) if target else set()
        labels = {row['label'] for row in app.get('ranges', [])}
        records = []
        for field, wanted in fields.items():
            found = [label for label in wanted if label in labels]
            requested = bool(wanted) and all(label in requested_labels for label in wanted)
            state, reason = 'notCollected', None
            if not target:
                reason = 'targetNotInRecipe'
            elif not recipe_matches:
                state, reason = 'unsupportedNoStaticSource', 'recipeIdentityMismatch'
            elif not wanted:
                state, reason = 'unsupportedNoStaticSource', 'noMappedStaticEvidence'
            elif not requested:
                reason = 'fieldNotInRecipe'
            elif round_state != 'collectedWithinDeclaredScope':
                reason = 'partialRound' if round_state == 'partial' else 'unstableRound'
            elif identity_matches and len(found) == len(wanted):
                state = 'read'
            else:
                reason = 'missingEvidence'
            records.append(dict(field=field, state=state, reason=reason, requested=requested,
                                observedLabels=found, readLabels=found if state == 'read' else [],
                                missingLabels=[label for label in wanted if label not in labels],
                                contractValidated=False))
        subject_state = 'identityMismatchFailClosed' if target and not recipe_matches else 'coverageOnly'
        reason = ('targetNotInRecipe' if not target else
                  'recipeIdentityMismatch' if not recipe_matches else 'staticReadScopeIncomplete')
        subjects.append(dict(id=subject, bundle=expected['bundle'], expectedVersion=expected['version'],
                             expectedBuild=expected['build'], recipeIdentity=recipe_identity,
                             recipeIdentityMatches=recipe_matches, observedIdentity=observed_identity,
                             identityMatches=identity_matches, receiptState=round_state,
                             state=subject_state, reason=reason, fields=records, contractValidated=False))
    return dict(schemaVersion=AUDIT_SCHEMA_VERSION, kind='cachekeeper.privateTechnicalCoverageAudit',
                recipeSHA256=consumed['recipeSHA256'], receiptSHA256=hashlib.sha256(receipt_raw).hexdigest(),
                subjects=subjects, runtimeABIValidated=False, adapterImplemented=False, contractValidated=False)


def script_for(recipe):
    layouts = validate_recipe(recipe)
    template = (SOURCES / 'private-contract-template.sh').read_text(encoding='utf-8')
    if any(t.get('objcStubs') or t.get('objcClassrefs') for t in recipe['targets']):
        template+='\n'+(SOURCES/'objc-dependencies.sh').read_text(encoding='utf-8')
    # One shell invocation; each app is bounded independently and later apps still run.
    parts = ['#!/usr/bin/env bash', 'set -uo pipefail', 'set +x', 'set +v', 'export LC_ALL=C',
             "printf 'CK_PRIVATE_BEGIN|1|%s\\n' " + shlex.quote(recipe_sha(recipe)), 'failed=0']
    for target in recipe['targets']:
        layout = layouts[target['id']]
        args = [target['id'], target['bundle'], target['version'], target['build'],
                '@main' if target['image'] == 'PRIMARY' else target['image'], target.get('uuid', '-'),
                target.get('headerSHA256', '-'), str(target.get('size', 0)), target['mode']]
        commands = ['ck_app ' + ' '.join(shlex.quote(v) for v in args)]
        if layout:
            for segment in layout['segments']:
                commands.append('ck_segment ' + ' '.join(str(segment[k]) for k in ('vm_address', 'vm_size', 'file_offset', 'file_size')))
            for crypt in layout['encrypted']: commands.append(f"ck_crypt {crypt['offset']} {crypt['length']}")
            for check in target.get('metadataChecks', []):
                commands.append(f"ck_check {check['offset']} {check['length']} {check['sha256']}")
            if target.get('objcStubs'):
                for section_name,command in [('__objc_stubs','ck_objc_stub_region'),('__objc_selrefs','ck_objc_selref_region')]:
                    section=next(s for s in layout['sections'] if s['name']==section_name)
                    commands.append(f"{command} {section['address']} {section['size']}")
            if target.get('objcClassrefs'):
                section=next(s for s in layout['sections'] if s['name']=='__objc_const')
                commands.append(f"ck_objc_ro_region {section['address']} {section['size']}")
            for ro in target.get('knownRO',[]):commands.append(f"ck_known_ro {ro['vm']} {ro['name']} {ro['sha256']}")
            dynamic = any('dynamicOwner' in f for f in target.get('followMethods', []))
            if target['functions'] or dynamic:
                text = next(s for s in layout['segments'] if s['name'] == '__TEXT')
                table = layout['function_starts']
                commands.append(f"ck_layout {text['vm_address']} {text['file_offset']} {text['file_size']} {table['offset']} {table['length']}")
                if 'functionStartsSHA256' in target:
                    commands.append('CK_FUNCTION_SHA=' + shlex.quote(target['functionStartsSHA256']))
                section = next(s for s in layout['sections'] if s['segment']=='__TEXT' and s['name']=='__text')
                commands.append(f"ck_code_section {section['address']} {section['size']}")
                if not dynamic: commands.append('ck_functions ' + shlex.quote(' '.join(f"{r['label']}:{r['vm']}" for r in target['functions'])))
            for r in target['ranges']: commands.append(f"ck_range {r['label']} {r['offset']} {r['length']}")
            for r in target['pointers']: commands.append(f"ck_pointer {r['label']} {r['offset']}")
            for r in target['indirect']:
                entry = SparseImage(layout, [], layout['uuid']).resolve_indirect(r['stubOffset'])['offset']
                st = layout['symtab']
                commands.append(f"ck_indirect {r['label']} {r['stubOffset']} {entry} {st['offset']} {st['count']} {st['string_offset']} {st['string_size']}")
            for r in target.get('objcClassrefs',[]):
                commands.append(f"ck_objc_classref {r['label']} {r['offset']}")
                commands.append('CK_CLASS_'+r['label'].replace('.','_').replace('-','_')+'=$CK_OBJC_OBS_CLASS')
                commands.append('CK_OWNER_'+r['label'].replace('.','_').replace('-','_')+'=$CK_OBJC_OBS_OWNER')
            for r in target.get('objcStubs',[]):
                commands.append(f"ck_objc_stub {r['label']} {r['vm']} 32")
                commands.append('CK_SELECTOR_'+r['label'].replace('.','_').replace('-','_')+'=$CK_OBJC_OBS_SELECTOR')
                commands.append('CK_SELECTOR_VM_'+r['label'].replace('.','_').replace('-','_')+'=$CK_OBJC_OBS_SELECTOR_VM')
            for follow in target.get('followMethods',[]):
                if 'dynamicOwner' in follow:
                    cr=next(r for r in target['objcClassrefs'] if r['label']==follow['classref'])
                    cv='CK_OWNER_'+follow['classref'].replace('.','_').replace('-','_'); sv='CK_SELECTOR_'+follow['stub'].replace('.','_').replace('-','_'); pv='CK_SELECTOR_VM_'+follow['stub'].replace('.','_').replace('-','_')
                    commands.append('if [[ "$'+cv+'" == '+shlex.quote(follow['dynamicOwner'])+' && "$'+sv+'" == '+shlex.quote(follow['selector'])+' && "$'+pv+'" == '+str(follow['selectorNameVM'])+' ]]; then')
                    commands.append('ck_objc_follow '+ ' '.join(shlex.quote(str(v)) for v in (follow['label'], cr['offset'], follow['dynamicOwner'], follow['selectorNameVM'], follow['selector'], int(follow['classMethod']))))
                    commands.append(f"else printf 'GAP|{follow['label']}|dynamic-binding-mismatch\\n'; fi")
                    continue
                cv='CK_CLASS_'+follow['classref'].replace('.','_').replace('-','_');sv='CK_SELECTOR_'+follow['stub'].replace('.','_').replace('-','_')
                commands.append('case "$'+cv+'|$'+sv+'" in')
                for row in target.get('methodChoices',[]):
                    if row['classMethod']!=follow['classMethod']:continue
                    key=row['owner']+'|'+row['selector']
                    commands.append(shlex.quote(key)+f") ck_range {follow['label']}.code {row['offset']} {row['length']} ;; ")
                commands.append(f"*) printf 'GAP|{follow['label']}|no-retained-typed-method\\n' ;; ")
                commands.append('esac')
            if dynamic:
                fixed=' '.join(f"{r['label']}:{r['vm']}" for r in target['functions'])
                commands.append('ck_functions '+shlex.quote(fixed)+'" $CK_OBJC_REQUESTS"')
        for check in target.get('metadataChecks', []):
            commands.append(f"ck_check {check['offset']} {check['length']} {check['sha256']}")
        commands += ['ck_app_end', "printf 'APP_READ|%s|%s\\n' " + shlex.quote(target['id']) + ' "$CK_READ"']
        body = template + '\n' + '\n'.join(commands) + '\n'
        parts += ['timeout --kill-after=2s 180s bash -c ' + shlex.quote(body),
                  'rc=$?', 'if ((rc!=0)); then failed=1; fi', "printf 'APP_EXIT|%s|%s\\n' " + shlex.quote(target['id']) + ' "$rc"']
    parts.append("printf 'CK_PRIVATE_END|bounded-per-app\\n'")
    parts.append('exit "$failed"')
    return '\n'.join(parts) + '\n'


def prepare(output, recipe=None, *, scope=None, archive=None):
    if recipe is None:
        local_recipe = SOURCES / 'private_contract_recipe.json'
        if not local_recipe.is_file():
            raise FileNotFoundError('No local recipe. Supply an existing input with --recipe PATH.')
        recipe = json.loads(local_recipe.read_text(encoding='utf-8'))
    recipe = copy.deepcopy(recipe)
    script = script_for(recipe)
    scope_bytes = Path(scope).read_bytes() if scope is not None else None
    output = Path(output); output.mkdir(parents=True, exist_ok=False)
    files = {'recipe.json': serialized(recipe) + b'\n', 'collect.sh': script.encode('utf-8'),
             'run.sh': (SOURCES/'private-contract-run.sh').read_bytes()}
    files['README.md'] = ("# 有限软件技术字节候选（尚未执行设备）\n\n"
        "此目录由 prepare 生成；不含 SSH、上传、启动、attach 或清理入口。collect.sh 定位固定登记 bundle，只读取指定安装可执行文件。\n"
        "读取包含真实软件技术代码字节。每 APP 镜像读取上限 8 MiB（重复读计费），最多 180 秒另加 2 秒终止宽限；最多三个目标。"
        "Info.plist 限 1 MiB，技术字段与前后哈希另计；安装注册/plutil 内部 I/O 不冒称可精确统计。函数表单次读取并保存原始字节和SHA，"
        "单函数最多 8 KiB、函数合计最多 64 KiB；函数起点表完整技术字节同时保留供桌面独立重放；越界、加密、缺后续边界明确缺口。函数区间不等于完整调用链。\n\n"
        "待具体读取范围确认后，在手机完整目录运行一次 `sh run.sh`；入口固定校验 recipe.json、collect.sh、run.sh 三个运行文件的 SHA256SUMS，保存到唯一 result-* 目录的 receipt.txt、stderr.txt、exit-code.txt。"
        "失败时保留该目录，不要求重复运行。它不另造结果判定，桌面仍复用 `python -B scripts/private_contract_candidate.py consume --recipe recipe.json --receipt result-*/receipt.txt --output result`（使用实际目录名）。"
        "桌面保留原始协议、每块SHA与解析结果；不得将稳定取证误报成已适配或真机ABI通过。\n"
        "本包目标及读取动作以 recipe.json 为准；没有请求的主体不表示已覆盖。未知活对象、数据库、用户缓存内容及清理不在此入口内。\n"
        "README.md 与可选 SCOPE.md 供阅读，归档摘要保留在 manifest.json；说明文件不是运行依赖。\n").encode('utf-8')
    if scope_bytes is not None:
        files['SCOPE.md'] = scope_bytes
    files['SHA256SUMS'] = ''.join(hashlib.sha256(files[name]).hexdigest()+'  '+name+'\n'
                                for name in ('recipe.json', 'collect.sh', 'run.sh')).encode('utf-8')
    manifest = dict(schemaVersion=1, kind='cachekeeper.privateTechnicalCandidateManifest', deviceExecuted=False,
                    recipeSHA256=recipe_sha(recipe), files={})
    for name, data in files.items():
        (output / name).write_bytes(data)
        manifest['files'][name] = dict(bytes=len(data), sha256=hashlib.sha256(data).hexdigest())
    files['manifest.json'] = serialized(manifest) + b'\n'
    (output / 'manifest.json').write_bytes(files['manifest.json'])
    if archive is not None:
        with zipfile.ZipFile(archive, 'x', compression=zipfile.ZIP_DEFLATED) as saved:
            for name, data in sorted(files.items()):
                info = zipfile.ZipInfo('CacheKeeper-PrivateTechnical/' + name)
                info.compress_type = zipfile.ZIP_DEFLATED
                saved.writestr(info, data)
    return manifest


def _range(data):
    require(len(data) == 6 and LABEL.fullmatch(data[1]), 'rangeFrame')
    off, length = int(data[2]), int(data[3]); raw = decode(data[5])
    require(0 <= off and 0 < length <= (8388608 if data[1]=='functionStarts' else 65536) and len(raw) == length and hashlib.sha256(raw).hexdigest() == data[4], 'rangeBytes')
    return dict(label=data[1], offset=off, length=length, sha256=data[4], data=raw)


def _expected_range(target, layout, row, collected, functions):
    label, off, length = row['label'], row['offset'], row['length']
    require(off + length <= layout['file_size'], 'rangeBounds')
    require(not any(off < c['offset'] + c['length'] and c['offset'] < off + length for c in layout['encrypted']), 'encryptedRange')
    if label == 'header': return off == 0 and length == layout['header_size'] and row['sha256'] == layout['header_sha256']
    if label == 'functionStarts':
        table=layout['function_starts']
        return bool((target['functions'] or any('dynamicOwner' in f for f in target.get('followMethods', []))) and table and (off,length)==(table['offset'],table['length']))
    for follow in target.get('followMethods',[]):
        if 'dynamicOwner' in follow and (label == follow['label']+'.code' or label.startswith(follow['label']+'.meta')):
            result = dynamic_method(target, layout, collected, follow)
            if label == follow['label']+'.code':
                f = functions.get(follow['label'])
                return result['state']=='resolved' and f and result['implementationVM']==f['vm'] and (off,length)==(f['offset'],f['length'])
            number = sum(k.startswith(follow['label']+'.meta') for k in collected)
            require(number < 4096 and label == follow['label']+'.meta'+str(number), 'dynamicMetadataOrder')
            if result['state'] != 'missing': return False
            if off != result.get('offset'): return False
            if result['reason'] in ('objcMetaclassName','objcClassName','objcMethodTypes','objcPinnedSelector'):
                return length <= result['length'] and (row['data'].find(b'\0') == length-1 or (length == result['length'] and b'\0' not in row['data']))
            return length == min(8192, result['length'])
        if label!=follow['label']+'.code':continue
        cls=collected.get(follow['classref']+'.name');selector=collected.get(follow['stub']+'.string')
        require(cls and selector,'followDependencyOrder')
        ro=collected.get(follow['classref']+'.ro')
        require(ro and any(mapped_offset(layout,x['vm'],72)==ro['offset'] and x['sha256']==ro['sha256'] and x['name'].encode()+b'\0'==cls['data'] for x in target.get('knownRO',[])),'followClassROBinding')
        matches=[x for x in target['methodChoices'] if x['owner'].encode()+b'\0'==cls['data'] and x['selector'].encode()+b'\0'==selector['data'] and x['classMethod']==follow['classMethod']]
        return len(matches)==1 and (off,length)==(matches[0]['offset'],matches[0]['length'])
    for r in target.get('objcStubs',[]):
        prefix=r['label']
        if label==prefix+'.code':
            return off==mapped_offset(layout,r['vm'],length) and 4<=length<=32 and length%4==0
        if label in (prefix+'.slot',prefix+'.string'):
            code=collected.get(prefix+'.code');require(code is not None,'objcCodeOrder')
            decoded=decode_objc_stub(code['data'],r['vm']);slot=mapped_offset(layout,decoded['selectorVM'],8)
            require(any(s['name']=='__objc_selrefs' and s['offset']<=slot and slot+8<=s['offset']+s['size'] for s in layout['sections']),'objcSelrefSection')
            if label==prefix+'.slot':return (off,length)==(slot,8)
            pointer=collected.get(prefix+'.slot');require(pointer is not None,'objcSelectorOrder')
            return off==mapped_offset(layout,struct.unpack('<Q',pointer['data'])[0],length) and length<=256 and row['data'].find(b'\0')==length-1
    for r in target.get('objcClassrefs',[]):
        prefix=r['label']
        if label==prefix+'.slot':return (off,length)==(r['offset'],8)
        slot=collected.get(prefix+'.slot')
        if label==prefix+'.class':
            require(slot is not None,'objcClassOrder')
            return length==40 and off==mapped_offset(layout,struct.unpack('<Q',slot['data'])[0],40)
        if label in (prefix+'.ro',prefix+'.name'):
            cls=collected.get(prefix+'.class');require(cls is not None,'objcROOrder')
            data=struct.unpack_from('<Q',cls['data'],32)[0]
            rovm=data&~7
            require(data<2**53 and any(s['name']=='__objc_const' and s['address']<=rovm and rovm+72<=s['address']+s['size'] for s in layout['sections']),'objcRawROBinding')
            matches=[v for v in target['knownRO'] if v['vm']==rovm];require(len(matches)<=1,'objcROAmbiguous');ro=matches[0] if matches else None
            if label==prefix+'.ro':return length==72 and off==mapped_offset(layout,rovm,72)
            observed=collected.get(prefix+'.ro');require(observed and (ro is None or observed['sha256']==ro['sha256']),'objcROPinned')
            return off==mapped_offset(layout,struct.unpack_from('<Q',observed['data'],24)[0],length) and length<=128 and row['data'].find(b'\0')==length-1 and (ro is None or row['data']==ro['name'].encode()+b'\0')
    for r in target['ranges']:
        if label == r['label']: return (off, length) == (r['offset'], r['length'])
    for r in target['functions']:
        if label == r['label'] + '.code':
            f = functions.get(r['label'])
            return f and (off, length) == (f['offset'], f['length'])
    for r in target['pointers']:
        if label == r['label'] + '.slot': return (off, length) == (r['offset'], 8)
        if label == r['label'] + '.string':
            slot = collected.get(r['label'] + '.slot'); require(slot is not None, 'pointerOrder')
            ptr = struct.unpack('<Q', slot['data'])[0]
            mapped = [s['file_offset'] + ptr - s['vm_address'] for s in layout['segments'] if s['vm_address'] <= ptr and ptr + length <= s['vm_address'] + s['file_size']]
            return len(mapped) == 1 and off == mapped[0] and length <= 256 and row['data'].find(b'\0') == length-1
    for r in target['indirect']:
        prefix = r['label']; st = layout['symtab']
        entry = SparseImage(layout, [], layout['uuid']).resolve_indirect(r['stubOffset'])['offset']
        if label == prefix + '.index': return (off, length) == (entry, 4)
        if label == prefix + '.nlist':
            index = collected.get(prefix + '.index'); require(index is not None, 'indirectOrder')
            number = struct.unpack('<I', index['data'])[0]
            return number < st['count'] and (off, length) == (st['offset'] + number * 16, 16)
        if label == prefix + '.string':
            nl = collected.get(prefix + '.nlist'); require(nl is not None, 'nlistOrder')
            idx = struct.unpack_from('<I', nl['data'])[0]
            return 0 < idx < st['string_size'] and off == st['string_offset'] + idx and length <= min(256, st['string_size'] - idx) and row['data'].find(b'\0') == length-1
    return False


def dynamic_method(target, layout, rows, follow):
    """Only previously admitted bytes determine the next fixed dependency."""
    cls=rows.get(follow['classref']+'.name'); sel=rows.get(follow['stub']+'.string')
    slot=rows.get(follow['stub']+'.slot')
    if not cls or not sel or not slot:
        return dict(state='unsupported', reason='dynamicBindingMissing')
    if (cls['data'] != follow['dynamicOwner'].encode()+b'\0' or
        sel['data'] != follow['selector'].encode()+b'\0' or
        struct.unpack('<Q',slot['data'])[0] != follow['selectorNameVM']):
        return dict(state='unsupported', reason='dynamicBindingMismatch')
    classref=next(r['offset'] for r in target['objcClassrefs'] if r['label']==follow['classref'])
    sparse=SparseImage(layout, [(r['offset'],r['data']) for r in rows.values()],layout['uuid'])
    return sparse.resolve_objc_method(classref,follow['dynamicOwner'],follow['selector'],follow['classMethod'],follow['selectorNameVM'])


def resolve_retained_methods(target, layout, rows):
    """Explain exact method dependencies using saved bytes only.

    This does not expand a sealed reader, grant additional read scope, or turn
    a partial receipt into collected evidence. New method tables can be supplied
    only as separately identity-validated input, never guessed from old owners.
    """
    sparse = SparseImage(layout, [(row['offset'], row['data']) for row in rows.values()], layout['uuid'])
    classrefs = {row['label']: row['offset'] for row in target.get('objcClassrefs', [])}
    resolved = {}
    for follow in target.get('followMethods', []):
        owner = rows.get(follow['classref']+'.name')
        selector = rows.get(follow['stub']+'.string')
        if not owner or not selector:
            resolved[follow['label']] = dict(state='missing', reason='retainedMethodBindingMissing',
                                              runtimeABIValidated=False, contractValidated=False)
            continue
        result = sparse.resolve_objc_method(classrefs[follow['classref']], owner['data'][:-1].decode('ascii'),
                                             selector['data'][:-1].decode('ascii'), follow['classMethod'], follow.get('selectorNameVM'))
        if 'dynamicOwner' in follow:
            result = dynamic_method(target, layout, rows, follow)
        resolved[follow['label']] = result
    sparse.prepare_function_bounds(tuple(result['implementationVM'] for result in resolved.values()
                                        if result['state'] == 'resolved'))
    for result in resolved.values():
        if result['state'] == 'resolved':
            bounds = sparse.resolve_function_bounds(result['implementationVM'])
            result['functionBounds'] = bounds
            if bounds['state'] == 'resolved':
                if bounds['length'] > 8192:
                    result.update(state='unsupported', reason='methodBodyBudget')
                else:
                    body = sparse._read(bounds['offset'], bounds['length'], 'objcMethodBody')
                    if isinstance(body, bytes):
                        result['bodySHA256'] = hashlib.sha256(body).hexdigest()
                    else:
                        result['bodyEvidence'] = body
            # Metadata resolution never establishes the implementation body or
            # host transaction. Keep both outcomes separately inspectable.
        result['contractValidated'] = False
    return resolved


def consume(recipe, output):
    layouts = validate_recipe(recipe)
    require(type(output) is str and len(output) <= 32*1024*1024, 'receiptSize')
    lines = output.splitlines(); require(lines and lines[0] == 'CK_PRIVATE_BEGIN|1|' + recipe_sha(recipe), 'receiptRecipe')
    apps = []; position = 1; footer = False
    for target in recipe['targets']:
        if position >= len(lines): break
        if lines[position].startswith('APP_EXIT|'+target['id']+'|'):
            require(int(lines[position].split('|')[2]) != 0, 'exitWithoutBegin')
            apps.append(dict(id=target['id'],state='rejectedExecutionFailure',ranges=[],runtimeABIValidated=False));position+=1;continue
        require(lines[position] == 'APP_BEGIN|' + target['id'], 'appBegin'); position += 1
        rows = {}; functions = {}; gaps = []; identity = None; identity_fields = {}; layout = layouts[target['id']]; terminal = None
        function_image = None
        while position < len(lines):
            fields = lines[position].split('|'); position += 1; tag = fields[0]
            if tag == 'APP_EXIT':
                require(len(fields)==3 and fields[1]==target['id'] and 0<int(fields[2])<=255,'exitBeforeEnd')
                terminal='failed';position-=1;break
            if tag == 'APP_END':
                require(len(fields) == 3 and fields[1] == target['id'] and fields[2] in ('stable', 'failed'), 'appEnd')
                terminal = fields[2]; break
            if tag == 'GAP':
                require(len(fields) == 3 and LABEL.fullmatch(fields[1]) and LABEL.fullmatch(fields[2]), 'gapFrame')
                gaps.append(dict(label=fields[1], reason=fields[2])); continue
            if tag == 'IDENTITY_FIELD':
                require(identity is None and len(fields) == 5 and fields[1] in IDENTITY_FIELDS and fields[1] not in identity_fields, 'identityFieldFrame')
                key, state, code, value = fields[1:]; field, pattern = IDENTITY_FIELDS[key]
                require(re.fullmatch(r'0|[1-9][0-9]{0,2}', code) and int(code) <= 255, 'identityFieldExit')
                require((state == 'observed' and code == '0' and pattern.fullmatch(value)) or
                        (state == 'invalidScalar' and code == '0' and value == '-') or
                        (state == 'queryFailed' and code != '0' and value == '-'), 'identityFieldValue')
                identity_fields[key] = dict(state=state, exitCode=int(code), value=value if state == 'observed' else None,
                                           expected=target[field], matchesExpected=state == 'observed' and value == target[field])
            elif tag == 'IDENTITY':
                require(not identity_fields or (set(identity_fields) == set(IDENTITY_FIELDS) and all(f['matchesExpected'] for f in identity_fields.values())), 'identityObservationConflict')
                require(identity is None and len(fields) == 7 and fields[1:4] == [target[k] for k in ('bundle', 'version', 'build')], 'identityFrame')
                identity = dict(bundle=fields[1], version=fields[2], build=fields[3], uuid=fields[4], size=int(fields[5]), headerSHA256=fields[6])
                require(re.fullmatch('[0-9a-f]{32}', identity['uuid']) and HEX.fullmatch(identity['headerSHA256']), 'identityValues')
                if layout: require((identity['uuid'], identity['size'], identity['headerSHA256']) == (layout['uuid'], layout['file_size'], layout['header_sha256']), 'identityMismatch')
            elif tag == 'FUNCTION':
                require(identity and layout and len(fields) == 8 and fields[1] not in functions, 'functionFrame')
                label = fields[1]; vm, off, length, tableoff, tablelen = map(int, fields[2:7]); table = layout['function_starts']
                dynamic_follow=next((f for f in target.get('followMethods',[]) if f['label']==label and 'dynamicOwner' in f),None)
                method=dynamic_method(target,layout,rows,dynamic_follow) if dynamic_follow else {}
                declared = any(r['label'] == label and r['vm'] == vm for r in target['functions']) or (method.get('state')=='resolved' and method.get('implementationVM')==vm)
                require(declared and 0 < length <= 8192 and
                        table and (tableoff, tablelen) == (table['offset'], table['length']) and HEX.fullmatch(fields[7]), 'functionBounds')
                require(any(s['segment'] == '__TEXT' and s['name'] == '__text' and s['address'] <= vm and vm+length <= s['address']+s['size'] and off == s['offset']+vm-s['address'] for s in layout['sections']), 'functionSection')
                table_row=rows.get('functionStarts');require(table_row and table_row['sha256']==fields[7],'functionTableEvidence')
                if function_image is None:
                    function_image = SparseImage(layout, [(table_row['offset'], table_row['data'])], layout['uuid'])
                    function_image.prepare_function_bounds(tuple(r['vm'] for r in target['functions']) + (vm,))
                bounds = function_image.resolve_function_bounds(vm)
                require(bounds['state']=='resolved' and (bounds['offset'],bounds['length'])==(off,length),'functionBoundaryReplay')
                functions[label] = dict(vm=vm, offset=off, length=length, tableSHA256=fields[7], boundarySource='deviceFunctionStartsScan', independentTableReplay=True, fullCallGraph=False)
            elif tag == 'RANGE':
                require(identity, 'rangeBeforeIdentity'); row = _range(fields)
                if layout is None:
                    require(row['label'] == 'header' and row['offset'] == 0, 'headerOnlyRange')
                    layout = parse_layout(row['data'], identity['size'])
                    require(layout['uuid'] == identity['uuid'] and layout['header_sha256'] == identity['headerSHA256'], 'observedHeader')
                require(row['label'] not in rows and _expected_range(target, layout, row, rows, functions), 'unexpectedRange')
                if row['label'] == 'functionStarts' and 'functionStartsSHA256' in target:
                    require(row['sha256'] == target['functionStartsSHA256'], 'functionStartsPinMismatch')
                rows[row['label']] = row
            else: raise ValueError('unexpectedFrame')
        if terminal is None: terminal='failed'
        expected = declared_labels(target)
        missing = [v for v in expected if v not in rows]
        resolved = {}
        if layout and rows:
            sparse = SparseImage(layout, [(r['offset'], r['data']) for r in rows.values()], layout['uuid'])
            resolved.update({r['label']: sparse.resolve_pointer_string(r['offset'], 256) for r in target['pointers']})
            resolved.update({r['label']: sparse.resolve_indirect(r['stubOffset']) for r in target['indirect']})
            for r in target.get('objcStubs',[]):
                if r['label']+'.string' in rows:
                    value=decode_objc_stub(rows[r['label']+'.code']['data'],r['vm'])
                    value.update(state='resolved',selector=rows[r['label']+'.string']['data'][:-1].decode('utf-8'),runtimeABIValidated=False)
                    resolved[r['label']]=value
            for r in target.get('objcClassrefs',[]):
                if r['label']+'.name' in rows:resolved[r['label']]=dict(state='resolved',className=rows[r['label']+'.name']['data'][:-1].decode('ascii'),runtimeABIValidated=False)
        state = 'rejectedIdentityUnstable' if terminal != 'stable' else 'partial' if missing or gaps or any(r['state'] != 'resolved' for r in resolved.values()) else 'collectedWithinDeclaredScope'
        methods = resolve_retained_methods(target, layout, rows) if layout and rows else {}
        apps.append(dict(id=target['id'], state=state, identity=identity, identityFields=identity_fields, ranges=list(rows.values()), functions=functions, resolved=resolved, retainedMethodDependencies=methods, gaps=gaps, missingLabels=missing, runtimeABIValidated=False))
        if terminal=='stable':require(position < len(lines) and lines[position].startswith('APP_READ|'),'missingAppRead')
        if position < len(lines) and lines[position].startswith('APP_READ|'):
            values = lines[position].split('|'); require(len(values) == 3 and values[1] == target['id'] and sum(r['length'] for r in rows.values()) <= int(values[2]) <= 8388608, 'appReadBudget'); position += 1
        if terminal=='stable':require(position < len(lines) and lines[position].startswith('APP_EXIT|'),'missingAppExit')
        if position < len(lines) and lines[position].startswith('APP_EXIT|'):
            values = lines[position].split('|'); require(len(values) == 3 and values[1] == target['id'] and 0 <= int(values[2]) <= 255, 'appExit'); position += 1
            if int(values[2]): apps[-1]['state'] = 'rejectedExecutionFailure'
    if position < len(lines):
        fields = lines[position].split('|'); require(len(fields) == 2 and fields[0] == 'CK_PRIVATE_END' and (fields[1] == 'bounded-per-app' or fields[1].isdigit()), 'receiptEnd')
        position += 1; footer = True
    require(position == len(lines), 'receiptTrailingData')
    require(footer or (apps and apps[-1]['state'].startswith('rejected')), 'missingReceiptEnd')
    for target in recipe['targets'][len(apps):]: apps.append(dict(id=target['id'], state='notAttempted', runtimeABIValidated=False))
    complete = footer and all(a['state'] == 'collectedWithinDeclaredScope' for a in apps)
    return dict(schemaVersion=1, state='collectedWithinDeclaredScope' if complete else 'partial', recipeSHA256=recipe_sha(recipe), runtimeABIValidated=False, adapterImplemented=False, apps=apps)


def save_result(directory, recipe, raw):
    directory = Path(directory); directory.mkdir(parents=True, exist_ok=False)
    (directory/'receipt.txt').write_text(raw, encoding='utf-8', newline='\n')
    try:result=consume(recipe,raw)
    except ValueError as error:
        result=dict(schemaVersion=1,state='rejectedInvalidReceipt',reason=str(error),recipeSHA256=recipe_sha(recipe),runtimeABIValidated=False,apps=[])
    for app in result['apps']:
        for row in app.get('ranges', []):
            data = row.pop('data'); name = row['sha256'] + '.bin'
            if not (directory/name).exists(): (directory/name).write_bytes(data)
            row['file'] = name
    (directory/'result.json').write_bytes(serialized(result)+b'\n')
    return result


def save_coverage_audit(path, recipe, receipt_raw):
    audit = coverage_audit(recipe, receipt_raw)
    Path(path).write_bytes(serialized(audit) + b'\n')
    return audit


def main():
    parser = argparse.ArgumentParser(description=__doc__); sub = parser.add_subparsers(dest='command', required=True)
    prep = sub.add_parser('prepare'); prep.add_argument('--output', type=Path, required=True); prep.add_argument('--recipe', type=Path)
    prep.add_argument('--scope', type=Path); prep.add_argument('--archive', type=Path)
    read = sub.add_parser('consume'); read.add_argument('--recipe', type=Path, required=True); read.add_argument('--receipt', type=Path, required=True); read.add_argument('--output', type=Path, required=True)
    audit = sub.add_parser('audit'); audit.add_argument('--recipe', type=Path, required=True); audit.add_argument('--receipt', type=Path, required=True); audit.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    recipe = json.loads(args.recipe.read_text(encoding='utf-8')) if args.recipe else None
    if args.command == 'prepare':
        try:
            result = prepare(args.output, recipe, scope=args.scope, archive=args.archive)
        except FileNotFoundError as error:
            parser.exit(2, f'{error}\n')
        summary = {k:v for k,v in result.items() if k in ('state','recipeSHA256','deviceExecuted')}
        status = 0
    elif args.command == 'consume':
        result = save_result(args.output, recipe, args.receipt.read_text(encoding='utf-8'))
        summary = {k:v for k,v in result.items() if k in ('state','recipeSHA256','deviceExecuted')}
        status = 0 if result.get('state')=='collectedWithinDeclaredScope' else 2
    else:
        result = save_coverage_audit(args.output, recipe, args.receipt.read_bytes())
        summary = {k:v for k,v in result.items() if k in ('kind','recipeSHA256','receiptSHA256','contractValidated')}
        status = 0
    print(json.dumps(summary, ensure_ascii=False))
    return status


if __name__ == '__main__': raise SystemExit(main())
