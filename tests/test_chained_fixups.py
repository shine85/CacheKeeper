"""自有链格式读取器测试；合成字节不代表任何 APP 已适配。新文件，无旧版本。"""
import importlib
from pathlib import Path
import struct
import sys
import os
import shutil
import subprocess
import tempfile
import unittest
from host_shell_environment import HOST_TOOLS_PREFIX, shell_environment

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'scripts'))


def payload(fmt=6, *, start=16, segment_offset=4096):
    record = struct.pack('<IHHQIHH', 24, 4096, fmt, segment_offset, 0, 1, start)
    return struct.pack('<7I', 0, 28, 64, 64, 0, 1, 0) + struct.pack('<3I', 2, 0, 12) + record


def chained_image(fmt=6, *, relative=False, class_count=8):
    sys.path.insert(0, str(ROOT / 'tests'))
    from test_private_dynamic_reader import dynamic_fixture, BASE
    from device_collection_sources.technical_macho import parse_layout
    image, meta = dynamic_fixture(chained=True, relative=relative, class_count=class_count)
    data = bytearray(image); layout = parse_layout(meta['header'], len(data))
    seg = layout['segments'][1]; start = seg['file_offset']; length = seg['file_size']
    pointers = []
    for at in range(start, start+length-7, 8):
        target = struct.unpack_from('<Q', data, at)[0]
        if BASE+0x1000 <= target < BASE+len(data):
            pointers.append(at)
    page_count = (length+4095)//4096; first = [65535]*page_count
    for page in range(page_count):
        members = [at for at in pointers if (at-start)//4096 == page]
        if not members:
            continue
        first[page] = (members[0]-start)%4096
        for index, at in enumerate(members):
            target = struct.unpack_from('<Q', data, at)[0]
            if fmt == 6:
                target -= BASE
            nxt = (members[index+1]-at)//4 if index+1 < len(members) else 0
            struct.pack_into('<Q', data, at, target | nxt << 51)
    record = struct.pack('<IHHQIH', 22+page_count*2, 4096, fmt,
                         seg['vm_address']-BASE, 0, page_count)+struct.pack('<'+'H'*page_count, *first)
    blob_size = 44+len(record)
    blob = struct.pack('<7I', 0, 28, blob_size, blob_size, 0, 1, 0)+struct.pack('<4I', 3, 0, 16, 0)+record
    chain = layout['chained_fixups']['offset']; data[chain:chain+len(blob)] = blob
    command = data.find(struct.pack('<II', 0x80000034, 16), 32, len(meta['header']))
    struct.pack_into('<I', data, command+12, len(blob))
    meta.update(chain=chain, pointers=pointers)
    return bytes(data), meta


class ChainedTests(unittest.TestCase):
    def parser(self):
        return importlib.import_module('device_collection_sources.technical_chained')

    def layout(self):
        return {'file_size': 12288, 'segments': [
            {'name': '__TEXT', 'vm_address': 0x100000000, 'vm_size':4096, 'file_offset':0, 'file_size':4096},
            {'name': '__DATA', 'vm_address': 0x100001000, 'vm_size':4096, 'file_offset':4096, 'file_size':4096}]}

    def test_offset_and_absolute_rebase_and_four_byte_next(self):
        mod = self.parser()
        for fmt in (2, 6):
            info = mod.parse_starts(payload(fmt), self.layout())
            self.assertEqual(info['pages'][4096]['starts'], [16])
            target = 0x100001234 if fmt == 2 else 0x1234
            self.assertEqual(mod.decode_pointer(target | (3 << 51), fmt, 0x100000000),
                             {'value': 0x100001234, 'next': 12, 'bind': False})

    def test_unknown_auth_format_bind_and_reserved_fail_explicitly(self):
        mod = self.parser()
        for fmt in (1, 9, 12, 999):
            with self.subTest(fmt=fmt), self.assertRaisesRegex(ValueError, 'FormatUnsupported'):
                mod.parse_starts(payload(fmt), self.layout())
        self.assertTrue(mod.decode_pointer(1 << 63, 6, 0)['bind'])
        with self.assertRaisesRegex(ValueError, 'Reserved'):
            mod.decode_pointer(1 << 44, 6, 0)
        with self.assertRaisesRegex(ValueError, 'Tagged'):
            mod.decode_pointer(1 << 36, 6, 0)

    def test_truncated_and_segment_mismatch_and_page_bounds_rejected(self):
        mod = self.parser()
        for data in (payload()[:-1], payload(start=4092), payload(segment_offset=0), payload(start=0x8000)):
            with self.subTest(data=data), self.assertRaises(ValueError):
                mod.parse_starts(data, self.layout())

    def test_sparse_chain_membership_and_missing_predecessor_are_not_guessed(self):
        from device_collection_sources.technical_macho import SparseImage, parse_layout
        sys.path.insert(0, str(ROOT / 'tests'))
        from test_private_dynamic_reader import dynamic_fixture, BASE
        image, metadata = dynamic_fixture(chained=True)
        raw = bytearray(image)
        header = metadata['header']
        layout = parse_layout(header, len(raw))
        chain = layout['chained_fixups']['offset']
        data_segment = layout['segments'][1]
        record = struct.pack('<IHHQIHH', 24, 4096, 6, data_segment['vm_address']-BASE, 0, 1, 0)
        blob = struct.pack('<7I', 0, 28, 68, 68, 0, 1, 0) + struct.pack('<4I', 3, 0, 16, 0) + record
        raw[chain:chain+len(blob)] = blob
        command = raw.find(struct.pack('<II', 0x80000034, 16), 32, len(header))
        struct.pack_into('<I', raw, command+12, len(blob))
        first = data_segment['file_offset']; second = first+8
        struct.pack_into('<Q', raw, first, (2 << 51) | 0x1234)
        struct.pack_into('<Q', raw, second, 0x2345)
        layout = parse_layout(bytes(raw[:len(header)]), len(raw))
        sparse = SparseImage(layout, [(0, bytes(raw))], layout['uuid'])
        self.assertEqual(sparse.resolve_pointer(second)['value'], BASE+0x2345)
        missing = SparseImage(layout, [(0, bytes(raw[:len(header)])), (chain, blob),
                                      (second, bytes(raw[second:second+8]))], layout['uuid'])
        self.assertEqual(missing.resolve_pointer(second)['state'], 'missing')
        struct.pack_into('<Q', raw, second, 1 << 63)
        bound = SparseImage(layout, [(0, bytes(raw))], layout['uuid'])
        self.assertEqual(bound.resolve_pointer(second)['reason'], 'chainedBindUnsupported')

    def test_own_class_method_does_not_require_metaclass_isa_binding(self):
        from device_collection_sources.technical_macho import SparseImage, parse_layout
        data, meta = chained_image()
        from test_private_dynamic_reader import BASE, OWNER
        raw = bytearray(data)
        # A root-metaclass import is unrelated to this owner's own method list.
        old = struct.unpack_from('<Q', raw, meta['meta'])[0]
        struct.pack_into('<Q', raw, meta['meta'], (old & (4095 << 51)) | (1 << 63) | 7)
        layout = parse_layout(bytes(raw), len(raw))
        image = SparseImage(layout, [(0, bytes(raw))], layout['uuid'])
        cls = BASE + meta['classdata'] + 7 * 40
        result = image.resolve_objc_method_from_class(cls, OWNER, 'sharedImageCache', True)
        self.assertEqual(result['state'], 'resolved', result)
        self.assertEqual(result['implementationVM'], BASE + 0x1000)
        self.assertEqual(result['abi'], '@16@0:8')

    def test_required_class_metaclass_and_method_bindings_remain_rejected(self):
        from device_collection_sources.technical_macho import SparseImage, parse_layout
        data, meta = chained_image()
        from test_private_dynamic_reader import BASE, OWNER
        cls = meta['classdata'] + 7 * 40
        entry = meta['expected'][0]['entryVM'] - BASE
        for offset in (cls, cls + 32, meta['meta'] + 32,
                       meta['meta_ro'] + 24, meta['meta_ro'] + 32,
                       entry, entry + 8, entry + 16):
            with self.subTest(offset=offset):
                raw = bytearray(data)
                old = struct.unpack_from('<Q', raw, offset)[0]
                struct.pack_into('<Q', raw, offset, (old & (4095 << 51)) | (1 << 63) | 7)
                layout = parse_layout(bytes(raw), len(raw))
                image = SparseImage(layout, [(0, bytes(raw))], layout['uuid'])
                result = image.resolve_objc_method_from_class(BASE + cls, OWNER, 'sharedImageCache', True)
                self.assertEqual(result['reason'], 'chainedBindUnsupported', result)

    def shell(self, data, *, record_start=None):
        from private_shell_reader import build_script
        from native_test_batch import _run_process
        (ROOT / 'tmp').mkdir(exist_ok=True)
        with tempfile.TemporaryDirectory(dir=ROOT / 'tmp', prefix='chained-test-') as folder:
            path = Path(folder); (path / 'image').write_bytes(data); (path / 'output').mkdir()
            script = build_script('jd-r4')
            if record_start is not None:
                self.assertIn('record_count=0', script)
                script = script.replace('record_count=0', 'record_count='+str(record_start), 1)
            (path / 'read.sh').write_text(script, encoding='utf-8', newline='\n')
            result = _run_process([shutil.which('bash'), '--noprofile', '--norc', '-c',
                                   HOST_TOOLS_PREFIX + 'exec bash read.sh image output jd-r4'],
                                  cwd=path, env=shell_environment(), timeout=60)
            return result, (path / 'output/receipt.txt').read_bytes()

    def test_real_shell_roundtrip_offset_and_absolute_chains(self):
        from private_shell_receipt import consume
        for fmt, relative in ((2, False), (6, False), (6, True)):
            with self.subTest(fmt=fmt, relative=relative):
                data, _ = chained_image(fmt, relative=relative)
                result, receipt = self.shell(data)
                self.assertEqual(result.returncode, 0, result.stderr+receipt[-800:].decode())
                report = consume(receipt, process_exit=0, profile_id='jd-r4')
                self.assertEqual(report['state'], 'collectedWithinDeclaredScope', report['gaps'])
                self.assertEqual(len(report['methods']), 3)

    def test_real_shell_rejects_unknown_format_and_bad_next(self):
        for kind in ('format', 'next', 'bound-owner'):
            data, meta = chained_image(); raw = bytearray(data)
            if kind == 'format':
                struct.pack_into('<H', raw, meta['chain']+44+6, 12)
            elif kind == 'next':
                at = meta['pointers'][0]
                struct.pack_into('<Q', raw, at, (4095 << 51) | 0x1234)
            else:
                at = meta['classdata']+7*40+32
                value = struct.unpack_from('<Q', raw, at)[0]
                struct.pack_into('<Q', raw, at, (value & (4095 << 51)) | (1 << 63))
            result, receipt = self.shell(bytes(raw))
            self.assertNotEqual(result.returncode, 0)
            self.assertNotIn(b'METHOD|', receipt)
            self.assertTrue(b'chained' in receipt or b'STATUS|class-not-found' in receipt)

    def test_page_crossing_preserves_proofs_and_sparse_consumer_rejects_missing_proof(self):
        from private_shell_receipt import consume
        data, _ = chained_image(class_count=90)
        result, receipt = self.shell(data)
        self.assertEqual(result.returncode, 0, result.stderr+receipt[-600:].decode())
        report = consume(receipt, process_exit=0, profile_id='jd-r4')
        self.assertEqual(report['state'], 'collectedWithinDeclaredScope', report['gaps'])
        rows = receipt.splitlines(keepends=True)
        proof = next(row for row in rows if row.startswith(b'HEX|8192|'))
        forged = b''.join(row for row in rows if row != proof)
        # Reconcile declared byte total; failure must come from missing chain bytes.
        forged = forged.replace(rows[-1], b'BUDGET|'+rows[-1].split(b'|')[1]+b'|'+
                                 str(int(rows[-1].split(b'|')[2])-int(proof.split(b'|')[2])).encode()+b'\n')
        missing = consume(forged, process_exit=0, profile_id='jd-r4')
        self.assertEqual(missing['state'], 'partial')
        self.assertTrue(any('ownerSlotMismatch' in gap or 'chainedPredecessor' in gap
                            for gap in missing['gaps']), missing['gaps'])

    def proof(self, page):
        (ROOT / 'tmp').mkdir(exist_ok=True)
        with tempfile.TemporaryDirectory(dir=ROOT / 'tmp', prefix='proof-test-') as folder:
            path = Path(folder)
            (path / 'plan').write_text('PAGE 0 '+str(len(page))+' 6 0\n', encoding='ascii')
            shutil.copyfile(ROOT / 'scripts/device_collection_sources/private-shell-chained.awk', path / 'chain.awk')
            words = struct.unpack('<'+'I'*(len(page)//4), page)
            result = subprocess.run([shutil.which('bash'), '--noprofile', '--norc', '-c',
                HOST_TOOLS_PREFIX + 'exec awk -v mode=proof -v plan=plan -v imagebase=0 -v readbase=0 -v pagesize=4096 -v total='+str(len(page))+' -f chain.awk'],
                input=' '.join(map(str, words)), text=True, capture_output=True, cwd=path, env=shell_environment(), timeout=20)
            self.assertEqual(result.returncode, 0, result.stderr)
            return [row.split() for row in result.stdout.splitlines()]

    def test_proof_combines_contiguous_nodes_and_preserves_gaps(self):
        raw = bytearray(32)
        struct.pack_into('<Q', raw, 0, 0x1234 | 2 << 51)
        struct.pack_into('<Q', raw, 8, (1 << 63) | 7 | 4 << 51)
        struct.pack_into('<Q', raw, 24, 0x2345)
        rows = self.proof(bytes(raw))
        self.assertEqual([r[1:4] for r in rows if r[0] == 'NODE'],
                         [['0','4660','0'], ['8','-1','1'], ['24','9029','0']])
        self.assertEqual([r for r in rows if r[0] == 'RANGE'],
                         [['RANGE','0','16',raw[:16].hex()], ['RANGE','24','8',raw[24:].hex()]])

    def test_four_byte_overlap_keeps_exact_raw_proof_and_resolves(self):
        from device_collection_sources.technical_macho import SparseImage, parse_layout
        page = struct.pack('<III', 0x1234, 0x80000, 0)
        rows = self.proof(page)
        self.assertEqual([r for r in rows if r[0] == 'RANGE'], [['RANGE','0','12',page.hex()]])
        data, meta = chained_image(); data = bytearray(data); at = meta['pointers'][0]
        data[at:at+12] = page
        layout = parse_layout(bytes(data), len(data))
        image = SparseImage(layout, [(0, bytes(data))], layout['uuid'])
        self.assertEqual(image.resolve_pointer(at)['value'], 0x100001234)
        self.assertEqual(image.resolve_pointer(at+4)['value'], 0x100080000)

    def test_record_budget_stops_before_complete_and_keeps_terminal_room(self):
        data, _ = chained_image()
        result, receipt = self.shell(data, record_start=99997)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(b'STATUS|receipt-record-budget\nBUDGET|', receipt)
        self.assertNotIn(b'STATUS|complete', receipt)


if __name__ == '__main__':
    unittest.main(verbosity=2)
