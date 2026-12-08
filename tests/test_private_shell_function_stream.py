"""Large valid tables must keep target boundaries without a per-function list.

New file. Rejecting a valid 4.3M-entry table, accepting noncanonical deltas, or
silently dropping recovered metadata from a partial receipt breaks these tests.
"""
from pathlib import Path
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch
import base64
import hashlib
from host_shell_environment import HOST_TOOLS_PREFIX, shell_environment

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'scripts'))
sys.path.insert(0, str(ROOT / 'tests'))
from device_collection_sources import technical_macho as parser
from private_shell_receipt import consume
from test_private_shell_receipt import shell_fixture, raw

BASE = 0x100000000
COUNT = 4307375


class FunctionStreamTests(unittest.TestCase):
    def layout(self):
        return {'segments': [{'name': '__TEXT', 'vm_address': BASE,
                              'file_size': COUNT * 4 + 8}]}

    def test_targeted_decoder_checks_all_entries_with_constant_target_storage(self):
        table = b'\x04' * COUNT + b'\0' * 5
        targets = (BASE + 4, BASE + (COUNT - 1) * 4, BASE + COUNT * 4)
        decoded = parser.parse_function_starts(table, self.layout(), target_vms=targets)
        self.assertEqual(decoded['starts'], [BASE + 4, BASE + 8,
                         BASE + (COUNT - 1) * 4, BASE + COUNT * 4])
        self.assertEqual(decoded['function_count'], COUNT)
        self.assertEqual(decoded['terminator_offset'], COUNT)
        self.assertEqual(decoded['encoded_bytes'], COUNT + 5)
        with self.assertRaisesRegex(ValueError, 'nonzeroFunctionStartsPadding'):
            parser.parse_function_starts(table[:-1] + b'\x04', self.layout(), target_vms=targets)

    def run_awk(self, table):
        (ROOT / 'tmp').mkdir(exist_ok=True)
        with tempfile.TemporaryDirectory(dir=ROOT / 'tmp', prefix='function-stream-') as directory:
            work = Path(directory)
            (work / 'table').write_bytes(table)
            shutil.copyfile(ROOT / 'scripts/device_collection_sources/private-shell-scan.awk', work / 'scan.awk')
            result = subprocess.run([shutil.which('bash'), '--noprofile', '--norc', '-c',
                HOST_TOOLS_PREFIX + 'set -o pipefail; od -An -v -tu4 table | '
                'awk -v mode=functions -v want=4294967300 -v base=4294967296 '
                f'-v textend={BASE+COUNT*4+8} -v total={len(table)} -f scan.awk'],
                cwd=work, env=shell_environment(), text=True, capture_output=True, timeout=60)
        return result

    def test_real_awk_accepts_dense_table_and_emits_only_wanted_successor(self):
        result = self.run_awk(b'\x04' * COUNT + b'\0' * 5)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.strip(), '4294967300 4294967304')

    def test_real_awk_rejects_noncanonical_uleb_even_after_requested_boundary(self):
        result = self.run_awk(b'\x04\x04\x84\x00\x00')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('uleb-noncanonical', result.stderr)

    def test_partial_receipt_keeps_proved_metadata_and_exact_missing_body_ranges(self):
        lines, _, _, expected = shell_fixture(relative=True)
        bodies = {item['offset'] for item in expected}
        retained = [line for line in lines[:-3] if not line.startswith('METHOD|') and not
                    (line.startswith('RANGE|') and int(line.split('|')[1]) in bodies)]
        retained += ['STATUS|invalid-function-starts', lines[-1]]
        report = consume(raw(retained), process_exit=1, profile_id='qq-current')
        self.assertEqual(report['state'], 'partial')
        self.assertEqual(report['methods'], [])
        self.assertEqual(len(report['incompleteMethods']), 10)
        for item in report['incompleteMethods']:
            self.assertFalse(item['bodyRetained'])
            self.assertFalse(item['scannerClaimPresent'])
            self.assertEqual(item['missingCodeRange'], {'offset': item['offset'], 'length': 16})
        self.assertEqual({(item['offset'], item['length']) for item in report['incompleteMethods']},
                         {(item['offset'], 16) for item in expected})

    def test_invalid_table_is_checked_once_for_a_batch_of_known_targets(self):
        _, full, layout, expected = shell_fixture()
        table = layout['function_starts']
        data = bytearray(full)
        data[table['offset']:table['offset']+table['length']] = b'\x80' * table['length']
        image = parser.SparseImage(layout, [(0, bytes(data))], layout['uuid'])
        image.prepare_function_bounds(tuple(row['implementationVM'] for row in expected))
        with patch.object(parser, 'parse_function_starts', wraps=parser.parse_function_starts) as decode:
            results = [image.resolve_function_bounds(row['implementationVM']) for row in expected]
        self.assertTrue(all(row['state'] == 'invalid' for row in results))
        self.assertEqual(decode.call_count, 1)

    def test_invalid_boundary_keeps_metadata_without_guessing_body_extent(self):
        lines, _, layout, expected = shell_fixture()
        table = layout['function_starts']
        kept = []
        for line in lines:
            if line.startswith('METHOD|'):
                continue
            if line.startswith(f'RANGE|{table["offset"]}|'):
                fields = line.split('|')
                data = base64.b64decode(fields[4])[:-1] + b'\x04'
                fields[3] = hashlib.sha256(data).hexdigest()
                fields[4] = base64.b64encode(data).decode('ascii')
                line = '|'.join(fields)
            kept.append(line)
        report = consume(raw(kept), process_exit=1, profile_id='qq-current')
        self.assertEqual(len(report['incompleteMethods']), len(expected))
        for row in report['incompleteMethods']:
            self.assertEqual(row['boundaryState'], 'invalid')
            self.assertNotIn('length', row)
            self.assertNotIn('missingCodeRange', row)
            self.assertIn(row['implementationVM'], {item['implementationVM'] for item in expected})


if __name__ == '__main__':
    unittest.main(verbosity=2)
