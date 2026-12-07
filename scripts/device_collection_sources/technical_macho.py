"""Pure-byte Mach-O technical parsing. No paths, IO, execution, or runtime ABI claims.

New file; no prior version. parse_layout raises LayoutError for malformed input.
Resolvers return state=resolved/missing/unsupported/invalid; missing ranges are
exact requested file offsets, never inferred contents. Raw VM pointers and
proven PTR_64/PTR_64_OFFSET rebase chain members are supported; binds are not.
"""
from copy import deepcopy
from bisect import bisect_right
import hashlib
import re
import struct

HEADER_LIMIT = 65536
STRING_LIMIT = 4096
RANGE_LIMIT = 4096
RAW_LIMIT = 16 * 1024 * 1024
FUNCTION_STARTS_LIMIT = 8 * 1024 * 1024
UINT64_MAX = (1 << 64) - 1


class LayoutError(ValueError):
    pass


def _require(value, reason):
    if not value:
        raise LayoutError(reason)


def _integer(value):
    return type(value) is int and 0 <= value <= UINT64_MAX


def _bounds(offset, length, limit, reason):
    _require(_integer(offset) and _integer(length) and offset <= limit and length <= limit - offset, reason)


def _name(raw):
    value, separator, tail = raw.partition(b'\0')
    _require(not separator or not tail.strip(b'\0'), 'invalidFixedName')
    try:
        name = value.decode('ascii')
    except UnicodeDecodeError as error:
        raise LayoutError('invalidFixedName') from error
    _require(name and all(32 <= ord(char) < 127 for char in name), 'invalidFixedName')
    return name


def _overlaps(offset, length, other_offset, other_length):
    return bool(length and other_length and offset < other_offset + other_length and other_offset < offset + length)


def parse_layout(header: bytes, file_size: int) -> dict:
    """Parse one little-endian thin ARM64/arm64e header, not a FAT container.

    Extra retained header bytes are allowed but are neither interpreted nor
    included in header_sha256. file_size must be supplied by the caller; no stat
    is performed. Unknown UUID values can be observed, but UUID must be unique.
    """
    _require(type(header) is bytes and len(header) >= 32, 'truncatedHeader')
    _require(_integer(file_size) and file_size >= 32, 'invalidFileSize')
    magic, cpu, subtype, kind, count, size, flags, reserved = struct.unpack_from('<8I', header)
    _require(magic == 0xfeedfacf and cpu == 0x100000c and subtype & 0xffffff in (0, 2), 'unsupportedArchitecture')
    extent = 32 + size
    _require(32 <= extent <= HEADER_LIMIT and extent <= len(header) and extent <= file_size and count <= size // 8,
             'invalidOrTruncatedHeaderExtent')
    segments, sections, encrypted = [], [], []
    uuid = None; tables = {}; position = 32
    for _ in range(count):
        _require(position + 8 <= extent, 'truncatedLoadCommand')
        command, length = struct.unpack_from('<II', header, position)
        _require(length >= 8 and length % 8 == 0 and length <= extent - position, 'invalidLoadCommandBounds')
        data = header[position:position + length]
        if command == 0x1b:
            _require(length == 24 and uuid is None, 'duplicateOrInvalid_uuid')
            uuid = data[8:24].hex()
            _require(uuid != '0' * 32, 'invalid_uuid')
        elif command == 0x19:
            _require(length >= 72, 'shortSegment')
            name = _name(data[8:24])
            vm, vm_size, offset, file_length, maxprot, initprot, nsects, segflags = struct.unpack_from('<QQQQiiII', data, 24)
            _require(nsects <= 4096 and length == 72 + nsects * 80, 'invalidSectionCount')
            _bounds(vm, vm_size, UINT64_MAX, 'segmentVMBounds')
            _bounds(offset, file_length, file_size, 'segmentFile_bounds')
            _require(file_length <= vm_size, 'segmentFileExceedsVM')
            _require(not any(_overlaps(vm, vm_size, old['vm_address'], old['vm_size']) or
                             _overlaps(offset, file_length, old['file_offset'], old['file_size']) for old in segments),
                     'overlappingSegments')
            segment = {'name': name, 'vm_address': vm, 'vm_size': vm_size, 'file_offset': offset,
                       'file_size': file_length, 'maxprot': maxprot, 'initprot': initprot, 'flags': segflags}
            segments.append(segment)
            for index in range(nsects):
                start = 72 + index * 80
                secname, declared = _name(data[start:start + 16]), _name(data[start + 16:start + 32])
                address, secsize, secoff, align, reloff, nreloc, secflags, r1, r2, r3 = struct.unpack_from('<QQ8I', data, start + 32)
                _require(declared == name and align <= 31, 'sectionSegmentMismatch')
                _bounds(address, secsize, vm + vm_size, 'sectionVMBounds')
                _require(address >= vm, 'sectionBeforeSegment')
                zero_fill = secflags & 0xff in (1, 12, 18)
                if not zero_fill:
                    _bounds(secoff, secsize, offset + file_length, 'sectionFile_bounds')
                    _require(secoff >= offset and address - vm == secoff - offset, 'sectionMappingMismatch')
                _bounds(reloff, nreloc * 8, file_size, 'sectionRelocationBounds')
                _require(not any(old['segment'] == name and _overlaps(address, secsize, old['address'], old['size']) for old in sections),
                         'overlappingSections')
                if secflags & 0xff == 8:
                    _require(not zero_fill and r2 > 0 and secsize % r2 == 0, 'invalidStubSectionStride')
                sections.append({'segment': name, 'name': secname, 'address': address, 'size': secsize,
                                 'offset': secoff, 'flags': secflags, 'reserved1': r1, 'reserved2': r2,
                                 'zero_fill': zero_fill})
        elif command in (0x21, 0x2c):
            _require('encryption' not in tables and length == 24, 'duplicateOrInvalidEncryptionCommand')
            offset, length_crypt, cryptid = struct.unpack_from('<III', data, 8)
            _bounds(offset, length_crypt, file_size, 'encryptionBounds')
            tables['encryption'] = {'offset': offset, 'length': length_crypt, 'cryptid': cryptid}
            if cryptid and length_crypt:
                encrypted.append({'offset': offset, 'length': length_crypt, 'cryptid': cryptid})
        elif command == 2:
            _require('symtab' not in tables and length == 24, 'duplicateOrInvalidSymtab')
            offset, nsyms, stroff, strsize = struct.unpack_from('<4I', data, 8)
            _bounds(offset, nsyms * 16, file_size, 'symtabBounds')
            _bounds(stroff, strsize, file_size, 'stringTableBounds')
            tables['symtab'] = {'offset': offset, 'count': nsyms, 'string_offset': stroff, 'string_size': strsize}
        elif command == 0xb:
            _require('dysymtab' not in tables and length == 80, 'duplicateOrInvalidDysymtab')
            values = struct.unpack_from('<18I', data, 8)
            for index, width in ((6, 8), (8, 56), (10, 4), (12, 4), (14, 8), (16, 8)):
                _bounds(values[index], values[index + 1] * width, file_size, 'dysymtabBounds')
            tables['dysymtab'] = {'indirect_offset': values[12], 'indirect_count': values[13],
                                 'local_index': values[0], 'local_count': values[1],
                                 'external_index': values[2], 'external_count': values[3],
                                 'undefined_index': values[4], 'undefined_count': values[5]}
        elif command in (0x26, 0x80000034):
            key = 'function_starts' if command == 0x26 else 'chained_fixups'
            _require(key not in tables and length == 16, 'duplicateOrInvalidLinkeditCommand')
            offset, length_data = struct.unpack_from('<II', data, 8)
            _bounds(offset, length_data, file_size, 'linkeditBounds')
            tables[key] = {'offset': offset, 'length': length_data}
        position += length
    _require(position == extent and uuid is not None, 'missing_uuidOrCommandExtent')
    _require(segments, 'missingSegments')
    if 'dysymtab' in tables:
        _require('symtab' in tables, 'dysymtabWithoutSymtab')
        dynamic, symbols = tables['dysymtab'], tables['symtab']
        for prefix in ('local', 'external', 'undefined'):
            _bounds(dynamic[prefix + '_index'], dynamic[prefix + '_count'], symbols['count'], 'symbolPartitionBounds')
        for section in sections:
            if section['flags'] & 0xff == 8:
                _bounds(section['reserved1'], section['size'] // section['reserved2'], dynamic['indirect_count'], 'stubIndirectBounds')
    return {'schemaVersion': 1, 'state': 'parsed', 'uuid': uuid, 'cpu_type': cpu, 'cpu_subtype': subtype,
            'architecture': 'arm64e' if subtype & 0xffffff == 2 else 'arm64', 'file_type': kind,
            'file_size': file_size, 'header_size': extent, 'header_sha256': hashlib.sha256(header[:extent]).hexdigest(),
            'segments': segments, 'sections': sections, 'encrypted': encrypted,
            'symtab': tables.get('symtab'), 'dysymtab': tables.get('dysymtab'),
            'function_starts': tables.get('function_starts'), 'chained_fixups': tables.get('chained_fixups'),
            'runtimeABIValidated': False}


def _result(state, reason, **fields):
    return {'state': state, 'reason': reason, 'runtimeABIValidated': False, **fields}


def parse_function_starts(data: bytes, layout: dict, *, target_vms=None) -> dict:
    """Decode bounded ULEB deltas relative to __TEXT; no guessed final extent.

    LC_FUNCTION_STARTS gives function-entry boundaries, not a complete call graph
    or a proof that all instructions in one interval belong to that function.
    """
    _require(type(data) is bytes and 0 < len(data) <= FUNCTION_STARTS_LIMIT, 'functionStartsBudget')
    texts = [segment for segment in layout['segments'] if segment['name'] == '__TEXT']
    _require(len(texts) == 1, 'functionStartsTextUnavailable')
    if target_vms is not None:
        _require(type(target_vms) in (list, tuple, set, frozenset) and len(target_vms) <= 100000 and
                 all(_integer(vm) for vm in target_vms), 'invalidFunctionTargets')
        target_vms = frozenset(target_vms)
    text = texts[0]; address = text['vm_address']; starts = []; cursor = 0; terminated = False
    count = 0; terminator_offset = None; keep_successor = False
    while cursor < len(data):
        value = 0; shift = 0; first = cursor
        while True:
            _require(cursor < len(data), 'truncatedULEB')
            byte = data[cursor]; cursor += 1
            _require(shift < 64 and (shift < 63 or byte & 0x7f <= 1), 'ulebOverflow')
            value |= (byte & 0x7f) << shift
            if not byte & 0x80:
                _require(cursor - first == 1 or byte != 0, 'noncanonicalULEB')
                break
            shift += 7
        if value == 0:
            _require(not any(data[cursor:]), 'nonzeroFunctionStartsPadding')
            terminated = True; terminator_offset = first; break
        _require(value <= UINT64_MAX - address, 'functionAddressOverflow')
        address += value
        _require(text['vm_address'] <= address < text['vm_address'] + text['file_size'], 'functionStartOutOfText')
        _require(address % 4 == 0, 'functionStartAlignment')
        count += 1
        if target_vms is None or address in target_vms or keep_successor:
            starts.append(address)
        keep_successor = target_vms is not None and address in target_vms
    _require(terminated, 'missingFunctionStartsTerminator')
    return {'state': 'parsed', 'starts': starts, 'function_count': count,
            'terminator_offset': terminator_offset, 'encoded_bytes': len(data), 'runtimeABIValidated': False}


class SparseImage:
    """An immutable copy of caller-provided byte ranges for one exact UUID."""
    def __init__(self, layout, ranges, expected_uuid, *, range_limit=RANGE_LIMIT):
        _require(isinstance(layout, dict) and layout.get('schemaVersion') == 1 and layout.get('state') == 'parsed', 'invalidLayout')
        _require(isinstance(expected_uuid, str) and re.fullmatch(r'[0-9a-f]{32}', expected_uuid) is not None and
                 layout.get('uuid') == expected_uuid, 'uuidMismatchOrMissing')
        _require(type(range_limit) is int and 1 <= range_limit <= 100000, 'invalidRangeLimit')
        _require(type(ranges) in (list, tuple) and len(ranges) <= range_limit, 'rangeCountExceeded')
        self.layout = deepcopy(layout)
        prepared = []; total = 0
        for item in ranges:
            _require(type(item) in (tuple, list) and len(item) == 2 and type(item[1]) is bytes, 'invalidRange')
            offset, data = item
            _bounds(offset, len(data), layout['file_size'], 'range_bounds')
            total += len(data); _require(total <= RAW_LIMIT, 'rangeByteBudgetExceeded')
            if data:
                prepared.append((offset, data))
        merged = []
        for offset, data in sorted(prepared):
            if not merged or offset > merged[-1][0] + len(merged[-1][1]):
                merged.append((offset, bytearray(data))); continue
            previous_offset, previous = merged[-1]
            overlap = min(len(data), previous_offset + len(previous) - offset)
            _require(previous[offset - previous_offset:offset - previous_offset + overlap] == data[:overlap], 'overlapConflict')
            if overlap < len(data):
                previous.extend(data[overlap:])
        self._ranges = tuple((offset, bytes(data)) for offset, data in merged)
        self._range_starts = tuple(offset for offset, _ in self._ranges)
        self._function_starts_cache = None
        self._chained_cache = None
        self._chained_pages = {}
        self.chained_allowed = set()
        self._function_targets = set()
        # Supplied header bytes cannot silently disagree with the parsed identity.
        complete = self._read(0, layout['header_size'], 'header')
        if isinstance(complete, bytes):
            _require(hashlib.sha256(complete).hexdigest() == layout['header_sha256'], 'headerBytesMismatch')

    def _read(self, offset, length, reason):
        if not _integer(offset) or not _integer(length) or offset > self.layout['file_size'] or length > self.layout['file_size'] - offset:
            return _result('invalid', 'rangeOutOfBounds', offset=offset, length=length)
        for encrypted in self.layout['encrypted']:
            if _overlaps(offset, length, encrypted['offset'], encrypted['length']):
                return _result('unsupported', 'encryptedRange', offset=offset, length=length)
        if not length:
            return b''
        index = bisect_right(self._range_starts, offset) - 1
        if index >= 0:
            start, data = self._ranges[index]
            if start <= offset < start + len(data):
                available = start + len(data) - offset
                if available >= length:
                    return data[offset - start:offset - start + length]
                gap = offset + available
                next_index = index + 1
                missing = min(length - available, self._range_starts[next_index] - gap) if next_index < len(self._ranges) else length - available
                return _result('missing', reason, offset=gap, length=missing,
                               missing=[{'offset': gap, 'length': missing, 'reason': reason}])
        next_index = index + 1
        missing = min(length, self._range_starts[next_index] - offset) if next_index < len(self._ranges) else length
        return _result('missing', reason, offset=offset, length=missing,
                       missing=[{'offset': offset, 'length': missing, 'reason': reason}])

    def _string(self, offset, end, max_length, reason):
        limit = min(end - offset, max_length)
        if limit <= 0:
            return _result('invalid', 'stringBounds', offset=offset, length=0)
        result = bytearray()
        for index in range(limit):
            byte = self._read(offset + index, 1, reason)
            if not isinstance(byte, bytes):
                if byte['state'] == 'missing':
                    # Request only until the next retained range or the fixed bound.
                    remaining = self._read(offset + index, limit - index, reason)
                    return remaining if not isinstance(remaining, bytes) else byte
                return byte
            if byte == b'\0':
                try:
                    value = result.decode('utf-8', errors='strict')
                except UnicodeDecodeError:
                    return _result('invalid', 'invalidUTF8', offset=offset, length=len(result))
                if not value or any(ord(char) < 32 or ord(char) == 127 for char in value):
                    return _result('invalid', 'invalidString', offset=offset, length=len(result))
                return _result('resolved', 'none', value=value, offset=offset, length=len(result) + 1)
            result.extend(byte)
        return _result('invalid', 'unterminatedString', offset=offset, length=limit)

    def resolve_indirect(self, stub_file_offset):
        if not _integer(stub_file_offset):
            return _result('invalid', 'invalidStubOffset')
        matches = [section for section in self.layout['sections'] if section['flags'] & 0xff == 8 and
                   section['offset'] <= stub_file_offset < section['offset'] + section['size']]
        if len(matches) != 1:
            return _result('invalid', 'stubSectionUnavailable')
        section = matches[0]; stride = section['reserved2']
        delta = stub_file_offset - section['offset']
        if delta % stride:
            return _result('invalid', 'stubAlignment')
        symbols, dynamic = self.layout['symtab'], self.layout['dysymtab']
        if not symbols or not dynamic:
            return _result('unsupported', 'symbolTablesUnavailable')
        index = section['reserved1'] + delta // stride
        if index >= dynamic['indirect_count']:
            return _result('invalid', 'indirectIndexOutOfBounds')
        indirect_offset = dynamic['indirect_offset'] + index * 4
        raw = self._read(indirect_offset, 4, 'indirectEntry')
        if not isinstance(raw, bytes):
            return raw
        symbol_index = struct.unpack('<I', raw)[0]
        if symbol_index & 0xc0000000:
            return _result('unsupported', 'localOrAbsoluteIndirect', indirect_offset=indirect_offset, indirect_value=symbol_index)
        if symbol_index >= symbols['count']:
            return _result('invalid', 'symbolIndexOutOfBounds', symbol_index=symbol_index)
        nlist_offset = symbols['offset'] + symbol_index * 16
        raw = self._read(nlist_offset, 16, 'nlistEntry')
        if not isinstance(raw, bytes):
            return raw
        string_index, n_type, n_sect, n_desc, n_value = struct.unpack('<IBBHQ', raw)
        if n_type != 1 or n_sect != 0 or n_value != 0:
            return _result('unsupported', 'notUndefinedExternalSymbol', n_type=n_type, n_sect=n_sect)
        if not 0 < string_index < symbols['string_size']:
            return _result('invalid', 'symbolStringIndexOutOfBounds')
        result = self._string(symbols['string_offset'] + string_index,
                              symbols['string_offset'] + symbols['string_size'], STRING_LIMIT, 'symbolString')
        if result['state'] != 'resolved':
            return result
        return _result('resolved', 'none', symbol=result['value'], stub_offset=stub_file_offset,
                       indirect_index=index, indirect_offset=indirect_offset, symbol_index=symbol_index,
                       nlist_offset=nlist_offset, n_type=n_type, n_desc=n_desc,
                       string_offset=result['offset'], string_length=result['length'])

    def resolve_pointer(self, slot_offset):
        """Resolve an exact chain member, preserving missing predecessors as gaps."""
        from .technical_chained import parse_starts, decode_pointer, LIMIT
        table = self.layout['chained_fixups']
        raw = self._read(slot_offset, 8, 'pointerSlot')
        if not isinstance(raw, bytes):
            return raw
        if not table or not table['length']:
            return _result('resolved', 'none', value=struct.unpack('<Q', raw)[0])
        if table['length'] > LIMIT:
            return _result('unsupported', 'chainedMetadataBudget')
        try:
            if self._chained_cache is None:
                data = self._read(table['offset'], table['length'], 'chainedStarts')
                if not isinstance(data, bytes):
                    return data
                self._chained_cache = parse_starts(data, self.layout)
                self.chained_allowed.add((table['offset'], table['length']))
            info = self._chained_cache
            pages = [(at, page) for at, page in info['pages'].items()
                     if at <= slot_offset < at+page['size']]
            if not pages:
                return _result('resolved', 'none', value=struct.unpack('<Q', raw)[0])
            at, page = pages[0]
            if at not in self._chained_pages:
                cursor = at+page['starts'][0]; members = {}
                while True:
                    entry = self._read(cursor, 8, 'chainedPredecessor')
                    if not isinstance(entry, bytes):
                        return entry
                    decoded = decode_pointer(struct.unpack('<Q', entry)[0], page['format'], info['base'])
                    if decoded['next'] and (decoded['next'] < 4 or cursor+decoded['next'] > at+page['size']-8):
                        return _result('invalid', 'chainedNextBounds')
                    members[cursor] = decoded
                    if not decoded['next']:
                        break
                    cursor += decoded['next']
                self._chained_pages[at] = members
                self.chained_allowed.update((member, 8) for member in members)
            if slot_offset in self._chained_pages[at]:
                decoded = self._chained_pages[at][slot_offset]
                return (_result('unsupported', 'chainedBindUnsupported') if decoded['bind'] else
                        _result('resolved', 'none', value=decoded['value']))
            return _result('resolved', 'none', value=struct.unpack('<Q', raw)[0])
        except ValueError as error:
            return _result('unsupported', str(error))

    def resolve_pointer_string(self, slot_offset, max_length=STRING_LIMIT):
        if not _integer(max_length) or not 1 <= max_length <= STRING_LIMIT:
            return _result('invalid', 'invalidStringLimit')
        slots = [segment for segment in self.layout['segments'] if _integer(slot_offset) and
                 segment['file_offset'] <= slot_offset and slot_offset + 8 <= segment['file_offset'] + segment['file_size']]
        if len(slots) != 1:
            return _result('invalid', 'pointerSlotOutOfBounds')
        raw = self._read(slot_offset, 8, 'pointerSlot')
        if not isinstance(raw, bytes):
            return raw
        resolved = self.resolve_pointer(slot_offset)
        if resolved['state'] != 'resolved':
            return resolved
        pointer = resolved['value']
        matches = [segment for segment in self.layout['segments'] if segment['vm_address'] <= pointer <
                   segment['vm_address'] + segment['file_size']]
        if len(matches) != 1:
            return _result('unsupported', 'rawPointerUnmapped', pointer=pointer)
        segment = matches[0]
        target = segment['file_offset'] + pointer - segment['vm_address']
        result = self._string(target, segment['file_offset'] + segment['file_size'], max_length, 'pointerString')
        if result['state'] == 'resolved':
            result.update(slot_offset=slot_offset, pointer=pointer)
        return result

    def _vm_offset(self, vm, length):
        if not _integer(vm) or not _integer(length):
            return _result('invalid', 'objcPointerInvalid')
        matches = [s['file_offset'] + vm - s['vm_address'] for s in self.layout['segments']
                   if s['vm_address'] <= vm and vm + length <= s['vm_address'] + s['file_size']]
        return matches[0] if len(matches) == 1 else _result('unsupported', 'objcPointerUnmapped', pointer=vm)

    def _objc_bytes(self, vm, length, reason):
        offset = self._vm_offset(vm, length)
        if type(offset) is not int:
            return offset
        raw = self._read(offset, length, reason)
        if not isinstance(raw, bytes) or not self.layout['chained_fixups'] or not self.layout['chained_fixups']['length']:
            return raw
        # Own class methods need this metaclass's RO, never its root-metaclass isa.
        fields = {'objcClass': (0, 32), 'objcMetaclass': (32,),
                  'objcClassRO': (24, 32), 'objcMetaclassRO': (24, 32),
                  'objcSelectorReference': (0,)}.get(reason, ())
        if reason == 'objcMethodEntries':
            header = self._read(offset-8, 8, 'objcMethodListHeader')
            if not isinstance(header, bytes):
                return header
            flags = struct.unpack_from('<I', header)[0]
            if flags == 24:
                fields = range(0, length, 8)
        decoded = bytearray(raw)
        for field in fields:
            result = self.resolve_pointer(offset+field)
            if result['state'] != 'resolved':
                return result
            struct.pack_into('<Q', decoded, field, result['value'])
        return bytes(decoded)

    def _objc_string(self, vm, reason, maximum=256):
        offset = self._vm_offset(vm, 1)
        if type(offset) is not int:
            return offset
        segment = next(s for s in self.layout['segments'] if s['file_offset'] <= offset < s['file_offset']+s['file_size'])
        return self._string(offset, segment['file_offset']+segment['file_size'], maximum, reason)

    def resolve_objc_method(self, classref_offset, expected_owner, selector, class_method=False, selector_name_vm=None):
        """Resolve one on-disk class's own method, never inherited/category methods.

        Uses objc4-841.13 runtime/objc-runtime-new.h class_ro_t and method_t:
        big entries are three pointers; small entries outside the shared cache
        use field-relative selref/types/IMP. Supported chained fields are
        verified by starts/page membership. Runtime-fixed data and unknown
        flags are unsupported. No executable or device IO occurs.
        """
        if (not _integer(classref_offset) or classref_offset % 8 or type(class_method) is not bool or
                not isinstance(expected_owner, str) or not re.fullmatch(r'[A-Za-z_][A-Za-z0-9_]{0,127}', expected_owner) or
                not isinstance(selector, str) or not re.fullmatch(r'[A-Za-z_][A-Za-z0-9_:]{0,255}', selector)):
            return _result('invalid', 'objcMethodQueryInvalid')
        classrefs = [s for s in self.layout['sections'] if s['name'] == '__objc_classrefs' and
                     not s['zero_fill'] and s['offset'] <= classref_offset and
                     classref_offset+8 <= s['offset']+s['size']]
        if len(classrefs) != 1:
            return _result('unsupported', 'objcClassrefSection')
        slot = self._read(classref_offset, 8, 'objcClassref')
        if not isinstance(slot, bytes):
            return slot
        resolved = self.resolve_pointer(classref_offset)
        if resolved['state'] != 'resolved':
            return resolved
        class_vm = resolved['value']
        return self.resolve_objc_method_from_class(class_vm, expected_owner, selector, class_method,
                                                   selector_name_vm=selector_name_vm)

    def resolve_objc_method_from_class(self, class_vm, expected_owner, selector, class_method=False,
                                       selector_name_vm=None, *, selector_reference_vms=None):
        """Resolve already-proven classlist membership with the shared own-method decoder."""
        if (not _integer(class_vm) or class_vm % 8 or type(class_method) is not bool or
                not isinstance(expected_owner, str) or not re.fullmatch(r'[A-Za-z_][A-Za-z0-9_]{0,127}', expected_owner) or
                not isinstance(selector, str) or not re.fullmatch(r'[A-Za-z_][A-Za-z0-9_:]{0,255}', selector)):
            return _result('invalid', 'objcMethodQueryInvalid')
        if selector_reference_vms is not None:
            if (selector_name_vm is None or type(selector_reference_vms) not in (list, tuple) or
                    len(selector_reference_vms) > 100000 or any(
                        not _integer(vm) or vm % 8 for vm in selector_reference_vms)):
                return _result('invalid', 'objcSelectorReferencesInvalid')
            selector_reference_vms = frozenset(selector_reference_vms)
        cls = self._objc_bytes(class_vm, 40, 'objcClass')
        if not isinstance(cls, bytes):
            return cls
        ro_vm = struct.unpack_from('<Q', cls, 32)[0]
        # iPhone LP64 FAST_DATA_MASK plus the three compiler class flags.
        # Bit 2 is FAST_HAS_DEFAULT_RR; bit 63 denotes runtime class_rw_t.
        data_mask = 0x0000007ffffffff8
        if class_vm % 8 or ro_vm & ~(data_mask | 7):
            return _result('unsupported', 'objcClassDataFlags')
        ro = self._objc_bytes(ro_vm & data_mask, 72, 'objcClassRO')
        if not isinstance(ro, bytes):
            return ro
        if struct.unpack_from('<I', ro)[0] & 0xe0000000:
            return _result('unsupported', 'objcRuntimeROFlags')
        name = self._objc_string(struct.unpack_from('<Q', ro, 24)[0], 'objcClassName', 128)
        if name['state'] != 'resolved':
            return name
        if name['value'] != expected_owner or struct.unpack_from('<I', ro)[0] & 1:
            return _result('unsupported', 'objcOwnerMismatch', observed_owner=name['value'])
        if class_method:
            meta_vm = struct.unpack_from('<Q', cls)[0]
            if meta_vm % 8:
                return _result('unsupported', 'objcMetaclassAlignment')
            meta = self._objc_bytes(meta_vm, 40, 'objcMetaclass')
            if not isinstance(meta, bytes):
                return meta
            ro_vm = struct.unpack_from('<Q', meta, 32)[0]
            if ro_vm & ~(data_mask | 7):
                return _result('unsupported', 'objcClassDataFlags')
            ro = self._objc_bytes(ro_vm & data_mask, 72, 'objcMetaclassRO')
            if not isinstance(ro, bytes):
                return ro
            if struct.unpack_from('<I', ro)[0] & 0xe0000000:
                return _result('unsupported', 'objcRuntimeROFlags')
            meta_name = self._objc_string(struct.unpack_from('<Q', ro, 24)[0], 'objcMetaclassName', 128)
            if meta_name['state'] != 'resolved':
                return meta_name
            if meta_name['value'] != expected_owner or not struct.unpack_from('<I', ro)[0] & 1:
                return _result('unsupported', 'objcMetaclassMismatch')
        if selector_name_vm is not None:
            if not _integer(selector_name_vm):
                return _result('invalid', 'objcSelectorPinInvalid')
            pinned = self._objc_string(selector_name_vm, 'objcPinnedSelector')
            if pinned['state'] != 'resolved':
                return pinned
            if pinned['value'] != selector:
                return _result('unsupported', 'objcSelectorPinMismatch')
        methods_vm = struct.unpack_from('<Q', ro, 32)[0]
        if not methods_vm:
            return _result('unsupported', 'objcOwnMethodUnavailable')
        if methods_vm % 4:
            return _result('unsupported', 'objcMethodListAlignment')
        header = self._objc_bytes(methods_vm, 8, 'objcMethodListHeader')
        if not isinstance(header, bytes):
            return header
        flags, count = struct.unpack('<II', header)
        small = bool(flags & 0x80000000); stride = flags & 0xffff
        if flags & ~0x8000ffff or stride != (12 if small else 24):
            return _result('unsupported', 'objcMethodListEncoding')
        if not small and methods_vm % 8:
            return _result('unsupported', 'objcMethodListAlignment')
        if count > 4096:
            return _result('unsupported', 'objcMethodCountBudget', count=count)
        entries = self._objc_bytes(methods_vm+8, count*stride, 'objcMethodEntries')
        if not isinstance(entries, bytes):
            return entries
        found = None
        for index in range(count):
            entry_vm = methods_vm+8+index*stride
            if small:
                name_delta, types_delta, imp_delta = struct.unpack_from('<iii', entries, index*stride)
                if (entry_vm+name_delta) % 8:
                    return _result('unsupported', 'objcSelectorReferenceAlignment')
                # A caller may supply slots proved by a complete selector-reference scan.
                # Default callers still replay every slot; pins never prove their own contents.
                if selector_reference_vms is not None and entry_vm+name_delta not in selector_reference_vms:
                    continue
                selref = self._objc_bytes(entry_vm+name_delta, 8, 'objcSelectorReference')
                if not isinstance(selref, bytes):
                    return selref
                name_vm = struct.unpack('<Q', selref)[0]
                types_vm = entry_vm+4+types_delta if types_delta else 0
                imp_vm = entry_vm+8+imp_delta
            else:
                name_vm, types_vm, imp_vm = struct.unpack_from('<QQQ', entries, index*stride)
            if selector_name_vm is not None and name_vm != selector_name_vm:
                continue
            method_name = self._objc_string(name_vm, 'objcSelector')
            if method_name['state'] != 'resolved':
                return method_name
            if method_name['value'] != selector:
                continue
            if found is not None:
                return _result('unsupported', 'objcMethodAmbiguous')
            if not types_vm:
                return _result('unsupported', 'objcMethodTypesUnavailable')
            abi = self._objc_string(types_vm, 'objcMethodTypes', 128)
            if abi['state'] != 'resolved':
                return abi
            if imp_vm % 4 or not any(s['segment']=='__TEXT' and s['name']=='__text' and not s['zero_fill'] and
                                    s['address']<=imp_vm< s['address']+s['size'] for s in self.layout['sections']):
                return _result('unsupported', 'objcImplementationOutsideText')
            found = _result('resolved', 'none', owner=expected_owner, selector=selector, classMethod=class_method,
                            abi=abi['value'], implementationVM=imp_vm, methodEntryVM=entry_vm,
                            methodListVM=methods_vm, encoding='relativeIndirect' if small else 'absolute',
                            lookupScope='declaredClassOwnMethods', completeCallGraph=False)
        return found or _result('unsupported', 'objcPinnedSelectorNotMatched' if selector_name_vm is not None else 'objcOwnMethodUnavailable')

    def prepare_function_bounds(self, target_vms):
        """Batch known targets so a bounded table is streamed once for the catalog."""
        _require(type(target_vms) in (list, tuple, set, frozenset) and len(target_vms) <= 100000 and
                 all(_integer(vm) for vm in target_vms), 'invalidFunctionTargets')
        self._function_targets.update(target_vms)
        _require(len(self._function_targets) <= 100000, 'functionTargetBudget')

    def resolve_function_bounds(self, target_vm):
        """Resolve an exact entry to its next recorded entry within __text.

        A last entry has no proved successor; section end is deliberately not
        reported as a complete function boundary. Missing table bytes are data
        gaps, not permission to substitute a fixed instruction window.
        """
        if not _integer(target_vm):
            return _result('invalid', 'invalidFunctionTarget')
        table = self.layout['function_starts']
        if not table or not table['length']:
            return _result('unsupported', 'functionStartsUnavailable')
        if table['length'] > FUNCTION_STARTS_LIMIT:
            return _result('unsupported', 'functionStartsBudget', offset=table['offset'], length=table['length'])
        raw = self._read(table['offset'], table['length'], 'functionStarts')
        if not isinstance(raw, bytes):
            return raw
        try:
            # Large images share one immutable table across many target methods.
            # Include the decoding inputs so an explicitly changed layout cannot reuse it.
            text_mapping = tuple((row['vm_address'], row['file_size']) for row in self.layout['segments']
                                 if row['name'] == '__TEXT')
            self.prepare_function_bounds((target_vm,))
            targets = frozenset(self._function_targets)
            cache = self._function_starts_cache
            if cache is None or cache[0] != raw or cache[1] != text_mapping or cache[2] != targets:
                try:
                    starts = tuple(parse_function_starts(raw, self.layout, target_vms=targets)['starts'])
                except LayoutError as error:
                    self._function_starts_cache = raw, text_mapping, targets, None, str(error)
                    raise
                self._function_starts_cache = raw, text_mapping, targets, starts, None
            else:
                if cache[4] is not None:
                    raise LayoutError(cache[4])
                starts = cache[3]
        except LayoutError as error:
            return _result('invalid', str(error))
        import bisect
        index = bisect.bisect_left(starts, target_vm)
        if index == len(starts) or starts[index] != target_vm:
            return _result('unsupported', 'targetNotFunctionStart', target_vm=target_vm)
        if index + 1 == len(starts):
            return _result('unsupported', 'nextFunctionBoundaryUnavailable', target_vm=target_vm)
        end = starts[index + 1]
        sections = [section for section in self.layout['sections'] if section['segment'] == '__TEXT' and
                    section['name'] == '__text' and not section['zero_fill'] and
                    section['address'] <= target_vm < end <= section['address'] + section['size']]
        if len(sections) != 1:
            return _result('unsupported', 'functionSectionBoundaryMismatch', target_vm=target_vm)
        section = sections[0]; offset = section['offset'] + target_vm - section['address']; length = end - target_vm
        if any(_overlaps(offset, length, row['offset'], row['length']) for row in self.layout['encrypted']):
            return _result('unsupported', 'encryptedRange', offset=offset, length=length)
        return _result('resolved', 'none', target_vm=target_vm, next_vm=end, offset=offset, length=length,
                       boundary_source='nextFunctionStart', completeCallGraph=False)
