"""固定 own-method 跟随的真实字节和 Bash 回归；新文件，无旧版本可备份。"""
import base64
import hashlib
import os
from pathlib import Path
import shutil
import struct
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'scripts'))
sys.path.insert(0, str(ROOT / 'tests'))

import private_contract_candidate as candidate
from test_private_contract_candidate import fixture_recipe
from test_technical_macho import BASE, SIZE, UUID, objc_fixture


def follow_fixture(*, relative=False, owner_mismatch=False,
                   unknown_selector_pointer=False, missing_boundary=False):
    """正文与扩大的 load commands 分离，避免读到 header 仍被当成函数成功。"""
    header, original = objc_fixture(relative=relative)
    header = bytearray(header)
    for old, new in ((b'__stubs', b'__objc_stubs'),
                     (b'__selrefs', b'__objc_selrefs')):
        at = header.find(old.ljust(16, b'\0'))
        header[at:at + 16] = new.ljust(16, b'\0')
    text = header.find(b'__text'.ljust(16, b'\0'))
    struct.pack_into('<Q', header, text + 32, BASE + 0x800)
    struct.pack_into('<I', header, text + 48, 0x800)
    selrefs = header.find(b'__objc_selrefs'.ljust(16, b'\0'))
    struct.pack_into('<Q', header, selrefs + 40, 16)
    command = header.find(b'__DATA'.ljust(16, b'\0')) - 8
    size = struct.unpack_from('<I', header, command + 4)[0]
    section = struct.pack('<16s16sQQ8I', b'__objc_const', b'__DATA',
                          BASE + 0x1100, 0x400, 0x1100, 3, 0, 0, 0, 0, 0, 0)
    header[command + size:command + size] = section
    struct.pack_into('<I', header, command + 4, size + 80)
    struct.pack_into('<I', header, command + 64, 3)
    struct.pack_into('<I', header, 20, len(header) - 32)
    assert len(header) < 0x400
    image = bytearray(original)
    image[:len(header)] = header
    image[0x800:0x820] = b'W' * 28 + bytes.fromhex('c0035fd6')
    image[0x820:0x850] = b'G' * 44 + bytes.fromhex('c0035fd6')
    image[0x850:0x860] = b'UNBOUNDED_BODY!!'
    image[0x2200:0x2208] = b'\x80\x10\x20\x30\0\0\0\0'
    struct.pack_into('<III', image, 0x400, 0xb0000001, 0xf9400021, 0x14000008)
    struct.pack_into('<III', image, 0x40c, 0xb0000001, 0xf9400421, 0x14000008)
    struct.pack_into('<QQ', image, 0x1000, BASE + 0x620, BASE + 0x650)
    if owner_mismatch:
        image[0x600:0x60e] = b'OtherImageXYZ\0'
    for table, imp in ((0x1300, 0x850 if missing_boundary else 0x800), (0x1380, 0x820)):
        if relative:
            struct.pack_into('<i', image, table + 16, imp - (table + 16))
        else:
            struct.pack_into('<Q', image, table + 24, BASE + imp)
    if unknown_selector_pointer:
        if relative:
            struct.pack_into('<Q', image, 0x1090, BASE + 0x1700)
        else:
            struct.pack_into('<Q', image, 0x1308, BASE + 0x1700)
    canary = b'UNREQUESTED_SELECTOR_CANARY\0'
    image[0x1700:0x1700 + len(canary)] = canary
    assert len(image) == SIZE
    recipe, _ = fixture_recipe()
    target = recipe['targets'][0]
    target.update(uuid=UUID, size=SIZE,
                  headerBase64=base64.b64encode(header).decode(),
                  headerSHA256=hashlib.sha256(header).hexdigest(), ranges=[],
                  objcStubs=[dict(label='writer', vm=BASE + 0x400),
                             dict(label='getter', vm=BASE + 0x40c)],
                  objcClassrefs=[dict(label='owner', offset=0x1080)],
                  knownRO=[dict(vm=BASE + offset, name='NewImageCache',
                                sha256=hashlib.sha256(image[offset:offset + 72]).hexdigest())
                           for offset in (0x1280,)],
                  methodChoices=[], followMethods=[
                      dict(label='writerBody', classref='owner', stub='writer', classMethod=False,
                           dynamicOwner='NewImageCache', selectorNameVM=BASE + 0x620,
                           selector='storeData:forKey:'),
                      dict(label='getterBody', classref='owner', stub='getter', classMethod=True,
                           dynamicOwner='NewImageCache', selectorNameVM=BASE + 0x650,
                           selector='sharedImageCache')])
    return recipe, bytes(image)


class PrivateObjCFollowTests(unittest.TestCase):
    def run_reader(self, recipe, image):
        bash = shutil.which('bash')
        self.assertIsNotNone(bash, '端到端测试需要真实 Bash')
        with tempfile.TemporaryDirectory(dir=ROOT / 'tmp', prefix='private-own-method-') as temporary:
            work = Path(temporary)
            app = work / 'Fixture.app'
            app.mkdir()
            (app / 'Info.plist').write_text('technical fixture', encoding='utf-8')
            (app / 'Main').write_bytes(image)
            (app / 'private-canary').write_text('PRIVATE_BUSINESS_CANARY', encoding='utf-8')
            utilities = work / 'bin'
            utilities.mkdir()
            programs = {
                'uicache': '#!/bin/bash\nprintf "Path: %s/Fixture.app\\n" "$PWD"\n',
                'rootfs': '#!/bin/bash\nprintf "%s\\n" "$1"\n',
                'plutil': '#!/bin/bash\ncase "$2" in CFBundleIdentifier) echo a.fixture;; '
                          'CFBundleShortVersionString) echo 1;; CFBundleVersion) echo 2;; '
                          'CFBundleExecutable) echo Main;; esac\n',
            }
            for name, content in programs.items():
                (utilities / name).write_text(content, encoding='utf-8', newline='\n')
            candidate.prepare(work / 'prepared', recipe)
            result = subprocess.run(
                [bash, '--noprofile', '--norc', '-c',
                 'chmod +x bin/*; PATH="$PWD/bin:/usr/bin:$PATH" bash prepared/collect.sh'],
                cwd=work, capture_output=True, text=True, encoding='utf-8',
                timeout=180 if os.name == 'nt' else 60)
            self.assertEqual(result.returncode, 0, result.stderr + result.stdout[-2000:])
            self.assertNotIn('PRIVATE_BUSINESS_CANARY', result.stdout)
            report = candidate.consume(recipe, result.stdout)
            return report, result.stdout

    def test_fixture_has_independent_body_bytes_and_real_function_boundaries(self):
        recipe, image = follow_fixture()
        target = recipe['targets'][0]
        header = base64.b64decode(target['headerBase64'])
        layout = candidate.parse_layout(header, len(image))
        sparse = candidate.SparseImage(layout, [(0, image)], UUID)
        self.assertLess(len(header), 0x400)
        self.assertEqual(image[0x800:0x820], b'W' * 28 + bytes.fromhex('c0035fd6'))
        self.assertEqual(sparse.resolve_function_bounds(BASE + 0x800)['length'], 32)
        self.assertEqual(sparse.resolve_function_bounds(BASE + 0x820)['length'], 48)

    def test_real_bash_consumes_absolute_and_relative_own_methods(self):
        for relative in (False, True):
            with self.subTest(relative=relative):
                recipe, image = follow_fixture(relative=relative)
                report, raw = self.run_reader(recipe, image)
                self.assertEqual(report['state'], 'collectedWithinDeclaredScope',
                                 report['apps'][0]['gaps'])
                app = report['apps'][0]
                ranges = {row['label']: row for row in app['ranges']}
                for label, offset, length in (('writerBody', 0x800, 32), ('getterBody', 0x820, 48)):
                    self.assertEqual(ranges[label + '.code']['data'], image[offset:offset + length])
                    self.assertTrue(any(key.startswith(label + '.meta') for key in ranges))
                    method = app['retainedMethodDependencies'][label]
                    self.assertEqual(method['state'], 'resolved')
                    self.assertEqual(method['implementationVM'], BASE + offset)
                    self.assertEqual(method['functionBounds']['length'], length)
                    self.assertFalse(method['runtimeABIValidated'])
                    self.assertFalse(method['contractValidated'])
                first_meta = next(line for line in raw.splitlines()
                                  if line.startswith('RANGE|writerBody.meta0|'))
                fields = first_meta.split('|')
                fields[2] = str(0x1700)
                # 摘要仍正确也不能接受解析依赖之外的地址，编号不能跳过未读步骤。
                for forged in (raw.replace(first_meta, '|'.join(fields), 1),
                               raw.replace('RANGE|writerBody.meta0|',
                                           'RANGE|writerBody.meta99|', 1)):
                    with self.assertRaises(ValueError):
                        candidate.consume(recipe, forged)

    def test_unknown_owner_stops_before_method_table_and_code(self):
        recipe, image = follow_fixture(owner_mismatch=True)
        report, raw = self.run_reader(recipe, image)
        self.assertEqual(report['state'], 'partial')
        ranges = report['apps'][0]['ranges']
        self.assertFalse(any(row['label'].startswith(('writerBody.', 'getterBody.')) for row in ranges))
        self.assertFalse(any(row['offset'] <= 0x1300 < row['offset'] + len(row['data']) for row in ranges))
        self.assertNotIn(base64.b64encode(image[0x800:0x820]).decode(), raw)

    def test_unmatched_selector_pointer_is_not_followed_or_dumped(self):
        for relative in (False, True):
            with self.subTest(relative=relative):
                recipe, image = follow_fixture(relative=relative, unknown_selector_pointer=True)
                report, raw = self.run_reader(recipe, image)
                self.assertEqual(report['state'], 'partial')
                ranges = report['apps'][0]['ranges']
                self.assertFalse(any(row['label'] == 'writerBody.code' for row in ranges))
                self.assertFalse(any(row['offset'] <= 0x1700 < row['offset'] + len(row['data']) for row in ranges))
                self.assertNotIn(base64.b64encode(image[0x1700:0x1720]).decode(), raw)
                self.assertTrue(any(row['label'] == 'getterBody.code' for row in ranges))

    def test_missing_next_function_boundary_is_partial_without_body(self):
        recipe, image = follow_fixture(missing_boundary=True)
        report, _ = self.run_reader(recipe, image)
        self.assertEqual(report['state'], 'partial')
        app = report['apps'][0]
        self.assertFalse(any(row['label'] == 'writerBody.code' for row in app['ranges']))
        self.assertTrue(any(row['label'] == 'getterBody.code' for row in app['ranges']))
        method = app['retainedMethodDependencies']['writerBody']
        self.assertEqual(method['functionBounds']['reason'], 'nextFunctionBoundaryUnavailable')
        self.assertIn('writerBody.code', app['missingLabels'])


if __name__ == '__main__':
    unittest.main()
