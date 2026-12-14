"""Real macOS Foundation/POSIX orchestration; protocol children are not iOS Hook evidence."""
from pathlib import Path
import argparse
import datetime
import hashlib
import json
import os
import plistlib
import re
import select
import shutil
import subprocess
import sys
import tempfile
import time
import uuid


def preparing_disconnect(green, base):
    """Close the real notification pipe while preparation is held at a barrier."""
    base.mkdir()
    (base / 'reports').mkdir()
    (base / 'plugin').mkdir()
    reader, writer = os.pipe()
    release_reader, release_writer = os.pipe()
    child = None
    try:
        child = subprocess.Popen([str(green), 'preparing-disconnect', str(base), str(writer), str(release_reader)],
                                 pass_fds=(writer, release_reader))
        os.close(writer)
        writer = None
        os.close(release_reader)
        release_reader = None
        pending = bytearray()
        deadline = time.monotonic() + 12
        while b'\n' not in pending:
            remaining = deadline - time.monotonic()
            assert remaining > 0 and select.select([reader], [], [], remaining)[0], 'preparing handshake timed out'
            data = os.read(reader, 4096)
            assert data, 'collector closed before preparing'
            pending.extend(data)
        notice = json.loads(pending.partition(b'\n')[0])
        report = Path(notice['report'])
        persisted = json.loads(report.read_bytes())
        assert notice['state'] == 'preparing' and persisted['phase'] == 'verifying'
        assert persisted['state'] == 'running' and 'processWindow' not in persisted
        os.close(reader)
        reader = None
        assert os.write(release_writer, b'R') == 1
        os.close(release_writer)
        release_writer = None
        assert child.wait(timeout=18) == 2, 'disconnect must not signal or exit23 the durable collector'
        final = json.loads(report.read_bytes())
        assert final['phase'] == 'finished' and final['state'] == 'partial', final
        assert final['networkVerification']['reason'] == 'controlledVerificationFailure'
        assert final['functionalAcceptanceAllowed'] is False
        assert final['savedBefore'] and final['savedAfter'] and final['faultsAfter'] and final['capacity']
        assert Path(notice['completionMarker']).is_file(), final
        print('PASS: reader disconnect between preparing and started retains terminal partial report and completion marker')
    finally:
        for descriptor in (reader, writer, release_reader, release_writer):
            if descriptor is not None:
                os.close(descriptor)
        if child is not None and child.poll() is None:
            child.kill()
            child.wait(timeout=5)


def observe_candidate(green, base, detach):
    """Actual short-named host process, sampler, saved report and handshake pipe."""
    base.mkdir()
    (base / 'reports').mkdir()
    plugin = base / 'plugin'
    status = plugin / 'Status'
    status.mkdir(parents=True)
    mi,qq = 'com.xiaomi.mihome','com.tencent.mqq'

    def save(file, value):
        temporary = file.with_suffix('.pending')
        temporary.write_bytes(plistlib.dumps(value, fmt=plistlib.FMT_BINARY))
        temporary.replace(file)

    config = plugin / 'appEnabled.plist'
    save(config, {mi: {'enabled': False},qq:{'enabled':False}})
    name = 'ck' + uuid.uuid4().hex[:9]
    host_binary = base / name
    # 只需自有可执行副本，不能复制 macOS 系统文件的受保护 flags。
    shutil.copy('/bin/sleep', host_binary)
    host = subprocess.Popen([str(host_binary), '40'])
    qq_binary=base/(name+'q');shutil.copy('/bin/sleep',qq_binary)
    qq_host=subprocess.Popen([str(qq_binary),'40'])
    reader, writer = os.pipe()
    child = None
    pending = bytearray()

    def message(timeout):
        deadline = time.monotonic() + timeout
        while b'\n' not in pending:
            remaining = deadline - time.monotonic()
            assert remaining > 0 and select.select([reader], [], [], remaining)[0], 'reader timed out'
            chunk = os.read(reader, 4096)
            assert chunk, 'worker closed handshake before the expected message'
            pending.extend(chunk)
        line, _, tail = pending.partition(b'\n')
        pending[:] = tail
        return json.loads(line)

    try:
        child = subprocess.Popen([str(green), 'observe-candidate', str(base), str(writer), name], pass_fds=(writer,))
        os.close(writer)
        writer = None
        assert message(12)['state'] == 'preparing'
        started = message(12)
        assert started['state'] == 'started' and started['readyTargets'] == [] and started['observationTargets'] == [mi,qq], started
        report = Path(started['report'])
        initial = json.loads(report.read_bytes())
        assert initial['phase'] == 'observing' and initial['targetReadiness']['readyTargets'] == [], initial
        if detach:
            os.close(reader)
            reader = None
        first_observed = time.time()
        runtime = {'schemaVersion': 1, 'packageVersion': '0.7.2-252.1', 'firstObserved': first_observed}
        now = time.time()
        save(status / (mi + '.host.plist'), dict(schemaVersion=1, source='hostAutomatic', transportTrust='unauthenticated',
             updated=now, runtimeInfo=runtime, existingContainerGatePassed=True, authorizationAttempted=True,
             sharedAccessGranted=True, authorizationCode=0, configurationReadScope='appEnabled', configurationReadState='readable',
             previousPublishState='notAttempted', previousPublishErrorCode=0))
        image_data = dict(schemaVersion=1, sdk='SDWebImage', state='ready', reason='none',
             runtimeInfo=runtime, installationCheck={'state': 'verified', 'errorCode': 0}, observed=1, eligible=1,
             restricted=1, writesBlocked=0, queued=0, submitted=0, apiCompleted=0, skipped=0, pending=0,
             updated=datetime.datetime.fromtimestamp(now, datetime.timezone.utc).replace(tzinfo=None), bytesState='notMeasured')
        zero=dict(attempts=0,allowed=0,blocked=0,nonemptyAttempts=0,nonemptyAllowed=0,nonemptyBlocked=0,emptyAttempts=0,emptyAllowed=0,emptyBlocked=0,overflow=False)
        epoch=dict(epoch=1,configuration=1,installation=1,enabled=True,mode='prevent',identityState='verified',data=zero,extended=zero)
        image_data['writeObservation']=dict(schemaVersion=3,scope='boundWriterDecisions',attemptBasis='dataAndKeyNonNil',allowedMeaning='originalCallForwarded',payloadBasis='lengthAtHookEntry',unclassifiedMeaning='totalMinusEmptyAndNonempty',diskPersistence='notMeasured',lastEpoch=1,droppedEpochs=0,truncated=False,overflow=False,epochs=[epoch],unattributed=dict(data=zero,extended=zero))
        image_data['ownerWriteEvidence']=dict(schemaVersion=1,scope='singleImageCacheEngine',epochs=[dict(epoch=1,owners=[],omitted=False)])
        save(status / (mi + '.imagecache.plist'), image_data)
        save(config, {mi: {'enabled': True, 'mode': 'prevent'},qq:{'enabled':False}})
        if not detach:
            ready = message(12)
            assert ready['state'] == 'targetReady' and ready['phase'] == 'observing' and ready['readyTargets'] == [mi], ready
            during = json.loads(report.read_bytes())
            assert during['phase'] == 'observing' and during['targetReadinessLatest']['readyTargets'] == [mi], during
            host_data=plistlib.loads((status/(mi+'.host.plist')).read_bytes())
            image_data=plistlib.loads((status/(mi+'.imagecache.plist')).read_bytes())
            image_data['discoveryCheck']=dict(schemaVersion=1,classMask=1,methodIndex=0,stage='complete',imageKind='main',source='qqImageFingerprint',failure='none')
            save(status/(qq+'.host.plist'),host_data);save(status/(qq+'.imagecache.plist'),image_data)
            save(config,{mi:{'enabled':True,'mode':'prevent'},qq:{'enabled':True,'mode':'prevent'}})
            promoted=message(12)
            assert promoted['state']=='targetReady' and promoted['readyTargets']==[mi,qq],promoted
            image_data['discoveryCheck']['source']='testPinned'
            save(status/(qq+'.imagecache.plist'),image_data)
            revoked=message(12)
            assert revoked['readyTargets']==[mi] and all(x['bundle']!=qq for x in revoked['readyCapabilities']),revoked
            closed=message(12)
            assert closed['state']=='windowClosed' and closed['functionalAcceptanceAllowed'] is False,closed
        assert child.wait(timeout=35) == 2
        final = json.loads(report.read_bytes())
        assert final['phase'] == 'finished' and final['functionalAcceptanceAllowed'] is False
        assert final['targetReadiness']['readyTargets'] == [] and final['targetReadinessAtEnd']['readyTargets'] == [mi]
        assert 0 < final['targetFirstReadyElapsed'] < 24 and Path(started['completionMarker']).is_file(), final
    finally:
        if reader is not None:
            os.close(reader)
        if writer is not None:
            os.close(writer)
        for process in (child, host,qq_host):
            if process is not None and process.poll() is None:
                process.kill()
                process.wait(timeout=5)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--project-root', type=Path)
    args = parser.parse_args()
    source = Path(__file__).resolve().parents[1]
    root = (args.project_root or source).resolve()
    if sys.platform != 'darwin' or not shutil.which('xcrun'):
        print('UNAVAILABLE: verification session requires macOS Foundation and xcrun; no behavior ran.')
        return 2
    (root / 'tmp').mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(prefix='verification-session-', dir=root / 'tmp') as workspace:
        output = Path(workspace)
        flags = ['xcrun', 'clang', '@' + str(source / 'CacheKeeperARCFlags.rsp'), '-fblocks', '-Wall', '-Wextra',
                 '-Werror=format', '-Werror=implicit-function-declaration',
                 '-DAXS_CACHEKEEPER_HOST_CLIENT_ONLY=1', '-DAXS_CACHEKEEPER_HOST_SERVER_ONLY=1',
                 '-I' + str(root), '-I' + str(root / 'tests'), '-I' + str(root / 'tests/include'),
                 '-I' + str(source / 'tools/diagnose'), '-I' + str(source / 'tools/verify'),
                 '-framework', 'Foundation']
        collector = source / 'tools/diagnose/AxsCacheKeeperStandaloneDiagnostics.m'
        session = source / 'tools/verify/AxsCacheKeeperVerificationSession.m'
        fixture = source / 'tests/verification_session_tests.m'
        dependencies = [root / name for name in (
            'AxsCacheKeeperCapacityService.m', 'AxsCacheKeeperCapacity.m', 'AxsCacheKeeperScanTask.m',
            'AxsCacheKeeperDirectories.m', 'AxsCacheKeeperInstallation.m', 'AxsCacheKeeperHostEvidence.m',
            'AxsCacheKeeperOperationInfo.m', 'AxsCacheKeeperReceipts.m')]
        baseline = subprocess.run(['git', 'show', 'b25062830c198b3504a5da1a771107f1abddd411:tools/diagnose/AxsCacheKeeperStandaloneDiagnostics.m'],
                                  cwd=root, capture_output=True, check=True, timeout=15).stdout
        assert hashlib.sha256(baseline).hexdigest() == 'a6d2e91583d115c99cace959823c05c6eb92a374e9d699fc346b3531b54603c1'
        old = output / 'collector-before.m'
        old.write_bytes(baseline)
        red = output / 'session-red'
        subprocess.run(flags + ['-DAXS_CACHEKEEPER_SESSION_BASELINE=1', str(fixture), str(old), str(session)] +
                       list(map(str, dependencies)) + ['-o', str(red)], check=True, timeout=60)
        home = output / 'red-home'
        home.mkdir()
        result = subprocess.run([str(red), 'collection', str(home)], text=True, capture_output=True, timeout=60)
        assert result.returncode == 1 and not result.stdout.strip() and re.findall(r'^FAIL:.*$', result.stderr, re.MULTILINE) == [
            'FAIL: verification-session: verification preparation runs before observation'], result.stdout + result.stderr
        print('PASS: fixed 252.1 missing verification preparation RED')
        before_readiness = subprocess.run(
            ['git', 'show', '207b11820140e170f1380e7ba31b52ab0f014db7:tools/diagnose/AxsCacheKeeperStandaloneDiagnostics.m'],
            cwd=root, capture_output=True, check=True, timeout=15).stdout
        old.write_bytes(before_readiness)
        subprocess.run(flags + ['-DAXS_CACHEKEEPER_TARGET_READINESS_BASELINE=1', str(fixture), str(old), str(session)] +
                       list(map(str, dependencies)) + ['-o', str(red)], check=True, timeout=60)
        readiness_home = output / 'target-readiness-red'
        readiness_home.mkdir()
        result = subprocess.run([str(red), 'collection', str(readiness_home)], text=True, capture_output=True, timeout=60)
        assert result.returncode == 1 and not result.stdout.strip() and re.findall(r'^FAIL:.*$', result.stderr, re.MULTILINE) == [
            'FAIL: verification-session: self-test alone never invites target operations'], result.stdout + result.stderr
        print('PASS: fixed 254.1 missing per-target admission RED')
        old_session = output / 'session-before.m'
        old_session_bytes = subprocess.run(
            ['git', 'show', 'feb630ddc5e8c40bb8e0bbef3eb923fefad25536:tools/verify/AxsCacheKeeperVerificationSession.m'],
            cwd=root, capture_output=True, check=True, timeout=15).stdout
        assert hashlib.sha256(old_session_bytes).hexdigest() == '34d72cdfbb10e7075d144c98fb11238d63e61bc84ef363f5f55d907b0d0a201c'
        old_session.write_bytes(old_session_bytes)
        subprocess.run(flags + [str(fixture), str(collector), str(old_session)] +
                       list(map(str, dependencies)) + ['-o', str(red)], check=True, timeout=60)
        failure_home = output / 'failure-diagnostic-red'
        failure_home.mkdir(mode=0o700)
        result = subprocess.run([str(red), 'failure-diagnostic', str(failure_home)],
                                text=True, capture_output=True, timeout=60)
        assert result.returncode == 1 and not result.stdout.strip() and re.findall(r'^FAIL:.*$', result.stderr, re.MULTILINE) == [
            'FAIL: verification-session: early child failure retains a bounded structured diagnostic without a result file'], result.stdout + result.stderr
        print('PASS: fixed 272.1 lost early-child failure diagnostic RED')
        old_collector = subprocess.run(
            ['git', 'show', 'feb630ddc5e8c40bb8e0bbef3eb923fefad25536:tools/diagnose/AxsCacheKeeperStandaloneDiagnostics.m'],
            cwd=root, capture_output=True, check=True, timeout=15).stdout
        assert hashlib.sha256(old_collector).hexdigest() == '40078358f496acf9c17da5b511d7754697c0d6810ea623c8d120dfadaada78fb'
        old.write_bytes(old_collector)
        subprocess.run(flags + ['-DAXS_CACHEKEEPER_DIAGNOSE_VERSION="0.7.2-252.1"', str(fixture), str(old), str(session)] +
                       list(map(str, dependencies)) + ['-o', str(red)], check=True, timeout=60)
        blocker_home = output / 'target-blockers-red'
        blocker_home.mkdir(mode=0o700)
        result = subprocess.run([str(red), 'target-readiness', str(blocker_home)],
                                text=True, capture_output=True, timeout=60)
        assert result.returncode == 1 and not result.stdout.strip() and re.findall(r'^FAIL:.*$', result.stderr, re.MULTILINE) == [
            'FAIL: verification-session: self-test failure preserves independent target identity blockers'], result.stdout + result.stderr
        print('PASS: fixed 272.1 self-test masking target blockers RED')
        before_owner = subprocess.run(
            ['git', 'show', '4321b879640595c2a247c6dae07dee5d1b1a873c:tools/diagnose/AxsCacheKeeperStandaloneDiagnostics.m'],
            cwd=root, capture_output=True, check=True, timeout=15).stdout
        assert hashlib.sha256(before_owner).hexdigest() == 'c3bcac8e74189144b8f48523edbbb2d87f1c65ea84ba9cd0f49d3cd6e28ff1ab'
        old.write_bytes(before_owner)
        subprocess.run(flags + [str(fixture), str(old), str(session)] + list(map(str, dependencies)) +
                       ['-o', str(red)], check=True, timeout=60)
        owner_home = output / 'owner-readiness-red'
        owner_home.mkdir(mode=0o700)
        result = subprocess.run([str(red), 'current-readiness', str(owner_home)], text=True, capture_output=True, timeout=60)
        assert result.returncode == 1 and not result.stdout.strip() and re.findall(r'^FAIL:.*$', result.stderr, re.MULTILINE) == [
            'FAIL: verification-session: Baidu requires current matching source evidence'], result.stdout + result.stderr
        print('PASS: fixed 289.1 historical Baidu source readiness RED')
        # Mutate only a temporary copy; prove the surrounding production bytes stay intact.
        session_bytes = session.read_bytes()
        session_text = session_bytes.decode('utf-8').replace('\r\n', '\n')
        accepted_reason = 'fixture-root-owner-or-mode'
        assert accepted_reason in session_text, 'fixed reason fixture must exercise a production-accepted token'
        permissive = session_text.replace(accepted_reason, 'AuthorizationToken_ABC123', 1)
        assert permissive != session_text, 'RED mutation must replace one fixed reason only'
        old_session.write_text(permissive, encoding='utf-8', newline='\n')
        assert session.read_bytes() == session_bytes, 'RED must never rewrite the working source'
        subprocess.run(flags + [str(fixture), str(collector), str(old_session)] +
                       list(map(str, dependencies)) + ['-o', str(red)], check=True, timeout=60)
        token_home = output / 'failure-diagnostic-token-red'
        token_home.mkdir(mode=0o700)
        result = subprocess.run([str(red), 'failure-diagnostic-token', str(token_home)],
                                text=True, capture_output=True, timeout=60)
        assert result.returncode == 1 and not result.stdout.strip() and re.findall(r'^FAIL:.*$', result.stderr, re.MULTILINE) == [
            'FAIL: verification-session: early child failure retains a bounded structured diagnostic without a result file'], result.stdout + result.stderr
        print('PASS: permissive ASCII reason exports unknown token RED')
        assert session.read_bytes() == session_bytes, 'RED changed the working source'
        green = output / 'session-tests'
        subprocess.run(flags + ['-DAXS_CACHEKEEPER_DIAGNOSE_VERSION="0.7.2-252.1"'] +
                       list(map(str, [fixture, collector, session] + dependencies)) + ['-o', str(green)],
                       check=True, timeout=60)
        for scenario in ('protocol', 'failure-diagnostic', 'current-readiness', 'collection', 'collection-failed', 'initial-disconnect'):
            home = output / scenario
            home.mkdir(mode=0o700)
            subprocess.run([str(green), scenario, str(home)], check=True, timeout=60)
        for detach in (False, True):
            observe_candidate(green, output / ('promotion-detached' if detach else 'promotion'), detach)
        preparing_disconnect(green, output / 'preparing-detached')
        cli = output / 'ckdiagnose'
        cli_identity = ['-DAXS_CACHEKEEPER_DIAGNOSE_SOURCE="' + 'a' * 40 + '"',
                        '-DAXS_CACHEKEEPER_DIAGNOSE_VERSION="test"']
        subprocess.run(flags + cli_identity + list(map(str, [source / 'tools/diagnose/main.m', collector, session] + dependencies)) +
                       ['-o', str(cli)], check=True, timeout=60)
        reports = output / 'cli-reports'
        reports.mkdir(mode=0o700)
        launched = subprocess.run([str(cli), '--background', '--duration', '1', '--output', str(reports),
                                   '--verify-tool', str(output / 'absent-verifier')],
                                  capture_output=True, text=True, timeout=20)
        messages = [json.loads(line) for line in launched.stdout.splitlines()]
        assert launched.returncode == 0 and [row['state'] for row in messages] == ['preparing', 'started'], launched.stderr
        assert messages[1]['phase'] == 'observing', messages[1]
        assert messages[1]['functionalAcceptanceAllowed'] is False, messages[1]
        assert messages[1]['readyTargets'] == [], messages[1]
        assert '可以开始操作' not in launched.stderr and '请勿做功能验收' in launched.stderr
        report = Path(messages[1]['report'])
        marker = Path(messages[1]['completionMarker'])
        assert marker == report.with_name('完成.txt')
        assert '后台观察 1 秒' in launched.stderr and '容量统计最多 30 分钟' in launched.stderr, launched.stderr
        assert f'{reports.name}/{report.parent.name}/完成.txt' in launched.stderr and '同目录的 report.json' in launched.stderr
        assert '无需重复运行' in launched.stderr and '采集已完成' not in launched.stderr
        current = json.loads(report.read_text())
        assert current['phase'] == 'observing' and current['processWindow']['samples'], current
        deadline = time.monotonic() + 20
        while (current['state'] == 'running' or not marker.is_file()) and time.monotonic() < deadline:
            time.sleep(.1)
            current = json.loads(report.read_text())
        assert current['state'] == 'partial' and current['phase'] == 'finished', current
        assert marker.is_file() and 'partial' in marker.read_text(encoding='utf-8')
        assert current['networkVerification']['state'] == 'failed', current
        assert current['functionalAcceptanceAllowed'] is False, current
        assert current['stateTimeline']['collectionActiveThroughCapacity'] is True, current['stateTimeline']
        assert current['networkVerification']['reason'] == 'toolUnavailable', current['networkVerification']
        assert current['targetReadiness']['readyTargets'] == messages[1]['readyTargets']
        assert current['targetReadinessAtEnd']['readyTargets'] == []
        assert '观察已结束' in current['acceptanceInstruction'] and '可以开始操作' not in current['acceptanceInstruction']
        assert current['savedBefore'] and current['faultsAfter'] and current['capacity']
        print('PASS: detached verification failure emits preparing then persisted observing and completes read-only report')
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
