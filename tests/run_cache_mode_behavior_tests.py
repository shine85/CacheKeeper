"""Real macOS Foundation response IO; not iOS CFNetwork/Substrate/physical-release proof.

Fixed interface comparison (not an implementation substituted into these tests):
https://github.com/swiftlang/swift-corelibs-foundation/blob/59e6789524d8593320076e27e39b3852bacf20ca/Sources/FoundationNetworking/URLCache.swift#L487-L512
WebKit's independent network cache explicitly bypasses NSURLCache:
https://github.com/WebKit/WebKit/blob/7a88d3bffee3b701a9288ceda2b5e6b4381ddc02/Source/WebKit/NetworkProcess/cocoa/NetworkSessionCocoa.mm#L1205-L1206
Only synthetic cache responses are used; no device or network content is read.
"""
import pathlib
import shutil
import subprocess
import sys
import tempfile


def main():
    compiler = shutil.which("xcrun")
    if sys.platform != "darwin" or not compiler:
        print("UNAVAILABLE: cache mode real IO requires macOS Foundation and xcrun; no native RED/GREEN ran.")
        return 2
    root = pathlib.Path(__file__).resolve().parents[1]
    (root / "tmp").mkdir(exist_ok=True)
    results = root / "tmp" / "cache-mode"
    results.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="cache-mode-", dir=results) as directory:
        output = pathlib.Path(directory)
        flags = [compiler, "clang", "-fobjc-arc", "-fblocks", "-Wall", "-Wextra", "-Werror=format",
                 "-Werror=implicit-function-declaration", "-I" + str(root / "tests/include"), "-I" + str(root), "-framework", "Foundation"]

        def build(product, name, extra_includes=()):
            binary = output / name
            subprocess.run([*flags[:2], *extra_includes, *flags[2:], str(product), str(root / "tests/network_cache_tests.m"),
                            str(root / "tests/cache_mode_behavior_tests.m"), "-o", str(binary)], check=True, timeout=60)
            return binary

        def run(binary, action, fixture, kind):
            result = subprocess.run([str(binary), action, str(fixture), kind], capture_output=True, text=True, timeout=60)
            print(result.stdout, end="")
            print(result.stderr, end="", file=sys.stderr)
            return result

        source = root / "AxsCacheKeeperNetworkCache.m"
        # 只还原旧的订阅顺序，使用同一 Darwin 通知、配置文件和真实 NSURLCache。
        header = root / "AxsCacheKeeperPreferenceRefresh.h"
        startup = header.read_text(encoding="utf-8")
        anchor = "    refresh();\n"
        subscribe = "    CFNotificationCenterAddObserver("
        if startup.count(anchor) != 1 or startup.count(subscribe) != 1 or startup.index(anchor) < startup.index(subscribe):
            raise RuntimeError("ambiguous startup subscription order")
        (output / header.name).write_text(startup.replace(anchor, "").replace(subscribe, anchor + subscribe), encoding="utf-8")
        early = build(source, "startup-red", ["-I" + str(output)])
        early_fixture = output / "startup-red-files"
        early_fixture.mkdir()
        failed = run(early, "startup-disable", early_fixture, "path")
        expected = "FAIL: cache mode behavior: one startup change reaches the same process without a foreground event"
        if failed.returncode != 1 or [s for s in failed.stderr.splitlines() if s.startswith("FAIL:")] != [expected]:
            raise RuntimeError("startup RED must lose only the single configuration notification")
        print("Verified precise startup subscription RED")
        # 此变体已先订阅，但主队列抢在构造线程完成前应用新配置，旧快照会反向覆盖。
        barrier = "dispatch_group_notify(state->initial,dispatch_get_main_queue(),"
        if startup.count(barrier) != 1:
            raise RuntimeError("ambiguous startup refresh barrier")
        (output / header.name).write_text(startup.replace(barrier, "dispatch_async(dispatch_get_main_queue(),"), encoding="utf-8")
        racing = build(source, "startup-race-red", ["-I" + str(output)])
        race_fixture = output / "startup-race-files"
        race_fixture.mkdir()
        failed = run(racing, "startup-background", race_fixture, "path")
        expected = "FAIL: cache mode behavior: notification waits for initial refresh to finish"
        if failed.returncode != 1 or [s for s in failed.stderr.splitlines() if s.startswith("FAIL:")] != [expected]:
            raise RuntimeError("startup race RED must hit only the premature refresh assertion")
        print("Verified precise background startup ordering RED")
        mutations = (
            ("memory-loss", "id result=axs_cachekeeper_original_init_path(object,selector,memory,frame.forwarded,path);",
             "id result=axs_cachekeeper_original_init_path(object,selector,(frame.forwarded==disk ? memory : 0),frame.forwarded,path);",
             "FAIL: network initialization: limited initializer still stores a real memory response"),
            ("lost-restore", "desired=request ? request->capacity : (axs_cachekeeper_prevent_network ? 0 : state.desired);",
             "desired=request ? request->capacity : ((axs_cachekeeper_prevent_network || state.pending) ? 0 : state.desired);",
             "FAIL: cache mode behavior: same limited cache resumes real disk IO after disable"),
        )
        product = source.read_text(encoding="utf-8-sig")
        for name, before, after, expected in mutations:
            if product.count(before) != 1:
                raise RuntimeError("ambiguous behavior RED anchor: " + name)
            mutated = output / (name + ".m")
            mutated.write_text(product.replace(before, after), encoding="utf-8")
            red_binary = build(mutated, name)
            fixture = output / (name + "-fixtures")
            fixture.mkdir()
            red = run(red_binary, "produce", fixture, "path")
            failures = [line for line in (red.stdout + red.stderr).splitlines() if line.startswith("FAIL:")]
            if red.returncode != 1 or failures != [expected]:
                raise RuntimeError(f"RED {name} must hit only its named real IO assertion; exit={red.returncode}, failures={failures}")
            print("Verified precise real IO RED:", name)
        # This parent predates the store-entry hooks while retaining the current
        # initializer behavior. The dedicated fixture below exercises only the
        # old persistence defect, not invariants introduced by later revisions.
        # Fixed 0.7.2-238.1 source predates both store-entry hooks. A later
        # intermediate commit already contains those hooks and cannot serve as
        # the missing-hook RED baseline.
        baseline = "f1fa0bbf7d6ff50eb5633550a0d9c1345eeac28a"
        baseline_source = subprocess.check_output(
            ["git", "show", f"{baseline}:AxsCacheKeeperNetworkCache.m"], cwd=root, timeout=15)
        old_source = output / "first-enable-baseline.m"
        old_source.write_bytes(baseline_source)
        old_binary = build(old_source, "first-enable-baseline")
        old_fixture = output / "first-enable-baseline-fixtures"
        old_fixture.mkdir()
        control = run(old_binary, "store-red-control-produce", old_fixture, "path")
        control.check_returncode()
        control_verify = run(old_binary, "store-red-control-verify", old_fixture, "path")
        control_verify.check_returncode()
        produce = run(old_binary, "store-red-produce", old_fixture, "path")
        if produce.returncode != 0:
            raise RuntimeError(f"RED first-enable-preexisting setup must complete before cross-process verification; exit={produce.returncode}")
        red = run(old_binary, "store-red-verify", old_fixture, "path")
        failures = [line for line in (red.stdout + red.stderr).splitlines() if line.startswith("FAIL:")]
        expected = "FAIL: cache mode behavior: request entry written during prevent was not persisted"
        if red.returncode != 1 or failures != [expected]:
            raise RuntimeError(f"RED first-enable-preexisting must fail only its cross-process persistence oracle; exit={red.returncode}, failures={failures}")
        print("Verified precise real IO RED: first-enable-preexisting")
        binary = build(source, "green")
        timeout_fixture = output / "task-timeout-control"
        timeout_fixture.mkdir()
        timeout_control = run(binary, "task-read-timeout", timeout_fixture, "path")
        failures = [line for line in (timeout_control.stdout + timeout_control.stderr).splitlines() if line.startswith("FAIL:")]
        expected = "FAIL: cache mode behavior: Foundation task cache lookup completed before deadline"
        if timeout_control.returncode != 1 or failures != [expected]:
            raise RuntimeError("task read timeout must fail explicitly rather than look like a cache miss")
        print("Verified precise task lookup timeout failure")
        for kind in ("path", "url"):
            for action in ("startup-disable", "startup-enable", "startup-background"):
                startup_fixture = output / (kind + "-" + action)
                startup_fixture.mkdir()
                if action == "startup-enable":
                    for control_action in ("startup-control", "startup-control-verify"):
                        run(binary, control_action, startup_fixture, kind).check_returncode()
                run(binary, action, startup_fixture, kind).check_returncode()
                run(binary, action + "-verify", startup_fixture, kind).check_returncode()
            store_fixture = output / (kind + "-preexisting")
            store_fixture.mkdir()
            run(binary, "store-produce", store_fixture, kind).check_returncode()
            run(binary, "store-verify", store_fixture, kind).check_returncode()
            fixture = output / kind
            fixture.mkdir()
            run(binary, "produce", fixture, kind).check_returncode()
            run(binary, "verify", fixture, kind).check_returncode()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
