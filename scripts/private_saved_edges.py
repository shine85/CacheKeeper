"""Build a bounded ledger from consumed, offline method disassembly.

The ledger compares direct branch/call destination bytes with retained receipt
ranges only. It never resolves symbols, function semantics, runtime ABI or host
cache transactions.
"""
import argparse
import collections
import hashlib
import json
import re
from pathlib import Path

HEX64 = re.compile(r"[0-9a-f]{64}")
EDGE_MNEMONICS = frozenset(("b", "bl", "b.cond", "cbz", "cbnz", "tbz", "tbnz"))
RESULT_STATES = frozenset(("collectedWithinDeclaredScope", "collectedWithinDeclaredResumeScope"))


def _need(value, reason):
    if not value:
        raise ValueError(reason)


def _load(path):
    return json.loads(Path(path).read_text(encoding="utf-8"))


def _ranges(result):
    rows = result.get("ranges")
    _need(type(rows) is list and rows, "savedRanges")
    output = []
    for row in rows:
        _need(type(row) is dict, "savedRange")
        start, length, digest = row.get("offset"), row.get("length"), row.get("sha256")
        _need(type(start) is int and 0 <= start <= (1 << 63) - 1, "savedRangeOffset")
        _need(type(length) is int and 0 < length <= 8 * 1024 * 1024, "savedRangeLength")
        _need(type(digest) is str and HEX64.fullmatch(digest), "savedRangeSHA")
        _need(start + length <= result["identity"]["size"], "savedRangeBounds")
        output.append((start, start + length, digest))
    return output


def _instruction_target(row):
    operand = row.get("operands")
    _need(type(operand) is str, "edgeOperands")
    match = re.fullmatch(r"(?:.*?,\s*)?#(0x[0-9a-f]+)", operand)
    return int(match.group(1), 16) if match else None


def _vm_to_file_offset(vm, segments):
    matches = [segment["file_offset"] + vm - segment["vm_address"] for segment in segments
               if segment["vm_address"] <= vm < segment["vm_address"] + segment["file_size"]]
    _need(len(matches) <= 1, "ambiguousVMMapping")
    return matches[0] if matches else None


def _partition_entries(entries, *, action_limit=32, function_limit=8192, aggregate_limit=65536):
    _need(type(action_limit) is int and action_limit > 0 and
          type(function_limit) is int and function_limit > 0 and
          type(aggregate_limit) is int and aggregate_limit > 0, "batchLimits")
    batches, current, current_bytes, oversized = [], [], 0, []
    ordered = sorted(entries, key=lambda row: int(row["vm"], 16))
    for row in ordered:
        if row["length"] > function_limit:
            oversized.append(row)
            continue
        if current and (len(current) == action_limit or current_bytes + row["length"] > aggregate_limit):
            batches.append(current)
            current, current_bytes = [], 0
        current.append(row)
        current_bytes += row["length"]
    if current:
        batches.append(current)
    return batches, oversized


def _resolve_function_entries(targets, starts, text, segments):
    """Keep only exact function starts with a proven following start."""
    from bisect import bisect_left

    entries, unresolved = [], []
    ordered_starts = sorted(starts)
    for target in sorted(targets):
        _need(text["address"] <= target < text["address"] + text["size"], "targetOutsideText")
        _need(_vm_to_file_offset(target, segments) is not None, "auditTargetUnmapped")
        index = bisect_left(ordered_starts, target)
        if index == len(ordered_starts) or ordered_starts[index] != target:
            unresolved.append({"vm": f"0x{target:x}", "reason": "notFunctionStart"})
            continue
        if index + 1 == len(ordered_starts):
            unresolved.append({"vm": f"0x{target:x}", "reason": "nextFunctionBoundaryUnavailable"})
            continue
        entries.append({
            "vm": f"0x{target:x}",
            "offset": _vm_to_file_offset(target, segments),
            "length": ordered_starts[index + 1] - target,
        })
    return entries, unresolved


def _validate_instructions(item, method):
    _need(type(item) is dict and item.get("runtimeABIValidated") is False and
          item.get("contractValidated") is False, "instructionMustRemainTechnicalOnly")
    for name in ("owner", "selector", "classMethod", "implementationVM", "offset", "length", "codeSHA256"):
        _need(item.get(name) == method.get(name), "instructionBodyMismatch")
    if "methodEntryVM" in item:
        _need(item["methodEntryVM"] == method.get("methodEntryVM") and item.get("abi") == method.get("abi"),
              "instructionMetadataMismatch")
    rows = item.get("instructions")
    _need(type(rows) is list and rows, "instructionsMissing")
    parsed, previous = [], None
    for row in rows:
        _need(type(row) is dict and re.fullmatch(r"0x[0-9a-f]+", row.get("vm", "")) and
              re.fullmatch(r"[0-9a-f]{8}", row.get("raw", "")), "instructionShape")
        vm = int(row["vm"], 16)
        _need(vm % 4 == 0 and (previous is None or vm == previous + 4), "instructionCoverageGap")
        parsed.append((vm, row))
        previous = vm
    start, end = method["implementationVM"], method["implementationVM"] + method["length"]
    _need(parsed[0][0] == start and parsed[-1][0] + 4 == end, "instructionBodyBounds")
    code = b"".join(bytes.fromhex(row["raw"]) for _, row in parsed)
    _need(len(code) == method["length"] and hashlib.sha256(code).hexdigest() == method["codeSHA256"],
          "instructionBytesMismatch")
    expected = set()
    for _, row in parsed:
        if row.get("mnemonic") not in EDGE_MNEMONICS:
            continue
        target = _instruction_target(row)
        if target is not None:
            expected.add((row["vm"], row["mnemonic"], f"0x{target:x}"))
    projected = item.get("externalControlTransfers")
    _need(type(projected) is list, "instructionTransfers")
    actual = set()
    for edge in projected:
        _need(type(edge) is dict and edge.get("mnemonic") in EDGE_MNEMONICS and
              re.fullmatch(r"0x[0-9a-f]+", edge.get("targetVM", "")), "edgeProjection")
        actual.add((edge.get("fromVM"), edge["mnemonic"], edge["targetVM"]))
    _need(actual.issubset(expected), "edgeProjectionMismatch")
    return parsed


def _validate_gurd(result, instructions, expected_uuid, receipt, layout):
    _need(result.get("kind") == "cachekeeper.shellPrivateTechnicalReceipt" and
          result.get("state") == "collectedWithinDeclaredScope", "gurdResultKind")
    identity = result.get("identity")
    _need(type(identity) is dict and identity.get("uuid") == expected_uuid and
          re.fullmatch(r"[0-9a-f]{32}", identity.get("uuid", "")), "expectedUUID")
    _need(hashlib.sha256(receipt).hexdigest() == result.get("receiptSHA256"), "gurdReceiptMismatch")
    _need(type(layout) is dict and layout.get("state") == "parsed" and
          layout.get("uuid") == expected_uuid, "gurdReceiptUUID")
    _need(result.get("runtimeABIValidated") is False and result.get("contractValidated") is False,
          "gurdMustRemainTechnicalOnly")
    methods, ranges = {}, _ranges(result)
    for method in result.get("methods", []):
        _need(type(method) is dict and method.get("runtimeABIValidated") is False and
              method.get("contractValidated") is False, "methodMustRemainTechnicalOnly")
        key = (method.get("owner"), method.get("selector"), method.get("classMethod"))
        _need(key[0] and key[1] and type(key[2]) is bool and key not in methods, "methodIdentity")
        _need(type(method.get("implementationVM")) is int and type(method.get("offset")) is int and
              type(method.get("length")) is int and method["length"] > 0 and
              HEX64.fullmatch(method.get("codeSHA256", "")), "methodBytes")
        methods[key] = method
    rows = instructions.get("methods")
    _need(type(rows) is list and len(rows) == len(methods) and instructions.get("bodyCount") == len(rows),
          "methodCountMismatch")
    _need(instructions.get("sourceIdentity") == expected_uuid and instructions.get("runtimeExecuted") is False and
          instructions.get("contractValidated") is False, "instructionIdentity")
    ledger = []
    for item in rows:
        key = (item.get("owner"), item.get("selector"), item.get("classMethod"))
        method = methods.get(key)
        _need(method is not None, "instructionMethodIdentity")
        decoded = _validate_instructions(item, method)
        edges = _edges(decoded, ranges, layout=layout)
        ledger.append(_method_row(method, decoded, edges))
    _need({(row["owner"], row["selector"], row["classMethod"]) for row in ledger} == set(methods),
          "instructionCoverageIncomplete")
    return identity, methods, ranges, ledger


def function_entry_audit(ledger, result_path, instructions_path, receipt_path, *,
                         expected_uuid, seed_selectors):
    """Replay exact retained functionStarts for direct targets inside __text."""
    from bisect import bisect_left
    from device_collection_sources.technical_macho import parse_layout, parse_function_starts
    from private_shell_receipt import _header, parse_receipt

    raw = Path(receipt_path).read_bytes()
    receipt = parse_receipt(raw, profile_id="gurd-current")
    result = _load(result_path)
    instructions = _load(instructions_path)
    _need(result.get("kind") == "cachekeeper.shellPrivateTechnicalReceipt" and
          result.get("state") == "collectedWithinDeclaredScope" and
          result.get("receiptSHA256") == ledger.get("sourceReceiptSHA256"), "auditResultMismatch")
    _need(instructions.get("subject") == "gurd" and
          instructions.get("sourceIdentity") == expected_uuid and
          instructions.get("contractValidated") is False, "auditInstructionIdentity")
    _need(hashlib.sha256(raw).hexdigest() == ledger["sourceReceiptSHA256"], "auditReceiptMismatch")
    header = _header(receipt["ranges"])
    layout = parse_layout(header, receipt["size"])
    _need(layout["uuid"] == expected_uuid == ledger["sourceUUID"], "auditUUIDMismatch")
    table = layout["function_starts"]
    _need(table is not None and 0 < table["length"] <= 8 * 1024 * 1024, "auditFunctionStartsUnavailable")
    table_rows = [(offset, data) for offset, data in receipt["ranges"]
                  if offset == table["offset"] and len(data) == table["length"]]
    _need(len(table_rows) == 1, "auditFunctionStartsNotRetained")
    table = parse_function_starts(table_rows[0][1], layout)["starts"]
    text = next(row for row in layout["sections"]
                if row["segment"] == "__TEXT" and row["name"] == "__text" and not row["zero_fill"])
    segments = layout["segments"]
    seeds = set(seed_selectors)
    _need(seeds and all(type(value) is tuple and len(value) == 2 and
                        all(isinstance(part, str) and part for part in value) for value in seeds),
          "auditSeedSelectors")
    methods = {(row["owner"], row["selector"]) for row in ledger["methods"]}
    _need(seeds <= methods, "auditSeedNotInConsumedCatalog")
    candidates = collections.defaultdict(set)
    for method in ledger["methods"]:
        seed = (method["owner"], method["selector"])
        if seed not in seeds:
            continue
        for edge in method["directTransfers"]:
            target = int(edge["targetVM"], 16)
            if not text["address"] <= target < text["address"] + text["size"]:
                continue
            _need(_vm_to_file_offset(target, segments) is not None, "auditTargetUnmapped")
            candidates[target].add(f"{method['owner']}|{method['selector']}")
    entries, unresolved = _resolve_function_entries(
        candidates, table, text,
        layout["segments"],
    )
    for entry in entries:
        entry.update(fromSelectors=sorted(candidates[int(entry["vm"], 16)]),
                     ownerOrSymbolResolved=False, runtimeABIValidated=False, contractValidated=False)
    for item in unresolved:
        item["fromSelectors"] = sorted(candidates[int(item["vm"], 16)])
    batches, oversized_rows = _partition_entries(entries)
    oversized = [row["vm"] for row in oversized_rows]
    action_capacity_fits = not oversized_rows
    return {
        "schemaVersion": 1, "kind": "cachekeeper.savedFunctionEntryAudit", "subject": "gurd",
        "uuid": expected_uuid, "receiptSHA256": hashlib.sha256(raw).hexdigest(),
        "functionStartsRangeSHA256": hashlib.sha256(table_rows[0][1]).hexdigest(),
        "seedSelectors": sorted(f"{owner}|{selector}" for owner, selector in seeds),
        "candidateTargetCount": len(candidates),
        "targetAddresses": [f"0x{target:x}" for target in sorted(candidates)],
        "exactEntryWithNextCount": len(entries), "resolvedEntries": entries, "unresolvedTargets": unresolved,
        "totalBodyBytes": sum(row["length"] for row in entries),
        "exceedsPerFunctionBudget": any(row["length"] > 8192 for row in entries),
        "exceedsAggregateFunctionBudget": sum(row["length"] for row in entries) > 65536,
        "exceedsRecipeActionLimit": any(len(batch) > 32 for batch in batches),
        "oversizedFunctionTargets": oversized,
        "batchesFitCurrentReaderLimits": action_capacity_fits,
        "batches": [{"targetVMs": [row["vm"] for row in batch],
                     "bodyBytes": sum(row["length"] for row in batch)} for batch in batches],
        "deviceExecuted": False, "runtimeABIValidated": False, "contractValidated": False,
    }

def _validate_qq(result, instructions, expected_uuid, resume_receipt, baseline_receipt):
    _need(result.get("kind") == "cachekeeper.shellPrivateTechnicalResume" and
          result.get("state") == "collectedWithinDeclaredResumeScope", "qqResultKind")
    _need(result.get("runtimeABIValidated") is False and result.get("contractValidated") is False and
          result.get("processExit") == 0 and result.get("resumeState") == "collectedWithinDeclaredScope",
          "qqMustRemainTechnicalOnly")
    _need(hashlib.sha256(resume_receipt).hexdigest() == result.get("resumeReceiptSHA256"), "resumeReceiptMismatch")
    _need(hashlib.sha256(baseline_receipt).hexdigest() == result.get("sourceReceiptSHA256"),
          "resumeBaselineReceiptMismatch")
    methods = {}
    for method in result.get("methods", []):
        key = (method.get("owner"), method.get("selector"), method.get("classMethod"))
        _need(key[0] == "SDImageCache" and key[1] and type(key[2]) is bool and key not in methods and
              method.get("bodyRetained") is True and method.get("boundarySource") == "savedFunctionStarts" and
              method.get("metadataStability") == "beforeAndAfterDigestChecks" and
              method.get("runtimeABIValidated") is False and method.get("contractValidated") is False,
              "resumeMethodEvidence")
        _need(type(method.get("offset")) is int and type(method.get("length")) is int and method["length"] > 0 and
              HEX64.fullmatch(method.get("codeSHA256", "")), "resumeMethodBytes")
        methods[key] = method
    _need(len(methods) == 10, "resumeMethodCoverage")
    _need(instructions.get("sourceIdentity") == expected_uuid and instructions.get("runtimeExecuted") is False and
          instructions.get("contractValidated") is False and instructions.get("bodyCount") == 10 and
          len(instructions.get("methods", [])) == 10, "instructionIdentity")
    ledger = []
    for item in instructions["methods"]:
        key = (item.get("owner"), item.get("selector"), item.get("classMethod"))
        method = methods.get(key)
        _need(method is not None, "resumeInstructionMethodIdentity")
        decoded = _validate_instructions(item, method)
        ledger.append(_method_row(method, decoded, _edges(decoded, None)))
    _need({(row["owner"], row["selector"], row["classMethod"]) for row in ledger} == set(methods),
          "resumeInstructionCoverage")
    return None, methods, [], None, ledger


def _edges(instructions, retained_ranges, *, layout=None):
    edges = []
    for _, row in instructions:
        if row.get("mnemonic") not in EDGE_MNEMONICS:
            continue
        target = _instruction_target(row)
        if target is None:
            continue
        _need(target % 4 == 0, "edgeTargetAlignment")
        file_offset = _vm_to_file_offset(target, layout["segments"]) if layout is not None else None
        matching = ([item for item in retained_ranges or [] if item[0] <= file_offset < item[1]]
                    if file_offset is not None else [])
        relation = ("insideRetainedByteRange" if matching else "mappedButNotRetained") \
            if file_offset is not None else "notCompared"
        edges.append({
            "sourceVM": row["vm"], "mnemonic": row["mnemonic"], "targetVM": f"0x{target:x}",
            "targetFileOffset": file_offset,
            "targetByteRelation": relation, "matchingRetainedRangeSHA256": matching[0][2] if matching else None,
            "targetFunctionBoundaryValidated": False, "targetOwnerOrSymbolResolved": False,
            "runtimeABIValidated": False, "contractValidated": False,
        })
    return edges


def _method_row(method, instructions, edges):
    return {
        "owner": method["owner"], "selector": method["selector"], "classMethod": method["classMethod"],
        "implementationVM": f"0x{method['implementationVM']:x}", "bodySHA256": method["codeSHA256"],
        "declaredBodyBytes": method["length"], "instructionCount": len(instructions),
        "instructionCoverage": "contiguousWithinDeclaredBodyRange", "directTransfers": edges,
        "runtimeABIValidated": False, "contractValidated": False,
    }


def build_ledger(result, instructions, *, expected_uuid, receipt, baseline_receipt=None, layout=None):
    _need(type(result) is dict and type(instructions) is dict and type(receipt) is bytes, "inputShape")
    subject = instructions.get("subject")
    if result.get("kind") == "cachekeeper.shellPrivateTechnicalReceipt":
        _need(subject == "gurd", "gurdSubject")
        _need(layout is not None, "gurdLayoutRequired")
        identity, methods, ranges, ledger = _validate_gurd(result, instructions, expected_uuid, receipt, layout)
        baseline_digest = resume_digest = None
    elif result.get("kind") == "cachekeeper.shellPrivateTechnicalResume":
        _need(subject == "qq" and type(baseline_receipt) is bytes, "qqSubjectOrBaseline")
        identity, methods, ranges, layout, ledger = _validate_qq(
            result, instructions, expected_uuid, receipt, baseline_receipt)
        baseline_digest = result["sourceReceiptSHA256"]
        resume_digest = result["resumeReceiptSHA256"]
    else:
        raise ValueError("resultKind")
    return {
        "schemaVersion": 1, "kind": "cachekeeper.savedDirectEdgeLedger", "subject": subject,
        "sourceUUID": expected_uuid, "sourceHeaderSHA256": identity.get("headerSHA256") if identity else None,
        "sourceReceiptSHA256": hashlib.sha256(receipt).hexdigest(),
        "sourceBaselineReceiptSHA256": baseline_digest, "sourceResumeReceiptSHA256": resume_digest,
        "methodCount": len(ledger), "directTransferCount": sum(len(row["directTransfers"]) for row in ledger),
        "retainedDirectTargetCount": sum(edge["targetByteRelation"] == "insideRetainedByteRange"
                                         for row in ledger for edge in row["directTransfers"]),
        "methods": ledger, "runtimeExecuted": False, "runtimeABIValidated": False, "contractValidated": False,
        "limitations": [
            "A retained byte-range destination is only a coverage relation; it may be data or a literal.",
            "Only saved direct branch/call targets are listed; an in-range address is not a function-start proof.",
            "Indirect calls, imports, symbols, receivers, ownership, queues and host transactions remain unknown.",
        ],
    }


def build_from_paths(result_path, instructions_path, receipt_path, *, expected_uuid, baseline_receipt_path=None):
    from device_collection_sources.technical_macho import parse_layout
    from private_shell_receipt import _header, parse_receipt
    receipt = Path(receipt_path).read_bytes()
    if Path(result_path).name == "gurd-after-consumed.json":
        parsed = parse_receipt(receipt, profile_id="gurd-current")
        layout = parse_layout(_header(parsed["ranges"]), parsed["size"])
    else:
        layout = None
    return build_ledger(
        _load(result_path), _load(instructions_path), expected_uuid=expected_uuid,
        receipt=receipt, layout=layout,
        baseline_receipt=Path(baseline_receipt_path).read_bytes() if baseline_receipt_path else None)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--result", required=True, type=Path)
    parser.add_argument("--instructions", required=True, type=Path)
    parser.add_argument("--receipt", required=True, type=Path)
    parser.add_argument("--baseline-receipt", type=Path)
    parser.add_argument("--function-entry-audit", action="store_true",
                        help="Gurd only: audit selected direct targets against the saved functionStarts table")
    parser.add_argument("--seed-selector", action="append", default=[])
    parser.add_argument("--ledger", type=Path,
                        help="Existing receipt-bound ledger required for --function-entry-audit")
    parser.add_argument("--seed-owners-selectors", action="append", default=[],
                        help="Gurd only: exact 'Owner|selector' seed; repeat for multiple methods")
    parser.add_argument("--profile", choices=("gurd-current",), default="gurd-current")
    parser.add_argument("--uuid", required=True)
    parser.add_argument("--output", required=True, type=Path)
    args = parser.parse_args()
    if args.function_entry_audit:
        if args.profile != "gurd-current":
            parser.error("function-entry audit is Gurd-only")
        if not args.seed_owners_selectors:
            parser.error("--function-entry-audit requires one or more --seed-owners-selectors")
        result_path = args.result
        instructions_path = args.instructions
        receipt_path = args.receipt
        result, instructions = _load(result_path), _load(instructions_path)
        ledger = build_ledger(result, instructions, expected_uuid=args.uuid,
                              receipt=receipt_path.read_bytes(),
                              baseline_receipt=args.baseline_receipt.read_bytes() if args.baseline_receipt else None)
        seeds = []
        for value in args.seed_owners_selectors:
            owner, separator, selector = value.partition("|")
            if not separator or not owner or not selector:
                parser.error("--seed-owners-selectors must be Owner|selector")
            seeds.append((owner, selector))
        audit = function_entry_audit(ledger, result_path, instructions_path, receipt_path,
                                     expected_uuid=args.uuid, seed_selectors=seeds)
        args.output.write_text(json.dumps(audit, ensure_ascii=False, indent=2) + "\n",
                               encoding="utf-8", newline="\n")
        output = audit
    else:
        output = build_from_paths(args.result, args.instructions, args.receipt, expected_uuid=args.uuid,
                                  baseline_receipt_path=args.baseline_receipt)
        args.output.write_text(json.dumps(output, ensure_ascii=False, indent=2) + "\n",
                               encoding="utf-8", newline="\n")
    print(json.dumps({"kind": output["kind"], "subject": output["subject"],
                      "methods": output.get("methodCount"),
                      "directTransfers": output.get("directTransferCount"),
                      "exactEntryWithNextCount": output.get("exactEntryWithNextCount"),
                      "totalBodyBytes": output.get("totalBodyBytes"),
                      "exceedsRecipeActionLimit": output.get("exceedsRecipeActionLimit"),
                      "runtimeABIValidated": False, "contractValidated": False}, ensure_ascii=False))
