"""Execute the CI shell with controlled Homebrew state; no system changes."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]


class BuildToolchainTests(unittest.TestCase):
    def run_setup(self, link="old", installed="", install_failure=False, unlink_failure=False,
                  unlink_behavior="remove"):
        (ROOT / "tmp").mkdir(exist_ok=True)
        with tempfile.TemporaryDirectory(prefix="build-toolchain-", dir=ROOT / "tmp") as temporary:
            folder = Path(temporary)
            prefix = folder / "brew"
            binary = prefix / "bin/openssl"
            binary.parent.mkdir(parents=True)
            keg = (folder / "foreign/openssl@1.1/1.1.1w" if link == "foreign-keg"
                   else prefix / "Cellar/openssl@1.1/1.1.1w")
            (keg / "bin").mkdir(parents=True)
            (keg / "bin/openssl").write_text("old openssl", encoding="utf-8")
            (prefix / "opt").mkdir()
            os.symlink(keg, prefix / "opt/openssl@1.1", target_is_directory=True)
            foreign = folder / "foreign-openssl"
            foreign.write_text("foreign", encoding="utf-8")
            if link in ("old", "foreign-keg"):
                os.symlink(prefix / "opt/openssl@1.1/bin/openssl", binary)
            elif link == "foreign":
                os.symlink(foreign, binary)
            elif link == "file":
                binary.write_text("user file", encoding="utf-8")
            env = os.environ.copy()
            env.update(CK_PREFIX=prefix.as_posix(), CK_INSTALLED=installed,
                       CK_LOG=(folder / "commands").as_posix(), CK_INSTALL_FAIL=str(int(install_failure)),
                       CK_UNLINK_FAIL=str(int(unlink_failure)), CK_UNLINK_BEHAVIOR=unlink_behavior,
                       CK_FOREIGN_TARGET=(folder / "foreign-openssl").as_posix())
            source = Path(os.environ.get("CK_TOOLCHAIN_SCRIPT", ROOT / "scripts/prepare_build_toolchain.sh"))
            shell = r'''
set -euo pipefail
CK_PREFIX="$(cd "$CK_PREFIX" && pwd -P)"
brew() {
  printf '%s\n' "$*" >> "$CK_LOG"
  case "$1" in
    --prefix)
      if [ "$#" = 1 ]; then printf '%s\n' "$CK_PREFIX";
      else printf '%s/opt/%s\n' "$CK_PREFIX" "$2"; fi ;;
    list) case " $CK_INSTALLED " in *" $3 "*) return 0 ;; *) return 1 ;; esac ;;
    unlink)
      [ "$CK_UNLINK_FAIL" = 0 ] || return 31
      case "$CK_UNLINK_BEHAVIOR" in
        remove) rm "$CK_PREFIX/bin/openssl" ;;
        keep) : ;;
        replace) rm "$CK_PREFIX/bin/openssl"; printf foreign > "$CK_PREFIX/bin/openssl" ;;
        *) return 98 ;;
      esac ;;
    install)
      if [ -e "$CK_PREFIX/bin/openssl" ]; then
        echo 'Could not symlink bin/openssl' >&2; return 17
      fi
      [ "$CK_INSTALL_FAIL" = 0 ] || return 23 ;;
    *) echo "Unexpected brew call: $*" >&2; return 99 ;;
  esac
}
source "$1"
'''
            result = subprocess.run([shutil.which("bash"), "-c", shell, "toolchain-test", source.as_posix()],
                                    env=env, capture_output=True, text=True, timeout=20)
            calls = (folder / "commands").read_text(encoding="utf-8").splitlines()
            target = os.readlink(binary) if binary.is_symlink() else None
            contents = binary.read_text(encoding="utf-8") if binary.is_file() and not binary.is_symlink() else None
            return result, calls, binary.is_symlink(), binary.exists(), (keg / "bin/openssl").exists(), target, contents

    def test_known_old_keg_conflict_is_unlinked_without_deleting_keg(self):
        result, calls, _, exists, keg_exists, _, _ = self.run_setup()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("unlink openssl@1.1", calls)
        self.assertFalse(exists)
        self.assertTrue(keg_exists)
        self.assertEqual([c for c in calls if c.startswith("install ")],
                         ["install ldid", "install dpkg", "install xz"])

    def test_residual_verified_old_keg_link_is_removed_after_successful_unlink(self):
        result, calls, symlink, exists, keg_exists, _, _ = self.run_setup(unlink_behavior="keep")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("unlink openssl@1.1", calls)
        self.assertFalse(symlink)
        self.assertFalse(exists)
        self.assertTrue(keg_exists)

    def test_replacement_file_created_during_unlink_is_not_removed(self):
        result, calls, symlink, exists, keg_exists, target, contents = self.run_setup(
            link="old", unlink_behavior="replace")
        self.assertEqual(result.returncode, 17, result.stderr)
        self.assertIn("unlink openssl@1.1", calls)
        self.assertFalse(symlink)
        self.assertTrue(exists)
        self.assertTrue(keg_exists)
        self.assertFalse(target)
        self.assertEqual(contents, "foreign")

    def test_existing_formulae_are_not_upgraded_or_unlinked(self):
        result, calls, symlink, _, _, _, _ = self.run_setup(installed="ldid dpkg xz")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue(symlink)
        self.assertFalse(any(c.startswith(("install ", "unlink ")) for c in calls))

    def test_unknown_link_and_regular_file_are_preserved(self):
        for link in ("foreign", "file", "foreign-keg"):
            with self.subTest(link=link):
                result, calls, _, exists, _, _, _ = self.run_setup(link=link)
                self.assertEqual(result.returncode, 17, result.stderr)
                self.assertTrue(exists)
                self.assertNotIn("unlink openssl@1.1", calls)

    def test_missing_link_needs_no_unlink(self):
        result, calls, _, _, _, _, _ = self.run_setup(link="none")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertNotIn("unlink openssl@1.1", calls)

    def test_only_missing_formula_is_installed(self):
        result, calls, _, _, _, _, _ = self.run_setup(link="none", installed="dpkg xz")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual([c for c in calls if c.startswith("install ")], ["install ldid"])

    def test_workflow_uses_tested_entry_before_real_build(self):
        workflow = (ROOT / ".github/workflows/build.yml").read_text(encoding="utf-8")
        setup = workflow.split("      - name: 准备工具链\n", 1)[1].split("      - name:", 1)[0]
        self.assertIn("python3 tests/test_build_toolchain.py", setup)
        self.assertIn("bash scripts/prepare_build_toolchain.sh", setup)
        self.assertNotIn("brew install ldid dpkg xz", setup)
        self.assertIn("python3 scripts/verify_deb.py packages", workflow)

    def test_install_failure_stops_without_fallback(self):
        result, calls, _, _, _, _, _ = self.run_setup(link="none", install_failure=True)
        self.assertEqual(result.returncode, 23, result.stderr)
        self.assertEqual([c for c in calls if c.startswith("install ")], ["install ldid"])

    def test_unlink_failure_stops_before_install(self):
        result, calls, symlink, _, _, _, _ = self.run_setup(unlink_failure=True)
        self.assertEqual(result.returncode, 31, result.stderr)
        self.assertTrue(symlink)
        self.assertFalse(any(c.startswith("install ") for c in calls))


if __name__ == "__main__":
    unittest.main()
