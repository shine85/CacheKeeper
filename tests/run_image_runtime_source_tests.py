"""Exercise production runtime helper gates with explicit synthetic source boundaries.

The independent legacy-source and UIKit suites exercise production fingerprint
primitives and real SDKs respectively.
"""
from pathlib import Path
import hashlib
import shutil
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
GATE = "    if (legacyBase) helpers=^NSDictionary *{"
EXPECTED_RED = "FAIL: image-runtime-source: helper change immediately restores original write"
REFRESH_GATE = "NSString *otherRelative=relativePaths[otherIndex]==NSNull.null ? nil : relativePaths[otherIndex];"
REFRESH_RED = "FAIL: image-runtime-source: 64-owner refresh resolves home at most once plus 64 FD identity probes"
ADMISSION_GATE = "        AxsCacheKeeperImageAdmissionRecord(&_admission,reason);"
ADMISSION_RED = "FAIL: image-runtime-source: early returns retain prior live admission and exact counters"
MEMBER_GATE = "    id disk=AxsCacheKeeperImageGet(owner,\"diskCache\"),config=AxsCacheKeeperImageGet(owner,\"config\");\n    NSString *reason=AxsCacheKeeperImageStructureReason(owner,disk,config);if (reason) return reason;"
MEMBER_RED = "FAIL: image-runtime-source: released disk member is not misreported as released owner"
OWNER_POOL_GATE = '- (void)axs_cachekeeper_refresh_event:(NSUInteger)event {\n    // End SDK getter temporaries before completion or the next state transition,\n    // including direct refreshes within a still-running worker item.\n    @autoreleasepool {'
REDISCOVERY_RED = "FAIL: image-runtime-source: unchanged discovery revalidates the previously admitted owner after main-view rejection"
MAIN_VIEW_RED = "FAIL: image-runtime-source: constructor owner survives revoked main view and is fully readmitted by discovery"
STARTUP_RED = "FAIL: image-runtime-source: startup owner waits through unavailable first configuration instead of permanent invalidation"
STARTUP_BASELINE = "f6581498c7d4277daa22f777b4f82d7253b4be2f"
MAIN_METADATA_GATE = 'return index==0 ? bundle.bundleIdentifier : bundle.infoDictionary[index==1 ? @"CFBundleShortVersionString" : @"CFBundleVersion"];'
MAIN_LAYOUT_GATE = 'return AxsCacheKeeperImageLegacyLayoutCheck(base,executable.slide,layout);'
OWNER_POOL_RED = "INFO: release live=1 observed=1 released=0 expected=1\nFAIL: image-runtime-source: weak owner release is recorded once without retention"
COMMIT_CHECK = 'if (!same) return @"pathChanged";'
COMMIT_OWNER_CHECK = 'if (!before || !original) return @"ownerChanged";'
COMMIT_RED = "FAIL: image-runtime-source: changed cache scope must skip before submitting the whole-root SDK clear"


def verify_case(role, scenario, result):
    red = {
        ("startup-red", "startup"): (STARTUP_RED, "216.1 first-context startup RED through actual constructor and worker"),
        ("rediscovery-red", "rediscovery"): (REDISCOVERY_RED, "197.1 admitted-owner rediscovery RED through actual main executable gate"),
        ("view-red", "main-view"): (MAIN_VIEW_RED, "193.1 constructor owner loss RED through actual main executable gate"),
        ("pool-red", "owner-pool"): (OWNER_POOL_RED, "owner pool RED inside actual refresh with deferred SDK getter reference"),
        ("member-red", "admission"): (MEMBER_RED, "stale member RED at actual owner getter and retained old member"),
        ("red", "admission"): (ADMISSION_RED, "admission RED at actual initializer observation"),
        ("red", "refresh"): (REFRESH_RED, "refresh amplification RED at actual 64-owner worker"),
        ("red", "fingerprint"): (EXPECTED_RED, "runtime helper mutation RED at the actual write hook"),
        ("red", "fingerprint-shifted"): (EXPECTED_RED, "runtime helper mutation RED at the actual write hook"),
        ("red", "commit-root-replaced"): (COMMIT_RED, "replacement root reaches original SDK clear without final checks"),
        ("red", "commit-sidecar-added"): (COMMIT_RED, "late sidecar reaches original SDK clear without final checks"),
    }.get((role, scenario))
    if red:
        expected, description = red
        valid = result.returncode == 1 and result.stderr.strip() == expected and not result.stdout.strip()
    else:
        expected = f"PASS: image-runtime-source fixture {scenario}"
        description = f"image-runtime-source fixture {scenario} ({role})"
        valid = result.returncode == 0 and result.stdout.strip() == expected and not result.stderr.strip()
    if not valid:
        raise AssertionError(f"{role}/{scenario} returned {result.returncode}; expected {'exact RED' if red else 'GREEN'}\n{result.stdout}{result.stderr}")
    print(f"PASS: {description}", flush=True)


def run_cases(binary, role, scenarios, remaining):
    failures = []
    for scenario in scenarios:
        try:
            result = subprocess.run([str(binary), scenario], capture_output=True, text=True, encoding="utf-8", timeout=remaining(30))
            verify_case(role, scenario, result)
        except (AssertionError, subprocess.TimeoutExpired) as error:
            # Each scenario has its own process and fresh runtime hooks. A failure
            # must stay fatal to the suite without hiding independent scenarios.
            failures.append(f"{role}/{scenario}")
            print(f"FAIL: image-runtime-source {error}", file=sys.stderr, flush=True)
    return failures


def run(main_view=False) -> int:
    compiler = shutil.which("xcrun")
    if sys.platform != "darwin" or not compiler:
        print("UNAVAILABLE: image runtime helper regression requires macOS and xcrun; no tests ran.")
        return 2
    # Main-view: 5 compiles <=60s, 3 fixed-source reads <=30s, 9 runs <=30s.
    # Internal 675s and wrapper 690s each retain 15s reporting overhead;
    # the existing runtime group retains its 225s/240s budgets.
    deadline = time.monotonic() + (675 if main_view else 225)
    def remaining(maximum):
        seconds = deadline - time.monotonic()
        if seconds <= 0:
            raise SystemExit("FAIL: image-runtime-source aggregate budget exhausted")
        return min(maximum, seconds)
    source = (ROOT / "AxsCacheKeeperImageCache.m").read_text(encoding="utf-8-sig")
    if any(source.count(gate) != 1 for gate in (GATE, REFRESH_GATE, ADMISSION_GATE, MEMBER_GATE, OWNER_POOL_GATE, COMMIT_CHECK, COMMIT_OWNER_CHECK)):
        raise SystemExit("FAIL: ambiguous runtime helper gate mutation")
    workspace = ROOT / "tmp/image-startup-20261126" if main_view else ROOT / "tmp/feedback-1792"
    workspace.mkdir(parents=True, exist_ok=True)
    failures = []
    with tempfile.TemporaryDirectory(prefix="image-runtime-source-", dir=workspace) as directory:
        helper = Path(directory) / "autorelease-fixture.o"
        subprocess.run([compiler, "clang", "-fno-objc-arc", "-Wall", "-Wextra", "-Werror=format",
                        "-c", str(ROOT / "tests/image_runtime_autorelease_fixture.m"), "-o", str(helper)],
                       cwd=ROOT, check=True, timeout=remaining(60))
        for role in (("view-red", "rediscovery-red", "startup-red", "green") if main_view else ("pool-red", "member-red", "red", "green")):
            folder = Path(directory) / role
            folder.mkdir()
            candidate = source.replace(GATE, "    if (NO) helpers=^NSDictionary *{") if role == "red" else source
            if role == "view-red":
                # Fixed shipped 193.1 source: the RED must execute its early return,
                # never a hand-written owner registry or a MainLayoutCheck double.
                baseline = subprocess.run(["git", "show", "2f19b98b500c51043e561544fafab25938f42719:AxsCacheKeeperImageCache.m"], cwd=ROOT, capture_output=True, text=True, encoding="utf8", check=True, timeout=remaining(30))
                candidate = baseline.stdout
            if role == "rediscovery-red":
                baseline = subprocess.run(["git", "show", "a6f7c47b5e7b9c37f4697d085ecc6a2368b8c085:AxsCacheKeeperImageCache.m"], cwd=ROOT, capture_output=True, text=True, encoding="utf8", check=True, timeout=remaining(30))
                candidate = baseline.stdout
            if role == "startup-red":
                baseline = subprocess.run(["git", "show", STARTUP_BASELINE + ":AxsCacheKeeperImageCache.m"], cwd=ROOT, capture_output=True, text=True, encoding="utf8", check=True, timeout=remaining(30))
                candidate = baseline.stdout
            if role == "pool-red":
                candidate = candidate.replace(OWNER_POOL_GATE, '- (void)axs_cachekeeper_refresh_event:(NSUInteger)event {\n    {')
            if role == "member-red":
                candidate = candidate.replace(MEMBER_GATE, '    id disk=binding.disk,config=binding.config;\n    NSString *reason=AxsCacheKeeperImageStructureReason(owner,disk,config);if (reason) return reason;')
            if role == "red":
                candidate = candidate.replace(REFRESH_GATE, 'NSString *otherRelative=AxsCacheKeeperImageRelative(context[@"home"],other.path);')
                candidate = candidate.replace(ADMISSION_GATE, "        (void)reason;")
                candidate = candidate.replace(COMMIT_CHECK, '(void)same;')
                candidate = candidate.replace(COMMIT_OWNER_CHECK, 'if (!original) return @"ownerChanged";')
            # Runtime fixtures cannot impersonate Baidu's ARM64 executable on a
            # macOS host. Substitute metadata and layout fingerprints only; the
            # complete production MainLayoutCheck control flow/Executable lookup
            # remain present, including the synchronous NULL rejection branch.
            header = (ROOT / "AxsCacheKeeperImageLegacySource.h").read_text(encoding="utf-8-sig")
            if header.count(MAIN_METADATA_GATE) != 1 or header.count(MAIN_LAYOUT_GATE) != 1:
                raise SystemExit("FAIL: ambiguous real main gate fixture boundaries")
            header = header.replace(MAIN_METADATA_GATE, 'return index==0 ? @"com.baidu.netdisk" : (index==1 ? @"13.37.5" : @"13.37.5.10");')
            header = header.replace(MAIN_LAYOUT_GATE, 'layout->base=(uintptr_t)base;return AxsCacheKeeperImageLegacyComplete();')
            (folder / "AxsCacheKeeperImageLegacySource.h").write_text(header, encoding="utf-8")
            # Keep quoted includes in one fixture directory: the runtime header
            # must include this metadata/layout boundary, not a second root copy.
            (folder / "AxsCacheKeeperImageRuntimeSource.h").write_bytes((ROOT / "AxsCacheKeeperImageRuntimeSource.h").read_bytes())
            (folder / "AxsCacheKeeperImageCache.m").write_text(candidate, encoding="utf-8")
            print(f"INFO: image-runtime-source {role} SHA256 {hashlib.sha256(candidate.encode()).hexdigest()}", flush=True)
            binary = folder / "runtime-source-tests"
            try:
                subprocess.run([compiler, "clang", "-fobjc-arc", "-fblocks", "-Wall", "-Wextra", "-Werror=format",
                            "-DAXS_CACHEKEEPER_IMAGE_TESTING=1",
                            *(["-DAXS_CACHEKEEPER_MAIN_VIEW_BASELINE=1"] if role == "view-red" else []),
                            "-I" + str(folder), "-I" + str(ROOT),
                            "-framework", "Foundation", str(ROOT / "tests/image_runtime_source_tests.m"),
                            str(ROOT / "AxsCacheKeeperCleanupRules.m"),
                            str(ROOT / "AxsCacheKeeperQQImageSource.m"), str(ROOT / "AxsCacheKeeperOperationInfo.m"), str(helper), "-o", str(binary)],
                           cwd=ROOT, check=True, timeout=remaining(60))
            except (subprocess.CalledProcessError, subprocess.TimeoutExpired) as error:
                failures.append(f"{role}/compile")
                print(f"FAIL: image-runtime-source {role} compile: {error}", file=sys.stderr, flush=True)
                continue
            scenarios = (("main-view",) if role == "view-red" else ("rediscovery",) if role == "rediscovery-red" else ("startup",) if role == "startup-red" else ("main-view", "recovery-race", "rediscovery", "startup", "startup-lazy", "startup-negative")) if main_view else ("owner-pool",) if role == "pool-red" else ("admission",) if role == "member-red" else ("fingerprint", "fingerprint-shifted", "pinned", "refresh", "sample", "admission") + (("owner-pool",) if role == "green" else ())
            if not main_view and role in ("red", "green"):
                scenarios += ("commit-root-replaced", "commit-sidecar-added")
                if role == "green":
                    scenarios += ("sdk-clear-exception",)
            failures.extend(run_cases(binary, role, scenarios, remaining))
    if failures:
        print("FAIL: image-runtime-source cases: " + ", ".join(failures), file=sys.stderr, flush=True)
    return int(bool(failures))


if __name__ == "__main__":
    raise SystemExit(run(main_view="--main-view" in sys.argv[1:]))
