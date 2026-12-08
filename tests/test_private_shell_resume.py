"""Resume only proved missing bodies, keeping prior bytes and installation pins.

New file. These tests run the existing fixed-range shell reader and detect a
changed metadata byte before any body is accepted or old success is invented.
"""
import base64
import copy
import hashlib
import json
import os
from pathlib import Path
import shlex
import shutil
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'scripts'))
sys.path.insert(0, str(ROOT / 'tests'))
from native_test_batch import _run_process
from host_shell_environment import HOST_TOOLS_PREFIX, shell_environment
from test_private_shell_receipt import shell_fixture, raw
from test_private_shell_launcher import shell_path
import private_contract_candidate as fixed
try:
    import private_shell_resume as resume
except ModuleNotFoundError:
    resume = None


INSTALLATION = b"CFBundleIdentifier\tcom.tencent.mqq\nCFBundleShortVersionString\t9.3.90\nCFBundleVersion\t9.3.90.610\ninstallation-before\tobserved\ninstallation-after\tstable\n"


def source_fixture():
    lines, full, _, methods = shell_fixture(relative=True)
    offsets = {m['offset'] for m in methods}
    kept = [line for line in lines[:-3] if not line.startswith('METHOD|') and not
            (line.startswith('RANGE|') and int(line.split('|')[1]) in offsets)]
    exported = sum(int(line.split('|')[2]) for line in kept if line.startswith('RANGE|'))
    kept += ['STATUS|invalid-function-starts', f'BUDGET|100000|{exported}']
    return raw(kept), full, methods


class ResumeTests(unittest.TestCase):
    def setUp(self):
        self.assertIsNotNone(resume, 'precise resume must reuse the fixed-range reader')

    def run_recipe(self, recipe, image):
        temporary = tempfile.TemporaryDirectory(dir=ROOT / 'tmp', prefix='shell-resume-')
        self.addCleanup(temporary.cleanup)
        work = Path(temporary.name)
        app = work / 'Fixture.app'; app.mkdir()
        (app / 'Info.plist').write_text('fixture', encoding='utf-8')
        (app / 'Main').write_bytes(image)
        utilities = work / 'bin'; utilities.mkdir()
        programs = {
            'uicache': '#!/bin/bash\nprintf "Path: %s\\n" ' + shlex.quote(shell_path(app)) + '\n',
            'rootfs': '#!/bin/bash\nprintf "%s\\n" "$1"\n',
            'plutil': '#!/bin/bash\ncase "$2" in CFBundleIdentifier) echo com.tencent.mqq;; '
                      'CFBundleShortVersionString) echo 9.3.90;; CFBundleVersion) echo 9.3.90.610;; '
                      'CFBundleExecutable) echo Main;; esac\n',
        }
        for name, text in programs.items():
            (utilities / name).write_text(text, encoding='utf-8', newline='\n')
        (work / 'collect.sh').write_text(fixed.script_for(recipe), encoding='utf-8', newline='\n')
        return _run_process([shutil.which('bash'), '--noprofile', '--norc', '-c',
              HOST_TOOLS_PREFIX + 'chmod +x bin/*; export PATH="$PWD/bin:$PATH"; exec bash collect.sh'],
              cwd=work, env=shell_environment(), timeout=60)

    def test_real_fixed_reader_only_collects_missing_bodies_and_merges_verified_bytes(self):
        baseline, full, expected = source_fixture()
        recipe = resume.build_recipe(baseline, installation_raw=INSTALLATION)
        target = recipe['targets'][0]
        self.assertEqual(target['functions'], [])
        self.assertEqual(sum(row['length'] for row in target['ranges']), 160)
        self.assertEqual(target['sourceReceiptSHA256'], hashlib.sha256(baseline).hexdigest())
        process = self.run_recipe(recipe, full)
        self.assertEqual(process.returncode, 0, process.stderr + process.stdout[-1000:])
        result = resume.consume_resume(baseline, recipe, process.stdout, process_exit=0, installation_raw=INSTALLATION)
        self.assertEqual(result['state'], 'collectedWithinDeclaredResumeScope', result)
        self.assertEqual(len(result['methods']), 10)
        self.assertEqual(result['baselineState'], 'partial')
        self.assertEqual(result['baselineReaderStatus'], 'invalid-function-starts')
        self.assertFalse(result['runtimeABIValidated'])
        self.assertEqual({(m['offset'], m['length']) for m in result['methods']},
                         {(m['offset'], m['length']) for m in expected})
        self.assertEqual({m['codeSHA256'] for m in result['methods']},
                         {hashlib.sha256(full[m['offset']:m['offset']+m['length']]).hexdigest() for m in expected})

    def test_metadata_change_or_header_change_is_rejected_without_successful_body(self):
        baseline, full, _ = source_fixture()
        recipe = resume.build_recipe(baseline, installation_raw=INSTALLATION)
        for offset in (recipe['targets'][0]['metadataChecks'][0]['offset'], 48):
            changed = bytearray(full); changed[offset] ^= 1
            process = self.run_recipe(recipe, changed)
            self.assertNotEqual(process.returncode, 0)
            self.assertNotIn('RANGE|method.', process.stdout)
            report = resume.consume_resume(baseline, recipe, process.stdout, process_exit=process.returncode, installation_raw=INSTALLATION)
            self.assertEqual(report['state'], 'partial')
            self.assertEqual(report['methods'], [])

    def test_recipe_cannot_change_ranges_or_original_receipt_binding(self):
        baseline, full, _ = source_fixture()
        recipe = resume.build_recipe(baseline, installation_raw=INSTALLATION)
        process = self.run_recipe(recipe, full)
        changed = copy.deepcopy(recipe); changed['targets'][0]['ranges'][0]['offset'] += 4
        with self.assertRaisesRegex(ValueError, 'resumeRecipeMismatch'):
            resume.consume_resume(baseline, changed, process.stdout, process_exit=0, installation_raw=INSTALLATION)
        changed = copy.deepcopy(recipe); changed['targets'][0]['sourceReceiptSHA256'] = '0' * 64
        with self.assertRaisesRegex(ValueError, 'resumeRecipeMismatch'):
            resume.consume_resume(baseline, changed, process.stdout, process_exit=0, installation_raw=INSTALLATION)

    def test_subset_package_contains_only_selected_subjects_and_sealed_resume(self):
        from prepare_private_shell_reader import prepare
        import zipfile
        baseline, _, _ = source_fixture()
        recipe = resume.build_recipe(baseline, installation_raw=INSTALLATION)
        with tempfile.TemporaryDirectory(dir=ROOT / 'tmp', prefix='resume-package-') as directory:
            output = Path(directory) / 'package'
            result = prepare(output, targets=('gurd-current', 'qq-current'), resume_recipe=recipe)
            with zipfile.ZipFile(result['archive']) as archive:
                self.assertNotIn('jd-current.sh', archive.namelist())
                self.assertEqual(archive.read('resume-recipe.json'), (output / 'resume-recipe.json').read_bytes())
                scope = json.loads(archive.read('SCOPE.json'))
                self.assertEqual(scope['resume']['bodyBytes'], 160)
                self.assertEqual(scope['resume']['sourceReceiptSHA256'], hashlib.sha256(baseline).hexdigest())

    def test_version_cannot_be_rebound_by_modifying_recipe_only(self):
        baseline, _, _ = source_fixture()
        recipe = resume.build_recipe(baseline, installation_raw=INSTALLATION)
        for field in ('version', 'build'):
            changed = copy.deepcopy(recipe); changed['targets'][0][field] = '999'
            with self.assertRaisesRegex(ValueError, 'resumeRecipeMismatch'):
                resume.consume_resume(baseline, changed, '', process_exit=0, installation_raw=INSTALLATION)

    def test_actual_subset_zip_executes_resumed_subject_through_existing_supervisor(self):
        from prepare_private_shell_reader import prepare
        import zipfile
        baseline, full, _ = source_fixture()
        recipe = resume.build_recipe(baseline, installation_raw=INSTALLATION)
        with tempfile.TemporaryDirectory(dir=ROOT / 'tmp', prefix='resume-entry-') as directory:
            work = Path(directory); app = work / 'Fixture.app'; app.mkdir()
            (app / 'Info.plist').write_text('fixture', encoding='ascii')
            (app / 'Main').write_bytes(full)
            utilities = work / 'bin'; utilities.mkdir()
            programs = {'uicache': '#!/bin/bash\n[[ $2 == com.tencent.mqq ]] || exit 71\nprintf "Path: %s\\n" '+shlex.quote(shell_path(app))+'\n',
                        'rootfs': '#!/bin/bash\nprintf "%s\\n" "$1"\n',
                        'plutil': '#!/bin/bash\ncase "$2" in CFBundleIdentifier) echo com.tencent.mqq;; CFBundleShortVersionString) echo 9.3.90;; CFBundleVersion) echo 9.3.90.610;; CFBundleExecutable) echo Main;; esac\n'}
            for name, text in programs.items():
                (utilities / name).write_text(text, encoding='utf-8', newline='\n')
            built = prepare(work / 'prepared', targets=('qq-current',), resume_recipe=recipe)
            package = work / 'from zip'
            with zipfile.ZipFile(built['archive']) as archive:
                archive.extractall(package)
            process = _run_process([shutil.which('bash'), '--noprofile', '--norc', '-c',
                HOST_TOOLS_PREFIX + 'chmod +x bin/*; export PATH="$PWD/bin:$PATH"; exec sh "from zip/run.sh"'],
                cwd=work, env=shell_environment(), timeout=60)
            self.assertEqual(process.returncode, 0, process.stderr+process.stdout)
            folders = list(package.glob('result-*')); self.assertEqual(len(folders), 1)
            directory = folders[0] / 'qq-current'
            self.assertEqual((directory / 'collector-exit-code.txt').read_text().strip(), '0')
            report = resume.consume_resume(baseline, recipe,
                (directory / 'receipt.txt').read_text(encoding='utf-8'), process_exit=0, installation_raw=INSTALLATION)
            self.assertEqual(report['state'], 'collectedWithinDeclaredResumeScope', report)
            self.assertEqual(len(report['methods']), 10)


if __name__ == '__main__':
    unittest.main(verbosity=2)
