"""真实 Mach-O 字节回放；合成夹具不作为手机或运行时契约证据。

新文件，无旧版本。测试拦截越界导出、伪造类归属、漏验名称和失败后丢弃证据。
"""
import base64
import hashlib
from pathlib import Path
import struct
import sys
import unittest

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'scripts'))
from device_collection_sources.technical_macho import SparseImage, parse_layout
from private_dynamic_profiles import BATCH_TARGETS, get_profile, profile_digest
from test_private_dynamic_targets import multi_owner_fixture

BASE = 0x100000000
try:
    import private_shell_receipt as consumer
except ModuleNotFoundError:
    consumer = None


class AllowedRangeTests(unittest.TestCase):
    def test_large_chain_union_preserves_gaps_and_exact_export_boundaries(self):
        allowed = {(1000 + index * 8, 8) for index in range(69084)}
        allowed.update(((996, 8), (1004, 4), (553676, 12), (553684, 12)))
        intervals = consumer._allowed_intervals(allowed)
        # The first run ends at 553672; four missing bytes must remain missing.
        for offset, length, expected in ((996, 552676, True), (995, 1, False),
                                         (553671, 1, True), (553671, 2, False),
                                         (553672, 4, False), (553676, 20, True),
                                         (553695, 1, True), (553695, 2, False)):
            with self.subTest(offset=offset, length=length):
                self.assertEqual(consumer._within_allowed(offset, length, intervals), expected)
        for index in range(1990):
            self.assertTrue(consumer._within_allowed(1000 + index * 8, 8, intervals))


def range_line(offset, data):
    return '|'.join(('RANGE', str(offset), str(len(data)), hashlib.sha256(data).hexdigest(),
                     base64.b64encode(data).decode('ascii')))


def shell_fixture(*, profile_id='qq-current', relative=False, unrelated=False,
                  padded_starts=0):
    profile = get_profile(profile_id)
    wanted = {(row['owner'], row['selector'], row['classMethod']) for row in profile['methods']}
    rows = [(row['owner'], row['selector'], row['classMethod'], '@16@0:8')
            for row in profile['methods']]
    if unrelated:
        rows.insert(0, (rows[0][0], 'unrelatedPrivateSelector', False, 'v16@0:8'))
        rows.append(('UnrelatedOwner', 'unrelatedOtherMethod', False, 'v16@0:8'))
    full = bytearray(multi_owner_fixture(rows, file_type=profile['fileType'], relative=relative))
    if padded_starts:
        cursor = 32
        while cursor < 32 + struct.unpack_from('<I', full, 20)[0]:
            command, size = struct.unpack_from('<II', full, cursor)
            if command == 0x26:
                struct.pack_into('<I', full, cursor + 12, padded_starts)
            if command == 0x19 and full[cursor+8:cursor+18] == b'__LINKEDIT':
                struct.pack_into('<Q', full, cursor + 32, padded_starts)
                struct.pack_into('<Q', full, cursor + 48, padded_starts)
            cursor += size
        full.extend(bytes(0xb000 + padded_starts - len(full)))
    full = bytes(full)
    header = full[:32 + struct.unpack_from('<I', full, 20)[0]]
    layout = parse_layout(header, len(full))
    lines = [f'CKSHELL|1|{profile_id}|{profile_digest(profile)}|{len(full)}']
    ranges = []
    scans = []
    def read(offset, length):
        data = full[offset:offset+length]
        ranges.append((offset, data))
        lines.append(range_line(offset, data))
    def string(offset):
        end = full.index(b'\0', offset) + 1
        read(offset, end-offset)
        return full[offset:end-1].decode('ascii')
    read(0, len(header))
    for section in layout['sections']:
        if section['name'] in ('__objc_classname', '__objc_const', '__objc_data',
                               '__objc_classlist', '__objc_methname', '__objc_selrefs'):
            scans.append((section['name'], section['offset'], section['size']))
    scans += [('functionStarts', layout['function_starts']['offset'],
               layout['function_starts']['length']), ('header', 0, len(header))]
    for name, offset, length in scans:
        lines.append(f'SCAN|{name}|{offset}|{length}|-|0')
    owners = list(dict.fromkeys(row[0] for row in rows))
    selected_names = {row['selector'] for row in profile['methods']}
    expected = []
    for owner in dict.fromkeys(row['owner'] for row in profile['methods']):
        index = owners.index(owner)
        cls, ro = 0x2100 + index * 80, 0x3000 + index * 144
        slot = 0x2000 + index * 8
        lines.append(f'OWNER|{owner}|{BASE+cls}|{BASE+slot}')
        read(slot, 8)
        read(cls, 40)
        read(ro, 72)
        name = struct.unpack_from('<Q', full, ro+24)[0]-BASE
        string(name)
        for meta in (False, True):
            if not any(row[0] == owner and row[2] == meta for row in wanted):
                continue
            target_ro = ro+72 if meta else ro
            if meta:
                read(cls+40, 40)
                read(target_ro, 72)
            table_vm = struct.unpack_from('<Q', full, target_ro+32)[0]
            if not table_vm:
                continue
            table = table_vm-BASE
            flags, count = struct.unpack_from('<II', full, table)
            stride = flags & 0xffff
            read(table, 8)
            read(table+8, count*stride)
            for ordinal in range(count):
                entry = table+8+ordinal*stride
                if relative:
                    name_delta, type_delta, imp_delta = struct.unpack_from('<iii', full, entry)
                    ref = entry+name_delta
                    name_vm = struct.unpack_from('<Q', full, ref)[0]
                    type_vm, imp_vm = BASE+entry+4+type_delta, BASE+entry+8+imp_delta
                else:
                    name_vm, type_vm, imp_vm = struct.unpack_from('<QQQ', full, entry)
                selector = full[name_vm-BASE:full.index(b'\0', name_vm-BASE)].decode('ascii')
                if selector not in selected_names:
                    continue
                lines.append(f'SELECTOR|{selector}|{name_vm}')
                string(name_vm-BASE)
                if relative:
                    lines.append(f'SELREF|{BASE+ref}|{name_vm}')
                    read(ref, 8)
                if (owner, selector, meta) not in wanted:
                    continue
                abi = string(type_vm-BASE)
                offset = imp_vm-BASE
                read(offset, 16)
                expected.append(dict(owner=owner, selector=selector, classMethod=meta,
                                     methodEntryVM=BASE+entry, implementationVM=imp_vm,
                                     offset=offset, length=16, abi=abi))
    starts = layout['function_starts']
    read(starts['offset'], starts['length'])
    for method in expected:
        fields = [method['owner'], method['selector'], str(int(method['classMethod']))]
        fields += [str(method[key]) for key in ('methodEntryVM', 'implementationVM', 'offset', 'length', 'abi')]
        lines.append('METHOD|' + '|'.join(fields))
    read(0, len(header))
    lines += ['STATUS|complete', f'BUDGET|{sum(row[2] for row in scans)}|{sum(len(data) for _, data in ranges)}']
    return lines, full, layout, expected


def raw(lines):
    return ('\n'.join(lines)+'\n').encode('ascii')


class ShellReceiptTests(unittest.TestCase):
    def setUp(self):
        self.assertIsNotNone(consumer, 'shell receipt consumer must exist')

    def test_absolute_and_relative_target_chains_keep_unrelated_bytes_unexported(self):
        for relative in (False, True):
            with self.subTest(relative=relative):
                lines, _, _, expected = shell_fixture(relative=relative, unrelated=True)
                result = consumer.consume(raw(lines), process_exit=0, profile_id='qq-current')
                self.assertEqual(result['state'], 'collectedWithinDeclaredScope', result['gaps'])
                self.assertEqual(len(result['methods']), 10)
                self.assertEqual({(row['owner'], row['selector'], row['classMethod']) for row in result['methods']},
                                 {(row['owner'], row['selector'], row['classMethod']) for row in expected})
                self.assertEqual(result['methods'][0]['length'], 16)
                self.assertFalse(result['runtimeABIValidated'])
                self.assertFalse(result['contractValidated'])
                self.assertEqual(result['ownerUniquenessSource'], 'scannerDeclaredFullSectionScan')
                self.assertTrue(result['scans'])

    def test_all_current_profiles_are_bound_to_the_same_catalog(self):
        for target, count in zip(BATCH_TARGETS, (42, 10, 29)):
            with self.subTest(target=target):
                lines, _, _, _ = shell_fixture(profile_id=target)
                result = consumer.consume(raw(lines), process_exit=0, profile_id=target)
                self.assertEqual(result['state'], 'collectedWithinDeclaredScope', result['gaps'])
                self.assertEqual(len(result['methods']), count)

    def test_five_megabyte_function_table_is_replayed_under_export_budget(self):
        lines, _, _, _ = shell_fixture(padded_starts=5*1024*1024)
        result = consumer.consume(raw(lines), process_exit=0, profile_id='qq-current')
        self.assertEqual(result['state'], 'collectedWithinDeclaredScope', result['gaps'])
        self.assertGreater(result['exportBytes'], 5*1024*1024)
        self.assertLess(result['exportBytes'], 8*1024*1024)

    def test_forged_slot_pointer_cannot_claim_owner(self):
        lines, _, _, _ = shell_fixture()
        lines = [line.replace(f'|{BASE+0x2000}', f'|{BASE+0x2008}') if line.startswith('OWNER|') else line
                 for line in lines]
        result = consumer.consume(raw(lines), process_exit=0, profile_id='qq-current')
        self.assertEqual(result['state'], 'partial')
        self.assertEqual(result['methods'], [])
        self.assertTrue(any('owner' in gap.lower() for gap in result['gaps']))

    def test_wrong_method_claim_keeps_other_verified_methods(self):
        lines, _, _, _ = shell_fixture()
        index = next(i for i, line in enumerate(lines) if line.startswith('METHOD|'))
        fields = lines[index].split('|')
        fields[-1] = 'v16@0:8'
        lines[index] = '|'.join(fields)
        result = consumer.consume(raw(lines), process_exit=0, profile_id='qq-current')
        self.assertEqual(result['state'], 'partial')
        self.assertEqual(len(result['methods']), 9)
        self.assertTrue(any('methodClaimMismatch' in gap for gap in result['gaps']))

    def test_nonzero_exit_and_truncated_terminal_preserve_verified_methods(self):
        lines, _, _, _ = shell_fixture()
        for content, code in ((raw(lines), 137), (raw(lines[:-2])+b'STAT', None)):
            with self.subTest(code=code):
                result = consumer.consume(content, process_exit=code, profile_id='qq-current')
                self.assertEqual(result['state'], 'partial')
                self.assertEqual(len(result['methods']), 10)
                self.assertTrue(result['gaps'])

    def test_omitted_scan_or_final_header_prevents_complete(self):
        lines, _, _, _ = shell_fixture()
        variants = [
            [line for line in lines if not line.startswith('SCAN|__objc_methname|')],
            lines[:-3] + lines[-2:],
        ]
        for content in variants:
            with self.subTest(records=len(content)):
                result = consumer.consume(raw(content), process_exit=0, profile_id='qq-current')
                self.assertEqual(result['state'], 'partial')
                self.assertEqual(len(result['methods']), 10)

    def test_final_header_alone_does_not_prove_before_after_identity(self):
        lines, _, _, _ = shell_fixture()
        index = next(i for i, line in enumerate(lines) if line.startswith('RANGE|0|'))
        del lines[index]
        result = consumer.consume(raw(lines), process_exit=0, profile_id='qq-current')
        self.assertEqual(result['state'], 'partial')
        self.assertIn('missingInitialHeaderCheck', result['gaps'])

    def test_catalog_class_name_in_gap_keeps_partial_evidence(self):
        lines, _, _, _ = shell_fixture()
        lines = lines[:-2] + ['GAP|class-not-found-SDImageCache'] + lines[-2:]
        result = consumer.consume(raw(lines), process_exit=0, profile_id='qq-current')
        self.assertEqual(result['state'], 'partial')
        self.assertEqual(len(result['methods']), 10)

    def test_two_entries_for_same_selector_at_different_name_addresses_are_ambiguous(self):
        lines, full, _, _ = shell_fixture()
        content = list(lines)
        selector_lines = [line for line in content if line.startswith('SELECTOR|')]
        original = next(line for line in selector_lines if line.startswith('SELECTOR|init|'))
        other = next(line for line in selector_lines if line.startswith('SELECTOR|cachePathForKey:|'))
        other_vm = int(other.split('|')[2])
        # 两个不同 selector 地址现在都存 init；第二项仍属于同一 own-method 表。
        replacement = b'init\0'
        content = [line for line in content if line != other and not line.startswith(f'RANGE|{other_vm-BASE}|')]
        content.insert(-2, f'SELECTOR|init|{other_vm}')
        content.insert(-2, range_line(other_vm-BASE, replacement))
        result = consumer.consume(raw(content), process_exit=0, profile_id='qq-current')
        self.assertEqual(result['state'], 'partial')
        self.assertTrue(any('methodAmbiguous' in gap for gap in result['gaps']))

    def test_receipt_identity_hash_and_catalog_scope_fail_closed(self):
        lines, _, _, _ = shell_fixture()
        corruptions = [
            [lines[0].replace(profile_digest(get_profile('qq-current')), '0'*64)] + lines[1:],
            [lines[0].replace('qq-current', 'jd-current')] + lines[1:],
            [line.replace('SELECTOR|init|', 'SELECTOR|secretName|') for line in lines],
        ]
        for content in corruptions:
            with self.subTest(first=content[0]):
                with self.assertRaises(ValueError):
                    consumer.consume(raw(content), process_exit=0, profile_id='qq-current')
        changed = lines.copy()
        index = next(i for i, line in enumerate(changed) if line.startswith('RANGE|'))
        fields = changed[index].split('|'); fields[3] = '0'*64
        changed[index] = '|'.join(fields)
        with self.assertRaisesRegex(ValueError, 'rangeDigest'):
            consumer.consume(raw(changed), process_exit=0, profile_id='qq-current')

    def test_hex_target_ranges_share_audit_and_budget_with_base64_table(self):
        lines, _, layout, _ = shell_fixture(relative=True, unrelated=True)
        starts_offset = layout['function_starts']['offset']
        converted = []
        for line in lines:
            parts = line.split('|')
            if parts[0] == 'RANGE' and int(parts[1]) != starts_offset:
                data = base64.b64decode(parts[4])
                line = '|'.join(('HEX', parts[1], parts[2], data.hex()))
            converted.append(line)
        result = consumer.consume(raw(converted), process_exit=0, profile_id='qq-current')
        self.assertEqual(result['state'], 'collectedWithinDeclaredScope', result['gaps'])
        self.assertEqual(len(result['methods']), 10)
        self.assertTrue(all(len(row['sha256']) == 64 for row in result['ranges']))
        index = next(i for i, line in enumerate(converted) if line.startswith('HEX|'))
        corrupted = converted.copy()
        corrupted[index] += '00'
        with self.assertRaisesRegex(ValueError, 'hexLength'):
            consumer.consume(raw(corrupted), process_exit=0, profile_id='qq-current')

    def test_hex_cannot_bypass_export_limit_or_claim_non_hex_bytes(self):
        lines, _, _, _ = shell_fixture()
        for line in (f'HEX|0|{8*1024*1024+1}|00', 'HEX|0|2|00gg'):
            with self.subTest(line=line), self.assertRaises(ValueError):
                consumer.consume(raw(lines[:-2]+[line]+lines[-2:]), process_exit=0, profile_id='qq-current')

    def test_repeated_body_exports_cannot_bypass_total_function_budget(self):
        lines, full, _, _ = shell_fixture()
        body = range_line(0x1000, full[0x1000:0x1010])
        content = lines[:-2] + [body]*4096 + lines[-2:]
        result = consumer.consume(raw(content), process_exit=0, profile_id='qq-current')
        self.assertEqual(result['state'], 'partial')
        self.assertIn('functionTotalByteBudget', result['gaps'])

    def test_scan_bytes_report_repeated_reads_and_distinguish_unique_sections(self):
        lines, _, _, _ = shell_fixture()
        fields = lines[-1].split('|')
        unique = int(fields[1])
        fields[1] = str(unique+4096)
        lines[-1] = '|'.join(fields)
        result = consumer.consume(raw(lines), process_exit=0, profile_id='qq-current')
        self.assertEqual(result['state'], 'collectedWithinDeclaredScope', result['gaps'])
        self.assertEqual(result['scanBytes'], unique+4096)
        self.assertEqual(result['uniqueScannedSectionBytes'], unique)

    def test_out_of_scope_bytes_scan_and_budget_are_rejected(self):
        lines, full, _, _ = shell_fixture()
        variants = [
            lines[:-2]+[range_line(0x800, full[0x800:0x820])]+lines[-2:],
            lines[:-2]+['SCAN|wholeImage|0|49152|-|0']+lines[-2:],
            lines[:-1]+[f'BUDGET|{128*1024*1024+1}|0'],
        ]
        for content in variants:
            with self.subTest(record=content[-2][:80]):
                try:
                    result = consumer.consume(raw(content), process_exit=0, profile_id='qq-current')
                except ValueError:
                    continue
                self.assertEqual(result['state'], 'partial')
                self.assertTrue(any('Source' in gap or 'Budget' in gap or 'budget' in gap for gap in result['gaps']))

    def test_selector_and_selref_pins_must_match_exported_bytes(self):
        lines, _, _, _ = shell_fixture(relative=True, unrelated=True)
        for kind in ('SELECTOR', 'SELREF'):
            content = lines.copy()
            index = next(i for i, line in enumerate(content) if line.startswith(kind+'|'))
            fields = content[index].split('|'); fields[-1] = str(int(fields[-1])+1)
            content[index] = '|'.join(fields)
            result = consumer.consume(raw(content), process_exit=0, profile_id='qq-current')
            self.assertEqual(result['state'], 'partial')
            self.assertTrue(any('selector' in gap.lower() or 'selref' in gap.lower() for gap in result['gaps']))


class SharedSelectorReferencePinTests(unittest.TestCase):
    def test_relative_target_can_skip_unrelated_missing_selref_but_not_accept_wrong_pin(self):
        lines, full, layout, _ = shell_fixture(relative=True, unrelated=True)
        ranges = []
        refs = []
        selector_vm = None
        for line in lines:
            fields = line.split('|')
            if fields[0] == 'RANGE':
                ranges.append((int(fields[1]), base64.b64decode(fields[4])))
            if fields[:2] == ['SELECTOR', 'init']:
                selector_vm = int(fields[2])
        for line in lines:
            fields = line.split('|')
            if fields[0] == 'SELREF' and int(fields[2]) == selector_vm:
                refs.append(int(fields[1]))
        image = SparseImage(layout, ranges, layout['uuid'])
        kwargs = dict(selector_name_vm=selector_vm, selector_reference_vms=refs)
        try:
            result = image.resolve_objc_method_from_class(BASE+0x2100, 'SDImageCache', 'init', False, **kwargs)
        except TypeError as error:
            self.fail('shared resolver lacks bounded selector reference pins: '+str(error))
        self.assertEqual(result['state'], 'resolved', result)
        self.assertEqual(result['implementationVM'], BASE+0x1030)
        many = image.resolve_objc_method_from_class(BASE+0x2100, 'SDImageCache', 'init', False,
            selector_name_vm=selector_vm, selector_reference_vms=refs+[BASE+0x100000+index*8 for index in range(4096)])
        self.assertEqual(many['state'], 'resolved', many)
        bad = image.resolve_objc_method_from_class(BASE+0x2100, 'SDImageCache', 'init', False,
            selector_name_vm=selector_vm, selector_reference_vms=[BASE+0xa000])
        self.assertNotEqual(bad['state'], 'resolved')


if __name__ == '__main__':
    unittest.main()
