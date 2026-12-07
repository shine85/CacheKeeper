"""Exercise the real archive builder with bounded tool-output fixtures."""
from pathlib import Path
import contextlib
import importlib.util
import io
import json
import plistlib
import subprocess
import sys
import tempfile
import unittest
from unittest import mock
import zipfile

ROOT = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location('verification_package', ROOT / 'tools/diagnose/package.py')
MODULE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(MODULE)


class VerificationPackageTests(unittest.TestCase):
    def build(self, fault=None):
        (ROOT / 'tmp').mkdir(exist_ok=True)
        temporary = tempfile.TemporaryDirectory(prefix='verify-package-', dir=ROOT / 'tmp')
        self.addCleanup(temporary.cleanup)
        base = Path(temporary.name)
        for name in ('ckdiagnose', 'ckverify'):
            (base / name).write_bytes(name.encode())
        output = base / 'tool.zip'
        command = ['package.py', '--binary', str(base / 'ckdiagnose'), '--verifier', str(base / 'ckverify'),
                   '--output', str(output), '--version', '0.7.2-test', '--source', 'a' * 40]

        def check_output(args, **kwargs):
            verifier = 'ckverify' in str(args[-1])
            if args[:2] == ['lipo', '-archs']:
                return 'arm64' if fault == 'arch' and verifier else 'arm64 arm64e'
            if args[0] == 'otool':
                result = '\t@loader_path/.jbroot/usr/lib/libroothide.dylib (compatibility version 0.0.0)\n'
                if verifier and fault != 'hook':
                    result += '\t@loader_path/.jbroot/usr/lib/libsubstrate.dylib (compatibility version 0.0.0)\n'
                if verifier and fault == 'bundled-hook':
                    result += '\t@loader_path/libsubstrate.dylib (compatibility version 0.0.0)\n'
                return result
            if args[0] == 'ldid':
                entitlements = plistlib.loads((ROOT / 'tools' / ('verify' if verifier else 'diagnose') / 'entitlements.plist').read_bytes())
                if verifier and fault == 'entitlements':
                    entitlements['task_for_pid-allow'] = True
                return plistlib.dumps(entitlements)
            raise AssertionError(args)

        def run(args, **kwargs):
            self.assertEqual(args[0], 'lipo')
            verifier = Path(args[1]).name == 'ckverify'
            payload = b'0.7.2-test\0' + (b'b' if verifier and fault == 'source' else b'a') * 40 + b'\0'
            if verifier:
                payload += b'ios-system-hook\0'
                if fault == 'shim':
                    payload += b'macos-algorithm-shim\0'
            Path(args[args.index('-output') + 1]).write_bytes(payload)
            return subprocess.CompletedProcess(args, 0)

        with mock.patch.object(sys, 'argv', command), mock.patch.object(MODULE.subprocess, 'check_output', side_effect=check_output), \
                mock.patch.object(MODULE.subprocess, 'run', side_effect=run), contextlib.redirect_stdout(io.StringIO()):
            MODULE.main()
        return output

    def test_combines_verified_tools_in_one_archive_without_shipping_hook_library(self):
        output = self.build()
        with zipfile.ZipFile(output) as archive:
            names = archive.namelist()
            manifest = json.loads(archive.read('CacheKeeper-Diagnostics/manifest.json'))
        self.assertIn('CacheKeeper-Diagnostics/ckverify', names)
        self.assertFalse(any(name.endswith('.dylib') for name in names))
        self.assertEqual(manifest['networkVerification']['evidenceScope'], 'ios-system-hook')
        self.assertEqual(manifest['networkVerification']['sourceRevision'], 'a' * 40)
        self.assertFalse(manifest['networkVerification']['deviceExecutionVerified'])

    def test_rejects_missing_actual_hook_dependency(self):
        with self.assertRaisesRegex(ValueError, 'systemHookDependency'):
            self.build('hook')

    def test_rejects_bundled_hook_dependency(self):
        with self.assertRaisesRegex(ValueError, 'unexpectedRuntimeDependency'):
            self.build('bundled-hook')

    def test_rejects_desktop_shim_in_device_binary(self):
        with self.assertRaisesRegex(ValueError, 'desktopShim'):
            self.build('shim')

    def test_rejects_mismatched_source(self):
        with self.assertRaisesRegex(ValueError, 'binaryReleaseIdentity'):
            self.build('source')

    def test_rejects_missing_architecture(self):
        with self.assertRaisesRegex(ValueError, 'requiredArchitectures'):
            self.build('arch')

    def test_rejects_extra_verifier_privileges(self):
        with self.assertRaisesRegex(ValueError, 'entitlementsMismatch'):
            self.build('entitlements')


if __name__ == '__main__':
    unittest.main()
