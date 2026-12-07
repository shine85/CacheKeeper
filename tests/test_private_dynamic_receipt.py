"""独立检查动态读取的原始来源账本；新文件，无旧版本。"""
from pathlib import Path
import json
import os
import struct
import subprocess
import sys
import tempfile
import unittest

import test_private_dynamic_reader as native_tests
from test_private_dynamic_reader import BASE, ROOT, dynamic_fixture
from test_private_dynamic_targets import multi_owner_fixture

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'scripts'))
try:
    import private_dynamic_receipt as consumer
except ModuleNotFoundError:
    consumer = None
from private_dynamic_profiles import BATCH_TARGETS, get_profile, profile_digest


def record(kind, offset=0, payload=b''):
    return struct.pack('<BQI', kind, offset, len(payload)) + payload


def receipt(*records):
    return b'CKDYN01\0' + b''.join(records)


def complete_fixture_receipt(*, relative=False, class_count=8, target_indices=None):
    full, meta = dynamic_fixture(relative=relative, class_count=class_count,
                                 target_indices=target_indices)
    layout = consumer.parse_layout(meta['header'], len(full))
    records = [record(4, len(full))]
    def read(offset, length):
        records.append(record(1, offset, full[offset:offset + length]))
    read(0, 32)
    read(32, len(meta['header']) - 32)
    read(meta['classlist'], class_count * 8)
    for index in range(class_count):
        read(meta['classdata'] + index * 40, 40)
        read(meta['ro'] + index * 72, 72)
        read(meta['names'] + index * 16, 13)
    read(meta['meta'], 40)
    read(meta['meta_ro'], 72)
    read(meta['names'] + (class_count - 1) * 16, 13)
    seen = set()
    for method in meta['expected']:
        entry = method['entryVM'] - BASE
        table = entry - 8 if method['classMethod'] or method['selector'].startswith('storeImage:') else meta['method_start']
        if table not in seen:
            flags, count = struct.unpack_from('<II', full, table)
            read(table, 8)
            read(table + 8, (flags & 0xffff) * count)
            seen.add(table)
        if relative:
            name_delta, type_delta, _ = struct.unpack_from('<iii', full, entry)
            slot = entry + name_delta
            read(slot, 8)
            name = struct.unpack_from('<Q', full, slot)[0] - BASE
            types = entry + 4 + type_delta
        else:
            name, types = (value - BASE for value in struct.unpack_from('<QQ', full, entry))
        for offset, limit, section_name in ((name, 256, '__objc_methname'), (types, 128, '__objc_methtype')):
            section = next(s for s in layout['sections'] if s['name'] == section_name)
            read(offset, min(limit, section['offset'] + section['size'] - offset))
    table = layout['function_starts']
    read(table['offset'], table['length'])
    for method in meta['expected']:
        read(method['offset'], method['length'])
        line = '|'.join(str(method[key]) if key != 'classMethod' else str(int(method[key]))
                        for key in ('owner', 'selector', 'classMethod', 'entryVM', 'impVM', 'offset', 'length', 'abi'))
        records.append(record(3, payload=line.encode('ascii')))
    read(0, len(meta['header']))
    records.append(record(2, payload=b'complete'))
    return full, meta, records


class DynamicReceiptTests(unittest.TestCase):
    def setUp(self):
        self.assertIsNotNone(consumer, 'dynamic receipt consumer must exist')

    def test_self_check_only_cannot_report_success_without_required_evidence(self):
        (ROOT / 'tmp').mkdir(exist_ok=True)
        with tempfile.TemporaryDirectory(dir=ROOT / 'tmp') as temporary:
            work = Path(temporary)
            (work / 'mode.txt').write_bytes(b'self-check-only-v1\n')
            (work / 'index.tsv').write_bytes(b'')
            (work / 'exit-code.txt').write_bytes(b'0\n')
            result = consumer.consume_batch(work)
            self.assertEqual(result['state'], 'partial')
            self.assertIn('selfCheckOnly:exitMismatch', result['gaps'])
            self.assertIn('evidence:startup:missing', result['gaps'])

    def test_self_check_only_still_requires_valid_payload_and_retains_no_target_state(self):
        (ROOT / 'tmp').mkdir(exist_ok=True)
        with tempfile.TemporaryDirectory(dir=ROOT / 'tmp') as temporary:
            work = Path(temporary)
            self.write_batch_startup(work)
            (work / 'mode.txt').write_bytes(b'self-check-only-v1\n')
            (work / 'index.tsv').write_bytes(b'')
            (work / 'exit-code.txt').write_bytes(b'0\n')
            (work / 'payload-verification.txt').write_bytes(b'run.sh: OK\nck-private-reader: FAILED\n')
            result = consumer.consume_batch(work)
            self.assertEqual(result['state'], 'partial')
            self.assertEqual([row['state'] for row in result['targets']], ['notAttempted'] * 3)
            self.assertFalse(result['contractValidated'])

    def write_integrity_evidence(self, work, *, subject=True, omit=()):
        binary = Path(native_tests.DynamicNativeReaderTests.executable()).read_bytes()
        digest = consumer.hashlib.sha256(binary).hexdigest()
        phases = ['before-verification', 'after-verification']
        if subject:
            phases += ['after-chmod', 'after-reader-command']
        evidence = {
            'reader-integrity.tsv': ''.join(
                f'{phase}\t{digest}\t755:{len(binary)}\n' for phase in phases).encode('ascii'),
            'payload-verification.txt': b'run.sh: OK\nck-private-reader: OK\n',
        }
        if subject:
            evidence.update({
                'reader-execution': binary,
                'execution-integrity.tsv': (
                    f'before-execution\t{digest}\nafter-execution\t{digest}\n').encode('ascii'),
            })
        for name, data in evidence.items():
            if name not in omit:
                (work / name).write_bytes(data)
        return digest

    def write_batch_startup(self, root, *, omit=()):
        digest = self.write_integrity_evidence(root, subject=False, omit=omit)
        if 'startup' in omit:
            return
        startup = root / 'startup'
        startup.mkdir()
        binary = startup / 'reader-execution'
        binary.write_bytes(Path(native_tests.DynamicNativeReaderTests.executable()).read_bytes())
        binary.chmod(0o755)
        run = subprocess.run([str(binary), '--self-check'], capture_output=True, timeout=10)
        self.assertEqual(run.returncode, 0, run.stderr)
        (startup / 'stdout.txt').write_bytes(run.stdout)
        (startup / 'stderr.txt').write_bytes(run.stderr)
        (startup / 'exit-code.txt').write_bytes(b'0\n')
        (startup / 'execution-integrity.tsv').write_text(
            f'before-execution\t{digest}\nafter-execution\t{digest}\n',
            encoding='ascii', newline='\n')

    def write_batch_subject(self, root, target, *, omit=()):
        profile = get_profile(target)
        work = root / target
        work.mkdir()
        source = work / 'Main'
        source.write_bytes(multi_owner_fixture([
            (item['owner'], item['selector'], item['classMethod'], '@16@0:8')
            for item in profile['methods']], file_type=profile['fileType']))
        run = subprocess.run([str(native_tests.DynamicNativeReaderTests.executable()),
                              str(source), str(work / 'receipt.bin'),
                              str(work / 'progress.json'), target],
                             capture_output=True, timeout=30)
        self.assertEqual(run.returncode, 0, run.stderr)
        (work / 'exit-code.txt').write_bytes(b'0\n')
        (work / 'reader-exit-code.txt').write_bytes(b'0\n')
        (work / 'execution.json').write_text(json.dumps(dict(
            schemaVersion=1, readerStarted=True, readerCommandStatus=0,
            readerCommandStatusSource='reader-command',
            supervisor=dict(deadlineConfiguredSeconds=190, killGraceConfiguredSeconds=2),
            finalExitCode=0)), encoding='ascii')
        values = [('CFBundleIdentifier', profile['bundle']),
                  ('CFBundleShortVersionString', '1.2.3'), ('CFBundleVersion', '123'),
                  ('CFBundleExecutable', 'Main'), ('target-id', target),
                  ('profile-digest', profile_digest(profile)), ('image', profile['image']),
                  ('installation-before', 'observed'), ('installation-after', 'stable')]
        (work / 'installation.tsv').write_text(
            ''.join(f'{key}\t{value}\n' for key, value in values), encoding='ascii', newline='\n')
        self.write_integrity_evidence(work, omit=omit)
        return work

    def write_batch_index(self, root, statuses):
        (root / 'index.tsv').write_text(''.join(
            f'{target}\t{profile_digest(get_profile(target))}\t{status}\n'
            for target, status in statuses), encoding='ascii', newline='\n')

    def test_batch_consumes_all_sealed_targets_and_cli_autodetects(self):
        with tempfile.TemporaryDirectory(dir=ROOT / 'tmp') as temporary:
            work = Path(temporary)
            self.write_batch_startup(work)
            for target in BATCH_TARGETS:
                self.write_batch_subject(work, target)
            self.write_batch_index(work, [(target, 0) for target in BATCH_TARGETS])
            (work / 'exit-code.txt').write_bytes(b'0\n')
            result = consumer.consume_batch(work)
            self.assertEqual(result['state'], 'collectedWithinDeclaredScope', result['gaps'])
            self.assertEqual([row['target']['id'] for row in result['targets']], list(BATCH_TARGETS))
            self.assertTrue(all(row['state'] == 'collectedWithinDeclaredScope' for row in result['targets']))
            self.assertNotIn('execution', result)
            output = work / 'review.json'
            command = [sys.executable, str(ROOT / 'scripts/private_dynamic_receipt.py'),
                       str(work), '--output', str(output)]
            run = subprocess.run(command, capture_output=True, timeout=30)
            self.assertEqual(run.returncode, 0, run.stderr)
            self.assertEqual(json.loads(output.read_text(encoding='utf-8'))['kind'],
                             'cachekeeper.dynamicPrivateTechnicalBatch')

    def test_started_subject_missing_integrity_evidence_stays_partial(self):
        variants = (
            ('execution-integrity.tsv', 'executionCopy:missing'),
            ('reader-execution', 'executionCopyBinary:missing'),
            ('reader-integrity.tsv', 'readerIntegrity:missing'),
            ('payload-verification.txt', 'payloadVerification:missing'),
        )
        for missing, gap in variants:
            with self.subTest(missing=missing), tempfile.TemporaryDirectory(dir=ROOT / 'tmp') as temporary:
                work = self.write_batch_subject(Path(temporary), 'qq-current', omit=(missing,))
                result = consumer.consume_directory(work, profile_id='qq-current')
                self.assertEqual(result['state'], 'partial')
                self.assertIn('evidence:' + gap, result['gaps'])
                self.assertEqual(len(result['methods']), 10)

    def test_complete_subjects_require_root_startup_and_integrity_evidence(self):
        variants = (('startup', 'startup:missing'),
                    ('reader-integrity.tsv', 'readerIntegrity:missing'),
                    ('payload-verification.txt', 'payloadVerification:missing'))
        for missing, gap in variants:
            with self.subTest(missing=missing), tempfile.TemporaryDirectory(dir=ROOT / 'tmp') as temporary:
                work = Path(temporary)
                self.write_batch_startup(work, omit=(missing,))
                for target in BATCH_TARGETS:
                    self.write_batch_subject(work, target)
                self.write_batch_index(work, [(target, 0) for target in BATCH_TARGETS])
                (work / 'exit-code.txt').write_bytes(b'0\n')
                result = consumer.consume_batch(work)
                self.assertEqual(result['state'], 'partial')
                self.assertIn('evidence:' + gap, result['gaps'])

    def test_failed_startup_cannot_coexist_with_successful_subjects_without_gap(self):
        with tempfile.TemporaryDirectory(dir=ROOT / 'tmp') as temporary:
            work = Path(temporary)
            self.write_batch_startup(work)
            (work / 'startup/exit-code.txt').write_bytes(b'137\n')
            (work / 'startup/stdout.txt').write_bytes(b'')
            for target in BATCH_TARGETS:
                self.write_batch_subject(work, target)
            self.write_batch_index(work, [(target, 0) for target in BATCH_TARGETS])
            (work / 'exit-code.txt').write_bytes(b'0\n')
            result = consumer.consume_batch(work)
            self.assertEqual(result['state'], 'partial')
            self.assertIn('batch:artifactsAfterStartupFailure', result['gaps'])
            self.assertIn('evidence:startup:selfCheckFailed', result['gaps'])
            self.assertTrue(all(row['methods'] for row in result['targets']))

    def test_unreached_copy_and_startup_do_not_invent_missing_stage_evidence(self):
        with tempfile.TemporaryDirectory(dir=ROOT / 'tmp') as temporary:
            work = Path(temporary)
            (work / 'exit-code.txt').write_bytes(b'1\n')
            (work / 'installation.tsv').write_bytes(b'failure\tpayload-verification\n')
            (work / 'execution.json').write_text(json.dumps(dict(
                schemaVersion=1, readerStarted=False, readerCommandStatus=None,
                readerCommandStatusSource='not-started',
                supervisor=dict(deadlineConfiguredSeconds=190, killGraceConfiguredSeconds=2),
                finalExitCode=1)), encoding='ascii')
            single = consumer.consume_directory(work)
            self.assertNotIn('evidence:executionCopy:missing', single['gaps'])
            (work / 'index.tsv').write_bytes(b'')
            batch = consumer.consume_batch(work)
            self.assertNotIn('evidence:startup:missing', batch['gaps'])
            self.assertEqual([row['state'] for row in batch['targets']], ['notAttempted'] * 3)

    def test_batch_rejects_duplicate_unknown_digest_and_out_of_order_index(self):
        first, second, _ = BATCH_TARGETS
        first_row = f'{first}\t{profile_digest(get_profile(first))}\t0\n'
        second_row = f'{second}\t{profile_digest(get_profile(second))}\t0\n'
        variants = ((first_row + first_row, 'index:duplicateTarget'),
                    ('unknown\t' + '0' * 64 + '\t0\n', 'index:unknownTarget'),
                    (first_row.replace(profile_digest(get_profile(first)), '0' * 64), 'index:profileDigest'),
                    (second_row + first_row, 'index:targetOrder'),
                    (first_row.rstrip('\n'), 'index:unterminatedLine'),
                    (first_row.replace('\t0\n', '\t00\n'), 'index:invalidLine'))
        for raw, gap in variants:
            with self.subTest(gap=gap), tempfile.TemporaryDirectory(dir=ROOT / 'tmp') as temporary:
                work = Path(temporary)
                (work / 'index.tsv').write_text(raw, encoding='ascii', newline='\n')
                (work / 'exit-code.txt').write_bytes(b'1\n')
                result = consumer.consume_batch(work)
                self.assertEqual(result['state'], 'partial')
                self.assertIn(gap, result['gaps'])

    def test_batch_interrupt_keeps_completed_target_and_marks_untouched_not_attempted(self):
        with tempfile.TemporaryDirectory(dir=ROOT / 'tmp') as temporary:
            work = Path(temporary)
            self.write_batch_subject(work, BATCH_TARGETS[0])
            self.write_batch_index(work, [(BATCH_TARGETS[0], 0)])
            (work / 'exit-code.txt').write_bytes(b'130\n')
            result = consumer.consume_batch(work)
            self.assertEqual(result['state'], 'partial')
            self.assertEqual(result['processExit'], 130)
            self.assertEqual([row['state'] for row in result['targets']],
                             ['collectedWithinDeclaredScope', 'notAttempted', 'notAttempted'])
            self.assertTrue(result['targets'][0]['methods'])
            self.assertIn('batch:interrupted', result['gaps'])

    def test_batch_missing_index_for_existing_target_preserves_evidence_as_partial(self):
        with tempfile.TemporaryDirectory(dir=ROOT / 'tmp') as temporary:
            work = Path(temporary)
            self.write_batch_subject(work, BATCH_TARGETS[0])
            self.write_batch_index(work, [])
            (work / 'exit-code.txt').write_bytes(b'143\n')
            result = consumer.consume_batch(work)
            self.assertEqual(result['targets'][0]['state'], 'partial')
            self.assertIn('index:missingForStartedTarget', result['targets'][0]['gaps'])
            self.assertTrue(result['targets'][0]['methods'])

    def test_batch_rejects_cross_app_exchange_and_index_exit_disagreement(self):
        with tempfile.TemporaryDirectory(dir=ROOT / 'tmp') as temporary:
            work = Path(temporary)
            first = self.write_batch_subject(work, BATCH_TARGETS[0])
            second = self.write_batch_subject(work, BATCH_TARGETS[1])
            raw_first, raw_second = (first / 'receipt.bin').read_bytes(), (second / 'receipt.bin').read_bytes()
            (first / 'receipt.bin').write_bytes(raw_second)
            (second / 'receipt.bin').write_bytes(raw_first)
            self.write_batch_index(work, [(BATCH_TARGETS[0], 1), (BATCH_TARGETS[1], 0)])
            (work / 'exit-code.txt').write_bytes(b'1\n')
            result = consumer.consume_batch(work)
            for row in result['targets'][:2]:
                self.assertEqual(row['state'], 'partial')
                self.assertIn('receipt:invalid:profileMismatch', row['gaps'])
                self.assertEqual(row['methods'], [])
            self.assertIn('index:subjectExitMismatch', result['targets'][0]['gaps'])

    def test_batch_root_success_cannot_hide_missing_target_or_failed_subject(self):
        with tempfile.TemporaryDirectory(dir=ROOT / 'tmp') as temporary:
            work = Path(temporary)
            self.write_batch_index(work, [(BATCH_TARGETS[0], 1)])
            (work / 'exit-code.txt').write_bytes(b'0\n')
            result = consumer.consume_batch(work)
            self.assertEqual(result['state'], 'partial')
            self.assertIn('batch:exitMismatch', result['gaps'])
            self.assertEqual(result['targets'][0]['state'], 'partial')
            self.assertIn('target:missingDirectory', result['targets'][0]['gaps'])

    def test_batch_global_payload_failure_preserves_reason_and_never_invents_reader(self):
        with tempfile.TemporaryDirectory(dir=ROOT / 'tmp') as temporary:
            work = Path(temporary)
            self.write_batch_index(work, [])
            (work / 'exit-code.txt').write_bytes(b'1\n')
            (work / 'installation.tsv').write_bytes(b'failure\tpayload-verification\n')
            (work / 'stderr.txt').write_bytes(b'payload mismatch\n')
            result = consumer.consume_batch(work)
            self.assertEqual(result['state'], 'partial')
            self.assertEqual(result['failures'], ['payload-verification'])
            self.assertTrue(all(row['state'] == 'notAttempted' for row in result['targets']))
            self.assertNotIn('readerStarted', result)
            self.assertNotIn('execution', result)

    def test_batch_rejects_symlink_target_directory(self):
        with tempfile.TemporaryDirectory(dir=ROOT / 'tmp') as temporary:
            work = Path(temporary)
            other = work / 'other'
            other.mkdir()
            try:
                (work / BATCH_TARGETS[0]).symlink_to(other, target_is_directory=True)
            except OSError as error:
                self.skipTest('symlink privilege unavailable: ' + str(error.errno))
            self.write_batch_index(work, [(BATCH_TARGETS[0], 0)])
            (work / 'exit-code.txt').write_bytes(b'1\n')
            result = consumer.consume_batch(work)
            self.assertEqual(result['targets'][0]['state'], 'partial')
            self.assertIn('target:notRealDirectory', result['targets'][0]['gaps'])

    def test_unknown_sealed_target_is_rejected_before_source_replay(self):
        raw = receipt(record(4, 8192),
                      record(5, payload=b'not-a-target|' + b'0' * 64),
                      record(2, payload=b'class-not-found'))
        with self.assertRaisesRegex(ValueError, 'profileUnknown'):
            consumer.consume(raw, process_exit=1)

    def test_sealed_profile_digest_order_and_explicit_target_are_bound(self):
        _, _, rows = complete_fixture_receipt()
        profile = get_profile('jd-r4')
        marker = record(5, payload=('jd-r4|' + profile_digest(profile)).encode('ascii'))
        sealed = receipt(rows[0], marker, *rows[1:])
        result = consumer.consume(sealed, process_exit=0, profile_id='jd-r4')
        self.assertEqual(result['state'], 'collectedWithinDeclaredScope', result['gaps'])
        self.assertTrue(result['target']['boundByReceipt'])
        self.assertEqual(result['target']['id'], 'jd-r4')
        self.assertEqual(consumer.consume(sealed, process_exit=0)['target'], result['target'])
        legacy = consumer.consume(receipt(*rows), process_exit=0)
        self.assertFalse(legacy['target']['boundByReceipt'])
        variants = ((receipt(rows[0], marker.replace(profile_digest(profile).encode(), b'0' * 64), *rows[1:]), None, 'profileDigest'),
                    (sealed, 'qq-current', 'profileMismatch'),
                    (receipt(*rows), 'qq-current', 'missingProfileRecord'),
                    (receipt(rows[0], rows[1], marker, *rows[2:]), None, 'profileRecordOrder'),
                    (receipt(rows[0], marker, marker, *rows[1:]), None, 'profileRecordOrder'))
        for raw, target, reason in variants:
            with self.subTest(reason=reason), self.assertRaisesRegex(ValueError, reason):
                consumer.consume(raw, process_exit=0, profile_id=target)

    def test_sealed_partial_preserves_valid_jd_methods_and_all_actual_reads(self):
        full, meta, rows = complete_fixture_receipt()
        profile = get_profile('jd-current')
        longest = max(len(method['owner']) + 1 for method in profile['methods'])
        layout = consumer.parse_layout(meta['header'], len(full))
        names = next(section for section in layout['sections'] if section['name'] == '__objc_classname')
        widened = []
        for row in rows:
            kind, offset, length = struct.unpack_from('<BQI', row)
            if kind == 1 and names['offset'] <= offset < names['offset'] + names['size']:
                length = min(longest, names['offset'] + names['size'] - offset)
                row = record(1, offset, full[offset:offset + length])
            widened.append(row)
        marker = record(5, payload=('jd-current|' + profile_digest(profile)).encode('ascii'))
        raw = receipt(widened[0], marker, *widened[1:-1], record(2, payload=b'class-not-found'))
        result = consumer.consume(raw, process_exit=1)
        self.assertEqual(result['target']['id'], 'jd-current')
        self.assertEqual(result['state'], 'partial')
        self.assertEqual(len(result['methods']), 3)
        self.assertEqual(result['readCount'], sum(row[0] == 1 for row in widened))
        self.assertTrue(any(gap.startswith('class-not-found:') for gap in result['gaps']))
        self.assertNotIn('undeclaredSourceRead', result['gaps'])
        self.assertFalse(result['contractValidated'])
        extra = record(1, meta['functions'][3], full[meta['functions'][3]:meta['functions'][3] + 4])
        rejected = consumer.consume(receipt(widened[0], marker, *widened[1:-2], extra,
                                            widened[-2], record(2, payload=b'class-not-found')),
                                    process_exit=1)
        self.assertEqual(rejected['state'], 'partial')
        self.assertIn('undeclaredSourceRead', rejected['gaps'])
        self.assertEqual(rejected['methods'], [])

    def test_truncated_sealed_receipt_keeps_method_verified_before_interruption(self):
        _, _, rows = complete_fixture_receipt()
        first_claim = next(index for index, row in enumerate(rows) if row[0] == 3)
        profile = get_profile('jd-r4')
        marker = record(5, payload=('jd-r4|' + profile_digest(profile)).encode('ascii'))
        result = consumer.consume(receipt(rows[0], marker, *rows[1:first_claim + 1]),
                                  process_exit=137)
        self.assertEqual(result['state'], 'partial')
        self.assertEqual([row['selector'] for row in result['methods']], ['sharedImageCache'])
        self.assertIn('missingTerminalRecord', result['gaps'])
        self.assertIn('missingFinalHeaderCheck', result['gaps'])

    def test_sealed_profile_rejects_method_scope_and_wrong_image_type(self):
        full, meta, rows = complete_fixture_receipt()
        qq = get_profile('qq-current')
        marker = record(5, payload=('qq-current|' + profile_digest(qq)).encode('ascii'))
        with self.assertRaisesRegex(ValueError, 'methodScope'):
            consumer.consume(receipt(rows[0], marker, *rows[1:]), process_exit=0)
        gurd = get_profile('gurd-current')
        raw = receipt(rows[0], record(5, payload=('gurd-current|' + profile_digest(gurd)).encode('ascii')),
                      rows[1], rows[2], record(2, payload=b'file-type-unsupported'))
        result = consumer.consume(raw, process_exit=1)
        self.assertEqual(result['state'], 'partial')
        self.assertIn('profileFileType', result['gaps'])

    def test_native_multi_target_receipts_replay_complete_and_partial_methods(self):
        qq = [('SDImageCache', selector, meta, '@16@0:8') for selector, meta in (
            ('sharedImageCache', True), ('imageCachePath', True), ('init', False),
            ('cachePathForKey:', False), ('storeKeyWithDataToDisk:', False),
            ('storeImage:imageData:forKey:toDisk:', False), ('syncStoreImage:forKey:', False),
            ('clearDisk', False), ('storeImage:forKey:', False), ('storeImage:forKey:toDisk:', False))]
        jd = [('JDImageCache', 'sharedImageCache', True, '@16@0:8'),
              ('SDImageCache', 'sharedImageCache', True, '@16@0:8'),
              ('SDImageCache', 'clearDisk', False, 'v16@0:8'),
              ('JDSDWebImageCacheManager', 'clearDisk', False, 'v16@0:8')]
        gurd = [('IESGurdKit', 'enable', True, 'B16@0:8'),
                ('IESGurdFilePaths', 'cacheRootDirectoryPath', True, '@16@0:8')]
        executable = native_tests.DynamicNativeReaderTests.executable()
        for target, methods, file_type, expected in (
                ('qq-current', qq, 2, 'collectedWithinDeclaredScope'),
                ('jd-current', jd, 2, 'partial'), ('gurd-current', gurd, 6, 'partial')):
            with self.subTest(target=target), tempfile.TemporaryDirectory(dir=ROOT / 'tmp') as temporary:
                work = Path(temporary)
                source, output, progress = work / 'Main', work / 'receipt.bin', work / 'progress.json'
                source.write_bytes(multi_owner_fixture(methods, file_type=file_type, relative=True))
                run = subprocess.run([str(executable), str(source), str(output), str(progress), target],
                                     capture_output=True, timeout=30)
                result = consumer.consume(output.read_bytes(), process_exit=run.returncode)
                self.assertEqual(result['state'], expected, result['gaps'])
                self.assertEqual(result['target']['id'], target)
                self.assertEqual({(row['owner'], row['selector'], row['classMethod'])
                                  for row in result['methods']},
                                 {(owner, selector, meta) for owner, selector, meta, _ in methods})
                self.assertNotIn('undeclaredSourceRead', result['gaps'])

    def test_native_oversized_method_keeps_other_bounded_methods_and_rejects_extra_read(self):
        with tempfile.TemporaryDirectory(dir=ROOT / 'tmp') as temporary:
            work = Path(temporary)
            source, output, progress = work / 'Main', work / 'receipt.bin', work / 'progress.json'
            full, meta = dynamic_fixture(long_function=True)
            source.write_bytes(full)
            run = subprocess.run([str(native_tests.DynamicNativeReaderTests.executable()),
                                  str(source), str(output), str(progress), 'jd-current'],
                                 capture_output=True, timeout=30)
            self.assertEqual(run.returncode, 1, run.stderr)
            raw = output.read_bytes()
            result = consumer.consume(raw, process_exit=run.returncode)
            self.assertEqual(result['state'], 'partial')
            self.assertEqual(result['readerStatus'], 'function-byte-budget')
            self.assertEqual({row['selector'] for row in result['methods']},
                             {'storeImage:imageData:forKey:toDisk:completion:',
                              'storeImageDataToDisk:forKey:'})
            self.assertNotIn('undeclaredSourceRead', result['gaps'])
            oversized = meta['functions'][0]
            self.assertFalse(any(row['offset'] == oversized for row in result['ranges']))
            records = native_tests.decode_receipt(raw)
            rows = [record(kind, offset, payload) for kind, offset, payload in records]
            extra = record(1, oversized, full[oversized:oversized + 16])
            rejected = consumer.consume(receipt(*rows[:-1], extra, rows[-1]), process_exit=1)
            self.assertEqual(rejected['methods'], [])
            self.assertIn('undeclaredSourceRead', rejected['gaps'])

    def test_native_missing_function_boundary_keeps_other_bounded_methods(self):
        with tempfile.TemporaryDirectory(dir=ROOT / 'tmp') as temporary:
            work = Path(temporary)
            source, output, progress = work / 'Main', work / 'receipt.bin', work / 'progress.json'
            full, meta = dynamic_fixture()
            full = bytearray(full)
            struct.pack_into('<Q', full, meta['expected'][0]['entryVM'] - BASE + 16,
                             BASE + meta['functions'][0] + 4)
            source.write_bytes(full)
            run = subprocess.run([str(native_tests.DynamicNativeReaderTests.executable()),
                                  str(source), str(output), str(progress), 'jd-current'],
                                 capture_output=True, timeout=30)
            self.assertEqual(run.returncode, 1, run.stderr)
            result = consumer.consume(output.read_bytes(), process_exit=run.returncode)
            self.assertEqual(result['state'], 'partial')
            self.assertEqual(result['readerStatus'], 'function-boundary-unavailable')
            self.assertEqual({row['selector'] for row in result['methods']},
                             {'storeImage:imageData:forKey:toDisk:completion:',
                              'storeImageDataToDisk:forKey:'})
            self.assertNotIn('undeclaredSourceRead', result['gaps'])

    def test_sealed_directory_binds_installation_target_digest_bundle_and_image(self):
        _, _, rows = complete_fixture_receipt()
        profile = get_profile('jd-r4')
        digest = profile_digest(profile)
        marker = record(5, payload=('jd-r4|' + digest).encode('ascii'))
        valid = ('CFBundleIdentifier\tcom.360buy.jdmobile\n'
                 'CFBundleShortVersionString\t171265\nCFBundleVersion\t16.2.0\n'
                 'CFBundleExecutable\tJDApp\ntarget-id\tjd-r4\n'
                 f'profile-digest\t{digest}\nimage\tPRIMARY\n'
                 'installation-before\tobserved\ninstallation-after\tstable\n')
        variants = ((valid, None, 'collectedWithinDeclaredScope'),
                    (valid.replace('com.360buy.jdmobile', 'com.tencent.mqq'), None, 'partial'),
                    (valid.replace('target-id\tjd-r4', 'target-id\tqq-current'), None, 'partial'),
                    (valid.replace(digest, '0' * 64), None, 'partial'),
                    (valid.replace('image\tPRIMARY', 'image\tFrameworks/AwemeCore.framework/AwemeCore'), None, 'partial'),
                    (valid.replace('installation-after\tstable\n', 'failure\tinstallation-changed\n'), None, 'partial'),
                    (valid.replace('target-id\tjd-r4\n', ''), None, 'partial'),
                    (valid, 'qq-current', 'partial'))
        for installation, target, expected in variants:
            with self.subTest(installation=installation, target=target), tempfile.TemporaryDirectory(dir=ROOT / 'tmp') as temporary:
                work = Path(temporary)
                (work / 'receipt.bin').write_bytes(receipt(rows[0], marker, *rows[1:]))
                (work / 'exit-code.txt').write_bytes(b'0\n')
                (work / 'reader-exit-code.txt').write_bytes(b'0\n')
                (work / 'installation.tsv').write_text(installation, encoding='ascii', newline='\n')
                (work / 'execution.json').write_text(
                    '{"schemaVersion":1,"readerStarted":true,"readerCommandStatus":0,'
                    '"readerCommandStatusSource":"timeout-command","supervisor":'
                    '{"deadlineConfiguredSeconds":190,"killGraceConfiguredSeconds":2},'
                    '"finalExitCode":0}\n', encoding='ascii')
                self.write_integrity_evidence(work)
                result = consumer.consume_directory(work, profile_id=target)
                self.assertEqual(result['state'], expected, result['gaps'])
                if expected == 'partial':
                    self.assertTrue(result['gaps'])

    def test_sealed_directory_missing_receipt_does_not_lose_known_target_or_failure(self):
        profile = get_profile('qq-current')
        with tempfile.TemporaryDirectory(dir=ROOT / 'tmp') as temporary:
            work = Path(temporary)
            (work / 'exit-code.txt').write_bytes(b'1\n')
            (work / 'installation.tsv').write_bytes(b'failure\tpayload-verification\n')
            result = consumer.consume_directory(work, profile_id=profile['id'])
            self.assertEqual(result['state'], 'partial')
            self.assertEqual(result['target']['id'], 'qq-current')
            self.assertFalse(result['target']['boundByReceipt'])
            self.assertIn('receipt:missing', result['gaps'])
            self.assertEqual(result['observedInstallation']['failures'], ['payload-verification'])

    def test_failure_keeps_every_actual_source_read_and_never_completes(self):
        raw = receipt(record(4, 8192), record(1, 0, b'abc'),
                      record(1, 0, b'abc'), record(2, payload=b'read-byte-budget'))
        result = consumer.consume(raw, process_exit=1)
        self.assertEqual(result['state'], 'partial')
        self.assertEqual(result['readCount'], 2)
        self.assertEqual(result['readBytes'], 6)
        self.assertEqual(len(result['ranges']), 2)
        self.assertEqual(result['readerStatus'], 'read-byte-budget')
        self.assertFalse(result['runtimeABIValidated'])
        self.assertFalse(result['contractValidated'])

    def test_terminal_record_must_be_last_and_identity_first(self):
        variants = [receipt(record(2, payload=b'complete'), record(4, 8192)),
                    receipt(record(4, 8192), record(2, payload=b'complete'), record(1, 0, b'x')),
                    receipt(record(4, 8192), record(4, 8192)),
                    receipt(record(4, 8192, b'x')),
                    receipt(record(4, 8192), record(2, 1, b'complete'))]
        for raw in variants:
            with self.subTest(raw=raw), self.assertRaises(ValueError):
                consumer.parse_receipt(raw)

    def test_truncation_is_preserved_as_partial(self):
        raw = receipt(record(4, 8192), record(1, 2, b'abc'))
        for suffix in (b'', b'\x01', struct.pack('<BQI', 1, 6, 10) + b'aa'):
            with self.subTest(suffix=suffix):
                result = consumer.consume(raw + suffix, process_exit=1)
                self.assertEqual(result['state'], 'partial')
                self.assertEqual(result['readCount'], 1)
                self.assertEqual(result['readBytes'], 3)
                self.assertIsNone(result['readerStatus'])
                self.assertTrue(result['framingGap'])

    def test_budget_counts_duplicate_reads_and_rejects_out_of_image(self):
        duplicate = record(1, 0, b'x' * 1024)
        with self.assertRaisesRegex(ValueError, 'readByteBudget'):
            consumer.parse_receipt(receipt(record(4, 8388609), duplicate * 8193))
        with self.assertRaisesRegex(ValueError, 'readCountBudget'):
            consumer.parse_receipt(receipt(record(4, 1), record(1, 0, b'x') * 100001))
        with self.assertRaisesRegex(ValueError, 'imageBounds'):
            consumer.parse_receipt(receipt(record(4, 4), record(1, 4, b'x')))

    def test_method_records_are_fixed_scope_strict_ascii_and_unique(self):
        good = b'JDImageCache|sharedImageCache|1|4096|8192|100|16|@16@0:8'
        parsed = consumer.parse_receipt(receipt(record(4, 8192), record(3, payload=good)))
        self.assertEqual(parsed['methods'][0]['selector'], 'sharedImageCache')
        for bad in (good.replace(b'JDImageCache', b'Other'), good.replace(b'|1|', b'|0|'),
                    good + b'\n', good.replace(b'|4096|', b'|-1|'),
                    good.replace(b'|16|', b'|8193|'), good.replace(b'@16@0:8', b'\xff')):
            with self.subTest(bad=bad), self.assertRaises(ValueError):
                consumer.parse_receipt(receipt(record(4, 8192), record(3, payload=bad)))
        with self.assertRaisesRegex(ValueError, 'duplicateMethod'):
            consumer.parse_receipt(receipt(record(4, 8192), record(3, payload=good), record(3, payload=good)))

    def test_unverified_completion_is_not_accepted(self):
        raw = receipt(record(4, 8192), record(2, payload=b'complete'))
        for code in (None, 0, 1):
            with self.subTest(code=code):
                result = consumer.consume(raw, process_exit=code)
                self.assertEqual(result['state'], 'partial')
                self.assertFalse(result['runtimeABIValidated'])
                self.assertTrue(result['gaps'])

    def test_current_image_chain_replays_absolute_and_relative_methods(self):
        for relative in (False, True):
            with self.subTest(relative=relative):
                full, meta, rows = complete_fixture_receipt(relative=relative)
                result = consumer.consume(receipt(*rows), process_exit=0)
                self.assertEqual(result['gaps'], [])
                self.assertEqual(result['state'], 'collectedWithinDeclaredScope')
                self.assertEqual(result['scannedClasses'], 8)
                self.assertEqual(len(result['methods']), 3)
                self.assertEqual(result['identity']['size'], len(full))
                self.assertFalse(result['runtimeABIValidated'])

    def test_omitted_class_duplicate_owner_forged_method_and_extra_code_rejected(self):
        full, meta, rows = complete_fixture_receipt()
        first_class = record(1, meta['classdata'], full[meta['classdata']:meta['classdata'] + 40])
        missing = list(rows)
        missing.remove(first_class)
        extra = rows[:-2] + [record(1, meta['functions'][3], full[meta['functions'][3]:meta['functions'][3] + 4])] + rows[-2:]
        forged = list(rows)
        index = next(i for i, row in enumerate(rows) if row[0] == 3)
        forged[index] = forged[index].replace(b'@16@0:8', b'v16@0:8')
        _, _, duplicate = complete_fixture_receipt(target_indices=(0, 7))
        for variant, wanted in ((missing, 'class:'), (extra, 'undeclaredSourceRead'),
                                (forged, 'methodClaimMismatch'), (duplicate, 'class-ambiguous')):
            with self.subTest(wanted=wanted):
                result = consumer.consume(receipt(*variant), process_exit=0)
                self.assertEqual(result['state'], 'partial')
                self.assertTrue(any(wanted in gap for gap in result['gaps']), result['gaps'])

    def test_current_source_identity_needs_end_check_and_process_success(self):
        _, _, rows = complete_fixture_receipt()
        for raw, code, gap in ((receipt(*rows[:-2], rows[-1]), 0, 'missingFinalHeaderCheck'),
                               (receipt(*rows), 1, 'processFailed'),
                               (receipt(*rows), None, 'exitUnverified')):
            result = consumer.consume(raw, process_exit=code)
            self.assertEqual(result['state'], 'partial')
            self.assertIn(gap, result['gaps'])

    def test_aborted_process_preserves_header_identity_and_prior_bytes(self):
        full, meta, rows = complete_fixture_receipt()
        for code in (-11, 0xc0000005):
            with self.subTest(code=code):
                result = consumer.consume(receipt(*rows[:4]), process_exit=code)
                self.assertEqual(result['state'], 'partial')
                self.assertEqual(result['identity']['size'], len(full))
                self.assertEqual(result['identity']['headerSHA256'], consumer.hashlib.sha256(meta['header']).hexdigest())
                self.assertEqual(result['processExit'], code)
                self.assertIn('processFailed', result['gaps'])

    def test_native_receipt_replays_large_last_owner_relative_and_partial(self):
        executable = Path(os.environ['CK_DYNAMIC_READER']) if 'CK_DYNAMIC_READER' in os.environ else native_tests.DynamicNativeReaderTests.executable()
        (ROOT / 'tmp').mkdir(exist_ok=True)
        for name, options, expected in (
                ('last', dict(class_count=27547), 'collectedWithinDeclaredScope'),
                ('relative', dict(relative=True), 'collectedWithinDeclaredScope'),
                ('missing', dict(class_count=27547, target_indices=()), 'partial')):
            with self.subTest(name=name), tempfile.TemporaryDirectory(dir=ROOT / 'tmp', prefix='dynamic-replay-') as temporary:
                work = Path(temporary)
                full, _ = dynamic_fixture(**options)
                source, output, progress = work / 'Main', work / 'receipt.bin', work / 'progress.json'
                source.write_bytes(full)
                run = subprocess.run([str(executable), str(source), str(output), str(progress)],
                                     capture_output=True, timeout=60)
                self.assertTrue(progress.is_file())
                checkpoint = json.loads(progress.read_text(encoding='ascii'))
                self.assertEqual(checkpoint['complete'], expected == 'collectedWithinDeclaredScope')
                result = consumer.consume(output.read_bytes(), process_exit=run.returncode)
                self.assertEqual(result['state'], expected, result['gaps'])
                self.assertFalse(result['runtimeABIValidated'])
                self.assertFalse(result['contractValidated'])
                self.assertEqual(result['identity']['size'], len(full))
                if name == 'last':
                    self.assertEqual(result['scannedClasses'], 27547)
                    self.assertGreater(result['readCount'], 4096)
                    self.assertLessEqual(result['readCount'], 100000)
                    self.assertLessEqual(result['readBytes'], 8388608)

    def test_result_directory_uses_final_wrapper_exit_and_current_installation(self):
        _, _, rows = complete_fixture_receipt()
        valid = ('CFBundleIdentifier\tcom.360buy.jdmobile\n'
                 'CFBundleShortVersionString\t171265\nCFBundleVersion\t16.2.0\n'
                 'CFBundleExecutable\tJDApp\ninstallation-before\tobserved\n'
                 'installation-after\tstable\n')
        (ROOT / 'tmp').mkdir(exist_ok=True)
        for exit_code, installation, expected in ((0, valid, 'collectedWithinDeclaredScope'),
                                                  (1, valid.replace('installation-after\tstable\n', 'failure\tinstallation-changed\n'), 'partial')):
            with self.subTest(exit_code=exit_code), tempfile.TemporaryDirectory(dir=ROOT / 'tmp') as temporary:
                work = Path(temporary)
                (work / 'receipt.bin').write_bytes(receipt(*rows))
                (work / 'exit-code.txt').write_bytes(f'{exit_code}\n'.encode('ascii'))
                (work / 'reader-exit-code.txt').write_bytes(b'0\n')
                (work / 'progress.json').write_text(
                    '{"schemaVersion":1,"state":"complete","phase":"finished",'
                    '"reason":"complete","classesScanned":8,"methodsScanned":3,'
                    '"bytesScanned":512,"elapsedMs":12,"complete":true}\n', encoding='ascii')
                (work / 'execution.json').write_text(
                    '{"schemaVersion":1,"readerStarted":true,"readerCommandStatus":0,'
                    '"readerCommandStatusSource":"timeout-command","supervisor":'
                    '{"deadlineConfiguredSeconds":190,"killGraceConfiguredSeconds":2},'
                    f'"finalExitCode":{exit_code}' + '}\n', encoding='ascii')
                (work / 'installation.tsv').write_bytes(installation.encode('ascii'))
                self.write_integrity_evidence(work)
                result = consumer.consume_directory(work)
                self.assertEqual(result['state'], expected, result['gaps'])
                self.assertEqual(result['processExit'], exit_code)
                if exit_code == 0:
                    self.assertEqual(result['execution']['readerCommandStatus'], 0)
                else:
                    self.assertEqual(result['execution']['readerCommandStatus'], 0)
                    self.assertIn('installation:failure:installation-changed', result['gaps'])
                self.assertEqual(result['observedInstallation']['fields']['CFBundleShortVersionString'], '171265')
                self.assertFalse(result['observedInstallation']['runtimeValidated'])

    def test_directory_cannot_complete_without_unique_stable_matching_installation(self):
        _, _, rows = complete_fixture_receipt()
        valid = ('CFBundleIdentifier\tcom.360buy.jdmobile\n'
                 'CFBundleShortVersionString\t171265\nCFBundleVersion\t16.2.0\n'
                 'CFBundleExecutable\tJDApp\ninstallation-before\tobserved\n'
                 'installation-after\tstable\n')
        variants = (valid.replace('com.360buy.jdmobile', 'com.other.app'),
                    valid.replace('installation-after\tstable\n', ''),
                    valid + 'CFBundleVersion\t16.2.0\n',
                    valid.replace('installation-before\tobserved\n', '') + 'installation-before\tobserved\n',
                    valid.replace('171265', '171265\r'),
                    valid.replace('CFBundleVersion\t16.2.0\n', ''))
        for installation in variants:
            with self.subTest(installation=installation), tempfile.TemporaryDirectory(dir=ROOT / 'tmp') as temporary:
                work = Path(temporary)
                (work / 'receipt.bin').write_bytes(receipt(*rows))
                (work / 'exit-code.txt').write_bytes(b'0\n')
                (work / 'reader-exit-code.txt').write_bytes(b'0\n')
                (work / 'installation.tsv').write_bytes(installation.encode('ascii'))
                result = consumer.consume_directory(work)
                self.assertEqual(result['state'], 'partial')
                self.assertTrue(any(gap.startswith('installation:') for gap in result['gaps']), result['gaps'])

    def test_directory_does_not_substitute_reader_exit_or_lose_early_failure(self):
        with tempfile.TemporaryDirectory(dir=ROOT / 'tmp') as temporary:
            work = Path(temporary)
            (work / 'reader-exit-code.txt').write_bytes(b'0\n')
            (work / 'installation.tsv').write_bytes(b'failure\tpayload-verification\n')
            result = consumer.consume_directory(work)
            self.assertEqual(result['state'], 'partial')
            self.assertIsNone(result['processExit'])
            self.assertIn('finalExit:missing', result['gaps'])
            self.assertIn('receipt:missing', result['gaps'])
            self.assertIn('execution:missing', result['gaps'])
            self.assertIn('payload-verification', result['observedInstallation']['failures'])

    def test_directory_reports_missing_execution_record(self):
        with tempfile.TemporaryDirectory(dir=ROOT / 'tmp') as temporary:
            work = Path(temporary)
            (work / 'exit-code.txt').write_bytes(b'137\n')
            (work / 'reader-exit-code.txt').write_bytes(b'137\n')
            result = consumer.consume_directory(work)
            self.assertIsNone(result['execution'])
            self.assertIn('execution:missing', result['gaps'])

    def test_directory_invalid_receipt_is_reported_with_installation_failure(self):
        with tempfile.TemporaryDirectory(dir=ROOT / 'tmp') as temporary:
            work = Path(temporary)
            (work / 'exit-code.txt').write_bytes(b'1\n')
            (work / 'installation.tsv').write_bytes(b'failure\tpayload-verification\n')
            (work / 'receipt.bin').write_bytes(b'not-a-receipt')
            result = consumer.consume_directory(work)
            self.assertEqual(result['state'], 'partial')
            self.assertEqual(result['processExit'], 1)
            self.assertIn('receipt:invalid:receiptMagic', result['gaps'])
            self.assertEqual(result['observedInstallation']['failures'], ['payload-verification'])
            self.assertIsNone(result['identity'])

    def test_directory_preserves_running_reader_checkpoint_after_exit_137(self):
        with tempfile.TemporaryDirectory(dir=ROOT / 'tmp') as temporary:
            work = Path(temporary)
            (work / 'exit-code.txt').write_bytes(b'137\n')
            (work / 'reader-exit-code.txt').write_bytes(b'137\n')
            (work / 'installation.tsv').write_bytes(
                b'CFBundleIdentifier\tcom.360buy.jdmobile\n'
                b'CFBundleShortVersionString\t171265\nCFBundleVersion\t16.2.0\n'
                b'CFBundleExecutable\tJD4iPhone\ninstallation-before\tobserved\n'
                b'installation-after\tstable\n')
            (work / 'progress.json').write_text(
                '{"schemaVersion":1,"state":"running","phase":"classlist",'
                '"reason":"running","classesScanned":256,"methodsScanned":0,'
                '"bytesScanned":32768,"elapsedMs":1500,"complete":false}\n',
                encoding='ascii')
            (work / 'execution.json').write_text(
                '{"schemaVersion":1,"readerStarted":true,"readerCommandStatus":137,'
                '"readerCommandStatusSource":"timeout-command","supervisor":'
                '{"deadlineConfiguredSeconds":190,"killGraceConfiguredSeconds":2},'
                '"finalExitCode":137}\n', encoding='ascii')
            result = consumer.consume_directory(work)
            self.assertEqual(result['processExit'], 137)
            self.assertEqual(result['state'], 'partial')
            self.assertEqual(result['readerProgress']['phase'], 'classlist')
            self.assertEqual(result['readerProgress']['classesScanned'], 256)
            self.assertFalse(result['readerProgress']['complete'])
            self.assertIn('receipt:missing', result['gaps'])
            self.assertNotIn('reader:killedByTimeout', result['gaps'])

    def test_directory_consumes_persistent_payload_validation_and_reader_integrity_evidence(self):
        with tempfile.TemporaryDirectory(dir=ROOT / 'tmp') as temporary:
            work = Path(temporary)
            (work / 'exit-code.txt').write_bytes(b'1\n')
            (work / 'installation.tsv').write_bytes(b'failure\tpayload-verification\n')
            (work / 'payload-verification.txt').write_bytes(
                b'run.sh: OK\nck-private-reader: FAILED\n')
            (work / 'reader-integrity.tsv').write_bytes(
                b'before-verification\t' + b'a' * 64 + b'\t755:70056\n'
                b'after-verification-failure\t' + b'b' * 64 + b'\t755:70064\n')
            result = consumer.consume_directory(work, profile_id='gurd-current')
            self.assertEqual(result['state'], 'partial')
            self.assertEqual(result['payloadVerification']['readerHashStatus'], 'mismatch')
            self.assertEqual(result['readerIntegrity']['before-verification']['sha256'], 'a' * 64)
            self.assertEqual(result['readerIntegrity']['after-verification-failure']['sha256'], 'b' * 64)
            self.assertIn('evidence:payloadVerification:hashMismatch', result['gaps'])

    def test_directory_preserves_hash_mismatch_when_sha256sum_warning_is_present(self):
        variants = (
            (b'run.sh: OK\nck-private-reader: FAILED\n'
             b'sha256sum: WARNING: 1 computed checksum did NOT match\n', True),
            (b'run.sh: FAILED\nck-private-reader: FAILED\n'
             b'sha256sum: WARNING: 2 computed checksums did NOT match\n', True),
            (b'run.sh: OK\nck-private-reader: FAILED\n'
             b'sha256sum: WARNING: 2 computed checksums did NOT match\n', False),
            (b'run.sh: OK\nck-private-reader: FAILED\nUNKNOWN WARNING\n', False),
            (b'run.sh: OK\nck-private-reader: OK\n'
             b'sha256sum: WARNING: 1 computed checksum did NOT match\n', False),
        )
        for payload, valid_warning in variants:
            with self.subTest(payload=payload), tempfile.TemporaryDirectory(dir=ROOT / 'tmp') as temporary:
                work = Path(temporary)
                (work / 'exit-code.txt').write_bytes(b'1\n')
                (work / 'installation.tsv').write_bytes(b'failure\tpayload-verification\n')
                (work / 'payload-verification.txt').write_bytes(payload)
                (work / 'reader-integrity.tsv').write_bytes(
                    b'before-verification\t' + b'a' * 64 + b'\t755:70056\n'
                    b'after-verification-failure\t' + b'b' * 64 + b'\t755:70064\n')
                result = consumer.consume_directory(work, profile_id='gurd-current')
                if valid_warning:
                    self.assertEqual(result['payloadVerification']['readerHashStatus'], 'mismatch')
                    self.assertIn('evidence:payloadVerification:hashMismatch', result['gaps'])
                    self.assertNotIn('evidence:payloadVerification:invalidOutput', result['gaps'])
                else:
                    self.assertIn('evidence:payloadVerification:invalidOutput', result['gaps'])

    def test_directory_rejects_reader_execution_status_mismatch(self):
        with tempfile.TemporaryDirectory(dir=ROOT / 'tmp') as temporary:
            work = Path(temporary)
            (work / 'exit-code.txt').write_bytes(b'137\n')
            (work / 'reader-exit-code.txt').write_bytes(b'0\n')
            (work / 'execution.json').write_text(
                '{"schemaVersion":1,"readerStarted":true,"readerCommandStatus":137,'
                '"readerCommandStatusSource":"timeout-command","supervisor":'
                '{"deadlineConfiguredSeconds":190,"killGraceConfiguredSeconds":2},'
                '"finalExitCode":137}\n', encoding='ascii')
            result = consumer.consume_directory(work)
            self.assertIsNone(result['execution'])
            self.assertIn('execution:readerExitMismatch', result['gaps'])

    def test_integrity_failure_does_not_require_the_file_to_change_during_verification(self):
        with tempfile.TemporaryDirectory(dir=ROOT / 'tmp') as temporary:
            work = Path(temporary)
            (work / 'reader-integrity.tsv').write_text(
                ''.join(f'{phase}\t{"a" * 64}\t755:70056\n' for phase in
                        ('before-verification', 'after-verification-failure')), encoding='ascii')
            gaps = []
            observed = consumer._reader_integrity(work, gaps, reader_exit=None)
            self.assertEqual(observed['before-verification']['sha256'], 'a' * 64)
            self.assertEqual(gaps, [], 'a file already different from the manifest need not change again')

    def test_integrity_requires_ordered_nonempty_available_snapshots(self):
        variants = (
            (b'', 'readerIntegrity:invalidSequence'),
            (b'after-verification\t' + b'a' * 64 + b'\t755:1\n'
             b'before-verification\t' + b'a' * 64 + b'\t755:1\n', 'readerIntegrity:invalidSequence'),
            (b'before-verification\tunavailable\tunavailable\n'
             b'after-verification\tunavailable\tunavailable\n', 'readerIntegrity:unavailable'),
            (b'before-verification\t' + b'a' * 64 + b'\t755:1', 'readerIntegrity:invalidEvidence'),
        )
        for raw, expected in variants:
            with self.subTest(raw=raw), tempfile.TemporaryDirectory(dir=ROOT / 'tmp') as temporary:
                work = Path(temporary)
                (work / 'reader-integrity.tsv').write_bytes(raw)
                gaps = []
                consumer._reader_integrity(work, gaps, reader_exit=None)
                self.assertIn(expected, gaps)

    def test_payload_verification_invalid_bytes_do_not_abort_directory_review(self):
        with tempfile.TemporaryDirectory(dir=ROOT / 'tmp') as temporary:
            work = Path(temporary)
            (work / 'payload-verification.txt').write_bytes(b'run.sh: OK\n\xff\n')
            result = consumer.consume_directory(work)
            self.assertEqual(result['state'], 'partial')
            self.assertIsNone(result['payloadVerification'])
            self.assertIn('evidence:payloadVerification:invalidOutput', result['gaps'])

    def test_payload_verification_phase_and_reader_exit_cannot_contradict_the_result(self):
        for phase, status in (('after-verification-failure', 'OK'), ('after-verification', 'FAILED')):
            with self.subTest(phase=phase), tempfile.TemporaryDirectory(dir=ROOT / 'tmp') as temporary:
                work = Path(temporary)
                (work / 'reader-integrity.tsv').write_text(
                    ''.join(f'{stage}\t{"a" * 64}\t755:70056\n' for stage in
                            ('before-verification', phase)), encoding='ascii')
                (work / 'payload-verification.txt').write_text(
                    f'run.sh: OK\nck-private-reader: {status}\n', encoding='ascii')
                gaps = []
                integrity = consumer._reader_integrity(work, gaps, reader_exit=0)
                consumer._payload_verification(work, integrity, gaps)
                self.assertIn('readerIntegrity:readerExitSequenceMismatch', gaps)
                self.assertIn('payloadVerification:phaseMismatch', gaps)

    def test_batch_preserves_global_payload_validation_and_integrity(self):
        with tempfile.TemporaryDirectory(dir=ROOT / 'tmp') as temporary:
            work = Path(temporary)
            (work / 'index.tsv').write_bytes(b'')
            (work / 'exit-code.txt').write_bytes(b'1\n')
            (work / 'installation.tsv').write_bytes(b'failure\tpayload-verification\n')
            (work / 'payload-verification.txt').write_bytes(
                b'run.sh: OK\nck-private-reader: FAILED\n'
                b'sha256sum: WARNING: 1 computed checksum did NOT match\n')
            (work / 'reader-integrity.tsv').write_text(
                ''.join(f'{phase}\t{"a" * 64}\t755:70056\n' for phase in
                        ('before-verification', 'after-verification-failure')), encoding='ascii')
            result = consumer.consume_batch(work)
            self.assertEqual(result['payloadVerification']['readerHashStatus'], 'mismatch')
            self.assertEqual(result['readerIntegrity']['before-verification']['sha256'], 'a' * 64)
            self.assertIn('evidence:payloadVerification:hashMismatch', result['gaps'])
            self.assertEqual([target['state'] for target in result['targets']], ['notAttempted'] * 3)

    def test_execution_copy_corruption_and_incomplete_evidence_remain_partial(self):
        original = b'own tool fixture'
        digest = consumer.hashlib.sha256(original).hexdigest()
        variants = (
            ('before-execution\t' + digest + '\n', original, 'executionCopy:invalidEvidence'),
            ('before-execution\t' + digest + '\nafter-execution\t' + digest + '\n',
             b'changed', 'executionCopy:outputHashMismatch'),
            ('before-execution\t' + 'b' * 64 + '\nafter-execution\t' + digest + '\n',
             original, 'executionCopy:sealedHashMismatch'),
        )
        for text, payload, gap in variants:
            with self.subTest(gap=gap), tempfile.TemporaryDirectory(dir=ROOT / 'tmp') as temporary:
                work = Path(temporary)
                (work / 'execution-integrity.tsv').write_text(text, encoding='ascii', newline='\n')
                (work / 'reader-execution').write_bytes(payload)
                gaps = []
                consumer._execution_copy(work, digest, gaps)
                self.assertIn(gap, gaps)

    def test_directory_requires_reader_exit_when_execution_says_reader_started(self):
        with tempfile.TemporaryDirectory(dir=ROOT / 'tmp') as temporary:
            work = Path(temporary)
            (work / 'exit-code.txt').write_bytes(b'137\n')
            (work / 'progress.json').write_text(
                '{"schemaVersion":1,"state":"running","phase":"classlist",'
                '"reason":"running","classesScanned":256,"methodsScanned":0,'
                '"bytesScanned":32768,"elapsedMs":1500,"complete":false}\n',
                encoding='ascii')
            (work / 'execution.json').write_text(
                '{"schemaVersion":1,"readerStarted":true,"readerCommandStatus":null,'
                '"readerCommandStatusSource":"not-recorded","supervisor":'
                '{"deadlineConfiguredSeconds":190,"killGraceConfiguredSeconds":2},'
                '"finalExitCode":137}\n', encoding='ascii')
            result = consumer.consume_directory(work)
            self.assertTrue(result['execution']['readerStarted'])
            self.assertIn('execution:readerCommandStatusMissing', result['gaps'])
            self.assertIn('execution:readerExitMissing', result['gaps'])
            self.assertEqual(result['readerProgress']['phase'], 'classlist')
            self.assertEqual(result['readerProgress']['classesScanned'], 256)

    def test_directory_rejects_reader_artifacts_when_execution_says_not_started(self):
        with tempfile.TemporaryDirectory(dir=ROOT / 'tmp') as temporary:
            work = Path(temporary)
            (work / 'exit-code.txt').write_bytes(b'1\n')
            (work / 'reader-exit-code.txt').write_bytes(b'0\n')
            (work / 'receipt.bin').write_bytes(b'not-a-receipt')
            (work / 'progress.json').write_text(
                '{"schemaVersion":1,"state":"running","phase":"classlist",'
                '"reason":"running","classesScanned":1,"methodsScanned":0,'
                '"bytesScanned":8,"elapsedMs":1,"complete":false}\n', encoding='ascii')
            (work / 'execution.json').write_text(
                '{"schemaVersion":1,"readerStarted":false,"readerCommandStatus":null,'
                '"readerCommandStatusSource":"not-started","supervisor":'
                '{"deadlineConfiguredSeconds":190,"killGraceConfiguredSeconds":2},'
                '"finalExitCode":1}\n', encoding='ascii')
            result = consumer.consume_directory(work)
            self.assertIsNone(result['execution'])
            self.assertIn('execution:readerArtifactsBeforeStart', result['gaps'])

    def test_directory_rejects_invalid_reader_checkpoint_without_trusting_it(self):
        with tempfile.TemporaryDirectory(dir=ROOT / 'tmp') as temporary:
            work = Path(temporary)
            (work / 'exit-code.txt').write_bytes(b'137\n')
            (work / 'installation.tsv').write_bytes(b'failure\tpayload-verification\n')
            (work / 'progress.json').write_text(
                '{"schemaVersion":1,"state":"complete","phase":"finished",'
                '"reason":"complete","classesScanned":1,"methodsScanned":3,'
                '"bytesScanned":42,"elapsedMs":1,"complete":true}\n',
                encoding='ascii')
            (work / 'execution.json').write_text(
                '{"schemaVersion":1,"readerStarted":true,"readerCommandStatus":137,'
                '"readerCommandStatusSource":"timeout-command","supervisor":'
                '{"deadlineConfiguredSeconds":190,"killGraceConfiguredSeconds":2},'
                '"finalExitCode":137}\n', encoding='ascii')
            result = consumer.consume_directory(work)
            self.assertIsNone(result['readerProgress'])
            self.assertIn('progress:inconsistentWithExit', result['gaps'])

    def test_directory_cli_cannot_override_missing_wrapper_exit(self):
        with tempfile.TemporaryDirectory(dir=ROOT / 'tmp') as temporary:
            work = Path(temporary)
            result_file = work / 'review.json'
            command = [sys.executable, str(ROOT / 'scripts/private_dynamic_receipt.py'),
                       str(work), '--output', str(result_file)]
            overridden = subprocess.run(command + ['--exit-code', '0'], capture_output=True, timeout=30)
            self.assertEqual(overridden.returncode, 2)
            self.assertFalse(result_file.exists())
            actual = subprocess.run(command, capture_output=True, timeout=30)
            self.assertEqual(actual.returncode, 1)
            report = json.loads(result_file.read_text(encoding='utf-8'))
            self.assertEqual(report['state'], 'partial')
            self.assertIsNone(report['processExit'])
            self.assertIn('finalExit:missing', report['gaps'])

    def test_single_receipt_cli_rejects_oversized_file_before_consumption(self):
        with tempfile.TemporaryDirectory(dir=ROOT / 'tmp') as temporary:
            work = Path(temporary)
            source, output = work / 'receipt.bin', work / 'review.json'
            with source.open('wb') as target:
                target.write(b'CKDYN01\0')
                target.seek(consumer.FRAME_LIMIT)
                target.write(b'x')
            run = subprocess.run([sys.executable, str(ROOT / 'scripts/private_dynamic_receipt.py'),
                                  str(source), '--exit-code', '0', '--output', str(output)],
                                 capture_output=True, timeout=30)
            self.assertEqual(run.returncode, 2, run.stderr)
            self.assertIn(b'receipt:sizeLimit', run.stderr)
            self.assertFalse(output.exists())


if __name__ == '__main__':
    unittest.main()
