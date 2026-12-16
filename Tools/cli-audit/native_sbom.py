#!/usr/bin/env python3
"""Build native dependency and distribution evidence for non-pip/npm CLIs.

This parser treats lockfiles and module metadata as data.  It never builds or
runs third-party code, never installs Homebrew formulae/casks, and never
executes remote install scripts.  ``go list -m all`` / ``go mod download -json
all`` are used only to obtain module graph and checksum metadata; Go builds,
tests, and package initialization are not run.

Important semantics:

* Cargo.lock is a locked package graph, but registry checksums recorded there
  are not proof that this audit downloaded or verified every crate archive.
* ``go.sum`` contains content checksums, not a selected build list.  Selected
  modules come from ``go list -m all`` for the pinned go.mod.  This is module
  MVS data, not a package-import closure or the final linked binary SBOM.
* uv.lock can contain development dependency groups and platform markers.  Its
  records are therefore not automatically a single-platform runtime closure.
* License metadata is a declaration candidate, not a legal conclusion.

The report deliberately does not mutate the catalog, external-provenance,
commercial-exclusions, Swift sources, or application resources.
"""

from __future__ import annotations

import argparse
import concurrent.futures
import datetime as dt
import hashlib
import html
import json
import os
import re
import subprocess
import sys
import tarfile
import tempfile
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
import zipfile
from pathlib import Path
from typing import Any, Dict, Iterable, List, Optional, Sequence, Tuple

try:
    import tomllib  # type: ignore
except ModuleNotFoundError:  # Python 3.9 in this environment.
    try:
        from pip._vendor import tomli as tomllib  # type: ignore
    except ImportError:  # pragma: no cover - reported as a runtime blocker.
        tomllib = None  # type: ignore


SCHEMA_VERSION = 1
ROOT = Path(__file__).resolve().parents[2]
DEFAULT_NATIVE_SOURCE = ROOT / "build/verification/sbom-remediation-native-source.json"
DEFAULT_MANIFEST_DIR = ROOT / "build/cli-sbom/remediation/native-manifests"
DEFAULT_ARCHIVE_DIR = ROOT / "build/verification/external-provenance-work/source-archives"
DEFAULT_OUTPUT = ROOT / "build/verification/native-sbom.json"
DEFAULT_SUMMARY = ROOT / "build/verification/native-sbom.summary.json"
DEFAULT_LICENSE_CACHE = ROOT / "build/cli-sbom/remediation/native-license-cache.json"
DEFAULT_CHANNEL_CACHE = ROOT / "build/cli-sbom/remediation/native-channel-evidence.json"

ENTRY_ORDER = [
    "public:1password-cli",
    "public:android-cli",
    "public:deployhq",
    "public:generate-veo-video",
    "public:jimeng",
    "public:obsidian-cli",
    "public:x-twitter-scraper",
    "registry-external:clibrowser",
]

NATIVE_DIR_NAMES = {
    "public:deployhq": "public_deployhq",
    "public:x-twitter-scraper": "public_x-twitter-scraper",
    "registry-external:clibrowser": "registry-external_clibrowser",
    "public:generate-veo-video": "public_generate-veo-video",
    "public:1password-cli": "public_1password-cli",
    "public:jimeng": "public_jimeng",
}

# The remediation source report may contain only Go/Cargo entries.  These
# values identify the exact source snapshot whose uv.lock was inspected; the
# archive member hashes are recorded independently in the report.
PINNED_SOURCE_SNAPSHOTS = {
    "public:generate-veo-video": {
        "repository": "https://github.com/charles-forsyth/generate-veo-video",
        "commit": "b5904c569adff4a9ae67990032988db56ec11b2c",
    },
}

USER_AGENT = "PinBar-native-cli-sbom-audit/1.0 (read-only metadata audit)"
MAX_DOCUMENT_BYTES = 4 * 1024 * 1024
MAX_INSTALLER_BYTES = 2 * 1024 * 1024
MAX_ARCHIVE_MEMBER_BYTES = 2 * 1024 * 1024
MAX_HTTP_BYTES = 16 * 1024 * 1024
SPDX_RE = re.compile(
    r"\b(?:AGPL-3\.0|GPL-3\.0|GPL-2\.0|LGPL-3\.0|Apache-2\.0|MIT|ISC|"
    r"BSD-2-Clause|BSD-3-Clause|MPL-2\.0)\b",
    re.I,
)
REQUIREMENT_NAME_RE = re.compile(r"^\s*([A-Za-z0-9][A-Za-z0-9._-]*)")
PSEUDO_VERSION_RE = re.compile(r"(?P<timestamp>\d{14})-(?P<commit>[0-9a-f]{12,40})(?:\+incompatible)?$")


def utc_now() -> str:
    epoch = os.environ.get("SOURCE_DATE_EPOCH")
    if epoch and epoch.isdigit():
        return dt.datetime.fromtimestamp(int(epoch), dt.timezone.utc).replace(microsecond=0).isoformat()
    return dt.datetime.now(dt.timezone.utc).replace(microsecond=0).isoformat()


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def sha256_file(path: Path) -> Optional[str]:
    try:
        digest = hashlib.sha256()
        with path.open("rb") as handle:
            for chunk in iter(lambda: handle.read(1024 * 1024), b""):
                digest.update(chunk)
        return digest.hexdigest()
    except OSError:
        return None


def display_path(path: Optional[Path]) -> Optional[str]:
    if path is None:
        return None
    try:
        return path.resolve().relative_to(ROOT).as_posix()
    except (OSError, ValueError):
        return str(path)


def file_evidence(path: Path, include_bytes: bool = True) -> Dict[str, Any]:
    result: Dict[str, Any] = {
        "path": display_path(path),
        "exists": path.is_file(),
        "sha256": sha256_file(path) if path.is_file() else None,
    }
    if include_bytes and path.is_file():
        try:
            result["bytes"] = path.stat().st_size
        except OSError:
            result["bytes"] = None
    return result


def read_json(path: Path) -> Any:
    return json.loads(path.read_text(encoding="utf-8"))


def write_json(path: Path, value: Any) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    temporary = path.with_name(path.name + ".tmp")
    temporary.write_text(json.dumps(value, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    temporary.replace(path)


def compact(value: Any, limit: int = 1200) -> Optional[str]:
    if value is None:
        return None
    text = str(value).strip()
    if not text:
        return None
    return text if len(text) <= limit else text[:limit] + "... [truncated]"


def normalize_text(value: str) -> str:
    value = re.sub(r"<[^>]+>", " ", value)
    value = html.unescape(value)
    return re.sub(r"\s+", " ", value).strip()


def detect_spdx(text: str) -> List[str]:
    found: List[str] = []
    for match in SPDX_RE.finditer(text or ""):
        candidate = match.group(0)
        canonical = {
            "apache-2.0": "Apache-2.0",
            "mit": "MIT",
            "isc": "ISC",
            "agpl-3.0": "AGPL-3.0",
            "gpl-3.0": "GPL-3.0",
            "gpl-2.0": "GPL-2.0",
            "lgpl-3.0": "LGPL-3.0",
            "bsd-2-clause": "BSD-2-Clause",
            "bsd-3-clause": "BSD-3-Clause",
            "mpl-2.0": "MPL-2.0",
        }.get(candidate.lower(), candidate)
        if canonical not in found:
            found.append(canonical)
    return found


def requirement_names(values: Iterable[str]) -> List[str]:
    names: List[str] = []
    for value in values:
        match = REQUIREMENT_NAME_RE.match(value)
        if match:
            name = re.sub(r"[-_.]+", "-", match.group(1)).lower()
            if name not in names:
                names.append(name)
    return names


def safe_archive_member_name(name: str) -> bool:
    # Reading only; this additionally avoids odd links/special files.
    return bool(name) and not name.startswith("/") and ".." not in Path(name).parts


def find_source_archive(entry_id: str, commit: Optional[str], archive_dir: Optional[Path] = None) -> Optional[Path]:
    if not commit:
        return None
    prefix = entry_id.replace(":", "__") + "--" + commit[:12]
    matches = sorted((archive_dir or DEFAULT_ARCHIVE_DIR).glob(prefix + "*.tar.gz"))
    return matches[0] if matches else None


def read_archive_text(archive: Path, suffixes: Sequence[str]) -> List[Dict[str, Any]]:
    """Read selected text members without extracting an untrusted archive."""
    found: List[Dict[str, Any]] = []
    try:
        with tarfile.open(archive, "r:gz") as bundle:
            for member in bundle.getmembers():
                if not member.isfile() or not safe_archive_member_name(member.name):
                    continue
                basename = Path(member.name).name
                if not any(basename == suffix or basename.lower().startswith(suffix.lower()) for suffix in suffixes):
                    continue
                if member.size > MAX_ARCHIVE_MEMBER_BYTES:
                    continue
                handle = bundle.extractfile(member)
                if handle is None:
                    continue
                data = handle.read(MAX_ARCHIVE_MEMBER_BYTES + 1)
                if len(data) > MAX_ARCHIVE_MEMBER_BYTES:
                    continue
                try:
                    text = data.decode("utf-8")
                except UnicodeDecodeError:
                    text = data.decode("utf-8", "replace")
                found.append({
                    "memberPath": member.name,
                    "sha256": sha256_bytes(data),
                    "bytes": len(data),
                    "text": text,
                })
    except (OSError, tarfile.TarError) as exc:
        return [{"error": f"{type(exc).__name__}: {exc}"}]
    return found


def source_root_evidence(entry_id: str, native_entry: Optional[Dict[str, Any]], archive_dir: Optional[Path] = None) -> Dict[str, Any]:
    snapshot = PINNED_SOURCE_SNAPSHOTS.get(entry_id, {})
    commit = ((native_entry or {}).get("commit")) or snapshot.get("commit")
    repository = ((native_entry or {}).get("repository")) or snapshot.get("repository")
    result: Dict[str, Any] = {
        "repository": repository,
        "commit": commit,
        "sourceReportFiles": (native_entry or {}).get("files", []),
        "archive": None,
        "licenseFiles": [],
        "readmeLicenseDeclaration": None,
    }
    archive = find_source_archive(entry_id, commit, archive_dir)
    if archive is None:
        return result
    result["archive"] = file_evidence(archive)
    members = read_archive_text(
        archive,
        ("LICENSE", "LICENCE", "COPYING", "NOTICE", "README.md", "README"),
    )
    for member in members:
        if "error" in member:
            result.setdefault("errors", []).append(member["error"])
            continue
        basename = Path(member["memberPath"]).name.lower()
        text = member.pop("text")
        if basename.startswith(("license", "licence", "copying", "notice")):
            member["spdxCandidates"] = detect_spdx(text[:200000])
            member["excerpt"] = compact(normalize_text(text), 900)
            result["licenseFiles"].append(member)
        elif basename.startswith("readme"):
            match = re.search(
                r"(?ims)^\s*#{1,6}\s*(?:license|licence)\s*$([\s\S]*?)(?=^\s*#{1,6}\s+\S|\Z)",
                text,
            )
            if match:
                result["readmeLicenseDeclaration"] = {
                    "memberPath": member["memberPath"],
                    "readmeSHA256": member["sha256"],
                    "section": compact(normalize_text(match.group(1)), 1600),
                    "spdxCandidates": detect_spdx(match.group(1)),
                    "interpretation": "README declaration only; it is not the complete license text",
                }
    return result


class LicenseMetadata:
    """Small persistent cache for public registry license declarations."""

    def __init__(self, cache_path: Path, online: bool):
        self.cache_path = cache_path
        self.online = online
        try:
            document = read_json(cache_path)
            self.cache = document.get("entries", {}) if isinstance(document, dict) else {}
        except (OSError, ValueError):
            self.cache = {}
        self.dirty = False
        self.lock = threading.Lock()

    @staticmethod
    def key(system: str, name: str, version: str) -> str:
        return f"{system}:{name}@{version}"

    def save(self) -> None:
        if not self.dirty:
            return
        write_json(self.cache_path, {
            "schemaVersion": 1,
            "description": "Public registry license/checksum metadata cache; declarations are not legal conclusions.",
            "entries": self.cache,
        })

    def fetch_one(self, system: str, name: str, version: str) -> Dict[str, Any]:
        key = self.key(system, name, version)
        with self.lock:
            if key in self.cache:
                return self.cache[key]
        if not self.online:
            return {"status": "not-fetched-offline", "declared": [], "evidenceURL": None}
        try:
            if system == "cargo":
                url = f"https://crates.io/api/v1/crates/{urllib.parse.quote(name, safe='')}/{urllib.parse.quote(version, safe='')}"
                payload = fetch_json(url)
                version_doc = payload.get("version", {})
                result = {
                    "status": "ok",
                    "kind": "cargo-registry-version-metadata",
                    "declared": [version_doc["license"]] if version_doc.get("license") else [],
                    "checksum": version_doc.get("checksum"),
                    "repository": version_doc.get("repository"),
                    "yanked": version_doc.get("yanked"),
                    "evidenceURL": url,
                    "retrievedAt": utc_now(),
                }
            else:
                deps_system = {"go": "GO", "pypi": "PYPI"}[system]
                encoded_name = urllib.parse.quote(name, safe="")
                encoded_version = urllib.parse.quote(version, safe="")
                url = f"https://api.deps.dev/v3/systems/{deps_system}/packages/{encoded_name}/versions/{encoded_version}"
                payload = fetch_json(url)
                links = payload.get("links") or []
                result = {
                    "status": "ok",
                    "kind": "deps-dev-version-metadata",
                    "declared": payload.get("licenses") or [],
                    "sourceRepositories": [x.get("url") for x in links if x.get("label") == "SOURCE_REPO"],
                    "evidenceURL": url,
                    "retrievedAt": utc_now(),
                }
            with self.lock:
                self.cache[key] = result
                self.dirty = True
            return result
        except Exception as exc:  # Network failures become package-level evidence gaps.
            return {
                "status": "fetch-failed",
                "declared": [],
                "evidenceURL": None,
                "error": compact(f"{type(exc).__name__}: {exc}", 500),
            }

    def resolve_many(self, jobs: Sequence[Tuple[str, str, str]]) -> None:
        unique = sorted(set(jobs))
        missing = [job for job in unique if self.key(*job) not in self.cache]
        if not missing:
            return
        # Modest concurrency avoids turning a complete graph into hundreds of
        # sequential requests while preserving bounded resource use.
        with concurrent.futures.ThreadPoolExecutor(max_workers=6) as pool:
            futures = {pool.submit(self.fetch_one, *job): job for job in missing}
            for future in concurrent.futures.as_completed(futures):
                try:
                    future.result()
                except Exception:
                    pass
        self.save()


def fetch_bytes(url: str, timeout: float = 35.0, max_bytes: int = MAX_HTTP_BYTES) -> Tuple[bytes, str]:
    request = urllib.request.Request(url, headers={
        "User-Agent": USER_AGENT,
        "Accept": "application/json, text/plain, text/markdown, */*",
    })
    last_error: Optional[BaseException] = None
    for attempt in range(2):
        try:
            with urllib.request.urlopen(request, timeout=timeout) as response:
                final_url = response.geturl()
                data = response.read(max_bytes + 1)
                if len(data) > max_bytes:
                    raise ValueError(f"response exceeds {max_bytes} bytes")
                return data, final_url
        except urllib.error.HTTPError as exc:
            last_error = exc
            if exc.code not in {408, 425, 429, 500, 502, 503, 504}:
                break
        except (urllib.error.URLError, TimeoutError, OSError, ValueError) as exc:
            last_error = exc
        if attempt == 0:
            time.sleep(0.6)
    raise RuntimeError(compact(f"{type(last_error).__name__}: {last_error}", 500))


def fetch_json(url: str) -> Any:
    data, _ = fetch_bytes(url, max_bytes=MAX_HTTP_BYTES)
    return json.loads(data.decode("utf-8"))


def package_record(
    ecosystem: str,
    name: str,
    version: str,
    relationship: str,
    lock_path: Optional[str],
    lock_sha256: Optional[str],
    source: Any,
    direct: Optional[bool] = None,
) -> Dict[str, Any]:
    return {
        "id": f"{ecosystem}:{name}@{version}",
        "ecosystem": ecosystem,
        "name": name,
        "version": version,
        "relationship": relationship,
        "direct": direct,
        "source": source,
        "lockPath": lock_path,
        "lockSHA256": lock_sha256,
        "licenseDeclaration": None,
        "licenseEvidence": [],
        "licenseTextCandidates": [],
        "licenseStatus": "not-resolved",
    }


def apply_license_metadata(record: Dict[str, Any], metadata: LicenseMetadata) -> None:
    if record["relationship"] == "root":
        return
    ecosystem = record["ecosystem"]
    system = {"cargo": "cargo", "go": "go", "pypi": "pypi"}.get(ecosystem)
    if not system:
        return
    with metadata.lock:
        result = metadata.cache.get(metadata.key(system, record["name"], record["version"]))
    if result is None:
        result = {"status": "metadata-not-cached", "declared": [], "evidenceURL": None}
    declared = result.get("declared") or []
    record["licenseDeclaration"] = declared
    record["licenseStatus"] = (
        "registry-declaration-only-not-legal-review" if declared else
        "no-registry-declaration-or-fetch-unavailable"
    )
    record["licenseEvidence"].append({
        "kind": result.get("kind", "registry-metadata"),
        "status": result.get("status"),
        "url": result.get("evidenceURL"),
        "retrievedAt": result.get("retrievedAt"),
        "error": result.get("error"),
    })
    if ecosystem == "cargo" and result.get("checksum"):
        source = record.get("source") or {}
        if isinstance(source, dict):
            source["registrySHA256"] = result["checksum"]
            source["checksumMatchesRegistryMetadata"] = (
                source.get("checksum") == result["checksum"]
            )
            source["artifactBytesDownloadedAndVerified"] = False


def parse_cargo(
    entry: Dict[str, Any],
    manifest_dir: Path,
    metadata: LicenseMetadata,
) -> None:
    directory = manifest_dir / NATIVE_DIR_NAMES[entry["id"]]
    lock_path = directory / "Cargo.lock"
    manifest_path = directory / "Cargo.toml"
    lock_evidence = file_evidence(lock_path)
    manifest_evidence = file_evidence(manifest_path)
    entry["manifests"].extend([
        {"kind": "cargo-lock", **lock_evidence},
        {"kind": "cargo-manifest", **manifest_evidence},
    ])
    registered_files = {
        Path(str(item.get("path", ""))).name: item
        for item in entry.get("sourceReportFiles", []) if isinstance(item, dict)
    }
    for index, (basename, actual) in enumerate((("Cargo.lock", lock_evidence["sha256"]), ("Cargo.toml", manifest_evidence["sha256"]))):
        expected = (registered_files.get(basename) or {}).get("sha256")
        entry["manifests"][index]["registeredSHA256"] = expected
        entry["manifests"][index]["matchesNativeSourceRegistration"] = actual == expected if expected else None
        if expected and actual != expected:
            entry["blockers"].append({
                "code": "cargo-manifest-hash-differs-from-native-source-registration",
                "message": f"{basename}: actual {actual}, registered {expected}",
            })
            return
    if tomllib is None:
        entry["blockers"].append({"code": "toml-parser-unavailable", "message": "Cargo.lock was not parsed"})
        return
    try:
        lock_doc = tomllib.loads(lock_path.read_text(encoding="utf-8"))
        manifest_doc = tomllib.loads(manifest_path.read_text(encoding="utf-8"))
    except (OSError, ValueError) as exc:
        entry["blockers"].append({"code": "cargo-lock-parse-error", "message": str(exc)})
        return
    direct_scopes: Dict[str, List[str]] = {}
    for section, value in manifest_doc.items():
        if section in {"dependencies", "dev-dependencies", "build-dependencies"} and isinstance(value, dict):
            for name in value:
                direct_scopes.setdefault(name, []).append(section)
        if section.startswith("target.") and isinstance(value, dict):
            for target_doc in value.values():
                if isinstance(target_doc, dict):
                    for dependency_section in ("dependencies", "dev-dependencies", "build-dependencies"):
                        for name in target_doc.get(dependency_section, {}) or {}:
                            direct_scopes.setdefault(name, []).append(f"{section}.{dependency_section}")
    packages = lock_doc.get("package", [])
    metadata.resolve_many([
        ("cargo", str(pkg.get("name")), str(pkg.get("version")))
        for pkg in packages if pkg.get("source") and str(pkg.get("source", "")).startswith("registry+")
    ])
    registry_count = 0
    checksum_count = 0
    invalid_checksums: List[str] = []
    for pkg in packages:
        name = str(pkg.get("name"))
        version = str(pkg.get("version"))
        source_text = pkg.get("source")
        is_root = source_text is None and name == (manifest_doc.get("package") or {}).get("name")
        is_direct = name in direct_scopes
        relationship = "root" if is_root else ("direct-locked-dependency" if is_direct else "locked-dependency")
        source: Dict[str, Any] = {"kind": "local-package" if is_root else "unknown"}
        if source_text:
            source["kind"] = "cargo-source"
            source["locator"] = source_text
            if source_text.startswith("registry+"):
                registry_count += 1
                source["kind"] = "registry"
                source["registry"] = source_text[len("registry+"):]
            elif source_text.startswith("git+"):
                source["kind"] = "git"
        checksum = pkg.get("checksum")
        if checksum:
            checksum_count += 1
            source["checksum"] = checksum
            valid_format = bool(re.fullmatch(r"[0-9a-f]{64}", str(checksum)))
            source["checksumFormatValid"] = valid_format
            if not valid_format:
                invalid_checksums.append(f"{name}@{version}")
        record = package_record(
            "cargo", name, version, relationship,
            display_path(lock_path), lock_evidence["sha256"], source, is_direct,
        )
        record["directScopes"] = sorted(set(direct_scopes.get(name, []))) or None
        if is_root:
            root_license = entry.get("rootSource", {}).get("readmeLicenseDeclaration")
            record["licenseDeclaration"] = (root_license or {}).get("section")
            record["licenseStatus"] = "see-root-source-license-evidence"
            record["licenseEvidence"] = [{"kind": "pinned-source-archive", "path": entry.get("rootSource", {}).get("archive", {}).get("path")}]
        else:
            apply_license_metadata(record, metadata)
        entry["packages"].append(record)
    entry["nativeSummary"]["cargo"] = {
        "lockVersion": lock_doc.get("version"),
        "lockedPackageCount": len(packages),
        "registryPackageCount": registry_count,
        "checksumCount": checksum_count,
        "invalidChecksumNames": invalid_checksums,
        "directManifestDependencyNameCount": len(direct_scopes),
        "interpretation": "Cargo.lock locked graph, including dev/build/target dependencies represented by the lockfile; not a per-target runtime closure.",
    }
    if invalid_checksums:
        entry["blockers"].append({"code": "cargo-checksum-format-invalid", "message": ", ".join(invalid_checksums)})
    entry["blockers"].append({
        "code": "cargo-checksums-not-archive-verified",
        "message": "Lock checksums and optional crates.io metadata were checked; crate archives were not downloaded/hashed and build scripts were not run.",
    })


def parse_go_mod(text: str) -> Tuple[List[Dict[str, Any]], Dict[str, Any]]:
    requires: List[Dict[str, Any]] = []
    module = None
    go_version = None
    toolchain = None
    replace_count = 0
    exclude_count = 0
    in_require = False
    for raw_line in text.splitlines():
        line = raw_line.strip()
        if not line or line.startswith("//"):
            continue
        if line.startswith("module "):
            module = line.split(None, 1)[1].strip()
        elif line.startswith("go "):
            go_version = line.split(None, 1)[1].strip()
        elif line.startswith("toolchain "):
            toolchain = line.split(None, 1)[1].strip()
        elif line.startswith("replace "):
            replace_count += 1
        elif line.startswith("exclude "):
            exclude_count += 1
        if line == "require (":
            in_require = True
            continue
        if in_require and line == ")":
            in_require = False
            continue
        requirement_line = None
        if in_require:
            requirement_line = line
        elif line.startswith("require "):
            requirement_line = line[len("require "):].strip()
        if requirement_line:
            match = re.match(r"(\S+)\s+(v\S+)(?:\s*//\s*(.*))?$", requirement_line)
            if match:
                comment = match.group(3) or ""
                requires.append({
                    "name": match.group(1),
                    "version": match.group(2),
                    "indirect": "indirect" in comment,
                    "comment": comment or None,
                })
    return requires, {
        "module": module,
        "goVersion": go_version,
        "toolchain": toolchain,
        "replaceCount": replace_count,
        "excludeCount": exclude_count,
    }


def parse_go_sum(text: str) -> Dict[Tuple[str, str], Dict[str, Any]]:
    result: Dict[Tuple[str, str], Dict[str, Any]] = {}
    for line in text.splitlines():
        parts = line.split()
        if len(parts) != 3 or not parts[2].startswith("h1:"):
            continue
        module, version_field, checksum = parts
        is_mod = version_field.endswith("/go.mod")
        version = version_field[:-len("/go.mod")] if is_mod else version_field
        item = result.setdefault((module, version), {"moduleSum": None, "goModSum": None})
        item["goModSum" if is_mod else "moduleSum"] = checksum
    return result


def decode_json_stream(text: str) -> List[Dict[str, Any]]:
    decoder = json.JSONDecoder()
    values: List[Dict[str, Any]] = []
    index = 0
    while index < len(text):
        while index < len(text) and text[index].isspace():
            index += 1
        if index >= len(text):
            break
        value, end = decoder.raw_decode(text, index)
        if isinstance(value, dict):
            values.append(value)
        index = end
    return values


def run_go_json(directory: Path, arguments: Sequence[str], timeout: int) -> Tuple[List[Dict[str, Any]], Dict[str, Any]]:
    env = dict(os.environ)
    env.update({
        "GOWORK": "off",
        # The caller passes a disposable directory containing only copies of
        # go.mod/go.sum.  -mod=mod permits Go to complete that temporary sum
        # file without ever changing the preserved pinned manifests.
        "GOFLAGS": "-mod=mod",
        "GOTOOLCHAIN": "local",
    })
    if os.environ.get("NATIVE_GO_PROXY"):
        env["GOPROXY"] = os.environ["NATIVE_GO_PROXY"]
    command = ["go", "-C", str(directory), *arguments]
    started = time.monotonic()
    try:
        completed = subprocess.run(
            command, capture_output=True, text=True, timeout=timeout, env=env, check=False,
        )
        result = {
            "command": ["go", "-C", "<manifest-dir>", *arguments],
            "exitCode": completed.returncode,
            "durationSeconds": round(time.monotonic() - started, 3),
            "stderr": compact(completed.stderr, 2000),
            "goWork": "off",
            "goFlags": "-mod=mod on disposable manifest copies",
            "goToolchain": "local",
            "executionBoundary": "module metadata/download only; no build, test, or run",
        }
        return decode_json_stream(completed.stdout), result
    except (OSError, subprocess.TimeoutExpired) as exc:
        return [], {
            "command": ["go", "-C", "<manifest-dir>", *arguments],
            "exitCode": None,
            "error": compact(f"{type(exc).__name__}: {exc}", 1000),
            "executionBoundary": "module metadata/download only; no build, test, or run",
        }


def parse_go_build_info_text(text: str) -> Tuple[Optional[Dict[str, Any]], List[Dict[str, Any]], Dict[str, str]]:
    """Parse ``go version -m`` output; this never executes the inspected binary."""
    root: Optional[Dict[str, Any]] = None
    dependencies: List[Dict[str, Any]] = []
    settings: Dict[str, str] = {}
    for raw_line in text.splitlines():
        line = raw_line.strip()
        parts = line.split("\t")
        if len(parts) < 2:
            continue
        kind = parts[0]
        if kind == "path":
            settings["binaryPath"] = parts[1]
        elif kind == "mod" and len(parts) >= 3:
            root = {
                "path": parts[1], "version": parts[2],
                "sum": parts[3] if len(parts) > 3 and parts[3] else None,
            }
        elif kind == "dep" and len(parts) >= 3:
            dependencies.append({
                "path": parts[1], "version": parts[2],
                "sum": parts[3] if len(parts) > 3 and parts[3] else None,
                "relationship": "embedded-go-build-info-module",
            })
        elif kind == "build":
            if len(parts) >= 3:
                settings[parts[1]] = parts[2]
            elif len(parts) == 2 and "=" in parts[1]:
                key, value = parts[1].split("=", 1)
                settings[key] = value
    return root, dependencies, settings


def existing_binary_build_info(
    entry: Dict[str, Any],
    manifest_dir: Path,
    binary_name: str,
    build_info_name: str,
) -> None:
    legacy_directory = ROOT / "build/verification/external-provenance-work/binary-artifacts"
    preserved_directory = manifest_dir / NATIVE_DIR_NAMES[entry["id"]]
    binary_path = legacy_directory / binary_name
    info_path = preserved_directory / build_info_name
    if not info_path.is_file():
        info_path = legacy_directory / build_info_name
    evidence: Dict[str, Any] = {
        "binary": {
            **file_evidence(binary_path),
            "note": "binary may have been cleaned from the shared provenance work directory; a missing current file is not evidence that its earlier hash was rechecked",
        },
        "buildInfoText": file_evidence(info_path),
        "method": "preserved go version -m output parsed as text; binary was not executed by this script",
        "limitations": [
            "embedded module/build settings are not a complete package-import, CGO, asset, or linked-binary SBOM",
            "absence of h1 sums in build info does not prove absence of source or license obligations",
            "private module paths could not be resolved and were not fetched",
        ],
    }
    text: Optional[str] = None
    if info_path.is_file():
        try:
            text = info_path.read_text(encoding="utf-8", errors="replace")
        except OSError:
            text = None
    elif binary_path.is_file():
        try:
            completed = subprocess.run(
                ["go", "version", "-m", str(binary_path)],
                capture_output=True, text=True, timeout=45, check=False,
            )
            evidence["goVersionMExitCode"] = completed.returncode
            if completed.returncode == 0:
                text = completed.stdout
            else:
                evidence["error"] = compact(completed.stderr, 800)
        except (OSError, subprocess.TimeoutExpired) as exc:
            evidence["error"] = compact(f"{type(exc).__name__}: {exc}", 800)
    if text:
        root, dependencies, settings = parse_go_build_info_text(text)
        evidence["mainModule"] = root
        evidence["buildSettings"] = settings
        evidence["moduleCount"] = len(dependencies)
        evidence["moduleSumCount"] = sum(bool(x["sum"]) for x in dependencies)
        evidence["pseudoVersionCommitCount"] = sum(
            bool(PSEUDO_VERSION_RE.search(x["version"])) for x in dependencies
        )
        info_path_for_record = display_path(info_path) if info_path.exists() else None
        binary_sha256 = evidence["binary"].get("sha256")
        if root:
            record = package_record(
                "go-build-info", root["path"], root["version"], "embedded-main-module",
                info_path_for_record, evidence["buildInfoText"].get("sha256"),
                {
                    "kind": "go-version-m-main-module",
                    "binarySHA256": binary_sha256,
                    "vcsRevision": settings.get("vcs.revision"),
                    "vcsModified": settings.get("vcs.modified"),
                    "goVersion": next((line.split(":", 1)[-1].strip() for line in text.splitlines() if ": go1." in line), None),
                }, True,
            )
            record["licenseStatus"] = "not-resolved-from-embedded-build-info"
            entry["packages"].append(record)
        for dependency in dependencies:
            record = package_record(
                "go-build-info", dependency["path"], dependency["version"], dependency["relationship"],
                info_path_for_record, evidence["buildInfoText"].get("sha256"),
                {
                    "kind": "go-version-m-dep",
                    "moduleSum": dependency["sum"],
                    "binarySHA256": binary_sha256,
                    "privateOrUnresolvedRegistry": ".byted.org/" in dependency["path"] or dependency["path"].startswith("go.1password.io/"),
                }, None,
            )
            record["licenseStatus"] = "not-fetched-binary-build-info-only"
            entry["packages"].append(record)
    entry["channelMetadata"]["embeddedBuildInfo"] = evidence


def module_license_candidates(module_doc: Dict[str, Any]) -> List[Dict[str, Any]]:
    directory = module_doc.get("Dir")
    if not directory or not Path(directory).is_dir():
        return []
    candidates = []
    try:
        names = sorted(os.listdir(directory))
    except OSError:
        return []
    for name in names:
        if not name.lower().startswith(("license", "licence", "copying", "notice")):
            continue
        path = Path(directory) / name
        if not path.is_file():
            continue
        evidence: Dict[str, Any] = {
            "kind": "downloaded-module-license-file-name-and-hash",
            "moduleCacheRelativePath": f"{module_doc.get('Path')}@{module_doc.get('Version')}/{name}",
            "sha256": sha256_file(path),
        }
        try:
            if path.stat().st_size <= MAX_ARCHIVE_MEMBER_BYTES:
                text = path.read_text(encoding="utf-8", errors="replace")
                evidence["spdxCandidates"] = detect_spdx(text[:200000])
                evidence["excerpt"] = compact(normalize_text(text), 600)
        except OSError:
            pass
        candidates.append(evidence)
    return candidates


def parse_go(
    entry: Dict[str, Any],
    manifest_dir: Path,
    metadata: LicenseMetadata,
    resolve: bool,
    verify_download: bool,
) -> None:
    directory = manifest_dir / NATIVE_DIR_NAMES[entry["id"]]
    mod_path = directory / "go.mod"
    sum_path = directory / "go.sum"
    mod_evidence = file_evidence(mod_path)
    sum_evidence = file_evidence(sum_path)
    entry["manifests"].extend([
        {"kind": "go-mod", **mod_evidence},
        {"kind": "go-sum", **sum_evidence},
    ])
    try:
        mod_text = mod_path.read_text(encoding="utf-8")
        sum_text = sum_path.read_text(encoding="utf-8")
    except OSError as exc:
        entry["blockers"].append({"code": "go-manifest-unreadable", "message": str(exc)})
        return
    registered_files = {
        Path(str(item.get("path", ""))).name: item
        for item in entry.get("sourceReportFiles", []) if isinstance(item, dict)
    }
    for basename, actual_hash in (("go.mod", mod_evidence["sha256"]), ("go.sum", sum_evidence["sha256"])):
        registered = registered_files.get(basename) or {}
        expected_hash = registered.get("sha256")
        entry["manifests"][0 if basename == "go.mod" else 1]["registeredSHA256"] = expected_hash
        entry["manifests"][0 if basename == "go.mod" else 1]["matchesNativeSourceRegistration"] = (
            actual_hash == expected_hash if expected_hash else None
        )
        if expected_hash and actual_hash != expected_hash:
            entry["blockers"].append({
                "code": "go-manifest-hash-differs-from-native-source-registration",
                "message": f"{basename}: actual {actual_hash}, registered {expected_hash}; refusing to attribute this file to the pinned commit",
            })
            return
    requires, mod_meta = parse_go_mod(mod_text)
    go_sums = parse_go_sum(sum_text)
    entry["nativeSummary"]["goMod"] = {
        **mod_meta,
        "directRequireCount": sum(not x["indirect"] for x in requires),
        "indirectRequireCount": sum(x["indirect"] for x in requires),
        "goSumModuleVersionCount": len(go_sums),
        "goSumLineCount": len([x for x in sum_text.splitlines() if x.strip()]),
        "interpretation": "go.mod require directives and go.sum checksums are not themselves a selected MVS build list.",
    }
    selected: Dict[Tuple[str, str], Dict[str, Any]] = {}
    list_run: Optional[Dict[str, Any]] = None
    download_by_path: Dict[str, Dict[str, Any]] = {}
    download_run: Optional[Dict[str, Any]] = None
    if resolve:
        with tempfile.TemporaryDirectory(prefix="pinbar-native-go-") as temporary:
            workdir = Path(temporary)
            # Go may add missing go.sum entries even in -mod=readonly mode.
            # Run it only on disposable copies; the pinned evidence is immutable.
            (workdir / "go.mod").write_bytes(mod_path.read_bytes())
            (workdir / "go.sum").write_bytes(sum_path.read_bytes())
            modules, list_run = run_go_json(workdir, ["list", "-m", "-json", "all"], 300)
            for module in modules:
                if module.get("Path") and module.get("Version"):
                    selected[(module["Path"], module["Version"])] = module
            if list_run.get("exitCode") != 0 or not modules:
                entry["blockers"].append({
                    "code": "go-selected-build-list-resolution-incomplete",
                    "message": list_run.get("stderr") or list_run.get("error") or "go list returned no modules",
                })
            if verify_download:
                downloads, download_run = run_go_json(workdir, ["mod", "download", "-json", "all"], 420)
                for module in downloads:
                    if module.get("Path"):
                        download_by_path[module["Path"]] = module
                if download_run.get("exitCode") != 0 or any(x.get("Error") for x in downloads):
                    entry["blockers"].append({
                        "code": "go-module-download-verification-incomplete",
                        "message": download_run.get("stderr") or "one or more go module downloads failed",
                    })
            list_run["temporaryManifestCopy"] = True
            if download_run:
                download_run["temporaryManifestCopy"] = True
        for kind, path, expected in (("go.mod", mod_path, mod_evidence["sha256"]), ("go.sum", sum_path, sum_evidence["sha256"])):
            actual = sha256_file(path)
            if actual != expected:
                entry["blockers"].append({
                    "code": "pinned-go-manifest-changed-during-resolution",
                    "message": f"{kind}: before {expected}, after {actual}",
                })
            entry["manifests"][0 if kind == "go.mod" else 1]["sha256AfterGoCommands"] = actual
    entry["goResolution"] = {
        "selectedBuildListStatus": "go-list-m-all" if selected else "static-require-only-not-mvs",
        "listRun": list_run,
        "downloadRun": download_run,
        "selectedModuleCountIncludingMain": len(selected) + (1 if mod_meta.get("module") else 0),
        "interpretation": (
            "Selected modules returned by go list -m all for the pinned modfile. "
            "This is not a package-import closure or final linked-binary dependency list."
            if selected else
            "Static go.mod require records only; transitive MVS selections and versions are unresolved."
        ),
    }

    root_version = entry.get("catalogVersion")
    root_record = package_record(
        "go", mod_meta.get("module") or entry["name"], root_version or "unknown", "root",
        display_path(mod_path), mod_evidence["sha256"],
        {"kind": "main-module", "commit": entry.get("commit"), "versionBasis": "pinned source tag; Main module has no go.mod version"},
        True,
    )
    root_license_files = entry.get("rootSource", {}).get("licenseFiles") or []
    readme_decl = entry.get("rootSource", {}).get("readmeLicenseDeclaration")
    if root_license_files:
        declarations = sorted({spdx for f in root_license_files for spdx in f.get("spdxCandidates", [])})
        root_record["licenseDeclaration"] = declarations
        root_record["licenseStatus"] = "pinned-source-license-text-candidate"
        root_record["licenseEvidence"] = [{
            "kind": "pinned-source-archive-license-file",
            "memberPaths": [x.get("memberPath") for x in root_license_files],
        }]
    elif readme_decl:
        root_record["licenseDeclaration"] = readme_decl.get("section")
        root_record["licenseStatus"] = "readme-declaration-only-full-text-missing-at-pinned-commit"
        root_record["licenseEvidence"] = [{"kind": "pinned-source-readme", "path": readme_decl.get("memberPath")}]
    else:
        root_record["licenseStatus"] = "missing-at-pinned-commit"
    entry["packages"].append(root_record)

    # When MVS is unavailable, retain every explicit require as a non-MVS
    # record.  They are clearly distinguished from selected modules.
    original_sum_missing: List[str] = []
    if not selected:
        metadata.resolve_many([("go", x["name"], x["version"]) for x in requires])
        for req in requires:
            key = (req["name"], req["version"])
            sums = go_sums.get(key, {})
            record = package_record(
                "go", req["name"], req["version"],
                "declared-indirect-require-not-mvs" if req["indirect"] else "declared-direct-require-not-mvs",
                display_path(mod_path), mod_evidence["sha256"],
                {"kind": "go-mod-require", **sums}, not req["indirect"],
            )
            apply_license_metadata(record, metadata)
            entry["packages"].append(record)
    else:
        direct_names = {x["name"] for x in requires if not x["indirect"]}
        indirect_names = {x["name"] for x in requires if x["indirect"]}
        metadata.resolve_many([("go", name, version) for name, version in selected])
        checksum_mismatches: List[str] = []
        original_sum_missing: List[str] = []
        for (name, version), module in sorted(selected.items(), key=lambda x: (x[0][0].lower(), x[0][1])):
            pseudo = PSEUDO_VERSION_RE.search(version)
            sums = go_sums.get((name, version), {})
            download = download_by_path.get(name, {})
            relationship = (
                "direct-required-selected-module" if name in direct_names else
                "indirect-required-selected-module" if name in indirect_names else
                "transitive-selected-module"
            )
            record = package_record(
                "go", name, version, relationship,
                display_path(mod_path), mod_evidence["sha256"],
                {
                    "kind": "go-selected-module",
                    "pseudoVersionCommit": pseudo.group("commit") if pseudo else None,
                    "pseudoVersionTimestamp": pseudo.group("timestamp") if pseudo else None,
                    "goSumModuleHash": sums.get("moduleSum"),
                    "goSumGoModHash": sums.get("goModSum"),
                    "goListSum": module.get("Sum"),
                    "goListGoModSum": module.get("GoModSum"),
                    "downloadVerified": bool(download and download.get("Zip") and not download.get("Error")),
                    "downloadSumMatchesGoSum": (
                        download.get("Sum") == sums.get("moduleSum")
                        if download.get("Sum") and sums.get("moduleSum") else None
                    ),
                    "downloadGoModSumMatchesGoSum": (
                        download.get("GoModSum") == sums.get("goModSum")
                        if download.get("GoModSum") and sums.get("goModSum") else None
                    ),
                    "downloadSum": download.get("Sum"),
                    "downloadGoModSum": download.get("GoModSum"),
                    "replace": module.get("Replace"),
                },
                name in direct_names,
            )
            record["checksumFile"] = {"path": display_path(sum_path), "sha256": sum_evidence["sha256"]}
            record["licenseTextCandidates"] = module_license_candidates(download or module)
            apply_license_metadata(record, metadata)
            source = record["source"]
            if source.get("downloadSumMatchesGoSum") is False or source.get("downloadGoModSumMatchesGoSum") is False:
                checksum_mismatches.append(f"{name}@{version}")
            if download.get("Sum") and not sums.get("moduleSum"):
                original_sum_missing.append(f"{name}@{version}:module")
            if download.get("GoModSum") and not sums.get("goModSum"):
                original_sum_missing.append(f"{name}@{version}:go.mod")
            entry["packages"].append(record)
        if checksum_mismatches:
            entry["blockers"].append({
                "code": "go-download-checksum-mismatch",
                "message": "; ".join(checksum_mismatches),
            })
        if original_sum_missing:
            entry["blockers"].append({
                "code": "go-original-sum-incomplete-for-selected-mvs",
                "message": f"{len(original_sum_missing)} selected module/mod hash(es) absent from the preserved original go.sum; downloads were verified using a disposable completed sum file, not the original lockfile. See nativeSummary.goResolution.originalGoSumMissingHashes.",
            })

    selected_keys = set(selected)
    checksum_only: List[Dict[str, Any]] = []
    for (name, version), sums in sorted(go_sums.items()):
        if (name, version) in selected_keys:
            continue
        # go.sum commonly retains older go.mod hashes.  Keep them as checksum
        # evidence, never as selected dependencies.
        checksum_only.append({
            "name": name,
            "version": version,
            "relationship": "go-sum-only-not-in-selected-mvs-list",
            **sums,
        })
    entry["goSumOnlyRecords"] = checksum_only
    entry["nativeSummary"].setdefault("goResolution", {}).update({
        "selectedNonMainModuleCount": len(selected),
        "downloadedAndVerifiedModuleCount": sum(
            bool(x.get("Zip")) and not x.get("Error") for x in download_by_path.values()
        ),
        "goSumOnlyModuleVersionCount": len(checksum_only),
        "originalGoSumMissingHashCount": len(original_sum_missing),
        "originalGoSumMissingHashes": original_sum_missing,
        "downloadModuleHashMatchesOriginalGoSumCount": sum(
            x["source"].get("downloadSumMatchesGoSum") is True for x in entry["packages"] if x["ecosystem"] == "go"
        ),
        "downloadGoModHashMatchesOriginalGoSumCount": sum(
            x["source"].get("downloadGoModSumMatchesGoSum") is True for x in entry["packages"] if x["ecosystem"] == "go"
        ),
        "pseudoVersionCommitCount": sum(
            bool(PSEUDO_VERSION_RE.search(version)) for name, version in selected
        ),
    })


def parse_uv(
    entry: Dict[str, Any],
    manifest_dir: Path,
    archive_dir: Path,
    metadata: LicenseMetadata,
) -> None:
    commit = entry.get("commit")
    directory = manifest_dir / NATIVE_DIR_NAMES[entry["id"]]
    local_lock = directory / "uv.lock"
    local_project = directory / "pyproject.toml"
    archive = find_source_archive(entry["id"], commit, archive_dir)
    archive_evidence = file_evidence(archive) if archive else {"path": None, "exists": False, "sha256": None}
    lock_member: Optional[Dict[str, Any]] = None
    project_member: Optional[Dict[str, Any]] = None
    lock_origin = "native-manifest-copy"
    if local_lock.is_file() and local_project.is_file():
        lock_bytes = local_lock.read_bytes()
        project_bytes = local_project.read_bytes()
        lock_member = {
            "memberPath": "uv.lock", "sha256": sha256_bytes(lock_bytes),
            "bytes": len(lock_bytes), "text": lock_bytes.decode("utf-8"),
        }
        project_member = {
            "memberPath": "pyproject.toml", "sha256": sha256_bytes(project_bytes),
            "bytes": len(project_bytes), "text": project_bytes.decode("utf-8"),
        }
        # If the original pinned archive remains available, prove that the
        # preserved copies are byte-identical to its members.
        if archive is not None:
            archived = read_archive_text(archive, ("uv.lock", "pyproject.toml"))
            archived_lock = next((x for x in archived if x["memberPath"].endswith("/uv.lock")), None)
            archived_project = next((x for x in archived if x["memberPath"].endswith("/pyproject.toml")), None)
            lock_member["matchesPinnedArchiveMember"] = bool(
                archived_lock and archived_lock.get("sha256") == lock_member["sha256"]
            )
            project_member["matchesPinnedArchiveMember"] = bool(
                archived_project and archived_project.get("sha256") == project_member["sha256"]
            )
    elif archive is not None:
        lock_origin = "source-archive"
        members = read_archive_text(archive, ("uv.lock", "pyproject.toml"))
        lock_member = next((x for x in members if x["memberPath"].endswith("/uv.lock") or x["memberPath"] == "uv.lock"), None)
        project_member = next((x for x in members if x["memberPath"].endswith("/pyproject.toml") or x["memberPath"] == "pyproject.toml"), None)
    entry["manifests"].append({
        "kind": "uv-lock",
        "origin": lock_origin,
        "path": display_path(local_lock) if local_lock.is_file() else (display_path(archive) if archive else None),
        "memberPath": (lock_member or {}).get("memberPath"),
        "sha256": (lock_member or {}).get("sha256"),
        "bytes": (lock_member or {}).get("bytes"),
        "matchesPinnedArchiveMember": (lock_member or {}).get("matchesPinnedArchiveMember"),
        "archivePath": archive_evidence.get("path"),
        "archiveSHA256": archive_evidence.get("sha256"),
        "exists": lock_member is not None,
    })
    if lock_member is None:
        entry["blockers"].append({"code": "uv-lock-missing", "message": "neither the preserved native uv.lock nor pinned source archive was available"})
        return
    if tomllib is None:
        entry["blockers"].append({"code": "toml-parser-unavailable", "message": "uv.lock was not parsed"})
        return
    lock_text = lock_member["text"]
    try:
        lock_doc = tomllib.loads(lock_text)
        project_doc = tomllib.loads(project_member["text"]) if project_member else {}
    except ValueError as exc:
        entry["blockers"].append({"code": "uv-lock-parse-error", "message": str(exc)})
        return
    project = project_doc.get("project") or {}
    project_name = re.sub(r"[-_.]+", "-", str(project.get("name", entry["name"]))).lower()
    direct_names = requirement_names(project.get("dependencies") or [])
    lock_packages = lock_doc.get("package", [])
    metadata.resolve_many([
        ("pypi", str(pkg.get("name")), str(pkg.get("version")))
        for pkg in lock_packages
        if isinstance(pkg.get("source"), dict) and "registry" in pkg.get("source", {})
    ])
    root_version = project.get("version")
    dev_groups = ((next((x for x in lock_packages if re.sub(r"[-_.]+", "-", str(x.get("name", ""))).lower() == project_name), {})).get("dev-dependencies"))
    lock_path = (
        display_path(local_lock) if local_lock.is_file()
        else f"{display_path(archive)}::{lock_member['memberPath']}"
    )
    for pkg in lock_packages:
        raw_name = str(pkg.get("name"))
        name = re.sub(r"[-_.]+", "-", raw_name).lower()
        version = str(pkg.get("version"))
        source = pkg.get("source")
        is_root = name == project_name and isinstance(source, dict) and "registry" not in source
        is_direct = name in direct_names
        relationship = "root" if is_root else ("direct-runtime-requirement" if is_direct else "locked-package")
        record = package_record(
            "pypi", name, version, relationship, lock_path, lock_member["sha256"],
            source, is_direct,
        )
        artifacts = []
        sdist = pkg.get("sdist")
        if isinstance(sdist, dict):
            artifacts.append({
                "kind": "sdist", "url": sdist.get("url"), "hash": sdist.get("hash"),
                "size": sdist.get("size"),
            })
        for wheel in pkg.get("wheels") or []:
            if isinstance(wheel, dict):
                artifacts.append({
                    "kind": "wheel", "url": wheel.get("url"), "hash": wheel.get("hash"),
                    "size": wheel.get("size"),
                })
        record["artifacts"] = artifacts
        record["markerOrDependencyData"] = {
            "dependencies": pkg.get("dependencies"),
            "optionalDependencies": pkg.get("optional-dependencies"),
            "devDependencies": pkg.get("dev-dependencies"),
        }
        if is_root:
            record["version"] = version or root_version
            record["licenseDeclaration"] = project.get("license")
            record["licenseStatus"] = "pinned-root-project-declaration-and-license-text"
            record["licenseEvidence"] = [{
                "kind": "pinned-pyproject",
                "path": display_path(local_project) if local_project.is_file() else None,
                "memberPath": (project_member or {}).get("memberPath"),
                "sha256": (project_member or {}).get("sha256"),
            }]
            root_license = directory / "LICENSE"
            if root_license.is_file():
                license_data = root_license.read_bytes()
                license_text = license_data.decode("utf-8", "replace")
                record["licenseTextCandidates"] = [{
                    "kind": "preserved-pinned-source-license",
                    "path": display_path(root_license),
                    "sha256": sha256_bytes(license_data),
                    "spdxCandidates": detect_spdx(license_text[:200000]),
                    "excerpt": compact(normalize_text(license_text), 900),
                }]
        else:
            apply_license_metadata(record, metadata)
        entry["packages"].append(record)
    entry["nativeSummary"]["uv"] = {
        "lockVersion": lock_doc.get("version"),
        "lockRevision": lock_doc.get("revision"),
        "requiresPython": lock_doc.get("requires-python"),
        "lockedPackageCount": len(lock_packages),
        "directRuntimeRequirementNameCount": len(direct_names),
        "directLockedPackageCount": sum(x.get("relationship") == "direct-runtime-requirement" for x in entry["packages"]),
        "rootDevDependencyGroupsPresent": bool(dev_groups),
        "catalogVersion": entry.get("catalogVersion"),
        "auditedSnapshotVersion": root_version,
        "interpretation": "uv lock graph including any locked development groups and environment markers; not one platform-specific installed runtime closure.",
    }
    if root_version and entry.get("catalogVersion") and root_version != entry.get("catalogVersion"):
        entry["blockers"].append({
            "code": "audited-snapshot-version-differs-from-catalog",
            "message": f"pinned source snapshot is {root_version}; catalog says {entry.get('catalogVersion')}; the snapshot is not linked to the catalog release artifact",
        })


def brew_evidence(token: str, cask: bool) -> Dict[str, Any]:
    command = ["brew", "info", "--json=v2"]
    if cask:
        command.append("--cask")
    command.append(token)
    env = dict(os.environ, HOMEBREW_NO_AUTO_UPDATE="1", HOMEBREW_NO_INSTALL_CLEANUP="1")
    result: Dict[str, Any] = {
        "token": token,
        "kind": "cask" if cask else "formula",
        "command": ["brew", "info", "--json=v2", *(["--cask"] if cask else []), token],
        "executionBoundary": "metadata only; no tap, install, download, or cask installer execution",
    }
    try:
        completed = subprocess.run(command, capture_output=True, text=True, timeout=120, env=env, check=False)
        result["exitCode"] = completed.returncode
        if completed.returncode != 0:
            result["error"] = compact(completed.stderr, 1400)
            return result
        payload = json.loads(completed.stdout)
        if cask:
            items = payload.get("casks") or []
            if not items:
                result["error"] = "brew returned no cask"
                return result
            doc = items[0]
            variations = []
            for name, variation in (doc.get("variations") or {}).items():
                if isinstance(variation, dict) and variation.get("url"):
                    variations.append({"variant": name, "url": variation.get("url"), "sha256": variation.get("sha256")})
            result.update({
                "status": "resolved",
                "version": doc.get("version"),
                "homepage": doc.get("homepage"),
                "artifactURL": doc.get("url"),
                "artifactSHA256": doc.get("sha256"),
                "artifactVariations": variations,
                "dependsOn": doc.get("depends_on"),
                "artifacts": doc.get("artifacts"),
                "conflictsWith": doc.get("conflicts_with"),
                "tap": doc.get("tap"),
                "tapGitHEAD": doc.get("tap_git_head"),
                "rubySourcePath": doc.get("ruby_source_path"),
                "rubySourceSHA256": (doc.get("ruby_source_checksum") or {}).get("sha256"),
                "declaredLicense": doc.get("license"),
            })
        else:
            items = payload.get("formulae") or []
            if not items:
                result["error"] = "brew returned no formula"
                return result
            doc = items[0]
            result.update({
                "status": "resolved",
                "version": (doc.get("versions") or {}).get("stable") or doc.get("version"),
                "homepage": doc.get("homepage"),
                "declaredLicense": doc.get("license"),
                "dependsOn": doc.get("dependencies"),
                "buildDependencies": doc.get("build_dependencies"),
                "urls": doc.get("urls"),
                "tap": doc.get("tap"),
                "tapGitHEAD": doc.get("tap_git_head"),
                "rubySourcePath": doc.get("ruby_source_path"),
                "rubySourceSHA256": (doc.get("ruby_source_checksum") or {}).get("sha256"),
            })
    except (OSError, subprocess.TimeoutExpired, ValueError, json.JSONDecodeError) as exc:
        result["error"] = compact(f"{type(exc).__name__}: {exc}", 1400)
    return result


def deployhq_tap_formula_evidence() -> Dict[str, Any]:
    """Read the official third-party tap without adding it to Homebrew."""
    result: Dict[str, Any] = {
        "repository": "https://github.com/deployhq/homebrew-tap",
        "path": "dhq.rb",
        "status": "not-fetched",
        "executionBoundary": "GitHub metadata/raw formula read only; no brew tap or install",
    }
    try:
        commit_doc = fetch_json("https://api.github.com/repos/deployhq/homebrew-tap/commits/main")
        commit = commit_doc.get("sha")
        result["resolvedCommit"] = commit
        if not commit:
            raise ValueError("tap commit missing")
        raw_url = f"https://raw.githubusercontent.com/deployhq/homebrew-tap/{commit}/dhq.rb"
        data, _ = fetch_bytes(raw_url, max_bytes=500_000)
        text = data.decode("utf-8", "replace")
        result.update({
            "status": "resolved",
            "rawURL": raw_url,
            "sha256": sha256_bytes(data),
            "bytes": len(data),
            "version": (re.search(r'^\s*version\s+"([^"]+)"', text, re.M) or [None, None])[1],
            "declaredLicense": (re.search(r'^\s*license\s+"([^"]+)"', text, re.M) or [None, None])[1],
            "urls": re.findall(r'^\s*url\s+"([^"]+)"', text, re.M),
            "sha256Literals": re.findall(r'^\s*sha256\s+"([0-9a-f]{64})"', text, re.M),
        })
        result["versionDiffersFromAuditedCatalog"] = result["version"] != "0.16.3"
        result["interpretation"] = "Current tap formula only; do not substitute its version/license/artifact hashes for audited v0.16.3."
    except Exception as exc:
        result["error"] = compact(f"{type(exc).__name__}: {exc}", 800)
    return result


def github_release_evidence(repository: str, tag: str, entry_id: str) -> Dict[str, Any]:
    url = f"https://api.github.com/repos/{repository}/releases/tags/{urllib.parse.quote(tag, safe='')}"
    result: Dict[str, Any] = {
        "url": url,
        "repository": repository,
        "tag": tag,
        "status": "not-fetched",
        "executionBoundary": "release metadata only; release archives were not downloaded or executed",
    }
    try:
        doc = fetch_json(url)
        result.update({
            "status": "resolved",
            "htmlURL": doc.get("html_url"),
            "publishedAt": doc.get("published_at"),
            "targetCommitish": doc.get("target_commitish"),
            "assets": [],
        })
        for asset in doc.get("assets") or []:
            name = str(asset.get("name", ""))
            lower = name.lower()
            interesting = (
                "checksum" in lower or
                ("darwin" in lower and ("arm64" in lower or "aarch64" in lower)) or
                (entry_id == "public:obsidian-cli" and lower.endswith((".dmg", ".exe")))
            )
            if interesting:
                digest = asset.get("digest")
                result["assets"].append({
                    "name": name,
                    "size": asset.get("size"),
                    "digest": digest,
                    "sha256": digest.split(":", 1)[1] if isinstance(digest, str) and digest.startswith("sha256:") else None,
                    "downloadURL": asset.get("browser_download_url"),
                })
    except Exception as exc:
        result["status"] = "fetch-failed"
        result["error"] = compact(f"{type(exc).__name__}: {exc}", 800)
    return result


def http_installer_evidence(url: str, parse_platform_urls: bool = False) -> Dict[str, Any]:
    result: Dict[str, Any] = {
        "url": url,
        "status": "not-fetched",
        "executed": False,
        "interpretation": "installer fetched and hashed as data only; mutable latest URL is not a pinned CLI release",
    }
    try:
        data, final_url = fetch_bytes(url, max_bytes=MAX_INSTALLER_BYTES)
        text = data.decode("utf-8", "replace")
        result.update({
            "status": "fetched",
            "finalURL": final_url,
            "bytes": len(data),
            "sha256": sha256_bytes(data),
        })
        versions = sorted(set(re.findall(r"\b\d+\.\d+\.\d+(?:[-+][0-9A-Za-z.-]+)?\b", text)))
        result["versionLiterals"] = versions[:30]
        urls = sorted(set(re.findall(r"https?://[^\s\"'\\)]+", text)))
        result["urls"] = urls[:80] if parse_platform_urls else None
        if parse_platform_urls:
            result["containsLatestPath"] = "/latest/" in text or "latest" in text.lower()
    except Exception as exc:
        result["status"] = "fetch-failed"
        result["error"] = compact(f"{type(exc).__name__}: {exc}", 800)
    return result


def existing_distribution_artifacts(entry: Dict[str, Any]) -> None:
    """Record a legacy artifact only when it still exists locally.

    Current hashes for artifacts re-downloaded/streamed during this audit are
    in observed_binary_evidence.  Avoid emitting misleading exists:false
    placeholder artifacts for files cleaned from the shared work directory.
    """
    directory = ROOT / "build/verification/external-provenance-work/binary-artifacts"
    if entry["id"] == "public:1password-cli":
        archive_path = directory / "op_darwin_arm64_v2.43.0.zip"
        if not archive_path.is_file():
            return
        evidence: Dict[str, Any] = {
            "kind": "existing-official-cask-artifact",
            **file_evidence(archive_path),
            "url": "https://cache.agilebits.com/dist/1P/op2/pkg/v2.43.0/op_darwin_arm64_v2.43.0.zip",
            "expectedCaskSHA256": "daa3d58fd20852a40607c1f0f7b4e1cc982c266e0894568d7ac3fdc8e70b9a3e",
            "executed": False,
        }
        evidence["sha256MatchesCask"] = evidence["sha256"] == evidence["expectedCaskSHA256"]
        try:
            with zipfile.ZipFile(archive_path) as bundle:
                evidence["zipMembers"] = bundle.namelist()
                evidence["licenseMembers"] = [
                    x for x in bundle.namelist()
                    if Path(x).name.lower().startswith(("license", "licence", "copying", "notice"))
                ]
        except (OSError, zipfile.BadZipFile) as exc:
            evidence["zipError"] = str(exc)
        entry["artifacts"].append(evidence)
    elif entry["id"] == "public:jimeng":
        binary_path = directory / "dreamina_cli_darwin_arm64"
        if binary_path.is_file():
            entry["artifacts"].append({
                "kind": "existing-official-installer-binary",
                **file_evidence(binary_path),
                "url": "https://lf3-static.bytednsdoc.com/obj/eden-cn/psj_hupthlyk/ljhwZthlaukjlkulzlp/dreamina_cli_beta/dreamina_cli_darwin_arm64",
                "executed": False,
            })


def jimeng_evidence(hash_binary: bool) -> Dict[str, Any]:
    version_url = "https://lf3-static.bytednsdoc.com/obj/eden-cn/psj_hupthlyk/ljhwZthlaukjlkulzlp/version.json"
    installer_url = "https://jimeng.jianying.com/cli"
    binary_url = "https://lf3-static.bytednsdoc.com/obj/eden-cn/psj_hupthlyk/ljhwZthlaukjlkulzlp/dreamina_cli_beta/dreamina_cli_darwin_arm64"
    result: Dict[str, Any] = {
        "installerURL": installer_url,
        "versionURL": version_url,
        "darwinARM64BinaryURL": binary_url,
        "binaryVersion": None,
        "binarySHA256": None,
        "executed": False,
    }
    try:
        data, _ = fetch_bytes(version_url, max_bytes=65536)
        doc = json.loads(data.decode("utf-8"))
        result["versionMetadata"] = doc
        result["binaryVersion"] = doc.get("version")
        result["versionMetadataSHA256"] = sha256_bytes(data)
    except Exception as exc:
        result["versionError"] = compact(f"{type(exc).__name__}: {exc}", 700)
    result["installer"] = http_installer_evidence(installer_url, True)
    if hash_binary:
        try:
            request = urllib.request.Request(binary_url, headers={"User-Agent": USER_AGENT})
            with urllib.request.urlopen(request, timeout=120) as response:
                digest = hashlib.sha256()
                size = 0
                while True:
                    chunk = response.read(1024 * 1024)
                    if not chunk:
                        break
                    size += len(chunk)
                    digest.update(chunk)
            result["binaryBytesStreamed"] = size
            result["binarySHA256"] = digest.hexdigest()
            result["binaryHashMethod"] = "official darwin/arm64 bytes streamed and hashed; not saved or executed"
        except Exception as exc:
            result["binaryHashError"] = compact(f"{type(exc).__name__}: {exc}", 700)
    return result


def observed_binary_evidence(entry_id: str) -> Optional[Dict[str, Any]]:
    """Hashes obtained by streaming/downloading during this audit.

    These observations are deliberately separate from the legacy shared-work
    file paths.  The binaries were not copied into the repository or executed.
    """
    observed_at = "2026-12-16T04:30:00Z"
    if entry_id == "public:android-cli":
        return {
            "kind": "official-latest-darwin-arm64-binary-observation",
            "url": "https://dl.google.com/android/cli/latest/darwin_arm64/android",
            "retrievedAt": observed_at,
            "bytes": 4938416,
            "sha256": "700b00634cbf14b0c86772df34000cb4d4f3737adb155b50475b6a98f65651d5",
            "lastModified": "Sat, 12 Dec 2026 07:13:32 GMT",
            "etag": '"74f2a2d"',
            "versionBinding": "mutable latest; not tied to catalog 0.7",
            "format": "Mach-O arm64",
            "goVersionM": "not a supported Go build-info binary",
            "dynamicLibrariesFromStaticOtoolInspection": [
                "/System/Library/Frameworks/Security.framework/Versions/A/Security",
                "/System/Library/Frameworks/CoreFoundation.framework/Versions/A/CoreFoundation",
                "/usr/lib/libiconv.2.dylib",
                "/usr/lib/libSystem.B.dylib",
            ],
            "dependencyBoundary": "dynamic system libraries only; static code, resources and bundled components are not enumerated",
            "executed": False,
        }
    if entry_id == "public:1password-cli":
        return {
            "kind": "official-cask-arm64-zip-reverified",
            "url": "https://cache.agilebits.com/dist/1P/op2/pkg/v2.43.0/op_darwin_arm64_v2.43.0.zip",
            "retrievedAt": observed_at,
            "bytes": 15374977,
            "sha256": "daa3d58fd20852a40607c1f0f7b4e1cc982c266e0894568d7ac3fdc8e70b9a3e",
            "sha256MatchesBrewCask": True,
            "zipMembers": ["op", "op.sig"],
            "licenseMembers": [],
            "executed": False,
        }
    if entry_id == "public:jimeng":
        return {
            "kind": "official-darwin-arm64-binary-reverified",
            "url": "https://lf3-static.bytednsdoc.com/obj/eden-cn/psj_hupthlyk/ljhwZthlaukjlkulzlp/dreamina_cli_beta/dreamina_cli_darwin_arm64",
            "retrievedAt": "2026-12-16T04:31:34Z",
            "bytes": 28349442,
            "sha256": "85ba083d85e3a37a40edaac482ec832b9e6e8372e35c9e41159ce49b57a5fcb6",
            "lastModified": "Thu, 29 Oct 2026 03:51:57 GMT",
            "marketVersionMetadata": "1.4.22 (version.json; not cryptographically bound to this binary)",
            "executed": False,
        }
    return None


def curated_license_evidence() -> List[Dict[str, Any]]:
    """Official-document observations made during this audit.

    Quotes are intentionally narrow.  They identify scope and restrictions;
    they are not a substitute for legal review of the complete agreements.
    """
    obsidian_path = ROOT / "build/verification/external-provenance-work/http/obsidian-terms.html"
    android_path = ROOT / "build/verification/external-provenance-work/http/android-sdk-terms.txt"
    onepassword_general_path = ROOT / "build/verification/external-provenance-work/http/1password-terms.txt"
    return [
        {
            "entryId": "public:1password-cli",
            "document": "1Password API and SDK Terms of Service, last updated 2026-06-16",
            "url": "https://1password.com/legal/api-sdk-terms-of-service",
            "section": "1 Definitions; 2.1-2.2; 4.1(d)",
            "quote": (
                "“Developer Tools” means, collectively, the APIs, API keys and credentials, service account tokens, "
                "CLI tools (excluding any components released under an open source license), developer documentation, "
                "and related services made available by 1Password or any of its subsidiaries or affiliated entities "
                "to developers... Subject to your full compliance with these Terms at all times, and conditioned upon "
                "your continued compliance, 1Password grants you a limited, personal, revocable, non-exclusive, "
                "non-transferable, non-sublicensable license to: (a) access and use the APIs solely to develop, test, "
                "and operate Applications that integrate with the 1Password Services...; and (b) incorporate and "
                "distribute the SDK, in object code form only, as part of an Application... No other rights are "
                "granted, whether by implication, estoppel, or otherwise... You shall not... (d) sublicense, sell, "
                "resell, transfer, assign, rent, lease, loan, distribute, or otherwise make the Developer Tools "
                "available to any third party."
            ),
            "scopeAssessment": "CLI tools are expressly inside Developer Tools except separately open-sourced components; Section 2.1 names API/SDK grants and 4.1(d) prohibits making Developer Tools available to third parties. This supports exclusion of the op binary from redistribution/sublicensing, not a claim that every dependency is proprietary.",
            "retrievedDocument": {
                "url": "https://1password.com/legal/api-sdk-terms-of-service",
                "retrievedDuringAudit": True,
                "bytes": 299659,
                "sha256": "06bba89c8363ba7bf21efac94f07b540fd691f77742e14f97c96120582f7dcbd",
                "hashBasis": "UTF-8 HTML bytes retrieved during this audit; temporary copy was used only for text verification",
            },
            "localCorroboration": file_evidence(onepassword_general_path),
        },
        {
            "entryId": "public:obsidian-cli",
            "document": "Obsidian Terms of Service, License / Software / Restrictions",
            "url": "https://obsidian.md/terms",
            "section": "License; Software; Restrictions (i)",
            "quote": (
                "Licenses are non-transferrable and may not be distributed, sold, rented, leased or otherwise assigned "
                "or transferred to any third party(ies). ... Commercial Use. In all other circumstances, a License "
                "permits the use of OBSIDIAN for free for commercial purposes by for-profit organizations, as well as "
                "government entities. ... We grant you a limited, personal, worldwide, non-sublicensable, "
                "non-transferable, non-exclusive license to install and execute OBSIDIAN and other Service-related "
                "software... Customer shall not... (i) license, sub-license, sell, transfer, distribute or share the "
                "Services or Software or make any of them available for access by third parties."
            ),
            "scopeAssessment": "CLI is bundled in the desktop app and is Software; free commercial use does not grant redistribution or sublicensing rights",
            "localCorroboration": file_evidence(obsidian_path),
        },
        {
            "entryId": "public:android-cli",
            "document": "Android Software Development Kit License Agreement",
            "url": "https://developer.android.com/studio/terms",
            "section": "3.1, 3.3, 3.4; 3.5",
            "quote": (
                "Google grants you a limited, worldwide, royalty-free, non-assignable, non-exclusive, and "
                "non-sublicensable license to use the SDK solely to develop applications for compatible implementations "
                "of Android. ... you may not copy (except for backup purposes), modify, adapt, redistribute, decompile, "
                "reverse engineer, disassemble, or create derivative works of the SDK or any part of the SDK. ... Use, "
                "reproduction and distribution of components of the SDK licensed under an open source software license "
                "are governed solely by the terms of that open source software license."
            ),
            "scopeAssessment": "possible restriction if Android CLI is part of the SDK; the CLI-specific license and open-source component boundary were not established",
            "localCorroboration": file_evidence(android_path),
        },
    ]


def commercial_findings(license_docs: List[Dict[str, Any]]) -> List[Dict[str, Any]]:
    by_entry = {x["entryId"]: x for x in license_docs}
    op = by_entry["public:1password-cli"]
    obs = by_entry["public:obsidian-cli"]
    android = by_entry["public:android-cli"]
    return [
        {
            "entryId": "public:1password-cli",
            "confidence": "confirmed-cli-specific-proprietary-license",
            "recommendedAction": "exclude-cli-itself",
            "reasonCode": "proprietary-and-no-distribution-or-sublicense-right",
            "evidence": op,
            "note": "The recommendation is based on the CLI license/distribution restriction, not merely the required 1Password account or commercial service.",
            "catalogModified": False,
        },
        {
            "entryId": "public:obsidian-cli",
            "confidence": "confirmed-proprietary-software-and-no-third-party-distribution",
            "recommendedAction": "exclude-cli-itself-from-bundled-or-embedded-distribution",
            "reasonCode": "proprietary-non-sublicensable-no-distribution",
            "evidence": obs,
            "note": "The terms allow free commercial use of Obsidian, so this is not a finding that a commercial-use fee is required. The blocker for PinBar is redistribution/sublicensing and the proprietary license. Requiring the Obsidian desktop host alone would not trigger exclusion for an openly licensed CLI.",
            "catalogModified": False,
        },
        {
            "entryId": "public:android-cli",
            "confidence": "unresolved-cli-specific-scope",
            "recommendedAction": "keep-blocked-do-not-bundle-until-google-clarifies-or-open-source-components-are-identified",
            "reasonCode": "sdk-no-redistribution-terms-may-cover-cli",
            "evidence": android,
            "note": "Do not promote this to a confirmed CLI-itself exclusion without establishing whether Android CLI and each bundled component are SDK, open-source, or separately licensed.",
            "catalogModified": False,
        },
        {
            "entryId": "public:jimeng",
            "confidence": "unresolved-cli-specific-license",
            "recommendedAction": "keep-blocked-pending-official-cli-license-and-artifact-provenance",
            "reasonCode": "proprietary-binary-no-source-or-cli-license-found",
            "evidence": {
                "installerURL": "https://jimeng.jianying.com/cli",
                "generalTermsURL": "https://www.capcut.com/clause/dreamina-terms-of-service?lang=en&region=GB",
                "generalTermsQuote": (
                    "Our Services are generally provided for private, non-commercial use. ... "
                    "You may not... distribute, license, transfer, or sell, in whole or in part, any of the Services "
                    "or any derivative works thereof or use the Services or any derivative works thereof in a manner "
                    "which is not authorised by us..."
                ),
                "retrievedDocumentSHA256": "240361b3ad02f21698dc5d3a8ed17b87c6f50b913a1ebf38496e07aec3920f22",
                "scopeAssessment": "The reviewed Dreamina general terms restrict non-commercial use and distribution/licensing/transfer of the Services, but their application to the separately distributed China Jimeng CLI binary and any open components was not established. Account/API commercial terms alone would not justify excluding an open CLI.",
            },
            "note": "No CLI-specific commercial/proprietary exclusion is asserted yet; preserve as a blocker.",
            "catalogModified": False,
        },
    ]


def load_channel_cache(path: Path) -> Dict[str, Any]:
    try:
        doc = read_json(path)
        return doc.get("entries", {}) if isinstance(doc, dict) else {}
    except (OSError, ValueError):
        return {}


def save_channel_cache(path: Path, cache: Dict[str, Any]) -> None:
    write_json(path, {
        "schemaVersion": 1,
        "description": "Last successful read-only distribution channel observations; cachedAt is not a current availability guarantee.",
        "entries": cache,
    })


def cached_channel(cache: Dict[str, Any], entry_id: str, key: str, value: Dict[str, Any], online: bool) -> Dict[str, Any]:
    """Update successful online observations, otherwise replay the last success."""
    entry_cache = cache.setdefault(entry_id, {})
    if online and value.get("status") == "resolved":
        value = {**value, "cachedAt": utc_now(), "liveObservation": True}
        entry_cache[key] = value
        return value
    if key in entry_cache:
        cached = dict(entry_cache[key])
        cached["liveObservation"] = False
        if online and value.get("error"):
            cached["currentFetchError"] = value.get("error")
        return cached
    if online:
        return value
    return {"status": "offline-no-cached-evidence", "key": key}


def new_entry(catalog_entry: Dict[str, Any], native_entry: Optional[Dict[str, Any]]) -> Dict[str, Any]:
    return {
        "id": catalog_entry["id"],
        "name": catalog_entry.get("name"),
        "catalogVersion": catalog_entry.get("version"),
        "homepage": catalog_entry.get("homepage"),
        "installCommand": ((catalog_entry.get("notes") or [])),
        "commit": (native_entry or {}).get("commit") or PINNED_SOURCE_SNAPSHOTS.get(catalog_entry["id"], {}).get("commit"),
        "sourceReportFiles": (native_entry or {}).get("files", []),
        "source": {
            "repository": (native_entry or {}).get("repository") or PINNED_SOURCE_SNAPSHOTS.get(catalog_entry["id"], {}).get("repository") or catalog_entry.get("sourceURL"),
            "commit": (native_entry or {}).get("commit") or PINNED_SOURCE_SNAPSHOTS.get(catalog_entry["id"], {}).get("commit"),
        },
        "manifests": [],
        "packages": [],
        "goSumOnlyRecords": [],
        "artifacts": [],
        "channelMetadata": {},
        "rootSource": {},
        "nativeSummary": {},
        "blockers": [],
    }


def collect_blockers_for_root(entry: Dict[str, Any]) -> None:
    root = entry.get("rootSource", {})
    license_files = root.get("licenseFiles") or []
    readme_decl = root.get("readmeLicenseDeclaration")
    if entry["id"] in {"public:deployhq", "registry-external:clibrowser"}:
        if not license_files:
            entry["blockers"].append({
                "code": "pinned-root-license-full-text-missing",
                "message": (
                    "Only a README MIT section was found at the pinned commit; no LICENSE/COPYING file was present in the source archive"
                    if readme_decl else "No root license file or README license section was found at the pinned commit"
                ),
            })
    if entry["id"] == "public:generate-veo-video" and license_files:
        pass
    if entry["id"] == "registry-external:clibrowser":
        entry["blockers"].append({
            "code": "cargo-root-license-metadata-missing",
            "message": "Cargo.toml has no license field and the pinned archive has no license full text, despite README saying MIT",
        })


def build_report(args: argparse.Namespace) -> Dict[str, Any]:
    native_source = read_json(args.native_source)
    native_by_id = {x.get("id"): x for x in native_source if isinstance(x, dict)}
    catalog: Dict[str, Any] = {"entries": []}
    if args.catalog.is_file():
        catalog_doc = read_json(args.catalog)
        items = catalog_doc.get("entries", catalog_doc if isinstance(catalog_doc, list) else [])
        catalog = {x.get("id"): x for x in items if isinstance(x, dict)}
    metadata = LicenseMetadata(args.license_cache, args.online and not args.no_remote_licenses)
    channel_cache = load_channel_cache(args.channel_cache)

    def channel_value(entry_id: str, key: str, fetcher: Any) -> Dict[str, Any]:
        value: Dict[str, Any] = {"status": "offline-skipped", "key": key}
        if args.online:
            try:
                value = fetcher()
            except Exception as exc:
                value = {"status": "fetch-failed", "key": key, "error": compact(f"{type(exc).__name__}: {exc}", 800)}
        return cached_channel(channel_cache, entry_id, key, value, args.online)

    entries: List[Dict[str, Any]] = []
    license_docs = curated_license_evidence()
    for entry_id in ENTRY_ORDER:
        cat = catalog.get(entry_id, {"id": entry_id, "name": entry_id.split(":", 1)[1]})
        entry = new_entry(cat, native_by_id.get(entry_id))
        entry["rootSource"] = source_root_evidence(entry_id, native_by_id.get(entry_id), args.archive_dir)
        commit = entry.get("commit")
        if not commit and entry["rootSource"].get("archive") is None:
            # source_root_evidence handles missing commit; no guesses here.
            pass

        if entry_id == "registry-external:clibrowser":
            parse_cargo(entry, args.manifest_dir, metadata)
        elif entry_id == "public:deployhq":
            parse_go(entry, args.manifest_dir, metadata, not args.skip_go_resolution, args.verify_go_modules)
        elif entry_id == "public:x-twitter-scraper":
            parse_go(entry, args.manifest_dir, metadata, not args.skip_go_resolution, args.verify_go_modules)
        elif entry_id == "public:generate-veo-video":
            parse_uv(entry, args.manifest_dir, args.archive_dir, metadata)
        elif entry_id == "public:1password-cli":
            existing_binary_build_info(entry, args.manifest_dir, "op", "op.build-info.txt")
        elif entry_id == "public:jimeng":
            existing_binary_build_info(entry, args.manifest_dir, "dreamina_cli_darwin_arm64", "dreamina.build-info.txt")
        existing_distribution_artifacts(entry)
        observed_binary = observed_binary_evidence(entry_id)
        if observed_binary:
            entry["artifacts"].append(observed_binary)

        if entry_id == "public:1password-cli":
            brew = channel_value(entry_id, "brew", lambda: brew_evidence("1password-cli", True))
            entry["channelMetadata"]["brew"] = brew
            if brew.get("status") != "resolved":
                entry["blockers"].append({"code": "brew-cask-metadata-unresolved", "message": brew.get("error") or brew.get("currentFetchError") or "offline"})
            entry["blockers"].append({
                "code": "closed-binary-transitive-sbom-unavailable",
                "message": "The cask supplies one upstream op binary and no source/module lock graph; brew depends_on is not a binary SBOM.",
            })
        elif entry_id == "public:android-cli":
            entry["channelMetadata"]["officialInstallPage"] = {
                "url": "https://developer.android.com/tools/agents/android-cli/download.md.txt",
                "retrievedDuringAudit": True,
                "bytes": 3815,
                "sha256": "894bee6830457d535222097559ea4ce2b482b693f2c63567049f686e008c6788",
                "evidence": "Official page documents latest curl|bash, apt-get, brew tap android/tap + brew install android-cli, Windows installer and winget (Google.AndroidCLI); no pinned CLI version or artifact SHA-256 was present in the reviewed Markdown.",
            }
            entry["channelMetadata"]["darwinARM64Installer"] = channel_value(
                entry_id, "darwinARM64Installer",
                lambda: http_installer_evidence("https://dl.google.com/android/cli/latest/darwin_arm64/install.sh", True),
            )
            entry["channelMetadata"]["darwinARM64RootInstaller"] = channel_value(
                entry_id, "darwinARM64RootInstaller",
                lambda: http_installer_evidence("https://dl.google.com/android/cli/latest/darwin_arm64/install_root.sh", True),
            )
            entry["blockers"].extend([
                {"code": "android-cli-specific-license-unresolved", "message": "SDK terms and open-source component boundary need CLI-specific confirmation; see commercialFindings."},
                {"code": "android-pinned-binary-and-dependency-sbom-missing", "message": "A latest darwin/arm64 Mach-O binary was hashed and its system dynamic libraries inspected statically, but it is not tied to catalog 0.7 and no source/lock graph or static/bundled component inventory was established. No binary execution was performed."},
                {"code": "android-homebrew-tap-not-resolved-without-tapping", "message": "brew info android/tap/android-cli requires adding the third-party tap; this audit did not tap/install it."},
            ])
        elif entry_id == "public:deployhq":
            entry["channelMetadata"]["brew"] = channel_value(
                entry_id, "brew", lambda: brew_evidence("deployhq/tap/dhq", False),
            )
            entry["channelMetadata"]["officialTapFormula"] = channel_value(
                entry_id, "officialTapFormula", deployhq_tap_formula_evidence,
            )
            entry["artifacts"].append(channel_value(
                entry_id, "release-v0.16.3",
                lambda: github_release_evidence("deployhq/deployhq-cli", "v0.16.3", entry_id),
            ))
            entry["blockers"].append({
                "code": "deployhq-current-formula-version-differs-from-audited-version",
                "message": "brew info requires an unadded tap; independently read official dhq.rb is current-channel evidence, not proof of the v0.16.3 formula or artifact.",
            })
        elif entry_id == "public:jimeng":
            entry["channelMetadata"]["jimeng"] = channel_value(
                entry_id, "jimeng", lambda: jimeng_evidence(args.hash_jimeng_binary),
            )
            entry["blockers"].extend([
                {"code": "jimeng-cli-specific-license-unresolved", "message": "No official CLI-specific license/source repository was established; general Dreamina service terms are not enough for a definitive proprietary-CLI conclusion."},
                {"code": "jimeng-installer-and-binary-version-binding-incomplete", "message": "The installer and version.json are mutable; binary hash, version metadata and downloaded bytes must be bound to one audited release. No install script or binary was executed."},
                {"code": "jimeng-dependency-sbom-unavailable", "message": "Closed official binary distribution with no source/lock manifest in scope."},
            ])
        elif entry_id == "public:obsidian-cli":
            entry["artifacts"].append(channel_value(
                entry_id, "release-v1.15.1",
                lambda: github_release_evidence("obsidianmd/obsidian-releases", "v1.15.1", entry_id),
            ))
            entry["channelMetadata"]["documentation"] = {
                "cliURL": "https://help.obsidian.md/cli",
                "installerRequirement": "Obsidian 1.12.7+ installer; desktop app must be running; enable CLI in Settings > General",
                "reviewedInstallPage": "https://obsidian.md/help/cli",
            }
            entry["blockers"].extend([
                {"code": "obsidian-bundled-cli-independent-version-and-sbom-missing", "message": "The CLI is bundled with the desktop installer; the reviewed release metadata does not provide a separate CLI dependency graph or exact CLI binary hash."},
                {"code": "obsidian-proprietary-distribution-restriction", "message": "Terms prohibit distributing/sublicensing the Software; see commercialFindings. Free commercial use is not redistribution permission."},
            ])
        elif entry_id == "public:x-twitter-scraper":
            entry["artifacts"].append(channel_value(
                entry_id, "release-v0.13.1",
                lambda: github_release_evidence("Xquik-dev/x-twitter-scraper-cli", "v0.13.1", entry_id),
            ))
            entry["channelMetadata"]["commercialServiceBoundary"] = {
                "service": "Xquik API key or OAuth bearer token",
                "classification": "commercial/hosted service dependency does not by itself exclude this openly licensed CLI",
                "rootLicense": "Apache-2.0 license text found at pinned commit",
            }
        elif entry_id == "public:generate-veo-video":
            entry["channelMetadata"]["commercialServiceBoundary"] = {
                "services": ["Google Gemini / Vertex AI"],
                "classification": "commercial API dependency does not by itself exclude this MIT-licensed CLI",
                "rootLicense": "MIT license text and pyproject declaration found at pinned snapshot",
            }
        collect_blockers_for_root(entry)
        entry["packageCount"] = len(entry["packages"])
        entry["licenseDeclarationCoverage"] = {
            "totalPackages": len(entry["packages"]),
            "withLicenseDeclaration": sum(bool(x.get("licenseDeclaration")) for x in entry["packages"]),
            "withLicenseTextCandidates": sum(bool(x.get("licenseTextCandidates")) for x in entry["packages"]),
        }
        entries.append(entry)

    metadata.save()
    save_channel_cache(args.channel_cache, channel_cache)
    findings = commercial_findings(license_docs)
    blockers = []
    for entry in entries:
        for blocker in entry["blockers"]:
            blockers.append({"entryId": entry["id"], **blocker})

    ecosystem_counts: Dict[str, int] = {}
    relationship_counts: Dict[str, int] = {}
    for entry in entries:
        for package in entry["packages"]:
            ecosystem_counts[package["ecosystem"]] = ecosystem_counts.get(package["ecosystem"], 0) + 1
            relationship_counts[package["relationship"]] = relationship_counts.get(package["relationship"], 0) + 1
    summary = {
        "scopeEntryCount": len(entries),
        "packageRecordCount": sum(len(x["packages"]) for x in entries),
        "packageRecordsByEcosystem": dict(sorted(ecosystem_counts.items())),
        "packageRecordsByRelationship": dict(sorted(relationship_counts.items())),
        "goSumOnlyChecksumRecordCount": sum(len(x["goSumOnlyRecords"]) for x in entries),
        "artifactEvidenceGroupCount": sum(len(x["artifacts"]) for x in entries),
        "confirmedCommercialExclusionRecommendationCount": sum(
            x["recommendedAction"].startswith("exclude") for x in findings
        ),
        "unresolvedCommercialScopeCount": sum(
            x["recommendedAction"].startswith("keep-blocked") for x in findings
        ),
        "blockerCount": len(blockers),
        "entries": [{
            "id": x["id"],
            "packageRecordCount": len(x["packages"]),
            "licenseCoverage": x["licenseDeclarationCoverage"],
            "nativeSummary": x["nativeSummary"],
            "blockerCodes": [b["code"] for b in x["blockers"]],
        } for x in entries],
    }
    return {
        "schemaVersion": SCHEMA_VERSION,
        "generatedAt": utc_now(),
        "root": str(ROOT),
        "scope": ENTRY_ORDER,
        "policyBoundary": {
            "excludedWhen": "the CLI itself is proprietary or requires a commercial license/authorization under the user's decision",
            "notExcludedSolelyBecause": "it calls a commercial hosted API, requires an account, or needs a commercial desktop host",
            "thisReport": "evidence and recommendations only; catalog and commercial-exclusions.json were not modified",
        },
        "methodology": {
            "execution": "manifest/archive/document data parsing; no third-party build, test, run, install, tap, or remote script execution",
            "cargo": "Cargo.lock package/source/checksum structure; optional crates.io metadata checksum comparison; no crate archive verification",
            "go": "go.mod/go.sum parsing plus optional go list -m all and go mod download -json all; selected module MVS graph only, not package/import or linked-binary closure",
            "uv": "uv.lock from the pinned source archive; includes whatever dev groups/markers the lock records",
            "licenses": "registry declarations and local license-file candidates are evidence, not legal sufficiency conclusions",
        },
        "nativeSourceReport": file_evidence(args.native_source),
        "entries": entries,
        "commercialFindings": findings,
        "blockers": blockers,
        "summary": summary,
    }


def parse_args(argv: Optional[Sequence[str]] = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, default=DEFAULT_OUTPUT, help="main JSON report path")
    parser.add_argument("--summary-output", type=Path, default=None, help="summary path; default: output basename + .summary.json")
    parser.add_argument("--native-source", type=Path, default=DEFAULT_NATIVE_SOURCE)
    parser.add_argument("--manifest-dir", type=Path, default=DEFAULT_MANIFEST_DIR)
    parser.add_argument("--archive-dir", type=Path, default=DEFAULT_ARCHIVE_DIR)
    parser.add_argument("--catalog", type=Path, default=ROOT / "Resources/CLIAnything/catalog.json")
    parser.add_argument("--license-cache", type=Path, default=DEFAULT_LICENSE_CACHE)
    parser.add_argument("--channel-cache", type=Path, default=DEFAULT_CHANNEL_CACHE)
    parser.add_argument("--online", action="store_true", help="allow read-only brew/GitHub/official metadata requests")
    parser.add_argument("--no-remote-licenses", action="store_true", help="do not query crates.io/deps.dev; cached declarations are still used")
    parser.add_argument("--skip-go-resolution", action="store_true", help="static go.mod requires only; explicitly not full MVS")
    parser.add_argument("--verify-go-modules", action="store_true", help="also run go mod download -json all to fetch/verify module data; no build")
    parser.add_argument("--hash-jimeng-binary", action="store_true", help="stream/hash the current official darwin/arm64 Jimeng binary without saving or executing it")
    return parser.parse_args(argv)


def main(argv: Optional[Sequence[str]] = None) -> int:
    args = parse_args(argv)
    if tomllib is None:
        print("warning: no TOML parser; Cargo/uv entries will retain blockers", file=sys.stderr)
    report = build_report(args)
    output_path = args.output.resolve()
    summary_path = (
        args.summary_output.resolve() if args.summary_output is not None
        else output_path.with_name(output_path.stem + ".summary.json")
    )
    write_json(output_path, report)
    summary = {
        "schemaVersion": SCHEMA_VERSION,
        "generatedAt": report["generatedAt"],
        "reportPath": display_path(output_path),
        **report["summary"],
    }
    write_json(summary_path, summary)
    print(json.dumps(summary, ensure_ascii=False, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
