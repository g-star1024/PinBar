#!/usr/bin/env python3
"""Collect public provenance evidence for the 36 unaudited external CLIs.

The audit is deliberately read-only and conservative.  It queries package
registries, uses git ls-remote (never gh and never a clone), and retrieves
license/manifest text from GitHub raw URLs.  Registry license fields are
declarations, not legal conclusions.  Every emitted releaseAllowed is false.
"""

import argparse
import base64
import concurrent.futures
import datetime as dt
import hashlib
import http.client
import io
import json
import os
import re
import tarfile
import zipfile
import shlex
import subprocess
import sys
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

SCHEMA_VERSION = 1
USER_AGENT = "PinBar-external-provenance-audit/1.0"
MAX_RESPONSE_BYTES = 12 * 1024 * 1024
LATEST = {"", "latest", "bundled", "unknown", "null", "none"}
LICENSE_NAMES = (
    "LICENSE", "LICENSE.md", "LICENSE.txt", "LICENSE.rst", "LICENSE.MD",
    "LICENSE", "LICENCE", "LICENCE.md", "LICENCE.txt", "COPYING",
    "COPYING.md", "COPYING.txt", "COPYRIGHT",
)
MULTI_LICENSE_NAMES = (
    "LICENSE-MIT", "LICENSE-MIT.txt", "LICENSE-MIT.md",
    "LICENSE-APACHE", "LICENSE-APACHE.txt", "LICENSE-APACHE.md",
    "LICENSE-APACHE-2.0", "LICENSE-Apache-2.0", "LICENSE-GPL",
    "LICENSE-GPL-3.0", "LICENSE-BSD", "LICENSES/MIT.txt",
    "LICENSES/Apache-2.0.txt",
)
NOTICE_NAMES = (
    "NOTICE", "NOTICE.txt", "NOTICE.md", "NOTICE.rst", "THIRD_PARTY_NOTICES",
    "THIRD_PARTY_NOTICES.txt", "THIRD-PARTY-NOTICES", "NOTICES",
)
MANIFEST_NAMES = {
    "npm": ("package.json",),
    "pip": ("pyproject.toml", "setup.py", "setup.cfg"),
    "uv": ("pyproject.toml", "setup.py", "setup.cfg"),
    "cargo": ("Cargo.toml",),
    "go": ("go.mod",),
}
SOURCE_KEYS = {
    "source", "source code", "source repository", "repository", "code",
    "code repository", "vcs", "github", "gitlab", "bitbucket",
}
RESTRICTIVE_RE = re.compile(
    r"\b(?:proprietary|all rights reserved|confidential and proprietary|"
    r"commercial license|commercial use requires|enterprise license|"
    r"subscription license|closed[- ]source)\b", re.I
)


def now_iso():
    return dt.datetime.now(dt.timezone.utc).replace(microsecond=0).isoformat()


def sha256(data):
    return hashlib.sha256(data).hexdigest()


def clean_text(data):
    return data.decode("utf-8", "replace")


def compact(value):
    if value is None:
        return None
    if isinstance(value, (str, int, float, bool)):
        return value
    return str(value)


def valid_version(value):
    return str(value).strip() if value is not None and str(value).strip().lower() not in LATEST else None


def normalize_github(value):
    """Return a canonical GitHub repository URL; never accepts a homepage."""
    if not value:
        return None
    text = str(value).strip()
    if text.startswith("github:"):
        text = "https://github.com/" + text.split(":", 1)[1]
    if text.startswith("git@github.com:"):
        text = "https://github.com/" + text.split(":", 1)[1]
    if text.startswith("git+"):
        text = text[4:]
    match = re.search(
        r"github\.com[/:]([^/\s]+)/([^/\s#?]+)", text, re.I
    )
    if not match:
        return None
    owner = match.group(1)
    repo = match.group(2)
    repo = re.sub(r"\.git$", "", repo)
    repo = repo.split("@", 1)[0]
    if owner.lower() in {"topics", "orgs", "search", "features"}:
        return None
    return "https://github.com/{}/{}".format(owner, repo)


def canonical_repository(value):
    if not value:
        return None
    text = str(value)
    github = normalize_github(text)
    if github:
        return github
    if text.startswith("git+"):
        text = text[4:]
    if text.startswith("https://") or text.startswith("http://"):
        return text.split("#", 1)[0].rstrip("/")
    return None


def extract_github_url(text):
    match = re.search(
        r"(?:git\+)?https://github\.com/[^\s\"'<>]+", str(text or "")
    )
    if not match:
        return None
    value = match.group(0).rstrip(".,;)")
    return value


def parse_git_reference(value):
    """Parse git+https URL @ref and subdirectory without fetching anything."""
    if not value:
        return {}
    text = str(value)
    result = {}
    fragment = urllib.parse.urlsplit(text).fragment
    if fragment:
        params = urllib.parse.parse_qs(fragment)
        if params.get("subdirectory"):
            result["subdirectory"] = params["subdirectory"][0]
    base = text.split("#", 1)[0]
    match = re.search(r"github\.com/[^/\s]+/[^/\s]+?\.git@([^/\s]+)$", base)
    if match:
        result["ref"] = urllib.parse.unquote(match.group(1))
    else:
        match = re.search(r"github\.com/[^/\s]+/[^/\s@]+@([^/\s]+)$", base)
        if match and not base.rstrip("/").endswith("github.com"):
            result["ref"] = urllib.parse.unquote(match.group(1))
    repo = normalize_github(text)
    if repo:
        result["repository"] = repo
    return result


def split_requirement(token):
    match = re.match(
        r"^([A-Za-z0-9][A-Za-z0-9._-]*)(?:\[[^\]]+\])?"
        r"(===|==|>=|<=|~=|!=|>|<)?([A-Za-z0-9.*+!_-]+)?$",
        token,
    )
    if not match:
        return None
    name, op, version = match.groups()
    return {
        "name": name,
        "operator": op,
        "version": version,
        "exact": op in {"==", "==="} and bool(version) and "*" not in version,
        "spec": token,
    }


def parse_npm_package(token):
    if not token or token.startswith(("-", "git+", "http:", "https:", "file:", ".", "/")):
        return None
    if token.startswith("@"):
        slash = token.find("/")
        at = token.rfind("@")
        if slash > 0 and at > slash:
            name, version = token[:at], token[at + 1:]
        else:
            name, version = token, None
    else:
        at = token.rfind("@")
        if at > 0:
            name, version = token[:at], token[at + 1:]
        else:
            name, version = token, None
    if not name:
        return None
    return {
        "name": name,
        "operator": "@" if version else None,
        "version": version or None,
        "exact": bool(version and re.match(r"^\d+\.\d+\.\d+", version)),
        "spec": token,
    }


class Fetcher:
    def __init__(self, timeout=25.0, retries=2):
        self.timeout = timeout
        self.retries = retries
        self.lock = threading.Lock()
        self.last_request = {}

    def _throttle(self, url):
        host = urllib.parse.urlsplit(url).netloc.lower()
        interval = 0.12
        if "github.com" in host or "githubusercontent.com" in host:
            interval = 0.08
        with self.lock:
            previous = self.last_request.get(host, 0.0)
            now = time.monotonic()
            scheduled = max(now, previous + interval)
            self.last_request[host] = scheduled
        delay = scheduled - time.monotonic()
        if delay > 0:
            time.sleep(delay)

    def get(self, url, max_bytes=MAX_RESPONSE_BYTES):
        last_error = None
        for attempt in range(self.retries + 1):
            self._throttle(url)
            request = urllib.request.Request(url, headers={
                "User-Agent": USER_AGENT,
                "Accept": "application/json, text/plain, */*",
                "Accept-Encoding": "identity",
            })
            try:
                with urllib.request.urlopen(request, timeout=self.timeout) as response:
                    data = response.read(max_bytes + 1)
                    if len(data) > max_bytes:
                        return {"url": url, "ok": False, "status": response.status,
                                "error": "response exceeded {} bytes".format(max_bytes)}
                    return {"url": url, "ok": True, "status": response.status,
                            "data": data, "sha256": sha256(data)}
            except urllib.error.HTTPError as exc:
                body = exc.read(2048) if exc.fp else b""
                message = "HTTP {} {}".format(exc.code, clean_text(body)[:300]).strip()
                result = {"url": url, "ok": False, "status": exc.code, "error": message}
                if exc.code == 429 or 500 <= exc.code <= 599:
                    last_error = result
                    if attempt < self.retries:
                        retry_after = exc.headers.get("Retry-After") if exc.headers else None
                        try:
                            delay = min(float(retry_after), 10.0)
                        except (TypeError, ValueError):
                            delay = 1.0 * (attempt + 1)
                        time.sleep(max(delay, 0.5))
                        continue
                return result
            except (urllib.error.URLError, TimeoutError, OSError) as exc:
                last_error = {"url": url, "ok": False, "status": None,
                              "error": "{}: {}".format(type(exc).__name__, exc)}
                if attempt < self.retries:
                    time.sleep(0.8 * (attempt + 1))
                    continue
                return last_error
        return last_error or {"url": url, "ok": False, "error": "unknown fetch error"}

    def json(self, url):
        result = self.get(url)
        if not result.get("ok"):
            return result, None
        try:
            return result, json.loads(result["data"].decode("utf-8"))
        except (ValueError, UnicodeDecodeError) as exc:
            result = dict(result)
            result["ok"] = False
            result["error"] = "invalid JSON: {}".format(exc)
            return result, None


class GitProbe:
    def __init__(self, timeout=50.0):
        self.timeout = timeout
        self.lock = threading.Lock()
        self.last_request = 0.0

    def ls_remote(self, repository):
        with self.lock:
            delay = max(0.0, self.last_request + 0.25 - time.monotonic())
            self.last_request = time.monotonic() + max(delay, 0.0)
        if delay:
            time.sleep(delay)
        command = [
            "git", "-c", "credential.helper=", "-c", "core.askpass=true",
            # Do not use --heads/--tags here: with those selectors git may
            # omit HEAD itself, which is needed for the symbolic default branch.
            "ls-remote", "--symref", repository,
        ]
        env = dict(os.environ)
        env.update({"GIT_TERMINAL_PROMPT": "0", "LC_ALL": "C"})
        last = None
        for attempt in range(2):
            try:
                proc = subprocess.run(
                    command, capture_output=True, text=True, timeout=self.timeout,
                    env=env, check=False,
                )
            except subprocess.TimeoutExpired:
                last = {"error": "git ls-remote timed out after {}s".format(self.timeout)}
                continue
            except OSError as exc:
                return {"ok": False, "error": "git unavailable: {}".format(exc)}
            if proc.returncode == 0:
                return self._parse(proc.stdout)
            last = {
                "ok": False,
                "error": (proc.stderr or proc.stdout or "git ls-remote failed").strip()[-1600:],
                "exitCode": proc.returncode,
            }
            if "rate limit" in str(last["error"]).lower() or "connection" in str(last["error"]).lower():
                time.sleep(2.0 * (attempt + 1))
                continue
            break
        return last or {"ok": False, "error": "git ls-remote failed"}

    @staticmethod
    def _parse(output):
        refs = {}
        peeled = {}
        default_branch = None
        head_commit = None
        for line in output.splitlines():
            if line.startswith("ref: "):
                match = re.match(r"ref:\s+refs/heads/(\S+)\s+HEAD", line)
                if match:
                    default_branch = match.group(1)
                continue
            parts = line.split("\t", 1)
            if len(parts) != 2:
                continue
            commit, ref = parts
            if ref == "HEAD":
                head_commit = commit
            elif ref.endswith("^{}"):
                peeled[ref[:-3]] = commit
            else:
                refs[ref] = commit
        if not head_commit and default_branch:
            head_commit = refs.get("refs/heads/" + default_branch)
        return {
            "ok": True, "refs": refs, "peeled": peeled,
            "defaultBranch": default_branch, "headCommit": head_commit,
        }


def parse_install(entry, reg):
    command = reg.get("install_cmd") or ""
    notes = reg.get("install_notes") or ""
    manager = str(reg.get("package_manager") or "").lower()
    if not manager:
        lowered = command.lower()
        if "npm " in lowered:
            manager = "npm"
        elif "brew " in lowered:
            manager = "brew"
        elif "cargo " in lowered:
            manager = "cargo"
        elif "go install" in lowered:
            manager = "go"
        elif "pip " in lowered or "uv tool" in lowered:
            manager = "uv" if lowered.startswith("uv ") else "pip"
        elif "curl" in lowered:
            manager = "script"
        elif entry.get("version") == "bundled":
            manager = "bundled"
    parsed = {
        "manager": manager or "unknown",
        "command": command or None,
        "installNotes": notes or None,
        "pinned": False,
        "package": None,
        "additionalPackages": [],
        "git": {},
        "goModule": None,
        "goVersion": None,
        "brewToken": None,
        "brewCask": "--cask" in command,
        "scriptURLs": [],
    }
    git_url = extract_github_url(command) or extract_github_url(notes)
    if git_url:
        parsed["git"] = parse_git_reference(git_url)
        if parsed["git"].get("ref"):
            parsed["pinned"] = True
    if manager == "npm" or "npm install" in command:
        tokens = shlex.split(command)
        packages = []
        if "install" in tokens:
            tail = tokens[tokens.index("install") + 1:]
            skip_next = False
            for token in tail:
                if skip_next:
                    skip_next = False
                    continue
                if token in {"--prefix", "--registry", "--tag", "--cache"}:
                    skip_next = True
                    continue
                if token.startswith("-"):
                    continue
                package = parse_npm_package(token)
                if package:
                    packages.append(package)
        if not packages and reg.get("npm_package"):
            package = parse_npm_package(reg["npm_package"])
            if package:
                packages.append(package)
        if packages:
            parsed["package"] = packages[0]
            parsed["additionalPackages"] = packages[1:]
            parsed["pinned"] = bool(packages[0]["exact"])
    elif manager in {"pip", "uv"} or re.search(r"\bpip\s+install", command):
        tokens = shlex.split(command)
        if "install" in tokens:
            tail = tokens[tokens.index("install") + 1:]
            skip_next = False
            for token in tail:
                if skip_next:
                    skip_next = False
                    continue
                if token in {"--index-url", "--extra-index-url", "--requirement", "-r",
                             "--constraint", "-c", "--find-links", "-f", "--python"}:
                    skip_next = True
                    continue
                if token.startswith("-") or token.startswith("git+") or "://" in token:
                    continue
                requirement = split_requirement(token)
                if requirement:
                    parsed["package"] = requirement
                    parsed["pinned"] = bool(requirement["exact"])
                    break
        if not parsed["package"] and not parsed["git"].get("repository") and reg.get("uninstall_cmd"):
            match = re.search(r"pip\s+uninstall[^\n]*?\s([A-Za-z0-9][A-Za-z0-9._-]+)\s*$",
                              reg["uninstall_cmd"].strip())
            if match:
                parsed["package"] = {
                    "name": match.group(1), "operator": None, "version": None,
                    "exact": False, "spec": match.group(1),
                    "evidence": "registry.uninstall_cmd",
                }
    elif manager == "go" or command.startswith("go install"):
        match = re.search(r"go\s+install\s+(\S+)@(\S+)", command)
        if match:
            parsed["goModule"], parsed["goVersion"] = match.groups()
            parsed["pinned"] = bool(re.match(r"^v?\d+\.\d+\.\d+", parsed["goVersion"]))
            if not parsed["git"].get("repository"):
                parts = parsed["goModule"].split("/")
                if len(parts) >= 3 and parts[0] == "github.com":
                    parsed["git"]["repository"] = "https://github.com/{}/{}".format(parts[1], parts[2])
            if parsed.get("goVersion"):
                parsed["git"]["ref"] = parsed["goVersion"]
    elif manager == "cargo":
        match = re.search(r"--tag\s+(\S+)", command)
        if match:
            parsed["git"]["ref"] = match.group(1)
            parsed["pinned"] = True
        match = re.search(r"--(?:rev|branch)\s+(\S+)", command)
        if match and not parsed["git"].get("ref"):
            parsed["git"]["ref"] = match.group(1)
            parsed["pinned"] = "--rev" in command
    elif manager == "brew":
        tokens = shlex.split(command)
        for token in reversed(tokens):
            if token.startswith("-") or token in {"install", "brew"}:
                continue
            parsed["brewToken"] = token
            break
        parsed["pinned"] = False
    combined = "\n".join([command, notes])
    parsed["scriptURLs"] = re.findall(r"https?://[^\s\"'<>]+(?:\.sh|\.cmd|/cli|install[^ \s\"'<>]*)", combined)
    parsed["pipeToShell"] = bool(re.search(r"\|\s*(?:bash|sh|zsh)\b", combined)) or "install.cmd" in combined
    return parsed


def source_candidates(entry, reg, install, package_sources):
    candidates = []
    seen = set()

    def add(url, origin, kind="declared-source"):
        repo = canonical_repository(url)
        if not repo or repo in seen:
            return
        seen.add(repo)
        candidates.append({"repository": repo, "origin": origin, "kind": kind})

    if reg.get("source_url"):
        add(reg["source_url"], "upstream-registry.source_url")
    if install["git"].get("repository"):
        add(install["git"]["repository"], "registry.install_cmd")
    if entry.get("sourceURL"):
        add(entry["sourceURL"], "catalog.sourceURL")
    for item in package_sources:
        add(item.get("url"), item.get("origin"), item.get("kind", "package-metadata-repository"))
    return candidates


def source_urls_from_npm(doc):
    sources = []
    repository = doc.get("repository")
    if isinstance(repository, dict):
        url = repository.get("url")
        directory = repository.get("directory")
    else:
        url = repository
        directory = None
    if url:
        sources.append({"url": url, "origin": "npm.repository", "directory": directory})
    return sources


def source_urls_from_pypi(info):
    sources = []
    urls = info.get("project_urls") or {}
    if isinstance(urls, dict):
        for key, value in urls.items():
            if str(key).strip().lower() in SOURCE_KEYS and value:
                sources.append({"url": value, "origin": "pypi.project_urls." + str(key)})
    return sources


def resolve_npm(package, catalog_version, fetcher, errors):
    name = package["name"]
    explicit = valid_version(package.get("version"))
    # An unpinned install resolves to the current latest, not necessarily the
    # historical catalog version.  Preserve the latter separately below.
    requested = explicit
    encoded = urllib.parse.quote(name, safe="")
    base = "https://registry.npmjs.org/{}".format(encoded)
    selected_url = base + "/" + urllib.parse.quote(requested or "latest", safe="")
    response, doc = fetcher.json(selected_url)
    if not doc:
        errors.append({"stage": "npm", "package": name, "url": selected_url,
                       "error": response.get("error", "registry response unavailable")})
        if requested:
            response, doc = fetcher.json(base + "/latest")
            if doc:
                errors.append({"stage": "npm-version-fallback", "package": name,
                               "requestedVersion": requested,
                               "error": "requested version unavailable; using latest for supplementary evidence"})
    if not doc:
        return {"manager": "npm", "name": name, "requestedVersion": requested,
                "resolvedVersion": None, "errors": errors}, []
    latest_version = doc.get("version")
    if requested and doc.get("version") != requested:
        latest_response, latest_doc = fetcher.json(base + "/latest")
        if latest_doc:
            latest_version = latest_doc.get("version")
    dist = doc.get("dist") or {}
    scripts = doc.get("scripts") or {}
    lifecycle = {key: scripts.get(key) for key in ("preinstall", "install", "postinstall") if scripts.get(key)}
    declarations = doc.get("licenses")
    if not declarations:
        declarations = [doc.get("license")] if doc.get("license") else []
    declarations = [x.get("type") if isinstance(x, dict) else x for x in declarations]
    result = {
        "manager": "npm",
        "name": name,
        "requestedVersion": requested,
        "resolvedVersion": doc.get("version"),
        "latestVersion": latest_version,
        "versionURL": selected_url,
        "tarballURL": dist.get("tarball"),
        "integrity": dist.get("integrity"),
        "shasum": dist.get("shasum"),
        "gitHead": doc.get("gitHead"),
        "declaredLicenses": [compact(x) for x in declarations if x],
        "declaredLicenseEvidence": "npm manifest declaration only; not a legal conclusion",
        "repository": doc.get("repository"),
        "installationScripts": lifecycle,
        "hasInstallScriptDeclaration": bool(doc.get("hasInstallScript")),
        "attestations": dist.get("attestations"),
        "errors": [],
    }
    return result, source_urls_from_npm(doc)


def resolve_pypi(package, catalog_version, fetcher, errors):
    name = package["name"]
    encoded = urllib.parse.quote(name, safe="")
    url = "https://pypi.org/pypi/{}/json".format(encoded)
    response, doc = fetcher.json(url)
    if not doc:
        errors.append({"stage": "pypi", "package": name, "url": url,
                       "error": response.get("error", "registry response unavailable")})
        return {"manager": "pypi", "name": name, "requestedVersion": catalog_version,
                "resolvedVersion": None, "errors": errors}, []
    info = doc.get("info") or {}
    releases = doc.get("releases") or {}
    explicit = valid_version(package.get("version")) if package.get("exact") else None
    requested = explicit
    selected = requested if requested in releases and releases.get(requested) else info.get("version")
    files = releases.get(selected) or []
    if requested and selected != requested:
        errors.append({"stage": "pypi-version", "package": name,
                       "requestedVersion": requested,
                       "error": "requested/catalog version has no release files; selected latest {}".format(selected)})
    artifacts = []
    for item in files:
        digests = item.get("digests") or {}
        artifacts.append({
            "filename": item.get("filename"),
            "packageType": item.get("packagetype"),
            "url": item.get("url"),
            "sha256": digests.get("sha256"),
            "blake2b256": digests.get("blake2b_256"),
            "size": item.get("size"),
            "uploadTime": item.get("upload_time_iso_8601") or item.get("upload_time"),
            "yanked": item.get("yanked"),
            "requiresPython": item.get("requires_python"),
        })
    declarations = []
    for value in (info.get("license_expression"), info.get("license")):
        if value and value not in declarations:
            declarations.append(compact(value))
    declarations.extend(info.get("classifiers") or [])
    result = {
        "manager": "pypi",
        "name": name,
        "requestedVersion": requested,
        "resolvedVersion": selected,
        "latestVersion": info.get("version"),
        "versionURL": "https://pypi.org/pypi/{}/{}/json".format(encoded, urllib.parse.quote(selected or "")),
        "artifacts": artifacts,
        "sourceTarballs": [x for x in artifacts if x["packageType"] == "sdist"],
        "wheels": [x for x in artifacts if x["packageType"] == "bdist_wheel"],
        "declaredLicenses": declarations,
        "declaredLicenseEvidence": "PyPI metadata/classifiers only; not a legal conclusion",
        "projectURLs": info.get("project_urls") or {},
        "requiresPython": info.get("requires_python"),
        "errors": [],
    }
    return result, source_urls_from_pypi(info)


def resolve_brew(install, fetcher, errors):
    token = install.get("brewToken")
    if not token:
        return None
    if install.get("brewCask"):
        url = "https://formulae.brew.sh/api/cask/{}.json".format(urllib.parse.quote(token))
        response, doc = fetcher.json(url)
        if not doc:
            errors.append({"stage": "homebrew-cask", "package": token, "url": url,
                           "error": response.get("error", "cask unavailable")})
            return {"manager": "brew-cask", "name": token, "resolvedVersion": None}
        artifacts = []
        variants = doc.get("variations") or {}
        for key, value in variants.items():
            if isinstance(value, dict) and value.get("url"):
                artifacts.append({"variant": key, "url": value.get("url"), "sha256": value.get("sha256")})
        if doc.get("url"):
            artifacts.insert(0, {"variant": "default", "url": doc.get("url"), "sha256": doc.get("sha256")})
        return {
            "manager": "brew-cask", "name": token,
            "resolvedVersion": valid_version(doc.get("version")),
            "version": doc.get("version"), "url": url, "artifacts": artifacts,
            "declaredLicenses": [], "installationScripts": {
                key: doc.get(key) for key in ("installer", "preflight", "postflight", "uninstall")
                if doc.get(key)
            },
        }
    # A third-party tap is not in the core formula API.  Never substitute a
    # same-named core formula: that would be a different artifact/source.
    if "/" in token:
        return {
            "manager": "brew-tap-formula", "name": token, "resolvedVersion": None,
            "catalogVersionOnly": True,
            "note": "Third-party tap formula was not resolved through formulae.brew.sh; use the verified source tag and inspect the tap formula.",
        }
    core_name = token
    url = "https://formulae.brew.sh/api/formula/{}.json".format(urllib.parse.quote(core_name))
    response, doc = fetcher.json(url)
    if doc:
        versions = doc.get("versions") or {}
        return {
            "manager": "brew-formula", "name": token,
            "resolvedVersion": versions.get("stable"), "url": url,
            "declaredLicenses": doc.get("license") or [],
            "sourceURLs": doc.get("urls") or {},
        }
    return {
        "manager": "brew-tap-formula", "name": token, "resolvedVersion": None,
        "catalogVersionOnly": True,
        "note": "Third-party tap formula was not resolved through formulae.brew.sh; use the verified source tag.",
        "errors": [response.get("error")],
    }


def tag_candidates(entry, install, package):
    version = valid_version(entry.get("version"))
    if not version:
        return []
    name = entry.get("name")
    package_name = None
    if package:
        package_name = package.get("name")
    values = [version, "v" + version, "release-" + version]
    for prefix in (name, package_name):
        if not prefix:
            continue
        short = prefix.split("/")[-1]
        values.extend([
            "{}-v{}".format(prefix, version), "{}@{}".format(prefix, version),
            "{}-v{}".format(short, version), "{}@{}".format(short, version),
            "cli-anything-{}-v{}".format(name, version),
        ])
    result = []
    for value in values:
        if value and value not in result:
            result.append(value)
    return result


def resolve_source_ref(repo, refs_doc, entry, install, package):
    refs = refs_doc.get("refs") or {}
    peeled = refs_doc.get("peeled") or {}
    branches = {k[len("refs/heads/"):]: v for k, v in refs.items() if k.startswith("refs/heads/")}
    tags = {k[len("refs/tags/"):]: k for k in refs if k.startswith("refs/tags/")}
    advertised_commits = set(refs.values()) | set(peeled.values())

    def lookup(ref):
        if not ref:
            return None
        if ref in branches:
            return branches[ref], "branch", False
        if ref in tags:
            full = tags[ref]
            return peeled.get(full, refs[full]), "tag", True
        for prefix in ("refs/tags/", "refs/heads/"):
            full = prefix + ref
            if full in refs:
                return peeled.get(full, refs[full]), prefix.split("/")[1], full.startswith("refs/tags/")
        if re.match(r"^[0-9a-f]{40}$", ref, re.I):
            # Raw content retrieval can prove existence later, but a SHA is
            # not advertised merely because it has the right hexadecimal shape.
            return ref, "full-commit-sha-requested", True
        return None

    def catalog_tags():
        found_tags = []
        for tag in tag_candidates(entry, install, package):
            found = lookup(tag)
            if found and found[1] == "tag":
                found_tags.append({"tag": tag, "commit": found[0]})
        return found_tags

    auxiliary_catalog_tags = catalog_tags()

    def finish(result):
        result["catalogVersionTags"] = auxiliary_catalog_tags
        commit = result.get("resolvedCommit")
        result["commitAdvertisedByLsRemote"] = bool(commit and commit in advertised_commits)
        return result

    explicit = install.get("git", {}).get("ref")
    if explicit:
        found = lookup(explicit)
        if found:
            commit, kind, immutable = found
            return finish({"requestedRef": explicit, "resolvedRef": explicit, "resolvedCommit": commit,
                           "resolution": kind, "immutableRef": immutable, "basis": "install-command-ref",
                           "linkedToCurrentInstallReference": True})
        return finish({"requestedRef": explicit, "resolvedRef": None, "resolvedCommit": None,
                       "resolution": "requested-ref-not-found", "immutableRef": False,
                       "basis": "install-command-ref", "linkedToCurrentInstallReference": False,
                       "error": "Requested git ref was not advertised by ls-remote"})

    # npm gitHead links the selected tarball to its source commit when present.
    git_head = package.get("gitHead") if package else None
    if git_head and re.match(r"^[0-9a-f]{40}$", git_head, re.I):
        return finish({"requestedRef": git_head, "resolvedRef": git_head, "resolvedCommit": git_head,
                       "resolution": "package-gitHead-content-fetch-pending", "immutableRef": True,
                       "basis": "registry-gitHead", "linkedToResolvedPackage": True})

    package_version = package.get("resolvedVersion") if package else None
    if package_version and package_version != entry.get("version"):
        version_entry = dict(entry)
        version_entry["version"] = package_version
        candidates = tag_candidates(version_entry, install, package)
    else:
        candidates = tag_candidates(entry, install, package)
    for tag in candidates:
        found = lookup(tag)
        if found and found[1] == "tag":
            commit, kind, immutable = found
            return finish({"requestedRef": tag, "resolvedRef": tag, "resolvedCommit": commit,
                           "resolution": kind, "immutableRef": True,
                           "basis": "resolved-package-version-tag" if package else "catalog-version-tag",
                           "linkedToResolvedPackage": bool(package)})

    branch = refs_doc.get("defaultBranch")
    commit = refs_doc.get("headCommit")
    if commit:
        return finish({"requestedRef": branch or "HEAD", "resolvedRef": branch or "HEAD",
                       "resolvedCommit": commit, "resolution": "default-branch-head",
                       "immutableRef": False, "basis": "current-default-branch",
                       "linkedToCurrentVcsInstall": install["manager"] in {"pip", "uv", "cargo", "go"},
                       "linkedToResolvedPackage": False})
    return finish({"requestedRef": None, "resolvedRef": None, "resolvedCommit": None,
                   "resolution": "no-head-commit", "immutableRef": False})


def raw_github_fetch(repo, commit, path, fetcher):
    match = re.match(r"https://github\.com/([^/]+)/([^/]+)$", repo)
    if not match or not commit:
        return None
    owner, name = match.groups()
    encoded_path = urllib.parse.quote(path, safe="/")
    url = "https://raw.githubusercontent.com/{}/{}/{}/{}".format(
        owner, name, commit, encoded_path
    )
    return fetcher.get(url)


def parse_manifest(path, text):
    values = {}
    if path.endswith("package.json"):
        try:
            doc = json.loads(text)
            for key in ("name", "version", "license", "private"):
                if key in doc:
                    values[key] = doc[key]
            repository = doc.get("repository")
            if isinstance(repository, dict):
                values["repository"] = repository.get("url")
                values["repositoryDirectory"] = repository.get("directory")
            elif repository:
                values["repository"] = repository
            scripts = doc.get("scripts") or {}
            values["installationScripts"] = {
                key: scripts.get(key) for key in ("preinstall", "install", "postinstall")
                if scripts.get(key)
            }
        except ValueError as exc:
            values["parseError"] = str(exc)
    else:
        patterns = {
            "name": r"(?im)^\s*name\s*=\s*['\"]([^'\"]+)",
            "version": r"(?im)^\s*version\s*=\s*['\"]([^'\"]+)",
            "license": r"(?im)^\s*license\s*=\s*['\"]([^'\"]+)",
        }
        for key, pattern in patterns.items():
            match = re.search(pattern, text)
            if match:
                values[key] = match.group(1)
        if path.endswith("setup.py"):
            for key in ("version", "license"):
                match = re.search(r"(?i)\b{}\s*=\s*['\"]([^'\"]+)".format(key), text)
                if match:
                    values[key] = match.group(1)
        scripts = re.findall(r"(?m)^\s*(?:preinstall|install|postinstall)\s*=", text)
        if scripts:
            values["installScriptDeclarations"] = scripts
    return values


def classify_license(text):
    normalized = re.sub(r"\s+", " ", text).strip()
    lower = normalized.lower()
    candidates = []
    rules = (
        ("Apache-2.0", "apache license", "version 2.0"),
        ("MIT", "permission is hereby granted, free of charge", "the software is provided"),
        ("ISC", "permission to use, copy, modify, and/or distribute this software", "fee"),
        ("BSD-3-Clause", "redistribution and use in source and binary forms", "neither the name"),
        ("BSD-2-Clause", "redistribution and use in source and binary forms", "redistributions of source code must retain"),
        ("MPL-2.0", "mozilla public license", "version 2.0"),
        ("AGPL-3.0-family", "gnu affero general public license", "version 3"),
        ("GPL-3.0-family", "gnu general public license", "version 3"),
        ("LGPL-3.0-family", "gnu lesser general public license", "version 3"),
        ("GPL-2.0-family", "gnu general public license", "version 2"),
    )
    for spdx, *needles in rules:
        if all(needle in lower for needle in needles):
            candidates.append(spdx)
    if "functional source license" in lower and "apache license, version 2.0" in lower:
        candidates.insert(0, "FSL-1.1-Apache-2.0")
    restrictive = sorted(set(m.group(0).lower() for m in RESTRICTIVE_RE.finditer(normalized)))
    if "competing use" in lower or "commercial product or service" in lower:
        restrictive = sorted(set(restrictive + ["competing use"]))
    return {
        "spdxCandidates": candidates,
        "spdxStatus": "text-pattern-candidate-not-a-legal-conclusion",
        "restrictiveIndicators": restrictive,
        "recognized": bool(candidates),
    }


def inspect_source_documents(repo, commit, install, package, language, fetcher):
    result = {
        "documents": [], "manifests": [], "missingPaths": [], "fetchErrors": [],
        "commitContentVerified": False,
    }
    if not repo or not commit or not repo.startswith("https://github.com/"):
        if repo and not repo.startswith("https://github.com/"):
            result["fetchErrors"].append({"stage": "source-documents",
                                          "error": "raw license fetch currently supports GitHub repositories only"})
        elif repo and not commit:
            result["fetchErrors"].append({"stage": "source-documents",
                                          "error": "no resolved source commit; raw document fetch skipped"})
        return result
    subdirs = []
    for value in (install.get("git", {}).get("subdirectory"),):
        if value:
            subdirs.append(value.strip("/"))
    if package and isinstance(package.get("repository"), dict):
        directory = package["repository"].get("directory")
        if directory:
            subdirs.append(str(directory).strip("/"))
    subdirs.append("")
    bases = []
    for base in subdirs:
        if base not in bases:
            bases.append(base)

    def fetch(path):
        response = raw_github_fetch(repo, commit, path, fetcher)
        if response and response.get("ok"):
            result["commitContentVerified"] = True
            return response
        if response and response.get("status") == 404:
            result["missingPaths"].append(path)
        elif response and response.get("error"):
            result["fetchErrors"].append({"path": path, "error": response["error"]})
        return None

    for base in bases:
        prefix = base + "/" if base else ""
        primary_found = False
        for name in LICENSE_NAMES:
            path = prefix + name
            response = fetch(path)
            if not response:
                continue
            text = clean_text(response["data"])
            classification = classify_license(text)
            first_line = next((line.strip() for line in text.splitlines() if line.strip()), "")
            result["documents"].append({
                "kind": "license", "path": path, "url": response["url"],
                "origin": "source-github", "rawKey": path,
                "sha256": response["sha256"], "byteCount": len(response["data"]),
                "title": first_line[:180], "excerpt": re.sub(r"\s+", " ", text)[:900],
                "textSummary": (
                    (first_line[:180] + "; " if first_line else "") +
                    ("matched " + ", ".join(classification["spdxCandidates"]) if classification["recognized"]
                     else "standard SPDX text pattern not recognized; manual legal review required")
                ),
                "_rawText": text,
                **classification,
            })
            primary_found = True
            break
        if primary_found:
            for name in MULTI_LICENSE_NAMES:
                path = prefix + name
                response = fetch(path)
                if response:
                    text = clean_text(response["data"])
                    classification = classify_license(text)
                    first_line = next((line.strip() for line in text.splitlines() if line.strip()), "")
                    result["documents"].append({
                        "kind": "license", "path": path, "url": response["url"],
                        "origin": "source-github", "rawKey": path,
                        "sha256": response["sha256"], "byteCount": len(response["data"]),
                        "title": first_line[:180],
                        "excerpt": re.sub(r"\s+", " ", text)[:900],
                        "textSummary": "additional license text; review together with primary license",
                        "_rawText": text,
                        **classification,
                    })
        for name in NOTICE_NAMES:
            path = prefix + name
            response = fetch(path)
            if not response:
                continue
            text = clean_text(response["data"])
            first_line = next((line.strip() for line in text.splitlines() if line.strip()), "")
            result["documents"].append({
                "kind": "notice", "path": path, "url": response["url"],
                "origin": "source-github", "rawKey": path,
                "sha256": response["sha256"], "byteCount": len(response["data"]),
                "title": first_line[:180],
                "excerpt": re.sub(r"\s+", " ", text)[:1200],
                "textSummary": "NOTICE/third-party notice text retrieved; obligations require manual review",
                "_rawText": text,
            })

    manifest_names = list(MANIFEST_NAMES.get(install["manager"], ()))
    if not manifest_names:
        manifest_names = ["package.json", "pyproject.toml", "setup.py", "Cargo.toml", "go.mod"]
    for base in bases[:2]:
        prefix = base + "/" if base else ""
        for name in manifest_names:
            path = prefix + name
            response = fetch(path)
            if not response:
                continue
            text = clean_text(response["data"])
            result["manifests"].append({
                "path": path, "url": response["url"], "sha256": response["sha256"],
                "byteCount": len(response["data"]), "declared": parse_manifest(path, text),
                "_rawText": text,
            })
            if install["manager"] in {"pip", "uv"} and name in {"pyproject.toml", "setup.py"}:
                break
    return result


def verify_archive_digest(data, expected_sha256=None, integrity=None, shasum=None):
    checks = []
    if expected_sha256:
        actual = sha256(data)
        checks.append({"algorithm": "sha256", "expected": expected_sha256,
                       "actual": actual, "matches": actual.lower() == expected_sha256.lower()})
    if integrity and integrity.startswith("sha512-"):
        actual = "sha512-" + base64.b64encode(hashlib.sha512(data).digest()).decode("ascii")
        checks.append({"algorithm": "sha512-integrity", "expected": integrity,
                       "actual": actual, "matches": actual == integrity})
    if shasum:
        actual = hashlib.sha1(data).hexdigest()
        checks.append({"algorithm": "sha1-shasum", "expected": shasum,
                       "actual": actual, "matches": actual.lower() == shasum.lower()})
    return checks


def archive_document(name, data, archive_url):
    text = clean_text(data)
    upper = name.upper()
    kind = "notice" if "NOTICE" in upper or "THIRD" in upper and "NOTICE" in upper else "license"
    classification = classify_license(text) if kind == "license" else {
        "spdxCandidates": [], "spdxStatus": "not-applicable-to-notice",
        "restrictiveIndicators": [], "recognized": False,
    }
    first_line = next((line.strip() for line in text.splitlines() if line.strip()), "")
    archive_name = urllib.parse.urlsplit(archive_url).path.rsplit("/", 1)[-1]
    return {
        "kind": kind, "path": name, "url": archive_url,
        "rawKey": "artifact://{}/{}".format(archive_name, name),
        "origin": "package-archive", "sha256": sha256(data),
        "byteCount": len(data), "title": first_line[:180],
        "excerpt": re.sub(r"\s+", " ", text)[:1000],
        "textSummary": "text inside the resolved registry artifact; " + (
            ", ".join(classification["spdxCandidates"]) if classification.get("recognized")
            else "manual review required"
        ),
        "_rawText": text,
        **classification,
    }


def inspect_package_archive(manager, url, expected_sha256, integrity, shasum, fetcher, errors):
    result = {
        "url": url, "manager": manager, "downloaded": False,
        "digestChecks": [], "documents": [], "skippedBundledDependencyFiles": 0,
        "error": None,
    }
    if not url:
        result["error"] = "no artifact URL"
        return result
    response = fetcher.get(url, max_bytes=80 * 1024 * 1024)
    if not response.get("ok"):
        result["error"] = response.get("error", "artifact download failed")
        errors.append({"stage": "package-artifact-download", "url": url,
                       "error": result["error"]})
        return result
    data = response["data"]
    result.update({"downloaded": True, "sha256": sha256(data), "byteCount": len(data)})
    result["digestChecks"] = verify_archive_digest(
        data, expected_sha256=expected_sha256, integrity=integrity, shasum=shasum
    )
    if any(check["matches"] is False for check in result["digestChecks"]):
        result["error"] = "artifact digest mismatch"
        errors.append({"stage": "package-artifact-digest", "url": url,
                       "error": result["error"], "checks": result["digestChecks"]})
    if not result["digestChecks"]:
        errors.append({"stage": "package-artifact-digest", "url": url,
                       "error": "no expected digest was available for comparison"})

    candidates = []
    try:
        if manager == "npm" or url.endswith((".tgz", ".tar.gz")):
            with tarfile.open(fileobj=io.BytesIO(data), mode="r:*") as archive:
                for member in archive.getmembers():
                    if not member.isfile() or member.size <= 0 or member.size > 2 * 1024 * 1024:
                        continue
                    name = member.name.replace("\\", "/").lstrip("./")
                    upper = name.rsplit("/", 1)[-1].upper()
                    is_license = (
                        upper in LICENSE_NAMES or upper in MULTI_LICENSE_NAMES or
                        upper.startswith(("LICENSE", "LICENCE", "COPYING", "NOTICE"))
                    )
                    if not is_license:
                        continue
                    bundled = "node_modules/" in name.lower()
                    depth = name.count("/")
                    candidates.append((1 if bundled else 0, depth, name, archive.extractfile(member).read()))
        else:
            with zipfile.ZipFile(io.BytesIO(data)) as archive:
                for info in archive.infolist():
                    if info.is_dir() or info.file_size <= 0 or info.file_size > 2 * 1024 * 1024:
                        continue
                    name = info.filename.replace("\\", "/").lstrip("./")
                    upper = name.rsplit("/", 1)[-1].upper()
                    is_license = (
                        upper in LICENSE_NAMES or upper in MULTI_LICENSE_NAMES or
                        upper.startswith(("LICENSE", "LICENCE", "COPYING", "NOTICE"))
                    )
                    if not is_license:
                        continue
                    bundled = "node_modules/" in name.lower()
                    candidates.append((1 if bundled else 0, name.count("/"), name, archive.read(info)))
    except (tarfile.TarError, zipfile.BadZipFile, OSError, EOFError) as exc:
        result["error"] = "archive inspection failed: {}: {}".format(type(exc).__name__, exc)
        errors.append({"stage": "package-artifact-inspect", "url": url, "error": result["error"]})
        return result

    candidates.sort(key=lambda item: (item[0], item[1], item[2]))
    direct = [item for item in candidates if not item[0]]
    result["skippedBundledDependencyFiles"] = sum(item[0] for item in candidates)
    for _, _, name, content in direct[:8]:
        result["documents"].append(archive_document(name, content, url))
    return result


def resolve_go_module(install, fetcher, errors):
    module = install.get("goModule")
    requested = install.get("goVersion")
    if not module or not requested:
        return None
    escaped = urllib.parse.quote(module, safe="/")
    version = urllib.parse.quote(requested, safe="")
    base = "https://proxy.golang.org/{}/@v/{}".format(escaped, version)
    info_response, info = fetcher.json(base + ".info")
    mod_response = fetcher.get(base + ".mod")
    hash_response = fetcher.get(base + ".ziphash")
    result = {
        "manager": "go-module", "module": module, "requestedVersion": requested,
        "resolvedVersion": None, "versionInfoURL": base + ".info",
        "modURL": base + ".mod", "zipURL": base + ".zip",
        "ziphashURL": base + ".ziphash", "goModSHA256": None,
        "ziphash": None, "errors": [],
    }
    if info:
        result["resolvedVersion"] = info.get("Version")
        result["versionTime"] = info.get("Time")
    else:
        message = info_response.get("error", "go module info unavailable")
        result["errors"].append(message)
        errors.append({"stage": "go-proxy-info", "module": module, "error": message})
    if mod_response.get("ok"):
        result["goModSHA256"] = mod_response["sha256"]
    else:
        result["errors"].append(mod_response.get("error", "go.mod unavailable"))
    if hash_response.get("ok"):
        result["ziphash"] = clean_text(hash_response["data"]).strip()
    else:
        result["errors"].append(hash_response.get("error", "ziphash unavailable"))
    return result


def inspect_install_script(install, fetcher, errors):
    urls = []
    for url in install.get("scriptURLs") or []:
        url = url.rstrip(".,;)")
        if url not in urls:
            urls.append(url)
    documents = []
    for url in urls[:2]:
        response = fetcher.get(url)
        if not response.get("ok"):
            errors.append({"stage": "install-script", "url": url,
                           "error": response.get("error", "unavailable")})
            continue
        text = clean_text(response["data"])
        documents.append({
            "url": url, "sha256": response["sha256"], "byteCount": len(response["data"]),
            "excerpt": text[:1200], "fullText": text,
            "executedByAudit": False,
        })
    return {
        "pipeToShell": install.get("pipeToShell"),
        "scriptURLs": urls,
        "fetchedScripts": documents,
        "note": "Scripts were fetched as data only and never executed.",
    }


def verify_catalog_version(package, catalog_version, fetcher):
    if not package or not catalog_version or package.get("name") is None:
        return None
    name = package["name"]
    encoded_name = urllib.parse.quote(name, safe="")
    version = urllib.parse.quote(catalog_version, safe="")
    if package.get("manager") == "npm":
        url = "https://registry.npmjs.org/{}/{}".format(encoded_name, version)
        response, doc = fetcher.json(url)
        exists = bool(doc and doc.get("version") == catalog_version)
        if not doc and response.get("status") != 404:
            exists = None
        return {
            "requestedVersion": catalog_version, "url": url,
            "exists": exists,
            "resolvedVersion": (doc or {}).get("version"),
            "tarballURL": ((doc or {}).get("dist") or {}).get("tarball"),
            "integrity": ((doc or {}).get("dist") or {}).get("integrity"),
            "shasum": ((doc or {}).get("dist") or {}).get("shasum"),
            "gitHead": (doc or {}).get("gitHead"),
            "error": None if doc else response.get("error"),
        }
    if package.get("manager") == "pypi":
        url = "https://pypi.org/pypi/{}/{}/json".format(encoded_name, version)
        response, doc = fetcher.json(url)
        info = (doc or {}).get("info") or {}
        artifacts = ((doc or {}).get("urls") or [])
        exists = bool(info.get("version") == catalog_version)
        if not doc and response.get("status") != 404:
            exists = None
        return {
            "requestedVersion": catalog_version, "url": url,
            "exists": exists,
            "resolvedVersion": info.get("version"),
            "artifacts": [{
                "filename": x.get("filename"), "url": x.get("url"),
                "sha256": (x.get("digests") or {}).get("sha256"),
                "packagetype": x.get("packagetype"), "yanked": x.get("yanked"),
            } for x in artifacts],
            "error": None if doc else response.get("error"),
        }
    return None


def process_entry(entry, reg, root, fetcher, git):
    started = now_iso()
    entry_id = entry["id"]
    errors = []
    warnings = []
    blockers = []
    install = parse_install(entry, reg)
    catalog_version = valid_version(entry.get("version"))
    packages = []
    package_sources = []

    primary_requirement = install.get("package")
    if primary_requirement and install["manager"] == "npm":
        resolved, sources = resolve_npm(primary_requirement, catalog_version, fetcher, errors)
        packages.append(resolved)
        package_sources.extend(sources)
    elif primary_requirement and install["manager"] in {"pip", "uv"}:
        resolved, sources = resolve_pypi(primary_requirement, catalog_version, fetcher, errors)
        packages.append(resolved)
        package_sources.extend(sources)
    for additional in install.get("additionalPackages") or []:
        if install["manager"] == "npm":
            resolved, sources = resolve_npm(additional, None, fetcher, errors)
            resolved["directInstallArgument"] = True
            packages.append(resolved)
            package_sources.extend(sources)

    brew = None
    if install["manager"] == "brew":
        brew = resolve_brew(install, fetcher, errors)
    go_module = resolve_go_module(install, fetcher, errors) if install["manager"] == "go" else None

    primary = packages[0] if packages else None
    catalog_version_evidence = verify_catalog_version(primary, catalog_version, fetcher)
    if catalog_version_evidence and catalog_version_evidence.get("exists") is False:
        blockers.append("catalog-version-unavailable-in-registry")
    candidates = source_candidates(entry, reg, install, package_sources)
    chosen_repo = None
    repo_probe = None
    candidate_evidence = []
    for candidate in candidates:
        probe = git.ls_remote(candidate["repository"])
        item = dict(candidate)
        item["verified"] = bool(probe.get("ok"))
        if not probe.get("ok"):
            item["error"] = probe.get("error")
            errors.append({"stage": "git-ls-remote", "repository": candidate["repository"],
                           "error": probe.get("error")})
        else:
            item["defaultBranch"] = probe.get("defaultBranch")
            item["headCommit"] = probe.get("headCommit")
        candidate_evidence.append(item)
        if probe.get("ok") and chosen_repo is None:
            chosen_repo = candidate["repository"]
            repo_probe = probe
            break

    source = {
        "repository": chosen_repo,
        "homepageUsedAsSource": False,
        "homepageExcluded": entry.get("homepage"),
        "subdirectory": install.get("git", {}).get("subdirectory") or entry.get("upstreamPath"),
        "candidates": candidate_evidence,
        "requestedRef": None, "resolvedRef": None, "resolvedCommit": None,
        "tag": None, "immutableRef": False, "verified": False,
    }
    source_docs = {"documents": [], "manifests": [], "missingPaths": [], "fetchErrors": [],
                   "commitContentVerified": False}
    if chosen_repo and repo_probe:
        selected = resolve_source_ref(chosen_repo, repo_probe, entry, install, primary)
        source.update(selected)
        source["tag"] = selected.get("resolvedRef") if selected.get("resolution") == "tag" else None
        source["verified"] = bool(selected.get("resolvedCommit")) and selected.get("resolution") != "requested-ref-not-found"
        if selected.get("error"):
            errors.append({"stage": "source-ref", "repository": chosen_repo,
                           "error": selected["error"]})
        if selected.get("basis") == "catalog-version-tag" and catalog_version:
            source["catalogVersionTagMatched"] = True
        if not selected.get("immutableRef"):
            blockers.append("mutable-source-ref-not-pinned")
        if selected.get("resolution") == "requested-ref-not-found":
            blockers.append("requested-source-ref-unresolved")
        source_docs = inspect_source_documents(
            chosen_repo, selected.get("resolvedCommit"), install, primary,
            entry.get("language"), fetcher,
        )
        if selected.get("resolution") == "package-gitHead-content-fetch-pending":
            source["commitContentVerified"] = source_docs["commitContentVerified"]
            if not source_docs["commitContentVerified"]:
                blockers.append("registry-githead-commit-content-unverified")
        source["manifestVersions"] = [
            {"path": x["path"], **x["declared"]} for x in source_docs["manifests"]
        ]
        errors.extend({"stage": "source-document", **x} for x in source_docs["fetchErrors"])
    elif not candidates:
        blockers.append("source-repository-missing")
    else:
        blockers.append("source-repository-unverified")

    archives = []
    if primary and primary.get("manager") == "npm" and primary.get("tarballURL"):
        archive = inspect_package_archive(
            "npm", primary["tarballURL"], None, primary.get("integrity"),
            primary.get("shasum"), fetcher, errors,
        )
        archives.append(archive)
    elif primary and primary.get("manager") == "pypi":
        # Prefer the wheel for license text; retain sdist artifact digests in
        # the registry metadata even when a wheel is available.
        artifact = (primary.get("wheels") or primary.get("sourceTarballs") or [None])[0]
        if artifact and artifact.get("url"):
            archive = inspect_package_archive(
                "pypi", artifact["url"], artifact.get("sha256"), None, None, fetcher, errors,
            )
            archives.append(archive)
    archive_docs = [doc for archive in archives for doc in archive["documents"]]
    license_docs = [x for x in source_docs["documents"] + archive_docs if x["kind"] == "license"]
    notice_docs = [x for x in source_docs["documents"] + archive_docs if x["kind"] == "notice"]
    detected = []
    restrictive = []
    unclassified = []
    for doc in license_docs:
        detected.extend(doc.get("spdxCandidates") or [])
        restrictive.extend(doc.get("restrictiveIndicators") or [])
        if not doc.get("recognized"):
            unclassified.append(doc["path"])
    declared = []
    if primary:
        for value in primary.get("declaredLicenses") or []:
            if value and value not in declared:
                declared.append(value)
    if brew:
        for value in brew.get("declaredLicenses") or []:
            if value and value not in declared:
                declared.append(value)
    if not license_docs:
        if declared:
            blockers.append("license-text-missing-registry-declaration-only")
        else:
            blockers.append("license-text-missing")
    else:
        if restrictive:
            blockers.append("proprietary-or-restricted-license-indicators")
        if unclassified:
            blockers.append("license-text-unclassified-needs-manual-review")
    if any(str(x).upper() in {"UNLICENSED", "PRIVATE"} for x in declared):
        blockers.append("registry-declared-unlicensed-or-private")

    script_info = inspect_install_script(install, fetcher, errors) if install["pipeToShell"] or install["manager"] == "script" else {
        "pipeToShell": False, "scriptURLs": [], "fetchedScripts": [], "executedByAudit": False,
    }
    if any(a.get("error") == "artifact digest mismatch" for a in archives):
        blockers.append("artifact-digest-mismatch")
    npm_scripts = [{
        "package": package.get("name"), "version": package.get("resolvedVersion"),
        "scripts": package.get("installationScripts"),
        "hasInstallScriptDeclaration": package.get("hasInstallScriptDeclaration"),
    } for package in packages if package.get("installationScripts") or package.get("hasInstallScriptDeclaration")]
    if npm_scripts:
        blockers.append("npm-lifecycle-install-scripts-unreviewed")
    if primary and primary.get("manager") == "pypi" and install["manager"] in {"pip", "uv"}:
        if install.get("git", {}).get("repository") or not primary.get("wheels"):
            blockers.append("python-source-build-install-code-unreviewed")
    if install["manager"] in {"pip", "uv"} and install.get("git", {}).get("repository"):
        blockers.append("python-vcs-source-build-code-unreviewed")
    if install["manager"] in {"cargo", "go"}:
        blockers.append("native-build-and-build-scripts-not-source-reviewed")
    if install["pipeToShell"]:
        blockers.append("remote-install-script-blocked-pending-review")
    if install["manager"] == "bundled":
        if install.get("installNotes") and re.search(r"curl|install\.cmd", install["installNotes"]):
            blockers.append("remote-binary-installer-script-blocked-pending-review")
        else:
            blockers.append("bundled-binary-source-and-license-unverified")
    if install["manager"] == "brew-cask":
        blockers.append("binary-cask-artifact-not-source-audited")
    if install["manager"] == "brew":
        if brew and brew.get("installationScripts"):
            blockers.append("homebrew-cask-installer-or-hooks-unreviewed")
        blockers.append("homebrew-formula-or-cask-ruby-install-code-unreviewed")
    if install["manager"] == "brew" and "tap" in str(install.get("brewToken")):
        warnings.append("Third-party Homebrew tap formula was not independently resolved; inspect its Ruby formula.")

    resolved_version = None
    version_basis = None
    exact_version = False
    if primary and primary.get("resolvedVersion"):
        resolved_version = primary["resolvedVersion"]
        version_basis = "registry-package"
        exact_version = True
        if catalog_version and primary.get("requestedVersion") == catalog_version and resolved_version != catalog_version:
            blockers.append("catalog-version-unavailable-in-registry")
    elif brew and brew.get("resolvedVersion"):
        resolved_version = brew["resolvedVersion"]
        version_basis = "homebrew"
        exact_version = True
    elif source.get("tag") and source.get("basis") == "install-command-ref":
        resolved_version = source["tag"]
        version_basis = "verified-install-source-tag"
        exact_version = True
    elif install.get("goVersion"):
        resolved_version = install["goVersion"]
        version_basis = "go-install-ref"
        exact_version = bool(install["pinned"])
    elif catalog_version:
        resolved_version = catalog_version
        version_basis = "catalog-declared-unverified"
    if not resolved_version:
        blockers.append("exact-version-unresolved")
    if catalog_version and not exact_version:
        warnings.append("Catalog version {!r} was not replaced by a verified exact registry/source version.".format(catalog_version))
    if install["command"] and not install["pinned"] and install["manager"] in {"npm", "pip", "uv", "go"}:
        blockers.append("install-command-not-version-pinned")

    if source_docs["fetchErrors"] and not source_docs["documents"] and chosen_repo:
        blockers.append("source-license-fetch-incomplete")
    blockers = sorted(set(blockers))
    review_required = ["license-text-legal-review-required"] if license_docs else ["license-acquisition-and-legal-review-required"]
    release_blockers = set(entry.get("releaseBlockers") or [])
    release_blockers.update(blockers)
    release_blockers.update(review_required)
    release_blockers.update([
        "external-provenance-evidence-does-not-clear-release",
        "external-source-not-vendored-and-reviewed",
        "dependency-sbom-incomplete",
    ])

    raw_documents = {}
    for doc in source_docs["documents"] + source_docs["manifests"]:
        text = doc.pop("_rawText", None)
        if text is not None:
            raw_documents[doc["path"]] = text
    for doc in archive_docs:
        raw_key = doc.get("rawKey")
        text = doc.pop("_rawText", None)
        if text is not None and raw_key:
            raw_documents[raw_key] = text
    for doc in source_docs["documents"] + archive_docs:
        doc.pop("rawKey", None)
    raw_scripts = {doc["url"]: doc.pop("fullText") for doc in script_info.get("fetchedScripts", []) if "fullText" in doc}

    evidence = {
        "id": entry_id,
        "name": entry.get("name"),
        "displayName": entry.get("displayName"),
        "catalogSourceKind": entry.get("sourceKind"),
        "homepage": entry.get("homepage"),
        "homepageUsedAsSource": False,
        "install": {
            "packageManager": install["manager"],
            "command": install["command"],
            "installNotes": install["installNotes"],
            "packageName": (primary or {}).get("name"),
            "installReferencePinned": install["pinned"],
            "reproducibleInstallReference": bool(
                install["pinned"] and (
                    not install["git"].get("repository") or
                    (source.get("resolvedCommit") and source.get("immutableRef"))
                )
            ),
            "git": install["git"],
            "goModule": install.get("goModule"),
            "brewToken": install.get("brewToken"),
            "scriptPipeToShell": install["pipeToShell"],
        },
        "catalog": {
            "registryVersion": entry.get("registryVersion"),
            "version": entry.get("version"),
            "declaredLicenseStatus": entry.get("licenseStatus"),
            "originalReleaseAllowed": entry.get("releaseAllowed"),
        },
        "version": {
            "resolvedVersion": resolved_version,
            "resolutionBasis": version_basis,
            "exactResolved": exact_version,
            "catalogVersion": catalog_version,
            "primaryRegistryRequestedVersion": (primary or {}).get("requestedVersion"),
            "latestRegistryVersion": (primary or {}).get("latestVersion"),
        },
        "package": primary,
        "catalogVersionEvidence": catalog_version_evidence,
        "additionalPackages": packages[1:],
        "homebrew": brew,
        "goModule": go_module,
        "packageArchives": archives,
        "source": source,
        "license": {
            "textRetrieved": bool(license_docs),
            "licensePaths": [x["path"] for x in license_docs],
            "noticePaths": [x["path"] for x in notice_docs],
            "documents": license_docs + notice_docs,
            "detectedSPDXCandidates": sorted(set(detected)),
            "restrictiveIndicators": sorted(set(restrictive)),
            "declaredRegistryLicenses": declared,
            "legalConclusion": "none; detected SPDX values are text-pattern candidates and require legal review",
            "missingCandidatePathCount": len(source_docs["missingPaths"]),
        },
        "sourceManifests": source_docs["manifests"],
        "installScripts": {**script_info, "npmLifecycleDeclarations": npm_scripts},
        "blocked": bool(blockers),
        "blockers": blockers,
        "reviewRequired": review_required,
        "warnings": sorted(set(warnings)),
        "errors": errors,
        "releaseAllowed": False,
        "releaseBlockers": sorted(release_blockers),
        "auditedAt": now_iso(),
        "auditStartedAt": started,
    }
    raw = {
        "id": entry_id,
        "sourceDocuments": raw_documents,
        "installScripts": raw_scripts,
        "note": "Full fetched text is evidence, not a legal conclusion.",
    }
    return evidence, raw


def _safe_evidence_path(value):
    parts = []
    for part in str(value).replace("\\", "/").split("/"):
        if not part or part in {".", ".."}:
            continue
        parts.append(re.sub(r"[^A-Za-z0-9._@\-\u4e00-\u9fff]+", "_", part))
    return Path(*parts)


def run_round2_merge(root, args):
    """Merge cached round-2 evidence without repeating network discovery.

    The base report/raw report remain immutable.  This deliberately updates
    only provenance evidence and blockers; catalog release policy is untouched
    and every emitted releaseAllowed remains false.
    """
    verification = root / "build" / "verification"
    work = verification / "external-provenance-work"
    documents_dir = verification / "external-license-documents"
    base_path = args.round2_base
    if not base_path.is_absolute():
        base_path = verification / base_path
    raw_base_path = args.round2_raw_base
    if not raw_base_path.is_absolute():
        raw_base_path = verification / raw_base_path
    evidence_path = args.round2_evidence
    if not evidence_path.is_absolute():
        evidence_path = verification / evidence_path
    base_document = json.loads(base_path.read_text(encoding="utf-8"))
    base_raw = json.loads(raw_base_path.read_text(encoding="utf-8"))
    raw_by_id = {item["id"]: item for item in base_raw.get("entries", [])}
    recovery_path = work / "artifact-recovery-round2.json"
    artifact_recovery = json.loads(recovery_path.read_text(encoding="utf-8")) if recovery_path.exists() else {}
    plan = json.loads((work / "source-plan.json").read_text(encoding="utf-8"))
    collected = json.loads((work / "source-documents-round2.json").read_text(encoding="utf-8"))
    supplemental = json.loads(evidence_path.read_text(encoding="utf-8"))
    output = args.output
    if output is None:
        output = verification / "external-provenance.json"
    elif not output.is_absolute():
        output = (Path.cwd() / output).resolve()
    raw_output = args.raw_output
    if raw_output is None:
        raw_output = output.with_name(output.stem + ".raw.json")
    elif not raw_output.is_absolute():
        raw_output = (Path.cwd() / raw_output).resolve()

    results = []
    raw_results = {}
    changed_source_stages = {"git-ls-remote", "source-ref", "source-document", "source-documents"}
    source_blockers = {
        "source-repository-missing", "source-repository-unverified",
        "mutable-source-ref-not-pinned", "source-license-fetch-incomplete",
        "registry-githead-commit-content-unverified",
    }
    license_blockers = {
        "license-text-missing", "license-text-missing-registry-declaration-only",
        "license-text-unclassified-needs-manual-review",
        "proprietary-or-restricted-license-indicators",
    }

    for original in base_document["entries"]:
        entry = json.loads(json.dumps(original))
        eid = entry["id"]
        previous = entry.get("source") or {}
        previous_license = entry.get("license") or {}
        previous_raw = raw_by_id.get(eid, {"sourceDocuments": {}, "installScripts": {}})
        raw_documents = dict(previous_raw.get("sourceDocuments") or {})
        old_source_paths = {doc.get("path") for doc in previous_license.get("documents", [])
                            if doc.get("origin") == "source-github"}
        for path in old_source_paths:
            if path:
                raw_documents.pop(path, None)

        plan_item = plan.get(eid)
        errors = []
        superseded_errors = 0
        recovered = artifact_recovery.get(eid)
        for error in entry.get("errors") or []:
            if plan_item and error.get("stage") in changed_source_stages:
                superseded_errors += 1
            elif recovered and error.get("stage", "").startswith("package-artifact"):
                # The recovered archive below replaces this failed read.
                continue
            else:
                errors.append(error)
        if recovered:
            archives = [recovered["archive"]]
            archive_docs = recovered["archive"].get("documents") or []
            entry["packageArchives"] = archives
        else:
            archives = list(entry.get("packageArchives") or [])
            archive_docs = [doc for archive in archives for doc in archive.get("documents", [])]
        kept_archive_docs = []
        for doc in archive_docs:
            item = json.loads(json.dumps(doc))
            raw_key = item.get("rawKey")
            if not raw_key:
                archive_name = urllib.parse.urlsplit(item.get("url") or "").path.rsplit("/", 1)[-1]
                raw_key = "artifact://{}/{}".format(archive_name, item.get("path") or "")
            text = (previous_raw.get("sourceDocuments") or {}).get(raw_key)
            if text is None:
                text = (previous_raw.get("sourceDocuments") or {}).get(item.get("path"))
            if recovered and "_rawText" in item:
                text = item.pop("_rawText")
            if text is not None and not item.get("storedPath"):
                relative = _safe_evidence_path(eid.replace(":", "__")) / "package-archive" / _safe_evidence_path(item.get("path") or "document.txt")
                destination = documents_dir / relative
                destination.parent.mkdir(parents=True, exist_ok=True)
                encoded = text.encode("utf-8")
                destination.write_bytes(encoded)
                item["storedPath"] = str(destination.relative_to(root))
                item["storedTextSHA256"] = hashlib.sha256(encoded).hexdigest()
                item["hashBasis"] = "stored normalized text; original sha256 is the archive member bytes"
                raw_documents[raw_key] = text
            kept_archive_docs.append(item)

        new_docs = []
        declarations = []
        collection = collected.get(eid) or {}
        for doc in collection.get("documents", []):
            item = json.loads(json.dumps(doc))
            stored = root / item["storedPath"]
            if not stored.exists():
                raise FileNotFoundError("round-2 evidence file missing: {}".format(stored))
            actual = sha256(stored.read_bytes())
            if actual != item["sha256"]:
                raise ValueError("round-2 evidence SHA-256 mismatch: {}".format(stored))
            item["hashVerification"] = "matches stored file bytes"
            new_docs.append(item)
            raw_documents[item["path"]] = stored.read_text(encoding="utf-8", errors="replace")
        for doc in collection.get("declarations", []):
            item = json.loads(json.dumps(doc))
            stored = root / item["storedPath"]
            if stored.exists() and sha256(stored.read_bytes()) == item["sha256"]:
                item["hashVerification"] = "matches stored file bytes"
            declarations.append(item)

        blockers = set(entry.get("blockers") or [])
        warnings = list(entry.get("warnings") or [])
        source_assessment = None
        if plan_item:
            repo = plan_item["repository"]
            commit = plan_item["commit"]
            source = entry.setdefault("source", {})
            source["repository"] = repo
            source["requestedRef"] = plan_item.get("requestedRef")
            source["resolvedRef"] = commit if plan_item["basis"] == "audited-default-branch-snapshot" else plan_item.get("requestedRef")
            source["resolvedCommit"] = commit
            source["immutableRef"] = True
            source["verified"] = not plan_item.get("preservationMirror")
            source["resolution"] = plan_item["basis"]
            source["basis"] = plan_item["basis"]
            source["linkedToResolvedPackage"] = bool(
                plan_item.get("linkedToResolvedPackage")
                and plan_item.get("basis") != "corroborated-registry-gitHead"
            )
            source["registryGitHeadCorroborated"] = bool(
                plan_item.get("basis") == "corroborated-registry-gitHead"
            )
            source["linkedToCurrentVcsInstall"] = bool(
                (entry.get("install", {}).get("git") or {}).get("repository")
                or entry.get("install", {}).get("goModule")
            )
            source["releaseArtifactRelationship"] = plan_item.get("releaseArtifactRelationship")
            source["authoritative"] = bool(plan_item.get("authoritative", True))
            source["commitContentVerified"] = not collection.get("errors")
            source["evidenceArchiveURL"] = collection.get("archiveURL")
            source["evidenceArchiveSHA256"] = collection.get("archiveSHA256")
            source["evidenceScopeDirectories"] = [x for x in (
                plan_item.get("subdirectory"), plan_item.get("packageDirectory")
            ) if x]
            if plan_item.get("secondaryCommit"):
                source["secondaryRepository"] = plan_item.get("secondaryRepository")
                source["secondaryCommit"] = plan_item.get("secondaryCommit")
                source["secondaryBasis"] = plan_item.get("secondaryBasis")
            if plan_item["basis"] == "audited-default-branch-snapshot":
                source["resolution"] = "audited-default-branch-commit-snapshot"
                source["snapshotBranch"] = plan_item.get("requestedRef")
                blockers.add("source-snapshot-not-linked-to-release-artifact")
                source["warning"] = (
                    "Commit was observed during round 2 and its archived content was inspected; "
                    "no reliable correspondence to the resolved registry release artifact was established."
                )
                source["manifestVersions"] = []
            elif plan_item["basis"] == "third-party-preservation-mirror-head":
                source["verified"] = False
                source["mirrorContentVerified"] = not collection.get("errors")
                source["warning"] = (
                    "Only a non-GitHub-fork preservation mirror was located. It is not verified as "
                    "the original author's repository or as the source of any release artifact."
                )
                blockers.add("source-repository-unverified")
                errors.append({
                    "stage": "source-attribution",
                    "repository": plan_item.get("originalRepository"),
                    "error": "Original repository was unavailable; only a non-authoritative preservation mirror is evidenced.",
                })
            elif plan_item["basis"] == "corroborated-registry-gitHead":
                source["warning"] = (
                    "npm has no repository field. Repository identity is corroborated by the package "
                    "author and exact gitHead, not by a declared repository link."
                )
            else:
                source["manifestVersions"] = previous.get("manifestVersions", []) if previous.get("resolvedCommit") == commit else []
            candidates = source.setdefault("candidates", [])
            matching = next((x for x in candidates if x.get("repository") == repo), None)
            if matching is None:
                matching = {"repository": repo, "origin": "round2-cached-ref", "kind": "round2-source"}
                candidates.append(matching)
            matching.update({
                "verified": not plan_item.get("preservationMirror"),
                "defaultBranch": plan_item.get("requestedRef") if "branch" in plan_item["basis"] else matching.get("defaultBranch"),
                "headCommit": commit,
                "round2Commit": commit,
            })
            matching.pop("error", None)
            if plan_item.get("secondaryRepository") and plan_item.get("secondaryCommit"):
                secondary = next((x for x in candidates if x.get("repository") == plan_item["secondaryRepository"]), None)
                if secondary is not None:
                    secondary.update({"verified": True, "headCommit": plan_item["secondaryCommit"]})
            if not plan_item.get("preservationMirror"):
                blockers.discard("source-repository-missing")
                blockers.discard("source-repository-unverified")
            blockers.discard("mutable-source-ref-not-pinned")
            blockers.discard("registry-githead-commit-content-unverified")
            if not collection.get("errors"):
                blockers.discard("source-license-fetch-incomplete")
            if not new_docs and not kept_archive_docs:
                blockers.add("license-file-not-found-at-audited-commit-or-artifact")
            for error in collection.get("errors", []):
                errors.append({"stage": "source-archive-inspection", "error": error})
        else:
            # No authoritative source was established for the four official
            # binary/bundled entries.  Keep their missing-source blocker.
            blockers.add("source-repository-missing")

        supplemental_entry = (supplemental.get("entries") or {}).get(eid) or {}
        source_assessment = supplemental_entry.get("sourceAssessment")
        terms_docs = []
        for term in supplemental_entry.get("termsEvidence", []):
            item = json.loads(json.dumps(term))
            original_path = root / item["storedPath"]
            if original_path.exists():
                relative = _safe_evidence_path(eid.replace(":", "__")) / "terms" / original_path.name
                destination = documents_dir / relative
                destination.parent.mkdir(parents=True, exist_ok=True)
                destination.write_bytes(original_path.read_bytes())
                item["storedPath"] = str(destination.relative_to(root))
                item["sha256"] = sha256(destination.read_bytes())
            terms_docs.append(item)
        binary_evidence = supplemental_entry.get("binaryEvidence") or []
        missing_referenced = supplemental_entry.get("missingReferencedDocuments") or []

        license_docs = new_docs + kept_archive_docs
        # Reclassify recovered artifact text with the same FSL-aware rules.
        for doc in kept_archive_docs:
            if doc.get("kind") == "license" and doc.get("storedPath"):
                text = (root / doc["storedPath"]).read_text(encoding="utf-8", errors="replace")
                doc.update(classify_license(text))
                doc["textSummary"] = "text inside the resolved registry artifact; " + (
                    ", ".join(doc.get("spdxCandidates") or []) if doc.get("recognized")
                    else "manual review required"
                )

        copyright_attributions = []
        for doc in license_docs:
            stored_path = doc.get("storedPath")
            if not stored_path:
                continue
            text = (root / stored_path).read_text(encoding="utf-8", errors="replace")
            for line_number, line in enumerate(text.splitlines(), 1):
                stripped = line.strip()
                if re.search(r"copyright|SPDX-FileCopyrightText|©", stripped, re.I):
                    if re.search(r"copyright (?:notice|owner|holders?|license)|"
                                 r"the above copyright|retain.*copyright|"
                                 r"remove.*copyright|copyright law|"
                                 r"contributors? to the copyright", stripped, re.I):
                        continue
                    copyright_attributions.append({
                        "path": doc.get("path"),
                        "storedPath": stored_path,
                        "line": line_number,
                        "text": stripped[:500],
                        "sourceCommit": doc.get("sourceCommit"),
                        "origin": doc.get("origin"),
                    })
        deduped_attributions = []
        seen_attributions = set()
        for item in copyright_attributions:
            key = (item.get("storedPath"), item.get("line"), item["text"])
            if key not in seen_attributions:
                seen_attributions.add(key)
                deduped_attributions.append(item)

        detected = []
        restrictive = []
        unclassified = []
        for doc in license_docs:
            if doc.get("kind") != "license":
                continue
            detected.extend(doc.get("spdxCandidates") or [])
            restrictive.extend(doc.get("restrictiveIndicators") or [])
            if not doc.get("recognized"):
                unclassified.append(doc.get("path"))
        blockers.discard("license-text-missing-registry-declaration-only")
        if license_docs:
            blockers.discard("license-text-missing")
        else:
            blockers.add("license-text-missing")
        if unclassified:
            blockers.add("license-text-unclassified-needs-manual-review")
        else:
            blockers.discard("license-text-unclassified-needs-manual-review")
        if not any(doc.get("kind") == "license" for doc in license_docs) and declarations:
            blockers.add("license-full-text-missing-declaration-only")
        if eid == "public:minimax-cli":
            blockers.add("dual-license-summary-only-referenced-full-text-missing")
        if restrictive:
            blockers.add("proprietary-or-restricted-license-indicators")
        else:
            blockers.discard("proprietary-or-restricted-license-indicators")
        if eid == "public:minimax-cli":
            blockers.add("referenced-agpl-and-commercial-text-missing")
        if eid == "public:obsidian-cli":
            blockers.add("proprietary-software-terms-observed")
            blockers.add("redistribution-right-not-established-by-observed-terms")
        if eid == "public:android-cli":
            blockers.add("sdk-terms-and-open-source-component-exceptions-require-review")
        if eid == "public:1password-cli":
            warnings.append("General 1Password service terms and subscription requirements were archived; no CLI-specific license was located.")
        if eid == "registry-external:stata":
            blockers.add("commercial-host-application-required")
        if any("FSL-1.1-Apache-2.0" in (doc.get("spdxCandidates") or []) for doc in license_docs):
            blockers.add("fsl-competing-use-restriction-and-future-apache-change")
        if eid == "registry-external:ueatelier":
            warnings.append("THIRD_PARTY_NOTICES.md excludes Epic/Unreal content from the project MIT declaration; host-content terms remain separate.")
        if recovered:
            blockers.discard("artifact-digest-mismatch")
            warnings.append("RESOLVED-DOWNLOAD-TRUNCATION: prior artifact bytes were incomplete; complete retry matched registry digests and was inspected offline. See packageArchives.recovery and artifact-recovery-round2.json.")

        license_info = entry.setdefault("license", {})
        license_info.update({
            "textRetrieved": bool(license_docs),
            "licensePaths": [doc.get("path") for doc in license_docs if doc.get("kind") == "license"],
            "noticePaths": [doc.get("path") for doc in license_docs if doc.get("kind") == "notice"],
            "documents": license_docs,
            "declarations": declarations,
            "termsEvidence": terms_docs,
            "detectedSPDXCandidates": sorted(set(detected)),
            "restrictiveIndicators": sorted(set(restrictive)),
            "missingReferencedDocuments": missing_referenced,
            "copyrightAttributions": deduped_attributions,
            "copyrightAttributionNote": "Mechanical line extraction from retrieved license/notice files; absence of a match does not prove absence of copyright ownership. NOTICE contents still require manual obligations review.",
            "legalConclusion": "none; evidence and pattern candidates require legal review; declarations and service terms are not license approval",
            "round2FullTextPatternRecognized": bool(license_docs) and not unclassified,
        })
        if source_assessment:
            entry.setdefault("source", {})["assessment"] = source_assessment
        entry["round2"] = {
            "auditedAt": now_iso(),
            "mode": "offline-cached-evidence-merge",
            "sourcePlan": "build/verification/external-provenance-work/source-plan.json",
            "sourceDocuments": "build/verification/external-provenance-work/source-documents-round2.json",
            "supplementalEvidence": str(evidence_path.relative_to(root)) if evidence_path.is_relative_to(root) else str(evidence_path),
            "previousReport": str(base_path.relative_to(root)) if base_path.is_relative_to(root) else str(base_path),
            "supersededSourceErrorCount": superseded_errors,
            "binaryEvidence": binary_evidence,
            "releaseArtifactLinkEstablished": bool(
                plan_item and plan_item.get("linkedToResolvedPackage")
                and plan_item.get("basis") != "corroborated-registry-gitHead"
            ),
            "registryGitHeadOnlyCorroboration": bool(
                plan_item and plan_item.get("basis") == "corroborated-registry-gitHead"
            ),
            "authoritativeSource": bool(plan_item and plan_item.get("authoritative", True)),
        }
        entry["errors"] = errors
        entry["warnings"] = warnings
        entry["blockers"] = sorted(blockers)
        entry["blocked"] = bool(blockers)
        review_required = (["license-text-legal-review-required"] if license_docs
                           else ["license-acquisition-and-legal-review-required"])
        if terms_docs:
            review_required.append("official-terms-legal-review-required")
        entry["reviewRequired"] = sorted(set(review_required))
        release_blockers = set(entry.get("releaseBlockers") or [])
        release_blockers.difference_update(entry.get("blockers", []))  # old values replaced below
        release_blockers = set(original.get("releaseBlockers") or [])
        release_blockers.difference_update(source_blockers | license_blockers)
        release_blockers.update(blockers)
        release_blockers.update(review_required)
        if entry["source"].get("immutableRef") and entry["source"].get("resolvedCommit"):
            release_blockers.discard("source-not-pinned-to-audited-commit")
        release_blockers.add("external-provenance-evidence-does-not-clear-release")
        entry["releaseAllowed"] = False
        entry["releaseBlockers"] = sorted(release_blockers)
        results.append(entry)
        raw_results[eid] = {
            "id": eid,
            "sourceDocuments": raw_documents,
            "installScripts": previous_raw.get("installScripts") or {},
            "note": "Round-2 merge; artifact text from the cached base raw report and source text from SHA-verified round-2 archives.",
        }

    order = {item["id"]: index for index, item in enumerate(base_document["entries"])}
    results.sort(key=lambda item: order.get(item["id"], 9999))
    summary = summarize(results)
    summary.update({
        "authoritativeSourceCommitCount": sum(
            bool(x["source"].get("verified") and x["source"].get("resolvedCommit")
                 and x["source"].get("authoritative", True)) for x in results
        ),
        "releaseArtifactLinkedSourceCount": sum(
            bool(x["source"].get("resolvedCommit") and x["source"].get("linkedToResolvedPackage")
                 and x["source"].get("basis") != "corroborated-registry-gitHead")
            for x in results
        ),
        "snapshotWithoutReleaseArtifactLinkIds": sorted(
            x["id"] for x in results
            if x["source"].get("releaseArtifactRelationship") == "source-snapshot-not-linked-to-release-artifact"
        ),
        "nonAuthoritativeOrWeakSourceAttributionIds": sorted(
            x["id"] for x in results if x["id"] == "registry-external:stata"
            or x["source"].get("authoritative") is False
        ),
        "licenseFullTextPatternRecognizedCount": sum(
            bool(x["license"].get("round2FullTextPatternRecognized")) for x in results
        ),
        "licenseFullTextNotEstablishedIds": sorted(
            x["id"] for x in results if not x["license"].get("round2FullTextPatternRecognized")
        ),
        "noLicenseDocumentOrDeclarationIds": sorted(
            x["id"] for x in results
            if not any(d.get("kind") == "license" for d in x["license"].get("documents", []))
            and not x["license"].get("declarations")
        ),
        "packageVersionTagLinkedSourceCount": sum(
            x["source"].get("basis") == "resolved-package-version-tag" for x in results
        ),
        "registryGitHeadLinkedSourceCount": sum(
            x["source"].get("basis") in {"registry-gitHead", "corroborated-registry-gitHead"}
            for x in results
        ),
        "licenseDeclarationOnlyIds": sorted(
            x["id"] for x in results if x["license"].get("declarations")
            and not any(d.get("kind") == "license" for d in x["license"].get("documents", []))
        ),
        "officialTermsOnlyIds": sorted(
            x["id"] for x in results if x["license"].get("termsEvidence")
            and not any(d.get("kind") == "license" for d in x["license"].get("documents", []))
        ),
        "officialTermsAlongsideOtherSourceEvidenceIds": sorted(
            x["id"] for x in results if x["license"].get("termsEvidence")
            and any(d.get("kind") == "license" for d in x["license"].get("documents", []))
        ),
        "proprietaryTermsObservedIds": sorted(
            x["id"] for x in results if "proprietary-software-terms-observed" in x["blockers"]
        ),
        "fslOrCompetingUseRestrictionIds": sorted(
            x["id"] for x in results if "fsl-competing-use-restriction-and-future-apache-change" in x["blockers"]
        ),
        "round2Note": (
            "sourceCommitVerified means a commit and archived content were verified, not that the "
            "commit corresponds to the resolved release. licenseTextRetrieved includes a dual-license "
            "notice; round2FullTextPatternRecognized is stricter but still not legal approval."
        ),
    })
    summary["proprietaryOrRestrictedIds"] = sorted(
        x["id"] for x in results
        if "proprietary-or-restricted-license-indicators" in x["blockers"]
        or "proprietary-software-terms-observed" in x["blockers"]
        or "fsl-competing-use-restriction-and-future-apache-change" in x["blockers"]
    )
    document = json.loads(json.dumps(base_document))
    document["generatedAt"] = now_iso()
    document["round2"] = {
        "mode": "offline-cached-evidence-merge",
        "baseReport": str(base_path.relative_to(root)) if base_path.is_relative_to(root) else str(base_path),
        "baseRawReport": str(raw_base_path.relative_to(root)) if raw_base_path.is_relative_to(root) else str(raw_base_path),
        "evidenceIndex": str(evidence_path.relative_to(root)) if evidence_path.is_relative_to(root) else str(evidence_path),
        "networkRequestsDuringMerge": 0,
        "releasePolicy": "unchanged; every entry remains releaseAllowed=false",
    }
    document.setdefault("methodology", {})["round2"] = (
        "Cached git refs and fixed-commit GitHub source archives; only license/NOTICE/declaration "
        "members read as data; official terms stored separately; no clone, build, or execution."
    )
    document["summary"] = summary
    document["entries"] = results
    output.parent.mkdir(parents=True, exist_ok=True)
    temporary = output.with_name(output.name + ".tmp")
    temporary.write_text(json.dumps(document, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    os.replace(str(temporary), str(output))
    if not args.no_raw:
        raw_document = {
            "schemaVersion": SCHEMA_VERSION,
            "generatedAt": now_iso(),
            "round2BaseRaw": str(raw_base_path),
            "entries": [raw_results[item["id"]] for item in results],
        }
        temporary_raw = raw_output.with_name(raw_output.name + ".tmp")
        temporary_raw.write_text(json.dumps(raw_document, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
        os.replace(str(temporary_raw), str(raw_output))
    print(json.dumps(summary, ensure_ascii=False, indent=2))
    return 0


def load_inputs(root):
    catalog_path = root / "Resources" / "CLIAnything" / "catalog.json"
    with catalog_path.open("r", encoding="utf-8") as handle:
        catalog = json.load(handle)
    entries = [x for x in catalog.get("entries", [])
               if x.get("licenseStatus") == "unknown-external-not-audited"]
    registry_by_name = {}
    for filename in ("registry.json", "public_registry.json"):
        path = root / "Vendor" / "CLI-Anything" / "upstream-manifests" / filename
        if not path.exists():
            continue
        with path.open("r", encoding="utf-8") as handle:
            doc = json.load(handle)
        for reg in doc.get("clis") or []:
            registry_by_name[(filename, reg.get("name"))] = reg
            registry_by_name.setdefault(reg.get("name"), reg)
    return catalog_path, entries, registry_by_name


def select_entries(entries, only, limit):
    selected = entries
    if only:
        wanted = set()
        for value in only:
            wanted.update(x.strip() for x in value.split(",") if x.strip())
        selected = [x for x in selected if x["id"] in wanted or x.get("name") in wanted]
    if limit is not None:
        selected = selected[:max(0, limit)]
    return selected


def summarize(entries):
    def ids(predicate):
        return sorted(x["id"] for x in entries if predicate(x))

    source_verified = [x for x in entries if x["source"].get("verified") and x["source"].get("resolvedCommit")]
    immutable = [x for x in source_verified if x["source"].get("immutableRef")]
    license_text = [x for x in entries if x["license"].get("textRetrieved")]
    exact_version = [x for x in entries if x["version"].get("exactResolved")]
    registry_artifacts = [x for x in entries if x.get("package") and (
        x["package"].get("tarballURL") or x["package"].get("artifacts") or
        (x.get("homebrew") or {}).get("artifacts")
    )]
    return {
        "selectedCount": len(entries),
        "exactVersionResolvedCount": len(exact_version),
        "registryOrBinaryArtifactEvidenceCount": len(registry_artifacts),
        "sourceRepositoryVerifiedCount": len(source_verified),
        "sourceCommitVerifiedCount": len(source_verified),
        "immutableTagOrCommitSourceCount": len(immutable),
        "licenseTextRetrievedCount": len(license_text),
        "noticeTextRetrievedCount": sum(bool(x["license"].get("noticePaths")) for x in entries),
        "spdxPatternCandidateCount": sum(bool(x["license"].get("detectedSPDXCandidates")) for x in entries),
        "blockedCount": sum(x["blocked"] for x in entries),
        "withErrorsCount": sum(bool(x["errors"]) for x in entries),
        "releaseAllowedCount": sum(bool(x["releaseAllowed"]) for x in entries),
        "packageManagerCounts": {
            manager: sum(x["install"]["packageManager"] == manager for x in entries)
            for manager in sorted(set(x["install"]["packageManager"] for x in entries))
        },
        "missingSourceIds": ids(lambda x: not x["source"].get("repository")),
        "unverifiedSourceIds": ids(lambda x: bool(x["source"].get("repository")) and not x["source"].get("verified")),
        "missingLicenseTextIds": ids(lambda x: not x["license"].get("textRetrieved")),
        "installScriptBlockedIds": ids(lambda x: any(
            "install-script" in reason or "installer" in reason or "build-code" in reason or
            "build-scripts" in reason or "source-build" in reason or "build-and-build" in reason
            for reason in x["blockers"]
        )),
        "proprietaryOrRestrictedIds": ids(lambda x: "proprietary-or-restricted-license-indicators" in x["blockers"]),
        "mutableSourceIds": ids(lambda x: "mutable-source-ref-not-pinned" in x["blockers"]),
        "catalogVersionUnavailableIds": ids(lambda x: "catalog-version-unavailable-in-registry" in x["blockers"]),
        "note": "exactVersionResolved includes a selected registry release, Homebrew version, or verified source tag; it does not mean the original install command was pinned.",
    }


def main(argv=None):
    default_root = Path(__file__).resolve().parents[2]
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, default=default_root)
    parser.add_argument("--output", type=Path, default=None)
    parser.add_argument("--raw-output", type=Path, default=None)
    parser.add_argument("--limit", type=int, default=None)
    parser.add_argument("--only", action="append", default=[],
                        help="Comma-separated entry ids or names; repeatable")
    parser.add_argument("--workers", type=int, default=4)
    parser.add_argument("--timeout", type=float, default=25.0)
    parser.add_argument("--git-timeout", type=float, default=50.0)
    parser.add_argument("--no-raw", action="store_true")
    parser.add_argument("--round2", action="store_true",
                        help="Merge cached round-2 evidence offline instead of performing a network audit")
    parser.add_argument("--round2-base", type=Path, default=Path("external-provenance-before-round2.json"))
    parser.add_argument("--round2-raw-base", type=Path, default=Path("external-provenance-before-round2.raw.json"))
    parser.add_argument("--round2-evidence", type=Path, default=Path("external-provenance-round2-evidence.json"))
    args = parser.parse_args(argv)

    root = args.root.resolve()
    if args.round2:
        return run_round2_merge(root, args)
    output = (args.output or root / "build" / "verification" / "external-provenance.json").resolve()
    raw_output = (args.raw_output or output.with_name(output.stem + ".raw.json")).resolve()
    catalog_path, all_entries, registry_by_name = load_inputs(root)
    entries = select_entries(all_entries, args.only, args.limit)
    fetcher = Fetcher(timeout=args.timeout)
    git = GitProbe(timeout=args.git_timeout)
    results = []
    raw_results = {}

    def run(entry):
        reg = registry_by_name.get(entry.get("name"), {})
        try:
            return process_entry(entry, reg, root, fetcher, git)
        except Exception as exc:  # one malformed entry must not stop the audit
            evidence = {
                "id": entry["id"], "name": entry.get("name"),
                "catalog": {"version": entry.get("version")},
                "releaseAllowed": False, "blocked": True,
                "blockers": ["internal-audit-error"],
                "errors": [{"stage": "uncaught", "error": "{}: {}".format(type(exc).__name__, exc)}],
                "auditedAt": now_iso(),
            }
            raw = {"id": entry["id"], "sourceDocuments": {}, "installScripts": {}}
            return evidence, raw

    with concurrent.futures.ThreadPoolExecutor(max_workers=max(1, args.workers)) as pool:
        future_map = {pool.submit(run, entry): entry for entry in entries}
        for future in concurrent.futures.as_completed(future_map):
            entry = future_map[future]
            evidence, raw = future.result()
            results.append(evidence)
            raw_results[entry["id"]] = raw
            print("[done] {:32s} blocked={} errors={}".format(
                entry["id"], evidence.get("blocked"), len(evidence.get("errors") or [])
            ), file=sys.stderr)

    order = {entry["id"]: index for index, entry in enumerate(all_entries)}
    results.sort(key=lambda item: order.get(item["id"], 9999))
    summary = summarize(results)
    document = {
        "schemaVersion": SCHEMA_VERSION,
        "generatedAt": now_iso(),
        "root": str(root),
        "catalog": str(catalog_path),
        "selection": {
            "licenseStatus": "unknown-external-not-audited",
            "catalogExternalCount": len(all_entries),
            "selectedCount": len(entries),
            "only": args.only,
            "limit": args.limit,
        },
        "methodology": {
            "registries": ["npm registry version endpoints", "PyPI JSON API", "Homebrew formula/cask API"],
            "source": ["git ls-remote --symref --heads --tags", "GitHub raw files at resolved commit"],
            "rateLimiting": "bounded worker count, per-host HTTP spacing, serialized spaced git probes, Retry-After handling",
            "license": "retrieved text hashed and pattern-classified only; registry declared licenses are not legal conclusions",
            "homepage": "excluded as source evidence unless separately present in registry source_url/install metadata",
            "execution": "no package installation, no remote script execution, no clone, no gh, no xcodebuild",
            "releasePolicy": "all entries remain releaseAllowed=false",
        },
        "summary": summary,
        "entries": results,
    }
    output.parent.mkdir(parents=True, exist_ok=True)
    temporary = output.with_name(output.name + ".tmp")
    with temporary.open("w", encoding="utf-8") as handle:
        json.dump(document, handle, ensure_ascii=False, indent=2)
        handle.write("\n")
    os.replace(str(temporary), str(output))

    if not args.no_raw:
        raw_document = {
            "schemaVersion": SCHEMA_VERSION,
            "generatedAt": now_iso(),
            "entries": [raw_results[item["id"]] for item in results],
        }
        temporary_raw = raw_output.with_name(raw_output.name + ".tmp")
        with temporary_raw.open("w", encoding="utf-8") as handle:
            json.dump(raw_document, handle, ensure_ascii=False, indent=2)
            handle.write("\n")
        os.replace(str(temporary_raw), str(raw_output))

    print(json.dumps(summary, ensure_ascii=False, indent=2))
    print("Wrote {}".format(output))
    if not args.no_raw:
        print("Wrote {}".format(raw_output))
    return 0 if len(results) == len(entries) else 1


if __name__ == "__main__":
    sys.exit(main())
