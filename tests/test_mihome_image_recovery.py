"""Offline decisions from a single manufactured, bounded Mi Home session."""
import copy
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

from scripts.mihome_image_recovery import analyze, analyze_qq
from scripts import mihome_image_recovery as recovery
from scripts.device_collection_phase_report import _phone_summary


MI = "com.xiaomi.mihome"
VERSION = "0.7.2-252.1"
START = 1000


def counts(blocked=0, forwarded=0):
    return dict(attempts=blocked + forwarded, allowed=forwarded, blocked=blocked, overflow=False,
                nonemptyAttempts=blocked + forwarded, nonemptyAllowed=forwarded, nonemptyBlocked=blocked,
                emptyAttempts=0, emptyAllowed=0, emptyBlocked=0)


def policy(epoch, enabled):
    return dict(epoch=epoch, enabled=enabled, mode="prevent", configuration=100 + epoch, installation=47,
                identityState="verified" if enabled else "notRevalidated")


def image(elapsed, epochs, *, initial=False):
    writer_epochs, owner_epochs, policies = [], [], []
    for epoch, enabled, owner, blocked, forwarded in epochs:
        rule = policy(epoch, enabled)
        policies.append(rule)
        writer_epochs.append(dict(rule, data=counts(blocked, forwarded), extended=counts()))
        owners = [dict(owner=owner, dataBlocked=blocked, dataForwarded=forwarded, extendedBlocked=0,
                       extendedForwarded=0)] if blocked or forwarded else []
        owner_epochs.append(dict(epoch=epoch, owners=owners, omitted=False))
    writer = dict(schemaVersion=3, scope="boundWriterDecisions", attemptBasis="dataAndKeyNonNil",
                  allowedMeaning="originalCallForwarded", payloadBasis="lengthAtHookEntry",
                  unclassifiedMeaning="totalMinusEmptyAndNonempty", diskPersistence="notMeasured",
                  lastEpoch=epochs[-1][0], droppedEpochs=0, truncated=False, overflow=False, epochs=writer_epochs,
                  unattributed=dict(data=counts(), extended=counts()))
    updated = START + elapsed - 0.1
    data = dict(sdk="SDWebImage", runtimeInfo=dict(schemaVersion=1, packageVersion=VERSION, firstObserved=958),
                updated=updated, state="ready", reason="none", installationCheck=dict(state="verified", errorCode=0),
                eligible=1, observed=1, writeObservation=writer, ownerEpochPolicies=policies,
                ownerWriteEvidence=dict(schemaVersion=1, scope="singleImageCacheEngine", epochs=owner_epochs))
    return dict(bundle=MI, component="image", elapsed=elapsed, observedAt=START + elapsed, sourceUpdated=updated,
                observation="initialSavedObservation" if initial else "publishedChangeObserved", state="available",
                producerBoundary="unknown" if initial else "sameSavedProducer", processAliasesScope="thisSampleOnly",
                data=data)


def report():
    initial = image(1, [(1, True, 7, 2, 0)], initial=True)
    blocked = image(3, [(1, True, 7, 3, 0)])
    disabled = image(5, [(1, True, 7, 3, 0), (2, False, 7, 0, 0)])
    allowed = image(7, [(1, True, 7, 3, 0), (2, False, 7, 0, 1)])
    target = dict(bundle=MI, nameSource="verifiedInstallationMetadata", state="nameMatched", matches=1)
    process = dict(candidateBundles=[MI], association="executableName", bundleIdentityVerified=False,
                   pid=37, startedSeconds=950, startedMicroseconds=0)
    processes = [dict(elapsed=e, observation=dict(state="available", enumerationState="available",
                  records=[dict(process)], targets=[dict(target)])) for e in range(10)]

    def saved(item, at, enabled):
        data = copy.deepcopy(item["data"])
        data["updated"] = min(at - 0.9, data["updated"])
        return dict(state="complete", capturedAt=at, configurationSource="available", apps=[
            dict(bundle=MI, configuration=dict(enabled=enabled, mode="prevent"),
                 image=dict(state="available", data=data))])

    return dict(schemaVersion=2, toolVersion=VERSION, phase="finished", state="partial",
                savedBefore=saved(initial, START - 0.1, True), savedAfter=saved(allowed, START + 9, False),
                capacity=dict(applicationMetadata=[dict(bundle=MI, installationState="verified", version="11.10.201",
                                                        build="11.10.201.367")]),
                processWindow=dict(state="complete", startedAt=START, finishedAt=START + 9, samples=processes),
                stateTimeline=dict(schemaVersion=1, state="complete", droppedSamples=0, readBudgetExceeded=False,
                                   readFailures=0, omittedBundles=0, samples=[initial, blocked, disabled, allowed]))


class MiHomeImageRecoveryTests(unittest.TestCase):
    def test_baidu_fixed_source_and_same_writer_recovery_reaches_phone_summary(self):
        def replace(value):
            if isinstance(value,dict): return {key:replace(item) for key,item in value.items()}
            if isinstance(value,list): return [replace(item) for item in value]
            return 'com.baidu.netdisk' if value==MI else value
        raw=replace(report())
        raw['capacity']['applicationMetadata'][0].update(version='13.37.5',build='13.37.5.10')
        relation=dict(schemaVersion=1,classPresentMask=31,classNameKnownMask=31,classNameEqualsMainMask=31,
            classResolvedMask=0,classLoadedMainMask=0,classUUIDMatchesMainMask=0,
            originalResolvedMask=15,originalBaseIsMainMask=15,originalUUIDMatchesMainMask=15,
            helperResolvedMask=3,helperBaseIsMainMask=3,helperUUIDMatchesMainMask=3,
            initializerUsesSavedOriginal=True,initializerResolved=True,initializerBaseIsMain=True,
            initializerUUIDMatchesMain=True,mainUUIDResolved=True,mainUUIDMatchesContract=True,mainLayoutChecked=True)
        discovery=dict(schemaVersion=2,classMask=15,methodIndex=0,stage='complete',imageKind='main',
            source='imageFingerprint',failure='none',loadedRelation=relation,
            sourceCheck=dict(schemaVersion=1,accepted=True,stage='complete',reason='none',methodIndex=0,helperIndex=0))
        for frame in [x['data'] for x in raw['stateTimeline']['samples']]:
            frame['discoveryCheck']=copy.deepcopy(discovery)
        expected=dict(scope='baiduOrdinaryImageSameOwner',state='observed',
            reason='sameOwnerNonemptyBlockedThenForwarded',diskPersistence='notMeasured')
        self.assertEqual(recovery.analyze_baidu(raw),expected)
        self.assertEqual(_phone_summary(raw,'0'*64,gurd_only=False)['baiduOrdinaryImageRecovery'],expected)
        for fault in ('version','build','source','mask','boolSchema','sourceCheck','loadedRelation','owner','writer','producer'):
            changed=copy.deepcopy(raw);last=changed['stateTimeline']['samples'][-1]['data']
            if fault in ('version','build'):changed['capacity']['applicationMetadata'][0][fault]='unknown'
            elif fault=='source':last['discoveryCheck']['source']='testPinned'
            elif fault=='mask':last['discoveryCheck']['classMask']=1
            elif fault=='boolSchema':last['discoveryCheck']['schemaVersion']=True
            elif fault=='sourceCheck':last['discoveryCheck']['sourceCheck']['accepted']=False
            elif fault=='loadedRelation':last['discoveryCheck']['loadedRelation']['mainUUIDMatchesContract']=False
            elif fault=='owner':last['ownerWriteEvidence']['epochs'][-1]['owners'][0]['owner']=8
            elif fault=='producer':last['runtimeInfo']['firstObserved']=959
            else:
                owner=last['ownerWriteEvidence']['epochs'][-1]['owners'][0]
                owner['extendedForwarded'],owner['dataForwarded']=owner['dataForwarded'],0
                epoch=last['writeObservation']['epochs'][-1]
                epoch['data'],epoch['extended']=epoch['extended'],epoch['data']
            self.assertNotEqual(recovery.analyze_baidu(changed)['state'],'observed',fault)

    def test_qq_requires_reviewed_source_and_same_extended_writer(self):
        raw=report()
        def replace(value):
            if isinstance(value,dict): return {key:replace(item) for key,item in value.items()}
            if isinstance(value,list): return [replace(item) for item in value]
            return 'com.tencent.mqq' if value==MI else value
        raw=replace(raw)
        raw['capacity']['applicationMetadata'][0].update(version='9.3.90',build='9.3.90.610')
        frames=[row['data'] for row in raw['stateTimeline']['samples']]
        frames += [raw[stage]['apps'][0]['image']['data'] for stage in ('savedBefore','savedAfter')]
        for data in frames:
            data['discoveryCheck']=dict(schemaVersion=1,classMask=1,methodIndex=0,stage='complete',imageKind='main',source='qqImageFingerprint',failure='none')
            for epoch in data['writeObservation']['epochs']:
                epoch['data'],epoch['extended']=epoch['extended'],epoch['data']
            for epoch in data['ownerWriteEvidence']['epochs']:
                for owner in epoch['owners']:
                    owner['extendedBlocked'],owner['dataBlocked']=owner['dataBlocked'],0
                    owner['extendedForwarded'],owner['dataForwarded']=owner['dataForwarded'],0
        verdict=analyze_qq(raw)
        self.assertEqual(verdict,dict(scope='qqQMusicImageAsyncSameOwner',state='observed',reason='sameOwnerNonemptyBlockedThenForwarded',diskPersistence='notMeasured'))
        self.assertNotEqual(analyze(raw)['state'],'observed')
        for key,value in [('schemaVersion',True),('classMask',True),('methodIndex',False)]:
            changed=copy.deepcopy(raw);changed['stateTimeline']['samples'][-1]['data']['discoveryCheck'][key]=value
            self.assertNotEqual(analyze_qq(changed)['state'],'observed',key)
        for failure in ('source','version','owner','writer','producer'):
            changed=copy.deepcopy(raw)
            last=changed['stateTimeline']['samples'][-1]['data']
            if failure=='source': last['discoveryCheck']['source']='imageFingerprint'
            elif failure=='version': changed['capacity']['applicationMetadata'][0]['version']='9.3.91'
            elif failure=='owner': last['ownerWriteEvidence']['epochs'][-1]['owners'][0]['owner']=8
            elif failure=='producer': last['runtimeInfo']['firstObserved']=959
            else:
                owner=last['ownerWriteEvidence']['epochs'][-1]['owners'][0]
                owner['dataForwarded'],owner['extendedForwarded']=owner['extendedForwarded'],0
                epoch=last['writeObservation']['epochs'][-1]
                epoch['data'],epoch['extended']=epoch['extended'],epoch['data']
            self.assertNotEqual(analyze_qq(changed)['state'],'observed',failure)
    def test_same_object_nonempty_block_then_forward(self):
        result = analyze(report())
        self.assertEqual(result["state"], "observed", result)
        self.assertEqual(set(result), {"scope", "state", "reason", "diskPersistence"})
        self.assertEqual(result["diskPersistence"], "notMeasured")

    def test_first_published_block_of_a_new_process_counts(self):
        for previous in ("missing", "old"):
            with self.subTest(previous=previous):
                raw = report()
                before = raw["savedBefore"]["apps"][0]
                if previous == "missing":
                    before["image"] = {"state": "missing"}
                else:
                    before["image"]["data"]["runtimeInfo"]["packageVersion"] = "0.7.2-238.1"
                first = image(3, [(1, True, 7, 1, 0)])
                first["producerBoundary"] = "unknown" if previous == "missing" else "changedOrRestarted"
                later = image(7, [(1, True, 7, 1, 0), (2, False, 7, 0, 1)])
                for item in (first, later):
                    item["data"]["runtimeInfo"]["firstObserved"] = START + 1.5
                raw["stateTimeline"]["samples"] = [first, later]
                raw["savedAfter"]["apps"][0]["image"]["data"] = copy.deepcopy(later["data"])
                for sample in raw["processWindow"]["samples"]:
                    observation = sample["observation"]
                    if sample["elapsed"] < 2:
                        observation["records"] = []
                        observation["targets"][0].update(matches=0, state="notObserved")
                    else:
                        observation["records"][0].update(startedSeconds=START + 1, startedMicroseconds=100000)
                self.assertEqual(analyze(raw)["state"], "observed")
                for sample in raw["processWindow"]["samples"][2:]:
                    sample["observation"]["records"][0].update(startedSeconds=START - 10)
                self.assertNotEqual(analyze(raw)["state"], "observed")

    def test_old_producer_truncation_does_not_poison_current_owner_evidence(self):
        raw = report()
        old = raw["savedBefore"]["apps"][0]["image"]["data"]
        old["writeObservation"]["truncated"] = True
        old["writeObservation"]["droppedEpochs"] = 1
        self.assertNotEqual(analyze(raw)["state"], "observed")
        old["runtimeInfo"]["packageVersion"] = "0.7.2-238.1"
        self.assertNotEqual(analyze(raw)["state"], "observed")
        old["runtimeInfo"]["firstObserved"] = 900
        old["updated"] = 945
        self.assertEqual(analyze(raw)["state"], "observed")
        # 旧快照只能丢弃，当前进程仍须在窗口内建立自己的计数基线。
        raw["stateTimeline"]["samples"].pop(0)
        self.assertNotEqual(analyze(raw)["state"], "observed")

    def test_same_version_relaunch_discards_previous_instance_gaps(self):
        raw = report()
        old = raw["savedBefore"]["apps"][0]["image"]["data"]
        old["ownerWriteEvidence"]["epochs"][0]["omitted"] = True
        self.assertNotEqual(analyze(raw)["state"], "observed")
        old["runtimeInfo"]["firstObserved"] = 900
        self.assertNotEqual(analyze(raw)["state"], "observed")
        old["updated"] = 945
        self.assertEqual(analyze(raw)["state"], "observed")
        old["runtimeInfo"]["firstObserved"] = 960
        self.assertNotEqual(analyze(raw)["state"], "observed")

    def test_counter_reset_and_historical_counts_are_not_new_writes(self):
        for count in (2, 1):
            with self.subTest(count=count):
                raw = report()
                raw["stateTimeline"]["samples"][0] = image(1, [(1, True, 7, 3, 0)], initial=True)
                raw["stateTimeline"]["samples"][1] = image(3, [(1, True, 7, count, 0)])
                self.assertNotEqual(analyze(raw)["state"], "observed")
        raw = report()
        raw["stateTimeline"]["samples"] = [raw["stateTimeline"]["samples"][-1]]
        self.assertNotEqual(analyze(raw)["state"], "observed")

    def test_one_publication_contains_both_in_window_epoch_decisions(self):
        raw = report()
        samples = raw["stateTimeline"]["samples"]
        raw["stateTimeline"]["samples"] = [samples[0], samples[-1]]
        self.assertEqual(analyze(raw)["state"], "observed")
        raw["savedBefore"]["apps"][0]["image"] = {"state": "missing"}
        raw["stateTimeline"]["samples"] = [samples[-1]]
        self.assertNotEqual(analyze(raw)["state"], "observed")

    def test_consecutive_generations_preserve_mode_but_never_bridge_another_mode(self):
        for interruption in (None, "clean", "auto", "reenabled", "installation"):
            with self.subTest(interruption=interruption):
                raw = report()
                first, blocked = raw["stateTimeline"]["samples"][:2]
                epochs = [(1, True, 7, 3, 0), (2, True, 7, 0, 0), (3, False, 7, 0, 0)]
                if interruption == "reenabled":
                    epochs.append((4, True, 7, 0, 0))
                epochs.append((len(epochs) + 1, False, 7, 0, 1))
                later = image(7, epochs)
                for policies in (later["data"]["ownerEpochPolicies"], later["data"]["writeObservation"]["epochs"]):
                    if interruption in ("clean", "auto"):
                        policies[1]["mode"] = interruption
                    if interruption == "installation":
                        policies[1]["installation"] += 1
                raw["stateTimeline"]["samples"] = [first, blocked, later]
                raw["savedAfter"]["apps"][0]["image"]["data"] = copy.deepcopy(later["data"])
                expected = "observed" if interruption is None else "insufficient"
                self.assertEqual(analyze(raw)["state"], expected)

    def test_unverified_or_interrupted_policy_cannot_supply_a_recovery_pair(self):
        for fault in ("noInstallation", "skippedReopen", "rewrittenMode", "inconsistentEmpty", "floatWriterSchema"):
            with self.subTest(fault=fault):
                raw = report()
                first, blocked = raw["stateTimeline"]["samples"][:2]
                last = image(7, [(1, True, 7, 3, 0), (2, False, 7, 0, 0), (3, False, 7, 0, 1)])
                raw["stateTimeline"]["samples"] = [first, blocked, last]
                frames = [raw["savedBefore"]["apps"][0]["image"]["data"], first["data"], blocked["data"], last["data"]]
                if fault == "noInstallation":
                    for data in frames:
                        for row in data["ownerEpochPolicies"] + data["writeObservation"]["epochs"]:
                            row["installation"] = 0
                elif fault == "skippedReopen":
                    for rows in (last["data"]["ownerEpochPolicies"], last["data"]["writeObservation"]["epochs"]):
                        rows[-1]["installation"] += 1
                elif fault == "rewrittenMode":
                    last["data"]["ownerEpochPolicies"][0]["mode"] = "clean"
                elif fault == "inconsistentEmpty":
                    last["data"]["writeObservation"]["epochs"][-1]["data"].update(emptyAttempts=1, emptyAllowed=1)
                else:
                    last["data"]["writeObservation"]["schemaVersion"] = 3.0
                self.assertNotEqual(analyze(raw)["state"], "observed")

    def test_late_publication_after_stale_initial_receipt_is_not_a_measured_write(self):
        raw = report()
        first = raw["stateTimeline"]["samples"][0]
        first["sourceUpdated"] = first["data"]["updated"] = START - 1
        self.assertEqual(raw["savedBefore"]["apps"][0]["image"]["data"]["updated"], START - 1)
        self.assertEqual(analyze(raw)["state"], "insufficient")

    def test_budget_summary_preserves_baseline_but_cannot_prove_transitions_by_itself(self):
        raw = report()
        envelope = raw["savedBefore"]["apps"][0]["image"]
        envelope.update(detailScope="budgetSummary", omittedHistoryDetail=True)
        envelope["data"] = {key: envelope["data"][key] for key in
                            ("state", "reason", "updated", "runtimeInfo", "ownerWriteEvidence", "ownerEpochPolicies")}
        samples = raw["stateTimeline"]["samples"]
        raw["stateTimeline"]["samples"] = [samples[0], samples[1], samples[-1]]
        self.assertEqual(analyze(raw)["state"], "observed")
        raw["stateTimeline"]["samples"] = []
        self.assertNotEqual(analyze(raw)["state"], "observed")

    def test_unknown_owner_nonempty_write_remains_counted_but_never_attributed(self):
        raw = report()
        sample = raw["stateTimeline"]["samples"][-1]
        data = sample["data"]
        writer = data["writeObservation"]["epochs"][-1]
        owners = data["ownerWriteEvidence"]["epochs"][-1]

        # Model the producer contract from AxsCacheKeeperImageWriteObservation.h:
        # the hook decision is retained, but owner=0 marks the epoch incomplete.
        writer["data"] = counts(forwarded=2)
        owners.update(omitted=True, owners=[])
        readiness = analyze(raw)

        self.assertNotEqual(readiness["state"], "observed")
        self.assertEqual(readiness["reason"], "evidenceTruncated")
        self.assertEqual(writer["data"]["nonemptyAllowed"], 2)
        self.assertTrue(owners["omitted"])
        self.assertEqual(owners["owners"], [])

    def test_distinct_instance_producer_installation_writer_and_window(self):
        for changed in ("owner", "producer", "installation", "writer", "wrongTarget", "outside", "truncated", "omitted", "pid"):
            with self.subTest(changed=changed):
                raw = report()
                samples = raw["stateTimeline"]["samples"]
                last = samples[-1]
                data = last["data"]
                owner = data["ownerWriteEvidence"]["epochs"][-1]
                if changed == "owner":
                    owner["owners"][0]["owner"] = 8
                elif changed == "producer":
                    data["runtimeInfo"]["firstObserved"] = 960
                elif changed == "installation":
                    for rule in (data["ownerEpochPolicies"][-1], data["writeObservation"]["epochs"][-1]):
                        rule["installation"] = 99
                elif changed == "writer":
                    owner["owners"][0].update(dataForwarded=0, extendedForwarded=1)
                    data["writeObservation"]["epochs"][-1].update(data=counts(), extended=counts(forwarded=1))
                elif changed == "wrongTarget":
                    last["bundle"] = "com.example.other"
                elif changed == "outside":
                    last["elapsed"], last["observedAt"], last["sourceUpdated"], data["updated"] = 10, 1010, 1009.9, 1009.9
                elif changed == "truncated":
                    data["writeObservation"].update(truncated=True, droppedEpochs=1)
                elif changed == "omitted":
                    owner["omitted"] = True
                elif changed == "pid":
                    for row in raw["processWindow"]["samples"][5:]:
                        row["observation"]["records"][0].update(pid=38, startedSeconds=START + 5)
                self.assertNotEqual(analyze(raw)["state"], "observed")

    def test_older_reports_and_private_content(self):
        raw = report()
        for item in raw["stateTimeline"]["samples"]:
            del item["data"]["ownerWriteEvidence"]
        self.assertNotEqual(analyze(raw)["state"], "observed")
        raw = report()
        marker = "fixture-private-value-never-export"
        raw["private"] = marker
        raw["stateTimeline"]["samples"][-1]["data"]["unknownTechnicalField"] = marker
        self.assertNotIn(marker, json.dumps(analyze(raw)))

    def test_cli_exit_code_and_duplicate_keys(self):
        root = Path(__file__).resolve().parents[1]
        (root / "tmp").mkdir(exist_ok=True)
        with tempfile.TemporaryDirectory(dir=root / "tmp", prefix="mihome-report-") as folder:
            source = Path(folder) / "report.json"
            old = report()
            old["stateTimeline"]["samples"] = []
            for data, code, state in ((json.dumps(report()), 0, "observed"), (json.dumps(old), 1, "insufficient"),
                                      ('{"private":"test-private-marker","private":1}', 2, "invalidReport")):
                with self.subTest(code=code):
                    source.write_text(data, encoding="utf-8")
                    result = subprocess.run([sys.executable, "-B", str(root / "scripts/mihome_image_recovery.py"), str(source)],
                                            capture_output=True, text=True, encoding="utf-8", timeout=10)
                    verdict = json.loads(result.stdout)
                    self.assertEqual((result.returncode, verdict["state"]), (code, state))
                    self.assertNotIn("test-private-marker", result.stdout + result.stderr)
                    self.assertEqual(set(verdict), {"scope", "state", "reason", "diskPersistence"})
