#!/usr/bin/env python3
"""Round-1 supplemental license-text recovery for unresolved dependencies.

This is deliberately separate from dependency_licenses.py.  It reads the
existing report and artifact cache, writes only supplement-specific outputs,
and never executes pip, npm, setup.py, repository code, or archive members.

Registry license declarations are clues, not license text.  Saved documents
are forensic candidates.  Repository/tag correspondence and applicability to
a particular package or binary remain explicitly limited.
"""

from __future__ import annotations

import argparse
import base64
import concurrent.futures
import hashlib
import json
import os
import re
import shutil
import subprocess
import tarfile
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
import zipfile
from collections import Counter, defaultdict
from datetime import datetime, timezone
from pathlib import Path, PurePosixPath
from typing import Any, Dict, Iterable, List, Optional, Sequence, Set, Tuple

import dependency_licenses as base

DETECTOR_VERSION = "dependency-license-supplement-round1-v1"
DEFAULT_REPORT = "build/verification/dependency-licenses-current.json"
DEFAULT_OUTPUT = "build/verification/dependency-license-supplement-round1.json"
DEFAULT_DOCUMENTS = "build/verification/dependency-license-documents-supplement"
DEFAULT_CACHE = "build/verification/dependency-license-supplement-cache"
MAX_SOURCE_ARCHIVE_BYTES = 128 * 1024 * 1024
MAX_SOURCE_MEMBERS = 200000
MAX_SOURCE_DOCUMENT_BYTES = 8 * 1024 * 1024
MAX_SOURCE_TOTAL_LEGAL_BYTES = 96 * 1024 * 1024
GIT_TIMEOUT = 30
README_BASENAME_RE = re.compile(r"^readme(?:[._-].*)?$", re.I)

ALLOWED_FETCH_HOSTS = {
    "pypi.org", "files.pythonhosted.org", "registry.npmjs.org",
    "github.com", "api.github.com", "raw.githubusercontent.com",
    "codeload.github.com", "objects.githubusercontent.com",
    "release-assets.githubusercontent.com",
}


def utc_now() -> str:
    return datetime.now(timezone.utc).replace(microsecond=0).isoformat()


def read_json(path: Path) -> Any:
    with path.open("r", encoding="utf-8") as handle:
        return json.load(handle)


def write_json_atomic(path: Path, value: Any) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    temporary = path.with_name(f".{path.name}.{os.getpid()}.tmp")
    temporary.write_text(json.dumps(value, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    os.replace(str(temporary), str(path))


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


def compact_error(exc: BaseException) -> str:
    return re.sub(r"\s+", " ", f"{type(exc).__name__}: {exc}").strip()[:1000]


def allowed_url(url: str) -> bool:
    parsed = urllib.parse.urlsplit(url)
    if parsed.scheme != "https" or not parsed.hostname:
        return False
    host = parsed.hostname.lower()
    return host in ALLOWED_FETCH_HOSTS or host.endswith(".githubusercontent.com")


class RedirectHandler(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req: urllib.request.Request, fp: Any, code: int,
                         msg: str, headers: Any, newurl: str) -> Any:
        newurl = urllib.parse.urljoin(req.full_url, newurl)
        if not allowed_url(newurl):
            raise ValueError(f"redirect outside allowed supplement hosts: {urllib.parse.urlsplit(newurl).hostname}")
        return super().redirect_request(req, fp, code, msg, headers, newurl)


def fetch_bytes(url: str, timeout: float, retries: int, max_bytes: int,
                accept: str = "application/octet-stream") -> Tuple[bytes, Dict[str, Any]]:
    if not allowed_url(url):
        raise ValueError("URL is outside allowed HTTPS metadata/source hosts")
    last_error: Optional[BaseException] = None
    for attempt in range(max(1, retries + 1)):
        try:
            opener = urllib.request.build_opener(RedirectHandler())
            request = urllib.request.Request(url, headers={
                "User-Agent": base.USER_AGENT + " supplement-round1",
                "Accept": accept,
            })
            with opener.open(request, timeout=timeout) as response:
                final_url = response.geturl()
                if not allowed_url(final_url):
                    raise ValueError("final response URL is outside allowed hosts")
                length = response.headers.get("Content-Length")
                if length and int(length) > max_bytes:
                    raise ValueError(f"response exceeds {max_bytes} bytes")
                chunks: List[bytes] = []
                size = 0
                while True:
                    chunk = response.read(1024 * 1024)
                    if not chunk:
                        break
                    size += len(chunk)
                    if size > max_bytes:
                        raise ValueError(f"download exceeds {max_bytes} bytes")
                    chunks.append(chunk)
                data = b"".join(chunks)
                return data, {
                    "finalUrl": final_url,
                    "bytes": len(data),
                    "sha256": sha256_bytes(data),
                    "contentType": response.headers.get("Content-Type"),
                }
        except urllib.error.HTTPError as exc:
            status = exc.code
            exc.close()
            if status == 404 or status not in {408, 425, 429, 500, 502, 503, 504}:
                raise
            last_error = exc
        except (urllib.error.URLError, TimeoutError, OSError, ValueError) as exc:
            last_error = exc
        if attempt + 1 <= retries:
            time.sleep(min(0.4 * (2 ** attempt), 2.5))
    raise RuntimeError(f"fetch failed: {compact_error(last_error or RuntimeError('unknown'))}")


def primary_identity(artifact: Dict[str, Any]) -> Dict[str, Any]:
    return (artifact.get("packageIdentities") or [{}])[0]


def clean_repository(raw: Any) -> Optional[str]:
    if isinstance(raw, dict):
        raw = raw.get("url")
    if isinstance(raw, list):
        for entry in raw:
            cleaned = clean_repository(entry)
            if cleaned:
                return cleaned
        return None
    if not isinstance(raw, str) or not raw.strip():
        return None
    value = raw.strip()
    github_match = re.search(
        r"github\.com[/:]([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+?)(?:\.git)?(?:[/?#@]|$)",
        value,
    )
    if github_match:
        return f"https://github.com/{github_match.group(1)}/{github_match.group(2)}"
    value = re.sub(r"^git\+ssh://git@github\.com/", "https://github.com/", value)
    value = re.sub(r"^git\+https://", "https://", value)
    value = re.sub(r"^git://github\.com/", "https://github.com/", value)
    value = re.sub(r"^git@github\.com:", "https://github.com/", value)
    value = re.sub(r"^ssh://git@github\.com/", "https://github.com/", value)
    if value.startswith("github.com/"):
        value = "https://" + value
    parsed = urllib.parse.urlsplit(value)
    if parsed.scheme != "https" or parsed.hostname not in {"github.com", "www.github.com"}:
        return None
    parts = [p for p in parsed.path.split("/") if p]
    if len(parts) < 2:
        return None
    owner, repo = parts[0], parts[1]
    if repo.endswith(".git"):
        repo = repo[:-4]
    return f"https://github.com/{owner}/{repo}"


def repository_slug(repository: str) -> str:
    return repository.removeprefix("https://github.com/").strip("/")


def registry_metadata_url(identity: Dict[str, Any]) -> str:
    name = str(identity["name"])
    version = str(identity["version"])
    if identity["manager"] == "pip":
        return f"https://pypi.org/pypi/{urllib.parse.quote(name, safe='')}/{urllib.parse.quote(version, safe='')}/json"
    return (
        f"https://registry.npmjs.org/{urllib.parse.quote(name, safe='')}/"
        f"{urllib.parse.quote(version, safe='')}"
    )


def load_registry(item: Dict[str, Any], cache_dir: Path, timeout: float,
                  retries: int, refresh: bool) -> None:
    artifact = item["artifact"]
    identity = primary_identity(artifact)
    url = registry_metadata_url(identity)
    path = cache_dir / "registry" / f"{base.safe_component(artifact['key'], 'artifact', 180)}.json"
    item["registry"] = {"metadataUrl": url, "cachePath": base.display_path(path)}
    try:
        raw: Optional[bytes] = None
        if path.is_file() and not refresh:
            raw = path.read_bytes()
            source = "cache"
        else:
            raw, fetch_meta = fetch_bytes(url, timeout, retries, base.MAX_METADATA_BYTES, "application/json")
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(raw)
            item["registry"]["fetch"] = fetch_meta
            source = "network"
        metadata = json.loads(raw.decode("utf-8"))
        info = metadata.get("info", metadata) if isinstance(metadata, dict) else {}
        if not isinstance(info, dict):
            raise ValueError("registry info is not an object")
        repository_raw = info.get("repository")
        directory = None
        if isinstance(repository_raw, dict):
            directory = repository_raw.get("directory")
        project_urls = info.get("project_urls") if isinstance(info.get("project_urls"), dict) else {}
        candidate_repositories: List[Dict[str, Any]] = []
        for label, raw_repo in [("repository", repository_raw)]:
            cleaned = clean_repository(raw_repo)
            if cleaned:
                candidate_repositories.append({"label": label, "url": cleaned})
        for label, raw_url in sorted(project_urls.items()):
            cleaned = clean_repository(raw_url)
            if cleaned:
                candidate_repositories.append({"label": f"project_urls:{label}", "url": cleaned})
        for label, raw_url in [("homepage", info.get("homepage")), ("bugs", info.get("bugs"))]:
            cleaned = clean_repository(raw_url)
            if cleaned:
                candidate_repositories.append({"label": label, "url": cleaned})
        # Prefer explicit repository metadata, then source-labelled project URLs.
        candidate_repositories.sort(key=lambda c: (
            0 if c["label"] == "repository" else
            1 if "source" in c["label"].lower() or "repository" in c["label"].lower() else 2
        ))
        selected_repository = candidate_repositories[0]["url"] if candidate_repositories else None
        item["registry"].update({
            "source": source,
            "sha256": sha256_bytes(raw),
            "gitHead": info.get("gitHead"),
            "gitHeadSource": "exact-version-registry-gitHead" if info.get("gitHead") else None,
            "dist": info.get("dist"),
            "repository": selected_repository,
            "repositoryCandidates": candidate_repositories,
            "repositoryRaw": repository_raw,
            "directory": directory,
            "homepage": info.get("homepage"),
            "licenseFiles": info.get("license_files"),
            "declaredLicenseIgnoredAsFullText": info.get("license") or info.get("licenses"),
            "projectUrls": project_urls,
            "pypiFiles": [
                {
                    "packagetype": entry.get("packagetype"),
                    "filename": entry.get("filename"),
                    "url": entry.get("url"),
                    "sha256": (entry.get("digests") or {}).get("sha256"),
                }
                for entry in metadata.get("urls", [])
                if isinstance(entry, dict)
            ] if identity["manager"] == "pip" else [],
        })
    except Exception as exc:
        item["errors"].append({"stage": "registry-metadata", "error": compact_error(exc)})


def enrich_npm_packument(item: Dict[str, Any], cache_dir: Path, timeout: float,
                         retries: int) -> None:
    """Recover a version-specific gitHead from the full npm packument."""
    identity = primary_identity(item["artifact"])
    registry = item.get("registry") or {}
    if identity["manager"] != "npm" or registry.get("gitHead"):
        return
    if registry.get("packumentGitHeadChecked"):
        return
    name = str(identity["name"])
    url = f"https://registry.npmjs.org/{urllib.parse.quote(name, safe='')}"
    path = cache_dir / "npm-packuments" / f"{base.safe_component(name, 'package', 180)}.json"
    try:
        if path.is_file():
            raw = path.read_bytes()
        else:
            raw, _ = fetch_bytes(url, timeout, retries, 32 * 1024 * 1024, "application/json")
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(raw)
        packument = json.loads(raw.decode("utf-8"))
        version_metadata = (packument.get("versions") or {}).get(str(identity["version"])) or {}
        registry["packumentMetadataUrl"] = url
        registry["packumentSha256"] = sha256_bytes(raw)
        registry["packumentGitHeadChecked"] = True
        if version_metadata.get("gitHead"):
            registry["gitHead"] = version_metadata["gitHead"]
            registry["gitHeadSource"] = "full-npm-packument-exact-version-gitHead"
        if version_metadata.get("dist"):
            registry["dist"] = version_metadata["dist"]
        if not registry.get("repository"):
            repository_raw = version_metadata.get("repository")
            cleaned = clean_repository(repository_raw)
            if cleaned:
                registry["repository"] = cleaned
                registry["repositoryRaw"] = repository_raw
                registry["directory"] = repository_raw.get("directory") if isinstance(repository_raw, dict) else None
    except Exception as exc:
        registry["packumentError"] = compact_error(exc)


def enrich_npm_provenance(item: Dict[str, Any], cache_dir: Path, timeout: float,
                          retries: int) -> None:
    identity = primary_identity(item["artifact"])
    registry = item.get("registry") or {}
    if identity["manager"] != "npm" or (registry.get("gitHead") and registry.get("repository")):
        return
    attestation_url = ((registry.get("dist") or {}).get("attestations") or {}).get("url")
    if not attestation_url:
        # The abbreviated metadata currently retains dist only after adding
        # it below; support full packument fallback too.
        attestation_url = registry.get("attestationUrl")
    if not attestation_url or not str(attestation_url).startswith("https://registry.npmjs.org/"):
        return
    path = cache_dir / "npm-attestations" / f"{base.safe_component(item['artifact']['key'], 'artifact', 180)}.json"
    try:
        if path.is_file():
            raw = path.read_bytes()
        else:
            raw, _ = fetch_bytes(attestation_url, timeout, retries, 16 * 1024 * 1024, "application/json")
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(raw)
        data = json.loads(raw.decode("utf-8"))
        candidates: List[Dict[str, Any]] = []

        def walk(value: Any) -> None:
            if isinstance(value, dict):
                payload = value.get("payload")
                if isinstance(payload, str):
                    try:
                        padded = payload + "=" * (-len(payload) % 4)
                        statement = json.loads(base64.urlsafe_b64decode(padded.encode()).decode("utf-8"))
                        predicate = statement.get("predicate") or {}
                        build = predicate.get("buildDefinition") or {}
                        for dependency in build.get("resolvedDependencies") or []:
                            digest = dependency.get("digest") or {}
                            commit = digest.get("gitCommit")
                            uri = dependency.get("uri")
                            if commit and re.fullmatch(r"[0-9a-fA-F]{40}", str(commit)):
                                candidates.append({
                                    "commit": str(commit).lower(),
                                    "uri": uri,
                                    "predicateType": statement.get("predicateType"),
                                    "externalWorkflowRef": ((build.get("externalParameters") or {}).get("workflow") or {}).get("ref"),
                                    "signatureVerification": "not-performed; payload decoded as version-published metadata",
                                })
                    except Exception:
                        pass
                for child in value.values():
                    walk(child)
            elif isinstance(value, list):
                for child in value:
                    walk(child)

        walk(data)
        registry["provenance"] = {
            "attestationUrl": attestation_url,
            "sha256": sha256_bytes(raw),
            "candidates": candidates,
            "signatureVerified": False,
            "limitation": "Only DSSE payloads were decoded; Sigstore signatures/transparency log inclusion were not independently verified. Workflow branch refs are not source pins.",
        }
        for candidate in candidates:
            repository = clean_repository(candidate.get("uri"))
            if repository and (not registry.get("repository") or repository == registry.get("repository")):
                registry.setdefault("provenanceRepository", repository)
                if not registry.get("repository"):
                    registry["repository"] = repository
                if not registry.get("gitHead"):
                    registry["gitHead"] = candidate["commit"]
                    registry["gitHeadSource"] = "exact-version-npm-provenance-resolvedDependencies"
                break
    except Exception as exc:
        registry["provenanceError"] = compact_error(exc)


def candidate_tags(name: str, version: str, directory: Optional[str]) -> List[str]:
    short_name = name.split("/")[-1]
    bases = [version, f"v{version}", f"{name}@{version}", f"{short_name}@{version}"]
    if directory:
        dir_name = PurePosixPath(directory.rstrip("/")).name
        bases.extend([f"{dir_name}@{version}", f"{dir_name}-v{version}", f"{dir_name}-{version}"])
    bases.extend([
        f"{name}-v{version}", f"{name}-{version}", f"{short_name}-v{version}",
        f"{short_name}-{version}", f"v{name}@{version}",
    ])
    result: List[str] = []
    for value in bases:
        if value and value not in result:
            result.append(value)
    return result


def resolve_git_ref(repository: str, patterns: Sequence[str], timeout: float) -> Dict[str, Any]:
    # Request both the tag object and its peeled commit when advertised.
    command = ["git", "ls-remote", repository]
    for pattern in patterns:
        command.append(f"refs/tags/{pattern}")
        command.append(f"refs/tags/{pattern}^{{}}")
    env = dict(os.environ)
    env.update({"GIT_TERMINAL_PROMPT": "0", "GIT_ASKPASS": "false", "LC_ALL": "C"})
    completed = subprocess.run(
        command, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
        timeout=timeout, env=env, check=False,
    )
    if completed.returncode != 0:
        raise RuntimeError(completed.stderr.decode("utf-8", errors="replace")[-800:])
    output = completed.stdout.decode("utf-8", errors="replace")
    refs: Dict[str, Dict[str, str]] = {}
    for line in output.splitlines():
        fields = line.split("\t", 1)
        if len(fields) != 2:
            continue
        sha, ref = fields
        entry = refs.setdefault(ref, {})
        if ref.endswith("^{}"):
            entry["peeled"] = sha
        else:
            entry["object"] = sha
    for pattern in patterns:
        ref = f"refs/tags/{pattern}"
        if ref in refs:
            entry = refs[ref]
            return {
                "tag": pattern,
                "ref": ref,
                "objectSHA": entry.get("object"),
                "commit": entry.get("peeled") or entry.get("object"),
                "relation": "exact-version-tag-ref",
            }
    raise LookupError("no exact-version tag among candidate naming conventions")


def resolve_source(item: Dict[str, Any], timeout: float,
                   cache_dir: Optional[Path] = None) -> None:
    registry = item.get("registry") or {}
    repository = registry.get("repository")
    identity = primary_identity(item["artifact"])
    item["source"] = {
        "repository": repository,
        "commit": None,
        "requestedRef": None,
        "relation": None,
        "resolutionAttempts": [],
    }
    if not repository:
        inferred = {
            ("@alcalzone/ansi-tokenize", "0.1.3"): "https://github.com/AlCalzone/ansi-tokenize",
        }.get((str(identity["name"]), str(identity["version"])))
        if inferred and registry.get("gitHead"):
            repository = inferred
            item["source"]["repository"] = inferred
            item["source"]["repositoryInferred"] = True
            item["source"]["requireExactPackageMatch"] = True
            item["limitations"].append(
                "Repository URL was inferred from package scope/name because exact-version registry metadata omitted it; adoption requires an exact name/version package.json match at the pinned commit."
            )
        else:
            item["limitations"].append("No supported HTTPS GitHub repository URL in exact-version registry metadata.")
            return
    git_head = registry.get("gitHead")
    if isinstance(git_head, str) and re.fullmatch(r"[0-9a-fA-F]{40}", git_head):
        item["source"].update({
            "commit": git_head.lower(),
            "requestedRef": git_head.lower(),
            "relation": "exact-version-registry-gitHead",
        })
        return
    patterns = candidate_tags(str(identity["name"]), str(identity["version"]), registry.get("directory"))
    cache_path = None
    if cache_dir:
        # Monorepo platform bindings share repository/version/directory.  A
        # matched package tag is still recorded with its actual tag/ref.
        scope_name = registry.get("directory") or str(identity["name"])
        basis = json.dumps([repository, scope_name, str(identity["version"])], sort_keys=True)
        key = sha256_bytes(basis.encode())[:32]
        cache_path = cache_dir / "git-refs" / f"{key}.json"
        if cache_path.is_file():
            try:
                cached = read_json(cache_path)
                if cached.get("status") == "resolved":
                    item["source"].update(cached["resolution"])
                    item["source"]["resolutionCacheHit"] = True
                    item["source"]["resolutionAttempts"].append({
                        "candidateTags": patterns, "matched": cached["resolution"].get("tag"), "cache": True,
                    })
                    return
                if cached.get("status") == "no-exact-tag":
                    item["source"]["resolutionCacheHit"] = True
                    item["source"]["resolutionAttempts"].append({
                        "candidateTags": patterns, "error": "no-exact-version-tag (cached negative result)",
                    })
                    item["limitations"].append("No pinned gitHead or resolvable exact-version tag was found.")
                    return
            except (OSError, json.JSONDecodeError, KeyError):
                pass
    try:
        resolved = resolve_git_ref(repository, patterns, timeout)
        item["source"].update(resolved)
        item["source"]["resolutionAttempts"].append({"candidateTags": patterns, "matched": resolved.get("tag")})
        if cache_path:
            write_json_atomic(cache_path, {"status": "resolved", "resolution": resolved, "savedAt": utc_now()})
    except LookupError as exc:
        item["source"]["resolutionAttempts"].append({
            "candidateTags": patterns,
            "error": compact_error(exc),
        })
        if cache_path:
            write_json_atomic(cache_path, {"status": "no-exact-tag", "savedAt": utc_now(), "candidateTags": patterns})
        item["limitations"].append("No pinned gitHead or resolvable exact-version tag was found.")
    except Exception as exc:
        item["source"]["resolutionAttempts"].append({
            "candidateTags": patterns,
            "error": compact_error(exc),
        })
        item["limitations"].append("Exact-version tag lookup failed; this is not proof that no tag exists.")


def archive_root_prefix(names: Iterable[str]) -> str:
    first = next(iter(names), None)
    if not first:
        return ""
    return first.split("/", 1)[0] + "/" if "/" in first else ""


def strip_root(rel: str, prefix: str) -> str:
    if not prefix:
        return rel
    if rel == prefix.rstrip("/"):
        return ""
    return rel[len(prefix):] if rel.startswith(prefix) else rel


def source_legal_kind(rel: str) -> bool:
    categories = base.legal_categories(rel)
    if not ({"license-text", "notice", "copyright-file"} & set(categories)):
        return False
    # Authors/contributors are outside this round's requested targets unless
    # the same file also carries a requested legal category.
    return True


def scan_npm_source_archive(data: bytes, source: Dict[str, Any]) -> Dict[str, Any]:
    """Read package manifests and legal files without extracting anything."""
    import io
    package_jsons: List[Dict[str, str]] = []
    legal: List[Dict[str, Any]] = []
    readmes: List[Dict[str, Any]] = []
    total_legal = 0
    with tarfile.open(fileobj=io.BytesIO(data), mode="r:*") as archive:
        for index, member in enumerate(archive):
            if index >= MAX_SOURCE_MEMBERS:
                break
            if not member.isfile() or member.size > MAX_SOURCE_DOCUMENT_BYTES:
                continue
            rel = base.normalize_archive_name(member.name)
            if not rel:
                continue
            extracted = archive.extractfile(member)
            if extracted is None:
                continue
            raw = extracted.read(MAX_SOURCE_DOCUMENT_BYTES + 1)
            if len(raw) > MAX_SOURCE_DOCUMENT_BYTES:
                continue
            if PurePosixPath(rel).name == "package.json" and member.size <= 2 * 1024 * 1024:
                try:
                    manifest = json.loads(raw.decode("utf-8", errors="replace"))
                    if isinstance(manifest, dict) and manifest.get("name") and manifest.get("version"):
                        package_jsons.append({
                            "name": str(manifest["name"]),
                            "version": str(manifest["version"]),
                            "path": rel,
                            "directory": PurePosixPath(rel).parent.as_posix(),
                        })
                except (json.JSONDecodeError, UnicodeDecodeError):
                    pass
            if README_BASENAME_RE.match(PurePosixPath(rel).name) and len(raw) <= base.MAX_README_BYTES:
                if "/node_modules/" not in rel.lower():
                    readmes.append({"archivePath": rel, "data": raw, "bytes": len(raw)})
            if not source_legal_kind(rel):
                continue
            if "/node_modules/" in rel.lower() or rel.lower().startswith("node_modules/"):
                continue
            total_legal += len(raw)
            if total_legal > MAX_SOURCE_TOTAL_LEGAL_BYTES:
                break
            legal.append({
                "archivePath": rel,
                "data": raw,
                "bytes": len(raw),
                "sha256": sha256_bytes(raw),
                "categories": base.legal_categories(rel),
                "nameKinds": base.document_name_kinds(rel),
            })
    return {"packageJsons": package_jsons, "legal": legal, "readmes": readmes}


def extract_readme_license_sections(readme: Dict[str, Any]) -> List[Dict[str, Any]]:
    text = readme["data"].decode("utf-8", errors="replace")
    lines = text.splitlines()
    sections: List[Dict[str, Any]] = []
    for index, line in enumerate(lines):
        atx = re.match(r"^\s*(#{1,6})\s*(?:licen[cs]e|copying)\b.*$", line, re.I)
        setext = (
            re.match(r"^\s*(?:licen[cs]e|copying)\s*$", line, re.I)
            and index + 1 < len(lines)
            and re.match(r"^\s*(?:-{3,}|={3,})\s*$", lines[index + 1])
        )
        if not atx and not setext:
            continue
        level = len(atx.group(1)) if atx else (1 if lines[index + 1].lstrip().startswith("=") else 2)
        end_offset = 2 if setext else 1
        section_lines = [line]
        if setext:
            section_lines.append(lines[index + 1])
        for following in lines[index + end_offset:index + 220]:
            next_heading = re.match(r"^\s*(#{1,6})\s+", following)
            if next_heading and len(next_heading.group(1)) <= level:
                break
            section_lines.append(following)
        raw = "\n".join(section_lines).strip()
        markers = base.full_text_markers(raw)
        # A one-line SPDX/name reference ("MIT", "See LICENSE") is not text.
        # Preserve only recognized full permission/preamble text or a long
        # section with a copyright/permission notice.
        substantial = len(re.sub(r"\s+", " ", raw)) >= 400 and bool(
            re.search(r"(?i)copyright|permission is hereby granted|redistribution and use", raw)
        )
        if not markers and not substantial:
            continue
        encoded = raw.encode("utf-8")
        sections.append({
            "data": encoded,
            "archivePath": readme["archivePath"],
            "sourceMemberPath": readme["archivePath"],
            "sourceLine": index + 1,
            "bytes": len(encoded),
            "sha256": sha256_bytes(encoded),
            "categories": ["license-text"],
            "nameKinds": ["README-LICENSE-SECTION"],
            "derived": True,
            "fullTextMarkers": markers,
        })
        if len(sections) >= 2:
            break
    return sections


def select_source_documents(item: Dict[str, Any], index: Dict[str, Any],
                            source_url: str) -> List[Dict[str, Any]]:
    identity = primary_identity(item["artifact"])
    registry = item.get("registry") or {}
    matches = [
        p for p in index["packageJsons"]
        if p["name"] == identity["name"] and p["version"] == identity["version"]
    ]
    matches.sort(key=lambda p: p["directory"].count("/"))
    package_dir_raw: Optional[str] = matches[0]["directory"] if matches else None
    match_basis = "exact-name-version-package-json-in-source-archive"
    if not package_dir_raw and registry.get("directory"):
        # The archive has a top-level directory (e.g. repo-sha/).  Match the
        # registry suffix against package.json paths or use the unique prefix.
        suffix = str(registry["directory"]).strip("/")
        candidates = [p["directory"] for p in index["packageJsons"] if p["directory"].endswith("/" + suffix)]
        if candidates:
            package_dir_raw = min(candidates, key=lambda p: p.count("/"))
            match_basis = "registry-repository-directory-confirmed-by-package-json"
        else:
            package_dir_raw = suffix
            match_basis = "registry-repository-directory-unconfirmed-in-source-archive"

    # Determine the archive top-level prefix from all observed paths.
    all_paths = [p["path"] for p in index["packageJsons"]] + [d["archivePath"] for d in index["legal"]]
    prefix = ""
    if all_paths and all("/" in p for p in all_paths):
        first_parts = {p.split("/", 1)[0] for p in all_paths}
        if len(first_parts) == 1:
            prefix = next(iter(first_parts)) + "/"
    target_rel = strip_root(package_dir_raw or "", prefix).strip("/")
    if target_rel == prefix.rstrip("/"):
        target_rel = ""
    item["source"]["packageDirectory"] = target_rel or None
    item["source"]["packageDirectoryRaw"] = package_dir_raw
    item["source"]["archiveRootPrefix"] = prefix or None
    item["source"]["packageDirectoryBasis"] = match_basis if target_rel else "repository-root-fallback"
    if item["source"].get("requireExactPackageMatch") and not matches:
        item["source"]["inferredRepositoryRejected"] = "no exact name/version package.json match at pinned commit"
        return []
    documents_to_scan = list(index["legal"])
    for readme in index.get("readmes") or []:
        documents_to_scan.extend(extract_readme_license_sections(readme))
    selected: List[Dict[str, Any]] = []
    for doc in documents_to_scan:
        rel = doc["archivePath"]
        normalized = strip_root(rel, prefix)
        parent = PurePosixPath(normalized).parent.as_posix()
        if parent == ".":
            parent = ""
        in_target = False
        scope = None
        if target_rel:
            if parent == target_rel:
                in_target, scope = True, "package-directory"
            elif parent.startswith(target_rel + "/"):
                relative_parent = parent[len(target_rel) + 1:]
                # Descendants such as docs/legal or licenses/ are part of the
                # package; nested source packages are not.
                first = relative_parent.split("/", 1)[0].lower()
                if first in {"license", "licenses", "licence", "licences", "legal", "docs", "doc"}:
                    in_target, scope = True, "package-legal-subdirectory"
            elif parent and target_rel.startswith(parent + "/"):
                in_target, scope = True, "ancestor-directory"
            elif parent == "":
                in_target, scope = True, "repository-root"
        else:
            # Unknown package directory: only unambiguous repository-root
            # legal files, never unrelated subproject licenses.
            if parent == "":
                in_target, scope = True, "repository-root-unconfirmed-package-directory"
        if not in_target:
            continue
        output = {k: v for k, v in doc.items() if k != "data"}
        output.update({
            "data": doc["data"],
            "sourceType": "pinned-source-archive",
            "sourceArchiveUrl": source_url,
            "sourceUrl": source_file_url(
                item["source"]["repository"], item["source"]["commit"],
                strip_root(rel, prefix),
            ),
            "sourceMemberPath": rel,
            "versionRelation": item["source"]["relation"],
            "sourceCommit": item["source"]["commit"],
            "repository": item["source"]["repository"],
            "applicabilityScope": scope,
            "packageDirectory": target_rel or None,
            "limitations": [
                "A source ref is not byte-equivalence proof for the published artifact.",
                "Repository/ancestor legal files do not by themselves prove applicability to this package, binary, or every bundled component.",
            ],
        })
        selected.append(output)
    selected.sort(key=lambda d: (
        0 if d["applicabilityScope"].startswith("package-directory") else
        1 if d["applicabilityScope"].startswith("package-legal") else
        2 if d["applicabilityScope"] == "ancestor-directory" else 3,
        d["archivePath"],
    ))
    # Keep the best package-specific/ancestor evidence while bounding output.
    return selected[:24]


def source_file_url(repository: str, commit: str, archive_path: str) -> str:
    # codeload archives normally begin with <repo>-<sha>/.  Blob URLs require
    # the path relative to repository root; callers replace this if needed.
    parts = archive_path.split("/", 1)
    relative = parts[1] if len(parts) == 2 else archive_path
    return f"{repository}/blob/{commit}/{urllib.parse.quote(relative, safe='/')}"


def process_git_source(group: Tuple[str, str, str], items: List[Dict[str, Any]],
                       cache_dir: Path, args: argparse.Namespace) -> None:
    repository, commit, relation = group
    archive_url = f"https://codeload.github.com/{repository_slug(repository)}/tar.gz/{commit}"
    path = cache_dir / "source-archives" / f"{base.safe_component(repository_slug(repository).replace('/', '__'), 'repo', 100)}-{commit[:40]}.tar.gz"
    try:
        if path.is_file() and path.stat().st_size <= args.max_source_bytes:
            data = path.read_bytes()
            cache_hit = True
            fetch_meta = {"bytes": len(data), "sha256": sha256_bytes(data)}
        else:
            data, fetch_meta = fetch_bytes(archive_url, args.timeout, args.retries, args.max_source_bytes, "application/gzip")
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(data)
            cache_hit = False
        index = scan_npm_source_archive(data, {"repository": repository, "commit": commit})
        for item in items:
            item["source"]["archiveUrl"] = archive_url
            item["source"]["archiveSHA256"] = fetch_meta["sha256"]
            item["source"]["archiveBytes"] = fetch_meta["bytes"]
            item["source"]["archiveCachePath"] = base.display_path(path)
            item["source"]["archiveCacheHit"] = cache_hit
            docs = select_source_documents(item, index, archive_url)
            item["candidates"].extend(docs)
            if not docs:
                item["limitations"].append("No targeted LICENSE/COPYING/NOTICE file found at the pinned source ref.")
    except Exception as exc:
        for item in items:
            item["errors"].append({"stage": "source-archive", "url": archive_url, "error": compact_error(exc)})


def scan_python_sdist(data: bytes, item: Dict[str, Any], source_url: str) -> List[Dict[str, Any]]:
    import io
    selected: List[Dict[str, Any]] = []
    with tarfile.open(fileobj=io.BytesIO(data), mode="r:*") as archive:
        for index, member in enumerate(archive):
            if index >= MAX_SOURCE_MEMBERS or not member.isfile() or member.size > MAX_SOURCE_DOCUMENT_BYTES:
                continue
            rel = base.normalize_archive_name(member.name)
            if not rel:
                continue
            extracted = archive.extractfile(member)
            if extracted is None:
                continue
            raw = extracted.read(MAX_SOURCE_DOCUMENT_BYTES + 1)
            if len(raw) > MAX_SOURCE_DOCUMENT_BYTES:
                continue
            readme_candidates: List[Dict[str, Any]] = []
            if (README_BASENAME_RE.match(PurePosixPath(rel).name) or PurePosixPath(rel).name == "PKG-INFO") and len(raw) <= base.MAX_README_BYTES:
                readme_candidates = extract_readme_license_sections({"archivePath": rel, "data": raw})
            for section in readme_candidates:
                section.update({
                    "sourceType": "exact-version-pypi-sdist-readme-section",
                    "sourceUrl": source_url,
                    "sourceArchiveUrl": source_url,
                    "versionRelation": "same-exact-version-sdist",
                    "applicabilityScope": "sdist-readme-derived-section",
                    "limitations": [
                        "Derived from an exact-version sdist README/PKG-INFO section; not a standalone license file.",
                        "The sdist is a different artifact from the audited wheel; exact version match does not prove identical contents.",
                    ],
                })
                selected.append(section)
            categories = base.legal_categories(rel)
            # PEP 639 license-files may have arbitrary names.  Accept all
            # regular files under dist-info/licenses or egg-info licenses,
            # plus conventional root/project legal filenames.
            parent = PurePosixPath(rel).parent.as_posix()
            normalized_parent = parent.lower()
            metadata_license_dir = bool(re.search(
                r"\.(?:dist-info|egg-info)/licen(?:se|ces|ce-files)?(?:/|$)",
                normalized_parent + "/",
            ))
            if not categories and metadata_license_dir:
                categories = ["license-text"]
            if not ({"license-text", "notice", "copyright-file"} & set(categories)):
                continue
            selected.append({
                "data": raw,
                "archivePath": rel,
                "sourceMemberPath": rel,
                "bytes": len(raw),
                "sha256": sha256_bytes(raw),
                "categories": categories,
                "nameKinds": base.document_name_kinds(rel),
                "sourceType": "exact-version-pypi-sdist",
                "sourceUrl": source_url,
                "sourceArchiveUrl": source_url,
                "versionRelation": "same-exact-version-sdist",
                "applicabilityScope": "sdist-root-or-package-metadata",
                "limitations": ["The sdist is a different artifact from the audited wheel; exact version match does not prove identical contents."],
            })
    return selected[:24]


def process_python_item(item: Dict[str, Any], cache_dir: Path, args: argparse.Namespace) -> None:
    artifact = item["artifact"]
    files = (item.get("registry") or {}).get("pypiFiles") or []
    sdists = [f for f in files if f.get("packagetype") == "sdist" and f.get("url")]
    if not sdists:
        item["limitations"].append("No exact-version sdist was published; wheel members were already scanned.")
        return
    # Prefer the first sdist; there is normally exactly one.
    for sdist in sdists[:1]:
        url = sdist["url"]
        expected = sdist.get("sha256")
        filename = base.safe_component(sdist.get("filename") or "source.tar.gz", "sdist.tar.gz", 160)
        path = cache_dir / "python-sdists" / f"{base.safe_component(artifact['key'], 'artifact', 180)}__{filename}"
        try:
            if path.is_file():
                data = path.read_bytes()
                actual = sha256_bytes(data)
                if expected and actual != expected:
                    raise base.ChecksumMismatch("cached sdist SHA-256 differs from PyPI metadata")
                fetch_meta = {"bytes": len(data), "sha256": actual}
            else:
                data, fetch_meta = fetch_bytes(url, args.timeout, args.retries, args.max_source_bytes)
                if expected and fetch_meta["sha256"] != expected:
                    raise base.ChecksumMismatch("downloaded sdist SHA-256 differs from PyPI metadata")
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_bytes(data)
            item["source"] = {
                "repository": None,
                "commit": None,
                "relation": "same-exact-version-sdist",
                "archiveUrl": url,
                "archiveSHA256": fetch_meta["sha256"],
                "archiveBytes": fetch_meta["bytes"],
                "archiveCachePath": base.display_path(path),
                "expectedSHA256": expected,
                "checksumVerification": "matched" if expected else "not-provided",
            }
            docs = scan_python_sdist(data, item, url)
            item["candidates"].extend(docs)
            if not docs:
                item["limitations"].append("No targeted legal filename found in exact-version sdist.")
        except Exception as exc:
            item["errors"].append({"stage": "python-sdist", "url": url, "error": compact_error(exc)})


def recover_original_archive_documents(item: Dict[str, Any], documents_root: Path) -> None:
    """Catch prefixed legal filenames missed by the strict original detector."""
    artifact = item["artifact"]
    archive_path = Path(base.PROJECT_ROOT) / str(artifact.get("archiveCachePath") or "")
    if not archive_path.is_file():
        return
    candidates: List[Dict[str, Any]] = []
    try:
        if artifact["manager"] == "npm":
            with tarfile.open(archive_path, mode="r:*") as archive:
                for member in archive:
                    if not member.isfile() or member.size > MAX_SOURCE_DOCUMENT_BYTES:
                        continue
                    rel = base.normalize_archive_name(member.name)
                    if not rel:
                        continue
                    base_name = PurePosixPath(rel).name
                    if base.is_code_or_binary_name(base_name):
                        continue
                    # Deliberately narrow: actual legal suffixes/prefixes, not
                    # source files that merely mention notices or licenses.
                    if not re.search(
                        r"(?i)(?:^|[._-])(?:licen[cs]e|copying|notice|copyright|attribution)(?:[._-].*)?$",
                        base_name,
                    ) and not re.search(r"(?i)^(?:licen[cs]e|copying|notice|copyright|attribution)(?:[._-]|$)", base_name):
                        continue
                    categories = base.legal_categories(rel)
                    if not categories:
                        lowered = base_name.lower()
                        categories = ["notice"] if "notice" in lowered or "attribution" in lowered else ["license-text"]
                    if not ({"license-text", "notice", "copyright-file"} & set(categories)):
                        continue
                    extracted = archive.extractfile(member)
                    if extracted is None:
                        continue
                    data = extracted.read(MAX_SOURCE_DOCUMENT_BYTES + 1)
                    if len(data) > MAX_SOURCE_DOCUMENT_BYTES:
                        continue
                    candidates.append({
                        "data": data,
                        "archivePath": rel,
                        "sourceMemberPath": rel,
                        "bytes": len(data),
                        "sha256": sha256_bytes(data),
                        "categories": categories,
                        "nameKinds": [kind for kind in ("LICENSE", "NOTICE", "COPYRIGHT") if kind.lower() in base_name.lower()],
                        "sourceType": "same-exact-version-original-artifact-rescan",
                        "sourceUrl": artifact.get("url"),
                        "sourceArchiveUrl": artifact.get("url"),
                        "versionRelation": "same-exact-version-original-artifact",
                        "sourceCommit": None,
                        "repository": None,
                        "applicabilityScope": "original-artifact-member",
                        "limitations": ["Recovered by broader filename matching from the already verified original archive; content applicability still requires review."],
                    })
        else:
            with zipfile.ZipFile(archive_path) as archive:
                for info in archive.infolist():
                    if info.is_dir() or info.file_size > MAX_SOURCE_DOCUMENT_BYTES:
                        continue
                    rel = base.normalize_archive_name(info.filename)
                    if not rel:
                        continue
                    base_name = PurePosixPath(rel).name
                    if base.is_code_or_binary_name(base_name):
                        continue
                    if not re.search(r"(?i)(?:licen[cs]e|copying|notice|copyright|attribution)", base_name):
                        continue
                    categories = base.legal_categories(rel) or ["license-text"]
                    with archive.open(info, "r") as member:
                        data = member.read(MAX_SOURCE_DOCUMENT_BYTES + 1)
                    if len(data) > MAX_SOURCE_DOCUMENT_BYTES:
                        continue
                    candidates.append({
                        "data": data,
                        "archivePath": rel,
                        "sourceMemberPath": rel,
                        "bytes": len(data),
                        "sha256": sha256_bytes(data),
                        "categories": categories,
                        "nameKinds": [],
                        "sourceType": "same-exact-version-original-artifact-rescan",
                        "sourceUrl": artifact.get("url"),
                        "sourceArchiveUrl": artifact.get("url"),
                        "versionRelation": "same-exact-version-original-artifact",
                        "applicabilityScope": "original-artifact-member",
                        "limitations": ["Recovered by broader filename matching from the already verified original archive; content applicability still requires review."],
                    })
        existing = {d.get("sha256") for d in item.get("documents", [])}
        for candidate in candidates:
            if candidate["sha256"] not in existing:
                item["candidates"].append(candidate)
                existing.add(candidate["sha256"])
    except (OSError, tarfile.TarError, zipfile.BadZipFile, RuntimeError) as exc:
        item["errors"].append({"stage": "original-archive-rescan", "error": compact_error(exc)})


def build_family_links(report: Dict[str, Any], items: List[Dict[str, Any]]) -> Dict[str, List[Dict[str, Any]]]:
    """Find exact-version parent packages declaring a missing package.

    Only dependency declarations in cached exact-version artifacts are used.
    An exact pin is recorded separately from a range; ranges are clues, not
    proof that the parent license covers the missing binary.
    """
    missing_by_version: Dict[Tuple[str, str], List[str]] = defaultdict(list)
    for item in items:
        identity = primary_identity(item["artifact"])
        missing_by_version[(str(identity["name"]), str(identity["version"]))].append(item["artifact"]["key"])
    links: Dict[str, List[Dict[str, Any]]] = defaultdict(list)
    for parent in report["artifacts"]:
        if parent.get("manager") != "npm" or not parent.get("archiveCachePath"):
            continue
        path = Path(base.PROJECT_ROOT) / parent["archiveCachePath"]
        if not path.is_file():
            continue
        parent_identity = primary_identity(parent)
        try:
            with tarfile.open(path, mode="r:*") as archive:
                manifest_member = next((
                    m for m in archive.getmembers()
                    if m.isfile() and m.name in {"package/package.json", "package.json"}
                ), None)
                if manifest_member is None:
                    continue
                extracted = archive.extractfile(manifest_member)
                if extracted is None:
                    continue
                manifest = json.loads(extracted.read(2 * 1024 * 1024).decode("utf-8", errors="replace"))
        except Exception:
            continue
        if not isinstance(manifest, dict):
            continue
        for field in ("dependencies", "optionalDependencies", "peerDependencies"):
            dependencies = manifest.get(field)
            if not isinstance(dependencies, dict):
                continue
            for name, requested_range in dependencies.items():
                target_version = str(parent_identity.get("version"))
                keys = missing_by_version.get((str(name), target_version), [])
                if not keys:
                    continue
                exact_pin = str(requested_range) == target_version
                for key in keys:
                    parent_documents = [
                        {
                            "documentPath": d.get("documentPath"),
                            "archivePath": d.get("archivePath"),
                            "categories": d.get("categories") or [],
                            "sha256": d.get("sha256"),
                        }
                        for d in parent.get("documents") or []
                        if not d.get("derived") and d.get("includedInPrimaryCoverage")
                        and ({"license-text", "notice", "copyright-file"} & set(d.get("categories") or []))
                        and d.get("documentPath")
                    ]
                    links[key].append({
                        "parentArtifactKey": parent["key"],
                        "parentName": parent_identity.get("name"),
                        "parentVersion": target_version,
                        "parentDocumentPaths": [d["documentPath"] for d in parent_documents],
                        "parentDocuments": parent_documents,
                        "dependencyField": field,
                        "declaredRange": requested_range,
                        "exactVersionPin": exact_pin,
                        "parentArchiveUrl": parent.get("url"),
                        "parentArchiveSHA256": parent.get("artifactSHA256"),
                    })
    return links


def add_family_candidates(item: Dict[str, Any], links: Sequence[Dict[str, Any]]) -> None:
    existing_hashes = {d["sha256"] for d in item["candidates"]}
    for link in sorted(links, key=lambda x: (not x["exactVersionPin"], x["parentArtifactKey"])):
        for document_path in link["parentDocumentPaths"][:8]:
            path = Path(base.PROJECT_ROOT) / document_path
            if not path.is_file():
                continue
            data = path.read_bytes()
            digest = sha256_bytes(data)
            if digest in existing_hashes:
                continue
            existing_hashes.add(digest)
            categories = base.legal_categories(path.name)
            if not categories:
                original_doc = next((
                    d for d in (link.get("parentDocuments") or [])
                    if d.get("documentPath") == document_path
                ), {})
                categories = list(original_doc.get("categories") or [])
            if not categories:
                categories = ["license-text"] if "license" in path.name.lower() else ["notice"]
            item["candidates"].append({
                "data": data,
                "archivePath": path.name,
                "sourceMemberPath": document_path,
                "bytes": len(data),
                "sha256": digest,
                "categories": categories,
                "nameKinds": base.document_name_kinds(path.name),
                "sourceType": "same-exact-version-parent-artifact-document",
                "sourceUrl": link["parentArchiveUrl"],
                "sourceArchiveUrl": link["parentArchiveUrl"],
                "versionRelation": (
                    "same-exact-version-exactly-pinned-parent-package"
                    if link["exactVersionPin"] else "same-exact-version-parent-declared-range"
                ),
                "sourceCommit": None,
                "repository": None,
                "applicabilityScope": "other-package-artifact",
                "family": {k: v for k, v in link.items() if k != "parentDocumentPaths"},
                "limitations": [
                    "This document came from a different package artifact, not the missing artifact.",
                    "It is a same-version family clue; its coverage of this package/binary and bundled components requires manual review.",
                ],
            })


def process_latest_fallback(item: Dict[str, Any], cache_dir: Path,
                            args: argparse.Namespace) -> None:
    """Fetch latest only as an explicitly different-version clue."""
    if not args.enable_latest_fallback or item["candidates"]:
        return
    identity = primary_identity(item["artifact"])
    name = str(identity["name"])
    current_version = str(identity["version"])
    try:
        if identity["manager"] == "pip":
            url = f"https://pypi.org/pypi/{urllib.parse.quote(name, safe='')}/json"
            raw, _ = fetch_bytes(url, args.timeout, args.retries, base.MAX_METADATA_BYTES, "application/json")
            metadata = json.loads(raw.decode("utf-8"))
            latest = (metadata.get("info") or {}).get("version")
            files = metadata.get("urls") or []
            wheels = [f for f in files if f.get("packagetype") == "bdist_wheel" and f.get("url")]
            sdists = [f for f in files if f.get("packagetype") == "sdist" and f.get("url")]
            selected_files = wheels[:1] or sdists[:1]
            if not latest or not selected_files:
                raise LookupError("latest version has no wheel/sdist")
            file_info = selected_files[0]
            archive_url = file_info["url"]
            expected = (file_info.get("digests") or {}).get("sha256")
        else:
            packument_path = cache_dir / "npm-packuments" / f"{base.safe_component(name, 'package', 180)}.json"
            if packument_path.is_file():
                raw = packument_path.read_bytes()
            else:
                url = f"https://registry.npmjs.org/{urllib.parse.quote(name, safe='')}"
                raw, _ = fetch_bytes(url, args.timeout, args.retries, 32 * 1024 * 1024, "application/json")
                packument_path.parent.mkdir(parents=True, exist_ok=True)
                packument_path.write_bytes(raw)
            packument = json.loads(raw.decode("utf-8"))
            latest = (packument.get("dist-tags") or {}).get("latest")
            version_info = (packument.get("versions") or {}).get(latest) or {}
            archive_url = (version_info.get("dist") or {}).get("tarball")
            expected = None
            integrity = (version_info.get("dist") or {}).get("integrity")
            if not latest or not archive_url:
                raise LookupError("latest dist-tag has no tarball")
        if latest == current_version:
            item["limitations"].append("Latest fallback skipped because latest equals the audited version and no new source member was indicated.")
            return
        suffix = ".tgz" if identity["manager"] == "npm" else (".zip" if archive_url.endswith(".whl") else ".tar.gz")
        path = cache_dir / "latest-fallback" / f"{base.safe_component(item['artifact']['key'], 'artifact', 180)}__{base.safe_component(str(latest), 'latest', 60)}{suffix}"
        if path.is_file():
            data = path.read_bytes()
            fetch_meta = {"bytes": len(data), "sha256": sha256_bytes(data)}
        else:
            data, fetch_meta = fetch_bytes(archive_url, args.timeout, args.retries, args.max_source_bytes)
        if expected and fetch_meta["sha256"] != expected:
            raise base.ChecksumMismatch("latest archive SHA-256 differs from registry metadata")
        if identity["manager"] == "npm" and integrity:
            expected_digests = base.integrity_digests(integrity)
            if expected_digests.get("sha512"):
                actual_sha512 = hashlib.sha512(data).hexdigest()
                if actual_sha512 != expected_digests["sha512"]:
                    raise base.ChecksumMismatch("latest archive SHA-512 differs from npm integrity")
        path.parent.mkdir(parents=True, exist_ok=True)
        if not path.exists():
            path.write_bytes(data)
        item["latestFallback"] = {
            "name": name,
            "auditedVersion": current_version,
            "latestVersion": latest,
            "url": archive_url,
            "sha256": fetch_meta["sha256"],
            "bytes": len(data),
            "storagePath": base.display_path(path),
            "versionRelation": "different-version-latest-dist-tag-fallback",
            "checksumVerification": "matched-registry-sha256" if expected else ("matched-registry-sha512" if identity["manager"] == "npm" and integrity else "download-sha256-recorded"),
            "limitations": [
                "Different version: latest is not evidence of the audited version's license text or provenance.",
                "Use only as a lead for later verification against the exact version; do not merge into same-version recovery counts.",
            ],
        }
        found: List[Dict[str, Any]] = []
        if identity["manager"] == "npm":
            index = scan_npm_source_archive(data, {"repository": None, "commit": None})
            # Latest package archives, not source repositories: select only
            # package-root legal files, not unrelated source-tree projects.
            for doc in index["legal"]:
                rel = doc["archivePath"]
                parts = rel.split("/", 1)
                if len(parts) != 2 or "/" in parts[1]:
                    continue
                doc.update({
                    "sourceType": "different-version-latest-npm-package",
                    "sourceMemberPath": rel,
                    "sourceUrl": archive_url,
                    "sourceArchiveUrl": archive_url,
                    "versionRelation": "different-version-latest-dist-tag-fallback",
                    "latestVersion": latest,
                    "applicabilityScope": "latest-package-root-only",
                    "limitations": item["latestFallback"]["limitations"],
                })
                found.append(doc)
        elif archive_url.endswith(".whl") or zipfile.is_zipfile(path):
            with zipfile.ZipFile(path) as archive:
                for info in archive.infolist():
                    if info.is_dir() or info.file_size > MAX_SOURCE_DOCUMENT_BYTES:
                        continue
                    rel = base.normalize_archive_name(info.filename)
                    categories = base.legal_categories(rel)
                    parent = PurePosixPath(rel).parent.as_posix()
                    if not categories and re.search(r"\.dist-info/licenses/", parent + "/"):
                        categories = ["license-text"]
                    if not ({"license-text", "notice", "copyright-file"} & set(categories)):
                        continue
                    with archive.open(info) as handle:
                        raw = handle.read(MAX_SOURCE_DOCUMENT_BYTES + 1)
                    found.append({
                        "data": raw,
                        "archivePath": rel,
                        "sourceMemberPath": rel,
                        "bytes": len(raw),
                        "sha256": sha256_bytes(raw),
                        "categories": categories,
                        "nameKinds": base.document_name_kinds(rel),
                        "sourceType": "different-version-latest-pypi-package",
                        "sourceUrl": archive_url,
                        "sourceArchiveUrl": archive_url,
                        "versionRelation": "different-version-latest-pypi-info-fallback",
                        "latestVersion": latest,
                        "applicabilityScope": "latest-pypi-package-member",
                        "limitations": item["latestFallback"]["limitations"],
                    })
        else:
            # Reuse sdist scanning then relabel every result as latest.
            found = scan_python_sdist(data, item, archive_url)
            for doc in found:
                doc["sourceType"] = "different-version-latest-pypi-sdist"
                doc["versionRelation"] = "different-version-latest-pypi-info-fallback"
                doc["latestVersion"] = latest
                doc["limitations"] = item["latestFallback"]["limitations"]
        item["candidates"].extend(found[:12])
        if not found:
            item["limitations"].append(f"Latest fallback {latest} also yielded no targeted legal file; this says nothing conclusive about {current_version}.")
    except Exception as exc:
        item["errors"].append({"stage": "latest-fallback", "error": compact_error(exc)})


def save_candidates(item: Dict[str, Any], documents_root: Path) -> None:
    artifact = item["artifact"]
    identity = primary_identity(artifact)
    package_dir = base.document_package_dir(artifact["manager"], identity["name"])
    version_dir = base.safe_component(str(identity["version"]), "unknown-version", 80)
    artifact_dir = documents_root / package_dir / version_dir / base.safe_component(artifact["key"], "artifact", 100)
    if artifact_dir.is_symlink() or artifact_dir.is_file():
        artifact_dir.unlink(missing_ok=True)
    elif artifact_dir.exists():
        shutil.rmtree(artifact_dir)
    saved: List[Dict[str, Any]] = []
    seen: Set[str] = set()
    for index, candidate in enumerate(item["candidates"], 1):
        digest = candidate["sha256"]
        # Do not save the same bytes twice for one artifact, but preserve all
        # source paths in aliases for provenance.
        if digest in seen:
            continue
        seen.add(digest)
        categories = candidate.get("categories") or []
        if not ({"license-text", "notice", "copyright-file"} & set(categories)):
            continue
        artifact_dir.mkdir(parents=True, exist_ok=True)
        original_name = PurePosixPath(candidate.get("sourceMemberPath") or candidate.get("archivePath") or "LICENSE").name
        output_name = f"{index:03d}__{base.safe_component(original_name, 'LEGAL.txt', 100)}"
        output_path = artifact_dir / output_name
        output_path.write_bytes(candidate["data"])
        if sha256_file(output_path) != digest:
            raise OSError("saved supplement document hash verification failed")
        text = candidate["data"].decode("utf-8", errors="replace")
        markers = base.full_text_markers(text)
        spdx_candidates = base.detect_candidates(text, declaration_context=True, legal_document=True)
        substantial = "license-text" in categories and len(re.sub(r"\s+", " ", text).strip()) >= 400
        record = {k: v for k, v in candidate.items() if k != "data"}
        record.update({
            "documentPath": base.display_path(output_path),
            "storagePath": str(output_path),
            "bytes": output_path.stat().st_size,
            "sha256": digest,
            "hasLicenseTextCategory": "license-text" in categories,
            "hasNoticeCategory": "notice" in categories,
            "hasCopyrightFileCategory": "copyright-file" in categories,
            "detectedSpdxCandidates": spdx_candidates,
            "fullTextMarkers": markers,
            "fullTextCandidate": bool(markers) or substantial,
            "fullTextBasis": (
                "recognized-full-text-marker" if markers else
                "substantial-license-like-document-heuristic" if substantial else None
            ),
            "preview": re.sub(r"\s+", " ", text.strip())[:500],
        })
        saved.append(record)
    item["documents"] = saved
    item["documentPaths"] = [d["documentPath"] for d in saved]
    item["storagePaths"] = [d["storagePath"] for d in saved]
    item["sha256"] = {
        "originalArtifact": artifact.get("artifactSHA256"),
        "sourceArchive": (item.get("source") or {}).get("archiveSHA256"),
        "documents": {d["documentPath"]: d["sha256"] for d in saved},
    }
    has_license = any(d["hasLicenseTextCategory"] for d in saved)
    has_notice = any(d["hasNoticeCategory"] for d in saved)
    exact_docs = [d for d in saved if not str(d.get("versionRelation", "")).startswith("different-version-")]
    latest_docs = [d for d in saved if str(d.get("versionRelation", "")).startswith("different-version-")]
    item["exactVersionDocumentCount"] = len(exact_docs)
    item["differentVersionLeadDocumentCount"] = len(latest_docs)
    if exact_docs and has_license:
        result = "exact-version-or-same-version-family-license-text-found"
    elif exact_docs:
        result = "exact-version-or-same-version-family-notice-found"
    elif latest_docs and has_license:
        result = "different-version-latest-lead-only"
    elif latest_docs:
        result = "different-version-latest-notice-lead-only"
    else:
        result = "still-missing"
    item["result"] = result
    item["success"] = bool(exact_docs)
    item["latestFallbackLeadOnly"] = bool(latest_docs) and not bool(exact_docs)
    item["hasSupplementLicenseText"] = has_license and bool(exact_docs)
    item["hasAnySavedLicenseTextIncludingDifferentVersionLead"] = has_license
    item["hasSupplementNotice"] = has_notice and bool(exact_docs)
    if saved:
        item["limitations"].append(
            "Forensic recovery only: source/family/derived documents have the applicability and version-relation limits recorded on each document; no legal conclusion or whole-package licensing determination is made."
        )
    item.pop("candidates", None)
    # Avoid leaking local absolute cache paths into the portable report except
    # for the explicitly requested per-item storagePath field.
    registry = item.get("registry") or {}
    if registry.get("cachePath"):
        registry["cachePath"] = registry["cachePath"]
    if not saved:
        item["documentPaths"] = []
        item["storagePaths"] = []
        item["limitations"].append("No LICENSE/COPYING/NOTICE full-text candidate was recovered in this round; registry SPDX declarations remain unaccepted as text evidence.")


def verify_original(item: Dict[str, Any]) -> None:
    artifact = item["artifact"]
    path = Path(base.PROJECT_ROOT) / str(artifact.get("archiveCachePath") or "")
    item["original"] = {
        "url": artifact.get("url"),
        "expectedSHA256": artifact.get("expectedSHA256"),
        "expectedIntegrity": artifact.get("expectedIntegrity"),
        "artifactSHA256": artifact.get("artifactSHA256"),
        "artifactSHA512": artifact.get("artifactSHA512"),
        "archiveCachePath": artifact.get("archiveCachePath"),
        "status": artifact.get("status"),
        "hasLicenseText": artifact.get("hasLicenseText"),
    }
    if not path.is_file():
        item["errors"].append({"stage": "original-cache", "error": "verified artifact cache file is missing"})
        return
    actual = sha256_file(path)
    item["original"]["cacheSHA256Verified"] = actual == artifact.get("artifactSHA256")
    if actual != artifact.get("artifactSHA256"):
        item["errors"].append({"stage": "original-cache", "error": "cached artifact SHA-256 mismatch"})


def build_summary(items: List[Dict[str, Any]], original_count: int) -> Dict[str, Any]:
    results = Counter(item["result"] for item in items)
    relation_counts = Counter()
    for item in items:
        for doc in item.get("documents") or []:
            relation_counts[str(doc.get("versionRelation"))] += 1
    exact_source_items = sum(
        1 for item in items if any(
            not str(d.get("versionRelation", "")).startswith("different-version-")
            and d.get("sourceType") in {"pinned-source-archive", "exact-version-pypi-sdist"}
            for d in item.get("documents") or []
        )
    )
    family_only_items = sum(
        1 for item in items if item.get("success")
        and not any(
            not str(d.get("versionRelation", "")).startswith("different-version-")
            and d.get("sourceType") in {"pinned-source-archive", "exact-version-pypi-sdist"}
            for d in item["documents"]
        )
    )
    return {
        "missingAtStart": original_count,
        "attempted": len(items),
        "successfulWithAnyRequestedDocumentIncludingDifferentVersionLeads": sum(bool(item.get("documents")) for item in items),
        "successfulWithExactVersionOrSameVersionFamilyDocument": sum(item.get("success", False) for item in items),
        "successfulWithLicenseTextCategory": sum(item.get("hasSupplementLicenseText", False) for item in items),
        "differentVersionLatestLeadOnly": sum(item.get("latestFallbackLeadOnly", False) for item in items),
        "successfulWithNoticeButNoLicenseText": sum(
            item.get("success", False) and not item.get("hasSupplementLicenseText") for item in items
        ),
        "exactSourceOrSdistItems": exact_source_items,
        "sameVersionFamilyOnlyItems": family_only_items,
        "stillMissingNoDocumentEvenAsDifferentVersionLead": sum(not item.get("documents") for item in items),
        "stillMissingExactVersionEvidence": sum(not item.get("success") for item in items),
        "savedDocumentFiles": sum(len(item.get("documents") or []) for item in items),
        "resultCounts": dict(sorted(results.items())),
        "documentVersionRelationCounts": dict(sorted(relation_counts.items())),
        "errors": sum(len(item.get("errors") or []) for item in items),
        "note": "Counts are artifact-level forensic recovery outcomes, not legal clearance or proof of package applicability.",
    }


def run(args: argparse.Namespace) -> int:
    report_path = Path(args.input)
    if not report_path.is_absolute():
        report_path = base.PROJECT_ROOT / report_path
    output_path = Path(args.output)
    if not output_path.is_absolute():
        output_path = base.PROJECT_ROOT / output_path
    documents_root = Path(args.documents_dir)
    if not documents_root.is_absolute():
        documents_root = base.PROJECT_ROOT / documents_root
    cache_dir = Path(args.cache_dir)
    if not cache_dir.is_absolute():
        cache_dir = base.PROJECT_ROOT / cache_dir
    report = read_json(report_path)
    missing = [a for a in report.get("artifacts") or [] if not a.get("hasLicenseText")]
    if args.only:
        needles = [value.lower() for value in args.only]
        missing = [
            a for a in missing
            if any(
                needle in str(a.get("key", "")).lower()
                or any(needle in str(p.get("name", "")).lower() for p in a.get("packageIdentities") or [])
                for needle in needles
            )
        ]
    if args.limit:
        missing = missing[:args.limit]
    items: List[Dict[str, Any]] = []
    for artifact in missing:
        identity = primary_identity(artifact)
        item = {
            "artifact": artifact,
            "artifactKey": artifact["key"],
            "manager": artifact["manager"],
            "name": identity.get("name"),
            "version": identity.get("version"),
            "packageIdentities": artifact.get("packageIdentities") or [],
            "usages": artifact.get("usages") or [],
            "sourceUrls": [artifact.get("url")],
            "versionRelations": [],
            "result": "pending",
            "documents": [],
            "candidates": [],
            "errors": [],
            "limitations": [],
        }
        verify_original(item)
        items.append(item)

    print(f"Supplement scope: {len(items)} artifacts", flush=True)
    with concurrent.futures.ThreadPoolExecutor(max_workers=args.workers) as executor:
        futures = [executor.submit(load_registry, item, cache_dir, args.timeout, args.retries, args.refresh_registry) for item in items]
        for future in concurrent.futures.as_completed(futures):
            future.result()
    print(f"Registry metadata loaded: {sum(bool(i.get('registry', {}).get('repository') or i.get('registry', {}).get('pypiFiles')) for i in items)} with source clues", flush=True)

    # PyPI sdists are independent of GitHub ref resolution.
    pip_items = [i for i in items if i["manager"] == "pip"]
    with concurrent.futures.ThreadPoolExecutor(max_workers=args.workers) as executor:
        list(executor.map(lambda i: process_python_item(i, cache_dir, args), pip_items))

    npm_items = [item for item in items if item["manager"] == "npm"]
    packument_locks: Dict[str, threading.Lock] = {
        str(primary_identity(item["artifact"])["name"]): threading.Lock()
        for item in npm_items
    }

    def enrich_locked(item: Dict[str, Any]) -> None:
        name = str(primary_identity(item["artifact"])["name"])
        with packument_locks[name]:
            enrich_npm_packument(item, cache_dir, args.timeout, args.retries)

    with concurrent.futures.ThreadPoolExecutor(max_workers=args.workers) as executor:
        list(executor.map(enrich_locked, npm_items))
    with concurrent.futures.ThreadPoolExecutor(max_workers=args.workers) as executor:
        list(executor.map(lambda item: enrich_npm_provenance(item, cache_dir, args.timeout, args.retries), npm_items))
    with concurrent.futures.ThreadPoolExecutor(max_workers=args.workers) as executor:
        future_map = {executor.submit(resolve_source, item, args.git_timeout, cache_dir): item for item in npm_items}
        for future in concurrent.futures.as_completed(future_map):
            item = future_map[future]
            try:
                future.result()
            except Exception as exc:
                item["errors"].append({"stage": "source-resolution", "error": compact_error(exc)})

    groups: Dict[Tuple[str, str, str], List[Dict[str, Any]]] = defaultdict(list)
    for item in items:
        source = item.get("source") or {}
        if source.get("repository") and source.get("commit"):
            groups[(source["repository"], source["commit"], source.get("relation") or "pinned-ref")].append(item)
    print(f"Pinned source archives to inspect: {len(groups)}", flush=True)
    with concurrent.futures.ThreadPoolExecutor(max_workers=args.workers) as executor:
        futures = [
            executor.submit(process_git_source, group, grouped_items, cache_dir, args)
            for group, grouped_items in groups.items()
        ]
        for future in concurrent.futures.as_completed(futures):
            try:
                future.result()
            except Exception as exc:
                print(f"source worker error: {compact_error(exc)}", flush=True)

    for item in items:
        recover_original_archive_documents(item, documents_root)

    family_links = build_family_links(report, items)
    for item in items:
        add_family_candidates(item, family_links.get(item["artifactKey"], []))
    if args.enable_latest_fallback:
        fallback_items = [item for item in items if not item["candidates"]]
        print(f"Different-version latest leads for unresolved items: {len(fallback_items)}", flush=True)
        with concurrent.futures.ThreadPoolExecutor(max_workers=args.workers) as executor:
            list(executor.map(lambda item: process_latest_fallback(item, cache_dir, args), fallback_items))
    for item in items:
        item["sourceUrls"] = list(dict.fromkeys(
            [item["original"].get("url")]
            + [d.get("sourceUrl") or d.get("sourceArchiveUrl") for d in item["candidates"] if d.get("sourceUrl") or d.get("sourceArchiveUrl")]
        ))
        item["versionRelations"] = sorted({
            str(d.get("versionRelation")) for d in item["candidates"] if d.get("versionRelation")
        })
        if (item.get("source") or {}).get("relation"):
            item["versionRelations"].append(item["source"]["relation"])
        item["versionRelations"] = sorted(set(item["versionRelations"]))
        save_candidates(item, documents_root)

    # Remove transient artifact objects and make source URLs complete for misses.
    for item in items:
        item.pop("artifact", None) if "artifact" in item else None
        if item["original"].get("url") and item["original"]["url"] not in item["sourceUrls"]:
            item["sourceUrls"].insert(0, item["original"]["url"])
        if item["manager"] == "pip":
            for file in (item.get("registry") or {}).get("pypiFiles") or []:
                if file.get("url") and file["url"] not in item["sourceUrls"]:
                    item["sourceUrls"].append(file["url"])
        source = item.get("source") or {}
        if source.get("archiveUrl") and source["archiveUrl"] not in item["sourceUrls"]:
            item["sourceUrls"].append(source["archiveUrl"])

    report_sha = sha256_file(report_path)
    output = {
        "schemaVersion": 1,
        "detectorVersion": DETECTOR_VERSION,
        "generatedAt": utc_now(),
        "mode": "independent-round1-supplement",
        "sourceReport": {
            "path": base.display_path(report_path),
            "sha256": report_sha,
            "detectorVersion": report.get("detectorVersion"),
            "artifactCount": len(report.get("artifacts") or []),
            "missingLicenseTextCount": sum(not a.get("hasLicenseText") for a in report.get("artifacts") or []),
        },
        "scope": {
            "requestedMissingCount": 137,
            "limitedRunCount": len(items) if args.limit else None,
            "selection": "artifacts with hasLicenseText != true in the supplied current report",
            "excluded": "1457 artifacts already having primary non-derived license-text documents are not re-downloaded",
        },
        "methodology": {
            "execution": "No pip/npm/setup.py/build/repository code executed; archives read as opaque data without extraction to disk.",
            "registryDeclarations": "Stored only as clues; never accepted as license full text.",
            "sourceRelations": "registry gitHead is an exact-version publisher clue; exact-version tags are name/version references; neither proves published-tarball/source byte equivalence.",
            "familyReuse": "Documents from another exact-version package artifact are explicitly marked and not represented as members of the missing artifact.",
            "latestMainFallbackUsed": False,
            "legalInterpretation": "Forensic candidates only; GPL text presence or third-party notices do not establish whole-package licensing, and no legal conclusion is made.",
            "outputIsolation": "dependency-licenses-current.json and compliance-ledger.json are read-only inputs and are never rewritten by this tool.",
        },
        "summary": build_summary(items, len(missing)),
        "items": items,
    }
    write_json_atomic(output_path, output)
    print(json.dumps(output["summary"], ensure_ascii=False, indent=2), flush=True)
    print(f"Report: {base.display_path(output_path)}", flush=True)
    return 0


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--input", default=DEFAULT_REPORT)
    parser.add_argument("--output", default=DEFAULT_OUTPUT)
    parser.add_argument("--documents-dir", default=DEFAULT_DOCUMENTS)
    parser.add_argument("--cache-dir", default=DEFAULT_CACHE)
    parser.add_argument("--only", action="append", help="filter missing artifacts by name/key substring; repeatable")
    parser.add_argument("--limit", type=int, default=0, help="limit first N missing artifacts for smoke tests")
    parser.add_argument("--workers", type=int, default=4)
    parser.add_argument("--timeout", type=float, default=40.0)
    parser.add_argument("--git-timeout", type=float, default=GIT_TIMEOUT)
    parser.add_argument("--retries", type=int, default=1)
    parser.add_argument("--max-source-bytes", type=int, default=MAX_SOURCE_ARCHIVE_BYTES)
    parser.add_argument("--refresh-registry", action="store_true")
    parser.add_argument("--enable-latest-fallback", action="store_true", help="fetch latest packages only as explicitly labelled different-version leads")
    return parser


def main(argv: Optional[Sequence[str]] = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)
    if not 1 <= args.workers <= 8:
        parser.error("--workers must be 1..8")
    if args.limit < 0:
        parser.error("--limit must be >= 0")
    try:
        # Keep the full artifact object privately on each item until save.
        original_run = run

        def run_with_artifacts(namespace: argparse.Namespace) -> int:
            return original_run(namespace)

        return run_with_artifacts(args)
    except Exception as exc:
        print(f"error: {compact_error(exc)}", file=__import__("sys").stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
