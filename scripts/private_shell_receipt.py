"""消费已有 Shell 工具输出的技术字节；不执行镜像，不验证运行时 ABI 或缓存契约。

新文件，无旧版本。完整扫描与目标字节回放分开：全局唯一性依赖扫描器的声明，
桌面只重放固定 catalog 的 classlist 槽、类链、own method、ABI 和正文边界。
"""
import base64
import binascii
import hashlib
import re
import struct

from device_collection_sources.technical_macho import LayoutError, parse_layout
from private_dynamic_profiles import get_profile, profile_digest
from private_dynamic_receipt import _ReplayImage, _bytes, _header, _method, _method_keys, require
from private_shell_reader import SCAN_LIMIT

EXPORT_LIMIT = 8 * 1024 * 1024
BODY_LIMIT = 65536
RANGE_LIMIT = 100000
FRAME_LIMIT = EXPORT_LIMIT * 2 + RANGE_LIMIT * 128
SCAN_NAMES = frozenset(('header', 'functionStarts', '__objc_classname', '__objc_const',
                        '__objc_data', '__objc_classlist', '__objc_methname', '__objc_selrefs'))
DATA_MASK = 0x0000007ffffffff8


def _number(text, reason, maximum=(1 << 63)-1):
    require(re.fullmatch(r'0|[1-9][0-9]{0,19}', text) is not None, reason)
    value = int(text)
    require(value <= maximum, reason)
    return value


def _digest(text, reason, *, optional=False):
    require(optional and text == '-' or re.fullmatch(r'[0-9a-f]{64}', text), reason)
    return None if text == '-' else text


def parse_receipt(raw, *, profile_id):
    require(type(raw) is bytes and 0 < len(raw) <= FRAME_LIMIT, 'receiptSize')
    try:
        lines = raw.decode('ascii').split('\n')
    except UnicodeDecodeError as error:
        raise ValueError('receiptASCII') from error
    framing_gap = None if lines[-1] == '' else 'truncatedLine'
    lines.pop()
    require(lines and len(lines) <= RANGE_LIMIT, 'receiptRecords')
    fields = lines.pop(0).split('|')
    require(len(fields) == 5 and fields[:2] == ['CKSHELL', '1'], 'receiptMagic')
    require(fields[2] == profile_id, 'profileMismatch')
    profile = get_profile(profile_id)
    require(fields[3] == profile_digest(profile), 'profileDigest')
    size = _number(fields[4], 'imageSize')
    require(size > 0, 'imageSize')
    parsed = dict(size=size, profile=profile, ranges=[], owners={}, methods=[], selectors={},
                  selrefs={}, scans=[], status=None, budget=None, gaps=[], framingGap=framing_gap,
                  exportBytes=0, bodyBytes=0)
    owner_names = {row['owner'] for row in profile['methods']}
    selector_names = {row['selector'] for row in profile['methods']}
    method_keys = set()
    for line in lines:
        parts = line.split('|')
        kind = parts[0]
        require(parsed['status'] is None or kind == 'BUDGET' and parsed['budget'] is None,
                'trailingTerminalData')
        if kind in ('RANGE', 'HEX'):
            require(len(parts) == (5 if kind == 'RANGE' else 4), 'rangeFields')
            offset = _number(parts[1], 'rangeOffset')
            length = _number(parts[2], 'rangeLength', EXPORT_LIMIT)
            require(0 < length <= size-offset and offset <= size, 'rangeBounds')
            require(parsed['exportBytes'] + length <= EXPORT_LIMIT, 'exportByteBudget')
            if kind == 'HEX':
                require(len(parts[3]) == length*2, 'hexLength')
                require(re.fullmatch(r'[0-9a-f]+', parts[3]) is not None, 'hexEncoding')
                data = bytes.fromhex(parts[3])
            else:
                require(len(parts[4]) == (length+2)//3*4, 'rangeBase64Length')
                digest = _digest(parts[3], 'rangeDigest')
                try:
                    data = base64.b64decode(parts[4], validate=True)
                except (ValueError, binascii.Error) as error:
                    raise ValueError('rangeBase64') from error
                require(len(data) == length, 'rangeLengthMismatch')
                require(hashlib.sha256(data).hexdigest() == digest, 'rangeDigest')
            parsed['ranges'].append((offset, data))
            parsed['exportBytes'] += length
        elif kind == 'OWNER':
            require(len(parts) == 4 and parts[1] in owner_names, 'ownerScope')
            require(parts[1] not in parsed['owners'], 'duplicateOwner')
            parsed['owners'][parts[1]] = dict(classVM=_number(parts[2], 'ownerVM'),
                                             classlistSlotVM=_number(parts[3], 'ownerSlot'))
        elif kind == 'METHOD':
            method = _method('|'.join(parts[1:]).encode('ascii'), profile)
            key = method['owner'], method['selector'], method['classMethod']
            require(key not in method_keys, 'duplicateMethod')
            method_keys.add(key)
            parsed['bodyBytes'] += method['length']
            require(parsed['bodyBytes'] <= BODY_LIMIT, 'functionTotalByteBudget')
            parsed['methods'].append(method)
        elif kind == 'SELECTOR':
            require(len(parts) == 3 and parts[1] in selector_names, 'selectorScope')
            vm = _number(parts[2], 'selectorVM')
            parsed['selectors'].setdefault(parts[1], set()).add(vm)
            require(sum(map(len, parsed['selectors'].values())) <= RANGE_LIMIT, 'selectorCountBudget')
        elif kind == 'SELREF':
            require(len(parts) == 3, 'selrefFields')
            vm, name_vm = (_number(value, 'selrefVM') for value in parts[1:])
            require(vm not in parsed['selrefs'] or parsed['selrefs'][vm] == name_vm, 'selrefConflict')
            parsed['selrefs'][vm] = name_vm
            require(len(parsed['selrefs']) <= RANGE_LIMIT, 'selrefCountBudget')
        elif kind == 'SCAN':
            require(len(parts) == 6 and parts[1] in SCAN_NAMES, 'scanScope')
            offset, length = (_number(value, 'scanBounds') for value in parts[2:4])
            require(offset <= size and 0 < length <= size-offset, 'scanBounds')
            parsed['scans'].append(dict(name=parts[1], offset=offset, length=length,
                sha256=_digest(parts[4], 'scanDigest', optional=True),
                matchesCount=_number(parts[5], 'scanMatches')))
            require(sum(row['length'] for row in parsed['scans']) <= SCAN_LIMIT, 'scanByteBudget')
        elif kind == 'STATUS':
            require(len(parts) == 2 and re.fullmatch(r'[a-z][a-z0-9-]{0,79}', parts[1]), 'terminalStatus')
            parsed['status'] = parts[1]
        elif kind == 'BUDGET':
            require(len(parts) == 3 and parsed['budget'] is None, 'budgetFields')
            parsed['budget'] = dict(scanBytes=_number(parts[1], 'scanByteBudget', SCAN_LIMIT),
                                   exportBytes=_number(parts[2], 'exportByteBudget', EXPORT_LIMIT))
        elif kind == 'GAP':
            require(len(parts) == 2 and re.fullmatch(r'[a-z][A-Za-z0-9-]{0,159}', parts[1]), 'gapFields')
            parsed['gaps'].append('scanner:' + parts[1])
        else:
            raise ValueError('recordKind')
    return parsed


def _verify_scan_ranges(parsed, layout, image, gaps):
    expected = {(s['name'], s['offset'], s['size']) for s in layout['sections']
                if s['name'] in SCAN_NAMES and not s['zero_fill'] and s['size']}
    expected.add(('header', 0, layout['header_size']))
    table = layout['function_starts']
    if table and table['length']:
        expected.add(('functionStarts', table['offset'], table['length']))
    seen = set()
    for scan in parsed['scans']:
        key = scan['name'], scan['offset'], scan['length']
        require(key in expected, 'scanSectionMismatch')
        require(key not in seen, 'duplicateScan')
        seen.add(key)
        require(not any(scan['offset'] < row['offset']+row['length'] and
                        row['offset'] < scan['offset']+scan['length'] for row in layout['encrypted']),
                'encryptedSourceScan')
        data = image._read(scan['offset'], scan['length'], 'scan')
        if scan['sha256'] is not None and isinstance(data, bytes):
            require(hashlib.sha256(data).hexdigest() == scan['sha256'], 'scanDigestMismatch')
    for name, _, _ in sorted(expected-seen):
        gaps.append('scanMissing:' + name)


def _owner(image, owner, claim):
    vm, slot_vm = claim['classVM'], claim['classlistSlotVM']
    require(vm % 8 == 0 and slot_vm % 8 == 0, 'ownerAlignment')
    slot = image.allow_vm(slot_vm, 8, ('__objc_classlist',))
    pointer = image.resolve_pointer(slot)
    require(pointer['state'] == 'resolved', 'ownerSlot:' + pointer.get('reason', 'missing'))
    require(pointer['value'] == vm, 'ownerSlotMismatch')
    cls = _bytes(image._objc_bytes(vm, 40, 'objcClass'), 'ownerClass')
    ro_vm = struct.unpack_from('<Q', cls, 32)[0]
    require(not ro_vm & ~(DATA_MASK | 7), 'ownerClassDataFlags')
    ro = _bytes(image._objc_bytes(ro_vm & DATA_MASK, 72, 'objcClassRO'), 'ownerClassRO')
    require(not struct.unpack_from('<I', ro)[0] & 0xe0000001, 'ownerClassROFlags')
    name = image._objc_string(struct.unpack_from('<Q', ro, 24)[0], 'objcClassName', 128)
    require(name['state'] == 'resolved' and name['value'] == owner, 'ownerNameMismatch')
    return vm


def _pins(image, parsed, gaps):
    selectors = {}
    refs = {}
    for selector, vms in parsed['selectors'].items():
        for vm in sorted(vms):
            try:
                image._section(vm, 1, ('__objc_methname',))
                result = image._objc_string(vm, 'objcPinnedSelector')
                require(result['state'] == 'resolved' and result['value'] == selector, 'selectorNameMismatch')
            except (ValueError, LayoutError) as error:
                gaps.append('selector:' + selector + ':' + str(error))
            else:
                selectors.setdefault(selector, []).append(vm)
    names = {vm for vms in selectors.values() for vm in vms}
    for vm, name_vm in parsed['selrefs'].items():
        try:
            require(vm % 8 == 0 and name_vm in names, 'selrefSelectorMismatch')
            data = _bytes(image._objc_bytes(vm, 8, 'objcSelectorReference'), 'selref')
            require(struct.unpack('<Q', data)[0] == name_vm, 'selrefPointerMismatch')
        except (ValueError, LayoutError) as error:
            gaps.append('selref:' + str(error))
        else:
            refs.setdefault(name_vm, []).append(vm)
    return selectors, refs


def _allowed_intervals(allowed):
    merged = []
    for start, length in sorted(allowed):
        end = start + length
        if merged and start <= merged[-1][1]:
            merged[-1] = (merged[-1][0], max(merged[-1][1], end))
        else:
            merged.append((start, end))
    return merged


def _within_allowed(offset, length, intervals):
    end = offset + length
    for start, limit in intervals:
        if start > offset:
            break
        if limit >= end:
            return True
    return False


def _verify(parsed, header, layout, result):
    profile = parsed['profile']
    require(layout['file_type'] == profile['fileType'], 'profileFileType')
    require(layout['architecture'] == 'arm64', 'arm64eUnsupported')
    image = _ReplayImage(layout, parsed['ranges'], profile)
    _verify_scan_ranges(parsed, layout, image, result['gaps'])
    owners = {}
    for owner, claim in parsed['owners'].items():
        try:
            owners[owner] = _owner(image, owner, claim)
        except (ValueError, LayoutError) as error:
            result['gaps'].append('owner:' + owner + ':' + str(error))
    result['ownerClassVMs'] = owners
    selectors, refs = _pins(image, parsed, result['gaps'])
    expected = _method_keys(profile)
    claims = {(row['owner'], row['selector'], row['classMethod']): row for row in parsed['methods']}
    for owner in sorted({key[0] for key in expected} - owners.keys()):
        result['gaps'].append('class-not-found:' + owner)
    if set(claims) != expected:
        result['gaps'].append('methodClaimsIncomplete')
    resolved = {}
    for key in sorted(expected):
        owner, selector, is_class = key
        if owner not in owners:
            continue
        try:
            require(selector in selectors, 'selectorNotRetained')
            found = {}
            for vm in selectors[selector]:
                method = image.resolve_objc_method_from_class(owners[owner], owner, selector, is_class,
                    selector_name_vm=vm, selector_reference_vms=refs.get(vm, []))
                if method['state'] == 'resolved':
                    found[method['methodEntryVM']] = method
                elif method.get('reason') not in ('objcPinnedSelectorNotMatched', 'objcOwnMethodUnavailable'):
                    raise ValueError('methodResolution:' + method.get('reason', method['state']))
            require(len(found) == 1, 'methodAmbiguous' if found else 'methodNotFound')
            method = next(iter(found.values()))
            resolved[key] = method
        except (ValueError, LayoutError) as error:
            result['gaps'].append('method:' + owner + ':' + selector + ':' + str(error))
    image.prepare_function_bounds(tuple(method['implementationVM'] for method in resolved.values()))
    for key, method in resolved.items():
        owner, selector, _ = key
        metadata = {name: method[name] for name in ('owner', 'selector', 'classMethod',
                    'methodEntryVM', 'implementationVM', 'abi')}
        boundary = None
        try:
            table = layout['function_starts']
            require(table and 0 < table['length'] <= EXPORT_LIMIT, 'functionTableBudget')
            image.allowed.add((table['offset'], table['length']))
            bounds = image.resolve_function_bounds(method['implementationVM'])
            boundary = bounds
            require(bounds['state'] == 'resolved', 'functionBoundary:' + bounds.get('reason', 'missing'))
            require(0 < bounds['length'] <= 8192, 'functionByteBudget')
            image.allowed.add((bounds['offset'], bounds['length']))
            actual = dict(metadata)
            actual.update(offset=bounds['offset'], length=bounds['length'])
            code = image._read(bounds['offset'], bounds['length'], 'methodCode')
            if key not in claims or not isinstance(code, bytes):
                incomplete = {**actual, 'bodyRetained': isinstance(code, bytes),
                    'scannerClaimPresent': key in claims, 'boundarySource': 'nextFunctionStart',
                    'runtimeABIValidated': False, 'contractValidated': False}
                if not isinstance(code, bytes):
                    incomplete['missingCodeRange'] = {name: code[name] for name in ('offset', 'length')
                                                     if name in code}
                    incomplete['codeState'] = code['state']
                    result['gaps'].append('method:' + owner + ':' + selector + ':methodCode:' + code['reason'])
                else:
                    incomplete['codeSHA256'] = hashlib.sha256(code).hexdigest()
                result['incompleteMethods'].append(incomplete)
                continue
            require(actual == claims[key], 'methodClaimMismatch')
            result['methods'].append({**actual, 'codeSHA256': hashlib.sha256(code).hexdigest(),
                'boundarySource': 'nextFunctionStart', 'runtimeABIValidated': False, 'contractValidated': False})
        except (ValueError, LayoutError) as error:
            result['gaps'].append('method:' + owner + ':' + selector + ':' + str(error))
            if boundary is None or boundary['state'] != 'resolved':
                result['incompleteMethods'].append({**metadata, 'bodyRetained': False,
                    'scannerClaimPresent': key in claims, 'boundaryState':
                    boundary['state'] if boundary else 'unavailable',
                    'boundaryReason': str(error), 'runtimeABIValidated': False, 'contractValidated': False})
    image.allowed.update(image.chained_allowed)
    # Chain proofs can contain tens of thousands of nodes; normalize once per receipt.
    allowed_intervals = _allowed_intervals(image.allowed)
    exported_body_bytes = 0
    text_sections = [row for row in layout['sections'] if row['name'] == '__text' and
                     row['segment'] == '__TEXT' and not row['zero_fill']]
    for offset, data in parsed['ranges']:
        exported_body_bytes += sum(max(0, min(offset+len(data), row['offset']+row['size'])-
                                       max(offset, row['offset'])) for row in text_sections)
        if not _within_allowed(offset, len(data), allowed_intervals):
            result['gaps'].append('undeclaredSourceExport:' + str(offset))
        if any(offset < row['offset']+row['length'] and row['offset'] < offset+len(data)
               for row in layout['encrypted']):
            result['gaps'].append('encryptedSourceExport:' + str(offset))
    if exported_body_bytes > BODY_LIMIT:
        result['gaps'].append('functionTotalByteBudget')
    if len(parsed['ranges']) < 2 or parsed['ranges'][-1] != (0, header):
        result['gaps'].append('missingFinalHeaderCheck')
    initial = []
    for offset, data in parsed['ranges'][:-1]:
        if offset+len(data) > len(header):
            break
        initial.append((offset, data))
    try:
        require(_header(initial) == header, 'initialHeaderMismatch')
    except ValueError:
        result['gaps'].append('missingInitialHeaderCheck')


def consume(raw: bytes, *, process_exit=None, profile_id):
    require(process_exit is None or type(process_exit) is int and -(1 << 31) <= process_exit <= (1 << 32)-1,
            'processExit')
    parsed = parse_receipt(raw, profile_id=profile_id)
    profile = parsed['profile']
    unique_scan_bytes = sum(row['length'] for row in parsed['scans'])
    result = dict(schemaVersion=1, kind='cachekeeper.shellPrivateTechnicalReceipt', state='partial',
        readerStatus=parsed['status'], processExit=process_exit, framingGap=parsed['framingGap'],
        exportBytes=parsed['exportBytes'],
        scanBytes=parsed['budget']['scanBytes'] if parsed['budget'] else None,
        uniqueScannedSectionBytes=unique_scan_bytes,
        identity=None, methods=[], incompleteMethods=[], gaps=list(parsed['gaps']), scans=parsed['scans'],
        ownerUniquenessSource='scannerDeclaredFullSectionScan',
        selectorCoverageSource='scannerDeclaredFullSectionScan',
        runtimeABIValidated=False, contractValidated=False,
        budgets=dict(scanBytes=SCAN_LIMIT, exportBytes=EXPORT_LIMIT, functionBytes=8192,
                     totalFunctionBytes=BODY_LIMIT), declaredBudget=parsed['budget'],
        target=dict(id=profile_id, bundle=profile['bundle'], image=profile['image'],
                    profileDigest=profile_digest(profile), boundByReceipt=True),
        receiptSHA256=hashlib.sha256(raw).hexdigest(),
        ranges=[dict(offset=offset, length=len(data), sha256=hashlib.sha256(data).hexdigest())
                for offset, data in parsed['ranges']])
    if parsed['framingGap']:
        result['gaps'].append(parsed['framingGap'])
    if parsed['status'] != 'complete':
        result['gaps'].append('reader:' + (parsed['status'] or 'no-terminal'))
    if process_exit != 0:
        result['gaps'].append('exitUnverified' if process_exit is None else 'processFailed')
    if parsed['budget'] is None:
        result['gaps'].append('missingBudget')
    elif (parsed['budget']['scanBytes'] < unique_scan_bytes or
          parsed['budget']['exportBytes'] != result['exportBytes']):
        result['gaps'].append('budgetMismatch')
    try:
        header = _header(parsed['ranges'])
        layout = parse_layout(header, parsed['size'])
        result['identity'] = dict(uuid=layout['uuid'], headerSHA256=layout['header_sha256'],
                                 size=layout['file_size'], architecture=layout['architecture'])
        _verify(parsed, header, layout, result)
    except (ValueError, LayoutError) as error:
        result['gaps'].append(str(error))
    if not result['gaps']:
        result['state'] = 'collectedWithinDeclaredScope'
    return result
