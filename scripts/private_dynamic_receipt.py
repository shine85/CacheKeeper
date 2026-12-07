"""重放动态 Mach-O 技术读取账本；不执行镜像，也不推断宿主缓存契约。

新协议显式允许 100000 次来源读取，累计仍限 8 MiB；每次重复读取计费。
这些证据只证明当前文件中的 own-method 与边界，不证明运行时 ABI 或清理安全。
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import stat
import struct

from device_collection_sources.technical_macho import LayoutError, SparseImage, parse_layout
from private_dynamic_profiles import BATCH_TARGETS, LEGACY_PROFILE, PROFILES, get_profile, profile_digest

MAGIC = b'CKDYN01\0'
READ_LIMIT = 100000
BYTE_LIMIT = 8 * 1024 * 1024
FRAME_LIMIT = BYTE_LIMIT + READ_LIMIT * 13 + 16384 + max(
    len(profile['methods']) for profile in PROFILES.values()) * (1024 + 13)
UINT64_MAX = (1 << 64) - 1
DATA_MASK = 0x0000007ffffffff8


def require(condition, reason):
    if not condition:
        raise ValueError(reason)


def _profile(profile_id):
    try:
        return get_profile(profile_id)
    except ValueError as error:
        raise ValueError('profileUnknown') from error


def _method_keys(profile):
    return {(item['owner'], item['selector'], item['classMethod']) for item in profile['methods']}


def _method(payload, profile):
    try:
        text = payload.decode('ascii')
    except UnicodeDecodeError as error:
        raise ValueError('methodASCII') from error
    parts = text.split('|')
    require(len(parts) == 8 and all(parts), 'methodFields')
    owner, selector, is_class, entry, imp, offset, length, abi = parts
    require(is_class in ('0', '1') and
            (owner, selector, is_class == '1') in _method_keys(profile), 'methodScope')
    require(all(re.fullmatch(r'0|[1-9][0-9]{0,19}', value)
                for value in (entry, imp, offset, length)), 'methodInteger')
    values = tuple(map(int, (entry, imp, offset, length)))
    require(all(value <= UINT64_MAX for value in values) and 0 < values[3] <= 8192,
            'methodBounds')
    require(0 < len(abi) <= 127 and all(32 <= ord(char) < 127 for char in abi), 'methodABI')
    return dict(owner=owner, selector=selector, classMethod=is_class == '1',
                methodEntryVM=values[0], implementationVM=values[1], offset=values[2],
                length=values[3], abi=abi)


def parse_receipt(raw, *, profile_id=None):
    """返回每笔完整来源；物理截断保留已读部分，结构伪造和越预算拒绝。"""
    require(type(raw) is bytes and len(raw) <= FRAME_LIMIT, 'receiptSize')
    require(raw.startswith(MAGIC), 'receiptMagic')
    cursor = len(MAGIC)
    ranges, methods, method_keys = [], [], set()
    size = None
    status = None
    total = 0
    framing_gap = None
    profile = _profile(profile_id or LEGACY_PROFILE)
    sealed = False
    records_seen = 0
    while cursor < len(raw):
        require(status is None, 'trailingTerminalData')
        if len(raw) - cursor < 13:
            framing_gap = 'truncatedRecordHeader'
            break
        kind, offset, length = struct.unpack_from('<BQI', raw, cursor)
        cursor += 13
        require(kind in (1, 2, 3, 4, 5), 'recordKind')
        require(size is not None or kind == 4, 'identityMustBeFirst')
        require(profile_id in (None, LEGACY_PROFILE) or sealed or kind in (4, 5),
                'missingProfileRecord')
        if length > len(raw) - cursor:
            framing_gap = 'truncatedRecordPayload'
            break
        payload = raw[cursor:cursor + length]
        cursor += length
        if kind == 5:
            require(records_seen == 1 and not sealed and offset == 0, 'profileRecordOrder')
            require(re.fullmatch(rb'[a-z][a-z0-9-]{0,63}\|[0-9a-f]{64}', payload), 'profileRecord')
            target_id, digest = payload.decode('ascii').split('|')
            require(profile_id is None or target_id == profile_id, 'profileMismatch')
            profile = _profile(target_id)
            require(digest == profile_digest(profile), 'profileDigest')
            sealed = True
        elif kind == 4:
            require(size is None and not ranges and not methods and length == 0 and
                    0 < offset <= (1 << 63) - 1, 'imageIdentityRecord')
            size = offset
        elif kind == 1:
            require(length > 0 and offset <= size and length <= size - offset, 'imageBounds')
            require(len(ranges) < READ_LIMIT, 'readCountBudget')
            total += length
            require(total <= BYTE_LIMIT, 'readByteBudget')
            ranges.append((offset, payload))
        elif kind == 2:
            require(offset == 0 and re.fullmatch(rb'[a-z][a-z0-9-]{0,79}', payload), 'terminalStatus')
            status = payload.decode('ascii')
        else:
            require(offset == 0 and len(methods) < len(profile['methods']), 'methodRecord')
            method = _method(payload, profile)
            key = method['owner'], method['selector'], method['classMethod']
            require(key not in method_keys, 'duplicateMethod')
            method_keys.add(key)
            methods.append(method)
        records_seen += 1
    require(size is not None, 'missingImageIdentity')
    require(profile_id in (None, LEGACY_PROFILE) or sealed, 'missingProfileRecord')
    if status is None and framing_gap is None:
        framing_gap = 'missingTerminalRecord'
    return dict(size=size, ranges=ranges, methods=methods, status=status,
                readCount=len(ranges), readBytes=total, framingGap=framing_gap,
                profile=profile, sealed=sealed)


def _header(ranges):
    # 只组装有覆盖证据的头部，不填充缺失字节。
    covered = bytearray(65536)
    present = bytearray(65536)
    for offset, payload in ranges:
        if offset >= len(covered):
            continue
        extent = min(len(payload), len(covered) - offset)
        for index in range(extent):
            pos = offset + index
            require(not present[pos] or covered[pos] == payload[index], 'headerOverlapConflict')
            covered[pos] = payload[index]
            present[pos] = 1
    require(all(present[:32]), 'missingHeader')
    extent = 32 + struct.unpack_from('<I', covered, 20)[0]
    require(32 <= extent <= 65536, 'headerExtent')
    require(all(present[:extent]), 'missingHeaderCommands')
    return bytes(covered[:extent])


class _ReplayImage(SparseImage):
    """复用唯一 Objective-C 解析器，同时记录 native 固定读取允许区间。"""
    def __init__(self, layout, ranges, profile):
        self.allowed = {(0, 32), (32, layout['header_size'] - 32), (0, layout['header_size'])}
        self.owner_limit = max(len(item['owner']) + 1 for item in profile['methods'])
        super().__init__(layout, ranges, layout['uuid'], range_limit=READ_LIMIT)

    def _section(self, vm, length, names):
        matches = [s for s in self.layout['sections'] if s['name'] in names and
                   not s['zero_fill'] and s['address'] <= vm and
                   vm + length <= s['address'] + s['size']]
        require(len(matches) == 1, 'dependencySection')
        return matches[0]

    def allow_vm(self, vm, length, names):
        section = self._section(vm, length, names)
        offset = section['offset'] + vm - section['address']
        if length:
            self.allowed.add((offset, length))
        return offset

    def _objc_bytes(self, vm, length, reason):
        sections = {'objcClass': ('__objc_data',), 'objcMetaclass': ('__objc_data',),
                    'objcClassRO': ('__objc_const',), 'objcMetaclassRO': ('__objc_const',),
                    'objcMethodListHeader': ('__objc_const', '__objc_methlist'),
                    'objcMethodEntries': ('__objc_const', '__objc_methlist'),
                    'objcSelectorReference': ('__objc_selrefs',)}
        require(reason in sections, 'unexpectedDependency')
        self.allow_vm(vm, length, sections[reason])
        return super()._objc_bytes(vm, length, reason)

    def _objc_string(self, vm, reason, maximum=256):
        if reason in ('objcClassName', 'objcMetaclassName'):
            names, limit = ('__objc_classname',), self.owner_limit
        elif reason in ('objcSelector', 'objcPinnedSelector'):
            names, limit = ('__objc_methname', '__cstring'), 256
        elif reason == 'objcMethodTypes':
            names, limit = ('__objc_methtype', '__cstring'), 128
        else:
            raise ValueError('unexpectedStringDependency')
        section = self._section(vm, 1, names)
        self.allow_vm(vm, min(limit, section['address'] + section['size'] - vm), names)
        return super()._objc_string(vm, reason, min(maximum, limit))


def _bytes(value, reason):
    if isinstance(value, bytes):
        return value
    raise ValueError(reason + ':' + value.get('reason', value.get('state', 'missing')))


def _discover(image, profile):
    sections = [s for s in image.layout['sections'] if s['name'] == '__objc_classlist' and
                not s['zero_fill']]
    require(len(sections) == 1, 'classlistSection')
    section = sections[0]
    require(section['size'] and section['size'] % 8 == 0 and section['address'] % 8 == 0,
            'classlistAlignment')
    image.allowed.add((section['offset'], section['size']))
    table = _bytes(image._read(section['offset'], section['size'], 'classlist'), 'classlist')
    candidates = {item['owner']: [] for item in profile['methods']}
    for (vm,) in struct.iter_unpack('<Q', table):
        require(vm % 8 == 0, 'classAlignment')
        cls = _bytes(image._objc_bytes(vm, 40, 'objcClass'), 'class')
        ro_vm = struct.unpack_from('<Q', cls, 32)[0]
        require(not ro_vm & ~(DATA_MASK | 7), 'classDataFlags')
        ro = _bytes(image._objc_bytes(ro_vm & DATA_MASK, 72, 'objcClassRO'), 'classRO')
        flags = struct.unpack_from('<I', ro)[0]
        require(not flags & 0xe0000001, 'classROFlags')
        name_vm = struct.unpack_from('<Q', ro, 24)[0]
        name_section = image._section(name_vm, 1, ('__objc_classname',))
        length = min(image.owner_limit, name_section['address'] + name_section['size'] - name_vm)
        offset = image.allow_vm(name_vm, length, ('__objc_classname',))
        name = _bytes(image._read(offset, length, 'className'), 'className')
        if b'\0' in name:
            owner = name.split(b'\0', 1)[0].decode('ascii', errors='replace')
            if owner in candidates:
                candidates[owner].append(vm)
    require(all(len(found) <= 1 for found in candidates.values()), 'class-ambiguous')
    return {owner: found[0] for owner, found in candidates.items() if found}, section['size'] // 8


def _verify(parsed, header, layout):
    profile = parsed['profile']
    require(layout['file_type'] == profile['fileType'], 'profileFileType')
    require(layout['architecture'] == 'arm64', 'arm64eUnsupported')
    require(not layout['chained_fixups'] or not layout['chained_fixups']['length'], 'chainedPointerUnsupported')
    image = _ReplayImage(layout, parsed['ranges'], profile)
    class_vms, class_count = _discover(image, profile)
    methods, gaps = [], []
    claims = {(row['owner'], row['selector'], row['classMethod']): row for row in parsed['methods']}
    expected = _method_keys(profile)
    for owner in sorted({key[0] for key in expected} - set(class_vms)):
        gaps.append('class-not-found:' + owner)
    if set(claims) != expected:
        gaps.append('methodClaimsIncomplete')
    # 也解析未取得正文的目标方法；其所属表和选择器读取仍须在封存范围内。
    resolved_methods = {}
    for owner, selector, is_class in sorted(expected):
        if owner not in class_vms:
            continue
        key = owner, selector, is_class
        resolved = image.resolve_objc_method_from_class(class_vms[owner], owner, selector, is_class)
        if resolved['state'] != 'resolved':
            gaps.append('methodResolution:' + owner + ':' + selector + ':' + resolved.get('reason', 'missing'))
            continue
        resolved_methods[key] = resolved
    image.prepare_function_bounds(tuple(row['implementationVM'] for row in resolved_methods.values()))
    for key, resolved in resolved_methods.items():
        owner, selector, _ = key
        table = layout['function_starts']
        require(table is not None and 0 < table['length'] <= 2 * 1024 * 1024, 'functionTableBudget')
        image.allowed.add((table['offset'], table['length']))
        bounds = image.resolve_function_bounds(resolved['implementationVM'])
        boundary_gap = None
        if bounds['state'] != 'resolved':
            boundary_gap = 'functionBoundary:' + bounds.get('reason', 'missing')
        elif not 0 < bounds['length'] <= 8192:
            boundary_gap = 'functionByteBudget'
        if boundary_gap is not None:
            require(key not in claims, boundary_gap)
            gaps.append(boundary_gap + ':' + owner + ':' + selector)
            continue
        image.allowed.add((bounds['offset'], bounds['length']))
        if key not in claims:
            continue
        code = _bytes(image._read(bounds['offset'], bounds['length'], 'methodCode'), 'methodCode')
        actual = {key: resolved[key] for key in ('owner', 'selector', 'classMethod',
                  'methodEntryVM', 'implementationVM', 'abi')}
        actual.update(offset=bounds['offset'], length=bounds['length'])
        require(actual == claims[key], 'methodClaimMismatch')
        methods.append({**actual, 'codeSHA256': hashlib.sha256(code).hexdigest(),
                        'boundarySource': 'nextFunctionStart', 'runtimeABIValidated': False,
                        'contractValidated': False})
    for offset, data in parsed['ranges']:
        require((offset, len(data)) in image.allowed, 'undeclaredSourceRead')
        # SparseImage refuses encrypted bytes when used; also reject unused encrypted records.
        require(not any(offset < item['offset'] + item['length'] and
                        item['offset'] < offset + len(data) for item in layout['encrypted']), 'encryptedSourceRead')
    if not parsed['ranges'] or parsed['ranges'][-1] != (0, header):
        gaps.append('missingFinalHeaderCheck')
    verified = dict(identity=dict(uuid=layout['uuid'], headerSHA256=layout['header_sha256'],
                                 size=layout['file_size'], architecture=layout['architecture']),
                    ownerClassVMs=class_vms, scannedClasses=class_count, methods=methods)
    if len(class_vms) == 1:
        verified['ownerClassVM'] = next(iter(class_vms.values()))
    return verified, gaps


def consume(raw, *, process_exit=None, profile_id=None):
    require(process_exit is None or type(process_exit) is int and -(1 << 31) <= process_exit <= (1 << 32) - 1,
            'processExit')
    parsed = parse_receipt(raw, profile_id=profile_id)
    profile = parsed['profile']
    result = dict(schemaVersion=1, kind='cachekeeper.dynamicPrivateTechnicalReceipt', state='partial',
                  readerStatus=parsed['status'], processExit=process_exit, framingGap=parsed['framingGap'],
                  readCount=parsed['readCount'], readBytes=parsed['readBytes'],
                  budgets=dict(sourceReadCount=READ_LIMIT, executableReadBytes=BYTE_LIMIT,
                               functionBytes=8192, functionCount=len(profile['methods'])),
                  identity=None, methods=[], gaps=[], runtimeABIValidated=False, contractValidated=False,
                  target=dict(id=profile['id'], bundle=profile['bundle'], image=profile['image'],
                              profileDigest=profile_digest(profile), boundByReceipt=parsed['sealed']),
                  receiptSHA256=hashlib.sha256(raw).hexdigest(),
                  ranges=[dict(offset=off, length=len(data), sha256=hashlib.sha256(data).hexdigest())
                          for off, data in parsed['ranges']])
    if parsed['framingGap']:
        result['gaps'].append(parsed['framingGap'])
    if parsed['status'] != 'complete':
        result['gaps'].append('reader:' + (parsed['status'] or 'no-terminal'))
    if process_exit != 0:
        result['gaps'].append('exitUnverified' if process_exit is None else 'processFailed')
    try:
        header = _header(parsed['ranges'])
        layout = parse_layout(header, parsed['size'])
    except (ValueError, LayoutError) as error:
        result['gaps'].append(str(error))
        return result
    result['identity'] = dict(uuid=layout['uuid'], headerSHA256=layout['header_sha256'],
                              size=layout['file_size'], architecture=layout['architecture'])
    try:
        verified, verification_gaps = _verify(parsed, header, layout)
    except (ValueError, LayoutError) as error:
        result['gaps'].append(str(error))
    else:
        result.update(verified)
        result['gaps'].extend(verification_gaps)
        if not result['gaps']:
            result['state'] = 'collectedWithinDeclaredScope'
    return result


def _read_result_file(directory, name, maximum, label, gaps):
    path = directory / name
    try:
        before = path.lstat()
        if not stat.S_ISREG(before.st_mode) or path.is_symlink():
            gaps.append(label + ':notRegularFile')
            return None
        if before.st_size > maximum:
            gaps.append(label + ':sizeLimit')
            return None
        with path.open('rb') as source:
            opened = os.fstat(source.fileno())
            if (before.st_dev, before.st_ino) != (opened.st_dev, opened.st_ino):
                gaps.append(label + ':changed')
                return None
            raw = source.read(maximum + 1)
            after = os.fstat(source.fileno())
        if len(raw) > maximum:
            gaps.append(label + ':sizeLimit')
            return None
        if (opened.st_size, opened.st_mtime_ns, opened.st_ctime_ns) != (
                after.st_size, after.st_mtime_ns, after.st_ctime_ns):
            gaps.append(label + ':changed')
            return None
        return raw
    except FileNotFoundError:
        gaps.append(label + ':missing')
    except OSError as error:
        gaps.append(label + ':readError:' + str(error.errno))
    return None


def _reader_progress(raw, process_exit, reader_exit, receipt_result, gaps):
    if raw is None:
        if process_exit == 137:
            gaps.append('progress:missing')
        return None
    try:
        def unique_object(pairs):
            value = {}
            for key, item in pairs:
                require(key not in value, 'duplicateKey')
                value[key] = item
            return value

        progress = json.loads(raw.decode('ascii'), object_pairs_hook=unique_object)
        keys = {'schemaVersion', 'state', 'phase', 'reason', 'classesScanned',
                'methodsScanned', 'bytesScanned', 'elapsedMs', 'complete'}
        require(type(progress) is dict and set(progress) == keys, 'fields')
        require(type(progress['schemaVersion']) is int and progress['schemaVersion'] == 1,
                'schemaVersion')
        require(progress['state'] in ('running', 'complete', 'partial', 'error'), 'state')
        require(progress['phase'] in ('starting', 'image-open', 'layout', 'classlist',
                                      'methods', 'receipt', 'finished'), 'phase')
        require(type(progress['reason']) is str and
                re.fullmatch(r'[a-z][a-z0-9-]{0,63}', progress['reason']) is not None,
                'reason')
        for key, maximum in (('classesScanned', READ_LIMIT), ('methodsScanned', READ_LIMIT),
                             ('bytesScanned', BYTE_LIMIT), ('elapsedMs', 86_400_000)):
            require(type(progress[key]) is int and 0 <= progress[key] <= maximum, key)
        require(type(progress['complete']) is bool, 'complete')
        state = progress['state']
        if state == 'running':
            require(progress['reason'] == 'running' and not progress['complete'] and
                    progress['phase'] != 'finished' and process_exit not in (None, 0) and
                    reader_exit != 0, 'runningState')
        elif state == 'complete':
            require(progress['reason'] == 'complete' and progress['complete'] and
                    progress['phase'] == 'finished' and reader_exit == 0 and
                    receipt_result is not None and receipt_result['readerStatus'] == 'complete',
                    'completeState')
        elif state == 'partial':
            require(not progress['complete'] and progress['phase'] == 'finished' and
                    reader_exit == 1 and receipt_result is not None and
                    receipt_result['readerStatus'] == progress['reason'], 'partialState')
        else:
            require(not progress['complete'] and progress['phase'] in ('image-open', 'finished') and
                    reader_exit == 2 and (receipt_result is None or
                    receipt_result['readerStatus'] == progress['reason']), 'errorState')
        return progress
    except (UnicodeDecodeError, json.JSONDecodeError, ValueError, TypeError):
        gaps.append('progress:inconsistentWithExit')
        return None


def _execution_record(raw, process_exit, gaps):
    if raw is None:
        return None
    try:
        def unique_object(pairs):
            value = {}
            for key, item in pairs:
                require(key not in value, 'duplicateKey')
                value[key] = item
            return value

        execution = json.loads(raw.decode('ascii'), object_pairs_hook=unique_object)
        require(type(execution) is dict and set(execution) == {
            'schemaVersion', 'readerStarted', 'readerCommandStatus',
            'readerCommandStatusSource', 'supervisor', 'finalExitCode'}, 'fields')
        require(type(execution['schemaVersion']) is int and execution['schemaVersion'] == 1,
                'schemaVersion')
        require(type(execution['readerStarted']) is bool, 'readerStarted')
        require(type(execution['finalExitCode']) is int and
                execution['finalExitCode'] == process_exit, 'finalExitCode')
        supervisor = execution['supervisor']
        require(type(supervisor) is dict and set(supervisor) == {
            'deadlineConfiguredSeconds', 'killGraceConfiguredSeconds'}, 'supervisor')
        require(type(supervisor['deadlineConfiguredSeconds']) is int and
                1 <= supervisor['deadlineConfiguredSeconds'] <= 3600, 'deadline')
        require(type(supervisor['killGraceConfiguredSeconds']) is int and
                0 <= supervisor['killGraceConfiguredSeconds'] <= 60, 'killGrace')
        if execution['readerStarted']:
            if execution['readerCommandStatus'] is None:
                require(execution['readerCommandStatusSource'] == 'not-recorded',
                        'readerCommand')
            else:
                require(execution['readerCommandStatusSource'] in ('timeout-command', 'reader-command') and
                        type(execution['readerCommandStatus']) is int and
                        0 <= execution['readerCommandStatus'] <= 255, 'readerCommand')
        else:
            require(execution['readerCommandStatusSource'] == 'not-started' and
                    execution['readerCommandStatus'] is None, 'readerNotStarted')
        return execution
    except (UnicodeDecodeError, json.JSONDecodeError, ValueError, TypeError):
        gaps.append('execution:invalidOrInconsistent')
        return None


def _installation(raw, profile, *, sealed=False):
    observed = dict(fields={}, before=None, after=None, failures=[], runtimeValidated=False)
    gaps = []
    if raw is None:
        return observed, gaps
    observed['sha256'] = hashlib.sha256(raw).hexdigest()
    expected = ('CFBundleIdentifier', 'CFBundleShortVersionString', 'CFBundleVersion',
                'CFBundleExecutable')
    if sealed:
        expected += ('target-id', 'profile-digest', 'image')
    expected += ('installation-before', 'installation-after')
    seen = set()
    sequence = []
    if not raw.endswith(b'\n'):
        gaps.append('installation:unterminatedLine')
    for line in raw.split(b'\n')[:-1] if raw.endswith(b'\n') else raw.split(b'\n'):
        if not re.fullmatch(rb'[ -~]+\t[ -~]+', line):
            gaps.append('installation:invalidLine')
            continue
        key, value = line.decode('ascii').split('\t')
        if key == 'failure':
            if re.fullmatch(r'[A-Za-z][A-Za-z0-9-]{0,127}', value):
                observed['failures'].append(value)
                gaps.append('installation:failure:' + value)
            else:
                gaps.append('installation:invalidFailure')
            continue
        if key not in expected:
            gaps.append('installation:unknownField')
            continue
        if key in seen:
            gaps.append('installation:duplicateField:' + key)
            continue
        seen.add(key)
        sequence.append(key)
        if observed['failures']:
            gaps.append('installation:dataAfterFailure')
        if key == 'installation-before':
            observed['before'] = value
            valid = value == 'observed'
        elif key == 'installation-after':
            observed['after'] = value
            valid = value == 'stable'
        else:
            observed['fields'][key] = value
            if key == 'CFBundleIdentifier':
                valid = value == profile['bundle']
            elif key == 'target-id':
                valid = value == profile['id']
            elif key == 'profile-digest':
                valid = value == profile_digest(profile)
            elif key == 'image':
                valid = value == profile['image']
            elif key == 'CFBundleExecutable':
                valid = (re.fullmatch(r'[A-Za-z0-9_.-]{1,255}', value) is not None and
                         value not in ('.', '..'))
            else:
                valid = (len(value) <= 128 and
                         re.fullmatch(r'[0-9]+(?:\.[0-9]+)*', value) is not None)
        if not valid:
            gaps.append('installation:invalidValue:' + key)
    if tuple(sequence) != expected:
        gaps.append('installation:incompleteOrUnordered')
    return observed, gaps


def _reader_integrity(directory, gaps, *, reader_exit):
    raw = _read_result_file(directory, 'reader-integrity.tsv', 1024, 'readerIntegrity', gaps)
    if raw is None:
        return None
    expected = ('before-verification', 'after-verification', 'after-chmod', 'after-reader-command')
    allowed = set(expected) | {'after-verification-failure'}
    phases = {}
    try:
        require(not raw or raw.endswith(b'\n'), 'readerIntegrity:unterminatedLine')
        for line in raw.splitlines():
            fields = line.decode('ascii', errors='strict').split('\t')
            require(len(fields) == 3 and fields[0] in allowed and fields[0] not in phases,
                    'readerIntegrity:invalidLine')
            require(re.fullmatch(r'[0-9a-f]{64}|unavailable', fields[1]) is not None,
                    'readerIntegrity:invalidDigest')
            require(re.fullmatch(r'(?:[0-7]{3,4}:[0-9]+|unavailable)', fields[2]) is not None,
                    'readerIntegrity:invalidMode')
            phases[fields[0]] = dict(sha256=None if fields[1] == 'unavailable' else fields[1],
                                     modeAndBytes=None if fields[2] == 'unavailable' else fields[2])
    except (UnicodeDecodeError, ValueError):
        gaps.append('readerIntegrity:invalidEvidence')
        return None
    sequence = tuple(phases)
    if 'before-verification' not in phases:
        gaps.append('readerIntegrity:missingInitial')
    failed = 'after-verification-failure' in phases
    if failed:
        if sequence != ('before-verification', 'after-verification-failure'):
            gaps.append('readerIntegrity:invalidFailureSequence')
        if reader_exit is not None:
            gaps.append('readerIntegrity:readerExitSequenceMismatch')
    else:
        if sequence not in (expected[:2], expected[:3], expected):
            gaps.append('readerIntegrity:invalidSequence')
        snapshot_keys = [key for key in expected if key in phases]
        if len({phases[key]['sha256'] for key in snapshot_keys
                if phases[key]['sha256'] is not None}) > 1:
            gaps.append('readerIntegrity:changedDuringSubject')
        has_reader_exit = reader_exit is not None
        if has_reader_exit != ('after-reader-command' in phases):
            gaps.append('readerIntegrity:readerExitSequenceMismatch')
    if any(value['sha256'] is None or value['modeAndBytes'] is None for value in phases.values()):
        gaps.append('readerIntegrity:unavailable')
    return phases


def _payload_verification(directory, integrity, gaps):
    raw = _read_result_file(directory, 'payload-verification.txt', 4096, 'payloadVerification', gaps)
    if raw is None:
        return None
    try:
        lines = raw.decode('ascii', errors='strict').splitlines()
    except UnicodeDecodeError:
        gaps.append('payloadVerification:invalidOutput')
        return None
    expected_lines = (
        ('run.sh: OK', 'ck-private-reader: OK'),
        ('run.sh: FAILED', 'ck-private-reader: OK'),
        ('run.sh: OK', 'ck-private-reader: FAILED'),
        ('run.sh: FAILED', 'ck-private-reader: FAILED'),
    )
    if len(lines) < 2 or tuple(lines[:2]) not in expected_lines:
        gaps.append('payloadVerification:invalidOutput')
        return None
    statuses = {line.split(': ', 1)[0]: line.endswith('OK') for line in lines[:2]}
    result = dict(runSHAStatus='ok' if statuses['run.sh'] else 'mismatch',
                  readerHashStatus='ok' if statuses['ck-private-reader'] else 'mismatch')
    if not statuses['run.sh'] or not statuses['ck-private-reader']:
        gaps.append('payloadVerification:hashMismatch')
    extra = lines[2:]
    failed_count = sum(not status for status in statuses.values())
    warning = (f"sha256sum: WARNING: {failed_count} computed checksum" +
               ('' if failed_count == 1 else 's') + ' did NOT match')
    if extra not in ([], [warning]) or (extra and failed_count == 0):
        gaps.append('payloadVerification:invalidOutput')
    if integrity is not None:
        after_phase = 'after-verification' if all(statuses.values()) else 'after-verification-failure'
        other_phase = 'after-verification-failure' if all(statuses.values()) else 'after-verification'
        if after_phase not in integrity or other_phase in integrity:
            gaps.append('payloadVerification:phaseMismatch')
        after_hash = integrity.get(after_phase, {}).get('sha256')
        before_hash = integrity.get('before-verification', {}).get('sha256')
        if before_hash is not None and after_hash is not None and before_hash != after_hash:
            gaps.append('payloadVerification:readerHashSnapshotMismatch')
    return result


def _execution_copy(directory, sealed_hash, gaps, *, required=False):
    path = directory / 'execution-integrity.tsv'
    if not path.exists() and not path.is_symlink():
        if required or (directory / 'reader-execution').exists() or (directory / 'reader-execution').is_symlink():
            gaps.append('executionCopy:missing')
        return None
    raw = _read_result_file(directory, path.name, 512, 'executionCopy', gaps)
    if raw is None:
        return None
    try:
        lines = raw.decode('ascii').splitlines()
        require(raw.endswith(b'\n') and len(lines) == 2, 'lines')
        values = []
        for line, phase in zip(lines, ('before-execution', 'after-execution')):
            key, digest = line.split('\t')
            require(key == phase and re.fullmatch(r'[0-9a-f]{64}|unavailable', digest), 'phase')
            values.append(None if digest == 'unavailable' else digest)
    except (UnicodeDecodeError, ValueError):
        gaps.append('executionCopy:invalidEvidence')
        return None
    before, after = values
    if before is None or after is None:
        gaps.append('executionCopy:unavailable')
    if sealed_hash is None or before != sealed_hash:
        gaps.append('executionCopy:sealedHashMismatch')
    binary = _read_result_file(directory, 'reader-execution', 2 * 1024 * 1024, 'executionCopyBinary', gaps)
    if binary is not None and hashlib.sha256(binary).hexdigest() != after:
        gaps.append('executionCopy:outputHashMismatch')
    changed = before is not None and after is not None and before != after
    if changed:
        gaps.append('executionCopy:changedRequiresReview')
    return dict(beforeSHA256=before, afterSHA256=after, changed=changed,
                transformationValidated=False)


def _reader_startup(directory, sealed_hash, gaps, *, required=False):
    startup = directory / 'startup'
    try:
        valid = _real_directory(startup)
    except FileNotFoundError:
        if required:
            gaps.append('startup:missing')
        return None
    except OSError as error:
        gaps.append('startup:readError:' + str(error.errno))
        return None
    if not valid:
        gaps.append('startup:notRealDirectory')
        return None
    raw = _read_result_file(startup, 'exit-code.txt', 64, 'startupExit', gaps)
    code = None
    if raw is not None and re.fullmatch(rb'(?:0|[1-9][0-9]{0,2})\n', raw) and int(raw) <= 255:
        code = int(raw)
    else:
        gaps.append('startup:invalidExit')
    stdout = _read_result_file(startup, 'stdout.txt', 4096, 'startupStdout', gaps)
    stderr = _read_result_file(startup, 'stderr.txt', 4096, 'startupStderr', gaps)
    marker_observed = stdout == b'CK_PRIVATE_READER_SELF_CHECK_V1\n'
    passed = code == 0 and marker_observed and stderr == b''
    if not passed:
        gaps.append('startup:selfCheckFailed')
    copied = _execution_copy(startup, sealed_hash, gaps, required=True)
    if copied is None:
        gaps.append('startup:copyEvidenceMissing')
    return dict(commandExit=code, commandExitSource='timeout-command',
                enteredMain=True if marker_observed else None, selfCheckPassed=passed, executionCopy=copied,
                appImagesRead=False)


def consume_directory(directory, *, profile_id=None):
    """整包审核只采用入口最终退出码，保留安装变化与启动前失败。"""
    directory = Path(directory)
    require(directory.is_dir() and not directory.is_symlink(), 'resultDirectory')
    profile = _profile(profile_id or LEGACY_PROFILE)
    gaps = []
    exit_raw = _read_result_file(directory, 'exit-code.txt', 64, 'finalExit', gaps)
    process_exit = None
    if exit_raw is not None:
        if re.fullmatch(rb'(?:0|[1-9][0-9]{0,2})\n', exit_raw) and int(exit_raw) <= 255:
            process_exit = int(exit_raw)
        else:
            gaps.append('finalExit:invalid')
    installation_raw = _read_result_file(directory, 'installation.tsv', 8192, 'installation', gaps)
    reader_gaps = []
    reader_exit_raw = _read_result_file(directory, 'reader-exit-code.txt', 64, 'readerExit', reader_gaps)
    reader_exit = None
    if reader_exit_raw is not None:
        if re.fullmatch(rb'(?:0|[1-9][0-9]{0,2})\n', reader_exit_raw) and int(reader_exit_raw) <= 255:
            reader_exit = int(reader_exit_raw)
            gaps.extend(reader_gaps)
        else:
            gaps.append('readerExit:invalid')
    elif any(gap != 'readerExit:missing' for gap in reader_gaps):
        gaps.extend(reader_gaps)
    raw = _read_result_file(directory, 'receipt.bin', FRAME_LIMIT, 'receipt', gaps)
    result = None
    if raw is not None:
        try:
            result = consume(raw, process_exit=process_exit, profile_id=profile_id)
        except ValueError as error:
            gaps.append('receipt:invalid:' + str(error))
    if result is None:
        result = dict(schemaVersion=1, kind='cachekeeper.dynamicPrivateTechnicalReceipt',
                      state='partial', readerStatus=None, processExit=process_exit,
                      identity=None, methods=[], ranges=[], readCount=0, readBytes=0,
                      gaps=[], runtimeABIValidated=False, contractValidated=False,
                      target=dict(id=profile['id'], bundle=profile['bundle'], image=profile['image'],
                                  profileDigest=profile_digest(profile), boundByReceipt=False),
                      receiptSHA256=hashlib.sha256(raw).hexdigest() if raw is not None else None)
    profile = _profile(result['target']['id'])
    sealed = result['target']['boundByReceipt'] or profile_id not in (None, LEGACY_PROFILE)
    observed, installation_gaps = _installation(installation_raw, profile, sealed=sealed)
    gaps.extend(installation_gaps)
    progress_gaps = []
    progress_raw = _read_result_file(directory, 'progress.json', 4096, 'progress', progress_gaps)
    if progress_raw is not None or any(gap != 'progress:missing' for gap in progress_gaps):
        gaps.extend(progress_gaps)
    progress = _reader_progress(progress_raw, process_exit, reader_exit, result, gaps)
    result['readerProgress'] = progress
    result['readerExit'] = reader_exit
    execution_gaps = []
    execution_raw = _read_result_file(directory, 'execution.json', 2048, 'execution', execution_gaps)
    execution = _execution_record(execution_raw, process_exit, gaps)
    gaps.extend(execution_gaps)
    reader_artifacts = (
        reader_exit_raw is not None or any(gap != 'readerExit:missing' for gap in reader_gaps) or
        raw is not None or any(gap != 'receipt:missing' for gap in gaps if gap.startswith('receipt:')) or
        progress_raw is not None or any(gap != 'progress:missing' for gap in progress_gaps)
    )
    reader_attempted = reader_artifacts or bool(execution and execution['readerStarted'])
    if execution is not None and execution['readerStarted']:
        if execution['readerCommandStatus'] is None:
            gaps.append('execution:readerCommandStatusMissing')
        if reader_exit is None:
            gaps.append('execution:readerExitMissing' if reader_exit_raw is None else
                        'execution:readerExitInvalid')
        elif (execution['readerCommandStatus'] is not None and
              execution['readerCommandStatus'] != reader_exit):
            execution = None
            gaps.append('execution:readerExitMismatch')
    elif execution is not None:
        if reader_artifacts:
            execution = None
            gaps.append('execution:readerArtifactsBeforeStart')
    result['execution'] = execution
    result['observedInstallation'] = observed
    evidence_gaps = []
    integrity = _reader_integrity(directory, evidence_gaps, reader_exit=reader_exit)
    verification = _payload_verification(directory, integrity, evidence_gaps)
    result['executionCopy'] = _execution_copy(
        directory, (integrity or {}).get('after-verification', {}).get('sha256'), evidence_gaps,
        required=reader_attempted)
    if evidence_gaps:
        gaps.extend('evidence:' + gap for gap in evidence_gaps)
    result['readerIntegrity'] = integrity
    result['payloadVerification'] = verification
    result['gaps'].extend(gaps)
    if result['gaps']:
        result['state'] = 'partial'
    return result


def _batch_index(raw, gaps):
    rows = {}
    if raw is None:
        return rows
    if raw and not raw.endswith(b'\n'):
        gaps.append('index:unterminatedLine')
    lines = raw.split(b'\n')[:-1] if raw.endswith(b'\n') else ([raw] if raw else [])
    seen = set()
    for position, line in enumerate(lines):
        if not re.fullmatch(rb'[a-z][a-z0-9-]{0,63}\t[0-9a-f]{64}\t(?:0|[1-9][0-9]{0,2})', line):
            gaps.append('index:invalidLine')
            continue
        target, digest, status = line.decode('ascii').split('\t')
        if target not in BATCH_TARGETS:
            gaps.append('index:unknownTarget')
            continue
        if target in seen:
            gaps.append('index:duplicateTarget')
            continue
        seen.add(target)
        if position >= len(BATCH_TARGETS) or target != BATCH_TARGETS[position]:
            gaps.append('index:targetOrder')
        if digest != profile_digest(_profile(target)):
            gaps.append('index:profileDigest')
            continue
        if int(status) > 255:
            gaps.append('index:invalidExit')
            continue
        rows[target] = int(status)
    return rows


def _real_directory(path):
    value = path.lstat()
    return (stat.S_ISDIR(value.st_mode) and not stat.S_ISLNK(value.st_mode) and
            not getattr(value, 'st_file_attributes', 0) & getattr(stat, 'FILE_ATTRIBUTE_REPARSE_POINT', 0))


def _empty_batch_target(profile, state, gaps):
    return dict(schemaVersion=1, kind='cachekeeper.dynamicPrivateTechnicalReceipt', state=state,
                target=dict(id=profile['id'], bundle=profile['bundle'], image=profile['image'],
                            profileDigest=profile_digest(profile), boundByReceipt=False),
                processExit=None, readerStatus=None, identity=None, methods=[], ranges=[],
                readCount=0, readBytes=0, gaps=gaps, runtimeABIValidated=False,
                contractValidated=False)


def consume_batch(directory):
    """按固定目标表重放整包；根索引不代替子项回执和入口退出码。"""
    directory = Path(directory)
    require(_real_directory(directory), 'batchDirectory')
    gaps = []
    mode_gaps = []
    mode = _read_result_file(directory, 'mode.txt', 64, 'mode', mode_gaps)
    gaps.extend(gap for gap in mode_gaps if gap != 'mode:missing')
    self_check_only = mode == b'self-check-only-v1\n'
    if mode is not None and not self_check_only:
        gaps.append('mode:invalid')
    raw = _read_result_file(directory, 'index.tsv', 2048, 'index', gaps)
    rows = _batch_index(raw, gaps)
    exit_raw = _read_result_file(directory, 'exit-code.txt', 64, 'finalExit', gaps)
    process_exit = None
    if exit_raw is not None:
        if re.fullmatch(rb'(?:0|1|130|143)\n', exit_raw):
            process_exit = int(exit_raw)
        else:
            gaps.append('finalExit:invalid')
    failures = []
    optional_gaps = []
    installation = _read_result_file(directory, 'installation.tsv', 8192, 'installation', optional_gaps)
    gaps.extend(gap for gap in optional_gaps if gap != 'installation:missing')
    if installation is not None:
        lines = installation.split(b'\n')[:-1] if installation.endswith(b'\n') else []
        if not lines or not installation.endswith(b'\n'):
            gaps.append('installation:invalidBatchFailure')
        for line in lines:
            if not re.fullmatch(rb'failure\t[A-Za-z][A-Za-z0-9-]{0,127}', line):
                gaps.append('installation:invalidBatchFailure')
                continue
            failure = line.decode('ascii').split('\t')[1]
            failures.append(failure)
            gaps.append('installation:failure:' + failure)
    optional_gaps = []
    stderr = _read_result_file(directory, 'stderr.txt', 65536, 'stderr', optional_gaps)
    gaps.extend(gap for gap in optional_gaps if gap != 'stderr:missing')
    evidence_gaps = []
    root_integrity = _reader_integrity(directory, evidence_gaps, reader_exit=None)
    root_verification = _payload_verification(directory, root_integrity, evidence_gaps)
    targets = []
    started = False
    for target in BATCH_TARGETS:
        profile = _profile(target)
        path = directory / target
        try:
            valid_directory = _real_directory(path)
        except FileNotFoundError:
            state = 'partial' if target in rows else 'notAttempted'
            target_gaps = ['target:missingDirectory'] if target in rows else []
            result = _empty_batch_target(profile, state, target_gaps)
        except OSError as error:
            result = _empty_batch_target(profile, 'partial', ['target:readError:' + str(error.errno)])
            started = True
        else:
            started = True
            if not valid_directory:
                result = _empty_batch_target(profile, 'partial', ['target:notRealDirectory'])
            else:
                result = consume_directory(path, profile_id=target)
            if target not in rows:
                result['gaps'].append('index:missingForStartedTarget')
                result['state'] = 'partial'
        if target in rows:
            result['indexedExit'] = rows[target]
            if result['processExit'] != rows[target]:
                result['gaps'].append('index:subjectExitMismatch')
                result['state'] = 'partial'
        targets.append(result)
    startup = _reader_startup(
        directory, (root_integrity or {}).get('after-verification', {}).get('sha256'), evidence_gaps,
        required=bool(rows or started or process_exit == 0))
    gaps.extend('evidence:' + gap for gap in evidence_gaps)
    if startup is not None and not startup['selfCheckPassed'] and (rows or started):
        gaps.append('batch:artifactsAfterStartupFailure')
    if failures and (rows or started):
        gaps.append('batch:artifactsAfterGlobalFailure')
    if self_check_only:
        if rows or started:
            gaps.append('selfCheckOnly:unexpectedTargetEvidence')
        if process_exit == 0 and (failures or startup is None or not startup['selfCheckPassed']):
            gaps.append('selfCheckOnly:exitMismatch')
        elif process_exit == 1 and not failures:
            gaps.append('selfCheckOnly:exitMismatch')
        elif process_exit in (130, 143):
            gaps.append('selfCheckOnly:interrupted')
        state = 'readerSelfCheckPassed' if not gaps and process_exit == 0 else 'partial'
        return dict(schemaVersion=1, kind='cachekeeper.dynamicPrivateTechnicalSelfCheck', state=state,
                    processExit=process_exit, gaps=list(dict.fromkeys(gaps)), targets=targets,
                    failures=failures, readerIntegrity=root_integrity,
                    payloadVerification=root_verification, readerStartup=startup,
                    runtimeABIValidated=False, contractValidated=False)
    all_indexed = len(rows) == len(BATCH_TARGETS)
    all_zero = all_indexed and all(status == 0 for status in rows.values())
    if process_exit == 0 and (not all_zero or failures):
        gaps.append('batch:exitMismatch')
    elif process_exit == 1 and all_zero and not failures:
        gaps.append('batch:exitMismatch')
    elif process_exit in (130, 143):
        gaps.append('batch:interrupted')
    if not all_indexed:
        gaps.append('batch:targetsIncomplete')
    if any(row['state'] != 'collectedWithinDeclaredScope' for row in targets):
        gaps.append('batch:subjectEvidenceIncomplete')
    prior_hash = (root_integrity or {}).get('after-verification', {}).get('sha256')
    for row in targets:
        integrity = row.get('readerIntegrity')
        if not isinstance(integrity, dict):
            continue
        current = integrity.get('before-verification', {}).get('sha256')
        if prior_hash is not None and current is not None and prior_hash != current:
            row['gaps'].append('readerIntegrity:changedSincePreviousTarget')
            row['state'] = 'partial'
            gaps.append('batch:readerChangedBetweenTargets')
        for phase in reversed(tuple(integrity)):
            if integrity[phase]['sha256'] is not None:
                prior_hash = integrity[phase]['sha256']
                break
    state = 'collectedWithinDeclaredScope' if not gaps and process_exit == 0 else 'partial'
    return dict(schemaVersion=1, kind='cachekeeper.dynamicPrivateTechnicalBatch', state=state,
                processExit=process_exit, indexSHA256=hashlib.sha256(raw).hexdigest() if raw is not None else None,
                gaps=list(dict.fromkeys(gaps)), targets=targets, failures=failures,
                readerIntegrity=root_integrity, payloadVerification=root_verification,
                readerStartup=startup,
                stderrEvidence=dict(bytes=len(stderr), sha256=hashlib.sha256(stderr).hexdigest())
                if stderr is not None else None, runtimeABIValidated=False, contractValidated=False)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('receipt', type=Path)
    parser.add_argument('--exit-code', type=int)
    parser.add_argument('--profile-id')
    parser.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    if args.receipt.is_dir():
        if args.exit_code is not None:
            parser.error('目录审核必须使用 exit-code.txt，不能覆盖最终退出码')
        index = args.receipt / 'index.tsv'
        if index.exists() or index.is_symlink():
            if args.profile_id is not None:
                parser.error('批次审核使用封存目标表，不能覆盖单个目标')
            result = consume_batch(args.receipt)
        else:
            result = consume_directory(args.receipt, profile_id=args.profile_id)
    else:
        if args.exit_code is None:
            parser.error('单独审核 receipt.bin 需要真实的 --exit-code')
        gaps = []
        raw = _read_result_file(args.receipt.parent, args.receipt.name, FRAME_LIMIT, 'receipt', gaps)
        if raw is None:
            parser.error(','.join(gaps))
        result = consume(raw, process_exit=args.exit_code, profile_id=args.profile_id)
    with args.output.open('x', encoding='utf-8', newline='\n') as target:
        json.dump(result, target, ensure_ascii=False, indent=2)
        target.write('\n')
    return 0 if result['state'] == 'collectedWithinDeclaredScope' else 1


if __name__ == '__main__':
    raise SystemExit(main())
