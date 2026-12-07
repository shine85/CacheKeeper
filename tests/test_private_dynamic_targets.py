"""真实 C 入口的封存目标与跨目标拒绝；合成镜像不是设备证据。

新文件，无旧版本可备份。恢复硬编码 JD、接受任意目标或漏记目标身份会使断言失败。
"""
from pathlib import Path
import struct
import subprocess
import tempfile
import unittest

import test_private_dynamic_reader as native

ROOT = native.ROOT
dynamic_fixture = native.dynamic_fixture
decode_receipt = native.decode_receipt


def multi_owner_fixture(methods, *, file_type=2, relative=False):
    """测试自造类与方法表，偏移由夹具独立排布，不使用产品解析器造期望。"""
    base = native.BASE
    owners = list(dict.fromkeys(row[0] for row in methods))
    count = len(owners)
    classlist, classdata, const_start = 0x2000, 0x2100, 0x3000
    names, selectors, types, selrefs = 0x6000, 0x7000, 0x9000, 0xa000
    image = bytearray(0xc000)
    owner_names = {}
    cursor = names
    for owner in owners:
        encoded = owner.encode() + b'\0'
        image[cursor:cursor+len(encoded)] = encoded
        owner_names[owner] = cursor
        cursor += len(encoded)
    names_end = cursor
    selector_cursor, type_cursor = selectors, types
    entries = []
    for index, (owner, selector, meta, abi) in enumerate(methods):
        encoded, encoded_type = selector.encode() + b'\0', abi.encode() + b'\0'
        image[selector_cursor:selector_cursor+len(encoded)] = encoded
        image[type_cursor:type_cursor+len(encoded_type)] = encoded_type
        struct.pack_into('<Q', image, selrefs + index * 8, base + selector_cursor)
        entries.append((selector_cursor, type_cursor, 0x1000 + index * 16))
        selector_cursor += len(encoded)
        type_cursor += len(encoded_type)
    cursor = const_start + count * 144
    for index, owner in enumerate(owners):
        cls = classdata + index * 80
        ro, meta_ro = const_start + index * 144, const_start + index * 144 + 72
        struct.pack_into('<Q', image, classlist + index * 8, base + cls)
        for meta in (False, True):
            selected = [i for i, row in enumerate(methods) if row[0] == owner and row[2] == meta]
            table = cursor if selected else 0
            stride = 12 if relative else 24
            if selected:
                struct.pack_into('<II', image, table, stride | (0x80000000 if relative else 0), len(selected))
                for row_index, method_index in enumerate(selected):
                    entry = table + 8 + row_index * stride
                    name, abi, code = entries[method_index]
                    if relative:
                        struct.pack_into('<iii', image, entry, selrefs + method_index*8-entry,
                                         abi-(entry+4), code-(entry+8))
                    else:
                        struct.pack_into('<3Q', image, entry, base+name, base+abi, base+code)
                cursor = native._align(table+8+stride*len(selected), 8)
            class_offset = cls + (40 if meta else 0)
            ro_offset = meta_ro if meta else ro
            struct.pack_into('<5Q', image, class_offset, base+cls+40, 0, 0, 0, base+ro_offset)
            struct.pack_into('<4I7Q', image, ro_offset, int(meta), 0, 0, 0, 0,
                             base+owner_names[owner], base+table if table else 0, 0, 0, 0, 0)
    for _, _, code in entries:
        image[code:code+16] = struct.pack('<I', 0xd65f03c0)*4
    starts = native._uleb(0x1000) + native._uleb(16)*len(methods) + b'\0'
    image[0xb000:0xb000+len(starts)] = starts

    def section(name, offset, size, flags=0):
        segment = '__TEXT' if name == '__text' else '__DATA'
        return struct.pack('<16s16sQQIIIIIIII', name.encode(), segment.encode(),
                           base+offset, size, offset, 0, 0, 0, flags, 0, 0, 0)

    def segment(name, start, end, sections=()):
        return struct.pack('<II16sQQQQiiII', 0x19, 72+80*len(sections), name.encode(),
                           base+start, end-start, start, end-start, 7, 5, len(sections), 0)+b''.join(sections)

    commands = [struct.pack('<II16s', 0x1b, 24, bytes.fromhex('abcdef01234567890123456789012345')),
                segment('__TEXT', 0, 0x2000, (section('__text', 0x1000, 0x1000, 0x80000400),)),
                segment('__DATA', 0x2000, 0xb000, (
                    section('__objc_classlist', classlist, count*8),
                    section('__objc_data', classdata, count*80),
                    section('__objc_const', const_start, cursor-const_start),
                    section('__objc_classname', names, names_end-names, 2),
                    section('__objc_methname', selectors, selector_cursor-selectors, 2),
                    section('__objc_methtype', types, type_cursor-types, 2),
                    section('__objc_selrefs', selrefs, len(methods)*8))),
                segment('__LINKEDIT', 0xb000, len(image)),
                struct.pack('<4I', 0x26, 16, 0xb000, len(starts))]
    body = b''.join(commands)
    image[:32+len(body)] = struct.pack('<8I', 0xfeedfacf, 0x100000c, 0, file_type,
                                     len(commands), len(body), 0, 0)+body
    return bytes(image)


class DynamicTargetTests(unittest.TestCase):
    def invoke(self, target, data=None):
        (ROOT / 'tmp').mkdir(exist_ok=True)
        temporary = tempfile.TemporaryDirectory(dir=ROOT / 'tmp', prefix='dynamic-target-')
        self.addCleanup(temporary.cleanup)
        directory = Path(temporary.name)
        image = directory / 'input'
        if data is not None:
            image.write_bytes(data)
        result = subprocess.run(
            [str(native.DynamicNativeReaderTests.executable()), str(image),
             str(directory / 'receipt.bin'), str(directory / 'progress.json'), target],
            capture_output=True, text=True, timeout=15)
        return result, directory

    def test_qq_target_collects_current_owner_without_legacy_jd_name(self):
        data, _ = dynamic_fixture()
        data = data.replace(b'JDImageCache\0', b'SDImageCache\0')
        result, directory = self.invoke('qq-current', data)
        self.assertTrue((directory / 'receipt.bin').is_file(), result.stderr)
        records = decode_receipt((directory / 'receipt.bin').read_bytes())
        self.assertEqual(records[1][0], 5)
        self.assertRegex(records[1][2].decode(), r'^qq-current\|[0-9a-f]{64}$')
        methods = [payload.decode() for kind, _, payload in records if kind == 3]
        self.assertTrue(any(row.startswith('SDImageCache|sharedImageCache|1|') for row in methods), methods)
        self.assertTrue(all(row.startswith('SDImageCache|') for row in methods), methods)
        self.assertEqual(result.returncode, 1)  # 此夹具仅三方法，其余 QQ 方法缺失仍 partial。
        self.assertEqual(records[-1][2], b'method-not-found')

    def test_unknown_target_rejected_before_any_output_or_image_open(self):
        result, directory = self.invoke('arbitrary-owner')
        self.assertEqual(result.returncode, 2)
        self.assertIn('unknown-target', result.stderr)
        self.assertFalse((directory / 'receipt.bin').exists())
        self.assertFalse((directory / 'progress.json').exists())

    def test_framework_profile_rejects_primary_mach_o(self):
        data, _ = dynamic_fixture()
        result, directory = self.invoke('gurd-current', data)
        self.assertEqual(result.returncode, 1, result.stderr)
        records = decode_receipt((directory / 'receipt.bin').read_bytes())
        self.assertEqual(records[-1][2], b'target-file-type')

    def test_multiple_owners_keep_same_named_methods_separate(self):
        data = multi_owner_fixture([
            ('JDImageCache', 'sharedImageCache', True, '@16@0:8'),
            ('SDImageCache', 'sharedImageCache', True, '@16@0:8'),
            ('SDImageCache', 'clearDisk', False, 'v16@0:8'),
            ('JDSDWebImageCacheManager', 'clearDisk', False, 'v16@0:8'),
        ], relative=True)
        result, directory = self.invoke('jd-current', data)
        records = decode_receipt((directory / 'receipt.bin').read_bytes())
        actual = {tuple(payload.decode().split('|')[:3]) for kind, _, payload in records if kind == 3}
        self.assertEqual(actual, {
            ('JDImageCache', 'sharedImageCache', '1'), ('SDImageCache', 'sharedImageCache', '1'),
            ('SDImageCache', 'clearDisk', '0'), ('JDSDWebImageCacheManager', 'clearDisk', '0'),
        })
        self.assertEqual(result.returncode, 1)
        self.assertEqual(records[-1][2], b'method-not-found')

    def test_complete_qq_profile_is_collected_without_legacy_methods(self):
        selectors = [
            ('sharedImageCache', True), ('imageCachePath', True), ('init', False),
            ('cachePathForKey:', False), ('storeKeyWithDataToDisk:', False),
            ('storeImage:imageData:forKey:toDisk:', False), ('syncStoreImage:forKey:', False),
            ('clearDisk', False), ('storeImage:forKey:', False), ('storeImage:forKey:toDisk:', False),
        ]
        data = multi_owner_fixture([('SDImageCache', selector, meta, '@16@0:8')
                                    for selector, meta in selectors])
        result, directory = self.invoke('qq-current', data)
        records = decode_receipt((directory / 'receipt.bin').read_bytes())
        self.assertEqual(result.returncode, 0, records[-1])
        self.assertEqual(len([row for row in records if row[0] == 3]), 10)
        self.assertEqual(records[-1][2], b'complete')

    def test_oversized_method_keeps_other_complete_bodies_without_reading_its_body(self):
        data, metadata = dynamic_fixture(long_function=True)
        for target in ('jd-r4', 'jd-current'):
            with self.subTest(target=target):
                result, directory = self.invoke(target, data)
                records = decode_receipt((directory / 'receipt.bin').read_bytes())
                methods = [payload.decode().split('|') for kind, _, payload in records if kind == 3]
                self.assertEqual({row[1] for row in methods}, {row[0] for row in native.METHODS[1:]})
                self.assertEqual({int(row[6]) for row in methods}, {16})
                self.assertEqual(result.returncode, 1)
                self.assertEqual(records[-1][2], b'function-byte-budget')
                start, end = metadata['functions'][:2]
                self.assertFalse(any(kind == 1 and offset < end and offset + len(payload) > start
                                     for kind, offset, payload in records))

    def test_missing_function_boundary_keeps_other_complete_bodies(self):
        data, metadata = dynamic_fixture()
        changed = bytearray(data)
        entry = metadata['expected'][0]['entryVM'] - native.BASE
        struct.pack_into('<Q', changed, entry + 16, native.BASE + metadata['functions'][0] + 4)
        result, directory = self.invoke('jd-current', changed)
        records = decode_receipt((directory / 'receipt.bin').read_bytes())
        methods = [payload.decode().split('|') for kind, _, payload in records if kind == 3]
        self.assertEqual({row[1] for row in methods}, {row[0] for row in native.METHODS[1:]})
        self.assertEqual(result.returncode, 1)
        self.assertEqual(records[-1][2], b'function-boundary-unavailable')


if __name__ == '__main__':
    unittest.main()
