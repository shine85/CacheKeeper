"""真实字节夹具；不生成设备任务，不执行镜像。新文件，无旧版本。"""
import argparse
import hashlib
import importlib.util
import json
from pathlib import Path
import struct
import sys
import unittest

try:
    sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'scripts'))
    from device_collection_sources import technical_macho as parser
except ModuleNotFoundError:
    parser = None

UUID = '00112233445566778899aabbccddeeff'
BASE = 0x100000000
SIZE = 0x3000


def fixture(*, subtype=0, encrypted=None, chained=False):
    def section(name, segment, address, length, offset, flags, reserved1=0, reserved2=0):
        return struct.pack('<16s16sQQIIIIIIII', name, segment, address, length, offset,
                           2, 0, 0, flags, reserved1, reserved2, 0)
    def segment(name, vm, off, length, sections=()):
        return struct.pack('<II16sQQQQiiII', 0x19, 72 + 80 * len(sections), name,
                           vm, length, off, length, 7, 5, len(sections), 0) + b''.join(sections)
    commands = [struct.pack('<II16s', 0x1b, 24, bytes.fromhex(UUID)),
                segment(b'__TEXT', BASE, 0, 0x1000, (
                    section(b'__text', b'__TEXT', BASE + 0x300, 0x100, 0x300, 0x80000400),
                    section(b'__stubs', b'__TEXT', BASE + 0x400, 24, 0x400, 8, 0, 12),
                    section(b'__cstring', b'__TEXT', BASE + 0x600, 0x100, 0x600, 2))),
                segment(b'__DATA', BASE + 0x1000, 0x1000, 0x1000, (
                    section(b'__selrefs', b'__DATA', BASE + 0x1000, 8, 0x1000, 5),)),
                segment(b'__LINKEDIT', BASE + 0x2000, 0x2000, 0x1000),
                struct.pack('<6I', 2, 24, 0x2000, 2, 0x2040, 0x80),
                struct.pack('<20I', 0xb, 80, *([0] * 12), 0x2100, 2, 0, 0, 0, 0),
                struct.pack('<4I', 0x26, 16, 0x2200, 8)]
    if encrypted:
        commands.append(struct.pack('<6I', 0x2c, 24, encrypted[0], encrypted[1], 1, 0))
    if chained:
        commands.append(struct.pack('<4I', 0x80000034, 16, 0x2280, 16))
    body = b''.join(commands)
    header = struct.pack('<8I', 0xfeedfacf, 0x100000c, subtype, 2, len(commands), len(body), 0, 0) + body
    image = bytearray(SIZE); image[:len(header)] = header
    image[0x600:0x607] = b'normal\0'
    struct.pack_into('<Q', image, 0x1000, BASE + 0x600)
    struct.pack_into('<IBBHQ', image, 0x2000, 1, 1, 0, 0x100, 0)
    struct.pack_into('<IBBHQ', image, 0x2010, 6, 1, 0, 0x200, 0)
    image[0x2040:0x204b] = b'\0_one\0_two\0'
    struct.pack_into('<II', image, 0x2100, 0, 1)
    image[0x2200:0x2208] = b'\x80\x06\x20\x30\0\0\0\0'
    return header, bytes(image)


def objc_fixture(*, relative=False, chained=False, encrypted=None):
    header, full = fixture(chained=chained, encrypted=encrypted)
    header = bytearray(header)
    command = header.find(b'__DATA' + b'\0'*10) - 8
    length = struct.unpack_from('<I', header, command+4)[0]
    classrefs = struct.pack('<16s16sQQ8I', b'__objc_classrefs', b'__DATA', BASE+0x1080,
                           8, 0x1080, 3, 0, 0, 0, 0, 0, 0)
    header[command+length:command+length] = classrefs
    struct.pack_into('<I', header, command+4, length+80)
    struct.pack_into('<I', header, command+64, 2)
    struct.pack_into('<I', header, 20, len(header)-32)
    header = bytes(header)
    data = bytearray(full)
    data[:len(header)] = header
    # classref -> class -> ro; class.isa -> metaclass -> metaclass ro.
    struct.pack_into('<Q', data, 0x1080, BASE + 0x1100)
    struct.pack_into('<5Q', data, 0x1100, BASE + 0x1140, 0, 0, 0, BASE + 0x1200)
    struct.pack_into('<5Q', data, 0x1140, BASE + 0x1140, 0, 0, 0, BASE + 0x1280)
    for ro, flags, methods in ((0x1200, 0, 0x1300), (0x1280, 1, 0x1380)):
        struct.pack_into('<I', data, ro, flags)
        struct.pack_into('<QQ', data, ro + 24, BASE + 0x600, BASE + methods)
    for offset, value in ((0x600, b'NewImageCache\0'), (0x620, b'storeData:forKey:\0'),
                          (0x650, b'sharedImageCache\0'), (0x680, b'v32@0:8@16@24\0'),
                          (0x6a0, b'@16@0:8\0')):
        data[offset:offset + len(value)] = value
    for table, name, types, imp, slot in ((0x1300, 0x620, 0x680, 0x300, 0x1090),
                                         (0x1380, 0x650, 0x6a0, 0x320, 0x1098)):
        struct.pack_into('<II', data, table, 0x8000000c if relative else 24, 1)
        if relative:
            struct.pack_into('<Q', data, slot, BASE + name)
            struct.pack_into('<iii', data, table + 8, slot-(table+8), types-(table+12), imp-(table+16))
        else:
            struct.pack_into('<QQQ', data, table + 8, BASE+name, BASE+types, BASE+imp)
    return header, bytes(data)


class TechnicalMachOTests(unittest.TestCase):
    def setUp(self):
        self.assertIsNotNone(parser, 'technical Mach-O implementation must be available')

    def image(self, data=None, **options):
        header, full = fixture(**options)
        return parser.SparseImage(parser.parse_layout(header, SIZE), [(0, full if data is None else data)], UUID)

    def test_complete_fixture_resolves_actual_two_indirect_symbols(self):
        # Dropping reserved1/reserved2 or interpreting a nlist index as its offset must fail.
        image = self.image()
        one, two = image.resolve_indirect(0x400), image.resolve_indirect(0x40c)
        self.assertEqual((one['state'], one['symbol'], one['indirect_offset'], one['nlist_offset']),
                         ('resolved', '_one', 0x2100, 0x2000))
        self.assertEqual((two['state'], two['symbol'], two['indirect_offset'], two['nlist_offset']),
                         ('resolved', '_two', 0x2104, 0x2010))
        self.assertFalse(one['runtimeABIValidated']); self.assertFalse(two['runtimeABIValidated'])

    def test_raw_pointer_uses_segment_vm_mapping(self):
        self.assertEqual(self.image().resolve_pointer_string(0x1000)['value'], 'normal')

    def test_arm64e_capability_bits_and_header_extra_bytes(self):
        header, full = fixture(subtype=0x80000002)
        layout = parser.parse_layout(header + b'ignored', SIZE)
        self.assertEqual(layout['architecture'], 'arm64e')
        self.assertEqual(layout['header_size'], len(header))
        self.assertEqual(layout['header_sha256'], hashlib.sha256(header).hexdigest())
        self.assertEqual(layout['function_starts'], {'offset': 0x2200, 'length': 8})

    def test_wrong_uuid_and_missing_uuid_are_not_identity(self):
        header, full = fixture(); layout = parser.parse_layout(header, SIZE)
        with self.assertRaisesRegex(ValueError, 'uuid'):
            parser.SparseImage(layout, [(0, full)], 'f' * 32)
        with self.assertRaisesRegex(ValueError, 'uuid'):
            parser.SparseImage(layout, [], None)
        mutated = bytearray(header); struct.pack_into('<I', mutated, 32, 0x777)
        with self.assertRaisesRegex(ValueError, 'uuid'):
            parser.parse_layout(bytes(mutated), SIZE)

    def test_truncated_header_and_out_of_bounds_segment_fail(self):
        header, _ = fixture()
        with self.assertRaisesRegex(ValueError, '(?i)header'):
            parser.parse_layout(header[:-1], SIZE)
        with self.assertRaisesRegex(ValueError, 'bounds'):
            parser.parse_layout(header, SIZE - 1)
        invalid = bytearray(header); struct.pack_into('<I', invalid, 20, 65536)
        with self.assertRaisesRegex(ValueError, '(?i)header'):
            parser.parse_layout(bytes(invalid), SIZE)

    def test_invalid_section_mapping_and_duplicate_uuid_fail(self):
        header, _ = fixture(); malformed = bytearray(header)
        struct.pack_into('<I', malformed, 56 + 72 + 48, 0x1800)
        with self.assertRaisesRegex(ValueError, 'section'):
            parser.parse_layout(bytes(malformed), SIZE)
        duplicate = header + struct.pack('<II16s', 0x1b, 24, bytes.fromhex(UUID))
        duplicate = bytearray(duplicate)
        struct.pack_into('<I', duplicate, 16, struct.unpack_from('<I', header, 16)[0] + 1)
        struct.pack_into('<I', duplicate, 20, struct.unpack_from('<I', header, 20)[0] + 24)
        with self.assertRaisesRegex(ValueError, 'uuid'):
            parser.parse_layout(bytes(duplicate), SIZE)

    def test_sparse_missing_has_precise_indirect_offset_without_stub_bytes(self):
        header, _ = fixture(); image = parser.SparseImage(parser.parse_layout(header, SIZE), [(0, header)], UUID)
        result = image.resolve_indirect(0x40c)
        self.assertEqual((result['state'], result['offset'], result['length'], result['reason']),
                         ('missing', 0x2104, 4, 'indirectEntry'))

    def test_missing_nlist_then_string_are_not_guessed(self):
        header, full = fixture(); layout = parser.parse_layout(header, SIZE)
        image = parser.SparseImage(layout, [(0, header), (0x2104, full[0x2104:0x2108])], UUID)
        result = image.resolve_indirect(0x40c)
        self.assertEqual((result['offset'], result['length'], result['reason']), (0x2010, 16, 'nlistEntry'))
        image = parser.SparseImage(layout, [(0, header), (0x2104, full[0x2104:0x2108]),
                                           (0x2010, full[0x2010:0x2020])], UUID)
        result = image.resolve_indirect(0x40c)
        self.assertEqual((result['offset'], result['reason']), (0x2046, 'symbolString'))

    def test_local_absolute_invalid_indices_and_unaligned_stubs_fail(self):
        header, full = fixture()
        for value, reason in ((0x80000000, 'localOrAbsoluteIndirect'), (0x40000000, 'localOrAbsoluteIndirect'),
                              (2, 'symbolIndexOutOfBounds')):
            mutated = bytearray(full); struct.pack_into('<I', mutated, 0x2100, value)
            result = self.image(bytes(mutated)).resolve_indirect(0x400)
            self.assertEqual(result['reason'], reason)
            self.assertNotEqual(result['state'], 'resolved')
        self.assertEqual(self.image().resolve_indirect(0x401)['reason'], 'stubAlignment')

    def test_encrypted_data_is_never_interpreted(self):
        result = self.image(encrypted=(0x2100, 4)).resolve_indirect(0x400)
        self.assertEqual((result['state'], result['reason']), ('unsupported', 'encryptedRange'))
        result = self.image(encrypted=(0x600, 0x100)).resolve_pointer_string(0x1000)
        self.assertEqual(result['reason'], 'encryptedRange')

    def test_no_nul_and_invalid_utf8_are_explicit(self):
        header, full = fixture()
        data = bytearray(full); data[0x2041:0x20c0] = b'x' * 127
        self.assertEqual(self.image(bytes(data)).resolve_indirect(0x400)['reason'], 'unterminatedString')
        data = bytearray(full); data[0x600:0x700] = b'x' * 256
        self.assertEqual(self.image(bytes(data)).resolve_pointer_string(0x1000, max_length=256)['reason'], 'unterminatedString')
        data = bytearray(full); data[0x600:0x602] = b'\xff\0'
        self.assertEqual(self.image(bytes(data)).resolve_pointer_string(0x1000)['reason'], 'invalidUTF8')

    def test_overlap_conflict_bounds_and_identical_overlap(self):
        header, full = fixture(); layout = parser.parse_layout(header, SIZE)
        with self.assertRaisesRegex(ValueError, 'overlap'):
            parser.SparseImage(layout, [(0, header), (4, b'wrong')], UUID)
        with self.assertRaisesRegex(ValueError, 'bounds'):
            parser.SparseImage(layout, [(SIZE, b'x')], UUID)
        image = parser.SparseImage(layout, [(0, full), (0x2100, full[0x2100:0x2108])], UUID)
        self.assertEqual(image.resolve_indirect(0x400)['symbol'], '_one')

    def test_chained_pointer_and_nonundefined_nlist_are_not_guessed(self):
        self.assertEqual(self.image(chained=True).resolve_pointer_string(0x1000)['reason'], 'chainedHeaderBounds')
        header, full = fixture(); data = bytearray(full); data[0x2004] = 0x0f
        self.assertEqual(self.image(bytes(data)).resolve_indirect(0x400)['reason'], 'notUndefinedExternalSymbol')

    def test_function_starts_gives_exact_next_boundary_and_not_inside_target(self):
        result = self.image().resolve_function_bounds(BASE + 0x320)
        self.assertEqual((result['state'], result['offset'], result['length']), ('resolved', 0x320, 0x30))
        self.assertEqual(result['boundary_source'], 'nextFunctionStart')
        self.assertFalse(result['runtimeABIValidated'])
        self.assertEqual(self.image().resolve_function_bounds(BASE + 0x321)['reason'], 'targetNotFunctionStart')
        self.assertEqual(self.image().resolve_function_bounds(BASE + 0x350)['reason'], 'nextFunctionBoundaryUnavailable')

    def test_function_starts_missing_truncated_overflow_and_encrypted(self):
        header, full = fixture(); layout = parser.parse_layout(header, SIZE)
        missing = parser.SparseImage(layout, [(0, header)], UUID).resolve_function_bounds(BASE + 0x300)
        self.assertEqual((missing['state'], missing['offset'], missing['length']), ('missing', 0x2200, 8))
        for value, reason in ((b'\x80' * 8, 'truncatedULEB'), (b'\xff' * 9 + b'\x7f\0', 'ulebOverflow'),
                              (b'\x80\x06\x20', 'missingFunctionStartsTerminator')):
            with self.subTest(reason=reason), self.assertRaisesRegex(ValueError, reason):
                parser.parse_function_starts(value, layout)
        self.assertEqual(self.image(encrypted=(0x2200, 8)).resolve_function_bounds(BASE + 0x300)['reason'], 'encryptedRange')

    def test_large_function_start_table_is_not_arbitrarily_truncated(self):
        header, _ = fixture(); layout = parser.parse_layout(header, SIZE)
        data = b'\x80\x06\x20\x30\0' + b'\0' * (5 * 1024 * 1024 - 5)
        result = parser.parse_function_starts(data, layout)
        self.assertEqual(result['starts'], [BASE + 0x300, BASE + 0x320, BASE + 0x350])
        self.assertEqual(result['encoded_bytes'], 5 * 1024 * 1024)

    def test_symbol_string_offset_outside_table_and_raw_pointer_outside_vm(self):
        header, full = fixture(); data = bytearray(full)
        struct.pack_into('<I', data, 0x2000, 0x80)
        self.assertEqual(self.image(bytes(data)).resolve_indirect(0x400)['reason'], 'symbolStringIndexOutOfBounds')
        data = bytearray(full); struct.pack_into('<Q', data, 0x1000, BASE + 0x4000)
        self.assertEqual(self.image(bytes(data)).resolve_pointer_string(0x1000)['reason'], 'rawPointerUnmapped')

    def test_sparse_missing_gap_does_not_request_already_retained_bytes(self):
        header, full = fixture(); layout = parser.parse_layout(header, SIZE)
        image = parser.SparseImage(layout, [(0, header), (0x2100, full[0x2100:0x2101]),
                                           (0x2102, full[0x2102:0x2104])], UUID)
        result = image.resolve_indirect(0x400)
        self.assertEqual((result['offset'], result['length']), (0x2101, 1))

    def test_objc_new_owner_resolves_instance_and_metaclass_without_old_choices(self):
        # Reusing the instance list for a class method, or a relative field's
        # base for all three fields, must fail these hand-calculated addresses.
        self.assertTrue(hasattr(parser.SparseImage, 'resolve_objc_method'))
        for relative in (False, True):
            header, full = objc_fixture(relative=relative)
            image = parser.SparseImage(parser.parse_layout(header, SIZE), [(0, full)], UUID)
            writer = image.resolve_objc_method(0x1080, 'NewImageCache', 'storeData:forKey:', False)
            getter = image.resolve_objc_method(0x1080, 'NewImageCache', 'sharedImageCache', True)
            self.assertEqual((writer['state'], writer['owner'], writer['abi'], writer['implementationVM']),
                             ('resolved', 'NewImageCache', 'v32@0:8@16@24', BASE+0x300))
            self.assertEqual((getter['state'], getter['abi'], getter['implementationVM']),
                             ('resolved', '@16@0:8', BASE+0x320))
            self.assertEqual(image.resolve_function_bounds(writer['implementationVM'])['length'], 0x20)
            self.assertFalse(writer['runtimeABIValidated'])

    def test_objc_sparse_reports_only_missing_class_or_method_header(self):
        self.assertTrue(hasattr(parser.SparseImage, 'resolve_objc_method'))
        header, full = objc_fixture(); layout = parser.parse_layout(header, SIZE)
        image = parser.SparseImage(layout, [(0, header), (0x1080, full[0x1080:0x1088])], UUID)
        result = image.resolve_objc_method(0x1080, 'NewImageCache', 'storeData:forKey:', False)
        self.assertEqual((result['state'], result['offset'], result['length'], result['reason']),
                         ('missing', 0x1100, 40, 'objcClass'))
        ranges = [(0, header), (0x600, full[0x600:0x60e]), (0x1080, full[0x1080:0x1088]),
                  (0x1100, full[0x1100:0x1128]), (0x1200, full[0x1200:0x1248])]
        result = parser.SparseImage(layout, ranges, UUID).resolve_objc_method(0x1080, 'NewImageCache', 'storeData:forKey:', False)
        self.assertEqual((result['state'], result['offset'], result['length'], result['reason']),
                         ('missing', 0x1300, 8, 'objcMethodListHeader'))

    def test_objc_rejects_wrong_owner_bad_flags_duplicates_and_nontext_imp(self):
        self.assertTrue(hasattr(parser.SparseImage, 'resolve_objc_method'))
        header, full = objc_fixture(); layout = parser.parse_layout(header, SIZE)
        def resolve(payload, owner='NewImageCache'):
            return parser.SparseImage(layout, [(0, payload)], UUID).resolve_objc_method(0x1080, owner, 'storeData:forKey:', False)
        self.assertEqual(resolve(full, 'OldImageCache')['reason'], 'objcOwnerMismatch')
        for flags in (0x40000018, 0x80000018, 25, 0x00010018):
            data = bytearray(full); struct.pack_into('<I', data, 0x1300, flags)
            self.assertEqual(resolve(bytes(data))['state'], 'unsupported')
        data = bytearray(full); struct.pack_into('<I', data, 0x1304, 2)
        data[0x1320:0x1338] = full[0x1308:0x1320]
        self.assertEqual(resolve(bytes(data))['reason'], 'objcMethodAmbiguous')
        data = bytearray(full); struct.pack_into('<Q', data, 0x1318, BASE+0x1200)
        self.assertEqual(resolve(bytes(data))['reason'], 'objcImplementationOutsideText')
        data = bytearray(full); struct.pack_into('<I', data, 0x1304, 4097)
        self.assertEqual(resolve(bytes(data))['reason'], 'objcMethodCountBudget')

    def test_objc_encrypted_or_chained_bytes_are_not_interpreted(self):
        self.assertTrue(hasattr(parser.SparseImage, 'resolve_objc_method'))
        for options, reason in (({'chained': True}, 'chainedHeaderBounds'),
                                ({'encrypted': (0x1300, 8)}, 'encryptedRange')):
            header, full = objc_fixture(**options)
            image = parser.SparseImage(parser.parse_layout(header, SIZE), [(0, full)], UUID)
            self.assertEqual(image.resolve_objc_method(0x1080, 'NewImageCache', 'storeData:forKey:', False)['reason'], reason)

    def test_objc_accepts_default_rr_and_rejects_runtime_class_data(self):
        header, full = objc_fixture(); layout = parser.parse_layout(header, SIZE)
        for class_method, cls, ro in ((False, 0x1100, 0x1200), (True, 0x1140, 0x1280)):
            selector = 'sharedImageCache' if class_method else 'storeData:forKey:'
            def resolve(data):
                return parser.SparseImage(layout, [(0, bytes(data))], UUID).resolve_objc_method(
                    0x1080, 'NewImageCache', selector, class_method)
            data = bytearray(full); struct.pack_into('<Q', data, cls+32, BASE+ro+4)
            self.assertEqual(resolve(data)['state'], 'resolved')
            for bits in (0x8000000000000000, 0x0000010000000000):
                data = bytearray(full); struct.pack_into('<Q', data, cls+32, (BASE+ro)|bits)
                self.assertEqual(resolve(data)['reason'], 'objcClassDataFlags')
            for flags in (1 << 29, 1 << 30, 1 << 31):
                data = bytearray(full); struct.pack_into('<I', data, ro, flags | int(class_method))
                self.assertEqual(resolve(data)['reason'], 'objcRuntimeROFlags')

    def test_objc_requires_declared_classref_slot_and_aligned_method_pointers(self):
        header, full = objc_fixture(); layout = parser.parse_layout(header, SIZE)
        data = bytearray(full); struct.pack_into('<Q', data, 0x2110, BASE+0x1100)
        for offset in (0x2110, 0x1088):
            result = parser.SparseImage(layout, [(0, bytes(data))], UUID).resolve_objc_method(
                offset, 'NewImageCache', 'storeData:forKey:')
            self.assertEqual(result['reason'], 'objcClassrefSection')
        data = bytearray(full); data[0x1304:0x1324] = full[0x1300:0x1320]
        struct.pack_into('<Q', data, 0x1220, BASE+0x1304)
        result = parser.SparseImage(layout, [(0, bytes(data))], UUID).resolve_objc_method(
            0x1080, 'NewImageCache', 'storeData:forKey:')
        self.assertEqual(result['reason'], 'objcMethodListAlignment')
        header, full = objc_fixture(relative=True); layout = parser.parse_layout(header, SIZE)
        data = bytearray(full); struct.pack_into('<Q', data, 0x10a4, BASE+0x620)
        struct.pack_into('<i', data, 0x1308, 0x10a4-0x1308)
        result = parser.SparseImage(layout, [(0, bytes(data))], UUID).resolve_objc_method(
            0x1080, 'NewImageCache', 'storeData:forKey:')
        self.assertEqual(result['reason'], 'objcSelectorReferenceAlignment')

    def test_objc_null_relative_types_is_not_a_string_pointer(self):
        header, full = objc_fixture(relative=True); data = bytearray(full)
        struct.pack_into('<i', data, 0x130c, 0)
        result = parser.SparseImage(parser.parse_layout(header, SIZE), [(0, bytes(data))], UUID).resolve_objc_method(
            0x1080, 'NewImageCache', 'storeData:forKey:')
        self.assertEqual(result['reason'], 'objcMethodTypesUnavailable')


def qq_evidence(folder):
    """显式传入的已有证据目录；测试工具读取，解析核心无路径接口。"""
    folder = folder.resolve(strict=True)
    data = json.loads((folder / 'technical-inputs.json').read_text(encoding='utf-8-sig'))
    header = (folder / 'qq-header.bin').read_bytes()
    if hashlib.sha256(header).hexdigest() != '71b8b998e0b84515211c14a7b4c8baa1db7e39af745ff87e92714063994f8c6f':
        raise AssertionError('QQ header source hash mismatch')
    # The retained header declares the file-backed extent; this is a lower bound,
    # not a claimed independent stat or complete executable SHA.
    end = 0; cursor = 32
    for _ in range(struct.unpack_from('<I', header, 16)[0]):
        command, size = struct.unpack_from('<II', header, cursor)
        if command == 0x19:
            off, length = struct.unpack_from('<QQ', header, cursor + 40); end = max(end, off + length)
        cursor += size
    ranges = []
    for row in data['retainedFileRanges']:
        path = folder / 'objects' / (row['sha256'] + '.bin')
        payload = path.read_bytes()
        if len(payload) != row['length'] or hashlib.sha256(payload).hexdigest() != row['sha256']:
            raise AssertionError('QQ retained object changed')
        ranges.append((row['offset'], payload))
    image = parser.SparseImage(parser.parse_layout(header, end), ranges, data['identity']['uuid'])
    results = [image.resolve_indirect(offset) for offset in (0x18acd270, 0x18ac97e4)]
    for result, expected in zip(results, (0x265c60c4, 0x265c4d40)):
        if (result['state'], result['offset'], result['length'], result['reason']) != ('missing', expected, 4, 'indirectEntry'):
            raise AssertionError(result)
    print(json.dumps({'scope': 'retainedQQTechnicalBytes', 'ranges': len(ranges),
                      'fileSizeBasis': 'headerDeclaredFileExtentLowerBound', 'results': results,
                      'runtimeABIValidated': False}, ensure_ascii=True))


if __name__ == '__main__':
    args = argparse.ArgumentParser(); args.add_argument('--qq-evidence', type=Path)
    options, remaining = args.parse_known_args()
    suite = unittest.defaultTestLoader.loadTestsFromTestCase(TechnicalMachOTests)
    result = unittest.TextTestRunner(verbosity=2).run(suite)
    if not result.wasSuccessful():
        raise SystemExit(1)
    if options.qq_evidence:
        qq_evidence(options.qq_evidence)
    print('PASS: local byte parser only; runtimeABIValidated=false; no device or image execution.')
