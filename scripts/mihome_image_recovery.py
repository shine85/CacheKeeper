"""开发侧：python scripts/mihome_image_recovery.py <手机的 report.json>。新文件无旧版本可备份。"""
import json
import math
import re
import sys
from dataclasses import dataclass
from pathlib import Path


MI = "com.xiaomi.mihome"
MAX_COUNT = 2**53 - 1  # 生产 writer 采用可精确序列化的整数。
MAX_BYTES = 32 * 1024 * 1024
COUNTERS = ("dataBlocked", "dataForwarded", "extendedBlocked", "extendedForwarded")
POLICY = ("configuration", "installation", "enabled", "mode", "identityState")


class MissingEvidence(Exception):
    """异常参数仅取自本文件的固定原因，绝不返回输入值。"""


def require(condition, reason):
    if not condition:
        raise MissingEvidence(reason)


def rows(value):
    require(isinstance(value, list) and all(isinstance(row, dict) for row in value), "reportShape")
    return value


def number(value, low=0):
    return type(value) is int and low <= value <= MAX_COUNT


def timestamp(value):
    require(type(value) in (int, float) and 0 <= value <= MAX_COUNT and math.isfinite(value), "reportTime")
    return value


def target(entries, bundle=MI):
    matches = [row for row in rows(entries) if row.get("bundle") == bundle]
    require(len(matches) == 1, "targetNotUnique")
    return matches[0]


def result(state, reason, scope="miHomeImageSDKSameOwner"):
    return {"scope": scope, "state": state, "reason": reason, "diskPersistence": "notMeasured"}


@dataclass
class Frame:
    observed: float
    updated: float
    producer: tuple
    policies: list
    counters: dict


def verify_writer_counts(record, expected):
    # 与生产端 v3 一致，空和非空互斥，未分类的写入允许留在总数中。
    require(record.get("overflow") is False, "evidenceTruncated")
    total = (record["blocked"], record["allowed"])
    empty = (record["emptyBlocked"], record["emptyAllowed"])
    nonempty = (record["nonemptyBlocked"], record["nonemptyAllowed"])
    for decisions, attempts in ((total, "attempts"), (empty, "emptyAttempts"), (nonempty, "nonemptyAttempts")):
        require(all(number(n) for n in (*decisions, record[attempts])) and sum(decisions) == record[attempts],
                "ownerCounterMismatch")
    require(list(nonempty) == expected and all(e + n <= t for e, n, t in zip(empty, nonempty, total)),
            "ownerCounterMismatch")


def owner_frame(data, observed, *, compact=False):
    require(data.get("sdk") == "SDWebImage", "imageSDKUnknown")
    runtime = data["runtimeInfo"]
    first, updated = timestamp(runtime["firstObserved"]), timestamp(data["updated"])
    require(first > 0 and first <= updated <= observed, "receiptTimeConflict")
    require(number(runtime.get("schemaVersion"), 1) and runtime["schemaVersion"] == 1 and
            isinstance(runtime.get("packageVersion"), str), "producerUnknown")
    evidence = data.get("ownerWriteEvidence")
    require(isinstance(evidence, dict), "ownerEvidenceUnavailable")
    require(evidence.get("scope") == "singleImageCacheEngine" and number(evidence.get("schemaVersion"), 1)
            and evidence["schemaVersion"] == 1, "ownerSchema")
    writer = data.get("writeObservation")
    if not writer and compact:
        writer = data.get("writerSummary")
    require(isinstance(writer, dict), "writerEvidenceUnavailable")
    schema = writer.get("schemaVersion", writer.get("sourceSchemaVersion") if compact else None)
    require(number(schema) and schema == 3
            and writer.get("allowedMeaning") == "originalCallForwarded" and writer.get("payloadBasis") == "lengthAtHookEntry"
            and writer.get("attemptBasis") == "dataAndKeyNonNil" and writer.get("scope") == "boundWriterDecisions"
            and writer.get("diskPersistence") == "notMeasured", "writerEvidenceUnavailable")
    require(writer.get("truncated") is False and writer.get("overflow") is False and
            number(writer.get("droppedEpochs")) and writer["droppedEpochs"] == 0, "evidenceTruncated")
    epoch_rows = rows(evidence["epochs"])
    writer_rows = rows(writer["epochs"])
    policies = data.get("ownerEpochPolicies", writer_rows)
    require(number(writer.get("lastEpoch")) and writer["lastEpoch"] == len(epoch_rows) == len(rows(policies))
            and len(epoch_rows) <= 16, "epochMismatch")
    detailed = {r["epoch"]: r for r in writer_rows if number(r.get("epoch"), 1)}
    require(len(detailed) == len(writer_rows) and
            (len(detailed) == len(epoch_rows) or (compact and set(detailed) == {len(epoch_rows)})), "epochMismatch")
    counts, rules = {}, []
    for index, (epoch, rule) in enumerate(zip(epoch_rows, policies), 1):
        require(number(epoch.get("epoch"), 1) and epoch["epoch"] == index and
                number(rule.get("epoch"), 1) and rule["epoch"] == index, "epochMismatch")
        require(epoch.get("omitted") is False, "evidenceTruncated")
        enabled = rule["enabled"]
        require(type(enabled) is bool and rule["identityState"] == ("verified" if enabled else "notRevalidated")
                and rule["mode"] in ("auto", "clean", "prevent") and number(rule["installation"], int(enabled))
                and number(rule["configuration"]), "epochPolicyInvalid")
        policy = tuple(rule[k] for k in POLICY)
        require(not rules or (policy[0] >= rules[-1][0] and policy[1] >= rules[-1][1] and policy != rules[-1]),
                "epochPolicyInvalid")
        rules.append(policy)
        owners, seen = rows(epoch["owners"]), set()
        require(len(owners) <= 4, "ownerSchema")
        sums = [0] * len(COUNTERS)
        for owner in owners:
            identifier = owner.get("owner")
            require(number(identifier, 1) and identifier not in seen and set(owner) == {"owner", *COUNTERS},
                    "ownerSchema")
            seen.add(identifier)
            values = tuple(owner[k] for k in COUNTERS)
            require(all(number(n) for n in values) and any(values), "ownerSchema")
            require((enabled and rule["mode"] != "clean") or not (values[0] or values[2]), "epochPolicyInvalid")
            for pos, value in enumerate(values):
                counts[index, identifier, pos] = value
                sums[pos] += value
        if index in detailed:
            detail = detailed[index]
            require(all(type(detail[k]) is type(rule[k]) and detail[k] == rule[k] for k in POLICY), "epochMismatch")
            for pos, kind in enumerate(("data", "extended")):
                verify_writer_counts(detail[kind], sums[2*pos:2*pos+2])
    return Frame(observed, updated, (runtime["packageVersion"], first), rules, counts)


def progression(previous, current):
    require(previous.producer == current.producer and current.updated >= previous.updated, "producerChanged")
    require(current.policies[:len(previous.policies)] == previous.policies and
            all(current.counters.get(k, -1) >= n for k, n in previous.counters.items()), "historyRewritten")
    require(current.updated != previous.updated or
            (current.counters == previous.counters and current.policies == previous.policies), "receiptTimeConflict")


def preceding_prevent_epochs(policies, disabled_epoch):
    # 策略不变的前台刷新也可产生新的配置代数。沿本次关闭向前走，到第一处分界为止。
    install = policies[disabled_epoch-1][1]
    index = disabled_epoch-1
    while index >= 0 and policies[index][1] == install and not policies[index][2]:
        index -= 1
    while index >= 0 and policies[index][1:4] == (install, True, "prevent"):
        yield index+1
        index -= 1


def process_identity(sample, first, bundle=MI):
    obs = sample["observation"]
    require(obs.get("enumerationState") == "available" and obs.get("state") in ("available", "partial")
            and not obs.get("omittedProcesses"), "processCoverageMissing")
    entry = target(obs["targets"],bundle)
    require(entry.get("state") == "nameMatched" and entry.get("nameSource") == "verifiedInstallationMetadata"
            and number(entry.get("matches"), 1) and entry["matches"] == 1, "processAmbiguous")
    records = [r for r in rows(obs["records"]) if isinstance(r.get("candidateBundles"), list) and bundle in r["candidateBundles"]]
    require(len(records) == 1 and records[0]["candidateBundles"] == [bundle] and
            records[0].get("association") == "executableName", "processAmbiguous")
    pid, seconds, micros = (records[0][k] for k in ("pid", "startedSeconds", "startedMicroseconds"))
    require(number(pid, 1) and number(seconds, 1) and number(micros) and micros < 1000000 and
            seconds + micros / 1000000 <= first, "processChanged")
    return pid, seconds, micros


def verify_process(window, begin, end, producer_start, fresh, bundle=MI):
    samples = rows(window["samples"])
    times = [window["startedAt"] + timestamp(row["elapsed"]) for row in samples]
    require(all(x < y for x, y in zip(times, times[1:])), "processCoverageMissing")
    before = [i for i, t in enumerate(times) if t <= begin]
    after = [i for i, t in enumerate(times) if t >= end]
    require(before and after, "processCoverageMissing")
    # 生产每秒采进程。跨多个漏采点不能把名称相关联的两次观察拼成一个进程。
    left, right = before[-1], after[0]
    if fresh and times[left] < producer_start:
        left += 1
        require(left <= right and times[left]-begin <= 3, "processCoverageMissing")
    require(all(b-a <= 3 for a, b in zip(times[left:right], times[left+1:right+1])), "processCoverageMissing")
    identities = {process_identity(row, producer_start,bundle) for row in samples[left:right+1]}
    require(len(identities) == 1, "processChanged")
    if fresh:
        _, seconds, micros = identities.pop()
        require(seconds + micros / 1000000 >= window["startedAt"], "processChanged")


def reviewed_discovery(discovery, source):
    schema,mask=(1,1) if source=="qqImageFingerprint" else (2,15)
    expected=dict(schemaVersion=schema,classMask=mask,methodIndex=0,stage="complete",
                  imageKind="main",source=source,failure="none")
    require(isinstance(discovery,dict) and all(type(discovery.get(k)) is int for k in ("schemaVersion","classMask","methodIndex"))
            and all(discovery.get(k)==v for k,v in expected.items()),"imageSourceNotReviewed")
    if schema==1:
        require(discovery==expected,"imageSourceNotReviewed")
        return
    check=discovery.get("sourceCheck");relation=discovery.get("loadedRelation")
    require(isinstance(check,dict) and check==dict(schemaVersion=1,accepted=True,stage="complete",reason="none",methodIndex=0,helperIndex=0)
            and check.get("accepted") is True and all(type(check.get(k)) is int for k in ("schemaVersion","methodIndex","helperIndex")),"imageSourceNotReviewed")
    masks={name:limit for names,limit in (("classPresentMask classNameKnownMask classNameEqualsMainMask classResolvedMask classLoadedMainMask classUUIDMatchesMainMask",31),
        ("originalResolvedMask originalBaseIsMainMask originalUUIDMatchesMainMask",15),
        ("helperResolvedMask helperBaseIsMainMask helperUUIDMatchesMainMask",3)) for name in names.split()}
    flags="initializerUsesSavedOriginal initializerResolved initializerBaseIsMain initializerUUIDMatchesMain mainUUIDResolved mainUUIDMatchesContract mainLayoutChecked".split()
    require(isinstance(relation,dict) and set(relation)=={"schemaVersion",*masks,*flags} and
            type(relation.get("schemaVersion")) is int and relation["schemaVersion"]==1 and
            all(number(relation.get(k)) and relation[k]<=limit for k,limit in masks.items()) and
            all(type(relation.get(k)) is bool for k in flags) and
            relation["classPresentMask"]&15==15 and all(relation[k] for k in ("mainUUIDResolved","mainUUIDMatchesContract","mainLayoutChecked")),
            "imageSourceNotReviewed")
    for child,parent in (("classNameKnownMask","classPresentMask"),("classNameEqualsMainMask","classNameKnownMask"),
        ("classResolvedMask","classPresentMask"),("classLoadedMainMask","classResolvedMask"),("classUUIDMatchesMainMask","classResolvedMask"),
        ("originalBaseIsMainMask","originalResolvedMask"),("originalUUIDMatchesMainMask","originalResolvedMask"),
        ("helperBaseIsMainMask","helperResolvedMask"),("helperUUIDMatchesMainMask","helperResolvedMask")):
        require(not relation[child]&~relation[parent],"imageSourceNotReviewed")
    require(relation["initializerResolved"] or not (relation["initializerBaseIsMain"] or relation["initializerUUIDMatchesMain"]),"imageSourceNotReviewed")
    if relation["initializerUsesSavedOriginal"]:
        for key,mask_key in (("initializerResolved","originalResolvedMask"),("initializerBaseIsMain","originalBaseIsMainMask"),("initializerUUIDMatchesMain","originalUUIDMatchesMainMask")):
            require(relation[key]==bool(relation[mask_key]&1),"imageSourceNotReviewed")
    require(set(discovery)=={*expected,"sourceCheck","loadedRelation"},"imageSourceNotReviewed")


def _analyze(report, *, bundle=MI, installation=("11.10.201","11.10.201.367"),
             scope="miHomeImageSDKSameOwner", writer_positions=(0,2), discovery_source=None):
    require(isinstance(report, dict) and number(report.get("schemaVersion"), 1) and report["schemaVersion"] == 2,
            "reportShape")
    require(report.get("phase") == "finished" and report.get("state") in ("complete", "partial"), "unfinishedReport")
    version = report.get("toolVersion")
    require(isinstance(version, str) and len(version) <= 48 and
            re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+(?:-[0-9]+\.[0-9]+)?", version), "producerUnknown")
    metadata = target(report["capacity"]["applicationMetadata"],bundle)
    require((metadata.get("installationState"), metadata.get("version"), metadata.get("build")) ==
            ("verified", *installation), "installationNotReviewed")
    tl, window = report["stateTimeline"], report["processWindow"]
    require(number(tl.get("schemaVersion"), 1) and tl["schemaVersion"] == 1 and
            not report.get("outputDetailLimit") and tl.get("state") == "complete" and tl.get("readBudgetExceeded") is False
            and all(number(tl.get(k)) and tl[k] == 0 for k in ("droppedSamples", "omittedBundles", "readFailures"))
            and not tl.get("outputOmittedSamples"), "evidenceTruncated")
    start, finish = timestamp(window["startedAt"]), timestamp(window["finishedAt"])
    require(start < finish, "reportTime")
    saved = report["savedBefore"]
    captured = timestamp(saved["capturedAt"])
    require(captured <= start, "reportTime")
    before = target(saved["apps"],bundle)["image"]
    require(before.get("state") in ("available", "missing"), "baselineUnavailable")
    previous = None
    baseline = before["data"] if before.get("state") == "available" and before.get("detailScope") != "budgetSummary" else None
    anchor, fresh = None, False
    last_observed = 0
    blocked = set()
    matches = []
    for event in rows(tl["samples"]):
        if (event.get("bundle"), event.get("component")) != (bundle, "image"):
            continue
        observed = timestamp(event["observedAt"])
        require(observed >= last_observed, "reportTime")
        last_observed = observed
        if not start <= observed <= finish:
            continue
        data = event.get("data", {})
        if event.get("state") != "available" or "ownerWriteEvidence" not in data or (
                data.get("runtimeInfo", {}).get("packageVersion") != version):
            require(anchor is None, "producerChanged")
            continue
        current = owner_frame(data, observed)
        if discovery_source:
            reviewed_discovery(data.get("discoveryCheck"),discovery_source)
        require(timestamp(event.get("sourceUpdated")) == current.updated, "receiptTimeConflict")
        if anchor is None:
            require(event.get("observation") in ("initialSavedObservation", "publishedChangeObserved"), "reportShape")
            # 旧进程的截断或遗漏不能污染本轮。仅同一生产者需要逐项验证窗前计数。
            if baseline and "ownerWriteEvidence" in baseline:
                runtime = baseline["runtimeInfo"]
                first = timestamp(runtime["firstObserved"])
                if (runtime["packageVersion"], first) == current.producer:
                    previous = owner_frame(baseline, captured, compact=True)
                else:
                    updated = timestamp(baseline["updated"])
                    require(0 < first <= updated <= captured and updated < current.producer[1], "producerChanged")
            anchor = observed
            if previous is not None:
                progression(previous, current)
                # 前置快照与观察开始不原子。旧进程第一次入窗仅作基线，不归因于本轮。
                previous = current
                continue
            elif current.producer[1] >= start:
                fresh = True
                previous = Frame(start, start, current.producer, [], {})
            else:
                previous = current
                continue
        else:
            require(event.get("observation") == "publishedChangeObserved" and
                    event.get("producerBoundary") == "sameSavedProducer", "producerChanged")
            progression(previous, current)
        # 仅在窗内交付过一次生产快照后比较增量。窗内刚读到的旧回执不能排除窗前未发布的写入。
        if previous.updated >= start and current.updated > start and current.updated >= previous.observed:
            # 单次轮询可能同时看到两个阶段。按生产策略阶段归属统计，已在基线前结束的阶段不参与。
            for key, count in sorted(current.counters.items()):
                epoch, owner, pos = key
                if epoch < len(previous.policies) or count <= previous.counters.get(key, 0):
                    continue
                _, _, enabled, mode, _ = current.policies[epoch-1]
                if enabled and mode == "prevent" and pos in writer_positions:
                    blocked.add((epoch, owner, pos))
                if not enabled and pos-1 in writer_positions:
                    if any((earlier, owner, pos-1) in blocked and
                           current.policies[earlier-1][0] < current.policies[epoch-1][0]
                           for earlier in preceding_prevent_epochs(current.policies, epoch)):
                        matches.append(observed)
        previous = current
    require(anchor is not None, "ownerEvidenceUnavailable")
    require(matches, "noNewSameOwnerPair")
    verify_process(window, anchor, matches[-1], previous.producer[1], fresh,bundle)
    return result("observed", "sameOwnerNonemptyBlockedThenForwarded",scope)


def analyze(report):
    return _decision(report)


def analyze_qq(report):
    return _decision(report,bundle="com.tencent.mqq",installation=("9.3.90","9.3.90.610"),
                     scope="qqQMusicImageAsyncSameOwner",writer_positions=(2,),discovery_source="qqImageFingerprint")


def analyze_baidu(report):
    return _decision(report,bundle="com.baidu.netdisk",installation=("13.37.5","13.37.5.10"),
                     scope="baiduOrdinaryImageSameOwner",discovery_source="imageFingerprint")


def _decision(report,**profile):
    scope=profile.get("scope","miHomeImageSDKSameOwner")
    try:
        return _analyze(report,**profile)
    except MissingEvidence as error:
        code = error.args[0]
        return result("invalidReport" if code in ("reportShape", "reportTime") else "insufficient", code,scope)
    except (KeyError, TypeError, AttributeError, IndexError):
        return result("invalidReport", "reportShape",scope)


def unique(pairs):
    obj = dict(pairs)
    if len(obj) != len(pairs):
        raise ValueError("duplicateKey")
    return obj


def main(argv=None):
    argv = sys.argv[1:] if argv is None else argv
    verdict = result("invalidReport", "reportInput")
    if len(argv) == 1:
        try:
            with Path(argv[0]).open("rb") as handle:
                raw = handle.read(MAX_BYTES + 1)
            if len(raw) <= MAX_BYTES:
                verdict = analyze(json.loads(raw, object_pairs_hook=unique, parse_constant=invalid_constant))
        except (OSError, ValueError, RecursionError):
            pass
    print(json.dumps(verdict, allow_nan=False))
    return {"observed": 0, "insufficient": 1, "invalidReport": 2}[verdict["state"]]


def invalid_constant(_):
    raise ValueError("invalidNumber")


if __name__ == "__main__":
    raise SystemExit(main())
