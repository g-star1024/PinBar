#!/usr/bin/env python3
"""Read-only structural and hash verification for supplement round 1."""

from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
from typing import Any, Dict, List

import dependency_licenses as base


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--input", default="build/verification/dependency-licenses-current.json")
    parser.add_argument("--supplement", default="build/verification/dependency-license-supplement-round1.json")
    parser.add_argument("--expected-input-sha256", default=None, help="Optional historical report hash; when set, equality is required")
    parser.add_argument("--expected-ledger-sha256", default=None, help="Optional historical ledger hash; when set, equality is required")
    args = parser.parse_args()
    input_path = Path(base.PROJECT_ROOT) / args.input
    supplement_path = Path(base.PROJECT_ROOT) / args.supplement
    ledger_path = Path(base.PROJECT_ROOT) / "build/verification/compliance-ledger.json"
    source = json.loads(input_path.read_text(encoding="utf-8"))
    supplement = json.loads(supplement_path.read_text(encoding="utf-8"))
    expected = {a["key"]: a for a in source["artifacts"] if not a.get("hasLicenseText")}
    items = supplement["items"]
    actual = {i["artifactKey"]: i for i in items}
    errors: List[str] = []
    if len(items) != len(actual):
        errors.append("duplicate artifactKey in supplement")
    if set(expected) != set(actual):
        errors.append(f"key coverage mismatch missing={set(expected)-set(actual)} extra={set(actual)-set(expected)}")
    if args.expected_input_sha256 and sha256(input_path) != args.expected_input_sha256:
        errors.append("dependency-licenses-current.json differs from explicitly expected historical hash")
    if args.expected_ledger_sha256 and sha256(ledger_path) != args.expected_ledger_sha256:
        errors.append("compliance-ledger.json differs from explicitly expected historical hash")
    historical_source_sha256 = supplement["sourceReport"].get("sha256")
    source_hash_is_historical = historical_source_sha256 != sha256(input_path)

    document_count = 0
    exact_count = 0
    latest_only_count = 0
    missing_count = 0
    for key, item in actual.items():
        artifact = expected[key]
        identity = artifact["packageIdentities"][0]
        for field, expected_value in (
            ("manager", identity["manager"]), ("name", identity["name"]), ("version", identity["version"])
        ):
            if item.get(field) != expected_value:
                errors.append(f"{key}: {field} mismatch")
        if not item.get("sourceUrls"):
            errors.append(f"{key}: sourceUrls missing")
        if not item.get("limitations") and item.get("documents"):
            errors.append(f"{key}: limitations missing")
        docs = item.get("documents") or []
        if not docs:
            missing_count += 1
        if item.get("success"):
            exact_count += 1
        if item.get("latestFallbackLeadOnly"):
            latest_only_count += 1
        for document in docs:
            document_count += 1
            for field in ("sourceUrl", "sourceMemberPath", "versionRelation", "sha256", "documentPath", "storagePath", "limitations"):
                if not document.get(field):
                    errors.append(f"{key}: document {field} missing")
            path = Path(document["storagePath"])
            if not path.is_file():
                errors.append(f"{key}: document missing {path}")
                continue
            if sha256(path) != document["sha256"]:
                errors.append(f"{key}: document hash mismatch {path}")
            if path.stat().st_size != document["bytes"]:
                errors.append(f"{key}: document size mismatch {path}")
            if str(path).startswith("/") and base.PROJECT_ROOT not in path.parents:
                errors.append(f"{key}: document outside project {path}")
            relation = str(document.get("versionRelation", ""))
            if relation.startswith("different-version-") and "latest" not in relation:
                errors.append(f"{key}: ambiguous different-version relation")
            if not relation.startswith("different-version-") and "latest" in str(document.get("sourceType", "")):
                errors.append(f"{key}: latest document mislabeled as exact")
        original_path = Path(base.PROJECT_ROOT) / artifact["archiveCachePath"]
        if not original_path.is_file() or sha256(original_path) != artifact["artifactSHA256"]:
            errors.append(f"{key}: original artifact cache missing/hash mismatch")

    summary = supplement["summary"]
    if summary["attempted"] != len(expected):
        errors.append("summary attempted mismatch")
    if summary["savedDocumentFiles"] != document_count:
        errors.append("summary document count mismatch")
    if summary["successfulWithExactVersionOrSameVersionFamilyDocument"] != exact_count:
        errors.append("summary exact success count mismatch")
    if summary["differentVersionLatestLeadOnly"] != latest_only_count:
        errors.append("summary latest-only count mismatch")
    if summary["stillMissingNoDocumentEvenAsDifferentVersionLead"] != missing_count:
        errors.append("summary missing count mismatch")

    result: Dict[str, Any] = {
        "ok": not errors,
        "expectedMissingAtStart": len(expected),
        "items": len(items),
        "documents": document_count,
        "exactOrSameVersionFamilyItems": exact_count,
        "latestOnlyItems": latest_only_count,
        "noDocumentItems": missing_count,
        "inputSHA256": sha256(input_path),
        "historicalSourceReportSHA256": historical_source_sha256,
        "sourceHashIsHistoricalAfterEvidenceRefresh": source_hash_is_historical,
        "ledgerSHA256": sha256(ledger_path),
        "errors": errors[:100],
        "errorCount": len(errors),
    }
    print(json.dumps(result, ensure_ascii=False, indent=2))
    return 0 if not errors else 1


if __name__ == "__main__":
    raise SystemExit(main())
