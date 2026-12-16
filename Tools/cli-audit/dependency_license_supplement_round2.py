#!/usr/bin/env python3
"""Round-2 high-confidence review of the 47 round-1 unresolved artifacts.

Only artifacts with round1 success=false are considered.  Round1 and the
original license report are read-only.  Archives are opaque data; no package
manager, install script, repository code, or build tool is executed.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import re
import shutil
import tarfile
import zipfile
from collections import Counter
from datetime import datetime, timezone
from pathlib import Path, PurePosixPath
from typing import Any, Dict, Iterable, List, Optional, Sequence, Tuple

import dependency_licenses as base
import dependency_license_supplement as supplement

ROUND1 = "build/verification/dependency-license-supplement-round1.json"
CURRENT = "build/verification/dependency-licenses-current.json"
OUTPUT = "build/verification/dependency-license-supplement-round2.json"
DOCUMENTS = "build/verification/dependency-license-documents-supplement-round2"
CACHE = "build/verification/dependency-license-supplement-round2-cache"
ROUND1_SHA256 = "10f3c08ca20338052c46671186f0bd4f0b1291c0ed7a5b064e88ee6030422378"
CURRENT_SHA256 = "cb96efed48cd8411557cf2f49d42365b8f9b1bbb8e1556fc98613192a265b717"
MAX_MEMBER_BYTES = 4 * 1024 * 1024
README_RE = re.compile(r"(?i)(?:^|/)(?:readme|pkg-info)(?:[._-]|$)|\.dist-info/METADATA$|\.egg-info/PKG-INFO$")
CODE_RE = re.compile(r"(?i)\.(?:[cm]?js|mjs|cjs|ts|tsx|jsx)$")
MARKER_RE = re.compile(
    r"(?i)permission is hereby granted|licensed under the apache license|"
    r"gnu general public license|mozilla public license|the mit license|"
    r"redistribution and use in source and binary forms"
)


def utc_now() -> str:
    return datetime.now(timezone.utc).replace(microsecond=0).isoformat()


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def load_json(path: Path) -> Any:
    with path.open("r", encoding="utf-8") as handle:
        return json.load(handle)


def write_json(path: Path, value: Any) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    temporary = path.with_name(f".{path.name}.tmp")
    temporary.write_text(json.dumps(value, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    temporary.replace(path)


def display(path: Path) -> str:
    try:
        return path.relative_to(base.PROJECT_ROOT).as_posix()
    except ValueError:
        return str(path)


def identity_of(artifact: Dict[str, Any]) -> Dict[str, Any]:
    return (artifact.get("packageIdentities") or [{}])[0]


def is_readme(name: str) -> bool:
    base_name = PurePosixPath(name).name
    return bool(
        README_RE.search(name)
        or re.match(r"(?i)^readme(?:[._-].*)?\.(?:md|markdown|rst|txt)$", base_name)
    )


def heading_level(line: str) -> Optional[int]:
    atx = re.match(r"^\s*(#{1,6})\s+", line)
    if atx:
        return len(atx.group(1))
    return None


def extract_license_headings(text: str) -> List[Dict[str, Any]]:
    """Extract sections whose heading ends in License, including 'MIT License'."""
    lines = text.splitlines(keepends=True)
    results: List[Dict[str, Any]] = []
    for index, line in enumerate(lines):
        stripped = line.strip()
        atx = re.match(r"^\s*(#{1,6})\s*(.+?)\s*#*\s*$", line.rstrip("\r\n"))
        setext = (
            re.match(r"^\s*(?:[-=]{3,})\s*$", lines[index + 1])
            if index + 1 < len(lines) and not stripped.startswith("#")
            else None
        )
        title = None
        level = None
        start = index
        body_start = index + 1
        if atx:
            title = atx.group(2).strip()
            level = len(atx.group(1))
        elif setext and re.search(r"(?i)licen[cs]e", stripped):
            title = stripped
            level = 1 if lines[index + 1].lstrip().startswith("=") else 2
            body_start = index + 2
        if not title or not re.search(r"(?i)\blicen[cs]e\b", title):
            continue
        if re.search(r"(?i)license\s+(?:server|key|file|management|usage|api)$", title):
            continue
        end = len(lines)
        for cursor in range(body_start, len(lines)):
            candidate = heading_level(lines[cursor])
            if candidate is not None and candidate <= level:
                end = cursor
                break
            if cursor > body_start and re.match(r"^\s*(?:-{3,}|={3,})\s*$", lines[cursor]):
                previous = lines[cursor - 1].strip() if cursor else ""
                if previous and not re.search(r"^\s*[-*]\s+", previous):
                    # Setext underline belongs to the preceding heading.
                    if cursor >= body_start + 1 and not results:
                        pass
        raw = "".join(lines[start:end])
        markers = base.full_text_markers(raw)
        if not markers:
            continue
        compact = re.sub(r"\s+", " ", raw).strip()
        if len(compact) < 350:
            continue
        results.append({
            "data": raw.encode("utf-8"),
            "line": index + 1,
            "markers": markers,
            "heading": title,
            "derived": True,
            "extraction": "license-heading-section",
        })
    return results[:2]


def comment_block_at(lines: Sequence[str], marker_index: int) -> Optional[Tuple[int, int, str]]:
    def is_comment(line: str) -> bool:
        stripped = line.lstrip()
        return bool(
            stripped.startswith("//")
            or stripped.startswith("/*")
            or stripped.startswith("*")
            or stripped.startswith("#")
        )

    if not is_comment(lines[marker_index]):
        return None
    start = marker_index
    while start > 0 and marker_index - start < 100 and is_comment(lines[start - 1]):
        start -= 1
    end = marker_index + 1
    while end < len(lines) and end - marker_index < 100 and is_comment(lines[end]):
        end += 1
    raw = "".join(lines[start:end])
    if len(raw.encode("utf-8")) < 350 or not base.full_text_markers(raw):
        return None
    return start, end, raw


def extract_embedded_header(text: str) -> Optional[Dict[str, Any]]:
    lines = text.splitlines(keepends=True)
    for index, line in enumerate(lines):
        if not MARKER_RE.search(line):
            continue
        block = comment_block_at(lines, index)
        if not block:
            continue
        start, _end, raw = block
        return {
            "data": raw.encode("utf-8"),
            "line": start + 1,
            "markers": base.full_text_markers(raw),
            "derived": True,
            "extraction": "contiguous-source-comment-block",
        }
    return None


def make_document(candidate: Dict[str, Any], *, artifact: Dict[str, Any], source_url: str,
                  relation: str, source_type: str, scope: str, limitations: List[str]) -> Dict[str, Any]:
    raw = candidate["data"]
    categories = candidate.get("categories") or ["license-text"]
    return {
        "data": raw,
        "categories": categories,
        "sourceType": source_type,
        "sourceUrl": source_url,
        "sourceArchiveUrl": source_url,
        "sourceMemberPath": candidate["memberPath"],
        "sourceLine": candidate.get("line"),
        "sourceMemberSHA256": candidate.get("memberSHA256"),
        "versionRelation": relation,
        "applicabilityScope": scope,
        "derived": bool(candidate.get("derived")),
        "extraction": candidate.get("extraction"),
        "fullTextMarkers": candidate.get("markers") or base.full_text_markers(raw.decode("utf-8", "replace")),
        "limitations": limitations,
    }


def scan_original(artifact: Dict[str, Any]) -> Tuple[List[Dict[str, Any]], Dict[str, Any]]:
    path = Path(base.PROJECT_ROOT) / artifact["archiveCachePath"]
    if not path.is_file():
        raise FileNotFoundError(path)
    actual = sha256_file(path)
    if actual != artifact["artifactSHA256"]:
        raise ValueError("original artifact SHA-256 mismatch")
    candidates: List[Dict[str, Any]] = []
    checks = {
        "originalArchiveSHA256": actual,
        "originalArchiveMembersExamined": 0,
        "readmeLicenseSectionsFound": 0,
        "embeddedSourceHeadersFound": 0,
        "standaloneLegalMembersFound": 0,
        "archiveKind": artifact["manager"],
    }
    if artifact["manager"] == "pip" or zipfile.is_zipfile(path):
        with zipfile.ZipFile(path) as archive:
            for info in archive.infolist():
                if info.is_dir() or info.file_size > MAX_MEMBER_BYTES:
                    continue
                checks["originalArchiveMembersExamined"] += 1
                name = base.normalize_archive_name(info.filename)
                categories = base.legal_categories(name)
                if set(categories) & {"license-text", "notice", "copyright-file"}:
                    checks["standaloneLegalMembersFound"] += 1
                if not is_readme(name):
                    continue
                raw = archive.read(info)
                text = raw.decode("utf-8", "replace")
                for section in extract_license_headings(text):
                    checks["readmeLicenseSectionsFound"] += 1
                    candidates.append({
                        **section,
                        "memberPath": name,
                        "memberSHA256": sha256_bytes(raw),
                        "kind": "readme-section",
                    })
    else:
        with tarfile.open(path, mode="r:*") as archive:
            for member in archive:
                if not member.isfile() or member.size > MAX_MEMBER_BYTES:
                    continue
                checks["originalArchiveMembersExamined"] += 1
                name = base.normalize_archive_name(member.name)
                categories = base.legal_categories(name)
                if set(categories) & {"license-text", "notice", "copyright-file"}:
                    checks["standaloneLegalMembersFound"] += 1
                if not (is_readme(name) or CODE_RE.search(name)):
                    continue
                extracted = archive.extractfile(member)
                if extracted is None:
                    continue
                raw = extracted.read(MAX_MEMBER_BYTES + 1)
                if len(raw) > MAX_MEMBER_BYTES:
                    continue
                text = raw.decode("utf-8", "replace")
                member_sha = sha256_bytes(raw)
                if is_readme(name):
                    for section in extract_license_headings(text):
                        checks["readmeLicenseSectionsFound"] += 1
                        candidates.append({
                            **section,
                            "memberPath": name,
                            "memberSHA256": member_sha,
                            "kind": "readme-section",
                        })
                if CODE_RE.search(name):
                    header = extract_embedded_header(text)
                    if header:
                        checks["embeddedSourceHeadersFound"] += 1
                        candidates.append({
                            **header,
                            "memberPath": name,
                            "memberSHA256": member_sha,
                            "kind": "embedded-source-header",
                        })
    # Prefer README sections over embedded headers, and primary source headers
    # over tests.  Keep at most one of each kind for this focused round.
    readmes = [c for c in candidates if c["kind"] == "readme-section"]
    headers = [c for c in candidates if c["kind"] == "embedded-source-header"]
    headers.sort(key=lambda c: (
        "/test/" in c["memberPath"] or "/tests/" in c["memberPath"] or c["memberPath"].startswith("package/test"),
        c["memberPath"].count("/"),
        c["memberPath"],
    ))
    selected = readmes[:1] + headers[:1] if not readmes else readmes[:1]
    return selected, checks


def audit_exact_sdist(previous: Dict[str, Any]) -> Dict[str, Any]:
    source = previous.get("source") or {}
    relative = source.get("archiveCachePath")
    if not relative:
        return {"performed": False, "reason": "round1 did not retain an exact-version sdist"}
    path = Path(base.PROJECT_ROOT) / relative
    if not path.is_file():
        return {"performed": False, "reason": "sdist cache missing", "path": relative}
    actual = sha256_file(path)
    expected = source.get("archiveSHA256")
    if expected and actual != expected:
        raise ValueError(f"sdist SHA-256 mismatch for {previous['artifactKey']}")
    checks: Dict[str, Any] = {
        "performed": True,
        "path": relative,
        "url": source.get("archiveUrl"),
        "sha256": actual,
        "expectedSHA256": expected,
        "checksumVerification": "matched-round1-record",
        "membersExamined": 0,
        "legalLikeMembers": [],
        "readmeSectionsWithFullText": 0,
        "creditsOrNoticeMembers": [],
    }
    with tarfile.open(path, mode="r:*") as archive:
        for member in archive:
            if not member.isfile() or member.size > MAX_MEMBER_BYTES:
                continue
            checks["membersExamined"] += 1
            name = base.normalize_archive_name(member.name)
            base_name = PurePosixPath(name).name
            categories = set(base.legal_categories(name))
            if categories & {"license-text", "notice", "copyright-file"} or re.search(r"(?i)^credits?(?:[._-]|$)", base_name):
                checks["legalLikeMembers"].append({"path": name, "categories": sorted(categories)})
            if not is_readme(name):
                continue
            extracted = archive.extractfile(member)
            if extracted is None:
                continue
            raw = extracted.read(MAX_MEMBER_BYTES + 1)
            if len(raw) > MAX_MEMBER_BYTES:
                continue
            sections = extract_license_headings(raw.decode("utf-8", "replace"))
            checks["readmeSectionsWithFullText"] += len(sections)
    return checks


def load_tree_observations(path: Optional[Path]) -> Dict[str, Any]:
    if not path or not path.is_file():
        return {}
    rows = load_json(path)
    mapping: Dict[str, Any] = {}
    for row in rows:
        for key in row.get("keys") or []:
            mapping[key] = row
    return mapping


def failure_reason(item: Dict[str, Any], checks: Dict[str, Any],
                   tree: Optional[Dict[str, Any]]) -> Tuple[str, str]:
    source = item.get("source") or {}
    registry = item.get("registry") or {}
    if item.get("latestFallbackLeadOnly"):
        prefix = "exact-version evidence still absent; latest package is retained only as a different-version lead"
    elif source.get("archiveCachePath"):
        prefix = "exact-pinned source archive was inspected; no targeted LICENSE/COPYING/NOTICE or qualifying full-text section was selected"
    elif source.get("commit") and any("404" in str(e.get("error", "")) for e in item.get("errors", [])):
        prefix = "exact registry gitHead exists but source archive/repository returned 404"
    elif not source.get("commit"):
        prefix = "no verified exact-version gitHead/release tag was established"
    else:
        prefix = "exact source text could not be recovered"
    if item["manager"] == "pip":
        detail = "exact wheel and sdist/readme/metadata review found no standalone legal file or qualifying full license section"
        code = "exact-python-artifacts-no-full-text"
    elif tree and not tree.get("error"):
        detail = (
            f"GitHub tree for the same pinned commit contained {tree.get('entries')} entries; "
            f"targeted legal-path hits={len(tree.get('hits') or [])}, truncated={tree.get('truncated')}"
        )
        code = "pinned-tree-and-archive-no-targeted-legal-file"
    elif tree and tree.get("error") and "404" in str(tree.get("error")):
        detail = f"pinned-commit tree/repository returned 404: {tree['error'][:180]}"
        code = "pinned-commit-repository-or-tree-not-found"
    elif source.get("archiveCachePath"):
        detail = (
            "exact pinned source archive was reviewed; GitHub tree cross-check was unavailable: "
            + (str(tree.get("error"))[:180] if tree and tree.get("error") else "no tree observation")
        )
        code = "pinned-archive-reviewed-tree-api-unavailable"
    elif "Repository not found" in json.dumps(source.get("resolutionAttempts") or []):
        detail = "repository is inaccessible or absent; registry SPDX declaration was not accepted as full text"
        code = "repository-not-found-or-inaccessible"
    elif registry.get("repository") and "404" in json.dumps(source.get("resolutionAttempts") or []):
        detail = "repository/tag lookup reported 404; registry SPDX declaration was not accepted as full text"
        code = "repository-or-tag-not-found"
    elif source.get("resolutionAttempts"):
        detail = "exact-version candidate tags were not established; registry license declaration remains only a clue"
        code = "no-exact-version-tag"
    else:
        detail = "no verified repository/commit/release tag was available; registry license declaration remains only a clue"
        code = "no-verified-exact-source-ref"
    return code, prefix + "; " + detail + "."


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--round1", default=ROUND1)
    parser.add_argument("--input", default=CURRENT)
    parser.add_argument("--output", default=OUTPUT)
    parser.add_argument("--documents-dir", default=DOCUMENTS)
    parser.add_argument("--tree-audit", default="/tmp/pinbar-r2-tree-results.json")
    args = parser.parse_args()
    round1_path = Path(base.PROJECT_ROOT) / args.round1
    current_path = Path(base.PROJECT_ROOT) / args.input
    output_path = Path(base.PROJECT_ROOT) / args.output
    documents_root = Path(base.PROJECT_ROOT) / args.documents_dir
    round1 = load_json(round1_path)
    current = load_json(current_path)
    round1_hash = sha256_file(round1_path)
    current_hash = sha256_file(current_path)
    if round1_hash != ROUND1_SHA256:
        raise RuntimeError(f"round1 hash changed; refusing to mix rounds: {round1_hash}")
    if current_hash != CURRENT_SHA256:
        raise RuntimeError(f"current report hash changed: {current_hash}")
    artifact_map = {a["key"]: a for a in current["artifacts"]}
    targets = [i for i in round1["items"] if not i.get("success")]
    if len(targets) != 47:
        raise RuntimeError(f"expected exactly 47 round1 unresolved items, got {len(targets)}")
    tree_map = load_tree_observations(Path(args.tree_audit))
    output_items: List[Dict[str, Any]] = []
    for previous in targets:
        key = previous["artifactKey"]
        artifact = artifact_map[key]
        identity = identity_of(artifact)
        candidates, checks = scan_original(artifact)
        if identity["manager"] == "pip":
            checks["exactSdistAudit"] = audit_exact_sdist(previous)
        tree = tree_map.get(key)
        source = previous.get("source") or {}
        registry = previous.get("registry") or {}
        saved: List[Dict[str, Any]] = []
        artifact_dir = (
            documents_root
            / base.document_package_dir(artifact["manager"], identity["name"])
            / base.safe_component(str(identity["version"]), "unknown-version", 80)
            / base.safe_component(key, "artifact", 100)
        )
        if artifact_dir.exists():
            shutil.rmtree(artifact_dir)
        for index, candidate in enumerate(candidates, 1):
            if candidate["kind"] == "readme-section":
                relation = "same-exact-version-original-artifact"
                source_type = "exact-version-original-readme-license-section"
                scope = "original-artifact-readme-derived-section"
                limitations = [
                    "Derived from the exact audited artifact's README; not a standalone LICENSE file.",
                    "The section is forensic evidence and does not by itself resolve every bundled component or legal obligation.",
                ]
            else:
                relation = "same-exact-version-original-artifact-embedded-header"
                source_type = "exact-version-original-source-comment-header"
                scope = "embedded-source-comment-not-whole-package-conclusion"
                limitations = [
                    "Extracted from a source comment in the exact audited artifact; it may cover that source file or inherited code rather than the whole package.",
                    "This is embedded license text, not a package-wide license determination; bundled components may have separate notices.",
                ]
            document = make_document(
                candidate,
                artifact=artifact,
                source_url=artifact["url"],
                relation=relation,
                source_type=source_type,
                scope=scope,
                limitations=limitations,
            )
            raw = document.pop("data")
            artifact_dir.mkdir(parents=True, exist_ok=True)
            suffix = ".README-license.txt" if candidate["kind"] == "readme-section" else ".source-header.txt"
            output_file = artifact_dir / f"{index:03d}__{base.safe_component(PurePosixPath(candidate['memberPath']).name + suffix, 'legal.txt', 140)}"
            output_file.write_bytes(raw)
            digest = sha256_bytes(raw)
            if sha256_file(output_file) != digest:
                raise OSError(f"document hash verification failed: {output_file}")
            spdx = base.detect_candidates(raw.decode("utf-8", "replace"), declaration_context=True, legal_document=True)
            document.update({
                "documentPath": display(output_file),
                "storagePath": str(output_file),
                "bytes": len(raw),
                "sha256": digest,
                "fullTextCandidate": bool(document["fullTextMarkers"]),
                "detectedSpdxCandidates": spdx,
            })
            saved.append(document)
        code, reason = failure_reason(previous, checks, tree)
        source_urls = [artifact["url"]]
        if registry.get("metadataUrl"):
            source_urls.append(registry["metadataUrl"])
        if source.get("archiveUrl"):
            source_urls.append(source["archiveUrl"])
        if (previous.get("latestFallback") or {}).get("url"):
            source_urls.append(previous["latestFallback"]["url"])
        item = {
            "artifactKey": key,
            "name": identity["name"],
            "version": identity["version"],
            "manager": identity["manager"],
            "packageIdentities": artifact.get("packageIdentities") or [],
            "usages": artifact.get("usages") or [],
            "round1Result": previous.get("result"),
            "round1DocumentPaths": [d.get("documentPath") for d in previous.get("documents") or []],
            "newExactEvidence": bool(saved),
            "result": "exact-text-found-round2" if saved else "still-missing-exact-text-round2",
            "sourceUrls": list(dict.fromkeys(u for u in source_urls if u)),
            "versionRelations": sorted({d["versionRelation"] for d in saved}) or [source.get("relation") or "no-exact-source-relation-established"],
            "sha256": {
                "originalArtifact": artifact.get("artifactSHA256"),
                "pinnedSourceArchive": source.get("archiveSHA256"),
                "documents": {d["documentPath"]: d["sha256"] for d in saved},
            },
            "storagePaths": [d["storagePath"] for d in saved],
            "documentPaths": [d["documentPath"] for d in saved],
            "documents": saved,
            "originalArtifact": {
                "url": artifact.get("url"),
                "archiveCachePath": artifact.get("archiveCachePath"),
                "artifactSHA256": artifact.get("artifactSHA256"),
                "verifiedDownload": artifact.get("verifiedDownload"),
                "checksumVerification": artifact.get("checksumVerification"),
            },
            "pinnedSource": {
                "repository": source.get("repository"),
                "commit": source.get("commit"),
                "relation": source.get("relation"),
                "archiveUrl": source.get("archiveUrl"),
                "archiveSHA256": source.get("archiveSHA256"),
                "archiveCachePath": source.get("archiveCachePath"),
                "packageDirectory": source.get("packageDirectory"),
                "resolutionAttempts": source.get("resolutionAttempts") or [],
            },
            "round2Checks": checks,
            "pinnedTreeAudit": tree,
            "latestFallbackRetainedOnlyAsDifferentVersionLead": previous.get("latestFallback"),
            "failureReasonCode": None if saved else code,
            "failureReason": None if saved else reason,
            "limitations": [] if saved else [reason, "No legal conclusion is made; absent a discovered text file, registry SPDX metadata is not full-text evidence."],
            "legalInterpretation": "Forensic evidence only; license text presence does not establish whole-package licensing or bundled-component coverage.",
        }
        if saved:
            item["limitations"] = [d["limitations"][0] for d in saved]
        output_items.append(item)

    recovered = [i for i in output_items if i["newExactEvidence"]]
    summary = {
        "round1Targets": len(targets),
        "attempted": len(output_items),
        "newExactEvidenceItems": len(recovered),
        "newReadmeSectionItems": sum(any(d["sourceType"] == "exact-version-original-readme-license-section" for d in i["documents"]) for i in recovered),
        "newEmbeddedSourceHeaderItems": sum(any(d["sourceType"] == "exact-version-original-source-comment-header" for d in i["documents"]) for i in recovered),
        "stillMissingExactText": sum(not i["newExactEvidence"] for i in output_items),
        "latestLeadOnlyRemaining": sum(
            not i["newExactEvidence"] and i["round1Result"] == "different-version-latest-lead-only"
            for i in output_items
        ),
        "savedDocumentFiles": sum(len(i["documents"]) for i in output_items),
        "failureReasonCounts": dict(sorted(Counter(i["failureReasonCode"] for i in output_items if not i["newExactEvidence"]).items())),
        "recovered": [{"name": i["name"], "version": i["version"], "sourceType": i["documents"][0]["sourceType"]} for i in recovered],
    }
    report = {
        "schemaVersion": 1,
        "detectorVersion": "dependency-license-supplement-round2-v1",
        "generatedAt": utc_now(),
        "mode": "independent-round2-only-47-round1-unresolved",
        "round1Report": {"path": display(round1_path), "sha256": round1_hash},
        "sourceReport": {"path": display(current_path), "sha256": current_hash},
        "scope": {
            "selection": "round1 items with success=false: 40 still-missing + 7 different-version-latest-lead-only",
            "excluded": "90 round1 successful artifacts were not rescanned or modified",
            "targetCount": 47,
        },
        "methodology": {
            "execution": "Opaque tar/zip reads only; no package manager, setup.py, npm, build or third-party code execution.",
            "round2BlindSpotsChecked": "exact original archive README headings (including '<Name> License'), embedded source comment blocks, legal-like members, pinned source archives, repository.directory, exact refs, and pinned GitHub trees where available.",
            "latestMainPolicy": "No latest/main text was promoted to exact evidence. Existing latest leads remain explicitly different-version.",
            "legalInterpretation": "No legal conclusion; embedded headers and README sections have narrower scope than standalone package LICENSE files.",
            "outputIsolation": "round1, dependency-licenses-current.json, and compliance-ledger.json are never written.",
        },
        "summary": summary,
        "items": output_items,
    }
    write_json(output_path, report)
    print(json.dumps(summary, ensure_ascii=False, indent=2))
    print(f"report={display(output_path)}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
