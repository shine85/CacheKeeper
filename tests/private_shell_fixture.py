"""Shell 读取器的独立 Mach-O 夹具；不执行镜像，不作为手机证据。

新文件，无旧版本可备份。大夹具沿用已采 Gurd 节尺寸，目标散布于整个类表。
"""
from pathlib import Path
import struct

from device_collection_sources.technical_macho import parse_layout
from private_dynamic_profiles import get_profile

BASE = 0x100000000
GURD_CLASS_COUNT = 137681
GURD_SIZES = {
    '__objc_classname': 5655199,
    '__objc_const': 56958520,
    '__objc_data': 13462376,
    '__objc_classlist': 1101448,
    '__objc_methname': 40987718,
    '__objc_selrefs': 7636096,
    'function_starts': 6802856,
}
CANARY = b'NOT_METADATA_NOT_A_TARGET_FUNCTION_DO_NOT_RETAIN'


def align(value, alignment=16):
    return (value + alignment - 1) // alignment * alignment


def uleb(value):
    result = bytearray()
    while True:
        item = value & 127
        value >>= 7
        result.append(item | (128 if value else 0))
        if not value:
            return bytes(result)


def gurd_scale_fixture(path, *, relative=False):
    """返回独立构建的字节位置；137681 个有效 class/RO/name，无旧偏移。"""
    path = Path(path)
    profile = get_profile('gurd-current')
    methods = profile['methods']
    owners = list(dict.fromkeys(row['owner'] for row in methods))
    assert len(owners) == 6 and len(methods) == 42
    indices = (17, 27000, 55000, 81000, 110000, GURD_CLASS_COUNT - 1)
    selected = dict(zip(indices, owners))
    text_end = 0x02000000
    cursor = text_end
    ranges = {}
    for name in ('__objc_classname', '__objc_const', '__objc_data', '__objc_classlist'):
        cursor = align(cursor, 8)
        ranges[name] = (cursor, GURD_SIZES[name])
        cursor += GURD_SIZES[name]
    for name, length in (('__objc_methname', GURD_SIZES['__objc_methname']), ('__objc_methtype', 8192),
                         ('__objc_selrefs', GURD_SIZES['__objc_selrefs'])):
        cursor = align(cursor, 8)
        ranges[name] = (cursor, length)
        cursor += length
    data_end = align(cursor, 4096)
    starts_off = data_end
    file_size = align(starts_off + GURD_SIZES['function_starts'], 4096)
    image = bytearray(file_size)
    image[0x800:0x800 + len(CANARY)] = CANARY
    names, const, data, classlist = [ranges[key][0] for key in
                                    ('__objc_classname', '__objc_const',
                                     '__objc_data', '__objc_classlist')]
    # 非目标区域含变化字节与普通字符串，使 od/awk 承担接近实际的转换工作。
    pattern = bytes.fromhex('efcdab89674523011032547698badcfe')
    for key in ('__objc_const', '__objc_data', '__objc_selrefs'):
        offset, length = ranges[key]
        image[offset:offset + length] = (pattern * ((length + 15) // 16))[:length]
    filler = b'CKUnusedSelector_ThisIsNotASelectedMethodName\0'
    offset, length = ranges['__objc_methname']
    image[offset:offset + length] = (filler * ((length + len(filler) - 1) // len(filler)))[:length]
    owner_positions = {}
    for index in range(GURD_CLASS_COUNT):
        cls, ro, name = data + index * 96, const + index * 400, names + index * 40
        owner = selected.get(index, f'CKUnused{index:06d}_SyntheticClassMetadata')
        encoded = owner.encode('ascii') + b'\0'
        image[name:name + len(encoded)] = encoded
        struct.pack_into('<Q', image, classlist + index * 8, BASE + cls)
        struct.pack_into('<5Q', image, cls, BASE + cls + 40, 0, 0, 0, BASE + ro)
        struct.pack_into('<4I7Q', image, ro, 0, 0, 0, 0, 0,
                         BASE + name, 0, 0, 0, 0, 0)
        if index in selected:
            owner_positions[owner] = (cls, ro, name)
            struct.pack_into('<5Q', image, cls + 40, BASE + cls + 40, 0, 0, 0,
                             BASE + ro + 72)
            struct.pack_into('<4I7Q', image, ro + 72, 1, 0, 0, 0, 0,
                             BASE + name, 0, 0, 0, 0, 0)
    table_cursor = const + align(GURD_CLASS_COUNT * 400, 8)
    selector_cursor = ranges['__objc_methname'][0]
    selector_step = GURD_SIZES['__objc_methname'] // (len(methods) + 1)
    type_cursor = ranges['__objc_methtype'][0]
    selrefs = ranges['__objc_selrefs'][0]
    selref_step = (GURD_SIZES['__objc_selrefs'] // (len(methods) + 1)) & ~7
    expected = []
    stride = 12 if relative else 24
    for owner in owners:
        cls, ro, name = owner_positions[owner]
        for is_class in (False, True):
            rows = [row for row in methods if row['owner'] == owner and
                    row['classMethod'] == is_class]
            if not rows:
                continue
            struct.pack_into('<Q', image, ro + (72 if is_class else 0) + 32,
                             BASE + table_cursor)
            struct.pack_into('<II', image, table_cursor,
                             stride | (0x80000000 if relative else 0), len(rows))
            for position, row in enumerate(rows):
                ordinal = len(expected)
                # 目标分散到完整 selector 节，不能以只扫头部的实现蒙混规模测试。
                selector_cursor = ranges['__objc_methname'][0] + ordinal * selector_step
                # 字符串前后都是 NUL；不能意外把目标插入填充字符串中间。
                if ordinal:
                    image[selector_cursor - 1] = 0
                entry = table_cursor + 8 + position * stride
                code_off = 0x1000 + ordinal * 16
                selector, abi = row['selector'], '@16@0:8'
                image[selector_cursor:selector_cursor + len(selector) + 1] = selector.encode() + b'\0'
                image[type_cursor:type_cursor + len(abi) + 1] = abi.encode() + b'\0'
                slot = selrefs + ordinal * selref_step
                struct.pack_into('<Q', image, slot, BASE + selector_cursor)
                if relative:
                    struct.pack_into('<iii', image, entry, slot - entry,
                                     type_cursor - (entry + 4), code_off - (entry + 8))
                else:
                    struct.pack_into('<3Q', image, entry, BASE + selector_cursor,
                                     BASE + type_cursor, BASE + code_off)
                body = struct.pack('<I', 0xd65f03c0) * 4
                image[code_off:code_off + 16] = body
                expected.append(dict(owner=owner, selector=selector, classMethod=is_class,
                                     entryVM=BASE + entry, impVM=BASE + code_off,
                                     offset=code_off, length=16, abi=abi, code=body))
                type_cursor += len(abi) + 1
            table_cursor = align(table_cursor + 8 + len(rows) * stride, 8)
    # 保留实际表字节数和大量有效项；其余为合法终止后零填充，不虚构超过旧数量门。
    starts = uleb(0x1000) + b'\x10' * len(expected)
    starts += b'\x04' * 1700000 + b'\0'
    starts += bytes(GURD_SIZES['function_starts'] - len(starts))
    image[starts_off:starts_off + len(starts)] = starts

    def section(name, segment, offset, length, flags=0):
        return struct.pack('<16s16sQQ8I', name.encode(), segment.encode(),
                           BASE + offset, length, offset, 0, 0, 0, flags, 0, 0, 0)

    def segment(name, begin, end, sections=()):
        return struct.pack('<II16sQQQQiiII', 0x19, 72 + len(sections) * 80,
                           name.encode(), BASE + begin, end - begin, begin,
                           end - begin, 7, 5, len(sections), 0) + b''.join(sections)

    commands = [
        struct.pack('<II16s', 0x1b, 24, bytes.fromhex('abcdef1234567890abcdef1234567890')),
        segment('__TEXT', 0, text_end,
                (section('__text', '__TEXT', 0x1000, text_end - 0x1000, 0x80000400),)),
        segment('__DATA', text_end, data_end,
                tuple(section(name, '__DATA', *bounds) for name, bounds in ranges.items())),
        segment('__LINKEDIT', data_end, file_size),
        struct.pack('<4I', 0x26, 16, starts_off, len(starts)),
    ]
    body = b''.join(commands)
    header = struct.pack('<8I', 0xfeedfacf, 0x100000c, 0, 6,
                         len(commands), len(body), 0, 0) + body
    image[:len(header)] = header
    parse_layout(header, len(image))
    path.write_bytes(image)
    return dict(header=header, expected=expected, owners={name: BASE + pos[0]
                for name, pos in owner_positions.items()}, ownerSlots={name: BASE + classlist + index * 8
                for index, name in selected.items()}, sections=ranges,
                classCount=GURD_CLASS_COUNT, bytes=len(image))
