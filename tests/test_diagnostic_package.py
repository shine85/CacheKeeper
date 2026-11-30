import contextlib
import hashlib
import importlib.util
import io
import json
import pathlib
import plistlib
import sys
import tempfile
import unittest
from unittest import mock
import zipfile


ROOT = pathlib.Path(__file__).resolve().parents[1]
PACKAGE = ROOT / "tools" / "diagnose" / "package.py"
SPEC = importlib.util.spec_from_file_location("diagnostic_package", PACKAGE)
MODULE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(MODULE)


class DiagnosticPackageTests(unittest.TestCase):
    def run_package(self, archs=("arm64", "arm64e"), entitlement_mismatch=False):
        temporary = tempfile.TemporaryDirectory(dir=ROOT / "tmp")
        folder = pathlib.Path(temporary.name)
        binary = folder / "ckdiagnose"
        binary.write_bytes(b"universal binary fixture")
        output = folder / "tool.zip"
        argv = ["package.py", "--binary", str(binary), "--output", str(output),
                "--version", "0.7.2-test", "--source", "a" * 40]

        def check_output(command, **kwargs):
            if command[0] == "lipo" and command[1] == "-archs":
                return " ".join(archs)
            if command[0] == "otool":
                return ("\t@loader_path/.jbroot/usr/lib/libroothide.dylib (compatibility version 0.0.0)\n"
                        "\t/usr/lib/libSystem.B.dylib (compatibility version 1.0.0)\n")
            if command[0] == "ldid":
                entitlements = plistlib.loads((PACKAGE.parent / "entitlements.plist").read_bytes())
                if entitlement_mismatch:
                    entitlements.pop(next(iter(entitlements)))
                return plistlib.dumps(entitlements)
            raise AssertionError(command)

        def run(command, **kwargs):
            self.assertEqual(command[0], "lipo")
            pathlib.Path(command[command.index("-output") + 1]).write_bytes(
                b"0.7.2-test\0" + b"a" * 40 + b"\0")
            return mock.Mock(returncode=0)

        captured = io.StringIO()
        error = None
        with mock.patch.object(sys, "argv", argv), \
             mock.patch.object(MODULE.subprocess, "check_output", side_effect=check_output), \
             mock.patch.object(MODULE.subprocess, "run", side_effect=run), \
             contextlib.redirect_stdout(captured):
            try:
                MODULE.main()
            except (ValueError, MODULE.subprocess.CalledProcessError) as exception:
                error = exception
        return temporary, output, error, captured.getvalue()

    def test_builds_reproducible_manifest_for_both_supported_architectures(self):
        temporary, output, error, stdout = self.run_package()
        self.addCleanup(temporary.cleanup)
        self.assertIsNone(error)
        self.assertTrue(output.is_file())
        with zipfile.ZipFile(output) as archive:
            self.assertEqual(set(archive.namelist()), {
                "CacheKeeper-Diagnostics/ckdiagnose", "CacheKeeper-Diagnostics/run.sh",
                "CacheKeeper-Diagnostics/README.md", "CacheKeeper-Diagnostics/manifest.json"})
            manifest = json.loads(archive.read("CacheKeeper-Diagnostics/manifest.json"))
        self.assertEqual(set(manifest["architectures"]), {"arm64", "arm64e"})
        self.assertFalse(manifest["deviceExecutionVerified"])
        self.assertEqual(manifest["files"]["ckdiagnose"]["sha256"],
                         hashlib.sha256(b"universal binary fixture").hexdigest())
        self.assertIn('"state": "verifiedArchive"', stdout)
        second_temp, second_output, second_error, _ = self.run_package()
        self.addCleanup(second_temp.cleanup)
        self.assertIsNone(second_error)
        self.assertEqual(hashlib.sha256(output.read_bytes()).digest(),
                         hashlib.sha256(second_output.read_bytes()).digest())

    def test_rejects_wrong_architecture_before_splitting_or_creating_archive(self):
        temporary, output, error, _ = self.run_package(archs=("arm64",))
        self.addCleanup(temporary.cleanup)
        self.assertIsInstance(error, ValueError)
        self.assertEqual(str(error), "requiredArchitectures")
        self.assertFalse(output.exists())

    def test_rejects_invalid_entitlements_without_creating_archive(self):
        temporary, output, error, _ = self.run_package(entitlement_mismatch=True)
        self.addCleanup(temporary.cleanup)
        self.assertIsInstance(error, ValueError)
        self.assertEqual(str(error), "entitlementsMismatch:arm64")
        self.assertFalse(output.exists())


if __name__ == "__main__":
    unittest.main()
