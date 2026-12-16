#!/usr/bin/env python3
"""Collect root-package license evidence from published Python/npm artifacts.

Scope is exactly the 70 root packages in local-license-inventory.json (69
harness directories plus cli-hub).  Transitive dependencies are never queried.
Registry metadata and wheel/sdist/tarball bytes are treated as untrusted data:
no setup.py, pyproject build backend, package manager, or archived program is
executed.  Archives are read member-by-member without extracting them.

A matching package version is not proof that the artifact was built from the
pinned source commit.  This tool records evidence candidates, not legal
approval, and never mutates the catalog or its release decision fields.
"""

from __future__ import annotations

import argparse
import base64
import hashlib
import json
import os
import re
import tarfile
import time
import urllib.error
import urllib.parse
import urllib.request
import zipfile
from collections import Counter, defaultdict
from email.parser import Parser as EmailParser
from pathlib import Path, PurePosixPath
from typing import Any, Dict, Iterable, List, Optional, Sequence, Set, Tuple

try:  # Support both direct execution and package-style imports.
    from . import license_inventory as local_lib
except ImportError:  # pragma: no cover - documented CLI path.
    import license_inventory as local_lib  # type: ignore


SCHEMA_VERSION = 1
PROJECT_ROOT = Path(__file__).resolve().parents[2]
DEFAULT_INVENTORY = "build/verification/local-license-inventory.json"
DEFAULT_CATALOG = "Vendor/CLI-Anything/catalog.json"
DEFAULT_OUTPUT = "build/verification/root-artifact-licenses.json"
DEFAULT_DOWNLOADS = "build/verification/root-license-downloads"
DEFAULT_DOCUMENTS = "build/verification/root-license-documents"
DEFAULT_REGISTRY = "build/verification/root-license-registry"
MAX_REGISTRY_BYTES = 64 * 1024 * 1024
MAX_METADATA_BYTES = 8 * 1024 * 1024
MAX_README_BYTES = 2 * 1024 * 1024
MAX_COPYRIGHT_LINES_PER_FILE = 200
MAX_MEMBERS = 100000
MAX_DOCUMENT_TOTAL_BYTES_PER_ARTIFACT = 16 * 1024 * 1024
MAX_DOCUMENTS_PER_ARTIFACT = 1000
USER_AGENT = "PinBar-local-root-license-evidence/1.0 (read-only registry audit)"
SUPPORTED_ARCHIVE_SUFFIXES = (
    ".whl", ".zip", ".tar.gz", ".tgz", ".tar.bz2", ".tbz2", ".tar.xz", ".txz", ".tar"
)
DEPENDENCY_PATH_PARTS = {
    "node_modules", "site-packages", "dist-packages", "bower_components",
    "vendor", "vendored", "third_party", "third-party", "thirdparty",
    "3rdparty", "3rd_party", "external", "extern", "deps",
}
METADATA_DIR_RE = re.compile(r"\.(?:dist-info|egg-info)$", re.I)
README_RE = re.compile(r"^(?:readme)(?:[._-].*)?$", re.I)
HEADING_LICENSE_RE = re.compile(r"^\s*#{1,6}\s*(?:licen[cs]e|copying)\b", re.I)
SPDX_LINE_RE = re.compile(r"SPDX-License-Identifier\s*:", re.I)


class RequestFailed(Exception):
    """A bounded registry/artifact request failed."""


class RegistryNotFound(RequestFailed):
    """The requested registry package or resource returned HTTP 404."""

    def __init__(self, url: str, http_status: int = 404):
        super().__init__(url)
        self.http_status = http_status


class ArtifactTooLarge(Exception):
    """The artifact exceeds the configured safety limit."""


class ChecksumMismatch(Exception):
    """Downloaded bytes do not match registry integrity data."""


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def json_dump(path: Path, value: Any) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(
        json.dumps(value, ensure_ascii=False, indent=2, sort_keys=False) + "\n",
        encoding="utf-8",
    )


def display_path(path: Path) -> str:
    try:
        return Path(os.path.relpath(str(path), str(PROJECT_ROOT))).as_posix()
    except ValueError:
        return path.name


def safe_component(value: str, fallback: str = "package") -> str:
    cleaned = re.sub(r"[^A-Za-z0-9._-]+", "_", value).strip("._-")
    return (cleaned or fallback)[:100]


def package_safe_id(package: Dict[str, Any]) -> str:
    key = str(package.get("packageKey") or package.get("entryIds", ["package"])[0])
    digest = sha256_bytes(key.encode("utf-8"))[:10]
    return f"{safe_component(key.lower())}-{digest}"


def canonical_python_name(name: str) -> str:
    return re.sub(r"[-_.]+", "-", name).lower()


def allowed_remote_url(url: str) -> bool:
    parsed = urllib.parse.urlsplit(url)
    if parsed.scheme != "https" or not parsed.hostname:
        return False
    host = parsed.hostname.lower()
    allowed_exact = {"pypi.org", "pythonhosted.org", "npmjs.org", "npmjs.com"}
    allowed_suffixes = (".pypi.org", ".pythonhosted.org", ".npmjs.org", ".npmjs.com")
    return host in allowed_exact or host.endswith(allowed_suffixes)


class OfficialRedirectHandler(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req: urllib.request.Request, fp: Any, code: int,
                         msg: str, headers: Any, newurl: str) -> Any:
        newurl = urllib.parse.urljoin(req.full_url, newurl)
        if not allowed_remote_url(newurl):
            raise RequestFailed("Redirect target is outside official registry/artifact hosts")
        return super().redirect_request(req, fp, code, msg, headers, newurl)


def build_opener() -> urllib.request.OpenerDirector:
    return urllib.request.build_opener(OfficialRedirectHandler())


def request_headers(accept: str) -> Dict[str, str]:
    return {"User-Agent": USER_AGENT, "Accept": accept}


def open_with_retries(opener: urllib.request.OpenerDirector, url: str, timeout: float,
                      accept: str, attempts: int = 3) -> Any:
    if not allowed_remote_url(url):
        raise RequestFailed("URL is not an allowed HTTPS registry/artifact URL")
    last_error: Optional[BaseException] = None
    for attempt in range(attempts):
        request = urllib.request.Request(url, headers=request_headers(accept))
        try:
            response = opener.open(request, timeout=timeout)
            if not allowed_remote_url(response.geturl()):
                response.close()
                raise RequestFailed("Final response URL is not allowed")
            return response
        except urllib.error.HTTPError as exc:
            if exc.code == 404:
                exc.close()
                raise RegistryNotFound(url)
            last_error = exc
            exc.close()
            if exc.code not in {408, 425, 429, 500, 502, 503, 504}:
                raise RequestFailed(f"HTTP {exc.code} for {urllib.parse.urlsplit(url).path}")
        except (urllib.error.URLError, TimeoutError, OSError) as exc:
            last_error = exc
        if attempt + 1 < attempts:
            time.sleep(min(0.5 * (2 ** attempt), 4.0))
    raise RequestFailed(f"Request failed after {attempts} attempts: {type(last_error).__name__}")


def fetch_registry_bytes(opener: Any, url: str, timeout: float) -> bytes:
    with open_with_retries(opener, url, timeout, "application/json") as response:
        length = response.headers.get("Content-Length")
        if length and int(length) > MAX_REGISTRY_BYTES:
            raise RequestFailed("Registry response exceeds size limit")
        data = response.read(MAX_REGISTRY_BYTES + 1)
    if len(data) > MAX_REGISTRY_BYTES:
        raise RequestFailed("Registry response exceeds size limit")
    return data


def digest_file(path: Path) -> Dict[str, str]:
    hashers = {
        "sha256": hashlib.sha256(),
        "sha1": hashlib.sha1(),
        "sha512": hashlib.sha512(),
    }
    with path.open("rb") as handle:
        while True:
            chunk = handle.read(1024 * 1024)
            if not chunk:
                break
            for hasher in hashers.values():
                hasher.update(chunk)
    return {name: hasher.hexdigest() for name, hasher in hashers.items()}


def validate_checksums(digests: Dict[str, str], size: int,
                       expected_sha256: Optional[str], expected_sha1: Optional[str],
                       expected_integrity: Optional[str]) -> None:
    if expected_sha256 and digests["sha256"].lower() != expected_sha256.lower():
        raise ChecksumMismatch("Artifact SHA-256 differs from registry metadata")
    if expected_sha1 and digests["sha1"].lower() != expected_sha1.lower():
        raise ChecksumMismatch("Artifact SHA-1 differs from npm shasum")
    if expected_integrity and expected_integrity.startswith("sha512-"):
        expected = base64.b64decode(expected_integrity[len("sha512-"):], validate=True).hex()
        if digests["sha512"].lower() != expected.lower():
            raise ChecksumMismatch("Artifact SHA-512 differs from npm integrity")


def download_artifact(opener: Any, artifact: Dict[str, Any], destination: Path,
                      timeout: float, max_bytes: int) -> Tuple[Dict[str, Any], Path]:
    """Download one artifact and return cache/digest metadata."""
    destination.mkdir(parents=True, exist_ok=True)
    expected_sha256 = artifact.get("registrySHA256")
    expected_sha1 = artifact.get("registrySHA1")
    expected_integrity = artifact.get("registryIntegrity")
    url_digest = sha256_bytes(artifact["url"].encode("utf-8"))[:16]
    filename = safe_component(artifact.get("filename") or "artifact.bin", "artifact.bin")
    path = destination / f"{url_digest}__{filename}"

    if path.is_file():
        size = path.stat().st_size
        if size > max_bytes:
            raise ArtifactTooLarge(f"Cached artifact exceeds {max_bytes} bytes")
        digests = digest_file(path)
        validate_checksums(digests, size, expected_sha256, expected_sha1, expected_integrity)
        return {
            "localPath": display_path(path), "bytes": size, "sha256": digests["sha256"],
            "downloadStatus": "cached", "sha256MatchesRegistry": (
                digests["sha256"] == expected_sha256 if expected_sha256 else None
            ),
        }, path

    declared_size = artifact.get("registrySize")
    if isinstance(declared_size, int) and declared_size > max_bytes:
        raise ArtifactTooLarge(f"Registry-declared artifact exceeds {max_bytes} bytes")

    part_path = path.with_suffix(path.suffix + ".part")
    last_error: Optional[BaseException] = None
    for attempt in range(3):
        try:
            with open_with_retries(opener, artifact["url"], timeout,
                                   "application/octet-stream") as response:
                length = response.headers.get("Content-Length")
                if length and int(length) > max_bytes:
                    raise ArtifactTooLarge(f"Artifact exceeds {max_bytes} bytes")
                hasher = hashlib.sha256()
                size = 0
                with part_path.open("wb") as output:
                    while True:
                        chunk = response.read(1024 * 1024)
                        if not chunk:
                            break
                        size += len(chunk)
                        if size > max_bytes:
                            raise ArtifactTooLarge(f"Artifact exceeds {max_bytes} bytes")
                        output.write(chunk)
                        hasher.update(chunk)
            digests = digest_file(part_path)
            validate_checksums(digests, size, expected_sha256, expected_sha1, expected_integrity)
            os.replace(str(part_path), str(path))
            return {
                "localPath": display_path(path), "bytes": size, "sha256": digests["sha256"],
                "downloadStatus": "downloaded", "sha256MatchesRegistry": (
                    digests["sha256"] == expected_sha256 if expected_sha256 else None
                ),
            }, path
        except ArtifactTooLarge:
            part_path.unlink(missing_ok=True)
            raise
        except ChecksumMismatch:
            part_path.unlink(missing_ok=True)
            raise
        except (urllib.error.URLError, RequestFailed, OSError, TimeoutError) as exc:
            last_error = exc
            part_path.unlink(missing_ok=True)
            if attempt + 1 < 3:
                time.sleep(min(0.5 * (2 ** attempt), 4.0))
    raise RequestFailed(f"Artifact download failed: {type(last_error).__name__}")


def normalize_archive_name(name: str) -> Optional[str]:
    """Return a safe POSIX member name, or None for traversal/absolute paths."""
    if not name or "\x00" in name:
        return None
    replaced = name.replace("\\", "/")
    if replaced.startswith("/") or re.match(r"^[A-Za-z]:", replaced):
        return None
    parts: List[str] = []
    for part in replaced.split("/"):
        if part in {"", "."}:
            continue
        if part == "..":
            return None
        parts.append(part)
    if not parts:
        return None
    return "/".join(parts)


def archive_scope(rel: str, archive_format: str) -> Dict[str, Any]:
    parts = rel.split("/")
    lowered = [part.lower() for part in parts]
    dependency_path = any(part in DEPENDENCY_PATH_PARTS for part in lowered)
    metadata_path = any(METADATA_DIR_RE.search(part) for part in parts)
    stripped = parts
    if archive_format in {"sdist", "npm-tarball"} and len(parts) > 1:
        stripped = parts[1:]
    if metadata_path:
        scope = "package-metadata"
    elif len(stripped) == 1:
        scope = "package-root"
    else:
        scope = "nested-package-content"
    return {
        "scope": scope,
        "dependencyPathSuspected": dependency_path,
        "strippedPath": "/".join(stripped),
    }


def artifact_full_text_markers(text: str) -> List[str]:
    """Extend the conservative local markers without changing the old report."""
    markers = local_lib.full_text_markers(text)
    if re.search(
        r"Permission to use, copy, modify, and/or distribute this software for any purpose "
        r"with or without fee is hereby granted", text, re.I | re.S
    ):
        markers.append("isc-full-permission-notice")
    if (re.search(r"Mozilla Public License\s+(?:Version\s+)?2\.0", text, re.I)
            and re.search(r"^\s*1\.\s*Definitions", text, re.I | re.M)):
        markers.append("mpl-2.0-full-text-preamble")
    if re.search(r"Redistributions of source code must retain the above copyright notice", text, re.I):
        if re.search(r"Neither the name of [^\n]+ nor the names of (?:its|their) contributors", text, re.I):
            markers.append("bsd-3-clause-full-redistribution-notice")
        elif re.search(r"Redistributions in binary form must reproduce the above copyright notice", text, re.I):
            markers.append("bsd-2-clause-full-redistribution-notice")
    return list(dict.fromkeys(markers))


def declaration_record(kind: str, path: str, raw: Any, spdx_text: Optional[str] = None,
                       line: Optional[int] = None) -> Dict[str, Any]:
    if not isinstance(raw, str):
        try:
            raw = json.dumps(raw, ensure_ascii=False, sort_keys=True)
        except (TypeError, ValueError):
            raw = str(raw)
    text = str(raw)
    encoded = text.encode("utf-8", errors="replace")
    markers = local_lib.full_text_markers(text)
    return {
        "kind": kind,
        "path": path,
        "line": line,
        "raw": text[:8000],
        "rawTruncated": len(text) > 8000,
        "rawBytes": len(encoded),
        "rawSHA256": sha256_bytes(encoded),
        "spdxCandidates": local_lib.detect_spdx(spdx_text if spdx_text is not None else text,
                                                 declaration_context=True),
        "fullTextMarkersInDeclaration": markers,
        "excerpt": re.sub(r"\s+", " ", text.strip())[:800],
    }


def registry_declarations(manager: str, info: Dict[str, Any],
                          version_manifest: Optional[Dict[str, Any]]) -> List[Dict[str, Any]]:
    declarations: List[Dict[str, Any]] = []
    if manager == "pypi":
        for key in ("license_expression", "license"):
            value = info.get(key)
            if value:
                declarations.append(declaration_record(
                    f"registry-info-{key}", "pypi:/info", value
                ))
        classifiers = info.get("classifiers") or []
        for classifier in classifiers:
            if "License ::" in str(classifier):
                declarations.append(declaration_record(
                    "registry-info-classifier", "pypi:/info/classifiers", classifier
                ))
    else:
        manifest = version_manifest or {}
        for key in ("license", "licenses"):
            value = manifest.get(key)
            if value:
                declarations.append(declaration_record(
                    f"registry-version-{key}", "npm:/version", value
                ))
    return declarations


def registry_identity(manager: str, info: Dict[str, Any],
                      version_manifest: Optional[Dict[str, Any]]) -> Dict[str, Any]:
    urls: List[str] = []
    if manager == "pypi":
        if info.get("home_page"):
            urls.append(str(info["home_page"]))
        project_urls = info.get("project_urls") or {}
        if isinstance(project_urls, dict):
            urls.extend(str(value) for value in project_urls.values() if value)
    else:
        manifest = version_manifest or {}
        homepage = manifest.get("homepage")
        if homepage:
            urls.append(str(homepage))
        repository = manifest.get("repository")
        if isinstance(repository, str):
            urls.append(repository)
        elif isinstance(repository, dict) and repository.get("url"):
            urls.append(str(repository["url"]))
    urls = list(dict.fromkeys(urls))
    pinned_url_found = any("github.com/hkuds/cli-anything" in url.lower() for url in urls)
    return {
        "projectURLs": urls,
        "pinnedRepositoryURLFound": pinned_url_found,
        "note": "A missing repository URL leaves registry ownership/source identity unproven; "
                "no similarly named package is substituted.",
    }


def parse_core_metadata(data: bytes, path: str) -> List[Dict[str, Any]]:
    text = data.decode("utf-8", errors="replace")
    message = EmailParser().parsestr(text)
    records: List[Dict[str, Any]] = []
    for header, kind in (
        ("License", "artifact-core-metadata-license"),
        ("License-Expression", "artifact-core-metadata-license-expression"),
    ):
        for value in message.get_all(header, []):
            if value:
                records.append(declaration_record(kind, path, value))
    for value in message.get_all("Classifier", []):
        if "License ::" in value:
            records.append(declaration_record(
                "artifact-core-metadata-classifier", path, value
            ))
    return records


def parse_npm_manifest(data: bytes, path: str) -> List[Dict[str, Any]]:
    try:
        value = json.loads(data.decode("utf-8", errors="replace"))
    except (json.JSONDecodeError, UnicodeDecodeError):
        return []
    if not isinstance(value, dict):
        return []
    records = []
    for key in ("license", "licenses"):
        if value.get(key):
            records.append(declaration_record(f"artifact-package-json-{key}", path, value[key]))
    return records


def artifact_metadata_identity(manager: str, data: bytes, path: str) -> Optional[Dict[str, Any]]:
    name: Optional[str] = None
    version: Optional[str] = None
    if manager == "pypi":
        message = EmailParser().parsestr(data.decode("utf-8", errors="replace"))
        name = message.get("Name")
        version = message.get("Version")
    else:
        try:
            value = json.loads(data.decode("utf-8", errors="replace"))
        except (json.JSONDecodeError, UnicodeDecodeError):
            value = {}
        if isinstance(value, dict):
            name = value.get("name")
            version = value.get("version")
    if not name and not version:
        return None
    return {"kind": manager, "path": path, "name": name, "version": version}


def parse_readme_declarations(data: bytes, path: str) -> List[Dict[str, Any]]:
    text = data.decode("utf-8", errors="replace")
    lines = text.splitlines()
    records: List[Dict[str, Any]] = []
    for index, line in enumerate(lines):
        if len(records) >= 20:
            break
        if SPDX_LINE_RE.search(line):
            records.append(declaration_record(
                "artifact-readme-spdx", path, line.strip(), line=index + 1
            ))
        match = HEADING_LICENSE_RE.match(line)
        if not match:
            continue
        heading_level = len(line) - len(line.lstrip("#"))
        section = [line]
        for following in lines[index + 1:index + 60]:
            heading = re.match(r"^\s*(#{1,6})\s+", following)
            if heading and len(heading.group(1)) <= heading_level:
                break
            section.append(following)
        raw = "\n".join(section)
        records.append(declaration_record(
            "artifact-readme-license-section", path, raw, line=index + 1
        ))
    return records


def document_name_kinds(rel: str) -> List[str]:
    name = PurePosixPath(rel).name
    kinds: List[str] = []
    if re.match(r"^(?:licen[cs]e)(?:[._-].*)?$", name, re.I):
        kinds.append("LICENSE")
    if re.match(r"^(?:copying)(?:[._-].*)?$", name, re.I):
        kinds.append("COPYING")
    if NOTICE_RE_FOR_NAME.match(name):
        kinds.append("NOTICE")
    if ATTRIBUTION_RE_FOR_NAME.match(name):
        kinds.append("ATTRIBUTION")
    if local_lib.AUTHORS_RE.match(name):
        kinds.append("AUTHORS")
    if local_lib.COPYRIGHT_NAME_RE.match(name):
        kinds.append("COPYRIGHT")
    if any(part.lower() in local_lib.LICENSE_DIR_NAMES for part in PurePosixPath(rel).parts[:-1]):
        kinds.append("LICENSE-DIRECTORY")
    return list(dict.fromkeys(kinds))


NOTICE_RE_FOR_NAME = re.compile(
    r"^(?:notice|notices|third[_-]party[_-]notices?)(?:[._-].*)?$", re.I
)
ATTRIBUTION_RE_FOR_NAME = re.compile(
    r"^(?:attribution|attributions|third[_-]party[_-]license[s]?|third[_-]party[_-]copyright[s]?)(?:[._-].*)?$",
    re.I,
)


def extract_copyright_lines(text: str) -> Tuple[List[Dict[str, Any]], bool]:
    lines: List[Dict[str, Any]] = []
    truncated = False
    for number, line in enumerate(text.splitlines(), start=1):
        if not local_lib.COPYRIGHT_LINE_RE.search(line):
            continue
        if len(lines) >= MAX_COPYRIGHT_LINES_PER_FILE:
            truncated = True
            break
        clean = local_lib.clean_line(line)
        lines.append({
            "line": number,
            "text": clean,
            "noticeLike": bool(local_lib.NOTICE_LIKE_COPYRIGHT_RE.search(line)),
        })
    return lines, truncated


def archive_format_for(artifact: Dict[str, Any]) -> str:
    name = artifact["filename"].lower()
    if name.endswith(".whl"):
        return "wheel"
    if name.endswith(".zip"):
        return "zip-sdist"
    if artifact.get("packageManager") == "npm":
        return "npm-tarball"
    return "sdist"


def process_archive_member(rel: str, data: bytes, archive_format: str, manager: str,
                           artifact: Dict[str, Any], documents_dir: Path, safe_id: str,
                           artifact_index: int, document_index: int) -> Dict[str, Any]:
    categories = local_lib.file_categories(rel)
    scope = archive_scope(rel, archive_format)
    basename = PurePosixPath(rel).name
    lower_name = basename.lower()
    stripped_path = scope["strippedPath"]
    is_core_metadata = (
        lower_name in {"metadata", "pkg-info"}
        and (scope["scope"] == "package-metadata" or "/" not in stripped_path)
    )
    is_npm_manifest = manager == "npm" and stripped_path == "package.json"
    is_root_readme = "/" not in stripped_path and bool(README_RE.match(lower_name))

    result: Dict[str, Any] = {
        "declarations": [], "readmeDeclarations": [], "evidenceFile": None,
        "documentWritten": False, "metadataIdentity": None,
    }
    if categories:
        text = data.decode("utf-8", errors="replace")
        spdx = local_lib.detect_spdx(text, declaration_context=True)
        markers = artifact_full_text_markers(text)
        copyright_lines, copyright_truncated = extract_copyright_lines(text)
        artifact_doc_dir = documents_dir / safe_id / f"a{artifact_index:02d}"
        artifact_doc_dir.mkdir(parents=True, exist_ok=True)
        doc_name = f"{document_index:03d}_{safe_component(basename, 'legal-document.txt')}"
        doc_path = artifact_doc_dir / doc_name
        doc_path.write_bytes(data)
        result["documentWritten"] = True
        result["evidenceFile"] = {
            "archivePath": rel,
            "strippedPath": stripped_path,
            "categories": categories,
            "nameKinds": document_name_kinds(rel),
            "scope": scope["scope"],
            "dependencyPathSuspected": scope["dependencyPathSuspected"],
            "bytes": len(data),
            "sha256": sha256_bytes(data),
            "documentPath": display_path(doc_path),
            "detectedSpdx": spdx,
            "fullTextMarkers": markers,
            "fullTextCandidate": bool(markers),
            "noticeOnlyCandidate": "notice" in categories and not markers and not spdx,
            "preview": re.sub(r"\s+", " ", text.strip())[:600],
            "copyrightLines": copyright_lines,
            "copyrightLinesTruncated": copyright_truncated,
        }
    if (is_core_metadata or is_npm_manifest) and len(data) <= MAX_METADATA_BYTES:
        result["metadataIdentity"] = artifact_metadata_identity(manager, data, rel)
    if is_core_metadata and len(data) <= MAX_METADATA_BYTES:
        result["declarations"].extend(parse_core_metadata(data, rel))
    if is_npm_manifest and len(data) <= MAX_METADATA_BYTES:
        result["declarations"].extend(parse_npm_manifest(data, rel))
    if is_root_readme and len(data) <= MAX_README_BYTES:
        result["readmeDeclarations"].extend(parse_readme_declarations(data, rel))
    return result


def parse_archive(path: Path, artifact: Dict[str, Any], manager: str,
                  documents_dir: Path, safe_id: str, artifact_index: int,
                  max_document_bytes: int) -> Dict[str, Any]:
    archive_format = archive_format_for(artifact)
    declarations: List[Dict[str, Any]] = []
    readme_declarations: List[Dict[str, Any]] = []
    metadata_identities: List[Dict[str, Any]] = []
    evidence_files: List[Dict[str, Any]] = []
    skipped: List[Dict[str, Any]] = []
    warnings: List[str] = []
    member_count = 0
    document_index = 0
    legal_document_count = 0
    legal_document_bytes = 0
    dependency_legal_members_detected = 0

    def handle(rel: str, data: bytes) -> None:
        nonlocal document_index, legal_document_count, legal_document_bytes
        nonlocal dependency_legal_members_detected
        categories = local_lib.file_categories(rel)
        scope = archive_scope(rel, archive_format)
        basename = PurePosixPath(rel).name
        is_metadata = basename.lower() in {"metadata", "pkg-info", "package.json"}
        is_readme = "/" not in scope["strippedPath"] and bool(README_RE.match(basename.lower()))
        if not (categories or is_metadata or is_readme):
            return
        if categories and scope["dependencyPathSuspected"]:
            dependency_legal_members_detected += 1
        if categories and len(data) > max_document_bytes:
            skipped.append({"archivePath": rel, "reason": "document-too-large", "bytes": len(data)})
            return
        if categories and (
            legal_document_count >= MAX_DOCUMENTS_PER_ARTIFACT
            or legal_document_bytes + len(data) > MAX_DOCUMENT_TOTAL_BYTES_PER_ARTIFACT
        ):
            skipped.append({"archivePath": rel, "reason": "artifact-document-quota-exceeded"})
            return
        if (is_metadata and len(data) > MAX_METADATA_BYTES) or (is_readme and len(data) > MAX_README_BYTES):
            skipped.append({"archivePath": rel, "reason": "metadata-or-readme-too-large", "bytes": len(data)})
            return
        document_index += 1
        if categories:
            legal_document_count += 1
            legal_document_bytes += len(data)
        processed = process_archive_member(
            rel, data, archive_format, manager, artifact, documents_dir,
            safe_id, artifact_index, document_index,
        )
        declarations.extend(processed["declarations"])
        readme_declarations.extend(processed["readmeDeclarations"])
        if processed["metadataIdentity"]:
            metadata_identities.append(processed["metadataIdentity"])
        if processed["evidenceFile"]:
            evidence_files.append(processed["evidenceFile"])

    if archive_format == "wheel" or artifact["filename"].lower().endswith(".zip"):
        with zipfile.ZipFile(path) as archive:
            for info in archive.infolist():
                member_count += 1
                if member_count > MAX_MEMBERS:
                    warnings.append("Archive member scan stopped at MAX_MEMBERS")
                    break
                if info.is_dir():
                    continue
                mode = (info.external_attr >> 16) & 0o170000
                if mode == 0o120000:
                    skipped.append({"archivePath": info.filename, "reason": "symlink-skipped"})
                    continue
                rel = normalize_archive_name(info.filename)
                if rel is None:
                    skipped.append({"archivePath": info.filename[:1000], "reason": "unsafe-path-skipped"})
                    continue
                categories = local_lib.file_categories(rel)
                scope = archive_scope(rel, archive_format)
                basename = PurePosixPath(rel).name
                relevant = (
                    categories or basename.lower() in {"metadata", "pkg-info", "package.json"}
                    or ("/" not in scope["strippedPath"] and README_RE.match(basename.lower()))
                )
                if not relevant or info.file_size > max(max_document_bytes, MAX_METADATA_BYTES):
                    continue
                try:
                    with archive.open(info, "r") as member:
                        data = member.read(max(max_document_bytes, MAX_METADATA_BYTES, MAX_README_BYTES) + 1)
                    handle(rel, data)
                except (RuntimeError, OSError, EOFError, zipfile.BadZipFile) as exc:
                    skipped.append({"archivePath": rel, "reason": f"read-error:{type(exc).__name__}"})
    else:
        with tarfile.open(path, mode="r:*") as archive:
            for member in archive:
                member_count += 1
                if member_count > MAX_MEMBERS:
                    warnings.append("Archive member scan stopped at MAX_MEMBERS")
                    break
                if not member.isfile():
                    if member.issym() or member.islnk():
                        skipped.append({"archivePath": member.name, "reason": "link-skipped"})
                    continue
                rel = normalize_archive_name(member.name)
                if rel is None:
                    skipped.append({"archivePath": member.name[:1000], "reason": "unsafe-path-skipped"})
                    continue
                categories = local_lib.file_categories(rel)
                scope = archive_scope(rel, archive_format)
                basename = PurePosixPath(rel).name
                relevant = (
                    categories or basename.lower() in {"metadata", "pkg-info", "package.json"}
                    or ("/" not in scope["strippedPath"] and README_RE.match(basename.lower()))
                )
                if not relevant or member.size > max(max_document_bytes, MAX_METADATA_BYTES):
                    continue
                extracted = archive.extractfile(member)
                if extracted is None:
                    continue
                try:
                    data = extracted.read(max(max_document_bytes, MAX_METADATA_BYTES, MAX_README_BYTES) + 1)
                except (OSError, EOFError, tarfile.TarError) as exc:
                    skipped.append({"archivePath": rel, "reason": f"read-error:{type(exc).__name__}"})
                    continue
                finally:
                    extracted.close()
                handle(rel, data)

    evidence_files.sort(key=lambda item: item["archivePath"])
    document_presence = {
        kind: any(kind in item.get("nameKinds", []) for item in evidence_files)
        for kind in ("LICENSE", "COPYING", "NOTICE", "ATTRIBUTION", "AUTHORS", "COPYRIGHT")
    }
    document_presence["LICENSE-DIRECTORY"] = any(
        "LICENSE-DIRECTORY" in item.get("nameKinds", []) for item in evidence_files
    )
    return {
        "parseStatus": "parsed",
        "archiveFormat": archive_format,
        "memberCountScanned": member_count,
        "declarations": declarations,
        "readmeDeclarations": readme_declarations,
        "metadataIdentities": metadata_identities,
        "documentPresence": document_presence,
        "evidenceFiles": evidence_files,
        "skipped": skipped[:500],
        "skippedCount": len(skipped),
        "dependencyLegalMembersDetected": dependency_legal_members_detected,
        "legalDocumentCount": legal_document_count,
        "legalDocumentBytesSaved": legal_document_bytes,
        "warnings": warnings,
    }


def supported_artifact(filename: str) -> bool:
    lower = filename.lower()
    return lower.endswith(SUPPORTED_ARCHIVE_SUFFIXES)


def pypi_artifacts(manager: str, version: str, files: Sequence[Dict[str, Any]]) -> List[Dict[str, Any]]:
    artifacts: List[Dict[str, Any]] = []
    for item in files:
        url = item.get("url")
        filename = item.get("filename")
        if not url or not filename or not supported_artifact(str(filename)):
            continue
        artifacts.append({
            "packageManager": manager,
            "version": version,
            "filename": filename,
            "url": url,
            "registrySHA256": (item.get("digests") or {}).get("sha256"),
            "registrySHA1": None,
            "registryIntegrity": None,
            "registrySize": item.get("size"),
            "packagetype": item.get("packagetype"),
            "yanked": bool(item.get("yanked")),
            "requiresPython": item.get("requires_python"),
        })
    return artifacts


def npm_artifact(version: str, manifest: Dict[str, Any]) -> List[Dict[str, Any]]:
    dist = manifest.get("dist") or {}
    url = dist.get("tarball")
    if not url:
        return []
    filename = f"{str(manifest.get('name') or 'package')}-{version}.tgz"
    return [{
        "packageManager": "npm",
        "version": version,
        "filename": filename,
        "url": url,
        "registrySHA256": None,
        "registrySHA1": dist.get("shasum"),
        "registryIntegrity": dist.get("integrity"),
        # npm packuments do not provide the compressed tarball size here;
        # Content-Length and the streaming byte cap still bound the download.
        "registrySize": None,
        "packagetype": "tarball",
        "yanked": False,
        "requiresPython": None,
    }]


def artifact_priority(artifact: Dict[str, Any]) -> Tuple[int, int, int, str]:
    name = artifact["filename"].lower()
    if name.endswith((".tar.gz", ".tgz", ".tar.bz2", ".tbz2", ".tar.xz", ".txz", ".tar", ".zip")):
        kind_rank = 0
    elif name.endswith(".whl"):
        kind_rank = 1
    else:
        kind_rank = 2
    universal = 0 if ("py3-none-any" in name or "py2.py3-none-any" in name) else 1
    size = artifact.get("registrySize")
    return (kind_rank, 1 if artifact.get("yanked") else 0, universal,
            f"{int(size) if isinstance(size, int) else 2 ** 63}-{name}")


def load_registry(opener: Any, manager: str, name: str, registry_dir: Path,
                  timeout: float, refresh: bool) -> Tuple[Optional[Dict[str, Any]], Dict[str, Any]]:
    if manager == "pypi":
        url = f"https://pypi.org/pypi/{urllib.parse.quote(name, safe='')}/json"
    else:
        encoded = urllib.parse.quote(name, safe="")
        url = f"https://registry.npmjs.org/{encoded}"
    cache_path = registry_dir / f"{manager}-{safe_component(canonical_python_name(name) if manager == 'pypi' else name)}-{sha256_bytes(name.encode())[:10]}.json"
    meta: Dict[str, Any] = {"registryURL": url, "metadataPath": None, "metadataSHA256": None,
                            "cacheHit": False}
    raw: Optional[bytes] = None
    if cache_path.is_file() and not refresh:
        try:
            raw = cache_path.read_bytes()
            payload = json.loads(raw.decode("utf-8"))
            meta["cacheHit"] = True
        except (OSError, json.JSONDecodeError, UnicodeDecodeError):
            raw = None
    if raw is None:
        raw = fetch_registry_bytes(opener, url, timeout)
        payload = json.loads(raw.decode("utf-8"))
        cache_path.parent.mkdir(parents=True, exist_ok=True)
        cache_path.write_bytes(raw)
    meta["metadataPath"] = display_path(cache_path)
    meta["metadataSHA256"] = sha256_bytes(raw)
    if not isinstance(payload, dict):
        raise RequestFailed("Registry JSON is not an object")
    return payload, meta


def determine_package_identity(package: Dict[str, Any],
                               catalog_by_id: Dict[str, Dict[str, Any]]) -> Dict[str, Any]:
    manifests = package.get("manifests") or []
    names_by_manager: Dict[str, Set[str]] = defaultdict(set)
    manifest_versions: Set[str] = set()
    manifest_name_sources: List[Dict[str, Any]] = []
    for manifest in manifests:
        name = manifest.get("packageName")
        if not name:
            continue
        manager = "npm" if manifest.get("name") == "package.json" else "pypi"
        names_by_manager[manager].add(str(name))
        manifest_name_sources.append({
            "manager": manager, "name": name, "path": manifest.get("path"),
            "sha256": manifest.get("sha256"),
        })
        version = manifest.get("packageVersion")
        if version:
            manifest_versions.add(str(version))

    catalog_versions: Set[str] = set()
    catalog_package_versions: Dict[str, Any] = {}
    for entry_id in package.get("entryIds") or []:
        entry = catalog_by_id.get(entry_id)
        if not entry:
            continue
        version = entry.get("packageVersion")
        if version:
            catalog_versions.add(str(version))
        catalog_package_versions[entry_id] = version

    blockers: List[Dict[str, str]] = []
    manager: Optional[str] = None
    name: Optional[str] = None
    if len(names_by_manager) != 1:
        if not names_by_manager:
            blockers.append({"code": "package-name-undetermined",
                             "message": "No statically parsed root package name; no registry guess was made."})
        else:
            blockers.append({"code": "ambiguous-package-manager",
                             "message": f"Multiple package managers/names found: {sorted(names_by_manager)}"})
    else:
        manager, names = next(iter(names_by_manager.items()))
        if manager == "pypi":
            canonical = {canonical_python_name(item) for item in names}
            if len(canonical) != 1:
                blockers.append({"code": "ambiguous-package-name",
                                 "message": f"Distinct Python package names: {sorted(names)}"})
            else:
                name = sorted(names)[0]
        else:
            if len(names) != 1:
                blockers.append({"code": "ambiguous-package-name",
                                 "message": f"Distinct npm package names: {sorted(names)}"})
            else:
                name = next(iter(names))

    requested_version: Optional[str]
    if len(catalog_versions) > 1:
        blockers.append({"code": "ambiguous-catalog-version",
                         "message": f"Catalog entries disagree: {sorted(catalog_versions)}"})
        requested_version = None
    elif catalog_versions:
        requested_version = next(iter(catalog_versions))
    elif len(manifest_versions) == 1:
        requested_version = next(iter(manifest_versions))
    else:
        requested_version = None

    return {
        "manager": manager,
        "name": name,
        "namesByManager": {key: sorted(value) for key, value in sorted(names_by_manager.items())},
        "manifestNameSources": manifest_name_sources,
        "catalogVersions": catalog_package_versions,
        "catalogVersion": next(iter(catalog_versions)) if len(catalog_versions) == 1 else None,
        "manifestVersions": sorted(manifest_versions),
        "catalogVersionMatchesManifest": (
            requested_version in manifest_versions if requested_version and manifest_versions else None
        ),
        "requestedVersion": requested_version,
        "identityBlockers": blockers,
    }


def empty_coverage() -> Dict[str, bool]:
    return {
        "exactVersionReleasePresent": False,
        "exactVersionArtifactAvailable": False,
        "exactVersionSupportedArtifactSelected": False,
        "exactVersionArtifactDownloaded": False,
        "latestFallback": False,
        "latestVersionArtifactDownloaded": False,
        "artifactDownloaded": False,
        "artifactParsed": False,
        "declarationFound": False,
        "metadataDeclarationFound": False,
        "readmeDeclarationFound": False,
        "licenseFileFound": False,
        "licenseTextSaved": False,
        "recognizedFullTextCandidate": False,
        "rootScopedLicenseTextSaved": False,
        "rootScopedRecognizedFullTextCandidate": False,
        "noticeFileFound": False,
        "attributionFileFound": False,
        "authorsFileFound": False,
        "copyrightFileFound": False,
        "copyingFileFound": False,
        "copyrightLineFound": False,
        "noticeLikeCopyrightLineFound": False,
    }


def finalize_coverage(result: Dict[str, Any]) -> None:
    coverage = result["coverage"]
    files = [item for artifact in result.get("artifacts", [])
             for item in artifact.get("evidenceFiles", [])]
    license_files = [item for item in files if "license-text" in item["categories"]]
    root_license_files = [item for item in license_files if not item["dependencyPathSuspected"]]
    coverage["licenseFileFound"] = bool(license_files)
    coverage["licenseTextSaved"] = any(item.get("documentPath") for item in license_files)
    coverage["recognizedFullTextCandidate"] = any(item["fullTextCandidate"] for item in license_files)
    coverage["rootScopedLicenseTextSaved"] = any(item.get("documentPath") for item in root_license_files)
    coverage["rootScopedRecognizedFullTextCandidate"] = any(
        item["fullTextCandidate"] for item in root_license_files
    )
    coverage["noticeFileFound"] = any("NOTICE" in item.get("nameKinds", []) for item in files)
    coverage["attributionFileFound"] = any(
        "ATTRIBUTION" in item.get("nameKinds", []) for item in files
    )
    coverage["authorsFileFound"] = any("AUTHORS" in item.get("nameKinds", []) for item in files)
    coverage["copyrightFileFound"] = any("COPYRIGHT" in item.get("nameKinds", []) for item in files)
    coverage["copyingFileFound"] = any("COPYING" in item.get("nameKinds", []) for item in files)
    coverage["copyrightLineFound"] = any(item["copyrightLines"] for item in files)
    coverage["noticeLikeCopyrightLineFound"] = any(
        line.get("noticeLike") for item in files for line in item["copyrightLines"]
    )
    coverage["declarationFound"] = any(
        item.get("spdxCandidates")
        for item in result.get("declarations", []) + result.get("readmeDeclarations", [])
    )
    coverage["metadataDeclarationFound"] = any(
        item.get("spdxCandidates") for item in result.get("declarations", [])
    )
    coverage["readmeDeclarationFound"] = any(
        item.get("spdxCandidates") for item in result.get("readmeDeclarations", [])
    )


def audit_package(opener: Any, package: Dict[str, Any], catalog_by_id: Dict[str, Dict[str, Any]],
                  args: argparse.Namespace, downloads_dir: Path, documents_dir: Path,
                  registry_dir: Path) -> Dict[str, Any]:
    safe_id = package_safe_id(package)
    identity = determine_package_identity(package, catalog_by_id)
    result: Dict[str, Any] = {
        "packageKey": package.get("packageKey"),
        "entryIds": package.get("entryIds") or [],
        "sourceKind": package.get("sourceKind"),
        "upstreamPath": package.get("upstreamPath"),
        "vendorPath": package.get("vendorPath"),
        "packageManager": identity["manager"],
        "packageName": identity["name"],
        "declaredNamesByManager": identity["namesByManager"],
        "packageNameSources": identity["manifestNameSources"],
        "catalogVersion": identity["catalogVersion"],
        "manifestVersions": identity["manifestVersions"],
        "catalogVersionMatchesManifest": identity["catalogVersionMatchesManifest"],
        "requestedVersion": identity["requestedVersion"],
        "sourceCommitCorrespondence": False,
        "sourceCommitCorrespondenceStatus": "unproven",
        "sourceCommitCorrespondenceNote": (
            "An exact registry version and matching metadata do not prove that this artifact "
            "was built from the pinned source commit; provenance remains unproven."
        ),
        "registry": {
            "url": None, "status": "not-queried", "latestVersion": None,
            "metadataPath": None, "metadataSHA256": None, "cacheHit": None,
            "identity": None,
        },
        "exactVersion": {
            "requested": identity["requestedVersion"], "releasePresent": False,
            "registryArtifactCount": 0, "supportedArtifactCount": 0,
        },
        "selectedVersion": None,
        "selection": None,
        "artifacts": [],
        "declarations": [],
        "readmeDeclarations": [],
        "coverage": empty_coverage(),
        "detectedSpdxCandidates": [],
        "fullTextSpdxCandidates": [],
        "blockers": list(identity["identityBlockers"]),
        "warnings": [],
        "status": "not-started",
    }
    if identity["catalogVersionMatchesManifest"] is False:
        result["warnings"].append(
            "Catalog packageVersion differs from a statically parsed manifest version; "
            "the catalog value is prioritized for the exact-version query."
        )
    if identity["identityBlockers"] or not identity["manager"] or not identity["name"]:
        result["status"] = "package-identity-blocked"
        finalize_coverage(result)
        return result

    manager = identity["manager"]
    name = identity["name"]
    requested = identity["requestedVersion"]
    try:
        payload, registry_meta = load_registry(
            opener, manager, name, registry_dir, args.timeout, args.refresh_registry
        )
    except RegistryNotFound:
        result["registry"]["status"] = "package-not-found"
        result["registry"]["httpStatus"] = 404
        result["status"] = "registry-package-not-found"
        result["blockers"].append({
            "code": "registry-package-not-found",
            "message": f"Official {manager} registry has no exact package named {name}.",
        })
        finalize_coverage(result)
        return result
    except (RequestFailed, json.JSONDecodeError, UnicodeDecodeError, OSError) as exc:
        result["registry"]["status"] = "query-failed"
        result["status"] = "registry-query-failed"
        result["blockers"].append({
            "code": "registry-query-failed", "message": f"{type(exc).__name__}: {str(exc)[:500]}"
        })
        finalize_coverage(result)
        return result

    result["registry"].update(registry_meta)
    result["registry"]["status"] = "ok"
    info = payload.get("info") if manager == "pypi" else payload
    if not isinstance(info, dict):
        info = {}
    latest = str(info.get("version") or "") if manager == "pypi" else str((payload.get("dist-tags") or {}).get("latest") or "")
    result["registry"]["latestVersion"] = latest or None
    releases = payload.get("releases") if manager == "pypi" else payload.get("versions")
    if not isinstance(releases, dict):
        releases = {}
    version_manifest: Optional[Dict[str, Any]] = None
    if manager == "npm" and latest and isinstance(releases.get(latest), dict):
        version_manifest = releases[latest]
    result["registry"]["identity"] = registry_identity(manager, info, version_manifest)
    # PyPI's /info license fields describe the latest release. Keep them
    # separate unless latest is also the requested exact version.
    latest_declarations = registry_declarations(manager, info, version_manifest)
    for declaration in latest_declarations:
        declaration["appliesToVersion"] = latest or None
        declaration["versionRelationship"] = (
            "exact-catalog-version" if requested == latest and latest
            else "latest-metadata-not-requested-version"
        )
    result["registry"]["latestMetadataDeclarations"] = latest_declarations

    exact_files: Sequence[Any] = []
    if requested:
        result["exactVersion"]["releasePresent"] = requested in releases
        result["coverage"]["exactVersionReleasePresent"] = requested in releases
        if manager == "pypi":
            exact_files = releases.get(requested) or []
            result["exactVersion"]["registryArtifactCount"] = len(exact_files) if isinstance(exact_files, list) else 0
            exact_artifacts = pypi_artifacts(manager, requested, exact_files if isinstance(exact_files, list) else [])
        else:
            exact_version_manifest = releases.get(requested)
            if isinstance(exact_version_manifest, dict):
                if requested != latest:
                    exact_declarations = registry_declarations(
                        manager, exact_version_manifest, exact_version_manifest
                    )
                    for declaration in exact_declarations:
                        declaration["appliesToVersion"] = requested
                        declaration["versionRelationship"] = "exact-catalog-version"
                    result["declarations"].extend(exact_declarations)
                exact_artifacts = npm_artifact(requested, exact_version_manifest)
                exact_files = exact_artifacts
                result["exactVersion"]["registryArtifactCount"] = len(exact_artifacts)
            else:
                exact_artifacts = []
                result["exactVersion"]["registryArtifactCount"] = 0
        result["exactVersion"]["supportedArtifactCount"] = len(exact_artifacts)
    else:
        exact_artifacts = []
        result["blockers"].append({
            "code": "requested-version-undetermined",
            "message": "No unique catalog/manifest version; latest, if used, is not version-corresponding evidence.",
        })

    selected_version: Optional[str]
    if exact_artifacts:
        selected_version = requested
        selection = "exact-catalog-version"
        candidates = exact_artifacts
        result["coverage"]["exactVersionReleasePresent"] = result["exactVersion"]["releasePresent"]
        result["coverage"]["exactVersionArtifactAvailable"] = result["exactVersion"]["registryArtifactCount"] > 0
        result["coverage"]["exactVersionSupportedArtifactSelected"] = True
    else:
        if requested:
            code = ("requested-version-absent" if not result["exactVersion"]["releasePresent"]
                    else "requested-version-has-no-supported-artifact")
            result["blockers"].append({
                "code": code,
                "message": f"No supported published artifact for requested version {requested}; "
                           "latest registry version is recorded separately when available.",
            })
        if not latest:
            result["status"] = "no-exact-version-and-no-latest"
            result["selectedVersion"] = None
            finalize_coverage(result)
            return result
        if manager == "pypi":
            latest_files = releases.get(latest) or []
            candidates = pypi_artifacts(manager, latest, latest_files if isinstance(latest_files, list) else [])
        else:
            latest_manifest = releases.get(latest) if isinstance(releases.get(latest), dict) else {}
            candidates = npm_artifact(latest, latest_manifest)
        selected_version = latest
        selection = "latest-fallback-not-catalog-version"
        result["coverage"]["latestFallback"] = True
        result["warnings"].append(
            f"Requested {requested}; recording latest {latest} only. This is not evidence for {requested}."
        )

    result["selectedVersion"] = selected_version
    result["selection"] = selection
    candidates.sort(key=artifact_priority)
    if not candidates:
        result["status"] = "no-supported-artifact"
        result["blockers"].append({
            "code": "no-supported-artifact",
            "message": f"Registry has no downloadable wheel/sdist/tarball for {selected_version}.",
        })
        finalize_coverage(result)
        return result

    candidates = candidates[:max(1, args.max_artifacts)]
    any_download = False
    any_parse = False
    download_failed = False
    parse_failed = False
    for index, artifact in enumerate(candidates, start=1):
        artifact_record: Dict[str, Any] = dict(artifact)
        artifact_record.update({
            "versionRelationship": (
                "exact-catalog-version" if selection == "exact-catalog-version"
                else "latest-fallback-not-catalog-version"
            ),
            "downloadStatus": "not-attempted",
            "parseStatus": "not-attempted",
            "sha256": None,
            "localPath": None,
            "evidenceFiles": [],
            "declarations": [],
            "readmeDeclarations": [],
            "errors": [],
        })
        try:
            downloaded, downloaded_path = download_artifact(
                opener, artifact, downloads_dir / safe_id, args.timeout, args.max_artifact_bytes
            )
            artifact_record.update(downloaded)
            any_download = True
            if artifact["version"] == requested and selection == "exact-catalog-version":
                result["coverage"]["exactVersionArtifactDownloaded"] = True
            if selection.startswith("latest"):
                result["coverage"]["latestVersionArtifactDownloaded"] = True
            result["coverage"]["artifactDownloaded"] = True
        except (RequestFailed, ArtifactTooLarge, ChecksumMismatch, OSError) as exc:
            artifact_record["downloadStatus"] = (
                "rejected-too-large" if isinstance(exc, ArtifactTooLarge)
                else "checksum-mismatch" if isinstance(exc, ChecksumMismatch)
                else "failed"
            )
            error = f"{type(exc).__name__}: {str(exc)[:500]}"
            artifact_record["errors"].append(error)
            result["warnings"].append(f"{artifact['filename']}: {error}")
            download_failed = True
            result["artifacts"].append(artifact_record)
            continue

        try:
            parsed = parse_archive(
                downloaded_path, artifact, manager, documents_dir, safe_id, index,
                args.max_document_bytes,
            )
            artifact_record.update(parsed)
            artifact_record["parseStatus"] = "parsed"
            any_parse = True
            result["coverage"]["artifactParsed"] = True
            for declaration in parsed["declarations"]:
                declaration["artifactVersion"] = artifact["version"]
                declaration["artifactFilename"] = artifact["filename"]
                declaration["versionRelationship"] = artifact_record["versionRelationship"]
                result["declarations"].append(declaration)
            for declaration in parsed["readmeDeclarations"]:
                declaration["artifactVersion"] = artifact["version"]
                declaration["artifactFilename"] = artifact["filename"]
                declaration["versionRelationship"] = artifact_record["versionRelationship"]
                result["readmeDeclarations"].append(declaration)
            for evidence in parsed["evidenceFiles"]:
                evidence["artifactVersion"] = artifact["version"]
                evidence["artifactFilename"] = artifact["filename"]
                evidence["versionRelationship"] = artifact_record["versionRelationship"]
        except Exception as exc:  # Malformed archives must not abort the remaining root packages.
            artifact_record["parseStatus"] = "failed"
            error = f"{type(exc).__name__}: {str(exc)[:500]}"
            artifact_record["errors"].append(error)
            result["warnings"].append(f"{artifact['filename']}: archive parse failed: {error}")
            parse_failed = True
        result["artifacts"].append(artifact_record)

    if any_parse:
        result["status"] = (
            "exact-version-evidence-collected" if selection == "exact-catalog-version"
            else "latest-fallback-evidence-collected"
        )
    elif download_failed and not any_download:
        result["status"] = (
            "exact-version-download-failed" if selection == "exact-catalog-version"
            else "latest-fallback-download-failed"
        )
        result["blockers"].append({"code": "artifact-download-failed",
                                   "message": "No selected artifact could be downloaded and checksum-verified."})
    elif parse_failed:
        result["status"] = "artifact-parse-failed"
        result["blockers"].append({"code": "artifact-parse-failed",
                                   "message": "Downloaded artifact bytes could not be parsed as a supported archive."})
    else:
        result["status"] = "no-usable-artifact"

    all_spdx: Set[str] = set()
    full_spdx: Set[str] = set()
    for declaration in result["declarations"] + result["readmeDeclarations"]:
        all_spdx.update(declaration.get("spdxCandidates") or [])
    for artifact in result["artifacts"]:
        for evidence in artifact.get("evidenceFiles", []):
            all_spdx.update(evidence.get("detectedSpdx") or [])
            if evidence.get("fullTextCandidate"):
                full_spdx.update(evidence.get("detectedSpdx") or [])
    result["detectedSpdxCandidates"] = sorted(all_spdx)
    result["fullTextSpdxCandidates"] = sorted(full_spdx)
    if download_failed and any_download:
        result["warnings"].append("At least one selected artifact failed, but another artifact was usable.")
    finalize_coverage(result)
    return result


def selected_by_filters(package: Dict[str, Any], filters: Sequence[str]) -> bool:
    if not filters:
        return True
    haystack = " ".join([
        str(package.get("packageKey") or ""),
        str(package.get("packageName") or ""),
        " ".join(package.get("entryIds") or []),
        str(package.get("upstreamPath") or ""),
    ]).lower()
    return any(item.lower() in haystack for item in filters)


def package_lists(results: Sequence[Dict[str, Any]], predicate: Any) -> List[Dict[str, Any]]:
    return [
        {"packageKey": item["packageKey"], "packageName": item["packageName"],
         "packageManager": item["packageManager"], "requestedVersion": item["requestedVersion"],
         "latestVersion": (item.get("registry") or {}).get("latestVersion"),
         "status": item["status"]}
        for item in results if predicate(item)
    ]


def build_summary(results: Sequence[Dict[str, Any]], total_root_package_count: int) -> Dict[str, Any]:
    def count(predicate: Any) -> int:
        return sum(1 for item in results if predicate(item))

    coverage = lambda item, key: bool(item.get("coverage", {}).get(key))
    status_counts = dict(sorted(Counter(item["status"] for item in results).items()))
    exact_absent = [item for item in results if item.get("requestedVersion")
                    and not item["exactVersion"]["releasePresent"]
                    and item["registry"].get("status") == "ok"]
    exact_release_empty = [item for item in results if item.get("requestedVersion")
                           and item["exactVersion"]["releasePresent"]
                           and item["exactVersion"]["registryArtifactCount"] == 0]
    terminal_download_failed = [
        item for item in results
        if item["status"] in {"exact-version-download-failed", "latest-fallback-download-failed"}
    ]

    def exact_artifact_has(item: Dict[str, Any], field: str) -> bool:
        for artifact in item.get("artifacts", []):
            if artifact.get("versionRelationship") != "exact-catalog-version":
                continue
            for evidence in artifact.get("evidenceFiles", []):
                if field == "licenseTextSaved" and "license-text" in evidence.get("categories", []):
                    return True
                if field == "fullText" and evidence.get("fullTextCandidate"):
                    return True
                if field == "notice" and "NOTICE" in evidence.get("nameKinds", []):
                    return True
        return False

    return {
        "rootPackageCountInInventory": total_root_package_count,
        "selectedPackageCount": len(results),
        "harnessPackageCount": sum(item.get("sourceKind") == "vendored-harness" for item in results),
        "supportPackageCount": sum(item.get("sourceKind") == "support-tool" for item in results),
        "packageManagerCounts": dict(sorted(Counter(item["packageManager"] for item in results if item["packageManager"]).items())),
        "statusCounts": status_counts,
        "exactVersionReleasePresentPackageCount": count(lambda p: coverage(p, "exactVersionReleasePresent")),
        "exactVersionAnyRegistryArtifactPackageCount": count(lambda p: p["exactVersion"]["registryArtifactCount"] > 0),
        "exactVersionSupportedArtifactPackageCount": count(lambda p: p["exactVersion"]["supportedArtifactCount"] > 0),
        "exactVersionDownloadedPackageCount": count(lambda p: coverage(p, "exactVersionArtifactDownloaded")),
        "exactVersionParsedPackageCount": count(lambda p: any(
            a.get("parseStatus") == "parsed" and a.get("versionRelationship") == "exact-catalog-version"
            for a in p.get("artifacts", [])
        )),
        "requestedVersionAbsentPackageCount": len(exact_absent),
        "requestedVersionPresentButEmptyPackageCount": len(exact_release_empty),
        "noExactVersionArtifactPackageCount": count(lambda p: (
            p["registry"].get("status") == "ok" and bool(p.get("requestedVersion"))
            and p["exactVersion"]["registryArtifactCount"] == 0
        )),
        "latestFallbackUsedPackageCount": count(lambda p: coverage(p, "latestFallback")),
        "latestFallbackDownloadedPackageCount": count(lambda p: coverage(p, "latestVersionArtifactDownloaded")),
        "registryPackageMissingCount": count(lambda p: p["status"] == "registry-package-not-found"),
        "registryQueryFailedCount": count(lambda p: p["status"] == "registry-query-failed"),
        "packageIdentityBlockedCount": count(lambda p: p["status"] == "package-identity-blocked"),
        "terminalDownloadFailurePackageCount": len(terminal_download_failed),
        "packagesWithAnyArtifactDownloadFailureCount": count(lambda p: any(
            a.get("downloadStatus") in {"failed", "rejected-too-large", "checksum-mismatch"}
            for a in p.get("artifacts", [])
        )),
        "failedArtifactDownloadCount": sum(
            1 for p in results for a in p.get("artifacts", [])
            if a.get("downloadStatus") in {"failed", "rejected-too-large", "checksum-mismatch"}
        ),
        "artifactParseFailedPackageCount": count(lambda p: p["status"] == "artifact-parse-failed"),
        "noSupportedArtifactPackageCount": count(lambda p: p["status"] in {
            "no-supported-artifact", "no-exact-version-and-no-latest", "no-usable-artifact"
        }),
        "anyArtifactDownloadedPackageCount": count(lambda p: coverage(p, "artifactDownloaded")),
        "anyArtifactParsedPackageCount": count(lambda p: coverage(p, "artifactParsed")),
        "downloadedArtifactCount": sum(
            1 for p in results for a in p.get("artifacts", [])
            if a.get("downloadStatus") in {"downloaded", "cached"} and a.get("sha256")
        ),
        "parsedArtifactCount": sum(
            1 for p in results for a in p.get("artifacts", []) if a.get("parseStatus") == "parsed"
        ),
        "savedLegalDocumentCount": sum(
            len(a.get("evidenceFiles", [])) for p in results for a in p.get("artifacts", [])
        ),
        "licenseFileFoundPackageCount": count(lambda p: coverage(p, "licenseFileFound")),
        "licenseTextSavedPackageCount": count(lambda p: coverage(p, "licenseTextSaved")),
        "exactVersionLicenseTextSavedPackageCount": count(lambda p: exact_artifact_has(p, "licenseTextSaved")),
        "latestFallbackOnlyLicenseTextSavedPackageCount": count(
            lambda p: coverage(p, "licenseTextSaved") and not exact_artifact_has(p, "licenseTextSaved")
        ),
        "recognizedFullTextCandidatePackageCount": count(lambda p: coverage(p, "recognizedFullTextCandidate")),
        "exactVersionFullTextCandidatePackageCount": count(lambda p: exact_artifact_has(p, "fullText")),
        "latestFallbackOnlyFullTextCandidatePackageCount": count(
            lambda p: coverage(p, "recognizedFullTextCandidate") and not exact_artifact_has(p, "fullText")
        ),
        "rootScopedLicenseTextSavedPackageCount": count(lambda p: coverage(p, "rootScopedLicenseTextSaved")),
        "rootScopedRecognizedFullTextCandidatePackageCount": count(lambda p: coverage(p, "rootScopedRecognizedFullTextCandidate")),
        "noticeFileFoundPackageCount": count(lambda p: coverage(p, "noticeFileFound")),
        "exactVersionNoticeFilePackageCount": count(lambda p: exact_artifact_has(p, "notice")),
        "rootScopedNoticeFilePackageCount": count(lambda p: any(
            "NOTICE" in f.get("nameKinds", []) and not f.get("dependencyPathSuspected")
            for a in p.get("artifacts", []) for f in a.get("evidenceFiles", [])
        )),
        "dependencyPathNoticeFilePackageCount": count(lambda p: any(
            "NOTICE" in f.get("nameKinds", []) and f.get("dependencyPathSuspected")
            for a in p.get("artifacts", []) for f in a.get("evidenceFiles", [])
        )),
        "attributionFileFoundPackageCount": count(lambda p: coverage(p, "attributionFileFound")),
        "authorsFileFoundPackageCount": count(lambda p: coverage(p, "authorsFileFound")),
        "copyrightFileFoundPackageCount": count(lambda p: coverage(p, "copyrightFileFound")),
        "copyingFileFoundPackageCount": count(lambda p: coverage(p, "copyingFileFound")),
        "copyrightLineInLegalDocumentPackageCount": count(lambda p: coverage(p, "copyrightLineFound")),
        "noticeLikeCopyrightLinePackageCount": count(lambda p: coverage(p, "noticeLikeCopyrightLineFound")),
        "spdxDeclarationCandidatePackageCount": count(lambda p: coverage(p, "declarationFound")),
        "sourceCommitCorrespondenceProvenPackageCount": 0,
        "catalogMutation": "none",
        "legalApprovalGranted": False,
        "lists": {
            "exactVersionPackages": package_lists(results, lambda p: p["exactVersion"]["supportedArtifactCount"] > 0),
            "latestFallbackPackages": package_lists(results, lambda p: coverage(p, "latestFallback")),
            "registryPackageMissing": package_lists(results, lambda p: p["status"] == "registry-package-not-found"),
            "requestedVersionAbsent": package_lists(results, lambda p: p in exact_absent),
            "downloadFailed": package_lists(results, lambda p: p in terminal_download_failed),
            "licenseTextSaved": package_lists(results, lambda p: coverage(p, "licenseTextSaved")),
            "recognizedFullTextCandidate": package_lists(results, lambda p: coverage(p, "recognizedFullTextCandidate")),
            "noticeFound": package_lists(results, lambda p: coverage(p, "noticeFileFound")),
        },
        "note": (
            "Counts are evidence/coverage only. licenseTextSaved means at least one LICENSE/COPYING "
            "or license-directory document was saved; recognizedFullTextCandidate additionally "
            "requires local license-text markers. Registry existence and equal versions do not "
            "prove source-commit correspondence or legal sufficiency."
        ),
    }


def run(args: argparse.Namespace) -> int:
    inventory_path = Path(args.inventory)
    catalog_path = Path(args.catalog)
    output_path = Path(args.output)
    downloads_dir = Path(args.downloads_dir)
    documents_dir = Path(args.documents_dir)
    registry_dir = Path(args.registry_dir)
    inventory = json.loads(inventory_path.read_text(encoding="utf-8"))
    packages = inventory.get("packages") or []
    if not packages:
        raise SystemExit("Inventory contains no root packages")
    catalog_by_id: Dict[str, Dict[str, Any]] = {}
    catalog_sha256: Optional[str] = None
    if catalog_path.is_file():
        catalog_bytes = catalog_path.read_bytes()
        catalog_sha256 = sha256_bytes(catalog_bytes)
        catalog = json.loads(catalog_bytes.decode("utf-8"))
        catalog_by_id = {entry["id"]: entry for entry in catalog.get("entries", []) if entry.get("id")}

    filters: List[str] = []
    for value in args.only or []:
        filters.extend(item.strip() for item in value.split(",") if item.strip())
    selected = [package for package in packages if selected_by_filters(package, filters)]
    selected.sort(key=lambda package: str(package.get("packageKey", "")).lower())
    if not selected:
        raise SystemExit(f"No root packages matched --only {filters}")

    opener = build_opener()
    results: List[Dict[str, Any]] = []
    for index, package in enumerate(selected, start=1):
        print(f"[{index}/{len(selected)}] {package.get('packageKey')}", flush=True)
        result = audit_package(
            opener, package, catalog_by_id, args, downloads_dir, documents_dir, registry_dir
        )
        results.append(result)
        print(f"  {result['status']}; {result['packageManager']}:{result['packageName']} "
              f"requested={result['requestedVersion']} selected={result['selectedVersion']}", flush=True)

    summary = build_summary(results, len(packages))
    report = {
        "schemaVersion": SCHEMA_VERSION,
        "kind": "root-package-published-artifact-license-evidence",
        "deterministic": {
            "generatedAtOmitted": True,
            "sorting": "packageKey; archive paths sorted within each artifact",
            "absolutePathsOmitted": True,
            "registryCacheMayChangeNetworkOrigin": True,
        },
        "scope": {
            "rootPackagesOnly": True,
            "transitiveDependenciesQueried": False,
            "packageCountInInventory": len(packages),
            "selectedPackageCount": len(selected),
            "onlyFilters": filters,
            "externalCatalogEntriesIncluded": False,
        },
        "input": {
            "inventoryPath": display_path(inventory_path),
            "inventorySHA256": sha256_bytes(inventory_path.read_bytes()),
            "catalogPath": display_path(catalog_path) if catalog_path.is_file() else None,
            "catalogSHA256": catalog_sha256,
            "catalogLicenseFieldsReadOnly": [
                "licenseStatus", "licenseMissing", "releaseAllowed", "packageVersion"
            ],
        },
        "methodology": {
            "networkHosts": "Official PyPI (pypi.org/files.pythonhosted.org) and npm "
                            "(registry.npmjs.org) metadata/artifact URLs only",
            "execution": "No setup.py, pyproject build, pip/npm install, package code, or archived "
                         "program is executed. zip/tar members are read as data; no extraction.",
            "versionSelection": "Use the unique catalog packageVersion when present, otherwise the "
                                "single statically parsed manifest version. If no supported exact "
                                "artifact exists, latest is downloaded and explicitly labelled "
                                "latest-fallback-not-catalog-version.",
            "nameSelection": "Only explicit statically parsed root manifest names are queried; "
                             "ambiguous or absent names remain blockers and no fuzzy/similar-name "
                             "search is used.",
            "sourceCommitCorrespondence": "false/unproven for every package; equal version does not "
                                           "prove the pinned commit or reproducible provenance.",
            "evidenceScope": "All legal-named members are recorded, with dependencyPathSuspected "
                             "for node_modules/site-packages/dist-packages and common vendored / "
                             "third-party directory names. These are path heuristics, not legal "
                             "ownership determinations. Root-scoped counts exclude suspected "
                             "dependency paths. No dependency registry query is performed.",
            "copyrightScope": "Copyright lines are extracted only from saved legal/attribution "
                              "documents, not from all source files. Absence is not proof that no "
                              "copyright header exists elsewhere; ownership is not adjudicated.",
            "candidateSpdx": "Heuristic candidates from registry/core metadata and legal documents; "
                             "not legal conclusions or approval.",
            "fullText": "Conservative local-license-inventory markers plus ISC/MPL/BSD permission "
                        "text patterns in this script. Unknown/non-marker license documents are "
                        "still saved and counted as licenseTextSaved, not silently discarded.",
            "limits": {
                "maxArtifactBytes": args.max_artifact_bytes,
                "maxDocumentBytes": args.max_document_bytes,
                "maxArtifactsPerPackage": args.max_artifacts,
                "maxRegistryBytes": MAX_REGISTRY_BYTES,
                "maxMetadataBytes": MAX_METADATA_BYTES,
                "maxReadmeBytes": MAX_README_BYTES,
                "maxArchiveMembers": MAX_MEMBERS,
            },
            "catalogMutation": "none; catalog licenseStatus, licenseMissing and releaseAllowed are "
                               "not written or inferred as approved",
        },
        "summary": summary,
        "packages": results,
    }
    json_dump(output_path, report)
    summary_path = output_path.with_suffix(".summary.json")
    json_dump(summary_path, {
        "schemaVersion": SCHEMA_VERSION,
        "kind": "root-artifact-license-summary",
        "scope": report["scope"],
        "input": report["input"],
        "sourceCommitCorrespondence": "false/unproven for every package",
        "legalApprovalGranted": False,
        "summary": summary,
    })
    print(json.dumps({key: value for key, value in summary.items() if key != "lists"},
                     ensure_ascii=False, indent=2))
    print(f"Wrote {output_path}")
    print(f"Wrote {summary_path}")
    return 0


def main(argv: Optional[Sequence[str]] = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--inventory", default=str(PROJECT_ROOT / DEFAULT_INVENTORY))
    parser.add_argument("--catalog", default=str(PROJECT_ROOT / DEFAULT_CATALOG))
    parser.add_argument("--output", default=str(PROJECT_ROOT / DEFAULT_OUTPUT))
    parser.add_argument("--downloads-dir", default=str(PROJECT_ROOT / DEFAULT_DOWNLOADS))
    parser.add_argument("--documents-dir", default=str(PROJECT_ROOT / DEFAULT_DOCUMENTS))
    parser.add_argument("--registry-dir", default=str(PROJECT_ROOT / DEFAULT_REGISTRY))
    parser.add_argument("--only", action="append",
                        help="Filter packageKey/name/entry ID/upstream path; repeat or comma-separate")
    parser.add_argument("--refresh-registry", action="store_true",
                        help="Ignore cached registry JSON and query again")
    parser.add_argument("--timeout", type=float, default=30.0)
    parser.add_argument("--max-artifact-bytes", type=int, default=64 * 1024 * 1024)
    parser.add_argument("--max-document-bytes", type=int, default=8 * 1024 * 1024)
    parser.add_argument("--max-artifacts", type=int, default=3)
    args = parser.parse_args(argv)
    return run(args)


if __name__ == "__main__":
    raise SystemExit(main())
