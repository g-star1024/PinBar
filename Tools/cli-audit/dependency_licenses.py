#!/usr/bin/env python3
"""Collect license-text evidence for resolved transitive dependencies.

This tool enumerates the exact artifacts named by the resolved pip JSON
reports and npm package-lock files behind ``sbom-resolution.json``.  It does
not trust registry license fields as proof and never runs pip, npm, setup.py,
package managers, lifecycle scripts, or archived programs.  Wheels/tarballs
are downloaded as opaque data, checksum-checked, and inspected member by
member without extracting the archive.

Outputs are forensic candidates, not legal approval.  A missing NOTICE file
does not prove that no notice obligation exists.  GPL/AGPL, other copyleft,
proprietary/commercial, and source-available restrictions require manual
legal review, especially when reached through a transitive dependency.
"""

from __future__ import annotations

import argparse
import base64
import binascii
import hashlib
import json
import os
import re
import shutil
import tarfile
import time
import urllib.error
import urllib.parse
import urllib.request
import zipfile
from collections import Counter, defaultdict
from concurrent.futures import ThreadPoolExecutor, as_completed
from datetime import datetime, timezone
from email.parser import Parser as EmailParser
from pathlib import Path, PurePosixPath
from typing import Any, Dict, Iterable, List, Optional, Sequence, Set, Tuple

SCHEMA_VERSION = 1
DETECTOR_VERSION = "dependency-license-text-v10"
PROJECT_ROOT = Path(__file__).resolve().parents[2]
DEFAULT_INPUT = "build/verification/sbom-resolution.json"
DEFAULT_OUTPUT = "build/verification/dependency-licenses.json"
DEFAULT_CACHE = "build/verification/dependency-license-cache"
DEFAULT_DOCUMENTS = "build/verification/dependency-license-documents"
USER_AGENT = "PinBar-dependency-license-forensics/1.0 (read-only artifact audit)"
OFFICIAL_HOSTS = {"pypi.org", "pythonhosted.org", "npmjs.org", "npmjs.com"}
OFFICIAL_SUFFIXES = (".pypi.org", ".pythonhosted.org", ".npmjs.org", ".npmjs.com")

MAX_ARTIFACT_BYTES = 128 * 1024 * 1024
MAX_MEMBERS = 100000
MAX_DOCUMENT_BYTES = 8 * 1024 * 1024
MAX_METADATA_BYTES = 8 * 1024 * 1024
MAX_README_BYTES = 2 * 1024 * 1024
MAX_DOCUMENTS_PER_ARTIFACT = 2000
MAX_DOCUMENT_TOTAL_BYTES = 32 * 1024 * 1024
MAX_COPYRIGHT_LINES = 100
MAX_README_SECTIONS = 5
MAX_ERROR_CHARS = 1200

LICENSE_DIR_NAMES = {
    "license", "licenses", "licence", "licences", "license-files",
    "license_files", "licensedocs", "legal",
}
CODE_SUFFIXES = {
    ".py", ".pyc", ".pyo", ".js", ".mjs", ".cjs", ".jsx", ".ts", ".tsx",
    ".go", ".rs", ".java", ".c", ".cc", ".cpp", ".h", ".hpp", ".rb", ".php",
    ".pl", ".lua", ".sh", ".bash", ".zsh", ".ps1", ".bat", ".cmd", ".swift",
    ".kt", ".kts", ".scala", ".cs", ".fs", ".vb", ".sql", ".dll", ".so",
    ".dylib", ".exe", ".bin", ".class", ".jar", ".war", ".node", ".wasm",
    ".png", ".jpg", ".jpeg", ".gif", ".ico", ".icns", ".pdf", ".zip", ".gz",
    ".tgz", ".bz2", ".xz", ".7z", ".rar", ".mp3", ".mp4", ".mov", ".ttf",
    ".otf", ".woff", ".woff2", ".eot",
}
README_RE = re.compile(r"^readme(?:[._-].*)?$", re.I)
SPDX_LINE_RE = re.compile(r"SPDX-License-Identifier\s*:\s*([^\n\r]+)", re.I)
COPYRIGHT_LINE_RE = re.compile(
    r"(?i)(?:copyright|spdx-filecopyrighttext|©|版权所有|著作权所有)"
)
NOTICE_COPYRIGHT_RE = re.compile(
    r"(?i)(?:spdx-filecopyrighttext|copyright\s*(?:\(c\)|©)?\s*\d{4}"
    r"|copyright\s*(?:\(c\)|©)|©\s*\d{4}|版权所有|著作权所有)"
)
SPDX_TOKEN_RE = re.compile(
    r"\b(?:AGPL|GPL|LGPL|MPL|EPL|CDDL|Apache|MIT|ISC|BSD|0BSD|Zlib|BSL|"
    r"Unlicense|CC0|CC-BY|CC-BY-SA|Python|PSF|WTFPL|OpenSSL|SSPL|BUSL|"
    r"Elastic|LicenseRef)[A-Za-z0-9.+-]*\b",
    re.I,
)
COMMERCIAL_PATTERNS: Sequence[Tuple[str, re.Pattern[str]]] = [
    ("proprietary-license-declaration", re.compile(
        r"(?i)(?:this|the\s+software|the\s+package|the\s+code)\s+(?:is|remains)\s+proprietary"
        r"|(?:licensed|distributed|provided)\s+under\s+(?:a\s+)?proprietary\s+(?:license|agreement)"
        r"|proprietary\s+license\s+(?:is\s+)?(?:required|applies|governs|is\s+granted)"
        r"|\bclosed[- ]source\s+(?:license|software\s+license|distribution)"
        r"|\ball rights reserved\s*[.,;]?\s*(?:no part|without|all other rights|and no)",
    )),
    ("commercial-use-restriction", re.compile(
        r"(?i)commercial\s+(?:use|usage|distribution|redistribution|exploitation)\s+"
        r"(?:is\s+|are\s+)?(?:not\s+(?:permitted|allowed|authorized)|prohibited|forbidden)"
        r"|(?:requires?|need|needs)\s+(?:a\s+)?commercial\s+license"
        r"|commercial\s+license\s+(?:is\s+)?required"
        r"|not\s+(?:for\s+)?commercial\s+(?:use|usage)"
        r"|(?:for\s+)?non[- ]commercial\s+(?:use|purposes?|distribution)\s+only"
        r"|not\s+(?:for\s+)?commercial\s+(?:use|usage|distribution)"
        r"|evaluation\s+(?:only|license)|internal\s+use\s+only"
        r"|requires?\s+(?:a\s+)?(?:paid\s+)?(?:license\s+key|subscription)"
        r"|no\s+redistribution\b|redistribution\s+is\s+prohibited",
    )),
    ("source-available-or-business-restriction", re.compile(
        r"(?i)business\s+source\s+license|\bBUSL-1\.1\b|commons\s+clause"
        r"|elastic\s+license\s+v?2|server\s+side\s+public\s+license|\bSSPL\b"
        r"|source[- ]available\s+license",
    )),
]

# Exact-ish text markers.  These are candidates, not a legal conclusion about
# applicability, version selection, or whether an exception applies.
LICENSE_PATTERNS: Sequence[Tuple[str, re.Pattern[str]]] = [
    ("AGPL-3.0", re.compile(r"(?i)GNU\s+AFFERO\s+GENERAL\s+PUBLIC\s+LICENSE[\s\S]{0,160}(?:Version\s+3|v3)|\bAGPL-3\.0[A-Za-z0-9.+-]*|\bAGPLv3\b")),
    ("AGPL-1.0", re.compile(r"(?i)GNU\s+AFFERO\s+GENERAL\s+PUBLIC\s+LICENSE[\s\S]{0,160}(?:Version\s+1|v1)|\bAGPL-1\.0[A-Za-z0-9.+-]*")),
    ("GPL-3.0", re.compile(r"(?i)GNU\s+GENERAL\s+PUBLIC\s+LICENSE[\s\S]{0,160}(?:Version\s+3|v3)|\bGPL-3\.0[A-Za-z0-9.+-]*|\bGPLv3\b")),
    ("GPL-2.0", re.compile(r"(?i)GNU\s+GENERAL\s+PUBLIC\s+LICENSE[\s\S]{0,160}(?:Version\s+2(?:\.0)?|v2)|\bGPL-2\.0[A-Za-z0-9.+-]*|\bGPLv2\b")),
    ("GPL-1.0", re.compile(r"(?i)GNU\s+GENERAL\s+PUBLIC\s+LICENSE[\s\S]{0,160}(?:Version\s+1|v1)|\bGPL-1\.0[A-Za-z0-9.+-]*")),
    ("LGPL-3.0", re.compile(r"(?i)GNU\s+LESSER\s+GENERAL\s+PUBLIC\s+LICENSE[\s\S]{0,160}(?:Version\s+3|v3)|\bLGPL-3\.0[A-Za-z0-9.+-]*|\bLGPLv3\b")),
    ("LGPL-2.1", re.compile(r"(?i)GNU\s+LESSER\s+GENERAL\s+PUBLIC\s+LICENSE[\s\S]{0,160}(?:Version\s+2\.1|v2\.1)|\bLGPL-2\.1[A-Za-z0-9.+-]*|\bLGPLv2\.1\b")),
    ("LGPL-2.0", re.compile(r"(?i)GNU\s+(?:LIBRARY|LESSER)\s+GENERAL\s+PUBLIC\s+LICENSE[\s\S]{0,160}(?:Version\s+2(?:\.0)?|v2)|\bLGPL-2\.0[A-Za-z0-9.+-]*|\bLGPLv2\b")),
    ("MPL-2.0", re.compile(r"(?i)Mozilla\s+Public\s+License[^\n]{0,60}2\.0|\bMPL-2\.0\b")),
    ("MPL-1.1", re.compile(r"(?i)Mozilla\s+Public\s+License[^\n]{0,60}1\.1|\bMPL-1\.1\b")),
    ("EPL-2.0", re.compile(r"(?i)Eclipse\s+Public\s+License[^\n]{0,60}2\.0|\bEPL-2\.0\b")),
    ("EPL-1.0", re.compile(r"(?i)Eclipse\s+Public\s+License[^\n]{0,60}1\.0|\bEPL-1\.0\b")),
    ("CDDL-1.0", re.compile(r"(?i)Common\s+Development\s+and\s+Distribution\s+License|\bCDDL-1\.0\b")),
    ("Apache-2.0", re.compile(r"(?i)Apache(?:\s+Software\s+License)?(?:\s+License)?(?:\s*,?\s*Version)?\s+2\.0|\bApache-2\.0\b")),
    ("Apache-1.1", re.compile(r"(?i)Apache\s+Software\s+License[^\n]{0,80}Version\s+1\.1|\bApache-1\.1\b")),
    ("ISC", re.compile(r"(?i)\bISC\s+License\b|Permission\s+to\s+use,\s+copy,\s+modify,\s+and/or\s+distribute\s+this\s+software")),
    ("0BSD", re.compile(r"(?i)\b0BSD\b|Zero-Clause\s+BSD")),
    ("BSD-3-Clause", re.compile(r"(?i)\bBSD-3-Clause\b|Neither\s+the\s+name\s+of[^\n]+\s+nor\s+the\s+names\s+of\s+(?:its|their)\s+contributors")),
    ("BSD-2-Clause", re.compile(r"(?i)\bBSD-2-Clause\b|Redistributions\s+of\s+source\s+code\s+must\s+retain\s+the\s+above\s+copyright\s+notice")),
    ("MIT", re.compile(r"(?i)\bMIT\s+License\b|\blicense\s*:\s*MIT\b|Permission\s+is\s+hereby\s+granted,\s+free\s+of\s+charge|\bMIT\b")),
    ("Zlib", re.compile(r"(?i)\bzlib\s+License\b|This\s+software\s+is\s+provided\s+'as-is',\s+without\s+any\s+express\s+or\s+implied\s+warranty")),
    ("BSL-1.0", re.compile(r"(?i)Boost\s+Software\s+License\s+1\.0|\bBSL-1\.0\b")),
    ("Unlicense", re.compile(r"(?i)\bThe\s+Unlicense\b|\bUnlicense\b")),
    ("CC0-1.0", re.compile(r"(?i)\bCC0(?:-1\.0)?\b|Creative\s+Commons\s+Zero")),
    ("CC-BY-SA-4.0", re.compile(r"(?i)\bCC-BY-SA-4\.0\b|Creative\s+Commons\s+Attribution-ShareAlike\s+4\.0")),
    ("CC-BY-4.0", re.compile(r"(?i)\bCC-BY-4\.0\b|Creative\s+Commons\s+Attribution\s+4\.0")),
    ("Artistic-2.0", re.compile(r"(?i)Artistic\s+License\s+2\.0|\bArtistic-2\.0\b")),
    ("Python-2.0", re.compile(r"(?i)\bPython\s+License\s+2\.0\b|\bPython-2\.0\b|PYTHON\s+SOFTWARE\s+FOUNDATION\s+LICENSE")),
]


class ArtifactError(Exception):
    """Base class for a per-artifact failure that should be reported."""

    retryable = False


class DownloadError(ArtifactError):
    retryable = True


class ChecksumMismatch(ArtifactError):
    retryable = False


class ArtifactTooLarge(ArtifactError):
    retryable = False


class ArchiveParseError(ArtifactError):
    retryable = False


def utc_now() -> str:
    return datetime.now(timezone.utc).replace(microsecond=0).isoformat()


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def sha256_file(path: Path) -> Optional[str]:
    try:
        hasher = hashlib.sha256()
        with path.open("rb") as handle:
            for chunk in iter(lambda: handle.read(1024 * 1024), b""):
                hasher.update(chunk)
        return hasher.hexdigest()
    except OSError:
        return None


def json_load(path: Path) -> Any:
    with path.open("r", encoding="utf-8") as handle:
        return json.load(handle)


def json_write_atomic(path: Path, value: Any) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    temporary = path.with_name(f".{path.name}.{os.getpid()}.{threading_ident()}.tmp")
    temporary.write_text(
        json.dumps(value, ensure_ascii=False, indent=2, sort_keys=False) + "\n",
        encoding="utf-8",
    )
    os.replace(str(temporary), str(path))


def threading_ident() -> int:
    # Avoid importing threading solely for a temp-file suffix if unavailable;
    # get_ident is still just stdlib.
    import threading
    return threading.get_ident()


def compact_error(exc: BaseException) -> str:
    text = f"{type(exc).__name__}: {exc}"
    text = re.sub(r"\s+", " ", text).strip()
    return text[:MAX_ERROR_CHARS]


def display_path(path: Path) -> str:
    try:
        return path.resolve().relative_to(PROJECT_ROOT).as_posix()
    except (OSError, ValueError):
        return str(path)


def resolve_input_path(value: str) -> Path:
    path = Path(value).expanduser()
    return path if path.is_absolute() else PROJECT_ROOT / path


def safe_component(value: str, fallback: str = "item", limit: int = 120) -> str:
    cleaned = re.sub(r"[^A-Za-z0-9._@+-]+", "_", str(value or "")).strip("._-")
    return (cleaned or fallback)[:limit]


def canonical_python_name(name: str) -> str:
    return re.sub(r"[-_.]+", "-", str(name)).lower()


def canonical_npm_name(name: str) -> str:
    return str(name).lower()


def document_package_dir(manager: str, name: str) -> str:
    if manager == "pip":
        return safe_component(canonical_python_name(name), "package")
    # Keep scoped npm names distinct from similarly spelled unscoped names.
    return safe_component(canonical_npm_name(name).replace("/", "__"), "package")


def safe_entry_slug(value: str) -> str:
    slug = re.sub(r"[^A-Za-z0-9._-]+", "_", value).strip("._-") or "entry"
    return f"{slug[:110]}-{hashlib.sha256(value.encode('utf-8')).hexdigest()[:10]}"


def normalize_archive_name(name: str) -> Optional[str]:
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
    return "/".join(parts) if parts else None


def stripped_archive_path(rel: str, manager: str) -> str:
    parts = rel.split("/")
    if len(parts) > 1:
        # npm tarballs normally have package/; sdists similarly have one root.
        # Wheels do not use this value for metadata identity decisions.
        if manager == "npm" and parts[0].lower() == "package":
            parts = parts[1:]
        elif manager == "pip" and not any(
            re.search(r"\.(?:dist-info|egg-info)$", part, re.I) for part in parts
        ):
            # For pip sdists only.  dist-info paths remain intact.
            parts = parts[1:]
    return "/".join(parts)


def is_root_metadata(rel: str, manager: str) -> bool:
    parts = rel.split("/")
    base = parts[-1].lower()
    if manager == "npm":
        return rel == "package.json" or rel == "package/package.json"
    if base == "metadata" and any(re.search(r"\.dist-info$", p, re.I) for p in parts[:-1]):
        return True
    if base == "pkg-info" and any(re.search(r"\.egg-info$", p, re.I) for p in parts[:-1]):
        return True
    return base == "pkg-info" and len(parts) == 2


def is_root_readme(rel: str, manager: str) -> bool:
    stripped = stripped_archive_path(rel, manager)
    return "/" not in stripped and bool(README_RE.match(PurePosixPath(stripped).name))


def is_code_or_binary_name(name: str) -> bool:
    lower = name.lower()
    suffix = PurePosixPath(lower).suffix
    return suffix in CODE_SUFFIXES


def document_name_kinds(rel: str) -> List[str]:
    name = PurePosixPath(rel).name
    kinds: List[str] = []
    if re.match(r"^(?:licen[cs]e|licen[cs]es|copying)(?:[._-].*)?$", name, re.I):
        kinds.append("LICENSE")
    if re.match(r"^copying(?:[._-].*)?$", name, re.I):
        kinds.append("COPYING")
    if re.match(r"^(?:notice|notices|third[_-]?party[_-]notices?)(?:[._-].*)?$", name, re.I):
        kinds.append("NOTICE")
    if re.match(r"^(?:authors?|contributors?)(?:[._-].*)?$", name, re.I):
        kinds.append("AUTHORS")
    if re.match(r"^(?:copyright|copyrights)(?:[._-].*)?$", name, re.I):
        kinds.append("COPYRIGHT")
    if re.match(r"^(?:attribution|attributions|third[_-]?party[_-]licen[cs]es?)(?:[._-].*)?$", name, re.I):
        kinds.append("ATTRIBUTION")
    return list(dict.fromkeys(kinds))


def legal_categories(rel: str) -> List[str]:
    parts = rel.split("/")
    base = parts[-1]
    lower = base.lower()
    parent_dirs = {p.lower() for p in parts[:-1]}
    kinds = document_name_kinds(rel)
    in_license_dir = bool(parent_dirs & LICENSE_DIR_NAMES)
    if is_code_or_binary_name(base):
        # A licenses/ directory can contain SPDX data or helper source code;
        # its presence does not turn that code into legal-text evidence.
        return []
    if base.lower() in {"spdx.py", "_spdx.py", "spdx.json", "licenses.json", "license-list.json"}:
        return []
    categories: List[str] = []
    if "LICENSE" in kinds or "COPYING" in kinds or in_license_dir:
        categories.append("license-text")
    if "COPYRIGHT" in kinds:
        categories.extend(["copyright", "copyright-file"])
    if "NOTICE" in kinds or "ATTRIBUTION" in kinds:
        categories.append("notice")
    if "AUTHORS" in kinds:
        categories.append("authors")
    # A text file directly under a license directory may have an arbitrary
    # name such as MIT, Apache-2.0, or LICENSE-MIT.txt.
    if in_license_dir and not categories and not is_code_or_binary_name(base):
        categories.append("license-text")
    return list(dict.fromkeys(categories))


def nested_scope(rel: str) -> Dict[str, Any]:
    parts = [p.lower() for p in rel.split("/")]
    nested_node_modules = "node_modules" in parts
    nested_python_environment = "site-packages" in parts or "dist-packages" in parts
    suspected_vendored = any(p in {
        "vendor", "vendored", "third_party", "third-party", "thirdparty",
        "3rdparty", "3rd_party", "external", "extern", "deps",
    } for p in parts[:-1])
    nested = nested_node_modules or nested_python_environment
    return {
        "nestedNodeModules": nested_node_modules,
        "nestedPythonEnvironment": nested_python_environment,
        "includedInPrimaryCoverage": not nested,
        "suspectedVendoredPath": suspected_vendored,
    }


def allowed_remote_url(url: str) -> bool:
    parsed = urllib.parse.urlsplit(url)
    if parsed.scheme != "https" or not parsed.hostname:
        return False
    host = parsed.hostname.lower()
    return host in OFFICIAL_HOSTS or host.endswith(OFFICIAL_SUFFIXES)


class OfficialRedirectHandler(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req: urllib.request.Request, fp: Any, code: int,
                         msg: str, headers: Any, newurl: str) -> Any:
        newurl = urllib.parse.urljoin(req.full_url, newurl)
        if not allowed_remote_url(newurl):
            raise DownloadError("redirect target is outside official package hosts")
        return super().redirect_request(req, fp, code, msg, headers, newurl)


def download_artifact(url: str, destination: Path, expected_sha256: Optional[str],
                      expected_integrity: Optional[str], timeout: float,
                      max_bytes: int, retries: int) -> Tuple[Dict[str, Any], bool]:
    """Return digest metadata and whether bytes came from a validated cache."""
    if not allowed_remote_url(url):
        raise DownloadError("artifact URL is not an allowed HTTPS PyPI/npm URL")
    destination.parent.mkdir(parents=True, exist_ok=True)

    if destination.is_file():
        size = destination.stat().st_size
        if size <= max_bytes:
            digests = hash_file(destination)
            try:
                validate_digests(digests, expected_sha256, expected_integrity)
                return digests | {"bytes": size}, True
            except ChecksumMismatch:
                # A bad cache entry is not evidence.  Remove and fetch once.
                destination.unlink(missing_ok=True)

    last_error: Optional[BaseException] = None
    part = destination.with_name(destination.name + ".part")
    attempts = max(1, retries + 1)
    for attempt in range(attempts):
        try:
            opener = urllib.request.build_opener(OfficialRedirectHandler())
            request = urllib.request.Request(url, headers={
                "User-Agent": USER_AGENT,
                "Accept": "application/octet-stream",
            })
            with opener.open(request, timeout=timeout) as response:
                final_url = response.geturl()
                if not allowed_remote_url(final_url):
                    raise DownloadError("final response URL is outside official package hosts")
                content_length = response.headers.get("Content-Length")
                if content_length:
                    try:
                        if int(content_length) > max_bytes:
                            raise ArtifactTooLarge(f"Content-Length exceeds {max_bytes} bytes")
                    except ValueError:
                        pass
                hashers = {name: hashlib.new(name) for name in ("sha1", "sha256", "sha384", "sha512")}
                size = 0
                with part.open("wb") as output:
                    while True:
                        chunk = response.read(1024 * 1024)
                        if not chunk:
                            break
                        size += len(chunk)
                        if size > max_bytes:
                            raise ArtifactTooLarge(f"download exceeds {max_bytes} bytes")
                        output.write(chunk)
                        for hasher in hashers.values():
                            hasher.update(chunk)
            digests = {name: hasher.hexdigest() for name, hasher in hashers.items()}
            validate_digests(digests, expected_sha256, expected_integrity)
            os.replace(str(part), str(destination))
            return {"bytes": size, **digests}, False
        except ArtifactTooLarge:
            part.unlink(missing_ok=True)
            raise
        except ChecksumMismatch:
            part.unlink(missing_ok=True)
            raise
        except urllib.error.HTTPError as exc:
            status = exc.code
            exc.close()
            part.unlink(missing_ok=True)
            if status == 404 or status not in {408, 425, 429, 500, 502, 503, 504}:
                raise DownloadError(f"HTTP {status}")
            last_error = DownloadError(f"HTTP {status}")
        except (urllib.error.URLError, TimeoutError, OSError, DownloadError) as exc:
            last_error = exc
            part.unlink(missing_ok=True)
        if attempt + 1 < attempts:
            time.sleep(min(0.5 * (2 ** attempt), 3.0))
    raise DownloadError(f"download failed after {attempts} attempts: {compact_error(last_error or 'unknown')}")


def hash_file(path: Path) -> Dict[str, str]:
    hashers = {name: hashlib.new(name) for name in ("sha1", "sha256", "sha384", "sha512")}
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            for hasher in hashers.values():
                hasher.update(chunk)
    return {name: hasher.hexdigest() for name, hasher in hashers.items()}


def integrity_digests(integrity: Optional[str]) -> Dict[str, str]:
    result: Dict[str, str] = {}
    if not integrity:
        return result
    for token in integrity.split():
        algorithm, separator, encoded = token.partition("-")
        if not separator or algorithm.lower() not in {"sha256", "sha384", "sha512", "sha1"}:
            continue
        try:
            raw = base64.b64decode(encoded, validate=True)
            result[algorithm.lower()] = raw.hex()
        except (binascii.Error, ValueError):
            continue
    return result


def validate_digests(actual: Dict[str, str], expected_sha256: Optional[str],
                     expected_integrity: Optional[str]) -> Dict[str, bool]:
    checks: Dict[str, bool] = {}
    if expected_sha256:
        expected = expected_sha256.lower().removeprefix("sha256=")
        checks["sha256"] = actual["sha256"].lower() == expected
        if not checks["sha256"]:
            raise ChecksumMismatch("artifact SHA-256 differs from pip/SBOM evidence")
    for algorithm, expected in integrity_digests(expected_integrity).items():
        if algorithm not in actual:
            if algorithm == "sha512":
                # download/hash_file always supplies this; keep this branch
                # explicit for future digest support.
                continue
            continue
        checks[f"npm-integrity-{algorithm}"] = actual[algorithm].lower() == expected.lower()
        if not checks[f"npm-integrity-{algorithm}"]:
            raise ChecksumMismatch(f"artifact {algorithm} differs from npm integrity")
    if expected_integrity and not integrity_digests(expected_integrity):
        checks["integrityParsed"] = False
        raise ChecksumMismatch("npm integrity contains no supported digest")
    return checks


def extract_spdx_expressions(text: str) -> List[Dict[str, Any]]:
    expressions: List[Dict[str, Any]] = []
    for line_number, line in enumerate(text.splitlines(), start=1):
        match = SPDX_LINE_RE.search(line)
        if not match:
            continue
        raw = match.group(1).strip().strip("*'/ ").strip()
        # Remove common comment terminators without altering operators.
        raw = re.split(r"\s+(?:#|//|/\*|\*/)\s*$", raw)[0].strip()
        if raw:
            expressions.append({"expression": raw[:1000], "line": line_number})
    return expressions[:100]


def looks_like_license_identifier(token: str) -> bool:
    if token.upper() in {"MIT", "ISC", "0BSD", "UNLICENSED", "NOASSERTION", "NONE"}:
        return True
    if re.match(r"(?i)^LicenseRef-[A-Za-z0-9.-]+$", token):
        return True
    return bool(re.match(
        r"(?i)^(?:AGPL|GPL|LGPL|MPL|EPL|CDDL|Apache|BSD|CC|Zlib|BSL|SSPL|BUSL|Python|Artistic)"
        r"-\d[A-Za-z0-9.+-]*$", token
    ))


def spdx_tokens_from_expression(expression: str) -> List[str]:
    tokens: List[str] = []
    for raw_match in re.finditer(r"[A-Za-z0-9][A-Za-z0-9.+-]*", expression):
        token = raw_match.group(0).strip(".,;:()[]")
        if token.upper() in {"AND", "OR", "WITH", "NOASSERTION", "NONE"}:
            continue
        if looks_like_license_identifier(token):
            tokens.append(token)
    return tokens


COPYLEFT_FAMILIES = {"AGPL", "GPL", "LGPL"}


def primary_copyleft_titles(text: str) -> Set[str]:
    """Recognize short license headings/grants, not incidental references.

    MPL's Secondary License definition and GPLv3 section 13 name other GNU
    licenses inside long paragraphs.  Requiring a short current line prevents
    those mentions from becoming a package-level candidate.  The version may
    appear on the heading line or in the following two lines, as in the normal
    GNU license layout.  Explicit SPDX-License-Identifier lines are handled
    separately by detect_candidates().
    """
    found: Set[str] = set()
    family_patterns = [
        ("AGPL", "3.0", re.compile(r"(?i)GNU\s+AFFERO\s+GENERAL\s+PUBLIC\s+LICENSE|\bAGPL\s*v?\s*3(?:\.0)?\b")),
        ("AGPL", "1.0", re.compile(r"(?i)GNU\s+AFFERO\s+GENERAL\s+PUBLIC\s+LICENSE|\bAGPL\s*v?\s*1(?:\.0)?\b")),
        ("GPL", "3.0", re.compile(r"(?i)GNU\s+GENERAL\s+PUBLIC\s+LICENSE|\bGPL\s*v?\s*3(?:\.0)?\b")),
        ("GPL", "2.0", re.compile(r"(?i)GNU\s+GENERAL\s+PUBLIC\s+LICENSE|\bGPL\s*v?\s*2(?:\.0)?\b")),
        ("GPL", "1.0", re.compile(r"(?i)GNU\s+GENERAL\s+PUBLIC\s+LICENSE|\bGPL\s*v?\s*1(?:\.0)?\b")),
        ("LGPL", "3.0", re.compile(r"(?i)GNU\s+LESSER\s+GENERAL\s+PUBLIC\s+LICENSE|GNU\s+LESSER\s+GPL|\bLGPL\s*v?\s*3(?:\.0)?\b")),
        ("LGPL", "2.1", re.compile(r"(?i)GNU\s+LESSER\s+GENERAL\s+PUBLIC\s+LICENSE|GNU\s+LESSER\s+GPL|\bLGPL\s*v?\s*2\.1\b")),
        ("LGPL", "2.0", re.compile(r"(?i)GNU\s+LESSER\s+GENERAL\s+PUBLIC\s+LICENSE|GNU\s+LESSER\s+GPL|\bLGPL\s*v?\s*2(?:\.0)?\b")),
    ]
    lines = text.splitlines()
    character_offset = 0
    for index, line in enumerate(lines):
        line_offset = character_offset
        character_offset += len(line) + 1
        heading = re.sub(r"^\s*(?:#{1,6}|>|[-*+])?\s*", "", line)
        heading = re.sub(r"\s*[#*=_-]+\s*$", "", heading).strip()
        if not heading or len(heading) > 220:
            continue
        # Numbered paragraphs such as "13. Use with the GNU Affero General
        # Public License" are cross-references, not license titles.
        if re.match(r"^\d+(?:\.\d+)*[.)]\s+\S", heading):
            continue
        begins_license_title = bool(re.match(
            r"(?i)^GNU\s+(?:AFFERO\s+|LESSER\s+)?GENERAL\s+PUBLIC\s+LICENSE\b"
            r"|^(?:AGPL|GPL|LGPL)\b", heading
        ))
        contains_grant_statement = bool(re.search(
            r"(?i)\bdual[- ]licensed\b|\blicensed\s+under\b|\breleased\s+under\b"
            r"|\b(?:license|licence)\s*:\s*", heading
        ))
        # Later "if combined with software licensed under the GPLv2" clauses
        # are compatibility/exception language, not the package's own grant.
        if not (begins_license_title or (contains_grant_statement and line_offset <= 2500)):
            continue
        context = "\n".join(lines[max(0, index - 1):index + 1])
        if re.search(r"(?i)secondary\s+license|license\s+means|GPL-compatible"
                     r"|compatible\s+with|reference\s+to|see\s+section", context):
            continue
        following = "\n".join(lines[index:index + 3])
        compact = re.sub(r"\s+", " ", following)
        search_text = compact if contains_grant_statement else heading
        for family, version, pattern in family_patterns:
            if not pattern.search(search_text):
                continue
            major_minor = version[:-2] if version.endswith(".0") else version
            if "GENERAL PUBLIC LICENSE" in search_text.upper() or "LESSER GPL" in search_text.upper():
                if not re.search(
                    rf"(?i)\bVersion\s+{re.escape(major_minor)}(?:\.0)?(?![\d.])"
                    rf"|\b{family}\s*[-\s]*v?\s*{re.escape(major_minor)}(?:\.0)?(?![\d.])",
                    compact,
                ):
                    continue
            found.add(f"{family}-{version}")
    return found


def detect_candidates(text: str, declaration_context: bool = False,
                      legal_document: bool = False) -> List[str]:
    found: Set[str] = set()
    primary_copyleft = primary_copyleft_titles(text) if legal_document else set()
    for candidate, pattern in LICENSE_PATTERNS:
        if legal_document and candidate.split("-", 1)[0] in COPYLEFT_FAMILIES:
            if candidate in primary_copyleft:
                found.add(candidate)
            continue
        if pattern.search(text):
            # Bare MIT in a whole README is noisy; explicit legal documents,
            # metadata fields, and declaration snippets use declaration mode.
            if candidate == "MIT" and not declaration_context:
                if re.search(r"(?i)MIT\s+License|Permission\s+is\s+hereby\s+granted", text):
                    found.add(candidate)
            else:
                found.add(candidate)
    explicit_spdx_copyleft = False
    for expression in extract_spdx_expressions(text):
        if legal_document and expression.get("line", 1) > 80:
            # Full GNU/Apache texts may contain example SPDX headers in an
            # appendix.  Preserve the expression in evidence, but do not treat
            # a distant appendix example as this package's grant.
            continue
        for token in spdx_tokens_from_expression(expression["expression"]):
            # Keep the original SPDX token as a candidate, but normalize the
            # common GPL suffix only for family classification elsewhere.
            if re.search(r"(?i)(?:AGPL|GPL|LGPL|MPL|EPL|CDDL|Apache|MIT|ISC|BSD|CC|Zlib|BSL|SSPL|BUSL)", token):
                found.add(token)
                if re.match(r"(?i)(?:AGPL|GPL|LGPL)-", token):
                    explicit_spdx_copyleft = True
    if re.search(r"(?i)\bUNLICENSED\b", text) and (
        not legal_document
        or re.search(r"(?im)^\s*(?:license|licence)\s*:\s*UNLICENSED\b", text)
    ):
        found.add("UNLICENSED")
    if re.search(r"(?i)SEE\s+LICENSE\s+IN\s+LICENSE", text):
        found.add("SEE-LICENSE-IN-FILE")
    if declaration_context and not legal_document:
        # Preserve full identifiers such as -or-later/-only from short license
        # fields.  Require a version digit after the family dash so prose such
        # as GPL-compatible and filenames such as lgpl.html are not identifiers.
        if len(text) <= 12000:
            for match in re.finditer(
                r"\b(?:AGPL|GPL|LGPL|MPL|EPL|CDDL|Apache|BSD|CC|Zlib|BSL|SSPL|BUSL|Python|Artistic)"
                r"-\d[A-Za-z0-9.+-]*", text, re.I
            ):
                token = match.group(0)
                if looks_like_license_identifier(token):
                    found.add(token)
        # Versionless/non-SPDX declarations must remain visibly unresolved;
        # they are not silently mapped to a specific license version.
        if len(text) <= 8000 and re.search(r"(?i)\bproprietary\b|\bclosed[- ]source\b", text):
            found.add("Proprietary")
        if len(text) <= 2000 and re.search(r"(?i)\bcommercial\s+(?:license|software|use)\b", text):
            found.add("Commercial-Unspecified")
        if len(text) <= 2000 and re.search(r"(?i)\bGPL\b", text) and not any(x.startswith("GPL") for x in found):
            found.add("GPL-Unspecified")
        if len(text) <= 2000 and re.search(r"(?i)\bLGPL\b", text) and not any(x.startswith("LGPL") for x in found):
            found.add("LGPL-Unspecified")
        if len(text) <= 2000 and re.search(r"(?i)\bMPL\b", text) and not any(x.startswith("MPL") for x in found):
            found.add("MPL-Unspecified")
        if len(text) <= 2000 and re.search(r"(?i)\bBSD\b", text) and not ({"BSD-2-Clause", "BSD-3-Clause", "0BSD"} & found):
            found.add("BSD-Unspecified")
    # A BSD-3 text contains the BSD-2 redistribution sentence as its first
    # clause; do not report a phantom dual BSD-2/BSD-3 conclusion.
    if "BSD-3-Clause" in found and re.search(r"(?i)Neither\s+the\s+name\s+of", text):
        found.discard("BSD-2-Clause")
    # Explicit SPDX identifiers and primary headings are independent evidence;
    # do not remove a real GPL title merely because a later AGPL title exists.
    for candidate in list(found):
        if re.match(r"^(?:AGPL|GPL|LGPL)-\d+(?:\.\d+)?$", candidate):
            if any(other.startswith(candidate + "-") for other in found):
                found.discard(candidate)
    return sorted(found)


def full_text_markers(text: str) -> List[str]:
    markers: List[str] = []
    checks = [
        ("agpl-3.0-full-text-preamble", r"(?i)GNU\s+AFFERO\s+GENERAL\s+PUBLIC\s+LICENSE[\s\S]{0,300}Version\s+3"),
        ("gpl-3.0-full-text-preamble", r"(?i)GNU\s+GENERAL\s+PUBLIC\s+LICENSE[\s\S]{0,300}Version\s+3"),
        ("gpl-2.0-full-text-preamble", r"(?i)GNU\s+GENERAL\s+PUBLIC\s+LICENSE[\s\S]{0,300}Version\s+2"),
        ("lgpl-3.0-full-text-preamble", r"(?i)GNU\s+LESSER\s+GENERAL\s+PUBLIC\s+LICENSE[\s\S]{0,300}Version\s+3"),
        ("lgpl-2.1-full-text-preamble", r"(?i)GNU\s+LESSER\s+GENERAL\s+PUBLIC\s+LICENSE[\s\S]{0,300}Version\s+2\.1"),
        ("apache-2.0-full-text-preamble", r"(?i)Apache\s+License[\s\S]{0,200}Version\s+2\.0"),
        ("mit-full-permission-notice", r"(?i)Permission\s+is\s+hereby\s+granted,\s+free\s+of\s+charge"),
        ("isc-full-permission-notice", r"(?i)Permission\s+to\s+use,\s+copy,\s+modify,\s+and/or\s+distribute\s+this\s+software"),
        ("bsd-full-redistribution-notice", r"(?i)Redistribution\s+and\s+use\s+in\s+source\s+and\s+binary\s+forms"),
        ("mpl-2.0-full-text-preamble", r"(?i)Mozilla\s+Public\s+License[\s\S]{0,100}Version\s+2\.0[\s\S]{0,1000}Definitions"),
        ("epl-2.0-full-text-preamble", r"(?i)Eclipse\s+Public\s+License[\s\S]{0,100}Version\s+2\.0"),
    ]
    for name, pattern in checks:
        if re.search(pattern, text):
            markers.append(name)
    return markers


def copyright_lines(text: str) -> Tuple[List[Dict[str, Any]], bool]:
    lines: List[Dict[str, Any]] = []
    truncated = False
    for number, line in enumerate(text.splitlines(), start=1):
        if not COPYRIGHT_LINE_RE.search(line):
            continue
        if len(lines) >= MAX_COPYRIGHT_LINES:
            truncated = True
            break
        clean = line.rstrip("\r\n")[:2000]
        lines.append({
            "line": number,
            "text": clean,
            "noticeLike": bool(NOTICE_COPYRIGHT_RE.search(line)),
        })
    return lines, truncated


def restriction_candidates(candidates: Iterable[str], texts: Iterable[str],
                           legal_text: bool = False) -> List[Dict[str, Any]]:
    result: List[Dict[str, Any]] = []
    for candidate in candidates:
        upper = candidate.upper()
        category: Optional[str] = None
        if "AGPL" in upper:
            category = "agpl"
        elif "LGPL" in upper:
            category = "lgpl-or-other-weak-copyleft"
        elif re.search(r"\bGPL-", upper) or upper in {"GPLV2", "GPLV3"}:
            category = "gpl"
        elif any(token in upper for token in ("MPL", "EPL", "CDDL")):
            category = "lgpl-or-other-weak-copyleft"
        elif "CC-BY-SA" in upper:
            category = "sharealike-or-other-license-review"
        elif any(token in upper for token in ("SSPL", "BUSL", "ELASTIC", "PROPRIETARY", "COMMERCIAL", "UNLICENSED")):
            category = "commercial-or-source-restricted"
        if category:
            result.append({"category": category, "basis": "spdx-or-license-candidate", "candidate": candidate})
    text_list = list(texts)
    combined = "\n".join(text_list)
    for category, pattern in COMMERCIAL_PATTERNS:
        search_text = ("\n".join(text[:12000] for text in text_list)
                       if legal_text and category == "source-available-or-business-restriction"
                       else combined)
        match = pattern.search(search_text)
        if match:
            snippet = re.sub(r"\s+", " ", match.group(0)).strip()[:500]
            result.append({
                "category": "commercial-or-source-restricted",
                "basis": "license-text-language",
                "rule": category,
                "excerpt": snippet,
            })
    unique: List[Dict[str, Any]] = []
    seen: Set[str] = set()
    for item in result:
        key = json.dumps(item, sort_keys=True, ensure_ascii=False)
        if key not in seen:
            seen.add(key)
            unique.append(item)
    return unique


THIRD_PARTY_COMPONENT_RE = re.compile(
    r"(?im)^\s*(?:Name|Component|Project)\s*:\s*(\S.*?)\s*$"
)


def third_party_component_sections(text: str) -> List[Dict[str, Any]]:
    """Split common Name/Files/License bundled-component notices.

    These sections are evidence for obligations involving bundled components,
    but their GPL/LGPL terms must not be presented as the outer package's own
    license selection.  Unstructured full license texts are not split.
    """
    matches = list(THIRD_PARTY_COMPONENT_RE.finditer(text))
    sections: List[Dict[str, Any]] = []
    for index, match in enumerate(matches):
        end = matches[index + 1].start() if index + 1 < len(matches) else len(text)
        raw = text[match.start():min(end, match.start() + MAX_DOCUMENT_BYTES)]
        if not re.search(r"(?im)^\s*(?:Files|License|Licence)\s*:\s*\S", raw):
            continue
        license_match = re.search(r"(?im)^\s*(?:License|Licence)\s*:\s*(.+)$", raw)
        if not license_match:
            continue
        declaration = license_match.group(1).strip()[:2000]
        start_line = text.count("\n", 0, match.start()) + 1
        section_candidates = set(detect_candidates(declaration, declaration_context=True))
        section_candidates.update(detect_candidates(raw, declaration_context=True, legal_document=True))
        sections.append({
            "name": match.group(1).strip()[:500],
            "startLine": start_line,
            "startOffset": match.start(),
            "endOffset": end,
            "licenseDeclaration": declaration,
            "spdxCandidates": sorted(section_candidates),
            "rawPreview": re.sub(r"\s+", " ", raw[:1200]),
            "rawSHA256": sha256_bytes(raw.encode("utf-8", errors="replace")),
            "evidenceClass": "bundled-or-third-party-component-notice",
        })
    return sections[:500]


def mask_component_sections(text: str, components: Sequence[Dict[str, Any]]) -> str:
    """Blank component bytes while preserving newlines and line positions."""
    masked = text
    for component in sorted(components, key=lambda c: int(c.get("startOffset", 0)), reverse=True):
        start = int(component.get("startOffset", -1))
        end = int(component.get("endOffset", -1))
        if start < 0 or end <= start or start >= len(masked):
            continue
        end = min(end, len(masked))
        blanked = re.sub(r"[^\n\r]", " ", masked[start:end])
        masked = masked[:start] + blanked + masked[end:]
    return masked


def declaration_record(kind: str, source_path: str, raw: Any,
                       line: Optional[int] = None) -> Dict[str, Any]:
    if not isinstance(raw, str):
        raw = json.dumps(raw, ensure_ascii=False, sort_keys=True)
    text = str(raw)
    encoded = text.encode("utf-8", errors="replace")
    components: List[Dict[str, Any]] = []
    if len(text) > 12000:
        components = third_party_component_sections(text)
        detection_text = mask_component_sections(text, components) if components else text
        candidates = detect_candidates(detection_text, declaration_context=True, legal_document=True)
    else:
        candidates = detect_candidates(text, declaration_context=True)
    record = {
        "kind": kind,
        "archivePath": source_path,
        "line": line,
        "raw": text[:8000],
        "rawTruncated": len(text) > 8000,
        "fullTextCharacters": len(text),
        "fullTextBytes": len(encoded),
        "sha256": sha256_bytes(encoded),
        "fullTextRetainedInVerifiedArtifactCache": len(text) > 8000,
        "spdxCandidates": candidates,
        "spdxExpressions": extract_spdx_expressions(text)[:100],
    }
    if components:
        record["thirdPartyComponents"] = components
    return record


def parse_python_metadata(data: bytes, archive_path: str) -> List[Dict[str, Any]]:
    text = data.decode("utf-8", errors="replace")
    message = EmailParser().parsestr(text)
    records: List[Dict[str, Any]] = []
    for header in ("License-Expression", "License"):
        for value in message.get_all(header, []):
            if value and value.strip():
                records.append(declaration_record(
                    f"artifact-core-metadata-{header.lower()}", archive_path, value
                ))
    classifiers = [str(v) for v in message.get_all("Classifier", []) if "License ::" in str(v)]
    for value in classifiers:
        records.append(declaration_record("artifact-core-metadata-classifier", archive_path, value))
    return records


def parse_npm_manifest(data: bytes, archive_path: str) -> List[Dict[str, Any]]:
    try:
        value = json.loads(data.decode("utf-8", errors="replace"))
    except (json.JSONDecodeError, UnicodeDecodeError):
        return []
    if not isinstance(value, dict):
        return []
    records: List[Dict[str, Any]] = []
    for key in ("license", "licenses"):
        if value.get(key):
            records.append(declaration_record(f"artifact-package-json-{key}", archive_path, value[key]))
    return records


def read_limited(reader: Any, limit: int) -> bytes:
    data = reader.read(limit + 1)
    if len(data) > limit:
        raise ArtifactTooLarge(f"member exceeds read limit of {limit} bytes")
    return data


def safe_document_path(doc_dir: Path, index: int, archive_path: str, derived: bool = False) -> Path:
    base = PurePosixPath(archive_path).name or "document.txt"
    prefix = f"{index:04d}__"
    if derived:
        prefix += "derived__"
    return doc_dir / f"{prefix}{safe_component(base, 'legal-document.txt', 100)}"


def save_document(path: Path, data: bytes) -> str:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(data)
    return display_path(path)


def process_archive(archive_path: Path, artifact: Dict[str, Any],
                    doc_dir: Path, limits: Dict[str, int]) -> Dict[str, Any]:
    manager = artifact["manager"]
    filename = artifact["filename"].lower()
    result: Dict[str, Any] = {
        "archiveFormat": "wheel" if filename.endswith(".whl") else (
            "npm-tarball" if manager == "npm" else "python-archive"
        ),
        "memberCount": 0,
        "filesScanned": 0,
        "declarations": [],
        "documents": [],
        "skipped": [],
        "warnings": [],
        "readmeSections": [],
    }
    legal_bytes = 0
    document_count = 0

    def skip(rel: str, reason: str, size: Optional[int] = None) -> None:
        item: Dict[str, Any] = {"archivePath": rel[:1000], "reason": reason}
        if size is not None:
            item["bytes"] = size
        if len(result["skipped"]) < 500:
            result["skipped"].append(item)

    def handle_readme(rel: str, data: bytes) -> None:
        nonlocal document_count, legal_bytes
        if len(data) > limits["readme"]:
            skip(rel, "readme-too-large", len(data))
            return
        text = data.decode("utf-8", errors="replace")
        lines = text.splitlines()
        sections = 0
        for index, line in enumerate(lines):
            if SPDX_LINE_RE.search(line):
                result["declarations"].append(declaration_record(
                    "artifact-readme-spdx", rel, line.strip(), index + 1
                ))
            heading = re.match(r"^\s*(#{1,6})\s*(?:licen[cs]e|copying)\b", line, re.I)
            if not heading or sections >= MAX_README_SECTIONS:
                continue
            level = len(heading.group(1))
            section_lines = [line]
            for following in lines[index + 1:index + 160]:
                next_heading = re.match(r"^\s*(#{1,6})\s+", following)
                if next_heading and len(next_heading.group(1)) <= level:
                    break
                section_lines.append(following)
            raw = "\n".join(section_lines)
            result["declarations"].append(declaration_record(
                "artifact-readme-license-section", rel, raw, index + 1
            ))
            markers = full_text_markers(raw)
            candidates = detect_candidates(raw, declaration_context=True)
            if not (markers or candidates or len(raw.strip()) >= 200):
                continue
            document_count += 1
            if document_count > limits["documents"] or legal_bytes + len(raw.encode()) > limits["document_total"]:
                skip(rel, "document-quota-exceeded")
                continue
            out_path = safe_document_path(doc_dir, document_count, rel, derived=True)
            encoded = raw.encode("utf-8", errors="replace")
            saved = save_document(out_path, encoded)
            legal_bytes += len(encoded)
            result["documents"].append({
                "archivePath": rel,
                "strippedPath": stripped_archive_path(rel, manager),
                "derived": True,
                "sourceLine": index + 1,
                "categories": ["readme-license-section"],
                "nameKinds": ["README-LICENSE-SECTION"],
                **nested_scope(rel),
                "bytes": len(encoded),
                "sha256": sha256_bytes(encoded),
                "documentPath": saved,
                "detectedSpdxCandidates": candidates,
                "spdxExpressions": extract_spdx_expressions(raw),
                "fullTextMarkers": markers,
                "fullTextCandidate": bool(markers),
                "fullTextBasis": "recognized-full-text-marker" if markers else None,
                "copyrightLines": [],
                "copyrightLinesTruncated": False,
                "preview": re.sub(r"\s+", " ", raw.strip())[:500],
            })
            sections += 1

    def handle_member(rel: str, data: bytes, declared_size: Optional[int] = None) -> None:
        nonlocal legal_bytes, document_count
        if b"\x00" in data[:4096]:
            return
        categories = legal_categories(rel)
        metadata = is_root_metadata(rel, manager)
        readme = is_root_readme(rel, manager)
        if not (categories or metadata or readme):
            return
        result["filesScanned"] += 1
        scope = nested_scope(rel)
        if not scope["includedInPrimaryCoverage"] and not categories:
            # Nested package manifests/readmes belong to an embedded duplicate,
            # not the primary artifact's declaration set.  Nested legal files
            # are still saved below and separately marked.
            return
        if metadata:
            if len(data) > limits["metadata"]:
                skip(rel, "metadata-too-large", len(data))
            elif manager == "pip":
                result["declarations"].extend(parse_python_metadata(data, rel))
            else:
                result["declarations"].extend(parse_npm_manifest(data, rel))
        if readme and not categories:
            handle_readme(rel, data)
        if not categories:
            return
        if len(data) > limits["document"]:
            skip(rel, "document-too-large", len(data))
            return
        if document_count >= limits["documents"] or legal_bytes + len(data) > limits["document_total"]:
            skip(rel, "document-quota-exceeded")
            return
        document_count += 1
        legal_bytes += len(data)
        text = data.decode("utf-8", errors="replace")
        candidates = detect_candidates(text, declaration_context=True, legal_document=True)
        expressions = extract_spdx_expressions(text)
        markers = full_text_markers(text)
        components = third_party_component_sections(text)
        main_text = mask_component_sections(text, components) if components else text
        component_candidates = sorted({
            candidate for component in components
            for candidate in component["spdxCandidates"]
        })
        # Detect the outer package grant after masking bundled component
        # notices; component declarations/full texts remain separately marked.
        candidates = detect_candidates(main_text, declaration_context=True, legal_document=True)
        copyrights, copyright_truncated = copyright_lines(text)
        license_like = bool({"license-text", "copyright-file"} & set(categories))
        substantial = license_like and len(re.sub(r"\s+", " ", text).strip()) >= 400
        full_text_candidate = bool(markers) or substantial
        full_text_basis = (
            "recognized-full-text-marker" if markers else
            "substantial-license-like-document-heuristic" if substantial else None
        )
        out_path = safe_document_path(doc_dir, document_count, rel)
        saved = save_document(out_path, data)
        result["documents"].append({
            "archivePath": rel,
            "strippedPath": stripped_archive_path(rel, manager),
            "derived": False,
            "categories": categories,
            "nameKinds": document_name_kinds(rel),
            **nested_scope(rel),
            "bytes": len(data),
            "sha256": sha256_bytes(data),
            "documentPath": saved,
            "detectedSpdxCandidates": candidates,
            "thirdPartyComponents": components,
            "thirdPartySpdxCandidates": component_candidates,
            "containsThirdPartyComponentNotices": bool(components),
            "spdxExpressions": expressions,
            "fullTextMarkers": markers,
            "fullTextCandidate": full_text_candidate,
            "fullTextBasis": full_text_basis,
            "copyrightLines": copyrights,
            "copyrightLinesTruncated": copyright_truncated,
            "preview": re.sub(r"\s+", " ", text.strip())[:500],
        })

    def scan_zip() -> None:
        try:
            with zipfile.ZipFile(archive_path) as archive:
                infos = archive.infolist()
                result["memberCount"] = len(infos)
                if len(infos) > limits["members"]:
                    result["warnings"].append("member count exceeds limit; archive was not fully scanned")
                for info in infos[:limits["members"]]:
                    if info.is_dir():
                        continue
                    mode = (info.external_attr >> 16) & 0o170000
                    if mode == 0o120000:
                        skip(info.filename[:1000], "symlink-skipped")
                        continue
                    rel = normalize_archive_name(info.filename)
                    if rel is None:
                        skip(info.filename[:1000], "unsafe-path-skipped")
                        continue
                    categories = legal_categories(rel)
                    relevant = categories or is_root_metadata(rel, manager) or (
                        is_root_readme(rel, manager)
                    )
                    if not relevant:
                        continue
                    cap = max(limits["document"], limits["metadata"], limits["readme"])
                    if info.file_size > cap:
                        skip(rel, "member-declared-too-large", info.file_size)
                        continue
                    try:
                        with archive.open(info, "r") as member:
                            data = read_limited(member, cap)
                        handle_member(rel, data, info.file_size)
                    except (RuntimeError, OSError, EOFError, zipfile.BadZipFile, ArtifactTooLarge) as exc:
                        skip(rel, f"read-error:{type(exc).__name__}")
        except (zipfile.BadZipFile, OSError, EOFError, NotImplementedError) as exc:
            raise ArchiveParseError(f"zip parse failed: {compact_error(exc)}")

    def scan_tar() -> None:
        try:
            with tarfile.open(archive_path, mode="r:*") as archive:
                for member in archive:
                    result["memberCount"] += 1
                    if result["memberCount"] > limits["members"]:
                        result["warnings"].append("member scan stopped at member limit")
                        break
                    if not member.isfile():
                        if member.issym() or member.islnk():
                            skip(member.name[:1000], "link-skipped")
                        continue
                    rel = normalize_archive_name(member.name)
                    if rel is None:
                        skip(member.name[:1000], "unsafe-path-skipped")
                        continue
                    categories = legal_categories(rel)
                    relevant = categories or is_root_metadata(rel, manager) or is_root_readme(rel, manager)
                    if not relevant:
                        continue
                    cap = max(limits["document"], limits["metadata"], limits["readme"])
                    if member.size > cap:
                        skip(rel, "member-declared-too-large", member.size)
                        continue
                    extracted = archive.extractfile(member)
                    if extracted is None:
                        continue
                    try:
                        with extracted:
                            data = read_limited(extracted, cap)
                        handle_member(rel, data, member.size)
                    except (OSError, EOFError, tarfile.TarError, ArtifactTooLarge) as exc:
                        skip(rel, f"read-error:{type(exc).__name__}")
        except (tarfile.TarError, OSError, EOFError) as exc:
            raise ArchiveParseError(f"tar parse failed: {compact_error(exc)}")

    if filename.endswith((".whl", ".zip")):
        scan_zip()
    elif filename.endswith((".tgz", ".tar.gz", ".tar.bz2", ".tbz2", ".tar.xz", ".txz", ".tar")):
        scan_tar()
    else:
        # Content is still never executed; try the two supported data formats.
        try:
            scan_zip()
        except ArchiveParseError:
            scan_tar()

    primary_documents = [d for d in result["documents"] if d["includedInPrimaryCoverage"]]
    nested_documents = [d for d in result["documents"] if not d["includedInPrimaryCoverage"]]
    result["primaryDocumentCount"] = len(primary_documents)
    result["nestedDocumentCount"] = len(nested_documents)
    result["legalBytesSaved"] = sum(d["bytes"] for d in result["documents"] if not d["derived"])
    result["hasAnyLegalDocument"] = any(
        not d["derived"] and bool(d["categories"]) for d in primary_documents
    )
    result["hasLicenseText"] = any(
        not d["derived"] and "license-text" in set(d["categories"])
        for d in primary_documents
    )
    result["hasRecognizedFullText"] = any(d["fullTextCandidate"] for d in primary_documents)
    result["hasNotice"] = any("notice" in d["categories"] for d in primary_documents if not d["derived"])
    result["hasAuthors"] = any("authors" in d["categories"] for d in primary_documents if not d["derived"])
    result["hasCopyrightFile"] = any("copyright-file" in d["categories"] for d in primary_documents if not d["derived"])

    candidate_set: Set[str] = set()
    third_party_candidate_set: Set[str] = set()
    third_party_components: List[Dict[str, Any]] = []
    for declaration in result["declarations"]:
        candidate_set.update(declaration["spdxCandidates"])
        for component in declaration.get("thirdPartyComponents") or []:
            third_party_candidate_set.update(component.get("spdxCandidates") or [])
            third_party_components.append({
                "archivePath": declaration["archivePath"],
                "documentPath": None,
                "declarationKind": declaration["kind"],
                **component,
            })
    for document in primary_documents:
        candidate_set.update(document["detectedSpdxCandidates"])
        third_party_candidate_set.update(document.get("thirdPartySpdxCandidates") or [])
        for component in document.get("thirdPartyComponents") or []:
            third_party_components.append({
                "archivePath": document["archivePath"],
                "documentPath": document["documentPath"],
                **component,
            })
    result["detectedSpdxCandidates"] = sorted(candidate_set)
    result["thirdPartySpdxCandidates"] = sorted(third_party_candidate_set)
    result["thirdPartyComponents"] = third_party_components
    result["thirdPartyRestrictionCandidates"] = restriction_candidates(
        third_party_candidate_set,
        [component.get("licenseDeclaration", "") for component in third_party_components]
        + [component.get("rawPreview", "") for component in third_party_components],
        legal_text=True,
    )
    review_texts = [d.get("preview", "") for d in primary_documents if not d["derived"]]
    # Previews are too short for reliable commercial wording.  Re-read only the
    # saved primary documents for restriction matching; these are ordinary
    # generated evidence files, not archived executables.
    full_texts: List[str] = []
    for document in primary_documents:
        if document["derived"]:
            continue
        path = PROJECT_ROOT / document["documentPath"]
        try:
            raw = path.read_bytes()[:MAX_DOCUMENT_BYTES]
            decoded = raw.decode("utf-8", errors="replace")
            if document.get("thirdPartyComponents"):
                decoded = mask_component_sections(decoded, document["thirdPartyComponents"])
            full_texts.append(decoded)
        except OSError:
            pass
    for declaration in result["declarations"]:
        # declaration.raw is an 8000-character preview; for long metadata the
        # component identifiers are already retained separately.  Do not scan
        # truncated component text as if it were the outer package's grant.
        declaration_text = declaration["raw"]
        if declaration.get("thirdPartyComponents"):
            declaration_text = mask_component_sections(declaration_text, declaration["thirdPartyComponents"])
        full_texts.append(declaration_text)
    result["restrictionCandidates"] = restriction_candidates(candidate_set, full_texts, legal_text=True)
    result["status"] = (
        "license-text-found" if result["hasLicenseText"] else
        "notice-or-attribution-only" if result["hasAnyLegalDocument"] else
        "metadata-or-readme-only" if result["declarations"] else
        "no-license-evidence-found"
    )
    return result


def artifact_id(manager: str, url: str, sha256: Optional[str], integrity: Optional[str]) -> str:
    if manager == "npm" and integrity:
        digest = sha256_bytes(integrity.encode("ascii", errors="replace"))
        return f"npm-integrity-{digest}"
    basis = f"{url}|{sha256 or ''}|{integrity or ''}"
    prefix = sha256[:16] if sha256 else sha256_bytes(basis.encode())[:16]
    return f"{manager}-{prefix}-{sha256_bytes(basis.encode())[:20]}"


def artifact_filename(url: str, manager: str, name: str, version: str) -> str:
    base = PurePosixPath(urllib.parse.urlsplit(url).path).name
    if base and re.search(r"\.(?:whl|zip|tar|tgz|tar\.gz|tar\.bz2|tar\.xz)$", base, re.I):
        return safe_component(base, "artifact.bin", 160)
    if manager == "npm":
        return safe_component(f"{name}-{version}.tgz", "package.tgz", 160)
    return safe_component(base or f"{name}-{version}.bin", "artifact.bin", 160)


def make_artifact(manager: str, url: str, name: str, version: str,
                  sha256: Optional[str], integrity: Optional[str]) -> Dict[str, Any]:
    return {
        "key": artifact_id(manager, url, sha256, integrity),
        "manager": manager,
        "url": url,
        "expectedSHA256": sha256,
        "expectedIntegrity": integrity,
        "filename": artifact_filename(url, manager, name, version),
        "packageIdentities": [],
        "usages": [],
        "occurrenceCount": 0,
    }


def declared_spdx_candidates(package: Dict[str, Any]) -> List[str]:
    license_data = package.get("license") or {}
    candidates = list(license_data.get("spdxCandidates") or [])
    for key in ("licenseExpression", "declared"):
        value = license_data.get(key)
        if isinstance(value, str):
            candidates.extend(detect_candidates(value, declaration_context=True))
    result = set(candidates)
    for candidate in list(result):
        if re.match(r"^(?:AGPL|GPL|LGPL)-\d+(?:\.\d+)?$", candidate):
            if any(other.startswith(candidate + "-") for other in result):
                result.discard(candidate)
    return sorted(result)


def unavailable_package_record(entry: Dict[str, Any], package: Dict[str, Any],
                               reason: str, **extra: Any) -> Dict[str, Any]:
    declared = declared_spdx_candidates(package)
    record = {
        "entryId": entry.get("id"), "entryName": entry.get("name"),
        "entrySourceKind": entry.get("sourceKind"),
        "entryResolutionStatus": entry.get("status"),
        "name": package.get("name"), "version": package.get("version"),
        "relationship": package.get("relationship"),
        "status": package.get("status"),
        "declaredLicense": (package.get("license") or {}).get("declared"),
        "declaredSpdxCandidates": declared,
        "restrictionCandidates": restriction_candidates(declared, []),
        "artifactTextVerified": False,
        "reason": reason,
    }
    record.update(extra)
    return record


def add_usage(artifact: Dict[str, Any], entry: Dict[str, Any], package: Dict[str, Any],
              evidence_path: Path, archive_path: Optional[str]) -> None:
    identity = {
        "name": package.get("name"),
        "canonicalName": package.get("canonicalName") or canonical_python_name(package.get("name") or ""),
        "version": package.get("version"),
        "manager": artifact["manager"],
    }
    if identity not in artifact["packageIdentities"]:
        artifact["packageIdentities"].append(identity)
    sbom_sha256 = ((package.get("artifact") or {}).get("hashes") or {}).get("sha256")
    sbom_integrity = (package.get("artifact") or {}).get("integrity")
    sha_match = None
    integrity_match = None
    if sbom_sha256 and artifact.get("expectedSHA256"):
        sha_match = str(sbom_sha256).lower() == str(artifact["expectedSHA256"]).lower()
    if sbom_integrity and artifact.get("expectedIntegrity"):
        integrity_match = str(sbom_integrity) == str(artifact["expectedIntegrity"])
    usage = {
        "entryId": entry.get("id"),
        "entryName": entry.get("name"),
        "entrySourceKind": entry.get("sourceKind"),
        "relationship": package.get("relationship") or "unknown",
        "dependencyGroup": package.get("dependencyGroup"),
        "lockPath": package.get("lockPath"),
        "archivePath": archive_path,
        "nestedNodeModulesPackage": bool(
            package.get("lockPath") and str(package["lockPath"]).count("node_modules/") > 1
        ),
        "evidencePath": display_path(evidence_path),
        "sbomDeclaredLicense": (package.get("license") or {}).get("declared"),
        "sbomDeclaredSpdx": declared_spdx_candidates(package),
        "sbomArtifactSHA256": sbom_sha256,
        "sbomArtifactIntegrity": sbom_integrity,
        "sbomRawSHA256Matches": sha_match,
        "sbomRawIntegrityMatches": integrity_match,
    }
    usage_key = json.dumps(usage, ensure_ascii=False, sort_keys=True)
    existing = {json.dumps(u, ensure_ascii=False, sort_keys=True) for u in artifact["usages"]}
    if usage_key not in existing:
        artifact["usages"].append(usage)
    artifact["occurrenceCount"] += 1


def find_evidence(entry: Dict[str, Any], project_root: Path) -> Tuple[Optional[Path], Optional[str], List[str]]:
    """Locate the raw pip report or npm lock using evidence/locks/entry paths."""
    errors: List[str] = []
    ecosystem = entry.get("ecosystem")
    wanted_kind = "pip-dry-run-report" if ecosystem == "pip" else "npm-package-lock"
    evidence = entry.get("evidence") or []
    candidates: List[Path] = []
    for item in evidence:
        if item.get("kind") == wanted_kind and item.get("path"):
            candidates.append(resolve_input_path(item["path"]))
    if ecosystem == "npm":
        for lock in entry.get("locks") or []:
            if lock.get("path"):
                candidates.append(resolve_input_path(lock["path"]))
        for item in evidence:
            raw_path = item.get("path")
            if not raw_path:
                continue
            path = resolve_input_path(raw_path)
            if "/entries/" in path.as_posix():
                entry_dir = path.parent if path.is_dir() else path.parent
                candidates.append(entry_dir / "npm-work" / "package-lock.json")
                candidates.append(entry_dir / "package-lock.json")
        slug = safe_entry_slug(str(entry.get("id")))
        candidates.extend([
            project_root / "build/cli-sbom/entries" / slug / "npm-work/package-lock.json",
            project_root / "build/cli-sbom/entries" / slug / "package-lock.json",
        ])
    else:
        for lock in entry.get("locks") or []:
            # Requirements locks do not contain URLs.  Their sibling entry
            # directory can still locate a report if evidence was omitted.
            raw_path = lock.get("path") or ""
            if "/locks/" in raw_path:
                slug = PurePosixPath(raw_path).name.split(".requirements.txt")[0]
                candidates.append(project_root / "build/cli-sbom/entries" / slug / "pip-report.json")
        for item in evidence:
            raw_path = item.get("path")
            if raw_path and "/entries/" in raw_path:
                candidates.append(resolve_input_path(raw_path).parent / "pip-report.json")
        slug = safe_entry_slug(str(entry.get("id")))
        candidates.extend([
            project_root / "build/cli-sbom/entries" / slug / "pip-report.json",
            project_root / "build/cli-sbom/remediation/entries" / slug / "pip-report.json",
        ])
    seen: Set[str] = set()
    for candidate in candidates:
        key = str(candidate)
        if key in seen:
            continue
        seen.add(key)
        if candidate.is_file():
            expected_sha = None
            for item in evidence:
                if item.get("path") and resolve_input_path(item["path"]) == candidate:
                    expected_sha = item.get("sha256")
            actual_sha = sha256_file(candidate)
            if expected_sha and actual_sha and expected_sha != actual_sha:
                errors.append("evidence-sha256-mismatch")
            return candidate, actual_sha, errors
    errors.append("resolved-report-or-lock-not-found")
    return None, None, errors


def package_map_for_entry(entry: Dict[str, Any]) -> Dict[str, Any]:
    by_path: Dict[str, Dict[str, Any]] = {}
    by_name_version: Dict[Tuple[str, str], List[Dict[str, Any]]] = defaultdict(list)
    for package in entry.get("packages") or []:
        if package.get("lockPath"):
            by_path[package["lockPath"]] = package
        name = package.get("canonicalName") or canonical_python_name(package.get("name") or "")
        by_name_version[(str(name), str(package.get("version")))].append(package)
    return {"byPath": by_path, "byNameVersion": by_name_version}


def match_main_package(entry: Dict[str, Any], maps: Dict[str, Any], name: str,
                       version: str, lock_path: Optional[str], url: Optional[str]) -> Dict[str, Any]:
    if lock_path and lock_path in maps["byPath"]:
        return maps["byPath"][lock_path]
    canonical = (canonical_npm_name(name) if entry.get("ecosystem") == "npm"
                 else canonical_python_name(name))
    candidates = maps["byNameVersion"].get((canonical, str(version)), [])
    if not candidates:
        return {"name": name, "canonicalName": canonical, "version": version,
                "relationship": "unknown", "artifact": {"url": url}}
    if len(candidates) == 1:
        return candidates[0]
    for package in candidates:
        artifact = package.get("artifact") or {}
        if url and (artifact.get("url") == url or artifact.get("resolved") == url):
            return package
    return candidates[0]


def enumerate_entry(entry: Dict[str, Any], artifacts: Dict[str, Dict[str, Any]],
                    unavailable: List[Dict[str, Any]], entry_records: List[Dict[str, Any]]) -> None:
    ecosystem = entry.get("ecosystem")
    record: Dict[str, Any] = {
        "entryId": entry.get("id"), "entryName": entry.get("name"),
        "status": entry.get("status"), "ecosystem": ecosystem,
        "packageRecordsInSbom": len(entry.get("packages") or []),
        "artifactOccurrences": 0, "uniqueArtifacts": 0,
        "relationshipCounts": {}, "evidencePath": None,
        "evidenceSHA256": None, "errors": [], "warnings": [],
    }
    if entry.get("status") != "resolved":
        # Unresolved external sources have no enumerated artifact set.  Their
        # lack of a pip/npm report is a coverage boundary, not an evidence
        # integrity error; any root placeholder remains explicitly unavailable.
        record["coverageStatus"] = "not-resolved-no-artifact-enumeration"
        for package in entry.get("packages") or []:
            unavailable.append(unavailable_package_record(
                entry, package, f"entry-not-resolved:{entry.get('status')}",
            ))
        entry_records.append(record)
        return
    record["coverageStatus"] = "resolved-artifact-evidence-enumerated"
    evidence_path, evidence_sha, evidence_errors = find_evidence(entry, PROJECT_ROOT)
    record["errors"].extend(evidence_errors)
    record["evidencePath"] = display_path(evidence_path) if evidence_path else None
    record["evidenceSHA256"] = evidence_sha
    if evidence_path is None:
        for package in entry.get("packages") or []:
            unavailable.append(unavailable_package_record(entry, package, "evidence-unavailable"))
        entry_records.append(record)
        return

    maps = package_map_for_entry(entry)
    before_keys = set(artifacts)
    entry_artifact_keys: Set[str] = set()
    relationship_counts: Counter[str] = Counter()
    raw_count = 0
    try:
        data = json_load(evidence_path)
        if ecosystem == "pip":
            installs = data.get("install") or []
            for index, item in enumerate(installs):
                metadata = item.get("metadata") or (item.get("install_info") or {}).get("metadata") or {}
                name = metadata.get("name")
                version = metadata.get("version")
                download = item.get("download_info") or {}
                url = download.get("url")
                archive = download.get("archive_info") or {}
                hashes = archive.get("hashes") if isinstance(archive.get("hashes"), dict) else {}
                sha256 = hashes.get("sha256")
                if not sha256 and isinstance(archive.get("hash"), str) and archive["hash"].startswith("sha256="):
                    sha256 = archive["hash"].split("=", 1)[1]
                package = match_main_package(entry, maps, name, version, None, url)
                raw_count += 1
                relationship_counts[str(package.get("relationship"))] += 1
                if not url:
                    unavailable.append(unavailable_package_record(
                        entry, package, "pip-report-has-no-download-url",
                        reportName=name, reportVersion=version,
                    ))
                    continue
                artifact = make_artifact("pip", str(url), str(name), str(version), sha256, None)
                existing = artifacts.get(artifact["key"])
                if existing is None:
                    artifacts[artifact["key"]] = artifact
                else:
                    artifact = existing
                entry_artifact_keys.add(artifact["key"])
                add_usage(artifact, entry, package, evidence_path, f"install[{index}]")
        elif ecosystem == "npm":
            for lock_path, lock_data in (data.get("packages") or {}).items():
                if not lock_path or not isinstance(lock_data, dict) or not lock_data.get("version"):
                    continue
                name = lock_data.get("name")
                if not name:
                    marker = "node_modules/"
                    name = lock_path.rsplit(marker, 1)[-1] if marker in lock_path else lock_path
                version = lock_data.get("version")
                url = lock_data.get("resolved")
                integrity = lock_data.get("integrity")
                package = match_main_package(entry, maps, name, version, lock_path, url)
                raw_count += 1
                relationship_counts[str(package.get("relationship"))] += 1
                if not url:
                    unavailable.append(unavailable_package_record(
                        entry, package, "npm-lock-has-no-resolved-url", lockPath=lock_path,
                    ))
                    continue
                artifact = make_artifact("npm", str(url), str(name), str(version), None, integrity)
                existing = artifacts.get(artifact["key"])
                if existing is None:
                    artifacts[artifact["key"]] = artifact
                else:
                    artifact = existing
                entry_artifact_keys.add(artifact["key"])
                add_usage(artifact, entry, package, evidence_path, lock_path)
        else:
            record["errors"].append(f"unsupported-ecosystem:{ecosystem}")
    except (OSError, json.JSONDecodeError, UnicodeDecodeError, TypeError, AttributeError, ValueError) as exc:
        record["errors"].append(f"evidence-parse-error:{compact_error(exc)}")

    # Main-SBOM package records without artifacts are expected only for local
    # roots that were never built/installed/hashed.  Everything else is listed.
    for package in entry.get("packages") or []:
        artifact_data = package.get("artifact") or {}
        has_url = artifact_data.get("url") or artifact_data.get("resolved")
        if has_url:
            continue
        reason = package.get("status") or "sbom-package-has-no-artifact-url"
        unavailable.append(unavailable_package_record(entry, package, reason))

    record["artifactOccurrences"] = raw_count
    record["uniqueArtifacts"] = len(entry_artifact_keys)
    record["newArtifactsGlobally"] = len(set(artifacts) - before_keys)
    record["relationshipCounts"] = dict(sorted(relationship_counts.items()))
    record["sbomNoArtifactRecords"] = sum(
        1 for p in entry.get("packages") or []
        if not ((p.get("artifact") or {}).get("url") or (p.get("artifact") or {}).get("resolved"))
    )
    entry_records.append(record)


def primary_identity(artifact: Dict[str, Any]) -> Dict[str, Any]:
    identities = artifact.get("packageIdentities") or []
    if not identities:
        return {"name": "unknown", "canonicalName": "unknown", "version": "unknown"}
    relationship_rank = {"root": 0, "direct": 1, "transitive": 2, "unknown": 3}
    usages = artifact.get("usages") or []
    # Prefer an identity tied to the earliest usage; aliases remain recorded.
    return identities[0]


def state_path(cache_dir: Path, key: str) -> Path:
    return cache_dir / "results" / f"{safe_component(key, 'artifact', 180)}.json"


def load_reusable_state(cache_dir: Path, artifact: Dict[str, Any],
                       documents_root: Path) -> Optional[Dict[str, Any]]:
    path = state_path(cache_dir, artifact["key"])
    if not path.is_file():
        return None
    try:
        state = json_load(path)
    except (OSError, json.JSONDecodeError, UnicodeDecodeError):
        return None
    if state.get("detectorVersion") != DETECTOR_VERSION:
        return None
    if state.get("artifactUrl") != artifact["url"]:
        return None
    result = state.get("result") or {}
    if result.get("status") in {"download-failed", "checksum-mismatch", "artifact-too-large",
                                "archive-error", "url-not-allowed", "processing-error"}:
        return None
    archive_value = result.get("archiveCachePath")
    if not archive_value:
        return None
    archive_path = PROJECT_ROOT / str(archive_value)
    if not archive_path.is_file():
        return None
    actual_digests = hash_file(archive_path)
    if actual_digests["sha256"] != result.get("artifactSHA256"):
        return None
    if actual_digests["sha512"] != result.get("artifactSHA512"):
        return None
    try:
        validate_digests(actual_digests, artifact.get("expectedSHA256"), artifact.get("expectedIntegrity"))
    except ChecksumMismatch:
        return None
    for document in result.get("documents") or []:
        doc_path = PROJECT_ROOT / str(document.get("documentPath") or "")
        if not doc_path.is_file():
            return None
        if document.get("sha256") and sha256_file(doc_path) != document["sha256"]:
            return None
    result["resumedFromState"] = True
    result["stateReused"] = True
    result["cacheHit"] = True
    return result


def process_one(artifact: Dict[str, Any], cache_dir: Path, documents_root: Path,
                args: argparse.Namespace) -> Dict[str, Any]:
    identity = primary_identity(artifact)
    package_dir = document_package_dir(artifact["manager"], identity.get("name") or "package")
    version_dir = safe_component(str(identity.get("version") or "unknown"), "unknown-version", 80)
    artifact_doc_dir = documents_root / package_dir / version_dir / safe_component(artifact["key"], "artifact", 100)
    archive_cache = cache_dir / "artifacts" / artifact["manager"] / f"{safe_component(artifact['key'], 'artifact', 180)}__{artifact['filename']}"
    started = time.monotonic()
    base_result: Dict[str, Any] = {
        "status": "not-processed",
        "verifiedDownload": False,
        "checksumVerification": None,
        "cacheHit": False,
        "artifactBytes": None,
        "artifactSHA256": None,
        "artifactSHA512": None,
        "archiveCachePath": None,
        "documentDirectory": display_path(artifact_doc_dir),
        "errors": [],
        "warnings": [],
    }
    try:
        digests, cache_hit = download_artifact(
            artifact["url"], archive_cache, artifact.get("expectedSHA256"),
            artifact.get("expectedIntegrity"), args.timeout,
            args.max_artifact_bytes, args.retries,
        )
        base_result.update({
            "verifiedDownload": bool(artifact.get("expectedSHA256") or artifact.get("expectedIntegrity")),
            "checksumVerification": "matched" if (artifact.get("expectedSHA256") or artifact.get("expectedIntegrity")) else "not-provided",
            "cacheHit": cache_hit,
            "artifactBytes": digests["bytes"],
            "artifactSHA256": digests["sha256"],
            "artifactSHA512": digests["sha512"],
            "archiveCachePath": display_path(archive_cache),
        })
        # Rebuild only this artifact's generated evidence directory so rules
        # changes cannot leave stale documents that are absent from the JSON.
        if artifact_doc_dir.is_symlink() or artifact_doc_dir.is_file():
            artifact_doc_dir.unlink(missing_ok=True)
        elif artifact_doc_dir.exists():
            shutil.rmtree(artifact_doc_dir)
        artifact_doc_dir.mkdir(parents=True, exist_ok=True)
        limits = {
            "document": args.max_document_bytes,
            "metadata": args.max_metadata_bytes,
            "readme": args.max_readme_bytes,
            "members": args.max_members,
            "documents": args.max_documents,
            "document_total": args.max_document_total_bytes,
        }
        parsed = process_archive(archive_cache, artifact, artifact_doc_dir, limits)
        base_result.update(parsed)
        base_result["parseStatus"] = "parsed"
    except ChecksumMismatch as exc:
        base_result.update({"status": "checksum-mismatch", "parseStatus": "not-parsed"})
        base_result["errors"].append(compact_error(exc))
    except ArtifactTooLarge as exc:
        base_result.update({"status": "artifact-too-large", "parseStatus": "not-parsed"})
        base_result["errors"].append(compact_error(exc))
    except ArchiveParseError as exc:
        base_result.update({"status": "archive-error", "parseStatus": "failed"})
        base_result["errors"].append(compact_error(exc))
    except DownloadError as exc:
        status = "url-not-allowed" if "allowed HTTPS" in str(exc) or "outside official" in str(exc) else "download-failed"
        base_result.update({"status": status, "parseStatus": "not-parsed"})
        base_result["errors"].append(compact_error(exc))
    except (OSError, ValueError, TypeError, KeyError) as exc:
        base_result.update({"status": "processing-error", "parseStatus": "failed"})
        base_result["errors"].append(compact_error(exc))
    base_result["durationSeconds"] = round(time.monotonic() - started, 3)
    state = {
        "schemaVersion": SCHEMA_VERSION,
        "detectorVersion": DETECTOR_VERSION,
        "artifactKey": artifact["key"],
        "artifactUrl": artifact["url"],
        "savedAt": utc_now(),
        "result": base_result,
    }
    try:
        json_write_atomic(state_path(cache_dir, artifact["key"]), state)
    except OSError as exc:
        base_result["warnings"].append(f"state-write-failed:{compact_error(exc)}")
    return base_result


def summary_path_for(output: Path) -> Path:
    if output.name.endswith(".json"):
        return output.with_name(output.name[:-5] + ".summary.json")
    return output.with_name(output.name + ".summary.json")


def build_summary(report: Dict[str, Any]) -> Dict[str, Any]:
    artifacts = report["artifacts"]
    selected = [a for a in artifacts if a.get("selected", True)]
    processed = [a for a in selected if a.get("status") != "not-processed"]
    failed_statuses = {
        "download-failed", "checksum-mismatch", "artifact-too-large",
        "archive-error", "url-not-allowed", "processing-error",
    }
    failed = [a for a in processed if a.get("status") in failed_statuses or a.get("errors") and a.get("parseStatus") != "parsed"]
    documents = [d for a in processed for d in a.get("documents") or [] if d.get("includedInPrimaryCoverage")]
    original_documents = [d for d in documents if not d.get("derived")]
    nested_documents = [d for a in processed for d in a.get("documents") or [] if not d.get("includedInPrimaryCoverage")]
    restricted = [a for a in processed if a.get("restrictionCandidates")]
    transitive_restricted = [a for a in restricted if any(u.get("relationship") == "transitive" for u in a.get("usages") or [])]
    unavailable = report.get("unavailablePackageRecords") or []
    unverified_restricted = [p for p in unavailable if p.get("restrictionCandidates")]

    def count_category(category: str, transitive_only: bool = False,
                       items: Optional[List[Dict[str, Any]]] = None) -> int:
        if items is None:
            items = transitive_restricted if transitive_only else restricted
        return sum(1 for a in items if any(r.get("category") == category for r in a.get("restrictionCandidates") or []))

    relationship_records_with_text = 0
    transitive_records_with_text = 0
    for artifact in processed:
        if not artifact.get("hasLicenseText"):
            continue
        for usage in artifact.get("usages") or []:
            relationship_records_with_text += 1
            if usage.get("relationship") == "transitive":
                transitive_records_with_text += 1

    status_counts = Counter(a.get("status") for a in selected)
    entry_status_counts = Counter(e.get("status") for e in report["entries"])
    restriction_counts = Counter(
        r.get("category") for a in restricted for r in a.get("restrictionCandidates") or []
    )
    return {
        "generatedAt": report["generatedAt"],
        "inputEntries": report["input"]["entryCount"],
        "selectedEntries": len(report["entries"]),
        "resolvedSbomEntries": sum(1 for e in report["entries"] if e.get("status") == "resolved"),
        "entriesWithRawEvidence": sum(1 for e in report["entries"] if e.get("evidencePath")),
        "entryStatusCounts": dict(sorted(entry_status_counts.items())),
        "unresolvedExternalSourceEntries": entry_status_counts.get("unresolved-external-source", 0),
        "resolutionFailedEntries": entry_status_counts.get("resolution-failed", 0),
        "sbomPackageRecordsInSelectedEntries": sum(e.get("packageRecordsInSbom", 0) for e in report["entries"]),
        "rawArtifactOccurrences": sum(e.get("artifactOccurrences", 0) for e in report["entries"]),
        "uniqueArtifacts": len(selected),
        "uniquePackageNameVersions": len({
            (identity.get("manager"), identity.get("canonicalName"), identity.get("version"))
            for artifact in selected for identity in artifact.get("packageIdentities") or []
        }),
        "nestedNodeModulesPackageOccurrences": sum(
            1 for artifact in selected for usage in artifact.get("usages") or []
            if usage.get("nestedNodeModulesPackage")
        ),
        "artifactsWithNestedNodeModulesPackageUsage": sum(
            1 for artifact in selected if any(
                usage.get("nestedNodeModulesPackage") for usage in artifact.get("usages") or []
            )
        ),
        "processedArtifacts": len(processed),
        "deferredArtifacts": len(selected) - len(processed),
        "verifiedArtifactDownloads": sum(1 for a in processed if a.get("verifiedDownload")),
        "cachedArtifactDownloads": sum(1 for a in processed if a.get("cacheHit")),
        "artifactStatusCounts": dict(sorted(status_counts.items())),
        "failedArtifacts": len(failed),
        "failedArtifactOccurrences": sum(a.get("occurrenceCount", 0) for a in failed),
        "downloadFailures": sum(1 for a in failed if a.get("status") == "download-failed"),
        "checksumFailures": sum(1 for a in failed if a.get("status") == "checksum-mismatch"),
        "tooLargeFailures": sum(1 for a in failed if a.get("status") == "artifact-too-large"),
        "archiveFailures": sum(1 for a in failed if a.get("status") in {"archive-error", "processing-error"}),
        "artifactsWithAnyLegalDocument": sum(1 for a in processed if a.get("hasAnyLegalDocument")),
        "artifactsWithLicenseText": sum(1 for a in processed if a.get("hasLicenseText")),
        "artifactsWithRecognizedOrSubstantialFullTextCandidate": sum(1 for a in processed if a.get("hasRecognizedFullText")),
        "artifactsWithNoticeDocument": sum(1 for a in processed if a.get("hasNotice")),
        "artifactsWithAuthorsDocument": sum(1 for a in processed if a.get("hasAuthors")),
        "artifactsWithCopyrightFile": sum(1 for a in processed if a.get("hasCopyrightFile")),
        "artifactsWithNoLicenseEvidence": sum(1 for a in processed if a.get("status") in {
            "metadata-or-readme-only", "no-license-evidence-found", "notice-or-attribution-only"
        }),
        "primaryLegalDocumentsSaved": len(original_documents),
        "derivedReadmeSectionsSaved": len(documents) - len(original_documents),
        "nestedNodeModulesDocumentsSeparatelyMarked": sum(
            1 for d in nested_documents if d.get("nestedNodeModules")
        ),
        "nestedPythonEnvironmentDocumentsSeparatelyMarked": sum(
            1 for d in nested_documents if d.get("nestedPythonEnvironment")
        ),
        "allNestedDependencyDocumentsExcludedFromPrimaryCoverage": len(nested_documents),
        "packageUsageRecordsWithLicenseText": relationship_records_with_text,
        "transitiveUsageRecordsWithLicenseText": transitive_records_with_text,
        "unavailablePackageRecords": len(report["unavailablePackageRecords"]),
        "localDeclaredRootNoArtifactRecords": sum(
            1 for p in unavailable
            if p.get("entryResolutionStatus") == "resolved"
            and str(p.get("status") or p.get("reason") or "").startswith("declared-local-root")
        ),
        "resolutionFailedEntryRootRecords": sum(
            1 for p in unavailable if p.get("entryResolutionStatus") == "resolution-failed"
        ),
        "otherUnavailablePackageRecords": sum(
            1 for p in unavailable
            if not str(p.get("status") or p.get("reason") or "").startswith("declared-local-root")
            and p.get("entryResolutionStatus") != "resolution-failed"
        ),
        "restrictedCandidateArtifacts": len(restricted),
        "restrictedCandidateArtifactsWithTransitiveUsage": len(transitive_restricted),
        "artifactsWithThirdPartyComponentNotices": sum(
            1 for a in processed if a.get("thirdPartyComponents")
        ),
        "artifactsWithThirdPartyRestrictionCandidates": sum(
            1 for a in processed if a.get("thirdPartyRestrictionCandidates")
        ),
        "thirdPartyRestrictionCategoryArtifactCounts": {
            category: sum(
                1 for a in processed
                if any(r.get("category") == category for r in a.get("thirdPartyRestrictionCandidates") or [])
            )
            for category in ("agpl", "gpl", "lgpl-or-other-weak-copyleft", "sharealike-or-other-license-review", "commercial-or-source-restricted")
        },
        "sbomDeclaredRestrictedArtifacts": sum(
            1 for a in selected if a.get("sbomDeclarationRestrictionCandidates")
        ),
        "sbomDeclaredRestrictedArtifactsWithoutTextCandidate": sum(
            1 for a in selected
            if a.get("sbomDeclarationRestrictionCandidates") and not a.get("restrictionCandidates")
        ),
        "restrictionCategoryArtifactCounts": {
            category: count_category(category)
            for category in ("agpl", "gpl", "lgpl-or-other-weak-copyleft", "sharealike-or-other-license-review", "commercial-or-source-restricted")
        },
        "transitiveRestrictionCategoryArtifactCounts": {
            category: count_category(category, True)
            for category in ("agpl", "gpl", "lgpl-or-other-weak-copyleft", "sharealike-or-other-license-review", "commercial-or-source-restricted")
        },
        "restrictionEvidenceCounts": dict(sorted(restriction_counts.items())),
        "unverifiedSbomRestrictedPackageRecords": len(unverified_restricted),
        "unverifiedSbomRestrictionCategoryRecordCounts": {
            category: count_category(category, items=unverified_restricted)
            for category in ("agpl", "gpl", "lgpl-or-other-weak-copyleft", "sharealike-or-other-license-review", "commercial-or-source-restricted")
        },
        "candidateDetectionIsNotLegalApproval": True,
        "noticeAbsenceDoesNotImplyNoObligation": True,
        "manualReviewRequired": [
            "GPL/AGPL and other copyleft candidates, including dual-licensed expressions",
            "proprietary/commercial/source-available/non-commercial restrictions",
            "missing, conflicting, ambiguous, or notice-only license evidence",
            "transitive dependency obligations and attribution/NOTICE requirements",
        ],
    }


def parse_only(values: Optional[Sequence[str]]) -> List[str]:
    result: List[str] = []
    for value in values or []:
        result.extend(part.strip() for part in value.split(",") if part.strip())
    return list(dict.fromkeys(result))


def select_entries(entries: List[Dict[str, Any]], only: List[str]) -> List[Dict[str, Any]]:
    if not only:
        return entries
    selected: List[Dict[str, Any]] = []
    unmatched: List[str] = []
    for criterion in only:
        exact_id = [e for e in entries if e.get("id") == criterion]
        exact_name = [e for e in entries if e.get("name") == criterion]
        if exact_id:
            matches = exact_id
        elif exact_name:
            matches = exact_name
        else:
            folded = criterion.lower()
            matches = [e for e in entries if folded in str(e.get("id", "")).lower()
                       or folded in str(e.get("name", "")).lower()
                       or folded in str(e.get("displayName", "")).lower()]
        if not matches:
            unmatched.append(criterion)
        for entry in matches:
            if entry not in selected:
                selected.append(entry)
    if unmatched:
        raise ValueError(f"--only matched no entries: {', '.join(unmatched)}")
    return selected


def run(args: argparse.Namespace) -> int:
    input_path = resolve_input_path(args.input)
    output_path = resolve_input_path(args.output)
    cache_dir = resolve_input_path(args.cache_dir)
    documents_root = resolve_input_path(args.documents_dir)
    input_data = json_load(input_path)
    all_entries = input_data.get("entries") or []
    only = parse_only(args.only)
    entries = select_entries(all_entries, only)
    input_sha = sha256_file(input_path)

    artifacts: Dict[str, Dict[str, Any]] = {}
    unavailable: List[Dict[str, Any]] = []
    entry_records: List[Dict[str, Any]] = []
    for entry in entries:
        enumerate_entry(entry, artifacts, unavailable, entry_records)

    ordered_artifacts = list(artifacts.values())
    # Sort by primary identity for stable reports; preserve deterministic
    # tie-breaking by URL/key.  Selection/limit is therefore reproducible.
    ordered_artifacts.sort(key=lambda a: (
        str(primary_identity(a).get("canonicalName") or ""),
        str(primary_identity(a).get("version") or ""), a["url"], a["key"],
    ))

    reusable: Dict[str, Dict[str, Any]] = {}
    pending: List[Dict[str, Any]] = []
    for artifact in ordered_artifacts:
        state = load_reusable_state(cache_dir, artifact, documents_root) if args.resume else None
        if state is not None:
            reusable[artifact["key"]] = state
        else:
            pending.append(artifact)
    limited = set(a["key"] for a in pending[:args.limit]) if args.limit else set(a["key"] for a in pending)
    for artifact in ordered_artifacts:
        artifact["selected"] = True
        if artifact["key"] in reusable:
            artifact.update(reusable[artifact["key"]])
        elif artifact["key"] in limited:
            artifact["status"] = "queued"
        else:
            artifact["status"] = "not-processed"
            artifact["errors"] = []

    print(f"Selected {len(entries)} entries; {len(ordered_artifacts)} unique artifacts; "
          f"{len(reusable)} reusable results; {len(limited)} to process; workers={args.workers}", flush=True)

    completed = 0
    if limited:
        with ThreadPoolExecutor(max_workers=max(1, args.workers), thread_name_prefix="license-audit") as executor:
            futures = {
                executor.submit(process_one, artifact, cache_dir, documents_root, args): artifact
                for artifact in ordered_artifacts if artifact["key"] in limited
            }
            for future in as_completed(futures):
                artifact = futures[future]
                try:
                    result = future.result()
                except Exception as exc:  # Isolate unexpected per-artifact failures.
                    result = {
                        "status": "processing-error", "parseStatus": "failed",
                        "verifiedDownload": False, "errors": [compact_error(exc)],
                        "documents": [], "declarations": [], "warnings": [],
                    }
                artifact.update(result)
                completed += 1
                identity = primary_identity(artifact)
                print(f"[{completed}/{len(limited)}] {result.get('status')}: "
                      f"{identity.get('name')}@{identity.get('version')}", flush=True)

    # Any queued item not merged due to an interruption remains unprocessed in
    # the report if a report can still be written by the caller.
    for artifact in ordered_artifacts:
        if artifact.get("status") == "queued":
            artifact["status"] = "not-processed"

    # A package lacking both raw-report and SBOM URLs could be appended in both
    # paths.  De-duplicate identical unavailable package records.
    deduped_unavailable: List[Dict[str, Any]] = []
    seen_unavailable: Set[str] = set()
    for item in unavailable:
        key = json.dumps(item, ensure_ascii=False, sort_keys=True)
        if key not in seen_unavailable:
            seen_unavailable.add(key)
            deduped_unavailable.append(item)
    unavailable = deduped_unavailable

    # Keep reports manageable while preserving all package/entry associations.
    for artifact in ordered_artifacts:
        artifact["entryIds"] = sorted({str(u.get("entryId")) for u in artifact.get("usages") or []})
        artifact["relationships"] = sorted({str(u.get("relationship")) for u in artifact.get("usages") or []})
        artifact["hasTransitiveUsage"] = any(u.get("relationship") == "transitive" for u in artifact.get("usages") or [])
        sbom_candidates = sorted({
            candidate for usage in artifact.get("usages") or []
            for candidate in usage.get("sbomDeclaredSpdx") or []
        })
        artifact["sbomDeclaredSpdxCandidates"] = sbom_candidates
        artifact["sbomDeclarationRestrictionCandidates"] = restriction_candidates(sbom_candidates, [])
        merged_restrictions = list(artifact.get("restrictionCandidates") or [])
        merged_restrictions.extend(restriction_candidates(artifact.get("detectedSpdxCandidates") or [], []))
        unique_restrictions: List[Dict[str, Any]] = []
        seen_restrictions: Set[str] = set()
        for restriction in merged_restrictions:
            key = json.dumps(restriction, ensure_ascii=False, sort_keys=True)
            if key not in seen_restrictions:
                seen_restrictions.add(key)
                unique_restrictions.append(restriction)
        artifact["restrictionCandidates"] = unique_restrictions
        mismatch_usages = [
            usage for usage in artifact.get("usages") or []
            if usage.get("sbomRawSHA256Matches") is False
            or usage.get("sbomRawIntegrityMatches") is False
        ]
        artifact["sbomRawHashMismatchCount"] = len(mismatch_usages)
        # Normalize this aggregate even when reusing a state written before the
        # narrower license-text definition.  COPYRIGHT/AUTHORS/NOTICE remain
        # separately recorded legal evidence but are not a license grant.
        artifact["hasLicenseText"] = any(
            not document.get("derived") and "license-text" in (document.get("categories") or [])
            and document.get("includedInPrimaryCoverage")
            for document in artifact.get("documents") or []
        )
        if artifact.get("status") == "license-text-found" and not artifact["hasLicenseText"]:
            artifact["status"] = (
                "notice-or-attribution-only" if artifact.get("hasAnyLegalDocument")
                else "metadata-or-readme-only" if artifact.get("declarations")
                else "no-license-evidence-found"
            )

    report: Dict[str, Any] = {
        "schemaVersion": SCHEMA_VERSION,
        "detectorVersion": DETECTOR_VERSION,
        "generatedAt": utc_now(),
        "input": {
            "path": display_path(input_path), "sha256": input_sha,
            "summary": input_data.get("summary"),
            "entryCount": len(all_entries),
            "selectedOnly": only,
        },
        "methodology": {
            "artifactSource": "exact pip JSON install[].download_info or npm lock packages[].resolved/integrity",
            "deduplication": "pip URL + SHA-256; npm integrity (URL retained); package/entry usages aggregated",
            "downloadPolicy": "HTTPS PyPI/npm hosts, streaming size cap, no archive extraction or execution",
            "verification": "pip SHA-256 and npm integrity checked when present; current evidence has hashes for every artifact occurrence",
            "textDetection": "LICENSE/COPYING/NOTICE/AUTHORS/COPYRIGHT/ATTRIBUTION, common license directories, root metadata/package.json, root README license sections, SPDX lines and copyright lines",
            "nestedDependencies": "node_modules/site-packages/dist-packages legal files are saved but excluded from primary package coverage and separately counted; nested manifests/READMEs do not contribute SPDX candidates",
            "sourceDataExclusion": "code/binary suffixes and common SPDX data filenames under license directories are not treated as legal texts",
            "resume": "successful detector-version-matching result states and existing document files are reused only with --resume; failed downloads are retried",
            "limits": {
                "maxArtifactBytes": args.max_artifact_bytes,
                "maxMembers": args.max_members,
                "maxDocumentBytes": args.max_document_bytes,
                "maxMetadataBytes": args.max_metadata_bytes,
                "maxReadmeBytes": args.max_readme_bytes,
                "maxDocumentsPerArtifact": args.max_documents,
                "maxDocumentTotalBytesPerArtifact": args.max_document_total_bytes,
            },
        },
        "legalInterpretation": {
            "candidateDetectionIsNotLegalApproval": True,
            "noticeAbsenceDoesNotImplyNoObligation": True,
            "spdxCandidatesMayBeAmbiguousOrConflicting": True,
            "transitiveGPLAGPLCommercialRestrictionsRequireManualReview": True,
            "fullTextCandidateIsHeuristic": True,
            "sourceCommitCorrespondenceNotProvenByMatchingVersion": True,
        },
        "entryReconciliation": {
            "inputSummaryPackageRecords": (input_data.get("summary") or {}).get("packageRecords"),
            "allInputPackageRecords": sum(len(e.get("packages") or []) for e in all_entries),
            "resolvedInputPackageRecords": sum(
                len(e.get("packages") or []) for e in all_entries if e.get("status") == "resolved"
            ),
            "selectedSbomPackageRecords": sum(e.get("packageRecordsInSbom", 0) for e in entry_records),
            "note": "The input summary is preserved verbatim. Raw artifact occurrences exclude local/unbuilt roots and are not expected to equal all SBOM package records. In the supplied input, the one package outside resolved entries belongs to resolution-failed hkuds:videocaptioner.",
        },
        "entries": entry_records,
        "artifacts": ordered_artifacts,
        "unavailablePackageRecords": unavailable,
    }
    report["summary"] = build_summary(report)
    report["failures"] = [
        {
            "key": a["key"], "name": primary_identity(a).get("name"),
            "version": primary_identity(a).get("version"), "url": a["url"],
            "status": a.get("status"), "errors": a.get("errors") or [],
            "entryIds": a.get("entryIds") or [],
            "relationships": a.get("relationships") or [],
        }
        for a in ordered_artifacts
        if a.get("status") in {"download-failed", "checksum-mismatch", "artifact-too-large",
                               "archive-error", "url-not-allowed", "processing-error"}
    ]
    report["manualReviewCandidates"] = [
        {
            "key": a["key"], "name": primary_identity(a).get("name"),
            "version": primary_identity(a).get("version"),
            "detectedSpdxCandidates": a.get("detectedSpdxCandidates") or [],
            "sbomDeclaredSpdxCandidates": a.get("sbomDeclaredSpdxCandidates") or [],
            "restrictionCandidates": a.get("restrictionCandidates") or [],
            "sbomDeclarationRestrictionCandidates": a.get("sbomDeclarationRestrictionCandidates") or [],
            "thirdPartyRestrictionCandidates": a.get("thirdPartyRestrictionCandidates") or [],
            "thirdPartyComponents": a.get("thirdPartyComponents") or [],
            "entryIds": a.get("entryIds") or [],
            "relationships": a.get("relationships") or [],
            "hasTransitiveUsage": a.get("hasTransitiveUsage"),
            "documentPaths": [d.get("documentPath") for d in a.get("documents") or []
                              if d.get("includedInPrimaryCoverage") and not d.get("derived")],
        }
        for a in ordered_artifacts
        if a.get("restrictionCandidates") or a.get("sbomDeclarationRestrictionCandidates")
    ]
    report["unverifiedSbomManualReviewCandidates"] = [
        p for p in unavailable if p.get("restrictionCandidates")
    ]

    summary = report["summary"]
    summary.update({
        "outputPath": display_path(output_path),
        "manualReviewCandidateCount": len(report["manualReviewCandidates"]),
        "unverifiedSbomManualReviewCandidateCount": len(report["unverifiedSbomManualReviewCandidates"]),
        "failureCount": len(report["failures"]),
        "evidenceIssueCount": sum(len(e.get("errors") or []) for e in entry_records),
        "sbomRawHashMismatchCount": sum(a.get("sbomRawHashMismatchCount", 0) for a in ordered_artifacts),
    })
    report["summary"] = summary
    json_write_atomic(output_path, report)
    summary["reportSHA256"] = sha256_file(output_path)
    summary["reportSHA256Scope"] = "SHA-256 of the full report file; the report does not embed this hash"
    json_write_atomic(summary_path_for(output_path), summary)
    print(json.dumps(summary, ensure_ascii=False, indent=2, sort_keys=False), flush=True)
    print(f"Wrote {display_path(output_path)}", flush=True)
    print(f"Wrote {display_path(summary_path_for(output_path))}", flush=True)
    return 0


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--input", default=DEFAULT_INPUT, help="sbom-resolution.json path")
    parser.add_argument("--output", default=DEFAULT_OUTPUT, help="full JSON report path")
    parser.add_argument("--cache-dir", default=DEFAULT_CACHE)
    parser.add_argument("--documents-dir", default=DEFAULT_DOCUMENTS)
    parser.add_argument("--only", action="append",
                        help="entry ID/name/substring; repeat or comma-separate. Exact ID/name wins over substring.")
    parser.add_argument("--limit", type=int, default=0,
                        help="process at most N new/pending artifacts this run (0 = all); reused --resume states do not count")
    parser.add_argument("--resume", action="store_true",
                        help="reuse successful matching per-artifact result states; failed artifacts are retried")
    parser.add_argument("--workers", type=int, default=2, help="concurrent downloads, default 2")
    parser.add_argument("--timeout", type=float, default=30.0)
    parser.add_argument("--retries", type=int, default=2, help="network retries after the first attempt")
    parser.add_argument("--max-artifact-bytes", type=int, default=MAX_ARTIFACT_BYTES)
    parser.add_argument("--max-document-bytes", type=int, default=MAX_DOCUMENT_BYTES)
    parser.add_argument("--max-metadata-bytes", type=int, default=MAX_METADATA_BYTES)
    parser.add_argument("--max-readme-bytes", type=int, default=MAX_README_BYTES)
    parser.add_argument("--max-members", type=int, default=MAX_MEMBERS)
    parser.add_argument("--max-documents", type=int, default=MAX_DOCUMENTS_PER_ARTIFACT)
    parser.add_argument("--max-document-total-bytes", type=int, default=MAX_DOCUMENT_TOTAL_BYTES)
    return parser


def main(argv: Optional[Sequence[str]] = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)
    if args.workers < 1 or args.workers > 8:
        parser.error("--workers must be between 1 and 8")
    if args.limit < 0:
        parser.error("--limit must be >= 0")
    try:
        return run(args)
    except (OSError, json.JSONDecodeError, UnicodeDecodeError, ValueError) as exc:
        print(f"error: {compact_error(exc)}", file=__import__("sys").stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
