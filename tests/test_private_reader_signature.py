"""自有 iOS reader 签名门；纯结构夹具不代替系统启动。新文件，无旧版本。"""
import hashlib
from pathlib import Path
import plistlib
import struct
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'scripts'))
import prepare_private_dynamic_reader as packager

PERMISSIONS = {'platform-application': True,
               'com.apple.private.security.no-sandbox': True,
               'com.apple.private.security.storage.AppBundles': True}


def tlv(tag, value):
    length = len(value)
    size = bytes([length]) if length < 128 else bytes([0x81, length])
    return bytes([tag]) + size + value


def signed_fixture(*, der=True, permissions=None, der_permissions=None, extra_slot=False):
    permissions = PERMISSIONS if permissions is None else permissions
    entries = der_permissions or permissions
    dictionary = b''.join(tlv(0x30, tlv(0x0c, k.encode()) + b'\x01\x01\xff')
                          for k in sorted(entries))
    der_blob = tlv(0x70, b'\x02\x01\x01' + tlv(0xb0, dictionary))
    xml = plistlib.dumps(permissions, sort_keys=True)
    blobs = {5: struct.pack('>II', 0xfade7171, 8 + len(xml)) + xml}
    if der:
        blobs[7] = struct.pack('>II', 0xfade7172, 8 + len(der_blob)) + der_blob
    if extra_slot:
        blobs[8] = struct.pack('>II', 0xfade7173, 8)
    slots = 7 if der else 5
    ident = b'dev.local.cachekeeper.private-reader\0'
    hash_offset = 88 + len(ident) + slots * 32
    cd_length = hash_offset + 32
    sig_length = 12 + 8 * (len(blobs) + 1) + cd_length + sum(map(len, blobs.values()))
    header = struct.pack('<8I', 0xfeedfacf, 0x100000c, 0, 2, 2, 88, 0, 0)
    segment = struct.pack('<II16sQQQQIIII', 0x19, 72, b'__TEXT', 0, 4096,
                          0, 4096, 5, 5, 0, 0)
    code = header + segment + struct.pack('<4I', 0x1d, 16, 4096, sig_length)
    code += bytes(4096 - len(code))
    cd = bytearray(cd_length)
    struct.pack_into('>9I4BI', cd, 0, 0xfade0c02, cd_length, 0x20400, 2,
                     hash_offset, 88, slots, 1, len(code), 32, 2, 0, 12, 0)
    struct.pack_into('>QQQ', cd, 64, 0, 4096, 1)
    cd[88:88 + len(ident)] = ident
    for slot, blob in blobs.items():
        cd[hash_offset - slot * 32:hash_offset - (slot - 1) * 32] = hashlib.sha256(blob).digest()
    cd[hash_offset:] = hashlib.sha256(code).digest()
    blobs[0] = bytes(cd)
    offset = 12 + 8 * len(blobs)
    index, body = bytearray(), bytearray()
    for slot, blob in sorted(blobs.items()):
        index += struct.pack('>II', slot, offset)
        body += blob
        offset += len(blob)
    return code + struct.pack('>III', 0xfade0cc0, sig_length, len(blobs)) + index + body


class ReaderSignatureGateTests(unittest.TestCase):
    def prepare(self, raw):
        (ROOT / 'tmp').mkdir(exist_ok=True)
        temporary = tempfile.TemporaryDirectory(prefix='reader-signature-', dir=ROOT / 'tmp')
        self.addCleanup(temporary.cleanup)
        directory = Path(temporary.name)
        binary = directory / 'reader'
        binary.write_bytes(raw)
        return packager.prepare(binary, directory / 'package', batch=True)

    def test_xml_only_is_rejected_before_output_creation(self):
        with self.assertRaisesRegex(ValueError, 'readerDERMissing'):
            self.prepare(signed_fixture(der=False))

    def test_fake_signature_command_is_not_a_signed_reader(self):
        raw = (struct.pack('<8I', 0xfeedfacf, 0x100000c, 0, 2, 1, 16, 0, 0) +
               struct.pack('<4I', 0x1d, 16, 48, 4) + b'TEST')
        with self.assertRaisesRegex(ValueError, 'readerSignature'):
            self.prepare(raw)

    def test_modern_signature_is_reported(self):
        artifact = self.prepare(signed_fixture())
        self.assertTrue(artifact['signature']['allCodePageHashesValid'])
        self.assertTrue(artifact['signature']['xmlDERPermissionsMatch'])

    def test_code_mutation_is_rejected(self):
        raw = bytearray(signed_fixture())
        raw[400] = 1
        with self.assertRaisesRegex(ValueError, 'readerCodePageHash'):
            self.prepare(bytes(raw))

    def test_xml_der_mismatch_and_extra_permission_are_rejected(self):
        extra = dict(PERMISSIONS, **{'com.apple.private.security.storage.AppDataContainers': True})
        for raw in (signed_fixture(der_permissions={'platform-application': True}),
                    signed_fixture(permissions=extra)):
            with self.subTest(), self.assertRaisesRegex(ValueError, 'readerEntitlements'):
                self.prepare(raw)

    def test_truncated_duplicate_and_changed_der_blob_are_rejected(self):
        valid = signed_fixture()
        duplicate = bytearray(valid)
        struct.pack_into('>I', duplicate, 4096 + 12 + 16, 5)
        changed = bytearray(valid)
        changed[-1] ^= 1
        for raw in (valid[:-1], bytes(duplicate), bytes(changed)):
            with self.subTest(), self.assertRaises(ValueError):
                self.prepare(raw)

    def test_windows_entitlement_path_is_scoped_explicitly(self):
        from build_private_dynamic_reader import signing_command
        command = signing_command(Path('signer.exe'), Path('C:/project/entitlements.plist'),
                                  Path('input'), Path('output'))
        value = command[command.index('--entitlements-xml-file') + 1]
        self.assertEqual(value, 'main:C:\\project\\entitlements.plist' if sys.platform == 'win32'
                         else 'main:C:/project/entitlements.plist')

    def test_unreviewed_code_directory_layouts_are_rejected(self):
        valid = signed_fixture()
        cd = 4096 + 12 + 3 * 8
        changes = ((cd + 8, '>I', 0x20500),
                   (cd + 44, '>I', 88),
                   (cd + 52, '>I', 1),
                   (cd + 56, '>Q', 1),
                   (cd + 80, '>Q', 3),
                   (cd + 12, '>I', 3))
        for offset, form, value in changes:
            raw = bytearray(valid)
            struct.pack_into(form, raw, offset, value)
            with self.subTest(offset=offset), self.assertRaisesRegex(ValueError, 'readerSignature'):
                self.prepare(bytes(raw))

    def test_unindexed_extra_entitlement_slot_is_rejected(self):
        with self.assertRaisesRegex(ValueError, 'readerSignature'):
            self.prepare(signed_fixture(extra_slot=True))

    def test_code_directory_must_bind_the_actual_text_range(self):
        cd = 4096 + 12 + 3 * 8
        for field in (64, 72):
            raw = bytearray(signed_fixture())
            struct.pack_into('>Q', raw, cd + field, 0xffffffffffffffff)
            with self.subTest(field=field), self.assertRaisesRegex(ValueError, 'readerExecutableSegment'):
                self.prepare(bytes(raw))

    def test_reader_identifier_must_match_its_build_identity(self):
        cd = 4096 + 12 + 3 * 8
        for byte in (0, 0xff, ord('x')):
            raw = bytearray(signed_fixture())
            raw[cd + 88] = byte
            with self.subTest(byte=byte), self.assertRaisesRegex(ValueError, 'readerIdentifier'):
                self.prepare(bytes(raw))

    def test_packaged_bytes_are_the_exact_bytes_checked(self):
        original = signed_fixture()
        original_read = Path.read_bytes
        reads = 0
        def read_then_change_source(path):
            nonlocal reads
            raw = original_read(path)
            if path.name == 'reader':
                reads += 1
                changed = bytearray(raw)
                changed[400] ^= 1
                path.write_bytes(changed)
            return raw
        with patch.object(Path, 'read_bytes', read_then_change_source):
            artifact = self.prepare(original)
        self.assertEqual(reads, 1)
        self.assertEqual((Path(artifact['directory']) / 'ck-private-reader').read_bytes(), original)


if __name__ == '__main__':
    unittest.main()
