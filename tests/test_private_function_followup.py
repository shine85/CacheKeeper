"""Source-bound fixed reads. Synthetic bytes are not device evidence. New file."""
import copy
import hashlib
import os
from pathlib import Path
import shlex
import shutil
import struct
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(ROOT / 'scripts'), str(ROOT / 'tests')]
from native_test_batch import _run_process
from host_shell_environment import HOST_TOOLS_PREFIX, shell_environment
from test_private_shell_receipt import shell_fixture, raw
from test_private_shell_launcher import shell_path
import private_contract_candidate as fixed
try:
    import private_function_followup as followup
except ModuleNotFoundError:
    followup = None

INSTALLATION = (b'CFBundleIdentifier\tcom.ss.iphone.ugc.Aweme\n'
    b'CFBundleShortVersionString\t41.4.0\nCFBundleVersion\t414023\n'
    b'target-id\tgurd-current\nimage\tFrameworks/AwemeCore.framework/AwemeCore\n'
    b'installation-before\tobserved\ninstallation-after\tstable\n')


class FunctionFollowupTests(unittest.TestCase):
    def setUp(self):
        self.assertIsNotNone(followup, 'source-bound function followup must exist')
        lines, self.image, self.layout, self.methods = shell_fixture(profile_id='gurd-current', relative=True)
        self.baseline = raw(lines)
        self.retained = self.methods[0]['implementationVM']
        self.last = self.methods[-1]['implementationVM'] + 16

    def plan(self, targets):
        return followup.build_plan(self.baseline, installation_raw=INSTALLATION,
            target_vms=targets, expected_uuid=self.layout['uuid'])

    def invoke(self, recipe, image=None, environment=None):
        temp = tempfile.TemporaryDirectory(dir=ROOT / 'tmp', prefix='function-followup-')
        self.addCleanup(temp.cleanup)
        work = Path(temp.name); app = work / 'Fixture.app'; app.mkdir()
        binary = app / 'Frameworks/AwemeCore.framework/AwemeCore'
        binary.parent.mkdir(parents=True); binary.write_bytes(image or self.image)
        (app / 'Info.plist').write_text('synthetic metadata', encoding='ascii')
        utilities = work / 'bin'; utilities.mkdir()
        programs = {
            'uicache': '#!/bin/bash\nprintf "Path: %s\n" ' + shlex.quote(shell_path(app)) + '\n',
            'rootfs': '#!/bin/bash\nprintf "%s\n" "$1"\n',
            'plutil': '#!/bin/bash\ncase "$2" in CFBundleIdentifier) echo com.ss.iphone.ugc.Aweme;; CFBundleShortVersionString) echo 41.4.0;; CFBundleVersion) echo 414023;; CFBundleExecutable) echo Main;; esac\n'}
        for name, text in programs.items():
            (utilities / name).write_text(text, encoding='ascii', newline='\n')
        (work / 'collect.sh').write_text(fixed.script_for(recipe), encoding='utf-8', newline='\n')
        return _run_process([shutil.which('bash'), '--noprofile', '--norc', '-c',
            HOST_TOOLS_PREFIX + 'chmod +x bin/*; export PATH="$PWD/bin:$PATH"; exec bash collect.sh'],
            cwd=work, env=shell_environment() | (environment or {}), timeout=60)

    def missing_body(self):
        offset = self.methods[0]['offset']
        self.baseline = ('\n'.join(line for line in self.baseline.decode().splitlines()
            if not line.startswith(f'RANGE|{offset}|16|')) + '\n').encode()

    def test_legacy_recipe_ignores_inherited_function_pin(self):
        self.missing_body(); recipe = self.plan([self.retained])['recipe']
        del recipe['targets'][0]['functionStartsSHA256']
        process = self.invoke(recipe, environment={'CK_FUNCTION_SHA': '0' * 64})
        self.assertEqual(process.returncode, 0, process.stderr + process.stdout[-700:])
        self.assertEqual(fixed.consume(recipe, process.stdout)['state'], 'collectedWithinDeclaredScope')

    def test_invalid_function_pin_type_is_explicit_validation_failure(self):
        self.missing_body(); recipe = self.plan([self.retained])['recipe']
        recipe['targets'][0]['functionStartsSHA256'] = None
        with self.assertRaisesRegex(ValueError, 'functionStartsPin'):
            fixed.validate_recipe(recipe)

    def test_retained_reused_and_interior_or_last_not_requested(self):
        plan = self.plan([self.retained, self.retained + 4, self.last])
        self.assertIsNone(plan['recipe'])
        self.assertEqual([(r['vm'], r['length']) for r in plan['retainedBodies']], [(self.retained, 16)])
        self.assertEqual([(r['vm'], r['reason']) for r in plan['unresolvedTargets']],
            [(self.retained + 4, 'targetNotFunctionStart'), (self.last, 'nextFunctionBoundaryUnavailable')])
        self.assertFalse(plan['runtimeABIValidated']); self.assertFalse(plan['contractValidated'])

    def test_self_consistent_target_removal_cannot_hide_original_gap(self):
        plan = self.plan([self.retained, self.retained + 4])
        changed = copy.deepcopy(plan)
        changed['targetVMs'] = [self.retained]
        changed['unresolvedTargets'] = []
        with self.assertRaisesRegex(ValueError, 'followupPlanMismatch'):
            followup.consume_plan(self.baseline, changed, '', process_exit=0, installation_raw=INSTALLATION,
                expected_target_vms=[self.retained, self.retained + 4])

    def test_missing_body_real_reader_consumer_and_incomplete_outputs(self):
        self.missing_body(); plan = self.plan([self.retained])
        self.assertEqual([len(t['functions']) for t in plan['recipe']['targets']], [1])
        self.assertEqual(plan['source']['receiptSHA256'], hashlib.sha256(self.baseline).hexdigest())
        process = self.invoke(plan['recipe'])
        self.assertEqual(process.returncode, 0, process.stderr + process.stdout[-700:])
        result = followup.consume_plan(self.baseline, plan, process.stdout, process_exit=0, installation_raw=INSTALLATION, expected_target_vms=[self.retained])
        self.assertEqual(result['state'], 'collectedWithinDeclaredFollowupScope')
        self.assertEqual([(r['vm'], r['length']) for r in result['bodies']], [(self.retained, 16)])
        self.assertFalse(result['runtimeABIValidated']); self.assertFalse(result['contractValidated'])
        self.assertFalse(result['runtimeExecuted'])
        missing = '\n'.join(line for line in process.stdout.splitlines()
            if not line.startswith('RANGE|callee.0.code|')) + '\n'
        partial = followup.consume_plan(self.baseline, plan, missing, process_exit=0, installation_raw=INSTALLATION, expected_target_vms=[self.retained])
        self.assertEqual(partial['state'], 'partial'); self.assertEqual(partial['bodies'], [])
        failed = followup.consume_plan(self.baseline, plan, process.stdout, process_exit=1, installation_raw=INSTALLATION, expected_target_vms=[self.retained])
        self.assertEqual(failed['state'], 'partial'); self.assertEqual(failed['bodies'], [])
        for mutate in ('missing-pin', 'different-function', 'duplicate-target', 'missing-target'):
            changed = copy.deepcopy(plan)
            target = changed['recipe']['targets'][0]
            if mutate == 'missing-pin': target.pop('functionStartsSHA256')
            elif mutate == 'different-function': target['functions'][0]['vm'] += 16
            elif mutate == 'duplicate-target': changed['recipe']['targets'].append(copy.deepcopy(target))
            else: changed['recipe']['targets'] = []
            with self.subTest(mutate=mutate), self.assertRaisesRegex(ValueError, 'followupPlanMismatch'):
                followup.consume_plan(self.baseline, changed, process.stdout, process_exit=0, installation_raw=INSTALLATION, expected_target_vms=[self.retained])
        swapped = process.stdout.replace(fixed.recipe_sha(plan['recipe']), '0' * 64, 1)
        with self.assertRaisesRegex(ValueError, 'receiptRecipe'):
            followup.consume_plan(self.baseline, plan, swapped, process_exit=0, installation_raw=INSTALLATION, expected_target_vms=[self.retained])
        oversized = process.stdout.replace('APP_READ|gurd-followup-0|', 'APP_READ|gurd-followup-0|9000000')
        with self.assertRaisesRegex(ValueError, 'appReadBudget'):
            followup.consume_plan(self.baseline, plan, oversized, process_exit=0, installation_raw=INSTALLATION, expected_target_vms=[self.retained])

    def test_source_installation_and_identity_mutations_rejected(self):
        plan = self.plan([self.retained])
        changed = copy.deepcopy(plan); changed['source']['receiptSHA256'] = '0' * 64
        with self.assertRaisesRegex(ValueError, 'followupPlanMismatch'):
            followup.consume_plan(self.baseline, changed, '', process_exit=0, installation_raw=INSTALLATION, expected_target_vms=[self.retained])
        with self.assertRaisesRegex(ValueError, 'followupPlanMismatch'):
            followup.consume_plan(self.baseline, plan, '', process_exit=0, installation_raw=INSTALLATION.replace(b'41.4.0', b'41.4.1'), expected_target_vms=[self.retained])
        with self.assertRaisesRegex(ValueError, 'followupUUID'):
            followup.build_plan(self.baseline, installation_raw=INSTALLATION, target_vms=[self.retained], expected_uuid='f' * 32)
        with self.assertRaisesRegex(ValueError, 'followupInstallation'):
            followup.build_plan(self.baseline, installation_raw=INSTALLATION.replace(b'com.ss.iphone.ugc.Aweme', b'wrong.bundle'), target_vms=[self.retained], expected_uuid=self.layout['uuid'])

    def test_invalid_targets_wrong_profile_and_missing_table_rejected(self):
        for targets in ([], [True], [-1], [self.retained] * 2):
            with self.subTest(targets=targets), self.assertRaisesRegex(ValueError, 'followupTargets'):
                self.plan(targets)
        bad = self.baseline.replace(self.baseline.split(b'|', 4)[3], b'0' * 64, 1)
        with self.assertRaisesRegex(ValueError, 'profileDigest'):
            followup.build_plan(bad, installation_raw=INSTALLATION, target_vms=[self.retained], expected_uuid=self.layout['uuid'])
        table = self.layout['function_starts']
        missing = ('\n'.join(line for line in self.baseline.decode().splitlines()
            if not line.startswith(f'RANGE|{table["offset"]}|')) + '\n').encode()
        with self.assertRaisesRegex(ValueError, 'followupFunctionStarts'):
            followup.build_plan(missing, installation_raw=INSTALLATION, target_vms=[self.retained], expected_uuid=self.layout['uuid'])

    def test_changed_source_table_never_exports_requested_body(self):
        self.missing_body(); plan = self.plan([self.retained])
        changed = bytearray(self.image)
        changed[self.layout['function_starts']['offset'] + 2] = 32
        process = self.invoke(plan['recipe'], bytes(changed))
        self.assertNotEqual(process.returncode, 0)
        self.assertNotIn('RANGE|callee.0.code|', process.stdout)
        result = followup.consume_plan(self.baseline, plan, process.stdout,
            process_exit=process.returncode, installation_raw=INSTALLATION, expected_target_vms=[self.retained])
        self.assertEqual(result['state'], 'partial')
        self.assertEqual(result['bodies'], [])

    def test_function_body_budget_remains_bounded(self):
        from test_private_shell_receipt import range_line
        from private_dynamic_profiles import get_profile, profile_digest
        from private_shell_fixture import uleb
        uuid = self.layout['uuid']
        section = struct.pack('<16s16sQQ8I', b'__text', b'__TEXT',
            0x100001000, 0x3000, 0x1000, 0, 0, 0, 0x80000400, 0, 0, 0)
        commands = struct.pack('<II16s', 0x1b, 24, bytes.fromhex(uuid))
        commands += struct.pack('<II16sQQQQiiII', 0x19, 152, b'__TEXT',
            0x100000000, 0x4000, 0, 0x4000, 7, 5, 1, 0) + section
        commands += struct.pack('<II16sQQQQiiII', 0x19, 72, b'__LINKEDIT',
            0x100005000, 0x1000, 0x5000, 0x1000, 7, 5, 0, 0)
        table = uleb(0x1000) + uleb(8196) + bytes(1)
        commands += struct.pack('<4I', 0x26, 16, 0x5000, len(table))
        header = struct.pack('<8I', 0xfeedfacf, 0x100000c, 0, 6, 4, len(commands), 0, 0) + commands
        lines = ['CKSHELL|1|gurd-current|' + profile_digest(get_profile('gurd-current')) + '|24576',
            range_line(0, header), range_line(0x5000, table), 'STATUS|complete',
            'BUDGET|0|' + str(len(header) + len(table))]
        self.baseline = (chr(10).join(lines) + chr(10)).encode('ascii')
        plan = self.plan([0x100001000])
        self.assertIsNone(plan['recipe'])
        self.assertEqual(plan['unresolvedTargets'], [{'vm': 0x100001000, 'reason': 'functionBodyBudget'}])

    def test_many_fixed_functions_decode_each_table_once(self):
        from device_collection_sources import technical_macho as macho
        from private_shell_receipt import parse_receipt, _header
        import base64
        import collections
        parsed = parse_receipt(self.baseline, profile_id='gurd-current')
        header = _header(parsed['ranges']); table = self.layout['function_starts']
        table_bytes = self.image[table['offset']:table['offset'] + table['length']]
        target = dict(id='batch', bundle='com.ss.iphone.ugc.Aweme', version='41.4.0', build='414023',
            image='Frameworks/AwemeCore.framework/AwemeCore', mode='pinned', uuid=self.layout['uuid'],
            size=len(self.image), headerSHA256=hashlib.sha256(header).hexdigest(),
            headerBase64=base64.b64encode(header).decode(), ranges=[], pointers=[], indirect=[],
            functions=[dict(label=f'f{i}', vm=self.retained + i * 16) for i in range(4)])
        recipe = dict(schemaVersion=1, kind='cachekeeper.privateTechnicalCandidate', targets=[target],
            budgets=dict(executableReadBytes=8388608, appSeconds=180, totalSeconds=600,
                functionBytes=8192, functionTotalBytes=65536, stringBytes=256))
        def row(label, offset, data):
            return '|'.join(['RANGE', label, str(offset), str(len(data)), hashlib.sha256(data).hexdigest(), base64.b64encode(data).decode()])
        rows = ['CK_PRIVATE_BEGIN|1|' + fixed.recipe_sha(recipe), 'APP_BEGIN|batch',
            '|'.join(['IDENTITY', target['bundle'], target['version'], target['build'], target['uuid'], str(target['size']), target['headerSHA256']]),
            row('header', 0, header), row('functionStarts', table['offset'], table_bytes)]
        exported = len(header) + len(table_bytes)
        for i in range(4):
            vm = self.retained + i * 16; offset = self.methods[0]['offset'] + i * 16
            rows += ['|'.join(['FUNCTION', f'f{i}', str(vm), str(offset), '16', str(table['offset']), str(table['length']), hashlib.sha256(table_bytes).hexdigest()]),
                row(f'f{i}.code', offset, self.image[offset:offset+16])]
            exported += 16
        rows += ['APP_END|batch|stable', f'APP_READ|batch|{exported}', 'APP_EXIT|batch|0', 'CK_PRIVATE_END|bounded-per-app']
        calls = collections.Counter(); original = macho.parse_function_starts
        def decode(data, layout, **kwargs):
            calls['table'] += 1
            if calls['table'] > 1: raise ValueError('repeatedTableDecode')
            return original(data, layout, **kwargs)
        with patch.object(macho, 'parse_function_starts', decode):
            result = fixed.consume(recipe, chr(10).join(rows) + chr(10))
        self.assertEqual(result['state'], 'collectedWithinDeclaredScope')
        self.assertEqual(len(result['apps'][0]['functions']), 4)


if __name__ == '__main__':
    unittest.main()
