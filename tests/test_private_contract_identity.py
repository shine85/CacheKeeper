"""身份拒绝必须保留有界技术字段，不把观察值升级为镜像身份；新文件无旧版本。"""
import base64
from pathlib import Path
import shlex
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'scripts'))
sys.path.insert(0, str(ROOT / 'tests'))
import private_contract_candidate as candidate
from test_private_contract_candidate import fixture_recipe, receipt

KEYS = ('CFBundleIdentifier', 'CFBundleShortVersionString', 'CFBundleVersion')


class PrivateContractIdentityTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(dir=ROOT / 'tmp', prefix='private-identity-')
        self.addCleanup(self.temp.cleanup)
        self.work = Path(self.temp.name)
        self.bin = self.work / 'bin'
        self.bin.mkdir()
        app = self.work / 'Fixture.app'
        app.mkdir()
        self.recipe, header = fixture_recipe()
        image = bytearray(4096)
        image[:len(header)] = header
        image[1024:1028] = b'code'
        (app / 'Main').write_bytes(image)
        (app / 'Info.plist').write_text('technical metadata fixture', encoding='utf-8')
        programs = {
            'uicache': '#!/bin/bash\nprintf "Path: %s/Fixture.app\\n" "$PWD"\n',
            'rootfs': '#!/bin/bash\nprintf "%s\\n" "$1"\n',
            'dd': '#!/bin/bash\nprintf "image-read\\n" >> "$PWD/read-attempts"\nexec /usr/bin/dd "$@"\n',
        }
        for name, text in programs.items():
            (self.bin / name).write_text(text, encoding='utf-8', newline='\n')
        candidate.prepare(self.work / 'prepared', self.recipe)

    def run_reader(self, *, version='1', build='2', bundle='a.fixture', failure=None):
        values = dict(zip(KEYS, (bundle, version, build)))
        rows = ['#!/bin/bash', 'case "$2" in']
        for key, value in values.items():
            encoded = base64.b64encode(value.encode()).decode()
            command = "printf '%s' " + shlex.quote(encoded) + " | base64 -d; printf '\\n'"
            if failure and failure[0] == key:
                command = "printf 'PRIVATE_ERROR_CANARY\\n' >&2; exit " + str(failure[1])
            rows.append(key + ') ' + command + ' ;;')
        rows += ['CFBundleExecutable) echo Main ;;', 'esac']
        (self.bin / 'plutil').write_text('\n'.join(rows) + '\n', encoding='utf-8', newline='\n')
        result = subprocess.run([shutil.which('bash'), '--noprofile', '--norc', '-c',
                                 'chmod +x bin/*; PATH="$PWD/bin:/usr/bin:$PATH" bash prepared/collect.sh'],
                                cwd=self.work, capture_output=True, text=True, encoding='utf-8', timeout=30)
        parsed = candidate.consume(self.recipe, result.stdout)
        return result, parsed['apps'][0]

    def assert_no_image_read(self, result, app):
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse((self.work / 'read-attempts').exists())
        self.assertEqual(app['ranges'], [])
        self.assertIsNone(app['identity'])
        self.assertEqual(app['state'], 'rejectedExecutionFailure')

    def test_matching_fields_precede_verified_identity(self):
        result, app = self.run_reader()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(app['identity']['version'], '1')
        self.assertEqual(app['identityFields']['CFBundleShortVersionString'],
                         dict(state='observed', exitCode=0, value='1', expected='1', matchesExpected=True))
        self.assertLess(result.stdout.index('IDENTITY_FIELD|'), result.stdout.index('IDENTITY|'))

    def test_updated_version_and_swapped_fields_stop_without_image_reads(self):
        for values in (dict(version='171265'), dict(version='2', build='1')):
            with self.subTest(values=values):
                result, app = self.run_reader(**values)
                self.assert_no_image_read(result, app)
                fields = app['identityFields']
                self.assertEqual(set(fields), set(KEYS))
                self.assertEqual(fields['CFBundleShortVersionString']['value'], values['version'])
                self.assertFalse(fields['CFBundleShortVersionString']['matchesExpected'])
                self.assertIn(dict(label='CFBundleShortVersionString', reason='identity-mismatch'), app['gaps'])

    def test_command_failure_has_exit_code_and_other_observations(self):
        result, app = self.run_reader(failure=('CFBundleShortVersionString', 7))
        self.assert_no_image_read(result, app)
        self.assertEqual(app['identityFields']['CFBundleShortVersionString'],
                         dict(state='queryFailed', exitCode=7, value=None, expected='1', matchesExpected=False))
        self.assertEqual(app['identityFields']['CFBundleVersion']['value'], '2')
        self.assertNotIn('PRIVATE_ERROR_CANARY', result.stdout + result.stderr)

    def test_empty_multiline_control_and_large_output_are_redacted(self):
        for value in ('', '1\nPRIVATE_CANARY', '\r1', '9' * 513, '"1"'):
            with self.subTest(value=value[:30]):
                result, app = self.run_reader(version=value)
                self.assert_no_image_read(result, app)
                field = app['identityFields']['CFBundleShortVersionString']
                self.assertEqual(field['state'], 'invalidScalar')
                self.assertIsNone(field['value'])
                self.assertNotIn('PRIVATE_CANARY', result.stdout + result.stderr)

    def test_consumer_rejects_forged_observations_and_identity_conflicts(self):
        recipe, header = fixture_recipe()
        valid = receipt(recipe, header)
        prefix = 'APP_BEGIN|fixture\n'
        fields = ''.join('IDENTITY_FIELD|' + key + '|observed|0|' + value + '\n'
                         for key, value in zip(KEYS, ('a.fixture', '1', '2')))
        for bad in (fields.replace('|1\n', '|9\n'),
                    fields.replace('|observed|0|1', '|queryFailed|0|1'),
                    fields + fields.splitlines()[0] + '\n',
                    fields.replace('CFBundleVersion', 'UserSecret'),
                    fields.replace('|1\n', '|"1"\n'),
                    fields.replace('|1\n', '|' + '9' * 129 + '\n')):
            with self.subTest(bad=bad[:100]), self.assertRaises(ValueError):
                candidate.consume(recipe, valid.replace(prefix, prefix + bad))
        # 旧回执可回放；新观察字段不能成为完整身份的替代品。
        self.assertEqual(candidate.consume(recipe, valid)['state'], 'collectedWithinDeclaredScope')
        observed_only = valid.replace(prefix, prefix + fields)
        observed_only = '\n'.join(line for line in observed_only.splitlines() if not line.startswith('IDENTITY|')) + '\n'
        with self.assertRaisesRegex(ValueError, 'rangeBeforeIdentity'):
            candidate.consume(recipe, observed_only)


if __name__ == '__main__':
    unittest.main()
