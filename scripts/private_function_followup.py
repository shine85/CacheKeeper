"""从封存 Gurd 回执构建固定补读；复用既有解析器、recipe 和 consumer。

仅建立来源与静态字节边界，不建立 owner、运行时 ABI 或缓存事务契约。
新文件，无旧版本可备份。
"""
import base64
import hashlib
import re

from device_collection_sources.technical_macho import SparseImage, parse_layout
import private_contract_candidate as fixed
from private_dynamic_profiles import profile_digest
from private_shell_receipt import parse_receipt, _header


def _sha(raw):
    return hashlib.sha256(raw).hexdigest()


def _installation(raw, profile):
    fixed.require(type(raw) is bytes and 0 < len(raw) <= 4096, 'followupInstallation')
    fields = {}
    for line in raw.decode('ascii').splitlines():
        key, separator, value = line.partition('\t')
        fixed.require(separator and key not in fields, 'followupInstallation')
        fields[key] = value
    wanted = {'CFBundleIdentifier': profile['bundle'], 'target-id': profile['id'],
              'image': profile['image'], 'installation-before': 'observed', 'installation-after': 'stable'}
    fixed.require(all(fields.get(key) == value for key, value in wanted.items()), 'followupInstallation')
    fixed.require(all(re.fullmatch(r'[0-9]+(?:\.[0-9]+){0,5}', fields.get(key, ''))
        for key in ('CFBundleShortVersionString', 'CFBundleVersion')), 'followupInstallation')
    fixed.require('profile-digest' not in fields or fields['profile-digest'] == profile_digest(profile),
                  'followupInstallationProfile')
    return fields['CFBundleShortVersionString'], fields['CFBundleVersion']


def build_plan(raw, *, installation_raw, target_vms, expected_uuid):
    fixed.require(type(target_vms) in (list, tuple) and 0 < len(target_vms) <= 96 and
        all(type(vm) is int and 0 <= vm < 2**53 and vm % 4 == 0 for vm in target_vms) and
        len(set(target_vms)) == len(target_vms), 'followupTargets')
    parsed = parse_receipt(raw, profile_id='gurd-current')
    fixed.require(parsed['status'] == 'complete' and parsed['framingGap'] is None and not parsed['gaps'],
                  'followupSourceIncomplete')
    profile = parsed['profile']
    version, build = _installation(installation_raw, profile)
    header = _header(parsed['ranges'])
    layout = parse_layout(header, parsed['size'])
    fixed.require(layout['uuid'] == expected_uuid, 'followupUUID')
    table = layout['function_starts']
    fixed.require(table is not None, 'followupFunctionStarts')
    image = SparseImage(layout, parsed['ranges'], expected_uuid)
    table_raw = image._read(table['offset'], table['length'], 'functionStarts')
    fixed.require(isinstance(table_raw, bytes), 'followupFunctionStarts')
    ordered = sorted(target_vms)
    image.prepare_function_bounds(ordered)
    source = dict(receiptSHA256=_sha(raw), installationSHA256=_sha(installation_raw),
        profileSHA256=profile_digest(profile), headerSHA256=layout['header_sha256'],
        functionStartsSHA256=_sha(table_raw), uuid=expected_uuid, size=layout['file_size'],
        version=version, build=build)
    retained, unresolved, missing = [], [], []
    for vm in ordered:
        bound = image.resolve_function_bounds(vm)
        if bound['state'] != 'resolved':
            unresolved.append(dict(vm=vm, reason=bound['reason']))
            continue
        if bound['length'] > 8192:
            unresolved.append(dict(vm=vm, reason='functionBodyBudget'))
            continue
        row = dict(vm=vm, offset=bound['offset'], length=bound['length'])
        body = image._read(row['offset'], row['length'], 'body')
        if isinstance(body, bytes):
            retained.append(row | dict(sha256=_sha(body), source='retainedSourceReceipt'))
        else:
            missing.append(row)
    batches = []
    for row in missing:
        if not batches or len(batches[-1]) == 32 or sum(r['length'] for r in batches[-1]) + row['length'] > 65536:
            batches.append([])
        batches[-1].append(row)
    fixed.require(len(batches) <= 3, 'followupTargetBudget')
    targets = []
    for index, batch in enumerate(batches):
        targets.append(dict(id=f'gurd-followup-{index}', bundle=profile['bundle'], image=profile['image'],
            mode='pinned', version=version, build=build, uuid=expected_uuid, size=layout['file_size'],
            headerSHA256=layout['header_sha256'], headerBase64=base64.b64encode(header).decode('ascii'),
            functionStartsSHA256=source['functionStartsSHA256'],
            sourceBinding=source, functions=[dict(label=f'callee.{ordered.index(row["vm"])}', vm=row['vm']) for row in batch],
            pointers=[], indirect=[], ranges=[]))
    recipe = None
    if targets:
        recipe = dict(schemaVersion=1, kind='cachekeeper.privateTechnicalCandidate', targets=targets,
            budgets=dict(executableReadBytes=8388608, appSeconds=180, totalSeconds=600,
                         functionBytes=8192, functionTotalBytes=65536, stringBytes=256))
        fixed.validate_recipe(recipe)
    return dict(schemaVersion=1, kind='cachekeeper.savedFunctionFollowupPlan', source=source,
        targetVMs=ordered, retainedBodies=retained, requestedBodies=missing, unresolvedTargets=unresolved,
        recipe=recipe, runtimeABIValidated=False, contractValidated=False)


def consume_plan(raw, plan, receipt, *, process_exit, installation_raw, expected_target_vms):
    fixed.require(type(plan) is dict and type(process_exit) is int and 0 <= process_exit <= 255,
                  'followupInput')
    source = plan.get('source', {})
    expected = build_plan(raw, installation_raw=installation_raw, target_vms=expected_target_vms,
                          expected_uuid=source.get('uuid'))
    fixed.require(plan == expected, 'followupPlanMismatch')
    bodies = list(plan['retainedBodies'])
    gaps = [dict(row) for row in plan['unresolvedTargets']]
    state = 'collectedWithinDeclaredFollowupScope'
    recipe = plan['recipe']
    if recipe is None:
        fixed.require(receipt in ('', None) and process_exit == 0, 'followupUnexpectedReceipt')
    else:
        consumed = fixed.consume(recipe, receipt)
        if process_exit != 0 or consumed['state'] != 'collectedWithinDeclaredScope':
            state = 'partial'; gaps.append(dict(reason='followupIncomplete'))
        else:
            wanted = {row['vm']: row for row in plan['requestedBodies']}
            for app in consumed['apps']:
                rows = {row['label']: row for row in app['ranges']}
                table = rows['functionStarts']
                fixed.require(table['sha256'] == source['functionStartsSHA256'], 'followupFunctionStartsMismatch')
                for label, boundary in app['functions'].items():
                    row = rows[label + '.code']; original = wanted[boundary['vm']]
                    fixed.require((row['offset'], row['length']) == (original['offset'], original['length']),
                                  'followupBoundaryMismatch')
                    bodies.append(original | dict(sha256=row['sha256'], source='fixedReaderReceipt'))
    if gaps:
        state = 'partial'
    return dict(schemaVersion=1, kind='cachekeeper.savedFunctionFollowupReceipt', state=state,
        source=source, recipeSHA256=fixed.recipe_sha(recipe) if recipe else None,
        receiptSHA256=_sha(receipt.encode('utf-8')) if receipt else None,
        processExit=process_exit, bodies=sorted(bodies, key=lambda row: row['vm']), gaps=gaps,
        runtimeExecuted=False, runtimeABIValidated=False, contractValidated=False)
