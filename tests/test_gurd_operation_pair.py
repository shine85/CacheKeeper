"""Verify two new, consecutive Gurd observations in a single saved phone report."""
import copy
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

from scripts.gurd_operation_pair import analyze


ROOT = Path(__file__).resolve().parents[1]
BUNDLE = "com.ss.iphone.ugc.Aweme"
VERSION = "0.7.2-252.1"
RUNTIME = dict(schemaVersion=1, packageVersion=VERSION, firstObserved=800)
FIELDS = {"scope", "state", "reason", "physicalReclaim"}


def sample(files, logical, allocated):
    return dict(state="complete", files=files, logicalBytes=logical,
                allocatedBytes=allocated, entries=files + 1, errorCode=0)


def operation(event):
    proof = dict(state="complete", hostBundle=BUNDLE, hostVersion="41.2.0", hostBuild="412021",
                 hostIdentity="aweme-core-window-set-v1", candidateSource="productionPredicateV1",
                 predicateVersion="predicate-v1", rootIdentity="a" * 64, candidateCount=2,
                 candidateDigest="b" * 64, excludedCount=1, exclusionDigest="c" * 64)
    return dict(event=event, runtimeInfo=dict(RUNTIME), configuration=2, phase="observed",
                reason="none", submission="submitted", hostCompletion="notProvided", observation="reduced",
                scopeProof=proof, before=sample(2, 4096, 8192), after=sample(1, 1024, 4096),
                logicalDecrease=3072, allocatedDecrease=4096, physicalUniqueReclaimed="notMeasured")


def capture(events, at, updated):
    receipt = dict(schemaVersion=2, family="gurd", contract="aweme412021WhitelistV1",
                   runtimeInfo=dict(RUNTIME), updated=updated, state="observed", reason="none",
                   restriction="unsupported", background=True, operations=[operation(i) for i in events])
    envelope = dict(state="available", detailScope="fullValidatedRecord", data=receipt)
    return dict(state="complete", capturedAt=at, observation="savedRecords", recordsAreNotLiveVerification=True,
                configurationSource="available", apps=[dict(bundle=BUNDLE, gurd=envelope)])


def report():
    return dict(schemaVersion=2, toolVersion=VERSION, phase="finished", state="partial",
                startedAt=1000, finishedAt=1100,
                savedBefore=capture([7], 1002, 999), savedAfter=capture([7, 8, 9], 1099, 1080),
                capacity=dict(applicationMetadata=[dict(bundle=BUNDLE, installationState="verified",
                                                       version="41.2.0", build="412021")]))


def receipt(raw, stage="savedAfter"):
    return raw[stage]["apps"][0]["gurd"]["data"]


def compact(raw, retained):
    envelope = raw["savedAfter"]["apps"][0]["gurd"]
    full = envelope["data"]
    subset = {key: full[key] for key in ("family", "contract", "runtimeInfo", "updated", "state", "reason")}
    subset["operations"] = copy.deepcopy(full["operations"][-retained:])
    subset["earlierOperationsOmitted"] = len(full["operations"]) - retained
    for row in subset["operations"]:
        row["scopeProof"] = {key: row["scopeProof"][key] for key in
                             ("state", "candidateCount", "candidateSource", "hostBundle", "hostVersion", "hostBuild", "hostIdentity")}
    envelope.update(data=subset, detailScope="budgetSummary", omittedHistoryDetail=True)
    raw["savedAfter"].update(state="partial", detailBudgetApplied=True)
    return subset


class GurdOperationPairTests(unittest.TestCase):
    def assert_verdict(self, raw, state):
        result = analyze(raw)
        self.assertEqual(result["state"], state, result)
        self.assertEqual(set(result), FIELDS)
        self.assertEqual(result["physicalReclaim"], "notMeasured")
        return result

    def assert_no_pair(self, raw):
        result = analyze(raw)
        self.assertIn(result["state"], ("insufficient", "invalidReport"), result)
        self.assertEqual(set(result), FIELDS)
        self.assertEqual(result["physicalReclaim"], "notMeasured")

    def test_two_new_measured_operations_on_the_installed_contract(self):
        self.assert_verdict(report(), "observed")

    def test_unanchored_partial_history_and_changed_terminal_anchor_do_not_admit(self):
        raw = report()
        raw["savedBefore"]["apps"][0]["gurd"] = {"state":"missing"}
        self.assert_verdict(raw, "insufficient")
        raw = report()
        receipt(raw)["operations"] = [operation(9), operation(10)]
        self.assert_verdict(raw, "insufficient")
        raw = report()
        receipt(raw)["operations"][0]["before"]["logicalBytes"] += 1
        self.assert_verdict(raw, "insufficient")
        raw = report()
        receipt(raw)["operations"] = [operation(5), operation(6)]
        self.assert_verdict(raw, "insufficient")

    def test_same_history_and_only_one_new_event_are_insufficient(self):
        for events in ([6, 7], [7, 8]):
            with self.subTest(events=events):
                raw = report()
                receipt(raw)["operations"] = [operation(i) for i in events]
                self.assert_verdict(raw, "insufficient")

    def test_restart_mixed_producer_changed_contract_or_installation(self):
        for kind in ("restart", "mixed", "old-tool", "contract", "new-install", "unverified"):
            with self.subTest(kind=kind):
                raw = report()
                after = receipt(raw)
                install = raw["capacity"]["applicationMetadata"][0]
                if kind == "restart":
                    after["runtimeInfo"]["firstObserved"] = 1050
                    for row in after["operations"]:
                        row["runtimeInfo"]["firstObserved"] = 1050
                elif kind == "mixed":
                    after["operations"][-1]["runtimeInfo"]["firstObserved"] = 799
                elif kind == "old-tool":
                    raw["toolVersion"] = "0.7.2-253.1"
                elif kind == "contract":
                    after["contract"] = "other-contract"
                elif kind == "new-install":
                    install.update(version="41.3.0", build="413036")
                else:
                    install["installationState"] = "unknown"
                self.assert_no_pair(raw)

    def test_duplicate_gap_and_intervening_unsuccessful_round(self):
        for events in ([7, 8, 8], [7, 8, 10], [7, 8, 9, 10]):
            with self.subTest(events=events):
                raw = report()
                operations = [operation(i) for i in events]
                if len(events) == 4:
                    missing = dict(state="notRecorded", files=0, entries=0, logicalBytes=0, allocatedBytes=0, errorCode=0)
                    operations[2].update(phase="skipped", reason="foreground",
                                         submission="notSubmitted", observation="notObserved",
                                         before=missing, after=dict(missing), logicalDecrease=0, allocatedDecrease=0)
                receipt(raw)["operations"] = operations
                self.assert_no_pair(raw)

    def test_requires_production_scope_nonempty_input_and_complete_measurements(self):
        for kind in ("fixture", "unproved", "empty-candidates", "empty-before", "partial", "bad-decrease", "pending"):
            with self.subTest(kind=kind):
                raw = report()
                row = receipt(raw)["operations"][-1]
                if kind == "fixture":
                    row["scopeProof"]["candidateSource"] = "testFixture"
                elif kind == "unproved":
                    row["scopeProof"]["state"] = "scopeUnproven"
                elif kind == "empty-candidates":
                    row["scopeProof"]["candidateCount"] = 0
                elif kind == "empty-before":
                    row.update(before=sample(0, 0, 0), after=sample(0, 0, 0), observation="unchanged",
                               logicalDecrease=0, allocatedDecrease=0)
                elif kind == "partial":
                    row["after"].update(state="readError", errorCode=13)
                elif kind == "bad-decrease":
                    row["logicalDecrease"] += 1
                else:
                    row.update(phase="submitted", observation="pending", before=sample(1, 2048, 4096),
                               after=dict(state="notRecorded", files=0, entries=0, logicalBytes=0, allocatedBytes=0, errorCode=0),
                               logicalDecrease=0, allocatedDecrease=0)
                self.assert_no_pair(raw)

    def test_compact_pair_and_older_single_row_and_coverage_only(self):
        raw = report()
        compact(raw, 2)
        self.assert_verdict(raw, "observed")
        raw = report()
        compact(raw, 1)
        self.assert_verdict(raw, "insufficient")
        raw["savedAfter"]["apps"][0]["gurd"] = "available"
        raw["savedAfter"].update(state="partial", detailOmitted="reportByteLimit")
        self.assert_verdict(raw, "insufficient")

    def test_compact_scope_keeps_test_fixture_ineligible(self):
        raw = report()
        compact(raw, 2)["operations"][0]["scopeProof"]["candidateSource"] = "testFixture"
        self.assert_no_pair(raw)

    def test_report_budget_retains_data_with_outer_omission_marker(self):
        raw = report()
        data = compact(raw, 2)
        raw["savedAfter"]["apps"][0]["gurd"] = dict(state="available", detailOmitted="reportByteLimit",
            sourceUpdated=data["updated"], runtimeInfo=dict(RUNTIME), data=data)
        self.assert_verdict(raw, "observed")

    def test_snapshot_times_must_distinguish_new_publication(self):
        for updated, captured in ((1002, 1099), (996, 1099), (1101, 1099), (1001, 1000)):
            with self.subTest(updated=updated, captured=captured):
                raw = report()
                receipt(raw)["updated"] = updated
                raw["savedAfter"]["capturedAt"] = captured
                self.assert_no_pair(raw)

    def test_cli_single_object_exit_codes_and_privacy(self):
        raw = report()
        private = "DO-NOT-EXPORT-fixture"
        raw["private"] = private
        old = copy.deepcopy(raw)
        receipt(old)["operations"] = [operation(7)]
        (ROOT / "tmp").mkdir(exist_ok=True)
        with tempfile.TemporaryDirectory(dir=ROOT / "tmp", prefix="gurd-pair-") as temp:
            path = Path(temp) / "report.json"
            for content, code, state in ((json.dumps(raw), 0, "observed"), (json.dumps(old), 1, "insufficient"),
                                         ('{"private":"' + private + '","private":1}', 2, "invalidReport")):
                with self.subTest(code=code):
                    path.write_text(content, encoding="utf-8")
                    result = subprocess.run([sys.executable, "-B", str(ROOT / "scripts/gurd_operation_pair.py"), str(path)],
                                            capture_output=True, encoding="utf-8", timeout=10)
                    self.assertEqual(result.returncode, code, result.stderr)
                    parsed = json.loads(result.stdout)
                    self.assertEqual(parsed["state"], state)
                    self.assertEqual(set(parsed), FIELDS)
                    self.assertEqual(parsed["physicalReclaim"], "notMeasured")
                    self.assertNotIn(private, result.stdout + result.stderr)
                    if code != 2:
                        combined = subprocess.run([sys.executable, "-B", str(ROOT / "scripts/device_collection_phase_report.py"),
                                                   "--phone-gurd", str(path)], capture_output=True, timeout=10)
                        self.assertEqual(combined.returncode, 0, combined.stderr)
                        exported = json.loads(combined.stdout)
                        self.assertEqual(exported["newOperationPair"], parsed)
                        self.assertTrue(exported["gurd"]["operations"])
