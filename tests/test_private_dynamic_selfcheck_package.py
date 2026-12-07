"""封存自检包：真实 ZIP → sh → host reader；新文件，无旧版可备份。"""
import json
import os
import shlex
import unittest
import zipfile

import test_private_dynamic_launcher as legacy


class SelfCheckPackageTests(unittest.TestCase):
    def setUp(self):
        self.fixture = legacy.DynamicLauncherTests()
        self.fixture.setUp()
        self.addCleanup(self.fixture.doCleanups)
        fixture = self.fixture
        binary = fixture.work / 'signed-structure'
        binary.write_bytes(legacy.signed_fixture())
        try:
            prepared = legacy.packager.prepare(binary, fixture.work / 'sealed-selfcheck',
                                                self_check_only=True)
        except TypeError as error:
            self.fail('packager lacks sealed self-check mode: ' + str(error))
        fixture.package = fixture.work / 'selfcheck from ZIP'
        with zipfile.ZipFile(prepared['archive']) as archive:
            archive.extractall(fixture.package)
        # 仅平台边界换成实际 host 编译产物；Shell/ZIP/消费器都用生产实现。
        (fixture.package / 'ck-private-reader').write_bytes(
            legacy.native_tests.DynamicNativeReaderTests.executable().read_bytes())
        fixture.write_hashes()
        self.query = fixture.work / 'app-query'
        for name in ('uicache', 'rootfs', 'jbroot', 'plutil'):
            (fixture.bin / name).write_text(
                '#!/bin/bash\nprintf queried > "$CK_QUERY"\nexit 77\n',
                encoding='ascii', newline='\n')

    def invoke(self):
        run, result = self.fixture.invoke({'CK_QUERY': legacy._shell_path(self.query)},
                                          entry_shell='sh')
        self.assertFalse(self.query.exists())
        self.assertEqual((result / 'mode.txt').read_bytes(), b'self-check-only-v1\n')
        self.assertEqual((result / 'index.tsv').read_bytes(), b'')
        replay = legacy.consumer.consume_batch(result)
        self.assertEqual([item['state'] for item in replay['targets']], ['notAttempted'] * 3)
        self.assertFalse(replay['runtimeABIValidated'])
        self.assertFalse(replay['contractValidated'])
        return run, result, replay

    def test_default_entry_runs_only_selfcheck_and_declares_zero_app_reads(self):
        run, result, replay = self.invoke()
        self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
        self.assertEqual(replay['state'], 'readerSelfCheckPassed', replay)
        self.assertEqual((result / 'startup/stdout.txt').read_bytes(),
                         b'CK_PRIVATE_READER_SELF_CHECK_V1\n')
        scope = json.loads((self.fixture.package / 'SCOPE.json').read_text(encoding='utf-8'))
        self.assertEqual(scope['kind'], 'sealedReaderSelfCheck')
        self.assertEqual(scope['appImageReadByteLimit'], 0)
        self.assertEqual(scope['appQueries'], 0)
        self.assertEqual(scope['command'], ['sh', 'run.sh'])
        self.assertNotIn('targets', scope)

    def test_all_arguments_rejected_before_creating_result_or_querying_apps(self):
        fixture = self.fixture
        for args in (('--subject', 'jd-current', '/unused', '10'),
                     ('--self-check-only',), ('--batch',), ('arbitrary',)):
            with self.subTest(args=args):
                env = dict(os.environ, CK_RUN=legacy._shell_path(fixture.package / 'run.sh'))
                run = legacy._run_process([fixture.shell, '--noprofile', '--norc', '-c',
                    'sh "$CK_RUN" ' + shlex.join(args)], cwd=fixture.work, env=env, timeout=10)
                self.assertEqual(run.returncode, 2, run.stdout + run.stderr)
                self.assertEqual(list(fixture.package.glob('result-*')), [])
                self.assertFalse(self.query.exists())

    def test_nonzero_supervisor_status_does_not_claim_main_was_not_entered(self):
        reader = self.fixture.package / 'ck-private-reader'
        reader.write_text('#!/bin/bash\nexit 137\n', encoding='ascii', newline='\n')
        self.fixture.write_hashes()
        run, result, replay = self.invoke()
        self.assertEqual(run.returncode, 1, run.stdout + run.stderr)
        self.assertEqual((result / 'startup/exit-code.txt').read_bytes(), b'137\n')
        self.assertEqual(replay['readerStartup']['commandExit'], 137)
        self.assertIsNone(replay['readerStartup']['enteredMain'])
        self.assertEqual(replay['readerStartup'].get('commandExitSource'), 'timeout-command')
        self.assertFalse(replay['readerStartup']['selfCheckPassed'])
        self.assertEqual((result / 'startup/reader-execution').read_bytes(), reader.read_bytes())

    def test_marker_with_nonzero_exit_records_main_evidence_but_fails_check(self):
        reader = self.fixture.package / 'ck-private-reader'
        reader.write_text('#!/bin/bash\nprintf "CK_PRIVATE_READER_SELF_CHECK_V1\\n"\nexit 137\n',
                          encoding='ascii', newline='\n')
        self.fixture.write_hashes()
        run, _, replay = self.invoke()
        self.assertEqual(run.returncode, 1, run.stdout + run.stderr)
        self.assertTrue(replay['readerStartup']['enteredMain'])
        self.assertFalse(replay['readerStartup']['selfCheckPassed'])
        self.assertEqual(replay['state'], 'partial')

    def test_tamper_prevents_selfcheck_and_app_queries(self):
        with (self.fixture.package / 'ck-private-reader').open('ab') as stream:
            stream.write(b'TAMPER')
        run, result, replay = self.invoke()
        self.assertEqual(run.returncode, 1, run.stdout + run.stderr)
        self.assertFalse((result / 'startup').exists())
        self.assertIn('payload-verification', replay['failures'])


if __name__ == '__main__':
    unittest.main()
