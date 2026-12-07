"""自有 arm64 CLI 的签名完整性门；不签名、不判断系统信任。新文件，无旧版本。"""
import hashlib
import plistlib
import struct

PERMISSIONS = {'platform-application': True,
               'com.apple.private.security.no-sandbox': True,
               'com.apple.private.security.storage.AppBundles': True}


def _require(condition, reason='readerSignature'):
    if not condition:
        raise ValueError(reason)


def _der_permissions(raw):
    """只接受版本 1 的布尔权限字典，避免把 DER 存在误当成语义相等。"""
    def item(data, start=0):
        _require(start + 2 <= len(data), 'readerEntitlementsDER')
        tag, length = data[start:start + 2]
        offset = start + 2
        if length & 0x80:
            count = length & 0x7f
            _require(1 <= count <= 2 and offset + count <= len(data), 'readerEntitlementsDER')
            encoded = data[offset:offset + count]
            length = int.from_bytes(encoded, 'big')
            _require(encoded[0] != 0 and length >= 128, 'readerEntitlementsDER')
            offset += count
        _require(offset + length <= len(data), 'readerEntitlementsDER')
        return tag, data[offset:offset + length], offset + length

    tag, root, end = item(raw)
    _require(tag == 0x70 and end == len(raw), 'readerEntitlementsDER')
    tag, version, end = item(root)
    _require(tag == 2 and version == b'\x01', 'readerEntitlementsDER')
    tag, dictionary, final = item(root, end)
    _require(tag == 0xb0 and final == len(root), 'readerEntitlementsDER')
    permissions = {}
    position = 0
    while position < len(dictionary):
        tag, entry, position = item(dictionary, position)
        _require(tag == 0x30, 'readerEntitlementsDER')
        tag, key, end = item(entry)
        _require(tag == 0x0c, 'readerEntitlementsDER')
        try:
            key = key.decode('utf-8')
        except UnicodeDecodeError as error:
            raise ValueError('readerEntitlementsDER') from error
        tag, value, end = item(entry, end)
        _require(tag == 1 and value in (b'\x00', b'\xff') and end == len(entry) and
                 key not in permissions, 'readerEntitlementsDER')
        permissions[key] = value == b'\xff'
    return permissions


def inspect_reader_signature(raw):
    _require(32 <= len(raw) <= 2 * 1024 * 1024 and raw[:4] == b'\xcf\xfa\xed\xfe', 'readerNotMachO')
    cpu, subtype, kind, count, size = struct.unpack_from('<5I', raw, 4)
    _require(cpu == 0x100000c and subtype & 0xffffff == 0 and kind == 2 and
             32 + size <= len(raw), 'readerArchitecture')
    position, signature, text_segment = 32, None, None
    for _ in range(count):
        _require(position + 8 <= 32 + size, 'readerLoadCommands')
        command, length = struct.unpack_from('<II', raw, position)
        _require(length >= 8 and length % 8 == 0 and position + length <= 32 + size,
                 'readerLoadCommands')
        if command == 0x1d:
            _require(length == 16 and signature is None)
            signature = struct.unpack_from('<II', raw, position + 8)
        elif command == 0x19:
            _require(length >= 72, 'readerExecutableSegment')
            if raw[position + 8:position + 24] == b'__TEXT' + bytes(10):
                _require(text_segment is None, 'readerExecutableSegment')
                file_offset, file_size, maximum, initial, sections = struct.unpack_from('<QQIII', raw, position + 40)
                _require(length == 72 + sections * 80 and file_offset == 0 and
                         initial & 4 and maximum & 4, 'readerExecutableSegment')
                text_segment = file_offset, file_size
        position += length
    _require(position == 32 + size and signature is not None, 'readerUnsigned')
    start, extent = signature
    _require(start >= position and extent >= 12 and start + extent == len(raw))
    _require(text_segment is not None and position <= text_segment[1] <= start,
             'readerExecutableSegment')
    data = raw[start:start + extent]
    magic, declared, count = struct.unpack_from('>III', data)
    _require(magic == 0xfade0cc0 and 12 + count * 8 <= declared <= extent and count <= 16)
    _require(not any(data[declared:]))
    blobs, ranges = {}, []
    for index in range(count):
        slot, offset = struct.unpack_from('>II', data, 12 + index * 8)
        _require(slot in (0, 2, 5, 7, 0x10000) and slot not in blobs and
                 12 + count * 8 <= offset <= declared - 8)
        magic, length = struct.unpack_from('>II', data, offset)
        _require(length >= 8 and offset + length <= declared and
                 all(offset + length <= left or offset >= right for left, right in ranges))
        blobs[slot] = (magic, data[offset:offset + length])
        ranges.append((offset, offset + length))
    _require(0 in blobs and blobs[0][0] == 0xfade0c02)
    _require(7 in blobs and blobs[7][0] == 0xfade7172, 'readerDERMissing')
    _require(5 in blobs and blobs[5][0] == 0xfade7171, 'readerEntitlementsMissing')
    _require(2 not in blobs or blobs[2][0] == 0xfade0c01)
    _require(0x10000 not in blobs or blobs[0x10000][0] == 0xfade0b01)
    cd = blobs[0][1]
    _require(len(cd) >= 88)
    (magic, length, version, flags, hash_offset, id_offset, special, pages, limit,
     hash_size, hash_type, platform, page_power, spare) = struct.unpack_from('>9I4BI', cd)
    # Only the reviewed v0x20400 contiguous-code layout is accepted; extension
    # headers and scatter tables need their own parser before being supported.
    _require(version == 0x20400 and flags == 2 and
             hash_type == 2 and hash_size == 32 and 12 <= page_power <= 16 and
             7 <= special <= 16 and limit == start and
             platform == spare == 0 and not any(cd[44:64]) and
             struct.unpack_from('>Q', cd, 80)[0] == 1 and
             hash_offset >= 88 + special * hash_size and
             hash_offset + pages * hash_size == len(cd))
    _require(pages == (limit + (1 << page_power) - 1) >> page_power)
    _require(struct.unpack_from('>QQ', cd, 64) == text_segment, 'readerExecutableSegment')
    _require(88 <= id_offset < hash_offset - special * hash_size and
             cd[id_offset:hash_offset - special * hash_size].split(b'\0', 1)[0] ==
             b'dev.local.cachekeeper.private-reader' and
             b'\0' in cd[id_offset:hash_offset - special * hash_size], 'readerIdentifier')
    for page in range(pages):
        begin = page << page_power
        actual = hashlib.sha256(raw[begin:min(begin + (1 << page_power), limit)]).digest()
        _require(cd[hash_offset + page * 32:hash_offset + (page + 1) * 32] == actual,
                 'readerCodePageHash')
    for slot in range(1, special + 1):
        expected = cd[hash_offset - slot * 32:hash_offset - (slot - 1) * 32]
        actual = hashlib.sha256(blobs[slot][1]).digest() if slot in blobs else bytes(32)
        _require(expected == actual, 'readerSpecialSlotHash')
    try:
        xml = plistlib.loads(blobs[5][1][8:])
    except (ValueError, plistlib.InvalidFileException) as error:
        raise ValueError('readerEntitlementsXML') from error
    der = _der_permissions(blobs[7][1][8:])
    _require(isinstance(xml, dict) and xml == der == PERMISSIONS and
             all(type(value) is bool for value in xml.values()), 'readerEntitlementsMismatch')
    return dict(codeDirectoryVersion=hex(version), signatureFlags=hex(flags),
                codePages=pages, pageBytes=1 << page_power,
                allCodePageHashesValid=True, specialSlotHashesValid=True,
                xmlDERPermissionsMatch=True, entitlements=dict(xml),
                systemTrustValidated=False, deviceLaunchValidated=False)
