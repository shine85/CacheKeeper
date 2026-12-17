"""Real subprocess checks: fail-fast, swallowed exits, timeout conflation and unsafe dependencies."""
import json
import ast
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

import run_image_admission_core_tests
import run_native_tests

ROOT = Path(__file__).resolve().parents[1]


class NativeOrchestrationTests(unittest.TestCase):
    def setUp(self):
        (ROOT / "tmp").mkdir(exist_ok=True)
        self.directory = tempfile.TemporaryDirectory(prefix="native-orchestration-", dir=ROOT / "tmp")
        self.addCleanup(self.directory.cleanup)
        self.work = Path(self.directory.name)

    def run_batch(self, specs):
        driver = self.work / "driver.py"
        driver.write_text(
            "import sys\nfrom pathlib import Path\n"
            f"sys.path.insert(0, {str(ROOT / 'tests')!r})\n"
            "from native_test_batch import Suite, run_suites, summary_exit_code\n"
            f"summary = run_suites([Suite(**s) for s in {specs!r}], Path({str(self.work / 'out')!r}), Path({str(ROOT)!r}))\n"
            "raise SystemExit(summary_exit_code(summary))\n", encoding="utf-8")
        result = subprocess.run([sys.executable, str(driver)], capture_output=True, text=True, timeout=10)
        path = self.work / "out" / "summary.json"
        self.assertTrue(path.exists(), "batch must always write summary: " + result.stderr)
        return result, json.loads(path.read_text(encoding="utf-8"))

    def suite(self, name, code, timeout=3, dependencies=()):
        return {"name": name, "command": [sys.executable, "-c", code],
                "timeout_seconds": timeout, "dependencies": dependencies}

    def test_workflow_reserves_full_native_budget_after_dependency_builds(self):
        import re
        workflow = (ROOT / ".github/workflows/build.yml").read_text(encoding="utf-8")
        job = workflow.split("\n  native:\n", 1)[1].split("\n  search-ownership:\n", 1)[0]
        job_budget = int(re.search(r"^    timeout-minutes: (\d+)$", job, re.MULTILINE).group(1))
        dependency = job.split("      - name: 准备动态读取器真实脚本依赖\n", 1)[1].split("      - name:", 1)[0]
        execution = job.split("      - name: 原生回归测试\n", 1)[1].split("      - name:", 1)[0]
        def step_budget(step):
            match = re.search(r"^        timeout-minutes: (\d+)$", step, re.MULTILINE)
            self.assertIsNotNone(match, "dependency setup must not consume the native execution budget")
            return int(match.group(1))
        dependency_budget = step_budget(dependency)
        execution_budget = step_budget(execution)
        # #274 built dependencies from source in 22m49s; preserve the original
        # full 35-minute native allowance plus checkout/upload headroom.
        self.assertGreaterEqual(dependency_budget, 45)
        self.assertGreaterEqual(execution_budget, 35)
        self.assertGreaterEqual(job_budget, dependency_budget + execution_budget + 10)
        self.assertIn("python3 tests/run_native_tests.py --output tmp/native-results", execution)
        self.assertIn("if: always()", job.split("      - name: 保存原生回归日志与汇总\n", 1)[1])

    def test_network_verification_prepares_suspended_tasks_before_policy_changes(self):
        source = (ROOT / 'tools/verify/AxsCacheKeeperNetworkVerification.m').read_text(encoding='utf-8')
        entry = source.split('static NSDictionary *axs_cachekeeper_verify_entry(', 1)[1].split('static NSMutableDictionary *', 1)[0]
        for lifecycle in ('ephemeralSessionConfiguration', 'sessionWithConfiguration:', 'dataTaskWithRequest:', 'invalidateAndCancel', ' cancel]'):
            self.assertNotIn(lifecycle, entry, lifecycle + ' inside a measured stage')
        self.assertIn('task.currentRequest.URL', entry)
        self.assertNotIn(' resume]', source)
        phase = source.split('NSDictionary *axs_cachekeeper_verify_network(', 1)[1]
        self.assertEqual(phase.count('sessionWithConfiguration:'), 1)
        self.assertLess(phase.index('dataTaskWithRequest:'), phase.index('axs_cachekeeper_configure_network_cache(YES)'))
        self.assertGreater(phase.index('invalidateAndCancel'), phase.index('failureCleanupDisabled'))

    def test_network_verification_keeps_first_restore_evidence_before_cleanup(self):
        source = (ROOT / 'tools/verify/AxsCacheKeeperNetworkVerification.m').read_text(encoding='utf-8')
        self.assertIn('@"disableEvidence"', source)
        self.assertLess(source.index('@"disableEvidence"'), source.index('@"production-hook-disable-failed"'))
        self.assertGreater(source.index('@"cleanupEvidence"'), source.index('@"failureCleanupDisabled"'))
        cache = (ROOT / 'AxsCacheKeeperNetworkCache.m').read_text(encoding='utf-8')
        snapshot = cache.split('NSDictionary *axs_cachekeeper_network_capacity_evidence(', 1)[1]
        self.assertNotIn('.diskCapacity', snapshot)
        for reason in ('setterException', 'readbackException', 'capacityMismatch'):
            self.assertIn('@"' + reason + '"', cache, 'missing verification outcome ' + reason)
        self.assertEqual(cache.count('=cache.diskCapacity;'), 2, 'one initial read and one setter readback')
        for field in ('restorationUnverified', 'pending', 'dirty', 'active', 'reconcileScheduled'):
            self.assertIn('state.' + field, snapshot)

    def test_network_cache_configuration_requires_every_installed_original(self):
        source = (ROOT / "AxsCacheKeeperNetworkCache.m").read_text(encoding="utf-8")
        start = source.index("BOOL axs_cachekeeper_configure_network_cache(BOOL prevent) {")
        end = source.index("    BOOL applied=YES;", start)
        gate = source[start:end]
        import re
        installed = re.findall(
            r"MSHookMessageEx\([^;]*?\(IMP \*\)&(axs_cachekeeper_original_\w+)\)", source)
        self.assertEqual(len(installed), 6, "update audit when the production hook set changes")
        for original_name in installed:
            condition = "!" + original_name
            with self.subTest(original=original_name):
                self.assertIn(condition, gate)
        self.assertIn("urlInitializerAvailable && !axs_cachekeeper_original_init_url", gate)

    def test_network_cache_preflights_required_selectors_before_installing_hooks(self):
        source = (ROOT / "AxsCacheKeeperNetworkCache.m").read_text(encoding="utf-8")
        start = source.index("BOOL axs_cachekeeper_configure_network_cache(BOOL prevent) {")
        end = source.index("    BOOL applied=YES;", start)
        body = source[start:end]
        required_checks = (
            "!class_getInstanceMethod(NSURLCache.class,@selector(setDiskCapacity:))",
            "!class_getInstanceMethod(NSURLCache.class,pathInitializer)",
            "!class_getInstanceMethod(NSURLCache.class,requestStore)",
            "!class_getInstanceMethod(NSURLCache.class,taskStore)",
            "!class_getInstanceMethod(cacheMetaClass,sharedSetter)",
        )
        preflight_end = body.index("atomic_store(&axs_cachekeeper_network_hooks_requested,true)")
        preflight = body[:preflight_end]
        first_hook = body.index("MSHookMessageEx(")
        for expression in required_checks:
            with self.subTest(expression=expression):
                self.assertIn(expression, preflight)
                self.assertLess(preflight.index(expression), first_hook)
        self.assertLess(body.index("if (!class_getInstanceMethod"), first_hook)
        self.assertIn("if (urlInitializerAvailable)\n            MSHookMessageEx(NSURLCache.class, urlInitializer", body)

    def test_network_store_hooks_keep_foundation_calls_outside_policy_lock(self):
        source = (ROOT / "AxsCacheKeeperNetworkCache.m").read_text(encoding="utf-8")

        def function_body(signature):
            start = source.index(signature)
            opening = source.index("{", start)
            depth = 0
            for index in range(opening, len(source)):
                if source[index] == "{":
                    depth += 1
                elif source[index] == "}":
                    depth -= 1
                    if depth == 0:
                        return source[opening + 1:index]
            self.fail("unclosed function body: " + signature)

        restricted = function_body("static NSCachedURLResponse *axs_cachekeeper_restricted_response(")
        lock_start = restricted.index("@synchronized (axs_cachekeeper_cache_lock)")
        lock_open = restricted.index("{", lock_start)
        lock_close = restricted.index("}", lock_open)
        locked_snapshot = restricted[lock_open + 1:lock_close]
        self.assertIn("prevent=axs_cachekeeper_prevent_network", locked_snapshot)
        for forbidden in ("storagePolicy", ".response", ".data", ".userInfo", "initWithResponse:", "original_store_"):
            with self.subTest(forbidden=forbidden):
                self.assertNotIn(forbidden, locked_snapshot)
        self.assertIn("response.storagePolicy", restricted[lock_close + 1:])
        self.assertIn("response.userInfo", restricted[lock_close + 1:])
        self.assertIn("initWithResponse:originalResponse", restricted[lock_close + 1:])

        real_tests = (ROOT / "tests/network_cache_tests.m").read_text(encoding="utf-8")
        for response, method, observed_original in (("requestResponse", "forRequest:", "==requestResponse"),
                                                     ("taskResponse", "forDataTask:", "==taskResponse")):
            with self.subTest(method=method):
                self.assertIn(f"[cache storeCachedResponse:{response} {method}", real_tests)
                self.assertIn(observed_original, real_tests)
        self.assertIn("restrictedRequest!=requestResponse", real_tests)
        self.assertIn("restrictedTask!=taskResponse", real_tests)

        wrappers = (
            ("static void axs_cachekeeper_store_request(", "axs_cachekeeper_original_store_request"),
            ("static void axs_cachekeeper_store_task(", "axs_cachekeeper_original_store_task"),
        )
        for signature, original in wrappers:
            body = function_body(signature)
            self.assertIn("axs_cachekeeper_restricted_response(response)", body)
            self.assertIn(original + "(cache,selector,forwarded,", body)
            self.assertEqual(body.count(original + "("), 1,
                             "each storage hook must forward exactly once to its captured Foundation IMP")
            for forbidden in ("diskCapacity", "setDiskCapacity:", "axs_cachekeeper_apply_capacity"):
                with self.subTest(wrapper=signature, forbidden=forbidden):
                    self.assertNotIn(forbidden, body)

    def test_real_task_store_fixture_resumes_task_before_store_and_uses_task_api(self):
        source = (ROOT / "tests/cache_mode_behavior_tests.m").read_text(encoding="utf-8")
        fixture_start = source.index("static NSURLSessionDataTask *ckactive_data_task(")
        fixture_end = source.index("static NSCachedURLResponse *cktask_response(", fixture_start)
        fixture = source[fixture_start:fixture_end]
        self.assertIn("configuration.protocolClasses=@[[AxsCacheKeeperTaskFixtureProtocol class]]", source)
        self.assertNotIn("@property(nonatomic,strong) dispatch_semaphore_t release;", source)
        self.assertIn("dispatch_semaphore_t resumeGate", source)
        self.assertIn("[task resume]", fixture)
        self.assertLess(fixture.index("[task resume]"), fixture.index("ckcheck(task.currentRequest!=nil"))
        self.assertIn("forDataTask:task", source)
        self.assertIn("getCachedResponseForDataTask:task", source)
        self.assertIn("cktask_response(taskCache,blockedTask)", source)

    def test_task_cache_read_timeout_is_not_a_cache_miss(self):
        source = (ROOT / "tests/cache_mode_behavior_tests.m").read_text(encoding="utf-8")
        start = source.index("static NSCachedURLResponse *cktask_response(")
        end = source.index("static void ckfinish_active_task(", start)
        getter = source[start:end]
        self.assertNotIn("!=0) return nil", getter)
        self.assertIn('"Foundation task cache lookup completed before deadline"', getter)
        runner = (ROOT / "tests/run_cache_mode_behavior_tests.py").read_text(encoding="utf-8")
        self.assertIn('"task-read-timeout"', runner)

    def test_store_observers_keep_each_entry_response_independent(self):
        source = (ROOT / "tests/network_cache_tests.m").read_text(encoding="utf-8")
        self.assertNotIn("axs_cachekeeper_test_last_store_response", source)
        self.assertIn("axs_cachekeeper_test_last_request_response=response;", source)
        self.assertIn("axs_cachekeeper_test_last_task_response=response;", source)
        self.assertIn("restrictedTask=axs_cachekeeper_test_last_task_response;", source)

    def test_task_persistence_verifier_uses_a_resumed_task_and_task_getter(self):
        source = (ROOT / "tests/cache_mode_behavior_tests.m").read_text(encoding="utf-8")
        start = source.index('if ([action isEqual:@"store-verify"])')
        end = source.index('            }\n            ckcheck([action isEqual:@"verify"]', start)
        verifier = source[start:end]
        self.assertIn("ckactive_data_task(taskCache,", verifier)
        self.assertIn("cktask_response(taskCache,blockedTask)", verifier)
        self.assertIn("cktask_response(taskCache,toggledTask)", verifier)
        self.assertIn("cktask_response(taskCache,restoredTask)", verifier)
        self.assertNotIn("cachedResponseForRequest:blockedTask", verifier)
        self.assertNotIn("cachedResponseForRequest:toggledTask", verifier)
        self.assertIn("ckwait(^BOOL{return [cache cachedResponseForRequest:request]!=nil;})", verifier)

    def test_staged_diagnostics_source_keeps_its_local_fixture_headers(self):
        source = (ROOT / "tests/run_diagnostics_red.py").read_text(encoding="utf-8")
        tree = ast.parse(source)
        copies = [node for node in tree.body if isinstance(node, ast.With)][0].body
        stage = next(node for node in copies if isinstance(node, ast.For)
                     and isinstance(node.target, ast.Name) and node.target.id == "name"
                     and isinstance(node.iter, ast.Tuple)
                     and any(isinstance(item, ast.Constant) and item.value == "diagnostics_tests.m" for item in node.iter.elts))
        target = self.work / "staged"
        (target / "tests").mkdir(parents=True)
        exec(compile(ast.Module(body=[stage], type_ignores=[]), "diagnostics-fixture-stage", "exec"),
             {"root": ROOT, "target": target})
        import re
        for name in re.findall(r'^#import "([^/]+\.h)"', (target / "tests/diagnostics_tests.m").read_text(encoding="utf-8"), re.MULTILINE):
            self.assertEqual((target / "tests" / name).read_bytes(), (ROOT / "tests" / name).read_bytes(),
                             "relocated diagnostic tests must retain their same-directory fixture")
            for dependency in re.findall(r'^#import "([^"]+)"', (target / "tests" / name).read_text(encoding="utf-8"), re.MULTILINE):
                self.assertTrue((ROOT / "tests" / dependency).is_file(),
                                "fixture imports must resolve from their own directory without adding -I root")

    def test_first_failure_does_not_block_later_group(self):
        result, summary = self.run_batch([
            self.suite("first", "raise SystemExit(7)"),
            self.suite("later", "print('later ran')"),
        ])
        self.assertEqual(result.returncode, 1)
        self.assertEqual([r["status"] for r in summary["suites"]], ["FAIL", "PASS"])
        self.assertIn("later ran", (self.work / "out" / summary["suites"][1]["log"]).read_text())

    def test_timeout_and_unavailable_are_distinct(self):
        result, summary = self.run_batch([
            self.suite("slow", "import time; print('started', flush=True); time.sleep(3)", .25),
            self.suite("missing", "print('UNAVAILABLE: no xcrun'); raise SystemExit(2)"),
        ])
        self.assertEqual(result.returncode, 1)
        self.assertEqual([r["status"] for r in summary["suites"]], ["TIMEOUT", "UNAVAILABLE"])
        self.assertIn("started", (self.work / "out" / summary["suites"][0]["log"]).read_text())

    def test_compile_failure_blocks_its_binary_only(self):
        marker = self.work / "binary-ran"
        result, summary = self.run_batch([
            self.suite("compile", "raise SystemExit(3)"),
            self.suite("binary", f"from pathlib import Path; Path({str(marker)!r}).write_text('bad')", dependencies=("compile",)),
            self.suite("independent", "print('ran')"),
        ])
        self.assertEqual(result.returncode, 1)
        self.assertEqual([r["status"] for r in summary["suites"]], ["FAIL", "SKIPPED_DEPENDENCY", "PASS"])
        self.assertFalse(marker.exists())

    def test_all_success_returns_zero(self):
        result, summary = self.run_batch([self.suite("one", "print('ok')"), self.suite("two", "print('ok')")])
        self.assertEqual(result.returncode, 0)
        self.assertEqual(summary["failed"], [])
        self.assertEqual(summary["status"], "PASS")

    def test_core_compile_failure_never_launches_its_binary(self):
        marker = self.work / "core-binary-ran"
        driver = self.work / "compile-and-run.py"
        driver.write_text(
            "import sys\n"
            f"sys.path.insert(0, {str(ROOT / 'tests')!r})\n"
            "from run_native_core import run_command\n"
            "run_command([sys.executable, '-c', 'raise SystemExit(3)'], check=True)\n"
            f"run_command([sys.executable, '-c', {('from pathlib import Path; Path(' + repr(str(marker)) + ').write_text(\"bad\")')!r}], check=True)\n",
            encoding="utf-8")
        result, summary = self.run_batch([
            {"name": "compile-and-run", "command": [sys.executable, str(driver)], "timeout_seconds": 5},
            self.suite("independent", "print('ran')"),
        ])
        self.assertEqual(result.returncode, 1)
        self.assertEqual([r["status"] for r in summary["suites"]], ["FAIL", "PASS"])
        self.assertFalse(marker.exists())

    def test_nonzero_summary_includes_evidence(self):
        result, summary = self.run_batch([self.suite("bad", "print('evidence'); raise SystemExit(9)")])
        self.assertEqual(result.returncode, 1)
        row = summary["suites"][0]
        self.assertEqual(row["returncode"], 9)
        self.assertEqual(summary["failed"], ["bad"])
        self.assertIn("evidence", (self.work / "out" / row["log"]).read_text())
        self.assertIn("bad: FAIL", result.stdout)

    def test_plain_exit_two_is_failure_not_unavailable(self):
        result, summary = self.run_batch([self.suite("syntax", "raise SystemExit(2)")])
        self.assertEqual(result.returncode, 1)
        self.assertEqual(summary["suites"][0]["status"], "FAIL")

    def test_inner_native_timeout_is_reported_as_timeout(self):
        result, summary = self.run_batch([self.suite("inner", "print('NATIVE_TIMEOUT: fixture: command exceeded 60s'); raise SystemExit(124)")])
        self.assertEqual(result.returncode, 1)
        self.assertEqual(summary["suites"][0]["status"], "TIMEOUT")

    def test_run_group_timeout_preserves_captured_output(self):
        timed_out_script = self.work / "timed-out-focused.py"
        timed_out_script.write_text(
            "import subprocess, sys\n"
            "subprocess.run([sys.executable, '-c', "
            "'import sys, time; print(\\\"captured stdout\\\", flush=True); print(\\\"captured stderr\\\", file=sys.stderr, flush=True); time.sleep(2)'"
            "], capture_output=True, timeout=0.5)\n",
            encoding="utf-8")
        driver = self.work / "run-group-timeout.py"
        driver.write_text(
            "import sys\n"
            f"sys.path.insert(0, {str(ROOT / 'tests')!r})\n"
            "import run_native_tests\n"
            f"run_native_tests.SCRIPT_GROUPS = ((\"owner-snapshot\", {str(timed_out_script)!r}, 60),)\n"
            "raise SystemExit(run_native_tests.main(['--group', 'owner-snapshot']))\n",
            encoding="utf-8")
        result = subprocess.run([sys.executable, str(driver)], capture_output=True, text=True, timeout=10)
        self.assertEqual(result.returncode, 124)
        self.assertIn("NATIVE_TIMEOUT_STDOUT: captured stdout", result.stdout)
        self.assertIn("NATIVE_TIMEOUT_STDERR: captured stderr", result.stderr)
        self.assertIn("NATIVE_TIMEOUT: owner-snapshot", result.stdout)

    def test_only_unavailable_returns_two(self):
        result, summary = self.run_batch([self.suite("missing", "print('UNAVAILABLE: macOS required'); raise SystemExit(2)")])
        self.assertEqual(result.returncode, 2)
        self.assertEqual(summary["status"], "UNAVAILABLE")

    def test_qq_schema_group_runs_without_macos(self):
        result = subprocess.run(
            [sys.executable, str(ROOT / "tests/run_native_tests.py"), "--group", "qq-resource-schema"],
            capture_output=True, text=True, timeout=15)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("Ran 9 tests", result.stdout + result.stderr)
        self.assertNotIn("UNAVAILABLE:", result.stdout + result.stderr)

    def test_diagnostic_assets_group_runs_without_device_support(self):
        result = subprocess.run(
            [sys.executable, str(ROOT / "tests/run_native_tests.py"), "--group", "runtime-diagnostic-assets"],
            capture_output=True, text=True, timeout=15)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("Ran 4 tests", result.stdout + result.stderr)
        self.assertNotIn("UNAVAILABLE:", result.stdout + result.stderr)

    def test_qq_code_group_executes_the_repository_probe(self):
        if not shutil.which("node"):
            self.skipTest("UNAVAILABLE: QQ code-window regression requires Node.js")
        result = subprocess.run(
            [sys.executable, str(ROOT / "tests/run_native_tests.py"), "--group", "qq-resource-code"],
            capture_output=True, text=True, timeout=15)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("PASS QQ bounded code windows", result.stdout)

    def test_portable_c_groups_use_the_available_host_compiler(self):
        zig = ROOT / "tmp/release-evidence-toolchain/zig-windows-x86_64-0.13.0/zig.exe"
        environment = os.environ.copy()
        if zig.is_file():
            environment["PATH"] = str(zig.parent) + os.pathsep + environment.get("PATH", "")
        available = any(shutil.which(name, path=environment.get("PATH")) for name in ("clang", "cc", "zig"))
        budgets = {name: budget for name, _, budget in run_native_tests.SCRIPT_GROUPS}
        cases = (("resource-layout", "PASS: resource-layout:"),
                 ("image-effect", "PASS: image effect totals"),
                 ("image-admission-core", "PASS: image admission core green"),
                 ("scaled-representation-geometry", "PASS: fixed scaled representation dimensions"))
        for group, evidence in cases:
            with self.subTest(group=group):
                result = subprocess.run(
                    [sys.executable, str(ROOT / "tests/run_native_tests.py"), "--group", group],
                    capture_output=True, text=True, env=environment, timeout=budgets[group] + 15)
                self.assertNotIn("require macOS and xcrun", result.stdout + result.stderr)
                self.assertEqual(result.returncode, 0 if available else 2, result.stdout + result.stderr)
                self.assertIn(evidence if available else "UNAVAILABLE:", result.stdout + result.stderr)

    def test_portable_wrapper_allows_all_commands_and_summary_overhead(self):
        # A successful compiler/test may consume its whole permitted command
        # budget. The parent must leave time to publish that group's result.
        required = {"resource-layout": 60 + 60,
                    "image-effect": 4 * (60 + 30),
                    "image-source-observation": 60 + 4 * (60 + 30),
                    # Scope contract, fixed-source retrieval, full GREEN,
                    # isolated symlink GREEN/RED and exclusion RED, then
                    # continuation GREEN plus fixed deadline source/compile/RED.
                    "gurd-cache": 30 + 60 + 4 * (60 + 60) + 4 * 60,
                    "gurd-status": 5 * 60,
                    "gurd-runtime": 5 * 60 + 2 * 60 + 15 * 20 + 4 * 20,
                    # C core, MRC helper, fixed-header RED/current GREEN,
                    # then fixed-producer RED/current writer integration.
                    "image-write-observation": (60 + 30) + 60 + (15 + 2 * (60 + 30)) + (2 * 15 + 4 * (60 + 60)),
                    "scaled-representation-geometry": 2 * (60 + 30)}
        budgets = {name: budget for name, _, budget in run_native_tests.SCRIPT_GROUPS}
        for name, command_seconds in required.items():
            with self.subTest(group=name):
                self.assertGreaterEqual(budgets[name], command_seconds + 15,
                                        "wrapper can truncate a valid group before its summary")

    def test_admission_uses_path_zig_without_the_local_bundle(self):
        zig = shutil.which("zig")
        local_zig = ROOT / "tmp/release-evidence-toolchain/zig-windows-x86_64-0.13.0/zig.exe"
        if not zig and local_zig.is_file():
            zig = str(local_zig)
        if not zig:
            self.skipTest("UNAVAILABLE: isolated PATH Zig regression requires Zig")
        # Hide the historical bundle and other compilers from discovery only;
        # the selected Zig still compiles and runs the actual production header.
        with patch.object(run_image_admission_core_tests.Path, "is_file", return_value=False), \
                patch.object(run_image_admission_core_tests.shutil, "which",
                             side_effect=lambda name: zig if name == "zig" else None), \
                patch.object(sys, "argv", ["run_image_admission_core_tests.py", "--green-only"]):
            self.assertEqual(run_image_admission_core_tests.run(), 0)


if __name__ == "__main__":
    unittest.main()
