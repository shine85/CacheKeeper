"""Offline direct-transfer ledger tests; no image execution or device access."""
import hashlib
from pathlib import Path
import struct
import sys
import unittest

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))
from private_saved_edges import (
    _partition_entries,
    _resolve_function_entries,
    _vm_to_file_offset,
    build_ledger,
)

UUID = "00112233445566778899aabbccddeeff"
CODE_START = 0x1000
CODE = struct.pack("<I", 0x94000004) + bytes.fromhex("c0035fd6")
CODE_SHA = hashlib.sha256(CODE).hexdigest()
LAYOUT = {
    "state": "parsed", "uuid": UUID, "file_size": 0x4000,
    "segments": [{"name": "__TEXT", "vm_address": 0x1000, "vm_size": 0x1000,
                  "file_offset": 0x1000, "file_size": 0x1000}],
    "sections": [{"segment": "__TEXT", "name": "__text", "address": 0x1000,
                  "size": 0x1000, "offset": 0x1000, "zero_fill": False}],
}


def gurd_fixture():
    result = {
        "kind": "cachekeeper.shellPrivateTechnicalReceipt",
        "state": "collectedWithinDeclaredScope",
        "identity": {"uuid": UUID, "headerSHA256": "1" * 64, "size": 0x4000},
        "receiptSHA256": hashlib.sha256(b"gurd receipt").hexdigest(),
        "runtimeABIValidated": False, "contractValidated": False,
        "ranges": [{"offset": CODE_START, "length": 0x200, "sha256": "2" * 64}],
        "methods": [{
            "owner": "PinnedOwner", "selector": "clearCache:", "classMethod": True,
            "methodEntryVM": CODE_START, "implementationVM": CODE_START, "abi": "v20@0:8B16",
            "offset": CODE_START, "length": len(CODE), "codeSHA256": CODE_SHA,
            "runtimeABIValidated": False, "contractValidated": False,
        }],
    }
    instruction = {
        "owner": "PinnedOwner", "selector": "clearCache:", "classMethod": True,
        "methodEntryVM": CODE_START, "implementationVM": CODE_START, "abi": "v20@0:8B16",
        "offset": CODE_START, "length": len(CODE), "codeSHA256": CODE_SHA,
        "runtimeABIValidated": False, "contractValidated": False,
        "instructions": [
            {"vm": "0x1000", "raw": CODE[:4].hex(), "mnemonic": "bl", "operands": "#0x1010"},
            {"vm": "0x1004", "raw": CODE[4:].hex(), "mnemonic": "ret", "operands": ""},
        ],
        "externalControlTransfers": [
            {"fromVM": "0x1000", "mnemonic": "bl", "targetVM": "0x1010"},
        ],
    }
    disassembly = {
        "subject": "gurd", "sourceIdentity": UUID, "runtimeExecuted": False,
        "contractValidated": False, "bodyCount": 1, "methods": [instruction],
    }
    receipt = b"gurd receipt"
    return result, disassembly, receipt


def function_entry_audit_fixture():
    """Minimal parsed layout plus function-start VM list for exact boundary tests."""
    from private_saved_edges import function_entry_audit
    return function_entry_audit


class SavedEdgeLedgerTests(unittest.TestCase):
    def test_target_vm_is_mapped_to_file_offset_before_range_comparison(self):
        segments = [{
            "name": "__TEXT", "vm_address": 0x100000000, "vm_size": 0x1000,
            "file_offset": 0, "file_size": 0x1000,
        }]
        self.assertEqual(_vm_to_file_offset(0x100000100, segments), 0x100)
        self.assertIsNone(_vm_to_file_offset(0x100001100, segments))

    def test_function_targets_require_exact_start_and_a_following_start(self):
        text = {"address": 0x100001000, "size": 0x100, "offset": 0x2000}
        segments = [{
            "name": "__TEXT", "vm_address": 0x100000000, "vm_size": 0x2000,
            "file_offset": 0x1000, "file_size": 0x2000,
        }]
        exact = 0x100001010
        non_entry = 0x100001018
        last_without_next = 0x100001020
        entries, unresolved = _resolve_function_entries(
            {exact, non_entry, last_without_next},
            [exact, last_without_next],
            text,
            segments,
        )
        self.assertEqual(entries, [{
            "vm": "0x100001010", "offset": 0x2010, "length": 16,
        }])
        self.assertEqual(unresolved, [
            {"vm": "0x100001018", "reason": "notFunctionStart"},
            {"vm": "0x100001020", "reason": "nextFunctionBoundaryUnavailable"},
        ])

    def test_gurd_byte_range_hit_does_not_claim_function_boundary_or_contract(self):
        result, disassembly, receipt = gurd_fixture()
        ledger = build_ledger(result, disassembly, expected_uuid=UUID, receipt=receipt, layout=LAYOUT)
        edge = ledger["methods"][0]["directTransfers"][0]
        self.assertEqual(edge["targetFileOffset"], 0x1010)
        self.assertEqual(edge["targetByteRelation"], "insideRetainedByteRange")
        self.assertFalse(edge["targetFunctionBoundaryValidated"])
        self.assertFalse(edge["targetOwnerOrSymbolResolved"])
        self.assertFalse(ledger["runtimeABIValidated"])
        self.assertFalse(ledger["contractValidated"])

    def test_end_to_end_relation_maps_vm_to_file_offset_before_range_comparison(self):
        result, disassembly, receipt = gurd_fixture()
        result["ranges"] = [
            {"offset": 0x10, "length": 4, "sha256": "3" * 64},
            {"offset": 0x100000010, "length": 4, "sha256": "4" * 64},
        ]
        result["identity"]["size"] = 0x100002000
        layout = {
            "state": "parsed", "uuid": UUID, "file_size": 0x100002000,
            "segments": [{"name": "__TEXT", "vm_address": 0x100000000, "vm_size": 0x1000,
                          "file_offset": 0, "file_size": 0x1000}],
            "sections": [{"segment": "__TEXT", "name": "__text", "address": 0x100000000,
                          "size": 0x1000, "offset": 0, "zero_fill": False}],
        }
        disassembly["methods"][0]["implementationVM"] = 0x100000000
        disassembly["methods"][0]["methodEntryVM"] = 0x100000000
        disassembly["methods"][0]["offset"] = 0
        disassembly["methods"][0]["instructions"][0]["vm"] = "0x100000000"
        disassembly["methods"][0]["instructions"][0]["operands"] = "#0x100000010"
        disassembly["methods"][0]["instructions"][1]["vm"] = "0x100000004"
        disassembly["methods"][0]["externalControlTransfers"][0].update(
            fromVM="0x100000000", targetVM="0x100000010")
        method = result["methods"][0]
        method.update(implementationVM=0x100000000, methodEntryVM=0x100000000, offset=0)
        ledger = build_ledger(result, disassembly, expected_uuid=UUID, receipt=receipt, layout=layout)
        edge = ledger["methods"][0]["directTransfers"][0]
        self.assertEqual(edge["targetVM"], "0x100000010")
        self.assertEqual(edge["targetFileOffset"], 0x10)
        self.assertEqual(edge["targetByteRelation"], "insideRetainedByteRange")
        self.assertEqual(edge["matchingRetainedRangeSHA256"], "3" * 64)

    def test_gurd_target_outside_collected_bytes_is_explicitly_unknown(self):
        result, disassembly, receipt = gurd_fixture()
        result["ranges"][0]["offset"] = 0x1800
        ledger = build_ledger(result, disassembly, expected_uuid=UUID, receipt=receipt, layout=LAYOUT)
        edge = ledger["methods"][0]["directTransfers"][0]
        self.assertEqual(edge["targetByteRelation"], "mappedButNotRetained")
        self.assertIsNone(edge["matchingRetainedRangeSHA256"])

    def test_gurd_raw_receipt_digest_must_match_consumed_result(self):
        result, disassembly, receipt = gurd_fixture()
        with self.assertRaisesRegex(ValueError, "gurdReceiptMismatch"):
            build_ledger(result, disassembly, expected_uuid=UUID, receipt=b"other", layout=LAYOUT)

    def test_wrong_uuid_or_instruction_identity_is_rejected(self):
        result, disassembly, receipt = gurd_fixture()
        with self.assertRaisesRegex(ValueError, "expectedUUID"):
            build_ledger(result, disassembly, expected_uuid="f" * 32, receipt=receipt, layout=LAYOUT)
        disassembly["sourceIdentity"] = "f" * 32
        with self.assertRaisesRegex(ValueError, "instructionIdentity"):
            build_ledger(result, disassembly, expected_uuid=UUID, receipt=receipt, layout=LAYOUT)

    def test_method_digest_and_instruction_coverage_are_bound(self):
        result, disassembly, receipt = gurd_fixture()
        disassembly["methods"][0]["codeSHA256"] = "5" * 64
        with self.assertRaisesRegex(ValueError, "instructionBodyMismatch"):
            build_ledger(result, disassembly, expected_uuid=UUID, receipt=receipt, layout=LAYOUT)
        result, disassembly, receipt = gurd_fixture()
        disassembly["methods"][0]["instructions"][1]["vm"] = "0x1008"
        with self.assertRaisesRegex(ValueError, "instructionCoverageGap|instructionBodyBounds"):
            build_ledger(result, disassembly, expected_uuid=UUID, receipt=receipt, layout=LAYOUT)

    def test_edge_projection_must_come_from_instruction_bytes(self):
        result, disassembly, receipt = gurd_fixture()
        disassembly["methods"][0]["externalControlTransfers"][0]["targetVM"] = "0x1014"
        with self.assertRaisesRegex(ValueError, "edgeProjectionMismatch"):
            build_ledger(result, disassembly, expected_uuid=UUID, receipt=receipt, layout=LAYOUT)

    def test_runtime_and_contract_flags_cannot_be_promoted(self):
        result, disassembly, receipt = gurd_fixture()
        disassembly["methods"][0]["contractValidated"] = True
        with self.assertRaisesRegex(ValueError, "instructionMustRemainTechnicalOnly"):
            build_ledger(result, disassembly, expected_uuid=UUID, receipt=receipt, layout=LAYOUT)

    def test_recipe_batching_preserves_order_under_fixed_action_limit(self):
        entries = [{"vm": f"0x{0x1000 + i * 4:x}", "length": 4} for i in range(40)]
        batches, oversized = _partition_entries(entries)
        self.assertEqual([len(batch) for batch in batches], [32, 8])
        self.assertEqual(oversized, [])
        self.assertEqual([row["vm"] for row in batches[0] + batches[1]],
                         [row["vm"] for row in entries])

    def test_recipe_batching_rejects_oversized_function_without_losing_other_entries(self):
        entries = [{"vm": "0x1000", "length": 8193},
                   {"vm": "0x2000", "length": 8}]
        batches, oversized = _partition_entries(entries)
        self.assertEqual([[row["vm"] for row in batch] for batch in batches], [["0x2000"]])
        self.assertEqual([row["vm"] for row in oversized], ["0x1000"])

    def test_recipe_batching_splits_before_aggregate_body_budget(self):
        entries = [{"vm": f"0x{0x1000 + i * 4:x}", "length": 4096} for i in range(20)]
        batches, oversized = _partition_entries(entries)
        self.assertEqual([sum(row["length"] for row in batch) for batch in batches], [65536, 16384])
        self.assertEqual([len(batch) for batch in batches], [16, 4])
        self.assertEqual(oversized, [])


if __name__ == "__main__":
    unittest.main()
