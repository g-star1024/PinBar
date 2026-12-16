#!/usr/bin/env python3
"""Independent read-only verification for supplement round 2.

Checks exact 47-item scope, non-conflict with round1 (including all round1
document hashes), round2 path containment, source-member hashes, and summary
counts.  Does not modify either report or any evidence document.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import re
import tarfile
import zipfile
from pathlib import Path, PurePosixPath
from typing import Any, Dict, List

import dependency_licenses as base

ROUND1_SHA256 = "10f3c08ca20338052c46671186f0bd4f0b1291c0ed7a5b064e88ee6030422378"
HISTORICAL_CURRENT_SHA256 = "cb96efed48cd8411557cf2f49d42365b8f9b1bbb8e1556fc98613192a265b717"


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def load(path: Path) -> Any:
    return json.loads(path.read_text(encoding="utf-8"))


def resolve_project_path(value: str) -> Path:
    path = Path(value)
    return path if path.is_absolute() else base.PROJECT_ROOT / path


def normalized_member(name: str) -> str:
    return base.normalize_archive_name(name)


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--round1", default="build/verification/dependency-license-supplement-round1.json")
    parser.add_argument("--round2", default="build/verification/dependency-license-supplement-round2.json")
    parser.add_argument("--current", default="build/verification/dependency-licenses-current.json")
    parser.add_argument("--round2-documents", default="build/verification/dependency-license-documents-supplement-round2")
    parser.add_argument("--output", default="build/verification/dependency-license-supplement-round2-verification.json")
    args = parser.parse_args()
    round1_path = resolve_project_path(args.round1)
    round2_path = resolve_project_path(args.round2)
    current_path = resolve_project_path(args.current)
    docs_root = resolve_project_path(args.round2_documents).resolve()
    round1 = load(round1_path)
    round2 = load(round2_path)
    current = load(current_path)
    errors: List[str] = []

    if sha256_file(round1_path) != ROUND1_SHA256:
        errors.append("round1 report SHA-256 changed")
    current_report_sha256 = sha256_file(current_path)
    current_hash_is_historical = current_report_sha256 == HISTORICAL_CURRENT_SHA256
    if round2["round1Report"]["sha256"] != sha256_file(round1_path):
        errors.append("round2 does not reference actual round1 hash")
    if round2["sourceReport"]["sha256"] != HISTORICAL_CURRENT_SHA256:
        errors.append("round2 does not preserve the historical source-report hash")

    round1_by_key = {i["artifactKey"]: i for i in round1["items"]}
    expected = {k for k, i in round1_by_key.items() if not i.get("success")}
    excluded = set(round1_by_key) - expected
    current_by_key = {a["key"]: a for a in current["artifacts"]}
    items = round2["items"]
    actual_keys = [i["artifactKey"] for i in items]
    actual = {i["artifactKey"]: i for i in items}
    if len(actual) != len(actual_keys):
        errors.append("duplicate artifactKey in round2")
    if len(items) != 47 or expected != set(actual):
        errors.append(f"round2 scope mismatch expected=47 actual={len(items)} missing={len(expected-set(actual))} extra={len(set(actual)-expected)}")
    if excluded & set(actual):
        errors.append("round2 contains round1-successful artifacts")

    # Verify every round1 document, not only the 47 targets, to prove that
    # generating round2 did not alter or remove prior evidence.
    round1_document_count = 0
    for previous in round1["items"]:
        for document in previous.get("documents") or []:
            round1_document_count += 1
            path = resolve_project_path(document["storagePath"])
            if not path.is_file():
                errors.append(f"round1 document missing: {path}")
            elif sha256_file(path) != document["sha256"]:
                errors.append(f"round1 document hash changed: {path}")

    exact_count = 0
    missing_count = 0
    document_count = 0
    source_member_cache: Dict[str, Dict[str, bytes]] = {}
    for key, item in actual.items():
        previous = round1_by_key.get(key)
        artifact = current_by_key.get(key)
        if not previous or not artifact:
            continue
        identity = artifact["packageIdentities"][0]
        if item["name"] != identity["name"] or item["version"] != identity["version"] or item["manager"] != identity["manager"]:
            errors.append(f"{key}: exact name/version/manager mismatch")
        if item.get("round1Result") != previous.get("result"):
            errors.append(f"{key}: round1 result changed in round2 record")
        if item.get("round1DocumentPaths") != [d.get("documentPath") for d in previous.get("documents") or []]:
            errors.append(f"{key}: round1 document lineage mismatch")
        original_path = resolve_project_path(artifact["archiveCachePath"])
        if not original_path.is_file():
            errors.append(f"{key}: original artifact missing")
        elif sha256_file(original_path) != artifact["artifactSHA256"]:
            errors.append(f"{key}: original artifact SHA-256 mismatch")
        if not item.get("sourceUrls"):
            errors.append(f"{key}: sourceUrls missing")
        if item.get("newExactEvidence"):
            exact_count += 1
            if not item.get("documents"):
                errors.append(f"{key}: exact evidence flag without documents")
        else:
            missing_count += 1
            if item.get("documents"):
                errors.append(f"{key}: missing item unexpectedly has round2 documents")
            if not item.get("failureReason") or not item.get("failureReasonCode"):
                errors.append(f"{key}: failure reason/code missing")
        for document in item.get("documents") or []:
            document_count += 1
            for field in ("sourceUrl", "sourceMemberPath", "versionRelation", "sha256", "documentPath", "storagePath", "limitations"):
                if not document.get(field):
                    errors.append(f"{key}: document field missing {field}")
            relation = str(document.get("versionRelation", ""))
            if relation.startswith("different-version-") or "latest" in relation or "main" in relation:
                errors.append(f"{key}: non-exact relation promoted as round2 evidence: {relation}")
            path = Path(document["storagePath"]).resolve()
            try:
                path.relative_to(docs_root)
            except ValueError:
                errors.append(f"{key}: round2 document outside round2 root: {path}")
            if path.exists() and path.is_file():
                if sha256_file(path) != document["sha256"]:
                    errors.append(f"{key}: round2 document SHA-256 mismatch {path}")
                if path.stat().st_size != document["bytes"]:
                    errors.append(f"{key}: round2 document size mismatch {path}")
            else:
                errors.append(f"{key}: round2 document missing {path}")
            if document.get("documentPath") != path.relative_to(base.PROJECT_ROOT).as_posix():
                errors.append(f"{key}: documentPath/storagePath mismatch")
            # For the two derived evidence forms, verify the cited original
            # member bytes still hash to sourceMemberSHA256.
            if document.get("sourceMemberSHA256") and original_path.is_file():
                cache_key = str(original_path)
                if cache_key not in source_member_cache:
                    members: Dict[str, bytes] = {}
                    try:
                        if zipfile.is_zipfile(original_path):
                            with zipfile.ZipFile(original_path) as archive:
                                for info in archive.infolist():
                                    if not info.is_dir() and info.file_size <= 8 * 1024 * 1024:
                                        members[normalized_member(info.filename)] = archive.read(info)
                        else:
                            with tarfile.open(original_path, mode="r:*") as archive:
                                for member in archive:
                                    if member.isfile() and member.size <= 8 * 1024 * 1024:
                                        extracted = archive.extractfile(member)
                                        if extracted:
                                            members[normalized_member(member.name)] = extracted.read()
                    except Exception as exc:
                        errors.append(f"{key}: cannot independently read original members: {exc}")
                    source_member_cache[cache_key] = members
                raw_member = source_member_cache[cache_key].get(document["sourceMemberPath"])
                if raw_member is None:
                    errors.append(f"{key}: cited source member absent: {document['sourceMemberPath']}")
                elif hashlib.sha256(raw_member).hexdigest() != document["sourceMemberSHA256"]:
                    errors.append(f"{key}: source member SHA-256 mismatch")
                elif path.is_file() and path.read_bytes() not in raw_member:
                    errors.append(f"{key}: extracted document bytes are not a contiguous part of cited source member")

    summary = round2["summary"]
    if summary["round1Targets"] != 47 or summary["attempted"] != 47:
        errors.append("summary target/attempt count is not 47")
    if summary["newExactEvidenceItems"] != exact_count:
        errors.append("summary recovered count mismatch")
    if summary["stillMissingExactText"] != missing_count:
        errors.append("summary missing count mismatch")
    if summary["savedDocumentFiles"] != document_count:
        errors.append("summary document count mismatch")

    result = {
        "ok": not errors,
        "round1Targets": len(expected),
        "round2Items": len(items),
        "round1SuccessfulExcluded": len(excluded),
        "newExactEvidenceItems": exact_count,
        "stillMissingExactText": missing_count,
        "round2Documents": document_count,
        "round1DocumentsRechecked": round1_document_count,
        "round1SHA256": sha256_file(round1_path),
        "currentSHA256": current_report_sha256,
        "currentHashIsHistoricalBeforeCatalogRefresh": current_hash_is_historical,
        "artifactIdentityAndArchiveHashesChecked": len(actual),
        "errors": errors[:100],
        "errorCount": len(errors),
    }
    output_path = resolve_project_path(args.output)
    output_path.parent.mkdir(parents=True, exist_ok=True)
    output_path.write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(json.dumps(result, ensure_ascii=False, indent=2))
    return 0 if not errors else 1


if __name__ == "__main__":
    raise SystemExit(main())
