"""真实 Bash 反向索引的规模与失败路径；不依赖手机新 native。

新文件，无旧版本可备份。删除 own-method 身份/边界检查或恢复逐类进程会失败。
"""
import base64
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import shlex
import shutil
import struct
import sys
import tempfile
import time
import unittest

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'scripts'))
sys.path.insert(0, str(ROOT / 'tests'))

from test_private_dynamic_reader import BASE, dynamic_fixture
from native_test_batch import _run_process
from host_shell_environment import HOST_TOOLS_PREFIX, shell_environment
from private_shell_fixture import CANARY, GURD_SIZES, gurd_scale_fixture
from device_collection_sources.technical_macho import parse_layout
from private_dynamic_profiles import get_profile
from test_private_dynamic_targets import multi_owner_fixture


class ShellReaderTests(unittest.TestCase):
    def script(self, profile):
        source = ROOT / 'scripts/private_shell_reader.py'
        self.assertTrue(source.is_file(), '缺少可执行的有界 Shell reader 生成器')
        spec = importlib.util.spec_from_file_location('private_shell_reader_under_test', source)
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        return module.build_script(profile)

    def run_reader(self, data=None, *, profile='jd-r4', large=False, scan_failure=None,
                   closed_stderr=False):
        script = self.script(profile)
        bash = shutil.which('bash')
        self.assertIsNotNone(bash, '行为测试需要真实 Bash')
        (ROOT / 'tmp').mkdir(exist_ok=True)
        temporary = tempfile.TemporaryDirectory(dir=ROOT / 'tmp', prefix='shell-reader-test-')
        self.addCleanup(temporary.cleanup)
        work = Path(temporary.name)
        image = work / 'image'
        metadata = gurd_scale_fixture(image) if large else None
        if data is not None:
            image.write_bytes(data)
        (work / 'collect.sh').write_text(script, encoding='utf-8', newline='\n')
        output = work / 'output'
        output.mkdir()
        environment = shell_environment()
        if scan_failure:
            commands = work / 'bin'
            commands.mkdir()
            real_tool = (shutil.which(scan_failure, path=str(Path(bash).parent))
                         if os.name == 'nt' else shutil.which(scan_failure))
            self.assertIsNotNone(real_tool)
            real_path = Path(real_tool).as_posix()
            if os.name == 'nt':
                real_path = '/' + real_path[0].lower() + real_path[2:]
            injected = commands / scan_failure
            condition = ('[[ $1 == 90 ]]' if scan_failure == 'timeout' else
                         '[[ " $* " == *"/scan.awk "* ]]')
            failure = 'exit 23' if scan_failure == 'timeout' else 'cat >/dev/null; exit 23'
            injected.write_text('#!/usr/bin/env bash\nif ' + condition +
                                '; then ' + failure + '; fi\nexec ' +
                                shlex.quote(real_path) + ' "$@"\n', encoding='utf-8', newline='\n')
            injected.chmod(0o755)
            command_path = commands.as_posix()
            if os.name == 'nt':
                command_path = '/' + command_path[0].lower() + command_path[2:]
            environment['CK_TEST_SCAN_BIN'] = command_path
        begin = time.monotonic()
        result = _run_process(
            [bash, '--noprofile', '--norc', '-c',
             HOST_TOOLS_PREFIX + 'export PATH="${CK_TEST_SCAN_BIN:+$CK_TEST_SCAN_BIN:}$PATH"; ' +
             ('exec bash collect.sh image output "$1" 2>&-' if closed_stderr else
              'exec bash collect.sh image output "$1"'),
             'shell-reader-test', profile],
            cwd=work, env=environment, timeout=180)
        elapsed = time.monotonic() - begin
        receipt = output / 'receipt.txt'
        self.assertTrue(receipt.is_file(), result.stderr)
        records = [line.split('|') for line in receipt.read_text(encoding='utf-8').splitlines()]
        report = None
        if result.returncode == 0:
            from private_shell_receipt import consume
            report = consume(receipt.read_bytes(), process_exit=0, profile_id=profile)
        if large:
            archive = Path(tempfile.mkdtemp(dir=ROOT / 'tmp', prefix='shell-scale-result-'))
            shutil.copyfile(receipt, archive / 'receipt.txt')
            if (output / 'progress.tsv').is_file():
                shutil.copyfile(output / 'progress.tsv', archive / 'progress.tsv')
            (archive / 'result.json').write_text(json.dumps({
                'exitCode': result.returncode, 'seconds': elapsed,
                'stderr': result.stderr, 'deviceExecuted': False,
                'fixtureClassCount': metadata['classCount'],
                'fixtureImageBytes': metadata['bytes'],
            }, indent=2), encoding='utf-8')
            print(f'Scale evidence: {archive}', flush=True)
            if report is not None:
                (archive / 'consumed.json').write_text(json.dumps(report, indent=2), encoding='utf-8')
        if report is not None:
            self.assertEqual(report['state'], 'collectedWithinDeclaredScope', report['gaps'])
            self.assertEqual(len(report['methods']), len(get_profile(profile)['methods']))
        ranges, owners, methods = [], [], []
        with image.open('rb') as source:
            for row in records:
                if row[0] in ('RANGE', 'HEX'):
                    offset, length = map(int, row[1:3])
                    if row[0] == 'RANGE':
                        self.assertEqual(len(row), 5, row[:4])
                        payload = base64.b64decode(row[4], validate=True)
                        self.assertEqual(hashlib.sha256(payload).hexdigest(), row[3])
                    else:
                        self.assertEqual(len(row), 4, row[:3])
                        payload = bytes.fromhex(row[3])
                    self.assertEqual(len(payload), length)
                    source.seek(offset)
                    self.assertEqual(payload, source.read(length))
                    self.assertNotIn(CANARY, payload)
                    ranges.append((offset, payload))
                elif row[0] == 'OWNER':
                    self.assertEqual(len(row), 4, row)
                    owners.append((row[1], int(row[2]), int(row[3])))
                elif row[0] == 'METHOD':
                    self.assertEqual(len(row), 9, row)
                    methods.append(row[1:])
        self.assertLessEqual(sum(len(payload) for _, payload in ranges), 8 * 1024 * 1024)
        for row in records:
            if row[0] == 'BUDGET':
                self.assertEqual(len(row), 3, row)
                self.assertLessEqual(int(row[1]), 160 * 1024 * 1024)
                self.assertEqual(int(row[2]), sum(len(payload) for _, payload in ranges))
        return result, records, ranges, owners, methods, metadata, elapsed

    def test_scan_pipeline_failure_identifies_stage_and_each_exit(self):
        image, _ = dynamic_fixture()
        for tool, expected in (('timeout', r'timeout_dd=23 od=0 awk=2'),
                               ('awk', r'timeout_dd=0 od=0 awk=23')):
            with self.subTest(tool=tool):
                result, records, _, _, methods, _, _ = self.run_reader(image, scan_failure=tool)
                self.assertEqual(result.returncode, 1, result.stderr)
                self.assertIn(['STATUS', 'scan-failed'], records)
                self.assertEqual(methods, [])
                self.assertRegex(result.stderr, 'SCAN_PIPELINE section=__objc_classname mode=names ' +
                                 expected + r' elapsed=[0-9]+')

    def test_closed_diagnostic_stream_preserves_scan_failure(self):
        image, _ = dynamic_fixture()
        result, records, _, _, methods, _, _ = self.run_reader(
            image, scan_failure='timeout', closed_stderr=True)
        self.assertEqual(result.returncode, 1)
        self.assertIn(['STATUS', 'scan-failed'], records)
        self.assertNotIn(['STATUS', 'interrupted-or-command-failed'], records)
        self.assertEqual(methods, [])

    def assert_methods(self, actual, expected, ranges):
        keys = {(row[0], row[1], row[2]) for row in actual}
        self.assertEqual(keys, {(row['owner'], row['selector'], str(int(row['classMethod'])))
                                for row in expected})
        for row in expected:
            found = next(item for item in actual if item[:3] ==
                         [row['owner'], row['selector'], str(int(row['classMethod']))])
            self.assertEqual(tuple(map(int, found[3:7])),
                             (row['entryVM'], row['impVM'], row['offset'], row['length']))
            self.assertEqual(found[7], row['abi'])
            self.assertTrue(any(off <= row['offset'] and
                                off + len(data) >= row['offset'] + row['length'] and
                                data[row['offset'] - off:row['offset'] - off + row['length']] == row['code']
                                for off, data in ranges))

    def test_absolute_and_relative_methods_are_read_from_current_structures(self):
        for relative in (False, True):
            with self.subTest(relative=relative):
                image, meta = dynamic_fixture(relative=relative)
                result, _, ranges, owners, methods, _, _ = self.run_reader(image)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(owners, [('JDImageCache', BASE + meta['classdata'] + 7 * 40,
                                          BASE + meta['classlist'] + 7 * 8)])
                self.assert_methods(methods, meta['expected'], ranges)

    def test_selector_at_first_byte_of_section_is_not_skipped(self):
        image, meta = dynamic_fixture()
        result, _, ranges, _, methods, _, _ = self.run_reader(image)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('sharedImageCache', {method[1] for method in methods})
        self.assert_methods(methods, meta['expected'], ranges)

    def test_duplicate_owner_is_rejected_instead_of_selecting_first(self):
        image, _ = dynamic_fixture(target_indices=(0, 7))
        result, records, _, _, methods, _, _ = self.run_reader(image)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(methods, [])
        self.assertTrue(any('ambig' in '|'.join(row).lower() or
                            'duplicate' in '|'.join(row).lower() for row in records), records[-5:])

    def test_suffix_shared_class_name_still_detects_duplicate_owner(self):
        image, meta = dynamic_fixture(target_indices=(0, 7))
        data = bytearray(image)
        position = meta['names']
        data[position:position + 14] = b'XJDImageCache\0'
        # 另一个 class_ro 的 name 指向完整字符串内部，是合法 Mach-O C 字符串引用。
        struct.pack_into('<Q', data, meta['ro'] + 24, BASE + position + 1)
        result, records, _, _, methods, _, _ = self.run_reader(bytes(data))
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(methods, [])
        self.assertTrue(any('ambig' in '|'.join(row).lower() or
                            'duplicate' in '|'.join(row).lower() for row in records), records[-5:])

    def test_suffix_shared_selector_is_resolved_by_the_method_pointer(self):
        image, meta = dynamic_fixture()
        data = bytearray(image)
        entry = meta['expected'][0]['entryVM'] - BASE
        layout = parse_layout(meta['header'], len(data))
        section = next(s for s in layout['sections'] if s['name'] == '__objc_methname')
        # 最后一个 selector 后有对齐余量；平移整节3字节，以便所有字符串都保持有效。
        begin, length = section['offset'], section['size']
        data[begin + 3:begin + 3 + length] = data[begin:begin + length]
        data[begin:begin + 3] = b'CK_'
        for method in meta['expected']:
            address = method['entryVM'] - BASE
            value = struct.unpack_from('<Q', data, address)[0]
            struct.pack_into('<Q', data, address, value + 3)
        at = data.find(b'__objc_methname'.ljust(16, b'\0'), 32, len(meta['header']))
        struct.pack_into('<Q', data, at + 40, length + 3)
        result, _, ranges, _, methods, _, _ = self.run_reader(bytes(data))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assert_methods(methods, meta['expected'], ranges)

    def test_target_class_outside_declared_section_cannot_be_followed(self):
        image, meta = dynamic_fixture()
        data = bytearray(image)
        struct.pack_into('<Q', data, meta['classlist'] + 7 * 8, BASE + len(data) + 8)
        result, _, _, _, methods, _, _ = self.run_reader(bytes(data))
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(methods, [])

    def test_truncated_chained_fixups_are_rejected_before_metadata_scan(self):
        image, meta = dynamic_fixture(chained=True)
        result, _, ranges, _, methods, _, _ = self.run_reader(image)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(methods, [])
        self.assertTrue(all(off + len(payload) <= len(meta['header']) for off, payload in ranges))

    def test_encrypted_metadata_is_never_retained(self):
        image, meta = dynamic_fixture(encrypted=True)
        result, _, ranges, _, methods, _, _ = self.run_reader(image)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(methods, [])
        self.assertFalse(any(off < meta['classlist'] + 8 and off + len(payload) > meta['classlist']
                             for off, payload in ranges))

    def test_complete_qq_and_jd_catalogs_replay_through_consumer(self):
        for profile_id, expected_count in (('qq-current', 10), ('jd-current', 29)):
            with self.subTest(profile=profile_id):
                profile = get_profile(profile_id)
                rows = [(row['owner'], row['selector'], row['classMethod'], '@16@0:8')
                        for row in profile['methods']]
                image = multi_owner_fixture(rows, relative=True)
                result, _, ranges, owners, methods, _, _ = self.run_reader(image, profile=profile_id)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(len(methods), expected_count)
                self.assertEqual({row[0] for row in owners}, {row[0] for row in rows})
                self.assertEqual({(row[0], row[1], row[2]) for row in methods},
                                 {(owner, selector, str(int(is_class)))
                                  for owner, selector, is_class, _ in rows})
                for method in methods:
                    self.assertEqual(int(method[6]), 16)
                    off = int(method[5])
                    self.assertTrue(any(start <= off and start + len(data) >= off + 16 and
                                        data[off - start:off - start + 16] == bytes.fromhex('c0035fd6') * 4
                                        for start, data in ranges))

    def test_real_gurd_scale_discovers_all_owners_and_bounded_bodies(self):
        result, records, ranges, owners, methods, meta, elapsed = self.run_reader(
            profile='gurd-current', large=True)
        terminal = ['|'.join(row) for row in records
                    if row[0] not in ('RANGE', 'HEX', 'SELECTOR', 'SELREF')][-20:]
        self.assertEqual(result.returncode, 0, result.stderr + '\n' + '\n'.join(terminal))
        self.assertEqual({name: vm for name, vm, _ in owners}, meta['owners'])
        self.assertEqual({name: slot for name, _, slot in owners}, meta['ownerSlots'])
        self.assertEqual(len(methods), 42)
        self.assert_methods(methods, meta['expected'], ranges)
        scans = [row for row in records if row[0] == 'SCAN']
        for section in ('__objc_classname', '__objc_const', '__objc_data', '__objc_classlist',
                        '__objc_methname', '__objc_selrefs'):
            offset, length = meta['sections'][section]
            self.assertEqual(length, GURD_SIZES[section])
            matching = [row for row in scans if row[1] == section]
            self.assertEqual(len(matching), 1, section)
            self.assertEqual(len(matching[0]), 6, matching)
            self.assertEqual(tuple(map(int, matching[0][2:4])), (offset, length))
        budgets = [row for row in records if row[0] == 'BUDGET']
        self.assertEqual(len(budgets), 1)
        self.assertGreater(int(budgets[0][1]), 100 * 1024 * 1024)
        self.assertLess(int(budgets[0][2]), 8 * 1024 * 1024)
        self.assertLess(elapsed, 180)
        print(f'Gurd scale: {meta["classCount"]} classes, {elapsed:.3f}s, '
              f'{sum(len(data) for _, data in ranges)} retained bytes')


if __name__ == '__main__':
    unittest.main(verbosity=2)
