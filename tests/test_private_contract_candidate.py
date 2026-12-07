"""Local prepare/consume protocol tests. New file, no old version to back up."""
import base64
import copy
import hashlib
import json
import os
from pathlib import Path
import struct
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'scripts'))
sys.path.insert(0, str(ROOT / 'tests'))
try:
    import private_contract_candidate as candidate
except ImportError:
    candidate = None


def fixture_recipe():
    uuid = '11' * 16
    commands = struct.pack('<II16s', 0x1b, 24, bytes.fromhex(uuid))
    commands += struct.pack('<II16sQQQQiiII', 0x19, 72, b'__TEXT', 0x100000000, 4096, 0, 4096, 7, 5, 0, 0)
    header = struct.pack('<8I', 0xfeedfacf, 0x100000c, 0, 2, 2, len(commands), 0, 0) + commands
    target = dict(id='fixture', bundle='a.fixture', version='1', build='2', image='PRIMARY', mode='pinned',
                  uuid=uuid, size=4096, headerSHA256=hashlib.sha256(header).hexdigest(), headerBase64=base64.b64encode(header).decode(),
                  functions=[], pointers=[], indirect=[], ranges=[dict(label='technical', offset=1024, length=4)])
    return dict(schemaVersion=1, kind='cachekeeper.privateTechnicalCandidate',
                budgets=dict(executableReadBytes=8388608, appSeconds=180, totalSeconds=600, functionBytes=8192,
                             functionTotalBytes=65536, stringBytes=256), targets=[target]), header


def receipt(recipe, header, *, stable='stable', content=b'code'):
    target = recipe['targets'][0]
    rows = ['CK_PRIVATE_BEGIN|1|' + candidate.recipe_sha(recipe), 'APP_BEGIN|fixture',
            '|'.join(['IDENTITY', target['bundle'], target['version'], target['build'], target['uuid'], str(target['size']), target['headerSHA256']])]
    for label, offset, data in [('header', 0, header), ('technical', 1024, content)]:
        rows.append('|'.join(['RANGE', label, str(offset), str(len(data)), hashlib.sha256(data).hexdigest(), base64.b64encode(data).decode()]))
    rows += ['APP_END|fixture|' + stable, 'APP_READ|fixture|' + str(len(header) + len(content)),
             'APP_EXIT|fixture|0', 'CK_PRIVATE_END|bounded-per-app']
    return '\n'.join(rows) + '\n'


class PrivateCandidateTests(unittest.TestCase):
    def setUp(self):
        self.assertIsNotNone(candidate, 'private contract candidate must be implemented')

    def test_prepare_creates_pinned_files_without_device_transport(self):
        recipe, _ = fixture_recipe()
        with tempfile.TemporaryDirectory(dir=ROOT / 'tmp') as temp:
            output = Path(temp) / 'prepared'
            manifest = candidate.prepare(output, recipe)
            self.assertFalse(manifest['deviceExecuted'])
            for name, pin in manifest['files'].items():
                data = (output / name).read_bytes()
                self.assertEqual(hashlib.sha256(data).hexdigest(), pin['sha256'])
            script = (output / 'collect.sh').read_text(encoding='utf-8')
            self.assertIn('ck_range technical 1024 4', script)
            self.assertNotIn('ssh ', script)
            with self.assertRaises(FileExistsError):
                candidate.prepare(output, recipe)

    def test_consume_accepts_exact_technical_bytes_without_abi_claim(self):
        recipe, header = fixture_recipe()
        result = candidate.consume(recipe, receipt(recipe, header))
        self.assertEqual(result['state'], 'collectedWithinDeclaredScope')
        self.assertFalse(result['runtimeABIValidated'])
        self.assertEqual(result['apps'][0]['ranges'][1]['data'], b'code')

    def test_mutated_identity_payload_or_unexpected_range_rejected(self):
        recipe, header = fixture_recipe(); valid = receipt(recipe, header)
        for changed in [valid.replace('|a.fixture|1|2|', '|a.fixture|9|2|'),
                        valid.replace('RANGE|technical|1024|', 'RANGE|technical|2048|'),
                        valid.replace('Y29kZQ==', 'ZXZpbA=='),
                        valid.replace('APP_END|fixture|stable\n', ''),
                        valid + 'EXTRA\n', valid.replace('RANGE|technical', 'RANGE|unrequested')]:
            with self.subTest(changed=changed[-120:]), self.assertRaises(ValueError):
                candidate.consume(recipe, changed)

    def test_changed_file_or_missing_range_is_explicit_failed_or_partial(self):
        recipe, header = fixture_recipe()
        failed = candidate.consume(recipe, receipt(recipe, header, stable='failed'))
        self.assertEqual(failed['apps'][0]['state'], 'rejectedIdentityUnstable')
        self.assertEqual(failed['state'], 'partial')
        raw = receipt(recipe, header)
        raw = '\n'.join(row for row in raw.splitlines() if not row.startswith('RANGE|technical|')) + '\n'
        result = candidate.consume(recipe, raw)
        self.assertEqual(result['apps'][0]['missingLabels'], ['technical'])
        self.assertEqual(result['state'], 'partial')

    def test_recipe_path_escape_invalid_hash_and_budget_refused(self):
        recipe, _ = fixture_recipe()
        for field, value in [('image', '../Documents/private.db'), ('headerSHA256', '0'*64), ('bundle', 'a.fixture;bad')]:
            mutated = copy.deepcopy(recipe); mutated['targets'][0][field] = value
            with self.assertRaises(ValueError):candidate.validate_recipe(mutated)
        recipe['budgets']['executableReadBytes'] = 10**12
        with self.assertRaises(ValueError):candidate.validate_recipe(recipe)

    def test_exit_and_read_evidence_are_required(self):
        recipe, header = fixture_recipe(); raw = receipt(recipe, header)
        for changed in (raw.replace('APP_EXIT|fixture|0\n', ''), raw.replace('APP_READ|fixture|132', 'APP_READ|fixture|0')):
            with self.assertRaises(ValueError):candidate.consume(recipe, changed)

    def test_objc_stub_decodes_exact_actual_selector_slot_and_rejects_other_register(self):
        code=struct.pack('<III',0xb0000001,0xf9400021,0x14000008)
        self.assertTrue(hasattr(candidate,'decode_objc_stub'))
        decoded=candidate.decode_objc_stub(code,0x100000600)
        self.assertEqual(decoded['selectorVM'],0x100001000)
        self.assertEqual(decoded['terminalTargetVM'],0x100000628)
        with self.assertRaises(ValueError):candidate.decode_objc_stub(struct.pack('<III',0xb0000000,0xf9400021,0x14000008),0x100000600)
        with self.assertRaises(ValueError):candidate.decode_objc_stub(code+b'\0'*4,0x100000600)

    def test_objc_dependency_prepare_real_bash_consume(self):
        import test_technical_macho as byte_tests
        header,full=byte_tests.fixture(); header=bytearray(header)
        at=header.find(b'__stubs'+b'\0'*9);header[at:at+16]=b'__objc_stubs'.ljust(16,b'\0')
        at=header.find(b'__selrefs'+b'\0'*7);header[at:at+16]=b'__objc_selrefs'.ljust(16,b'\0')
        old=header.find(b'__DATA'+b'\0'*10)
        sec=struct.pack('<16s16sQQ8I',b'__objc_classrefs',b'__DATA',byte_tests.BASE+0x1010,8,0x1010,3,0,0,0,0,0,0)
        # Add two file-backed technical sections to the __DATA segment.
        const=struct.pack('<16s16sQQ8I',b'__objc_const',b'__DATA',byte_tests.BASE+0x1100,0x180,0x1100,3,0,0,0,0,0,0)
        command=old-8;size=struct.unpack_from('<I',header,command+4)[0];struct.pack_into('<I',header,command+4,size+160);struct.pack_into('<I',header,command+64,3)
        header[command+size:command+size]=sec+const;struct.pack_into('<I',header,20,len(header)-32)
        full=bytearray(full);full[:len(header)]=header
        struct.pack_into('<III',full,0x400,0xb0000001,0xf9400021,0x14000008)
        struct.pack_into('<Q',full,0x1010,byte_tests.BASE+0x1100);struct.pack_into('<5Q',full,0x1100,0,0,0,0,byte_tests.BASE+0x1183)
        struct.pack_into('<Q',full,0x1180+24,byte_tests.BASE+0x640);full[0x640:0x64d]=b'SDImageCache\0'
        recipe,_=fixture_recipe();target=recipe['targets'][0]
        target.update(uuid=byte_tests.UUID,size=len(full),headerSHA256=hashlib.sha256(header).hexdigest(),headerBase64=base64.b64encode(header).decode(),ranges=[],
            objcStubs=[dict(label='shared',vm=byte_tests.BASE+0x400)],objcClassrefs=[dict(label='owner',offset=0x1010)],
            knownRO=[dict(vm=byte_tests.BASE+0x1180,name='SDImageCache',sha256=hashlib.sha256(full[0x1180:0x11c8]).hexdigest())],
            methodChoices=[dict(owner='SDImageCache',selector='normal',classMethod=True,vm=byte_tests.BASE+0x300,offset=0x300,length=32,abi='@16@0:8')],
            followMethods=[dict(label='sharedBody',classref='owner',stub='shared',classMethod=True)])
        with tempfile.TemporaryDirectory(dir=ROOT/'tmp',prefix='private-objc-') as tmp:
            work=Path(tmp);app=work/'Fixture.app';app.mkdir();utilities=work/'bin';utilities.mkdir()
            (app/'Info.plist').write_text('technical',encoding='utf-8');(app/'Main').write_bytes(full)
            programs={'uicache':'#!/bin/bash\nprintf "Path: %s/Fixture.app\\n" "$PWD"\n','rootfs':'#!/bin/bash\nprintf "%s\\n" "$1"\n',
                'plutil':'#!/bin/bash\ncase "$2" in CFBundleIdentifier) echo a.fixture;; CFBundleShortVersionString) echo 1;; CFBundleVersion) echo 2;; CFBundleExecutable) echo Main;; esac\n'}
            for name,content in programs.items():(utilities/name).write_text(content,encoding='utf-8',newline='\n')
            candidate.prepare(work/'prepared',recipe)
            result=subprocess.run([shutil.which('bash'),'-c','chmod +x bin/*; PATH="$PWD/bin:/usr/bin:$PATH" bash prepared/collect.sh'],cwd=work,capture_output=True,text=True,encoding='utf-8',timeout=60 if os.name == 'nt' else 25)
            self.assertEqual(result.returncode,0,result.stderr+result.stdout[-500:])
            report=candidate.consume(recipe,result.stdout)
            self.assertEqual(report['state'],'collectedWithinDeclaredScope',report)
            self.assertEqual(report['apps'][0]['resolved']['owner']['className'],'SDImageCache')
            self.assertEqual(report['apps'][0]['resolved']['shared']['selector'],'normal')
            self.assertEqual(next(x['length'] for x in report['apps'][0]['ranges'] if x['label']=='sharedBody.code'),32)
            changed=copy.deepcopy(recipe);changed['targets'][0]['knownRO'][0]['vm']+=8
            candidate.prepare(work/'unmatched',changed)
            result=subprocess.run([shutil.which('bash'),'-c','PATH="$PWD/bin:/usr/bin:$PATH" bash unmatched/collect.sh'],cwd=work,capture_output=True,text=True,encoding='utf-8',timeout=60 if os.name == 'nt' else 25)
            self.assertEqual(result.returncode,0,result.stderr)
            report=candidate.consume(changed,result.stdout)
            self.assertEqual(report['state'],'partial')
            self.assertEqual(report['apps'][0]['resolved']['owner']['className'],'SDImageCache')
            self.assertFalse(any(x['label']=='sharedBody.code' for x in report['apps'][0]['ranges']))

    def test_prepare_bash_consume_full_dependency_chain(self):
        import test_technical_macho as byte_tests
        header, full = byte_tests.fixture()
        recipe, _ = fixture_recipe(); target = recipe['targets'][0]
        target.update(uuid=byte_tests.UUID, size=len(full), headerSHA256=hashlib.sha256(header).hexdigest(),
                      headerBase64=base64.b64encode(header).decode(), ranges=[],
                      functions=[dict(label='getter', vm=byte_tests.BASE+0x300)],
                      pointers=[dict(label='selector',offset=0x1000)],
                      indirect=[dict(label='importOne',stubOffset=0x400), dict(label='importTwo',stubOffset=0x40c)])
        with tempfile.TemporaryDirectory(dir=ROOT/'tmp',prefix='private-chain-') as tmp:
            work=Path(tmp); app=work/'Fixture.app'; app.mkdir(); utilities=work/'bin'; utilities.mkdir()
            (app/'Info.plist').write_text('technical fixture',encoding='utf-8')
            (app/'Main').write_bytes(full)
            (app/'private-canary').write_text('PRIVATE_BUSINESS_CANARY',encoding='utf-8')
            programs={
              'uicache':'#!/bin/bash\nprintf "Path: %s/Fixture.app\\n" "$PWD"\n',
              'rootfs':'#!/bin/bash\nprintf "%s\\n" "$1"\n',
              'plutil':'#!/bin/bash\ncase "$2" in CFBundleIdentifier) echo a.fixture;; CFBundleShortVersionString) echo 1;; CFBundleVersion) echo 2;; CFBundleExecutable) echo Main;; esac\n'}
            for name, content in programs.items():(utilities/name).write_text(content,encoding='utf-8',newline='\n')
            candidate.prepare(work/'prepared',recipe)
            result=subprocess.run([shutil.which('bash'),'--noprofile','--norc','-c',
                'chmod +x bin/*; PATH="$PWD/bin:/usr/bin:$PATH" bash prepared/collect.sh'],cwd=work,capture_output=True,text=True,encoding='utf-8',timeout=30)
            self.assertEqual(result.returncode,0,result.stderr+result.stdout[-500:])
            self.assertIn('APP_BEGIN|fixture',result.stdout,result.stderr+result.stdout)
            report=candidate.consume(recipe,result.stdout)
            self.assertEqual(report['state'],'collectedWithinDeclaredScope',report)
            parsed=report['apps'][0]
            self.assertEqual(parsed['functions']['getter']['length'],32)
            self.assertEqual(parsed['resolved']['importOne']['symbol'],'_one')
            self.assertEqual(parsed['resolved']['importTwo']['symbol'],'_two')
            self.assertEqual(parsed['resolved']['selector']['value'],'normal')
            self.assertNotIn('PRIVATE_BUSINESS_CANARY',result.stdout)
            self.assertTrue(parsed['functions']['getter']['independentTableReplay'])
            forged=[]
            for line in result.stdout.splitlines():
                if line.startswith('FUNCTION|getter|'):
                    fields=line.split('|'); fields[4]='4'; line='|'.join(fields)
                forged.append(line)
            with self.assertRaisesRegex(ValueError,'functionBoundaryReplay'):
                candidate.consume(recipe,'\n'.join(forged)+'\n')
            forged=[]
            for line in result.stdout.splitlines():
                if line.startswith('RANGE|selector.string|'):
                    fields=line.split('|'); raw=base64.b64decode(fields[5])+b'UNREQUESTED_TRAILER\0'
                    fields[3:6]=[str(len(raw)),hashlib.sha256(raw).hexdigest(),base64.b64encode(raw).decode()];line='|'.join(fields)
                forged.append(line)
            with self.assertRaisesRegex(ValueError,'unexpectedRange'):
                candidate.consume(recipe,'\n'.join(forged)+'\n')
            killed=result.stdout[:result.stdout.index('APP_END|')]+ 'APP_EXIT|fixture|137\nCK_PRIVATE_END|bounded-per-app\n'
            saved=candidate.save_result(work/'killed',recipe,killed)
            self.assertEqual(saved['state'],'partial');self.assertEqual((work/'killed/receipt.txt').read_text(),killed)
            invalid=candidate.save_result(work/'invalid',recipe,result.stdout+'EXTRA\n')
            self.assertEqual(invalid['state'],'rejectedInvalidReceipt')
            self.assertTrue((work/'invalid/receipt.txt').is_file())
            (utilities/'plutil').write_text(programs['plutil'].replace('echo 1;', 'echo 9;'),encoding='utf-8')
            changed=subprocess.run([shutil.which('bash'),'-c','PATH="$PWD/bin:/usr/bin:$PATH" bash prepared/collect.sh'],cwd=work,capture_output=True,text=True,encoding='utf-8',timeout=20)
            rejected=candidate.consume(recipe,changed.stdout)
            self.assertEqual(rejected['state'],'partial')
            self.assertEqual(rejected['apps'][0]['ranges'],[])
            (utilities/'plutil').write_text(programs['plutil'],encoding='utf-8')
            (app/'Main').write_bytes(full[:500])
            truncated=subprocess.run([shutil.which('bash'),'-c','PATH="$PWD/bin:/usr/bin:$PATH" bash prepared/collect.sh'],cwd=work,capture_output=True,text=True,encoding='utf-8',timeout=20)
            self.assertNotEqual(truncated.returncode,0)
            self.assertEqual(candidate.consume(recipe,truncated.stdout)['state'],'partial')

    def test_actual_encrypted_function_and_timeout_failure_are_preserved(self):
        import test_technical_macho as byte_tests
        header,full=byte_tests.fixture(encrypted=(0x300,32))
        recipe,_=fixture_recipe();target=recipe['targets'][0]
        target.update(uuid=byte_tests.UUID,size=len(full),headerSHA256=hashlib.sha256(header).hexdigest(),
                      headerBase64=base64.b64encode(header).decode(),ranges=[],functions=[dict(label='getter',vm=byte_tests.BASE+0x300)])
        with tempfile.TemporaryDirectory(dir=ROOT/'tmp',prefix='private-failure-') as tmp:
            work=Path(tmp); app=work/'Fixture.app';app.mkdir();utilities=work/'bin';utilities.mkdir()
            (app/'Info.plist').write_text('technical',encoding='utf-8');(app/'Main').write_bytes(full)
            programs={'uicache':'#!/bin/bash\nprintf "Path: %s/Fixture.app\\n" "$PWD"\n',
                'rootfs':'#!/bin/bash\nprintf "%s\\n" "$1"\n',
                'plutil':'#!/bin/bash\ncase "$2" in CFBundleIdentifier) echo a.fixture;; CFBundleShortVersionString) echo 1;; CFBundleVersion) echo 2;; CFBundleExecutable) echo Main;; esac\n'}
            for name,content in programs.items():(utilities/name).write_text(content,encoding='utf-8',newline='\n')
            candidate.prepare(work/'prepared',recipe)
            command='chmod +x bin/*; PATH="$PWD/bin:/usr/bin:$PATH" bash prepared/collect.sh'
            run=subprocess.run([shutil.which('bash'),'-c',command],cwd=work,capture_output=True,text=True,encoding='utf-8',timeout=25)
            self.assertNotEqual(run.returncode,0)
            self.assertIn('encrypted-range',run.stdout)
            report=candidate.save_result(work/'encrypted',recipe,run.stdout)
            self.assertEqual(report['state'],'partial')
            self.assertFalse(any(r['label']=='getter.code' for r in report['apps'][0]['ranges']))
            (utilities/'uicache').write_text('#!/bin/bash\nsleep 5\n'+programs['uicache'].split('\n',1)[1],encoding='utf-8')
            (utilities/'timeout').write_text('#!/bin/bash\nif [[ $1 == --kill-after=* ]]; then shift; shift; exec /usr/bin/timeout --kill-after=0.1s 0.3s "$@"; fi\nexec /usr/bin/timeout "$@"\n',encoding='utf-8')
            run=subprocess.run([shutil.which('bash'),'-c',command],cwd=work,capture_output=True,text=True,encoding='utf-8',timeout=10)
            self.assertNotEqual(run.returncode,0)
            report=candidate.save_result(work/'timeout',recipe,run.stdout)
            self.assertEqual(report['state'],'partial')
            self.assertIn('APP_EXIT|fixture|124',run.stdout)
            self.assertTrue((work/'timeout/receipt.txt').is_file())

    def test_coverage_audit_is_recipe_and_receipt_bound_and_never_passes_contract(self):
        recipe, header = fixture_recipe()
        raw = receipt(recipe, header)
        audit = candidate.coverage_audit(recipe, raw)
        self.assertEqual(audit['schemaVersion'], 2)
        self.assertEqual(audit['kind'], 'cachekeeper.privateTechnicalCoverageAudit')
        self.assertEqual(audit['recipeSHA256'], candidate.recipe_sha(recipe))
        self.assertEqual(audit['receiptSHA256'], hashlib.sha256(raw.encode()).hexdigest())
        self.assertFalse(audit['contractValidated'])
        self.assertEqual([s['id'] for s in audit['subjects']], ['gurd', 'qq', 'jd', 'swiftgram', 'baidu'])
        self.assertTrue(all(s['state'] == 'coverageOnly' and not s['contractValidated'] for s in audit['subjects']))
        self.assertTrue(all(f['state'] in ('notCollected', 'unsupportedNoStaticSource') and f['readLabels'] == []
                            for s in audit['subjects'] for f in s['fields']))
        with self.assertRaisesRegex(ValueError, 'receiptRecipe'):
            candidate.coverage_audit(recipe, raw.replace(candidate.recipe_sha(recipe), '0'*64, 1))

    def test_audit_fail_closes_recipe_version_mismatch_and_explains_all_missing_fields(self):
        recipe, header = fixture_recipe()
        raw = receipt(recipe, header)
        audit = candidate.coverage_audit(recipe, raw)
        qq = next(s for s in audit['subjects'] if s['id'] == 'qq')
        self.assertFalse(qq['identityMatches'])
        self.assertEqual(qq['state'], 'coverageOnly')
        self.assertEqual(qq['reason'], 'targetNotInRecipe')
        for subject in audit['subjects']:
            self.assertTrue(all(field['state'] in ('notCollected', 'unsupportedNoStaticSource')
                                for field in subject['fields']))
            self.assertFalse(any(field['state'] == 'read' for field in subject['fields']))

        recipe, header = fixture_recipe()
        recipe['targets'][0].update(id='qq', bundle='com.tencent.mqq', version='9.3.86', build='9.3.86.617')
        raw = receipt(recipe, header).replace('APP_BEGIN|fixture', 'APP_BEGIN|qq').replace('APP_END|fixture|', 'APP_END|qq|').replace('APP_READ|fixture|', 'APP_READ|qq|').replace('APP_EXIT|fixture|', 'APP_EXIT|qq|')
        qq = next(s for s in candidate.coverage_audit(recipe, raw)['subjects'] if s['id'] == 'qq')
        self.assertEqual((qq['expectedVersion'], qq['recipeIdentity']['version']), ('9.3.90', '9.3.86'))
        self.assertEqual(qq['state'], 'identityMismatchFailClosed')
        self.assertTrue(all(field['state'] == 'unsupportedNoStaticSource' for field in qq['fields']))

    def test_audit_refuses_unconsumable_receipt_instead_of_emitting_green_coverage(self):
        recipe, header = fixture_recipe()
        with self.assertRaises(ValueError):
            candidate.coverage_audit(recipe, receipt(recipe, header) + 'FORGED\n')

    def test_audit_reports_only_observed_static_labels_and_never_upgrades_partial_fields(self):
        recipe, header = fixture_recipe()
        target = recipe['targets'][0]
        target.update(id='qq', bundle='com.tencent.mqq', version='9.3.90', build='9.3.90.610')
        target['ranges'] = [dict(label='imageCachePath.code', offset=1024, length=4)]
        raw = receipt(recipe, header).replace('APP_BEGIN|fixture', 'APP_BEGIN|qq').replace('APP_END|fixture|', 'APP_END|qq|').replace('APP_READ|fixture|', 'APP_READ|qq|').replace('APP_EXIT|fixture|', 'APP_EXIT|qq|').replace('technical', 'imageCachePath.code')
        audit = candidate.coverage_audit(recipe, raw)
        qq = next(s for s in audit['subjects'] if s['id'] == 'qq')
        self.assertTrue(qq['identityMatches'])
        fields = {row['field']: row for row in qq['fields']}
        self.assertEqual(fields['ordinaryPathGetterCode']['state'], 'read')
        self.assertEqual(fields['ordinaryPathGetterCode']['readLabels'], ['imageCachePath.code'])
        self.assertEqual(fields['writerImportSymbols']['state'], 'notCollected')
        self.assertEqual(fields['writerImportSymbols']['missingLabels'], [
            'writerImport1.index', 'writerImport1.nlist', 'writerImport1.string',
            'writerImport2.index', 'writerImport2.nlist', 'writerImport2.string'])
        self.assertEqual(fields['clearSelectorAndBody']['state'], 'unsupportedNoStaticSource')
        self.assertFalse(any(row['contractValidated'] for row in fields.values()))

    def test_audit_jd_ordinary_root_and_writers_exclude_other_owners_and_custom_paths(self):
        recipe, header = fixture_recipe()
        target = recipe['targets'][0]
        target.update(id='jd', bundle='com.360buy.jdmobile', version='171240', build='16.1.90')
        labels = ['customPaths.code', 'setCustomPaths.code'] + [f'method{i}.code' for i in range(7, 14)]
        target['ranges'] = [dict(label=label, offset=1024 + 4*i, length=4) for i, label in enumerate(labels)]
        raw = receipt(recipe, header).replace('|fixture', '|jd')
        row = next(line for line in raw.splitlines() if line.startswith('RANGE|technical|'))
        raw = raw.replace(row, '\n'.join(row.replace('technical', label).replace('1024', str(1024 + 4*i), 1)
                                           for i, label in enumerate(labels)))
        raw = raw.replace(f'APP_READ|jd|{len(header)+4}', f'APP_READ|jd|{len(header)+4*len(labels)}')
        jd = next(s for s in candidate.coverage_audit(recipe, raw)['subjects'] if s['id'] == 'jd')
        self.assertFalse(any(f['state'] == 'read' for f in jd['fields']))
        self.assertFalse(any(f['requested'] for f in jd['fields']))
        self.assertEqual(jd['receiptState'], 'collectedWithinDeclaredScope')
        self.assertEqual(jd['observedIdentity']['uuid'], target['uuid'])

    def test_audit_matched_recipe_without_observed_identity(self):
        recipe, _ = fixture_recipe()
        recipe['targets'][0].update(id='qq', bundle='com.tencent.mqq', version='9.3.90', build='9.3.90.610')
        raw = f"CK_PRIVATE_BEGIN|1|{candidate.recipe_sha(recipe)}\nAPP_EXIT|qq|124\nCK_PRIVATE_END|bounded-per-app\n"
        qq = next(s for s in candidate.coverage_audit(recipe, raw)['subjects'] if s['id'] == 'qq')
        self.assertTrue(qq['recipeIdentityMatches'])
        self.assertFalse(qq['identityMatches'])
        self.assertIsNone(qq['observedIdentity'])
        self.assertEqual(qq['receiptState'], 'rejectedExecutionFailure')

    def test_audit_cli_binds_original_crlf_bytes(self):
        recipe, header = fixture_recipe()
        data = receipt(recipe, header).replace('\n', '\r\n').encode()
        with tempfile.TemporaryDirectory(dir=ROOT / 'tmp') as tmp:
            work = Path(tmp)
            (work/'recipe.json').write_bytes(candidate.serialized(recipe))
            (work/'receipt.txt').write_bytes(data)
            run = subprocess.run([sys.executable, '-B', str(ROOT/'scripts/private_contract_candidate.py'), 'audit',
                                  '--recipe', str(work/'recipe.json'), '--receipt', str(work/'receipt.txt'),
                                  '--output', str(work/'audit.json')], capture_output=True, text=True)
            self.assertEqual(run.returncode, 0, run.stderr)
            self.assertEqual(json.loads((work/'audit.json').read_bytes())['receiptSHA256'], hashlib.sha256(data).hexdigest())

    def test_audit_partial_round_keeps_observed_labels_but_never_calls_them_read(self):
        recipe, header = fixture_recipe()
        target = recipe['targets'][0]
        target.update(id='qq', bundle='com.tencent.mqq', version='9.3.90', build='9.3.90.610')
        target['ranges'] = [dict(label='imageCachePath.code', offset=1024, length=4)]
        raw = receipt(recipe, header).replace('APP_BEGIN|fixture', 'APP_BEGIN|qq').replace('APP_END|fixture|stable', 'APP_END|qq|failed').replace('APP_READ|fixture|', 'APP_READ|qq|').replace('APP_EXIT|fixture|', 'APP_EXIT|qq|').replace('technical', 'imageCachePath.code')
        audit = candidate.coverage_audit(recipe, raw)
        qq = next(s for s in audit['subjects'] if s['id'] == 'qq')
        root = next(row for row in qq['fields'] if row['field'] == 'ordinaryPathGetterCode')
        self.assertEqual(root['state'], 'notCollected')
        self.assertEqual(root['reason'], 'unstableRound')
        self.assertEqual(root['observedLabels'], ['imageCachePath.code'])
        self.assertEqual(root['readLabels'], [])

    def test_retained_new_owner_resolves_method_without_legacy_choice_and_reports_precise_gap(self):
        from test_technical_macho import objc_fixture, UUID, SIZE, BASE
        self.assertTrue(hasattr(candidate, 'resolve_retained_methods'))
        header, full = objc_fixture(relative=True)
        layout = candidate.parse_layout(header, SIZE)
        rows = {'bytes': dict(offset=0, data=full)}
        target = {'objcClassrefs': [dict(label='sharedOwner', offset=0x1080)], 'methodChoices': [],
                  'followMethods': [dict(label='writer', classref='sharedOwner', stub='writerEntry', classMethod=False)]}
        rows['sharedOwner.name'] = dict(offset=0x600, data=b'NewImageCache\0')
        rows['writerEntry.string'] = dict(offset=0x620, data=b'storeData:forKey:\0')
        results = candidate.resolve_retained_methods(target, layout, rows)
        self.assertEqual(results['writer']['state'], 'resolved')
        self.assertEqual(results['writer']['implementationVM'], BASE+0x300)
        self.assertEqual(results['writer']['functionBounds']['length'], 0x20)
        self.assertEqual(results['writer']['bodySHA256'], hashlib.sha256(full[0x300:0x320]).hexdigest())
        self.assertFalse(results['writer']['contractValidated'])
        del rows['bytes']
        rows.update({'header': dict(offset=0, data=header), 'slot': dict(offset=0x1080, data=full[0x1080:0x1088]),
                     'cls': dict(offset=0x1100, data=full[0x1100:0x1128]),
                     'ro': dict(offset=0x1200, data=full[0x1200:0x1248])})
        results = candidate.resolve_retained_methods(target, layout, rows)
        self.assertEqual((results['writer']['state'], results['writer']['offset'], results['writer']['length']),
                         ('missing', 0x1300, 8))
        self.assertNotIn('implementationVM', results['writer'])

    def test_consume_exposes_new_owner_dependency_without_promoting_partial_receipt(self):
        from test_technical_macho import objc_fixture, UUID, SIZE, BASE
        header, full = objc_fixture(); header = bytearray(header)
        for old, new in ((b'__stubs', b'__objc_stubs'), (b'__selrefs', b'__objc_selrefs')):
            at = header.find(old.ljust(16, b'\0')); header[at:at+16] = new.ljust(16, b'\0')
        command = header.find(b'__DATA'+b'\0'*10)-8
        size = struct.unpack_from('<I', header, command+4)[0]
        section = struct.pack('<16s16sQQ8I', b'__objc_const', b'__DATA', BASE+0x1100,
                              0x400, 0x1100, 3, 0, 0, 0, 0, 0, 0)
        header[command+size:command+size] = section
        struct.pack_into('<I', header, command+4, size+80)
        struct.pack_into('<I', header, command+64, 3)
        struct.pack_into('<I', header, 20, len(header)-32)
        data = bytearray(full); data[:len(header)] = header
        struct.pack_into('<III', data, 0x400, 0xb0000001, 0xf9400021, 0x14000008)
        struct.pack_into('<Q', data, 0x1000, BASE+0x620)
        recipe, _ = fixture_recipe(); target = recipe['targets'][0]
        target.update(uuid=UUID, size=SIZE, headerBase64=base64.b64encode(header).decode(),
                      headerSHA256=hashlib.sha256(header).hexdigest(), ranges=[],
                      objcStubs=[dict(label='writer', vm=BASE+0x400)],
                      objcClassrefs=[dict(label='owner', offset=0x1080)],
                      knownRO=[dict(vm=BASE+0x1200, name='NewImageCache', sha256=hashlib.sha256(data[0x1200:0x1248]).hexdigest())],
                      methodChoices=[], followMethods=[dict(label='writerBody', classref='owner', stub='writer', classMethod=False)])
        ranges = [('header', 0, len(header)), ('writer.code', 0x400, 12), ('writer.slot', 0x1000, 8),
                  ('writer.string', 0x620, len(b'storeData:forKey:\0')), ('owner.slot', 0x1080, 8), ('owner.class', 0x1100, 40),
                  ('owner.ro', 0x1200, 72), ('owner.name', 0x600, 14)]
        lines = ['CK_PRIVATE_BEGIN|1|'+candidate.recipe_sha(recipe), 'APP_BEGIN|fixture',
                 '|'.join(['IDENTITY', target['bundle'], target['version'], target['build'], UUID, str(SIZE), target['headerSHA256']])]
        for label, offset, length in ranges:
            raw = bytes(data[offset:offset+length])
            lines.append('|'.join(['RANGE', label, str(offset), str(length), hashlib.sha256(raw).hexdigest(), base64.b64encode(raw).decode()]))
        lines += ['GAP|writerBody|no-retained-typed-method', 'APP_END|fixture|stable',
                  'APP_READ|fixture|'+str(sum(row[2] for row in ranges)), 'APP_EXIT|fixture|0', 'CK_PRIVATE_END|bounded-per-app']
        report = candidate.consume(recipe, '\n'.join(lines)+'\n')
        self.assertEqual(report['state'], 'partial')
        app = report['apps'][0]; method = app['retainedMethodDependencies']['writerBody']
        self.assertEqual(app['resolved']['owner']['className'], 'NewImageCache')
        self.assertEqual((method['state'], method['offset'], method['length']), ('missing', 0x1300, 8))
        self.assertFalse(method['contractValidated']); self.assertFalse(method['runtimeABIValidated'])
        self.assertIn('writerBody.code', app['missingLabels'])


if __name__ == '__main__':unittest.main()
