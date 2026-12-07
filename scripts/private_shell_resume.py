"""Resume exact missing catalog bodies through the existing fixed-range reader.

New file. The saved receipt is immutable evidence; a separate resumed result
retains its failure state and never fabricates scanner claims or device ABI.
"""
import base64
import hashlib
import re

from device_collection_sources.technical_macho import SparseImage, parse_layout
import private_contract_candidate as fixed
from private_shell_receipt import consume, parse_receipt, _header, _ReplayImage, require


def installation_identity(raw):
    require(type(raw) is bytes and 0 < len(raw) <= 4096, 'resumeInstallation')
    fields = {}
    for line in raw.decode('ascii').splitlines():
        key, separator, value = line.partition('\t')
        require(separator and key not in fields, 'resumeInstallation')
        fields[key] = value
    require(fields.get('CFBundleIdentifier') == 'com.tencent.mqq' and
            fields.get('installation-before') == 'observed' and fields.get('installation-after') == 'stable',
            'resumeInstallation')
    require(all(re.fullmatch(r'[0-9]+(?:\.[0-9]+){0,5}', fields.get(key, '')) for key in
                ('CFBundleShortVersionString', 'CFBundleVersion')), 'resumeInstallation')
    return fields['CFBundleShortVersionString'], fields['CFBundleVersion']


def build_recipe(raw, *, installation_raw):
    version, build = installation_identity(installation_raw)
    parsed = parse_receipt(raw, profile_id='qq-current')
    recovered = consume(raw, process_exit=1, profile_id='qq-current')
    methods = recovered['incompleteMethods']
    require(len(methods) == len(parsed['profile']['methods']) and not recovered['methods'], 'resumeCoverage')
    require(all(not row['bodyRetained'] and row.get('missingCodeRange') ==
                {'offset': row['offset'], 'length': row['length']} for row in methods), 'resumeMissingBodies')
    require(sum(row['length'] for row in methods) <= 65536, 'resumeBodyBudget')
    header = _header(parsed['ranges'])
    layout = parse_layout(header, parsed['size'])
    sparse = _ReplayImage(layout, parsed['ranges'], parsed['profile'])
    starts = layout['function_starts']
    checks = []
    for offset, data in sparse._ranges:
        if offset == 0 or offset == starts['offset']:
            continue
        require(len(data) <= 8192 and any(section['name'].startswith('__objc_') or section['name'] == '__cstring'
                for section in layout['sections'] if section['offset'] <= offset and
                offset + len(data) <= section['offset'] + section['size']), 'resumeMetadataScope')
        checks.append(dict(offset=offset, length=len(data), sha256=hashlib.sha256(data).hexdigest()))
    target = dict(id='qq-current', bundle=parsed['profile']['bundle'], image='PRIMARY', mode='pinned',
        version=version, build=build, uuid=layout['uuid'], size=layout['file_size'],
        headerSHA256=layout['header_sha256'], headerBase64=base64.b64encode(header).decode('ascii'),
        functions=[], pointers=[], indirect=[], metadataChecks=checks,
        ranges=[dict(label=f'method.{index}', offset=row['offset'], length=row['length'])
                for index, row in enumerate(methods)],
        sourceReceiptSHA256=hashlib.sha256(raw).hexdigest(),
        sourceInstallationSHA256=hashlib.sha256(installation_raw).hexdigest())
    recipe = dict(schemaVersion=1, kind='cachekeeper.privateTechnicalCandidate', targets=[target],
        budgets=dict(executableReadBytes=8388608, appSeconds=180, totalSeconds=600,
                     functionBytes=8192, functionTotalBytes=65536, stringBytes=256))
    fixed.validate_recipe(recipe)
    return recipe


def build_script(recipe):
    """Adapt only the output location to the shared subject supervisor."""
    fixed.validate_recipe(recipe)
    require(len(recipe['targets']) == 1 and recipe['targets'][0]['id'] == 'qq-current', 'resumeTarget')
    wrapper = '#!/usr/bin/env bash\nset -euo pipefail\n[[ $# == 3 && $3 == qq-current && -d $2 && ! -e $2/receipt.txt ]] || exit 2\n'
    return wrapper + "exec > \"$2/receipt.txt\"\n" + fixed.script_for(recipe)


def consume_resume(baseline_raw, recipe, receipt, *, process_exit, installation_raw):
    require(type(process_exit) is int, 'processExit')
    require(type(recipe) is dict and len(recipe.get('targets', [])) == 1, 'resumeRecipeMismatch')
    target = recipe['targets'][0]
    expected = build_recipe(baseline_raw, installation_raw=installation_raw)
    require(recipe == expected, 'resumeRecipeMismatch')
    baseline = consume(baseline_raw, process_exit=1, profile_id='qq-current')
    collected = fixed.consume(recipe, receipt)
    result = dict(schemaVersion=1, kind='cachekeeper.shellPrivateTechnicalResume', state='partial',
        sourceReceiptSHA256=hashlib.sha256(baseline_raw).hexdigest(),
        resumeReceiptSHA256=hashlib.sha256(receipt.encode('utf-8')).hexdigest(),
        baselineState=baseline['state'], baselineReaderStatus=baseline['readerStatus'],
        resumeState=collected['state'], processExit=process_exit, methods=[],
        runtimeABIValidated=False, contractValidated=False, gaps=[])
    if process_exit != 0 or collected['state'] != 'collectedWithinDeclaredScope':
        result['gaps'].append('resumeIncomplete')
        return result
    rows = {row['label']: row for row in collected['apps'][0]['ranges']}
    for index, method in enumerate(baseline['incompleteMethods']):
        row = rows[f'method.{index}']
        result['methods'].append({name: method[name] for name in
            ('owner', 'selector', 'classMethod', 'methodEntryVM', 'implementationVM', 'abi', 'offset', 'length')} |
            dict(codeSHA256=row['sha256'], bodyRetained=True, boundarySource='savedFunctionStarts',
                 metadataStability='beforeAndAfterDigestChecks', runtimeABIValidated=False, contractValidated=False))
    result['state'] = 'collectedWithinDeclaredResumeScope'
    return result
