"""Actual image Runtime/engine/coordinator and established synthetic host ABI fixture."""
from pathlib import Path
import hashlib
import shutil
import subprocess
import sys
import tempfile
import time
import re
ROOT=Path(__file__).resolve().parents[1]
TOTAL_BUDGET_SECONDS=360
RECEIPT_BASELINE="2eb4f85046c6634ac3b785904fd3a561ba3bf49d"
RECEIPT_SOURCE_SHA256="a2e4f7941f1cbd8e33110f6135510eb869b26faef3a80fced4353efbed443e75"

def main():
    compiler=shutil.which("xcrun")
    if sys.platform!="darwin" or not compiler:
        print("UNAVAILABLE: image Runtime probe behavior needs macOS Foundation and xcrun; no behavior ran.")
        return 2
    end=time.monotonic()+TOTAL_BUDGET_SECONDS
    def run(args,limit=60,**kwargs):
        left=end-time.monotonic()
        if left<=0:raise TimeoutError("image Runtime probe total budget exhausted")
        return subprocess.run(args,timeout=min(limit,left),**kwargs)
    parent=ROOT/"tmp/implementation-201";parent.mkdir(parents=True,exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="image-probes-",dir=parent) as temporary:
        folder=Path(temporary);helper=folder/"autorelease.o"
        run([compiler,"clang","-fno-objc-arc","-c",str(ROOT/"tests/image_runtime_autorelease_fixture.m"),"-o",str(helper)],check=True)
        flags=[compiler,"clang","-fobjc-arc","-fblocks","-Wall","-Wextra","-Werror=format","-Werror=implicit-function-declaration","-DAXS_CACHEKEEPER_IMAGE_TESTING=1",'-DAXS_CACHEKEEPER_PACKAGE_VERSION="0.0.0-0.0"',"-I"+str(ROOT/"tests/image_runtime_context_platform"),"-I"+str(ROOT),"-I"+str(ROOT/"tests"),"-framework","Foundation"]
        sources=[str(ROOT/p) for p in ("tests/image_runtime_probe_tests.m","AxsCacheKeeperQQImageSource.m","AxsCacheKeeperCleanupRules.m","AxsCacheKeeperOperationInfo.m","AxsCacheKeeperImageCoordinator.m")]+[str(helper)]
        previous=run(["git","show","ef038530938d5ab31fad013ad231a849f31129a4:AxsCacheKeeperImageCacheRuntime.m"],15,cwd=ROOT,capture_output=True,check=True).stdout
        if hashlib.sha256(previous).hexdigest()!="e6cfbf468f4d978bc4eca488ee054cfd0396efb99475db607e623ae86b898d57":raise RuntimeError("unexpected queued policy baseline")
        old_source=folder/"QueuedRuntime.m";old_source.write_bytes(previous)
        old_flags=['-DAXS_CACHEKEEPER_PROBE_RUNTIME_INCLUDE="'+str(old_source)+'"','-DAXS_CACHEKEEPER_OLD_IMAGE_RUNTIME=1']
        baseline=folder/"receipt-baseline";baseline.mkdir()
        # 旧引擎不具备新通知接口。使用引入接口前的配套 Runtime，保留原阻塞断言。
        (baseline/"AxsCacheKeeperImageCache.h").write_bytes(run(["git","show","ef038530938d5ab31fad013ad231a849f31129a4:AxsCacheKeeperImageCache.h"],15,cwd=ROOT,capture_output=True,check=True).stdout)
        old=run(["git","show",RECEIPT_BASELINE+":AxsCacheKeeperImageCache.m"],15,cwd=ROOT,capture_output=True,check=True).stdout
        if hashlib.sha256(old).hexdigest()!=RECEIPT_SOURCE_SHA256:raise RuntimeError("unexpected receipt IO baseline source")
        (baseline/"AxsCacheKeeperImageCache.m").write_bytes(old)
        receipt_red=folder/"receipt-io-red"
        run(flags[:2]+["-I"+str(baseline)]+flags[2:]+old_flags+sources+["-o",str(receipt_red)],check=True)
        home=folder/"receipt-io-red-home";home.mkdir()
        result=run([str(receipt_red),"receipt-io",str(home)],20,capture_output=True,text=True)
        expected="FAIL: image-runtime-source: foreground and receipt access never wait for receipt IO"
        if result.returncode!=1 or result.stdout.strip() or re.findall(r"^FAIL:.*$",result.stderr,re.MULTILINE)!=[expected]:raise RuntimeError("incorrect receipt IO baseline RED\n"+result.stdout+result.stderr)
        print("PASS: image-runtime-probe fixed 228.1 receipt IO foreground blocking RED")
        coordinator=(ROOT/"AxsCacheKeeperImageCoordinator.m").read_text(encoding="utf-8")
        published='_publishedReceipt && ![_publishedReceipt[@"pending"] unsignedIntegerValue]'
        if coordinator.count(published)!=1:raise RuntimeError("ambiguous completed publication decision boundary")
        future=coordinator.replace(published,'_cache.receipt && ![_cache.receipt[@"pending"] unsignedIntegerValue]')
        terminal_source=folder/"ImageCoordinator-terminal-red.m";terminal_source.write_text(future,encoding="utf-8")
        terminal_sources=[str(terminal_source) if Path(source).name=="AxsCacheKeeperImageCoordinator.m" else source for source in sources]
        terminal_red=folder/"image-terminal-red";run(flags+terminal_sources+["-o",str(terminal_red)],check=True)
        home=folder/"receipt-terminal-red-home";home.mkdir()
        result=run([str(terminal_red),"receipt-terminal",str(home)],20,capture_output=True,text=True)
        expected="FAIL: image-runtime-source: background task survives older notices until terminal receipt publication finishes"
        if result.returncode!=1 or result.stdout.strip() or re.findall(r"^FAIL:.*$",result.stderr,re.MULTILINE)!=[expected]:raise RuntimeError("incorrect terminal publication RED\n"+result.stdout+result.stderr)
        print("PASS: image-runtime-probe exact unfinished terminal publication RED")
        queued=folder/"queued-runtime-red"
        run(flags+old_flags+sources+["-o",str(queued)],check=True)
        for scenario in ("restore-off","restore-clean","commit-off"):
            home=folder/(scenario+"-red");home.mkdir()
            result=run([str(queued),scenario,str(home)],20,capture_output=True,text=True)
            reason=("disable withdraws cleanup before returning from the notification" if scenario=="commit-off" else
                    "same disk restores nonempty writes before policy IO resumes")
            if result.returncode!=1 or result.stdout.strip() or re.findall(r"^FAIL:.*$",result.stderr,re.MULTILINE)!=["FAIL: image-runtime-source: "+reason]:
                raise RuntimeError("incorrect queued Runtime RED "+scenario+"\n"+result.stdout+result.stderr)
            print("PASS: image-runtime-probe queued Runtime RED "+scenario)
        # 每个回退实验只改变对应决定。旧读覆盖、过期连带撤销及漏计均须命中指定断言。
        current=(ROOT/"AxsCacheKeeperImageCache.m").read_text(encoding="utf-8")
        regressions=(
            ("foreground-off", "if (!explicitOff) [self axs_cachekeeper_release_writers:0];", "(void)explicitOff;[self axs_cachekeeper_release_writers:0];", "foreground preserves the first disabled write on the original owner"),
            ("writer-publication", "if (schedule) [engine axs_cachekeeper_schedule_writer_publication];", "(void)schedule;", "foreground writers publish without manual refresh"),
            ("interrupted-reopen", "if (axs_cachekeeper_app_enabled(self.pendingState)) [self axs_cachekeeper_adopt_installation:nil skippedWhileDisabled:NO];", "(void)previous;", "unadopted policy cannot bridge two recovery phases"),
            ("interrupted-off", "if (!scope[@\"enabled\"]) [self axs_cachekeeper_adopt_installation:nil skippedWhileDisabled:NO];", "(void)scope;", "access interruption breaks continuity even when preparation only sees off"),
            ("unknown-entry", "if ((previous || self.context) && axs_cachekeeper_same_image_policy(previous,state)) return NO;", "if (previous && !axs_cachekeeper_app_enabled(previous) && !enabled) return NO;", "missing policy never inherits disabled evidence"),
            ("read-repeat", "self.writeRevision++;", "", "duplicate notification supersedes a different in-flight sample"),
            ("read-expiry", "self.backgroundExpiry++;", "self.backgroundExpiry++;self.generation++;", "cleanup expiration does not discard a validated write policy"),
            ("restore-off", "disabled ? [self axs_cachekeeper_begin_write_epoch:state] : 0", "disabled ? 0 : 0", "immediate disabled write retains exact owner and unverified installation status"),
            ("read-background", "if (obsolete || ![self axs_cachekeeper_refresh_event:event]) {", "if (obsolete || (![self axs_cachekeeper_refresh_event:event] && NO)) {", "obsolete background refresh cannot schedule old eligible owners"),
            ("binding-epoch-race", "[decisions addObject:decision];", "[decisions addObject:decision];@synchronized(binding) {binding.restricted=NO;binding.writeEpoch=0;}", "first owner stays blocked while second owner is checked"),
            ("writer-epoch-race", "if (retryIdentity) continue;", "if (retryIdentity) valid=NO;", "in-flight write stays blocked across restricting epochs"),
        )
        for scenario,anchor,replacement,reason in regressions:
            if current.count(anchor)!=1:raise RuntimeError("ambiguous image policy decision: "+scenario)
            target=folder/("rollback-"+scenario);target.mkdir()
            (target/"AxsCacheKeeperImageCache.m").write_text(current.replace(anchor,replacement),encoding="utf-8")
            rollback=target/"probe"
            run(flags[:2]+["-I"+str(target)]+flags[2:]+sources+["-o",str(rollback)],check=True)
            home=target/"home";home.mkdir()
            result=run([str(rollback),scenario,str(home)],20,capture_output=True,text=True)
            if result.returncode!=1 or result.stdout.strip() or re.findall(r"^FAIL:.*$",result.stderr,re.MULTILINE)!=["FAIL: image-runtime-source: "+reason]:
                raise RuntimeError("incorrect policy regression RED "+scenario+"\n"+result.stdout+result.stderr)
            print("PASS: image-runtime-probe exact policy RED "+scenario)
        binary=folder/"image-probes";run(flags+sources+["-o",str(binary)],check=True)
        for scenario in ("writer-publication","receipt-io","receipt-order","receipt-terminal","same","changed","access","installation","delayed","rapid","late-provider","legacy-request","initial-background",
                         "foreground-off","foreground-pending-off","restore-off","restore-clean","restore-rapid","restore-clean-rapid","restore-repeat-off","receipt-terminal-off",
                         "read-off","read-clean","read-repeat","read-expiry","read-background",
                         "interrupted-off","interrupted-reopen","interrupted-clean","unknown-entry","unknown-switch","unknown-access","unknown-corrupt","binding-epoch-race","writer-epoch-race",
                         "commit-off","commit-clean","commit-directory","commit-webkit"):
            home=folder/scenario;home.mkdir();result=run([str(binary),scenario,str(home)],20,capture_output=True,text=True)
            if result.returncode or result.stdout.strip()!=f"PASS: image-runtime-probe {scenario}":raise RuntimeError(result.stdout+result.stderr)
            print(result.stdout,end="")
        old_runtime=run(["git","show","060d27747bda3c540217a6ec86ea5534d4a8409d:AxsCacheKeeperImageCacheRuntime.m"],15,cwd=ROOT,capture_output=True,check=True).stdout
        if hashlib.sha256(old_runtime).hexdigest()!='ad26b8957570d07e468c87f2132b9699a4f8d5585bcb5d008fecd269df84d2ec':raise RuntimeError("unexpected legacy overlay baseline")
        old_header=run(["git","show","060d27747bda3c540217a6ec86ea5534d4a8409d:AxsCacheKeeperImageCollection.h"],15,cwd=ROOT,capture_output=True,check=True).stdout
        legacy_source=folder/"LegacyRuntime.m";legacy_source.write_bytes(old_runtime)
        (folder/"AxsCacheKeeperImageCollection.h").write_bytes(old_header)
        legacy=folder/"legacy-request-red"
        run(flags+['-DAXS_CACHEKEEPER_PROBE_RUNTIME_INCLUDE="'+str(legacy_source)+'"','-DAXS_CACHEKEEPER_OLD_IMAGE_RUNTIME=1']+sources+["-o",str(legacy)],check=True)
        home=folder/"legacy-request-red-home";home.mkdir();result=run([str(legacy),"legacy-request",str(home)],20,capture_output=True,text=True)
        expected="FAIL: image-runtime-source: legacy collection request never overrides ordinary user policy"
        if result.returncode!=1 or result.stdout.strip() or re.findall(r"^FAIL:.*$",result.stderr,re.MULTILINE)!=[expected]:raise RuntimeError("incorrect legacy overlay RED\n"+result.stdout+result.stderr)
        print("PASS: image-runtime-probe fixed 230.1 legacy overlay RED")
        home=folder/"initial-background-red-home";home.mkdir();result=run([str(legacy),"initial-background",str(home)],20,capture_output=True,text=True)
        expected="FAIL: image-runtime-source: initial background state triggers ordinary cleanup without another notification"
        if result.returncode!=1 or result.stdout.strip() or re.findall(r"^FAIL:.*$",result.stderr,re.MULTILINE)!=[expected]:raise RuntimeError("incorrect initial background RED\n"+result.stdout+result.stderr)
        print("PASS: image-runtime-probe fixed 230.1 missed initial background RED")
        runtime=(ROOT/"AxsCacheKeeperImageCacheRuntime.m").read_text(encoding="utf-8")
        anchors=("if (policy<=axs_cachekeeper_image_notified_policy) return;","if (applied) return;")
        for anchor in anchors:
            if runtime.count(anchor)!=1:raise RuntimeError("ambiguous image repeated-probe RED boundary")
            runtime=runtime.replace(anchor,anchor.replace("if (","if (NO && ",1))
        red_source=folder/"ImageRuntime-probe-red.m";red_source.write_text(runtime,encoding="utf-8")
        red=folder/"image-probes-red"
        run(flags+['-DAXS_CACHEKEEPER_PROBE_RUNTIME_INCLUDE="'+str(red_source)+'"']+sources+["-o",str(red)],check=True)
        home=folder/"same-red";home.mkdir();result=run([str(red),"same",str(home)],20,capture_output=True,text=True)
        expected="FAIL: image-runtime-source: identical Runtime probe preserves in-flight generation event and UIKit task"
        if result.returncode!=1 or result.stdout.strip() or re.findall(r"^FAIL:.*$",result.stderr,re.MULTILINE)!=[expected]:raise RuntimeError("incorrect image probe behavioral RED\n"+result.stdout+result.stderr)
        print("PASS: image-runtime-probe exact repeated-probe RED")
    return 0
if __name__=="__main__":raise SystemExit(main())
