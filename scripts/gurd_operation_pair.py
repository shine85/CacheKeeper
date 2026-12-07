"""在独立手机报告的首末快照中确认连续两条新 Gurd 回执。新文件无旧版本可备份。"""
import json
import math
from pathlib import Path
import re
import sys

if __package__:
    from .device_collection_phase_report import _gurd_sample, _read_json
else:
    from device_collection_phase_report import _gurd_sample, _read_json


BUNDLE = "com.ss.iphone.ugc.Aweme"
CONTRACT = "aweme412021WhitelistV1"
HOST = ("41.2.0", "412021", "aweme-core-window-set-v1")
MAX_NUMBER = 2**53-1


class Insufficient(Exception):
    """只携带程序内的固定原因。"""


def need(condition, code):
    if not condition:
        raise Insufficient(code)


def result(state, reason):
    return dict(scope="gurdNewSubmittedPair", state=state, reason=reason, physicalReclaim="notMeasured")


def integer(value, low=0):
    return type(value) is int and low <= value <= MAX_NUMBER


def clock(value):
    if type(value) not in (int, float) or not 0 < value <= MAX_NUMBER or not math.isfinite(value):
        raise ValueError("timestamp")
    return value


def app_row(snapshot, key):
    entries = snapshot.get(key)
    need(isinstance(entries, list), "targetNotRecorded")
    matches = [r for r in entries if isinstance(r, dict) and r.get("bundle") == BUNDLE]
    need(len(matches) == 1, "targetNotUnique")
    return matches[0]


def snapshot(report, name):
    saved = report[name]
    captured = clock(saved["capturedAt"])
    envelope = app_row(saved, "apps").get("gurd")
    need(isinstance(envelope, dict) and envelope.get("state") == "available" and
         isinstance(envelope.get("data"), dict), "gurdHistoryUnavailable")
    data = envelope["data"]
    operations = data.get("operations")
    need(data.get("family") == "gurd" and data.get("contract") == CONTRACT, "contractNotMatched")
    need(isinstance(operations, list) and len(operations) <= 16, "gurdHistoryUnavailable")
    ids = [op.get("event") for op in operations if isinstance(op, dict)]
    need(len(ids) == len(operations) and all(integer(i, 1) for i in ids) and
         all(a < b for a, b in zip(ids, ids[1:])), "eventOrderInvalid")
    need(integer(data.get("earlierOperationsOmitted", 0)) and
         (operations or not data.get("earlierOperationsOmitted")), "gurdHistoryUnavailable")
    runtime = data["runtimeInfo"]
    first = clock(runtime["firstObserved"])
    need(integer(runtime.get("schemaVersion"), 1) and runtime["schemaVersion"] == 1 and
         isinstance(runtime.get("packageVersion"), str), "producerNotMatched")
    updated = clock(data["updated"])
    need(first <= updated <= captured, "receiptTimeConflict")
    return captured, updated, runtime, operations


def new_rows_after_anchor(previous, current):
    watermark = previous[-1]["event"] if previous else 0
    by_id = {r["event"]: r for r in current}
    if watermark and watermark in by_id:
        old, new = previous[-1], by_id[watermark]
        # 已结束的事件不能改写。预算压缩可省略范围明细，比较两边都保存的技术字段。
        if old.get("phase") in ("observed", "cancelled", "skipped", "interruptedAfterSubmission", "legacyUnknown"):
            keys = ("runtimeInfo", "configuration", "phase", "submission", "before", "after", "reason", "observation")
            need(all(old.get(k) == new.get(k) for k in keys), "historyAnchorChanged")
    elif watermark:
        need(current and current[0]["event"] == watermark+1, "historyAnchorMissing")
    elif current:
        need(current[0]["event"] == 1, "historyAnchorMissing")
    return [r for r in current if r["event"] > watermark]


def measured(row, runtime):
    producer = row.get("runtimeInfo")
    if not isinstance(producer, dict) or producer != runtime or not integer(producer.get("schemaVersion"), 1):
        return False
    if (row.get("phase"), row.get("reason"), row.get("submission"), row.get("hostCompletion"),
            row.get("physicalUniqueReclaimed")) != ("observed", "none", "submitted", "notProvided", "notMeasured"):
        return False
    proof = row.get("scopeProof")
    if not isinstance(proof, dict) or (proof.get("state"), proof.get("candidateSource"), proof.get("hostBundle")) != (
            "complete", "productionPredicateV1", BUNDLE):
        return False
    if tuple(proof.get(k) for k in ("hostVersion", "hostBuild", "hostIdentity")) != HOST:
        return False
    if not integer(proof.get("candidateCount"), 1) or not integer(row.get("configuration")):
        return False
    before, after = row.get("before"), row.get("after")
    if _gurd_sample(before)[0] != "complete" or _gurd_sample(after)[0] != "complete" or before["files"] == 0:
        return False
    logical = before["logicalBytes"] - after["logicalBytes"]
    allocated = before["allocatedBytes"] - after["allocatedBytes"]
    observation = "reduced" if max(logical, allocated) > 0 else "increased" if min(logical, allocated) < 0 else "unchanged"
    return (row.get("observation") == observation and integer(row.get("logicalDecrease")) and
            row["logicalDecrease"] == max(0, logical) and integer(row.get("allocatedDecrease")) and
            row["allocatedDecrease"] == max(0, allocated))


def analyze(report):
    try:
        if not isinstance(report, dict) or not integer(report.get("schemaVersion")) or report["schemaVersion"] != 2:
            return result("invalidReport", "reportShape")
        need(report.get("phase") == "finished" and report.get("state") in ("complete", "partial"), "unfinishedReport")
        start, finish = clock(report["startedAt"]), clock(report["finishedAt"])
        first, _, old_runtime, old_rows = snapshot(report, "savedBefore")
        last, updated, runtime, operations = snapshot(report, "savedAfter")
        need(start <= first < last <= finish, "snapshotTimeConflict")
        version = report.get("toolVersion")
        need(isinstance(version, str) and re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+(?:-[0-9]+\.[0-9]+)?", version)
             and runtime == old_runtime and runtime["packageVersion"] == version, "producerNotMatched")
        need(first < updated, "noNewPublication")
        app = app_row(report["capacity"], "applicationMetadata")
        need(app.get("installationState") == "verified" and (app.get("version"), app.get("build")) == HOST[:2],
             "hostInstallationNotMatched")
        new = new_rows_after_anchor(old_rows, operations)
        for left, right in zip(new, new[1:]):
            if right["event"] == left["event"]+1 and measured(left, runtime) and measured(right, runtime):
                return result("observed", "twoNewConsecutiveSubmittedAndMeasured")
        return result("insufficient", "noNewConsecutiveMeasuredPair")
    except Insufficient as error:
        return result("insufficient", error.args[0])
    except (KeyError, TypeError, ValueError, AttributeError, RecursionError):
        return result("invalidReport", "reportShape")


def main(argv=None):
    argv = sys.argv[1:] if argv is None else argv
    verdict = result("invalidReport", "reportInput")
    if len(argv) == 1:
        try:
            report, _ = _read_json(Path(argv[0]))
            verdict = analyze(report)
        except (OSError, ValueError, RecursionError):
            pass
    print(json.dumps(verdict))
    return {"observed": 0, "insufficient": 1, "invalidReport": 2}[verdict["state"]]


if __name__ == "__main__":
    raise SystemExit(main())
