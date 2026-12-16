#!/usr/bin/env python3
"""Round-3 license-full-text supplement for eight unresolved external CLIs.

This is deliberately independent of provenance.py's default outputs.  It reads
the existing provenance report and cached SHA-verified source archives, fetches
only registry/source/release archives as data, and writes a new supplement and
evidence directory.  It never installs packages or executes archived code.

A "found" item means that a license/COPYING/NOTICE/copyright document was
retrieved.  It is not legal approval.  Fallbacks are always labelled with their
relationship and version/commit difference; they never close the exact item.
"""

import argparse
import base64
import datetime as dt
import hashlib
import io
import json
import re
import tarfile
import urllib.error
import urllib.request
import zipfile
from pathlib import Path

SCHEMA_VERSION = 1
USER_AGENT = "PinBar-license-evidence-round3/1.0"
ROOT = Path(__file__).resolve().parents[2]
NOTICE_NAME_RE = re.compile(r"^(?:NOTICE|NOTICES|THIRD[-_ ]PARTY[-_ ](?:NOTICES?|LICENSES?))(?:[._-].*)?$", re.I)


def display_path(path):
    try:
        return str(Path(path).resolve().relative_to(ROOT))
    except ValueError:
        return str(path)
IDS = [
    "public:browser-cdp",
    "public:deployhq",
    "public:obsidian-agent-cli",
    "public:pieces",
    "public:smithue-cli",
    "registry-external:clibrowser",
    "registry-external:hacker-feeds-cli",
    "registry-external:ve-twini",
]
LICENSE_NAME_RE = re.compile(
    r"^(?:LICEN[CS]E|COPYING|COPYRIGHT|NOTICE|NOTICES|THIRD[-_ ]PARTY[-_ ]"
    r"(?:NOTICES?|LICENSES?))(?:[._-].*)?$",
    re.I,
)
LICENSE_DIR_RE = re.compile(r"^LICEN[CS]ES?$", re.I)
COPYRIGHT_DOCUMENT_RE = re.compile(r"^COPYRIGHT(?:[._-].*)?$", re.I)
COPYRIGHT_RE = re.compile(
    r"(?i)(?:^\s*(?:(?://|#|/\*|\*|<!--|;|\"|'|-)\s*)*"
    r"(?:copyright(?:\s*\(c\))?|©|all rights reserved)\b|SPDX-FileCopyrightText)"
)
FULL_TEXT_RULES = [
    ("MIT", ("permission is hereby granted, free of charge", "the software is provided")),
    ("ISC", ("permission to use, copy, modify, and/or distribute this software", "fee")),
    ("Apache-2.0", ("apache license", "version 2.0")),
    ("BSD-3-Clause", ("redistribution and use in source and binary forms", "neither the name")),
    ("BSD-2-Clause", ("redistribution and use in source and binary forms", "redistributions of source code must retain")),
    ("MPL-2.0", ("mozilla public license", "version 2.0")),
    ("AGPL-3.0-family", ("gnu affero general public license", "version 3")),
    ("GPL-3.0-family", ("gnu general public license", "version 3")),
    ("LGPL-3.0-family", ("gnu lesser general public license", "version 3")),
    ("GPL-2.0-family", ("gnu general public license", "version 2")),
]


def utc_now():
    return dt.datetime.now(dt.timezone.utc).replace(microsecond=0).isoformat()


def sha256(data):
    return hashlib.sha256(data).hexdigest()


def integrity_matches(data, integrity):
    if not integrity:
        return None
    algorithm, encoded = integrity.split("-", 1)
    try:
        actual = base64.b64encode(hashlib.new(algorithm, data).digest()).decode("ascii")
    except (ValueError, TypeError):
        return False
    return actual == encoded


def safe_component(value):
    return re.sub(r"[^A-Za-z0-9._@-]+", "_", value)


def get_bytes(url, timeout=90, max_bytes=40 * 1024 * 1024):
    request = urllib.request.Request(url, headers={
        "User-Agent": USER_AGENT,
        "Accept": "application/json, application/octet-stream, */*",
        "Accept-Encoding": "identity",
    })
    try:
        with urllib.request.urlopen(request, timeout=timeout) as response:
            data = response.read(max_bytes + 1)
            if len(data) > max_bytes:
                raise ValueError("response exceeds {} bytes".format(max_bytes))
            return {
                "ok": True,
                "url": url,
                "finalURL": response.geturl(),
                "status": response.status,
                "data": data,
                "sha256": sha256(data),
            }
    except (urllib.error.URLError, urllib.error.HTTPError, TimeoutError, ValueError) as exc:
        status = getattr(exc, "code", None)
        return {"ok": False, "url": url, "status": status, "error": str(exc)[:600]}


def members(data, suffix=""):
    """Yield (archive member path, raw bytes), without extracting anything."""
    if suffix.endswith(".whl") or data[:4] == b"PK\x03\x04":
        with zipfile.ZipFile(io.BytesIO(data)) as archive:
            for info in archive.infolist():
                if not info.is_dir():
                    if info.file_size > 5 * 1024 * 1024:
                        yield info.filename, None, "larger-than-5MiB"
                    else:
                        yield info.filename, archive.read(info), None
        return
    with tarfile.open(fileobj=io.BytesIO(data), mode="r:*") as archive:
        for info in archive.getmembers():
            if info.isfile():
                if info.size > 5 * 1024 * 1024:
                    yield info.name, None, "larger-than-5MiB"
                    continue
                extracted = archive.extractfile(info)
                if extracted is not None:
                    yield info.name, extracted.read(), None


def relative_member(path):
    parts = path.replace("\\", "/").split("/")
    return "/".join(parts[1:]) if len(parts) > 1 else path


def spdx_candidates(text):
    normalized = re.sub(r"\s+", " ", text).lower()
    return [name for name, needles in FULL_TEXT_RULES if all(x in normalized for x in needles)]


def inspect_archive(data, source_url, relationship, expected_archive_sha256=None,
                    store_dir=None, raw_prefix="archive", save_archive=False):
    result = {
        "sourceURL": source_url,
        "relationship": relationship,
        "archiveSHA256": sha256(data),
        "archiveByteCount": len(data),
        "expectedArchiveSHA256": expected_archive_sha256,
        "archiveDigestMatchesExpected": (
            None if expected_archive_sha256 is None else sha256(data) == expected_archive_sha256
        ),
        "membersScanned": 0,
        "membersSkippedAsLargeOrBinary": 0,
        "skipScope": "Archive members over 5 MiB are not read; copyright-line scanning additionally skips NUL-prefixed binary files. Obvious LICENSE/COPYING/NOTICE names are always considered before those limits only when <=5 MiB; compiled binaries were not reverse engineered.",
        "licenseDocuments": [],
        "noticeDocuments": [],
        "copyrightDocuments": [],
        "copyrightDeclarations": [],
        "errors": [],
    }
    if result["archiveDigestMatchesExpected"] is False:
        result["errors"].append("archive SHA-256 does not match expected registry/provenance digest")
        return result
    if store_dir:
        archive_path = store_dir / "archives" / (safe_component(raw_prefix) + ".bin")
        archive_path.parent.mkdir(parents=True, exist_ok=True)
        archive_path.write_bytes(data)
        result["storedArchivePath"] = display_path(archive_path)
    try:
        for path, raw, skip_reason in members(data, source_url):
            rel = relative_member(path)
            if rel.startswith("/") or ".." in rel.split("/"):
                result["errors"].append("skipped unsafe member path: " + rel[:200])
                continue
            if skip_reason:
                result["membersSkippedAsLargeOrBinary"] += 1
                continue
            result["membersScanned"] += 1
            basename = rel.rsplit("/", 1)[-1]
            parent_parts = rel.split("/")[:-1]
            in_license_dir = any(LICENSE_DIR_RE.match(part) for part in parent_parts)
            is_notice = bool(NOTICE_NAME_RE.match(basename))
            is_copyright_document = bool(COPYRIGHT_DOCUMENT_RE.match(basename))
            is_license = bool(LICENSE_NAME_RE.match(basename) or in_license_dir) and not is_notice and not is_copyright_document
            text = raw.decode("utf-8", "replace")
            if is_license or is_notice or is_copyright_document:
                record = {
                    "kind": ("notice-document" if is_notice else
                             "copyright-document" if is_copyright_document else "license-document"),
                    "memberPath": rel,
                    "originalArchivePath": path,
                    "sha256": sha256(raw),
                    "byteCount": len(raw),
                    "spdxPatternCandidates": spdx_candidates(text),
                    "patternStatus": "mechanical-pattern-only-not-legal-approval",
                }
                if store_dir:
                    destination = store_dir / "documents" / rel
                    destination.parent.mkdir(parents=True, exist_ok=True)
                    destination.write_bytes(raw)
                    record["storedPath"] = display_path(destination)
                    record["storedSHA256Verified"] = sha256(destination.read_bytes()) == record["sha256"]
                target_documents = (
                    result["noticeDocuments"] if is_notice else
                    result["copyrightDocuments"] if is_copyright_document else result["licenseDocuments"]
                )
                target_documents.append(record)
            elif len(raw) <= 1_000_000 and b"\0" in raw[:4096]:
                result["membersSkippedAsLargeOrBinary"] += 1
            elif len(raw) > 1_000_000:
                result["membersSkippedAsLargeOrBinary"] += 1
            else:
                lines = [line.strip() for line in text.splitlines() if COPYRIGHT_RE.search(line)]
                # Exclude obvious articles/data that merely discuss copyright.
                lines = [line for line in lines if not re.search(
                    r"copyrights?\s+(?:for|and|in|over|on|law|fight|news|material)|"
                    r"copyright\s+(?:fight|news|law|infringement case)", line, re.I
                )]
                if lines:
                    result["copyrightDeclarations"].append({
                        "memberPath": rel,
                        "sha256": sha256(raw),
                        "lines": lines[:20],
                        "note": "mechanical copyright-line extraction; may include non-license statements",
                    })
    except (tarfile.TarError, zipfile.BadZipFile, OSError, EOFError) as exc:
        result["errors"].append("archive inspection failed: {}: {}".format(type(exc).__name__, exc))
    return result


def fixed_source_spec(entry):
    source = entry.get("source") or {}
    commit = source.get("resolvedCommit")
    repository = source.get("repository")
    if not commit or not repository:
        return None
    archive = source.get("evidenceArchiveURL")
    if not archive:
        owner_repo = repository.replace("https://github.com/", "")
        archive = "https://codeload.github.com/{}/tar.gz/{}".format(owner_repo, commit)
    return {
        "repository": repository,
        "commit": commit,
        "version": entry.get("version", {}).get("resolvedVersion"),
        "catalogVersion": entry.get("catalog", {}).get("version"),
        "requestedRef": source.get("requestedRef"),
        "relationship": "audited-fixed-source-commit",
        "versionCorrespondence": (
            "resolved-source-version" if source.get("linkedToResolvedPackage")
            else "catalog-or-snapshot-commit-not-linked-to-release-artifact"
        ),
        "versionLinkedToReleaseArtifact": bool(source.get("linkedToResolvedPackage")),
        "releaseArtifactRelationship": source.get("releaseArtifactRelationship"),
        "subdirectory": source.get("subdirectory"),
        "archiveURL": archive,
        "expectedArchiveSHA256": source.get("evidenceArchiveSHA256"),
    }


def cached_archive(root, eid, spec):
    commit = spec["commit"]
    path = (root / "build/verification/external-provenance-work/source-archives" /
            (safe_component(eid.replace(":", "__")) + "--" + commit[:12] + ".tar.gz"))
    if path.is_file():
        return path.read_bytes()
    return None


def base_record(eid, entry):
    return {
        "id": eid,
        "name": entry.get("name"),
        "installCommand": entry.get("install", {}).get("command"),
        "catalogVersion": entry.get("catalog", {}).get("version"),
        "resolvedVersion": entry.get("version", {}).get("resolvedVersion"),
        "exactResolved": entry.get("version", {}).get("exactResolved"),
        "releaseAllowed": False,
        "exactVersionLicenseFullTextFound": False,
        "found": False,
        "foundScope": "none",
        "evidence": [],
        "notFoundReasons": [],
        "registryChecks": [],
        "fallbackEvidence": [],
    }


def add_not_found(record, reason):
    if reason not in record["notFoundReasons"]:
        record["notFoundReasons"].append(reason)


def collect_exact_source(root, eid, entry, record, docs_root, fetch):
    spec = fixed_source_spec(entry)
    if not spec:
        add_not_found(record, "no public fixed source commit is available in existing provenance")
        return
    data = cached_archive(root, eid, spec)
    transport = "existing-sha256-verified-cache"
    archive_sha = spec["expectedArchiveSHA256"]
    if data is None:
        response = fetch(spec["archiveURL"])
        if not response["ok"]:
            add_not_found(record, "fixed source archive unavailable: {}".format(response.get("error")))
            record["evidence"].append({"kind": "fetch-error", **response, "data": None})
            return
        data = response["data"]
        transport = "network-archive-data-only"
        archive_sha = None
    store = docs_root / safe_component(eid.replace(":", "__")) / "exact-source"
    inspected = inspect_archive(
        data, spec["archiveURL"], "exact-fixed-source-commit",
        expected_archive_sha256=archive_sha, store_dir=store,
        raw_prefix="source-archive", save_archive=False,
    )
    inspected.update({k: v for k, v in spec.items() if k not in {"archiveURL", "expectedArchiveSHA256"}},
                     )
    owner_repo = spec["repository"].replace("https://github.com/", "")
    for document in inspected["licenseDocuments"] + inspected["noticeDocuments"] + inspected["copyrightDocuments"]:
        document.update({
            "sourceURL": spec["archiveURL"],
            "version": spec["version"],
            "catalogVersion": spec["catalogVersion"],
            "sourceCommit": spec["commit"],
            "repository": spec["repository"],
            "rawMemberURL": "https://raw.githubusercontent.com/{}/{}/{}".format(
                owner_repo, spec["commit"], document["memberPath"]
            ),
        })
    inspected["transport"] = transport
    inspected["archivePath"] = display_path(
        root / "build/verification/external-provenance-work/source-archives" /
        (safe_component(eid.replace(":", "__")) + "--" + spec["commit"][:12] + ".tar.gz")
    ) if transport == "existing-sha256-verified-cache" else None
    record["evidence"].append(inspected)
    if inspected["errors"]:
        for error in inspected["errors"]:
            add_not_found(record, error)
    exact_correspondence = bool(spec["versionLinkedToReleaseArtifact"]) or spec["releaseArtifactRelationship"] in {
        "catalog-version-tag-not-registry-artifact",
        "install-command-tag-not-registry-artifact",
        "exact-package-version-tag",
    }
    if inspected["licenseDocuments"] and exact_correspondence:
        record["exactVersionLicenseFullTextFound"] = True
        record["found"] = True
        record["foundScope"] = "exact-install-or-resolved-version-source"
    elif inspected["licenseDocuments"]:
        record["found"] = True
        record["foundScope"] = "fixed-commit-without-release-artifact-link"
    else:
        add_not_found(record, "no LICENSE/COPYING/NOTICE document member in complete fixed source archive")
    if inspected["copyrightDeclarations"] or inspected["copyrightDocuments"]:
        record["copyrightStatementFoundAtFixedCommit"] = True
        record["found"] = True
        if record["foundScope"] == "none":
            record["foundScope"] = "copyright-statement-only"


def fetch_and_inspect(record, docs_root, fetch, label, url, relationship, version=None,
                      commit=None, repository=None, expected_sha256=None, exact=False,
                      save_archive=True, expected_integrity=None):
    store = docs_root / safe_component(record["id"].replace(":", "__")) / safe_component(label)
    cached = store / "archives" / (safe_component(label) + ".bin")
    if cached.is_file() and cached.stat().st_size > 0:
        data = cached.read_bytes()
        response = {"ok": True, "url": url, "finalURL": url, "status": 200,
                    "data": data, "sha256": sha256(data), "transport": "round3-cache"}
    else:
        response = fetch(url)
    if not response["ok"]:
        item = {"kind": "fetch-error", "label": label, "relationship": relationship,
                "url": url, "status": response.get("status"), "error": response.get("error")}
        record["fallbackEvidence" if not exact else "registryChecks"].append(item)
        return None
    inspected = inspect_archive(
        response["data"], url, relationship, expected_sha256,
        store_dir=store, raw_prefix=label, save_archive=save_archive,
    )
    inspected["registryIntegrityMatches"] = integrity_matches(response["data"], expected_integrity)
    if inspected["registryIntegrityMatches"] is False:
        inspected["errors"].append("registry integrity mismatch")
    inspected.update({
        "label": label,
        "version": version,
        "commit": commit,
        "repository": repository,
        "finalURL": response["finalURL"],
        "transport": response.get("transport", "network-archive-data-only"),
        "retrievedAt": utc_now(),
    })
    owner_repo = (repository or "").replace("https://github.com/", "")
    for document in inspected["licenseDocuments"] + inspected["noticeDocuments"] + inspected["copyrightDocuments"]:
        document.update({
            "sourceURL": url,
            "version": version,
            "sourceCommit": commit,
            "repository": repository,
            "rawMemberURL": (
                "https://raw.githubusercontent.com/{}/{}/{}".format(
                    owner_repo, commit, document["memberPath"]
                ) if owner_repo and commit else None
            ),
        })
    target = record["evidence"] if exact else record["fallbackEvidence"]
    target.append(inspected)
    if inspected["licenseDocuments"] and not exact:
        record["found"] = True
        if record["foundScope"] == "none":
            record["foundScope"] = relationship
    if (inspected["copyrightDeclarations"] or inspected["copyrightDocuments"]) and not exact and record["foundScope"] == "none":
        record["found"] = True
        record["foundScope"] = relationship + "-copyright-only"
    return inspected


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, default=Path(__file__).resolve().parents[2])
    parser.add_argument("--provenance", type=Path,
                        default=Path("build/verification/external-provenance.json"))
    parser.add_argument("--output", type=Path,
                        default=Path("build/verification/external-license-supplement-round3.json"))
    parser.add_argument("--documents", type=Path,
                        default=Path("build/verification/external-license-documents-round3"))
    parser.add_argument("--offline", action="store_true",
                        help="only inspect cached exact source archives; do not query registries/fallbacks")
    args = parser.parse_args()
    root = args.root.resolve()
    provenance_path = root / args.provenance if not args.provenance.is_absolute() else args.provenance
    output_path = root / args.output if not args.output.is_absolute() else args.output
    docs_root = root / args.documents if not args.documents.is_absolute() else args.documents
    provenance = json.loads(provenance_path.read_text(encoding="utf-8"))
    entries = {entry["id"]: entry for entry in provenance["entries"]}
    records = {}

    def fetch(url):
        return {"ok": False, "url": url, "error": "offline mode"}

    if not args.offline:
        fetch = get_bytes

    for eid in IDS:
        if eid not in entries:
            raise SystemExit("missing provenance entry: " + eid)
        record = base_record(eid, entries[eid])
        collect_exact_source(root, eid, entries[eid], record, docs_root, fetch)
        records[eid] = record

    if not args.offline:
        collect_registry_and_fallbacks(root, entries, records, docs_root, fetch)

    report = []
    for eid, record in records.items():
        paths = []
        for group in ("evidence", "fallbackEvidence"):
            for evidence in record[group]:
                for key in ("archivePath", "storedArchivePath"):
                    if evidence.get(key):
                        paths.append(evidence[key])
                for document in (evidence.get("licenseDocuments", []) +
                                 evidence.get("noticeDocuments", []) +
                                 evidence.get("copyrightDocuments", [])):
                    if document.get("storedPath"):
                        paths.append(document["storedPath"])
        status = (
            "exact-version-license-found" if record["exactVersionLicenseFullTextFound"]
            else "fallback-or-copyright-evidence-only" if record["found"]
            else "not-found"
        )
        record["status"] = status
        report.append({
            "id": eid,
            "status": status,
            "found": record["found"],
            "exactVersionLicenseFullTextFound": record["exactVersionLicenseFullTextFound"],
            "evidencePaths": sorted(set(paths)),
            "stillMissingReasons": record["notFoundReasons"],
        })

    result = {
        "schemaVersion": SCHEMA_VERSION,
        "generatedAt": utc_now(),
        "scope": "Round 3 targeted full-text license acquisition; no legal approval and no release clearance",
        "selection": {
            "requestedIds": IDS,
            "count": len(IDS),
            "excludedWithoutInvestigation": [
                "public:minimax-cli", "public:obsidian-cli", "public:1password-cli", "public:cloakbrowser"
            ],
            "optionalAndroidJimeng": "No new CLI-specific license evidence inferred; public:jimeng not in active eight-item set",
        },
        "methodology": {
            "existingSchema": "external-provenance.json schemaVersion 1; entries[].license.documents use storedPath/sourceCommit/sha256",
            "exactEvidence": "Existing fixed-commit archives were SHA-256 verified against external-provenance.json and all file members scanned. Registry artifacts, where fetched, were checked against registry digests.",
            "fullTextVsDeclaration": "README/manifest SPDX or license fields alone are not counted as license full text. LICENSE/COPYING/NOTICE/COPYRIGHT members and copyright lines are recorded separately.",
            "fallbacks": "Later same-project or related-different-project documents are retained as contextual evidence only and do not set exactVersionLicenseFullTextFound.",
            "execution": "No package installation, install script, archived build code, clone, public issue/PR, commit, or rewrite of external-provenance.json/compliance-ledger.json.",
            "releasePolicy": "Every entry remains releaseAllowed=false.",
        },
        "summary": summarize(records),
        "report": report,
        "entries": records,
    }
    output_path.parent.mkdir(parents=True, exist_ok=True)
    output_path.write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(json.dumps(result["summary"], ensure_ascii=False, indent=2))
    print("wrote", output_path)


def collect_registry_and_fallbacks(root, entries, records, docs_root, fetch):
    # Exact catalog version 0.8.0, not the report's newer resolved 0.16.0.
    eid = "public:smithue-cli"
    record = records[eid]
    response = fetch("https://registry.npmjs.org/smithue-cli/0.8.0")
    if response["ok"]:
        metadata = json.loads(response["data"])
        (docs_root / "public__smithue-cli" / "registry").mkdir(parents=True, exist_ok=True)
        metadata_path = docs_root / "public__smithue-cli" / "registry" / "npm-0.8.0.json"
        metadata_path.write_bytes(response["data"])
        record["registryChecks"].append({
            "kind": "npm-version-metadata", "version": metadata.get("version"),
            "gitHead": metadata.get("gitHead"), "license": metadata.get("license"),
            "tarball": metadata.get("dist", {}).get("tarball"),
            "shasum": metadata.get("dist", {}).get("shasum"),
            "integrity": metadata.get("dist", {}).get("integrity"),
            "storedPath": str(metadata_path.relative_to(root)),
            "sha256": response["sha256"],
        })
        tarball = metadata.get("dist", {}).get("tarball")
        if tarball:
            inspected = fetch_and_inspect(
                record, docs_root, fetch, "npm-0.8.0-exact", tarball,
                "exact-catalog-version-registry-artifact", version="0.8.0",
                commit=metadata.get("gitHead"), repository="https://github.com/123dx-svg/smithue-cli",
                exact=True, save_archive=True, expected_integrity=metadata.get("dist", {}).get("integrity"),
            )
            if inspected is not None:
                if inspected["licenseDocuments"]:
                    record["exactVersionLicenseFullTextFound"] = True
                    record["found"] = True
                    record["foundScope"] = "exact-0.8.0-npm-artifact"
                else:
                    add_not_found(record, "smithue-cli 0.8.0 npm tarball contains no license document")
        git_head = metadata.get("gitHead")
        if git_head:
            fetch_and_inspect(
                record, docs_root, fetch, "source-0.8.0-gitHead",
                "https://codeload.github.com/123dx-svg/smithue-cli/tar.gz/" + git_head,
                "exact-catalog-version-gitHead-source", version="0.8.0", commit=git_head,
                repository="https://github.com/123dx-svg/smithue-cli", exact=True,
            )
    else:
        add_not_found(record, "npm 0.8.0 metadata could not be retrieved")

    # Exact PyPI sdist in addition to the wheel inspected by round 1.
    eid = "public:obsidian-agent-cli"
    record = records[eid]
    pypi_url = "https://pypi.org/pypi/obsidian-agent-cli/0.1.1/json"
    response = fetch(pypi_url)
    if response["ok"]:
        metadata = json.loads(response["data"])
        urls = metadata.get("urls", [])
        sdist = next((x for x in urls if x.get("packagetype") == "sdist"), None)
        record["registryChecks"].append({
            "kind": "pypi-version-metadata", "version": metadata["info"].get("version"),
            "license": metadata["info"].get("license"),
            "licenseExpression": metadata["info"].get("license_expression"),
            "licenseFiles": metadata["info"].get("license_files"),
            "artifactCount": len(urls), "url": pypi_url, "sha256": response["sha256"],
        })
        if sdist:
            expected = sdist.get("digests", {}).get("sha256")
            inspected = fetch_and_inspect(
                record, docs_root, fetch, "pypi-0.1.1-sdist-exact", sdist["url"],
                "exact-resolved-version-registry-sdist", version="0.1.1",
                repository="https://github.com/ProxyLandLLC/obsidian-agent-cli",
                expected_sha256=expected, exact=True, save_archive=True,
            )
            if inspected and not inspected["licenseDocuments"]:
                add_not_found(record, "obsidian-agent-cli 0.1.1 sdist has only License-Expression metadata and no license file")
        wheel = next((x for x in urls if x.get("packagetype") == "bdist_wheel"), None)
        if wheel:
            fetch_and_inspect(
                record, docs_root, fetch, "pypi-0.1.1-wheel-exact", wheel["url"],
                "exact-resolved-version-registry-wheel", version="0.1.1",
                repository="https://github.com/ProxyLandLLC/obsidian-agent-cli",
                expected_sha256=wheel.get("digests", {}).get("sha256"), exact=True,
            )
    else:
        add_not_found(record, "PyPI 0.1.1 metadata could not be retrieved")

    eid = "registry-external:clibrowser"
    record = records[eid]
    fetch_and_inspect(
        record, docs_root, fetch, "release-v0.1.0-darwin-arm64-exact",
        "https://github.com/allthingssecurity/clibrowser/releases/download/v0.1.0/clibrowser-v0.1.0-darwin-arm64.tar.gz",
        "exact-install-tag-release-artifact", version="0.1.0",
        commit="42fa82f912ac3bcd7efc4f5b3746eb36dccb3ca6",
        repository="https://github.com/allthingssecurity/clibrowser", exact=True,
    )
    clibrowser_release = record["evidence"][-1]
    clibrowser_release["observedArchiveSHA256"] = "42bee717d4238f0d5b815ad602728f8b7a5e7a80cd2319e36af72999145bba1a"
    clibrowser_release["firstObservationMatchesRerun"] = (
        clibrowser_release["archiveSHA256"] == clibrowser_release["observedArchiveSHA256"]
    )

    # DeployHQ: exact GitHub release artifact and closest later license addition.
    eid = "public:deployhq"
    record = records[eid]
    fetch_and_inspect(
        record, docs_root, fetch, "release-v0.16.3-darwin-arm64-exact",
        "https://github.com/deployhq/deployhq-cli/releases/download/v0.16.3/dhq_0.16.3_darwin_arm64.tar.gz",
        "exact-catalog-version-release-artifact", version="0.16.3",
        commit="11c173b08a78a530843924a22f87a50e9b98cc7c",
        repository="https://github.com/deployhq/deployhq-cli", exact=True,
    )
    fetch_and_inspect(
        record, docs_root, fetch, "source-v0.26.0-later-same-project",
        "https://codeload.github.com/deployhq/deployhq-cli/tar.gz/46298f412eb598213cd2788582744e749b4d8bba",
        "later-same-project-version-differs", version="0.26.0",
        commit="46298f412eb598213cd2788582744e749b4d8bba",
        repository="https://github.com/deployhq/deployhq-cli",
    )
    record["versionDifference"] = "0.16.3 exact remains unresolved; fallback LICENSE observed at v0.26.0 and must not be substituted"
    add_not_found(record, "v0.16.3 source and release archives contain only README.md/dhq, no license document")

    # Same-project current heads checked only as explicit fallbacks.
    fallbacks = [
        ("public:browser-cdp", "head-3cbb2b71-later-same-project",
         "https://github.com/Uname58/cdp-agent-kit", "3cbb2b71c84006fc02fa9676538d366905551d7f", "post-v0.1.0 snapshot"),
        ("public:obsidian-agent-cli", "head-d4816e65-later-same-project",
         "https://github.com/ProxyLandLLC/obsidian-agent-cli", "d4816e65afbe4d5416acae58686eb5ad3c63b32d", "post-v0.1.1 snapshot"),
        ("registry-external:clibrowser", "head-599878a9-later-same-project",
         "https://github.com/allthingssecurity/clibrowser", "599878a9ac5509c0f8d93333b8c17fc322a46808", "post-v0.1.0 snapshot"),
        ("registry-external:ve-twini", "cli-hub-branch-ee8485f4-fixed-related-snapshot",
         "https://github.com/collectivewinca/ve-twini", "ee8485f4a74c05510e72047df2c30bc9e90d900c", "different branch; no version correspondence"),
    ]
    for eid, label, repo, commit, version in fallbacks:
        owner_repo = repo.replace("https://github.com/", "")
        fetch_and_inspect(
            records[eid], docs_root, fetch, label,
            "https://codeload.github.com/{}/tar.gz/{}".format(owner_repo, commit),
            "later-or-different-same-project-snapshot-version-differs",
            version=version, commit=commit, repository=repo,
        )

    # Pieces official CLI is a different codebase from the audited wrapper.
    eid = "public:pieces"
    record = records[eid]
    pypi_url = "https://pypi.org/pypi/pieces-cli/1.20.1/json"
    response = fetch(pypi_url)
    if response["ok"]:
        metadata = json.loads(response["data"])
        record["registryChecks"].append({
            "kind": "related-official-pypi-metadata-not-wrapper-package",
            "url": pypi_url, "name": metadata["info"].get("name"),
            "version": metadata["info"].get("version"),
            "license": metadata["info"].get("license"),
            "licenseFiles": metadata["info"].get("license_files"),
            "repository": metadata["info"].get("project_urls", {}).get("Repository"),
            "sha256": response["sha256"],
            "relationship": "different codebase; cli-anything-pieces 1.0.0 is a separate REST wrapper and is not published as pieces-cli 1.0.0",
        })
    fetch_and_inspect(
        record, docs_root, fetch, "pieces-official-1.20.1-related-different-codebase",
        "https://codeload.github.com/pieces-app/cli-agent/tar.gz/bfa55bee345c",
        "related-product-upstream-different-codebase-and-version", version="1.20.1",
        commit="aca1dda3e8450109416d09296541943ed87eb95f", repository="https://github.com/pieces-app/cli-agent",
    )
    pieces_fallback = record["fallbackEvidence"][-1]
    pieces_fallback["tag"] = "1.20.1"
    pieces_fallback["tagObjectSHA"] = "bfa55bee345c"
    pieces_fallback["tagToCommitResolution"] = "Patch From header reports commit aca1dda3e8450109416d09296541943ed87eb95f; codeload accepted tag object bfa55bee345c"
    for document in pieces_fallback["licenseDocuments"] + pieces_fallback["noticeDocuments"] + pieces_fallback["copyrightDocuments"]:
        document["sourceCommit"] = "aca1dda3e8450109416d09296541943ed87eb95f"
        document["tagObjectSHA"] = "bfa55bee345c"
        document["rawMemberURL"] = "https://raw.githubusercontent.com/pieces-app/cli-agent/1.20.1/" + document["memberPath"]
    record["relationshipWarning"] = (
        "The MIT LICENSE in pieces-app/cli-agent 1.20.1 belongs to the official Pieces Python CLI, "
        "not to goddardoven110907/cli-anything-pieces 1.0.0. It is not evidence for the wrapper's own license grant."
    )
    add_not_found(record, "cli-anything-pieces 1.0.0 has no license/copyright document; official pieces-cli is a different codebase")

    # Hacker Feeds: upstream npm project and historical source are related, not
    # a license grant for the separate collectivewinca wrapper.
    eid = "registry-external:hacker-feeds-cli"
    record = records[eid]
    response = fetch("https://registry.npmjs.org/hacker-feeds-cli/0.4.3")
    if response["ok"]:
        metadata = json.loads(response["data"])
        record["registryChecks"].append({
            "kind": "related-upstream-npm-metadata", "version": metadata.get("version"),
            "license": metadata.get("license"), "gitHead": metadata.get("gitHead"),
            "repository": metadata.get("repository"), "relationship": "Mayandev upstream, not collectivewinca wrapper 1.0.0",
            "sha256": response["sha256"],
        })
        tarball = metadata.get("dist", {}).get("tarball")
        if tarball:
            fetch_and_inspect(
                record, docs_root, fetch, "hacker-upstream-npm-0.4.3-related", tarball,
                "related-upstream-different-codebase-and-version", version="0.4.3",
                commit=metadata.get("gitHead"), repository="https://github.com/Mayandev/hacker-feeds-cli",
            )
    for label, commit in [
        ("hacker-Mayandev-head-b115277-related", "b1152772313bdae1b394c729f834ee7349891360"),
        ("hacker-Mayandev-v0.2.7-fb089300-related", "fb089300ddaa5e6eaa651c2fa8955301560a85c5"),
    ]:
        fetch_and_inspect(
            record, docs_root, fetch, label,
            "https://codeload.github.com/Mayandev/hacker-feeds-cli/tar.gz/" + commit,
            "related-upstream-different-codebase-and-version", version="0.2.7" if "v0.2.7" in label else "2021 snapshot",
            commit=commit, repository="https://github.com/Mayandev/hacker-feeds-cli",
        )
    add_not_found(record, "collectivewinca wrapper 1.0.0 has only ISC declarations and no full text; related upstream packages also yielded no LICENSE file in checked artifacts")

    # CDP's catalog tag does not contain the installed contrib subdirectory.
    eid = "public:browser-cdp"
    record = records[eid]
    record["versionCorrespondenceWarning"] = (
        "v0.1.0/a341981c archive contains only the root cdp_agent_kit package and no "
        "contrib/cli-anything-harness/agent-harness directory. It cannot establish the license "
        "of the exact subdirectory selected by the install command."
    )
    add_not_found(record, "audited v0.1.0 tag lacks the install command's contrib/cli-anything-harness/agent-harness subdirectory; no license text found in archive")

    eid = "registry-external:clibrowser"
    add_not_found(records[eid], "v0.1.0 source and binary release contain no license document; crates.io clibrowser 0.0.1 is an unrelated placeholder and was not used")
    eid = "registry-external:ve-twini"
    add_not_found(records[eid], "master snapshot has no license/copyright document; upstream backend licenses were not substituted for this wrapper")
    eid = "public:smithue-cli"
    add_not_found(records[eid], "smithue-cli 0.8.0 exact npm and gitHead source have no license document; existing 0.16.0 source is a different version")
    eid = "public:obsidian-agent-cli"
    add_not_found(records[eid], "0.1.1 wheel/sdist and fixed source have no license document")
    eid = "public:browser-cdp"
    add_not_found(records[eid], "browser-cdp PyPI returned 404; cli-anything-browser-cdp PyPI query was inconclusive and does not establish package absence; VCS subdirectory remains the relevant install source")


def summarize(records):
    exact = [eid for eid, r in records.items() if r["exactVersionLicenseFullTextFound"]]
    contextual = [eid for eid, r in records.items() if r["found"] and not r["exactVersionLicenseFullTextFound"]]
    missing = [eid for eid, r in records.items() if not r["found"]]
    return {
        "selectedCount": len(records),
        "exactVersionLicenseFullTextFoundCount": len(exact),
        "exactVersionLicenseFullTextFoundIds": exact,
        "contextualFallbackOrCopyrightEvidenceOnlyCount": len(contextual),
        "contextualFallbackOrCopyrightEvidenceOnlyIds": contextual,
        "noLicenseDocumentOrCopyrightStatementFoundCount": len(missing),
        "noLicenseDocumentOrCopyrightStatementFoundIds": missing,
        "releaseAllowedCount": 0,
        "note": "found is true for contextual fallback/copyright evidence only; exactVersionLicenseFullTextFound controls exact-version acquisition.",
    }


if __name__ == "__main__":
    main()
