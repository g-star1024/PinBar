#!/usr/bin/env python3
"""Audit HKUDS/CLI-Anything without executing upstream setup scripts.

The generated catalog is intentionally conservative: external registry entries
are not treated as vendored source, and conflicting/missing license evidence
blocks release for that entry. This script has no UI and executes no harness
unless smoke.py is invoked explicitly by the operator.
"""

from __future__ import annotations

import argparse
import ast
import copy
import difflib
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
from collections import Counter
from pathlib import Path
from typing import Any, Dict, Iterable, List, Optional, Tuple

UPSTREAM_URL = "https://github.com/HKUDS/CLI-Anything"
PINNED_COMMIT = "34f519533bc175d2fe287ab8316b0dd99bb9cc43"
SCHEMA_VERSION = 2
COMMERCIAL_EXCLUSIONS_PATH = Path(__file__).with_name("commercial-exclusions.json")
ANALYTICS_REL = "cli-hub/cli_hub/analytics.py"
IGNORE_NAMES = {".git", "__pycache__", ".pytest_cache", ".mypy_cache", ".ruff_cache", ".venv", "venv", "node_modules", "dist", "build"}
IGNORE_SUFFIXES = {".pyc", ".pyo", ".DS_Store"}
LICENSE_RE = re.compile(r"apache(?:\s+license)?(?:\s*,?\s*version)?\s*2(?:\.0)?|apache-2\.0", re.I)
MIT_RE = re.compile(r"\bmit\s+license\b|\blicense\s*=\s*[\"']MIT[\"']|OSI Approved :: MIT License", re.I)
GPL3_RE = re.compile(r"GNU General Public License v3|GPLv3|GPL-3\.0", re.I)
AGPL3_RE = re.compile(r"GNU Affero General Public License v3|AGPL-3\.0", re.I)

PERMISSION_RULES: List[Tuple[str, str, re.Pattern[str]]] = [
    ("network", "HTTP/socket/network client", re.compile(r"\b(?:requests|httpx|aiohttp|urllib|websocket|socket|fetch\s*\()", re.I)),
    ("process", "subprocess/shell execution", re.compile(r"\bsubprocess\b|\bos\.system\s*\(|\bPopen\s*\(|child_process", re.I)),
    ("filesystem-write", "file write/delete/move", re.compile(r"\.write_text\s*\(|\.write_bytes\s*\(|\.unlink\s*\(|\brmtree\s*\(|\bos\.remove\s*\(|\bos\.remove\s*\(|\bshutil\.move\s*\(|open\([^)]*[\"'][wa]", re.I)),
    ("accessibility-automation", "AppleScript/accessibility/GUI events", re.compile(r"osascript|NSAppleScript|AXUIElement|ApplicationServices|CGEvent|pyautogui|accessibility", re.I)),
    ("credentials", "credentials/tokens/cookies mentioned or accessed", re.compile(r"keychain|find-generic-password|api[_-]?key|access[_-]?token|password|cookie|secret", re.I)),
    ("browser-profile", "browser profile/history/cookie database", re.compile(r"Login Data|Cookies\.sqlite|History\.sqlite|Library/Application Support/(?:Google/Chrome|Safari|Firefox)", re.I)),
    ("privileged", "sudo/launchctl/device or process control", re.compile(r"\bsudo\b|launchctl|/dev/|task_for_pid|kill\s+-9", re.I)),
    ("package-install", "runtime package installation", re.compile(r"pip\s+install|npm\s+install|brew\s+install|npx\s+", re.I)),
]


def utc_commit(source: Path) -> Optional[str]:
    try:
        return subprocess.check_output(
            ["git", "-C", str(source), "rev-parse", "HEAD"], text=True, stderr=subprocess.DEVNULL
        ).strip()
    except (subprocess.CalledProcessError, FileNotFoundError):
        return None


def read_json(path: Path) -> Any:
    return json.loads(path.read_text(encoding="utf-8"))


def json_dump(path: Path, value: Any) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(value, ensure_ascii=False, indent=2, sort_keys=False) + "\n", encoding="utf-8")


def sha256(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def should_ignore(path: Path) -> bool:
    return any(part in IGNORE_NAMES for part in path.parts) or path.suffix in IGNORE_SUFFIXES or path.name == ".DS_Store"


def copied_files(root: Path) -> Iterable[Path]:
    if not root.exists():
        return []
    return sorted(p for p in root.rglob("*") if p.is_file() and not should_ignore(p.relative_to(root)))


def literal(node: Optional[ast.AST], constants: Dict[str, Any]) -> Any:
    if node is None:
        return None
    if isinstance(node, ast.Name) and node.id in constants:
        return constants[node.id]
    try:
        value = ast.literal_eval(node)
        if isinstance(value, ast.AST):
            return None
        return value
    except (ValueError, SyntaxError, TypeError):
        return None


def setup_metadata(path: Path) -> Dict[str, Any]:
    result: Dict[str, Any] = {"manifest": path.name, "version": None, "name": None, "dependencies": [], "entryPoints": [], "declaredLicenses": [], "pythonRequires": None}
    try:
        tree = ast.parse(path.read_text(encoding="utf-8"), filename=str(path))
    except (SyntaxError, UnicodeDecodeError) as exc:
        result["parseError"] = str(exc)
        return result
    constants: Dict[str, Any] = {}
    for node in tree.body:
        if isinstance(node, ast.Assign) and len(node.targets) == 1 and isinstance(node.targets[0], ast.Name):
            value = literal(node.value, constants)
            if value is not None:
                constants[node.targets[0].id] = value
    for node in ast.walk(tree):
        if not isinstance(node, ast.Call):
            continue
        func = node.func
        is_setup = (isinstance(func, ast.Name) and func.id == "setup") or (isinstance(func, ast.Attribute) and func.attr == "setup")
        if not is_setup:
            continue
        keywords = {kw.arg: kw.value for kw in node.keywords if kw.arg}
        result["name"] = literal(keywords.get("name"), constants)
        result["version"] = literal(keywords.get("version"), constants)
        result["pythonRequires"] = literal(keywords.get("python_requires"), constants)
        deps = literal(keywords.get("install_requires"), constants)
        if isinstance(deps, list):
            result["dependencies"] = [str(x) for x in deps]
        licenses: List[str] = []
        license_value = literal(keywords.get("license"), constants)
        if isinstance(license_value, str):
            licenses.append(license_value)
        classifiers = literal(keywords.get("classifiers"), constants)
        if isinstance(classifiers, list):
            licenses.extend(str(x) for x in classifiers if "License ::" in str(x))
        result["declaredLicenses"] = licenses
        entry_points = literal(keywords.get("entry_points"), constants)
        if isinstance(entry_points, dict):
            for group, entries in entry_points.items():
                if group != "console_scripts" or not isinstance(entries, list):
                    continue
                for entry in entries:
                    if isinstance(entry, str) and "=" in entry:
                        command, target = entry.split("=", 1)
                        result["entryPoints"].append({"command": command.strip(), "target": target.strip()})
    return result


def pyproject_metadata(path: Path) -> Dict[str, Any]:
    result: Dict[str, Any] = {"manifest": path.name, "version": None, "name": None, "dependencies": [], "entryPoints": [], "declaredLicenses": [], "pythonRequires": None}
    data: Dict[str, Any] = {}
    try:
        try:
            import tomllib  # type: ignore
            data = tomllib.loads(path.read_text(encoding="utf-8"))
        except ModuleNotFoundError:
            import tomli  # type: ignore
            data = tomli.loads(path.read_text(encoding="utf-8"))
    except Exception as exc:  # parsing is best-effort and reported
        result["parseError"] = str(exc)
        return result
    project = data.get("project") if isinstance(data, dict) else None
    if not isinstance(project, dict):
        return result
    result["name"] = project.get("name")
    result["version"] = project.get("version")
    result["dependencies"] = project.get("dependencies") or []
    result["pythonRequires"] = project.get("requires-python")
    license_value = project.get("license")
    if isinstance(license_value, str):
        result["declaredLicenses"].append(license_value)
    elif isinstance(license_value, dict) and license_value.get("text"):
        result["declaredLicenses"].append(license_value["text"])
    scripts = project.get("scripts") or {}
    if isinstance(scripts, dict):
        result["entryPoints"] = [{"command": str(k), "target": str(v)} for k, v in scripts.items()]
    return result


def package_json_metadata(path: Path) -> Dict[str, Any]:
    result: Dict[str, Any] = {"manifest": path.name, "version": None, "name": None, "dependencies": [], "entryPoints": [], "declaredLicenses": [], "pythonRequires": None}
    try:
        data = read_json(path)
    except Exception as exc:
        result["parseError"] = str(exc)
        return result
    result["name"] = data.get("name")
    result["version"] = data.get("version")
    result["dependencies"] = list((data.get("dependencies") or {}).keys())
    if data.get("license"):
        result["declaredLicenses"].append(str(data["license"]))
    bins = data.get("bin") or {}
    if isinstance(bins, str):
        result["entryPoints"] = [{"command": data.get("name") or path.parent.name, "target": bins}]
    elif isinstance(bins, dict):
        result["entryPoints"] = [{"command": str(k), "target": str(v)} for k, v in bins.items()]
    return result


def inspect_manifest(harness: Path) -> Tuple[Optional[Path], Dict[str, Any], List[str]]:
    candidates = [harness / "setup.py", harness / "pyproject.toml", harness / "package.json"]
    candidates += [p for p in sorted(harness.rglob("*")) if p.is_file() and p.name in {"setup.py", "pyproject.toml", "package.json"} and "tests" not in p.parts and p.parent != harness]
    existing = list(dict.fromkeys(p for p in candidates if p.is_file()))
    if not existing:
        return None, {"dependencies": [], "entryPoints": [], "declaredLicenses": []}, []
    primary = existing[0]
    if primary.name == "setup.py":
        meta = setup_metadata(primary)
    elif primary.name == "pyproject.toml":
        meta = pyproject_metadata(primary)
    else:
        meta = package_json_metadata(primary)
    manifests = [p.relative_to(harness).as_posix() for p in existing]
    # Merge entry points and dependencies from a pyproject that only defines build data.
    for path in existing[1:]:
        if path.name == "setup.py":
            extra = setup_metadata(path)
        elif path.name == "pyproject.toml":
            extra = pyproject_metadata(path)
        else:
            extra = package_json_metadata(path)
        if not meta.get("entryPoints"):
            meta["entryPoints"] = extra.get("entryPoints") or []
        if not meta.get("dependencies"):
            meta["dependencies"] = extra.get("dependencies") or []
        if not meta.get("version"):
            meta["version"] = extra.get("version")
        if not meta.get("declaredLicenses"):
            meta["declaredLicenses"] = extra.get("declaredLicenses") or []
    return primary, meta, manifests


def normalize_license(text: str, license_section: bool = False) -> Optional[str]:
    if AGPL3_RE.search(text):
        return "AGPL-3.0"
    if GPL3_RE.search(text):
        return "GPL-3.0"
    if MIT_RE.search(text) or (license_section and re.search(r"\bMIT\b", text, re.I)):
        return "MIT"
    if LICENSE_RE.search(text):
        return "Apache-2.0"
    return None


def license_evidence(tool_dir: Path, harness: Path) -> Tuple[List[str], List[Dict[str, str]], List[str]]:
    declarations: List[str] = []
    evidence: List[Dict[str, str]] = []
    texts: List[str] = []
    if not tool_dir.exists():
        return [], evidence, texts
    for path in sorted(tool_dir.rglob("*")):
        if not path.is_file() or should_ignore(path.relative_to(tool_dir)):
            continue
        rel = path.relative_to(tool_dir).as_posix()
        lower = path.name.lower()
        if lower.startswith("license") or lower.startswith("licence") or lower.startswith("copying"):
            texts.append(rel)
        # Lockfiles describe transitive dependencies, not this harness's own
        # license. Only direct package metadata and project READMEs are used.
        is_metadata = path.name in {"setup.py", "setup.cfg", "pyproject.toml", "package.json"}
        is_readme = path.name.lower().startswith("readme") and path.suffix.lower() == ".md"
        if not (is_metadata or is_readme) or "tests" in path.parts:
            continue
        try:
            text = path.read_text(encoding="utf-8", errors="replace")
        except OSError:
            continue
        matches: List[Tuple[int, str]] = []
        if is_readme:
            for match in re.finditer(r"(?im)^#{1,4}\s*(?:license|licence)\s*$", text):
                section = text[match.end():match.end() + 1200]
                section = re.split(r"(?m)^#{1,4}\s+", section, maxsplit=1)[0]
                detected = normalize_license(section, license_section=True)
                if detected:
                    line = text.count("\n", 0, match.start()) + 1
                    matches.append((line, detected))
        else:
            for line_no, line in enumerate(text.splitlines(), 1):
                if "license" in line.lower() or "license ::" in line:
                    detected = normalize_license(line)
                    if detected:
                        matches.append((line_no, detected))
        for line_no, detected in matches[:8]:
            declarations.append(detected)
            evidence.append({"license": detected, "path": rel, "line": str(line_no)})
    unique_evidence = {(x["license"], x["path"], x["line"]): x for x in evidence}
    evidence = list(unique_evidence.values())
    return sorted(set(declarations)), evidence[:30], sorted(set(texts))


def scan_permissions(tool_dir: Path) -> Tuple[List[str], List[str], str]:
    flags: List[str] = []
    evidence: List[str] = []
    for path in copied_files(tool_dir):
        rel = path.relative_to(tool_dir).as_posix()
        if "tests" in path.parts or path.suffix.lower() not in {".py", ".js", ".ts", ".sh", ".swift"}:
            continue
        try:
            text = path.read_text(encoding="utf-8", errors="replace")
        except OSError:
            continue
        if len(text) > 2_000_000:
            text = text[:2_000_000]
        lines = text.splitlines()
        for flag, description, pattern in PERMISSION_RULES:
            found_line = None
            for index, line in enumerate(lines, 1):
                if pattern.search(line):
                    found_line = index
                    break
            if found_line is not None:
                value = f"{flag}: {description}"
                if value not in flags:
                    flags.append(value)
                if len(evidence) < 24:
                    evidence.append(f"{rel}:{found_line} ({flag})")
    if any(x.startswith("privileged:") or x.startswith("accessibility-automation:") for x in flags):
        risk = "high"
    elif any(x.startswith("process:") or x.startswith("filesystem-write:") for x in flags) and any(x.startswith("network:") for x in flags):
        risk = "high"
    elif flags:
        risk = "medium"
    else:
        risk = "low"
    return flags, evidence, risk


MAC_APP_CANDIDATES: Dict[str, List[str]] = {
    "3mf": ["Blender.app"], "audacity": ["Audacity.app"], "blender": ["Blender.app"],
    "calibre": ["calibre.app"], "cloudcompare": ["CloudCompare.app"], "comfyui": [],
    "drawio": ["draw.io.app"], "eez-studio": ["EEZ Studio.app"], "freecad": ["FreeCAD.app"],
    "gimp": ["GIMP.app"], "godot": ["Godot.app"], "inkscape": ["Inkscape.app"],
    "iterm2": ["iTerm.app"], "joplin": ["Joplin.app"], "kdenlive": ["Kdenlive.app"],
    "krita": ["Krita.app"], "libreoffice": ["LibreOffice.app"], "live2d": ["Live2D Cubism.app"],
    "mubu": ["幕布.app", "Mubu.app"], "musescore": ["MuseScore 4.app", "MuseScore 3.app"],
    "obs-studio": ["OBS.app"], "obsidian": ["Obsidian.app"], "openscreen": ["Openscreen.app"],
    "pm2": [], "qgis": ["QGIS.app"], "renderdoc": ["RenderDoc.app"], "safari": ["Safari.app"],
    "shotcut": ["Shotcut.app"], "siyuan": ["SiYuan.app", "思源笔记.app"], "sketch": ["Sketch.app"],
    "unrealinsights": ["Unreal Insights.app"], "videocaptioner": ["VideoCaptioner.app"],
    "wavetone": ["WaveTone.app"], "zotero": ["Zotero.app"],
}
HOST_COMMANDS: Dict[str, List[str]] = {
    "chromadb": ["chroma"], "cloudanalyzer": ["cloudanalyzer"], "comfyui": ["comfy"],
    "ffmpeg": ["ffmpeg"], "joplin": ["joplin"], "n8n": ["n8n"], "ollama": ["ollama"],
    "pm2": ["pm2"], "qgis": ["qgis"], "wiremock": ["java"], "zotero": ["zotero"],
}
REMOTE_HOST_TOOLS = {
    "adguardhome", "anygen", "browser", "cc-switch", "cloudanalyzer", "dify-workflow", "exa",
    "firefly-iii", "hacker-feeds-cli", "intelwatch", "jumpserver", "mailchimp", "minimax",
    "notebooklm", "novita", "n8n", "obsidian", "ollama", "openwebui", "palmier", "seaclip",
    "siyuan", "tigris", "zoom",
}


def probe_host(top: str, display: str, requires: str) -> Tuple[str, str, List[str]]:
    evidence: List[str] = []
    apps = MAC_APP_CANDIDATES.get(top, [display, top])
    app_dirs = [Path("/Applications"), Path.home() / "Applications", Path("/System/Applications")]
    for app in apps:
        app_name = app if app.endswith(".app") else app + ".app"
        for directory in app_dirs:
            candidate = directory / app_name
            if candidate.exists():
                evidence.append(str(candidate))
    commands = HOST_COMMANDS.get(top, [])
    for command in commands:
        path = shutil.which(command)
        if path:
            evidence.append(path)
    evidence = [p.replace(str(Path.home()), "~") for p in evidence]
    if evidence:
        return "detected-audit-host", "Found a standard macOS app or runtime command on the auditing host; this does not prove API access or compatibility.", evidence
    if apps and top in MAC_APP_CANDIDATES and top not in REMOTE_HOST_TOOLS:
        return "not-found-standard-paths", "No mapped app/runtime command in standard macOS locations; the CLI may instead use a remote service or custom path.", evidence
    if top in REMOTE_HOST_TOOLS or re.search(r"(?i)api key|cloud|remote|server|instance|running|http|account|docker", requires):
        return "service-or-custom-runtime-not-inspected", "Remote service, custom endpoint or external runtime; presence/authentication was not checked.", evidence
    return "unknown", "No reliable standard-path host mapping; inspect systemRequirements and harness documentation before execution.", evidence


def infer_language(registry: Dict[str, Any], meta: Dict[str, Any]) -> str:
    manifest = meta.get("manifest")
    if manifest == "package.json":
        return "JavaScript/Node.js"
    if manifest in {"setup.py", "pyproject.toml"}:
        return "Python"
    package_manager = str(registry.get("package_manager") or "").lower()
    install = str(registry.get("install_cmd") or "").lower()
    if package_manager == "npm" or "npm " in install or "npx " in install:
        return "JavaScript/Node.js"
    if package_manager == "cargo" or "cargo " in install:
        return "Rust"
    if package_manager == "go" or "go install" in install:
        return "Go"
    if package_manager == "brew":
        return "unknown (brew formula)"
    if "pip " in install:
        return "Python"
    return "unknown"


def repo_from_install(registry: Dict[str, Any]) -> Tuple[Optional[str], Optional[str]]:
    source = registry.get("source_url")
    install = str(registry.get("install_cmd") or "")
    match = re.search(r"https://github\.com/[^/\s]+/[^/\s#]+", install)
    install_repo = match.group(0) if match else None
    subdir = re.search(r"subdirectory=([^&\s]+)", install)
    if source:
        return str(source), subdir.group(1) if subdir else None
    if install_repo and "HKUDS/CLI-Anything" not in install_repo:
        return install_repo, subdir.group(1) if subdir else None
    return None, subdir.group(1) if subdir else None


def base_entry(entry_id: str, name: str, display_name: str) -> Dict[str, Any]:
    return {
        "id": entry_id,
        "name": name,
        "displayName": display_name,
        "sourceKind": "unknown",
        "sourceURL": None,
        "sourceCommit": None,
        "sourcePinned": False,
        "relativePath": None,
        "upstreamPath": None,
        "auditSourcePath": None,
        "vendorPath": None,
        "appBundlePath": None,
        "sourceInclusionAllowed": False,
        "sourceReviewStatus": "blocked",
        "distributionExcluded": False,
        "distributionExclusionReason": None,
        "version": None,
        "registryVersion": None,
        "packageVersion": None,
        "versionMatches": None,
        "language": "unknown",
        "entryPoint": None,
        "entryTarget": None,
        "allEntryPoints": [],
        "manifest": None,
        "manifestPaths": [],
        "dependencies": [],
        "systemRequirements": None,
        "hostApp": display_name,
        "hostPresence": "not-probed",
        "hostPresenceReason": "Host presence has not been probed for this external entry.",
        "hostEvidence": [],
        "homepage": None,
        "declaredLicenses": [],
        "licenseEvidence": [],
        "licenseTextPaths": [],
        "rootLicensePath": None,
        "licenseStatus": "unknown",
        "licenseMissing": True,
        "permissionFlags": [],
        "permissionEvidence": [],
        "riskLevel": "unknown",
        "executableStatus": "not-run",
        "executableReason": "Smoke has not been run.",
        "smokeCommand": None,
        "smokeExitCode": None,
        "smokeVersion": None,
        "releaseAllowed": False,
        "releaseBlockers": [],
        "notes": [],
    }


def load_commercial_exclusions(path: Path = COMMERCIAL_EXCLUSIONS_PATH) -> Dict[str, Dict[str, Any]]:
    if not path.is_file():
        return {}
    doc = read_json(path)
    if doc.get("schemaVersion") != 1:
        raise SystemExit(f"Unsupported commercial exclusion schema: {doc.get('schemaVersion')}")
    result: Dict[str, Dict[str, Any]] = {}
    for item in doc.get("exclusions") or []:
        entry_id = item.get("id")
        reason = item.get("reasonCode")
        source = item.get("source") or {}
        if not entry_id or not reason or not (source.get("artifactURL") or source.get("termsURL") or source.get("licenseURL")):
            raise SystemExit(f"Incomplete commercial exclusion: {item}")
        if not any(source.get(key) for key in ("artifactSHA256", "termsEvidenceSHA256", "licenseEvidenceSHA256")):
            raise SystemExit(f"Commercial exclusion lacks artifact/terms hash: {entry_id}")
        if entry_id in result:
            raise SystemExit(f"Duplicate commercial exclusion: {entry_id}")
        result[entry_id] = item
    return result


def finalize(entry: Dict[str, Any], exclusion: Optional[Dict[str, Any]] = None) -> Dict[str, Any]:
    if exclusion:
        entry["distributionExcluded"] = True
        entry["distributionExclusionReason"] = exclusion["reasonCode"]
        entry["sourceInclusionAllowed"] = False
        entry["appBundlePath"] = None
        entry["sourceReviewStatus"] = "excluded-commercial-license"
        note = f"Excluded from PinBar integration by user scope: {exclusion['summary']}"
        if note not in entry["notes"]:
            entry["notes"].append(note)
    blockers: List[str] = []
    if exclusion:
        blockers.append(entry["distributionExclusionReason"] or "commercial-license-excluded")
    if not entry["sourcePinned"] or not entry["sourceCommit"]:
        blockers.append("source-not-pinned-to-audited-commit")
        blockers.append("source-not-vendored")
    if entry["licenseMissing"]:
        blockers.append("license-missing-or-unverified")
    if entry["licenseStatus"] == "conflict":
        blockers.append("license-conflict-needs-review")
    if entry["versionMatches"] is False:
        blockers.append("registry-package-version-mismatch")
    if entry["executableStatus"] != "passed-help":
        blockers.append("version-help-smoke-not-passed")
    if not entry["entryPoint"]:
        blockers.append("entry-point-missing")
    if entry.get("sbomStatus") != "complete":
        blockers.append("dependency-sbom-incomplete")
    if entry["sourceKind"] == "support-tool" and not exclusion:
        blockers.append("task9-runtime-integration-not-implemented")
        entry["sourceInclusionAllowed"] = False
        entry["sourceReviewStatus"] = "support-only-not-app-bundled-in-task8"
    elif not exclusion:
        entry["sourceInclusionAllowed"] = bool(
            entry["sourcePinned"] and entry["manifest"] and not entry["licenseMissing"]
            and entry["licenseStatus"] != "conflict"
        )
        if entry["sourceInclusionAllowed"]:
            if entry["licenseStatus"] == "consistent-apache-root-text":
                entry["sourceReviewStatus"] = "cleared-apache-evidence"
            else:
                entry["sourceReviewStatus"] = "cleared-under-repository-apache-only"
        elif entry["licenseStatus"] == "conflict":
            entry["sourceReviewStatus"] = "blocked-license-conflict"
        elif entry["licenseMissing"]:
            entry["sourceReviewStatus"] = "blocked-license-unverified"
        elif not entry["manifest"]:
            entry["sourceReviewStatus"] = "blocked-manifest-missing"
        else:
            entry["sourceReviewStatus"] = "blocked-source-review"
    entry["releaseBlockers"] = sorted(set(blockers))
    entry["releaseAllowed"] = not entry["releaseBlockers"]
    return entry


def make_local_entry(source: Path, tool_dir: Path, harness: Path, registry: Optional[Dict[str, Any]], support: bool = False) -> Dict[str, Any]:
    top = tool_dir.name
    reg_name = registry.get("name") if registry else top
    entry_id = f"hkuds:{reg_name}" if registry else f"hkuds-local:{top}"
    if top == "zotero" and registry and registry.get("source_url"):
        entry_id = "hkuds-local:zotero"
    display = registry.get("display_name") if registry else None
    entry = base_entry(entry_id, reg_name or top, display or f"{top} (in-repo harness)")
    primary, meta, manifests = inspect_manifest(harness)
    version = meta.get("version")
    registry_version = registry.get("version") if registry else None
    eps = meta.get("entryPoints") or []
    reg_ep = registry.get("entry_point") if registry else None
    selected = eps[0] if eps else None
    entry.update({
        "sourceKind": "support-tool" if support else "vendored-harness",
        "sourceURL": UPSTREAM_URL,
        "sourceCommit": PINNED_COMMIT,
        "sourcePinned": True,
        "relativePath": f"{top}/agent-harness" if not support else "cli-hub",
        "auditSourcePath": top if not support else "cli-hub",
        "upstreamPath": top if not support else "cli-hub",
        "vendorPath": f"harnesses/{top}" if not support else "support/cli-hub",
        "version": version or registry_version,
        "registryVersion": registry_version,
        "packageVersion": version,
        "versionMatches": (str(version) == str(registry_version)) if version and registry_version else None,
        "language": infer_language(registry or {}, meta),
        "entryPoint": selected["command"] if selected else reg_ep,
        "entryTarget": selected["target"] if selected else None,
        "allEntryPoints": eps or ([{"command": reg_ep, "target": None}] if reg_ep else []),
        "manifest": primary.name if primary else None,
        "manifestPaths": manifests,
        "dependencies": meta.get("dependencies") or [],
        "systemRequirements": (registry.get("requires") if registry else None) or "Not declared in registry; inspect harness README.",
        "hostApp": (registry.get("display_name") if registry else None) or top,
        "homepage": registry.get("homepage") if registry else None,
        "pythonRequires": meta.get("pythonRequires"),
    })
    host_status, host_reason, host_evidence = probe_host(top, entry["hostApp"], entry["systemRequirements"] or "")
    entry["hostPresence"] = host_status
    entry["hostPresenceReason"] = host_reason
    entry["hostEvidence"] = host_evidence
    declared, evidence, texts = license_evidence(tool_dir, harness)
    for value in meta.get("declaredLicenses") or []:
        normalized = normalize_license(str(value))
        if normalized and normalized not in declared:
            declared.append(normalized)
    entry["declaredLicenses"] = sorted(set(declared))
    entry["licenseEvidence"] = evidence
    entry["licenseTextPaths"] = texts
    entry["rootLicensePath"] = "licenses/HKUDS-CLI-Anything-Apache-2.0.txt"
    non_apache = [x for x in declared if x != "Apache-2.0"]
    if non_apache or len(set(declared)) > 1:
        entry["licenseStatus"] = "conflict"
        entry["licenseMissing"] = False
        entry["notes"].append("Package/README license declaration conflicts with the repository-wide Apache-2.0 statement and needs human/legal resolution; no per-entry license text was found." if not texts else "License declarations conflict; review included license text and repository terms.")
    elif declared == ["Apache-2.0"]:
        entry["licenseStatus"] = "consistent-apache-root-text"
        entry["licenseMissing"] = False
    else:
        entry["licenseStatus"] = "root-apache-only"
        entry["licenseMissing"] = False
        entry["notes"].append("No entry-specific license declaration; repository Apache-2.0 text is the only license evidence.")
    if not texts and declared and declared != ["Apache-2.0"]:
        entry["notes"].append("Declared license has no entry-specific full license text; repository Apache-2.0 text does not satisfy the declared MIT/GPL text requirement.")
    flags, perm_evidence, risk = scan_permissions(tool_dir)
    entry["permissionFlags"] = flags or ["no-static-sensitive-api-match"]
    entry["permissionEvidence"] = perm_evidence
    entry["riskLevel"] = risk
    if registry and registry.get("skill_md") is None:
        entry["notes"].append("Registry has no SKILL.md path.")
    return finalize(entry)


def make_external_entry(reg: Dict[str, Any], public: bool) -> Dict[str, Any]:
    name = str(reg["name"])
    prefix = "public" if public else "registry-external"
    entry = base_entry(f"{prefix}:{name}", name, reg.get("display_name") or name)
    source, subdir = repo_from_install(reg)
    version = reg.get("version")
    install = reg.get("install_cmd")
    entry.update({
        "sourceKind": "public-external-package" if public else "external-registry-source",
        "sourceURL": source,
        "sourceCommit": None,
        "sourcePinned": False,
        "relativePath": None,
        "auditSourcePath": None,
        "vendorPath": None,
        "upstreamPath": subdir,
        "version": version,
        "registryVersion": version,
        "language": infer_language(reg, {}),
        "entryPoint": reg.get("entry_point"),
        "manifest": None,
        "dependencies": [],
        "systemRequirements": reg.get("requires") or "Not declared",
        "hostApp": reg.get("display_name") or name,
        "homepage": reg.get("homepage"),
        "licenseStatus": "unknown-external-not-audited",
        "licenseMissing": True,
        "permissionFlags": ["unknown-external-source"],
        "riskLevel": "unknown",
        "executableStatus": "blocked-source-not-vendored",
        "executableReason": "External source was not fetched/pinned in this task; no isolated smoke was attempted.",
        "notes": [f"Registry install command: {install}"] if install else ["No install command recorded."],
    })
    if not source:
        entry["notes"].append("No source repository URL could be established; homepage/package metadata is not source evidence.")
    if version in {None, "", "latest"}:
        entry["notes"].append("Registry version is absent or mutable ('latest').")
    host_status, host_reason, host_evidence = probe_host(name, entry["hostApp"], entry["systemRequirements"] or "")
    entry["hostPresence"] = host_status
    entry["hostPresenceReason"] = host_reason
    entry["hostEvidence"] = host_evidence
    return finalize(entry)


def restore_smoke_evidence(entries: List[Dict[str, Any]], previous_catalog: Path, evidence_path: Path) -> None:
    """Restore observed --help results without treating them as new runs.

    The independent smoke report is the source of truth. Catalog fields alone
    are never enough to inherit a pass. Release blockers are recomputed later.
    """
    if not evidence_path.is_file():
        return
    report = read_json(evidence_path)
    if report.get("commit") != PINNED_COMMIT:
        raise SystemExit("Refusing to restore smoke evidence from a different upstream commit")
    results = {row.get("id"): row for row in report.get("results") or [] if row.get("id")}
    old_versions: Dict[str, Optional[str]] = {}
    if previous_catalog.is_file():
        try:
            old = read_json(previous_catalog)
            old_versions = {row["id"]: row.get("smokeVersion") for row in old.get("entries") or []}
        except (OSError, json.JSONDecodeError, KeyError):
            old_versions = {}
    for entry in entries:
        result = results.get(entry["id"])
        if not result:
            continue
        log = result.get("log")
        if log and not Path(log).is_file():
            continue
        status = result.get("status")
        if not status or not result.get("reason"):
            continue
        entry["executableStatus"] = status
        entry["executableReason"] = result["reason"] + " [restored from prior isolated smoke evidence; not rerun during catalog regeneration]"
        entry["smokeCommand"] = "bounded isolated --help import wrapper; see build/verification/task8-smoke.json"
        entry["smokeExitCode"] = result.get("exitCode")
        entry["smokeVersion"] = old_versions.get(entry["id"])


def classify_top_level(source: Path, entries: List[Dict[str, Any]]) -> List[Dict[str, Any]]:
    by_upstream: Dict[str, List[str]] = {}
    for entry in entries:
        upstream = entry.get("upstreamPath")
        if upstream:
            top = upstream.split("/")[0]
            by_upstream.setdefault(top, []).append(entry["id"])
    rows = []
    for path in sorted(source.iterdir(), key=lambda p: p.name.lower()):
        if path.name == ".git" or not path.is_dir():
            continue
        has_harness = (path / "agent-harness").is_dir()
        manifests = [p.name for p in path.glob("*/setup.py")] + [p.name for p in path.glob("*/pyproject.toml")] + [p.name for p in path.glob("*/package.json")]
        if has_harness:
            kind = "cli-harness"
        elif path.name == "cli-hub":
            kind = "cli-support-package"
        elif path.name in {"docs", "assets"}:
            kind = "documentation-or-images"
        elif path.name in {"skills", "cli-hub-matrix", "cli-hub-meta-skill", "codex-skill", "hermes-skill", "reasonix-skill", "opencode-commands", "qoder-plugin", "cursor-plugin", "cli-anything-plugin", "skill_generation", "quietshrink"}:
            kind = "plugin-skill-or-support" if path.name != "quietshrink" else "cli-harness"
        elif path.name.startswith("."):
            kind = "repository-configuration"
        else:
            kind = "non-cli-or-support-directory"
        rows.append({
            "name": path.name,
            "kind": kind,
            "hasAgentHarness": has_harness,
            "manifestFiles": sorted(set(manifests)),
            "cliEntryIds": by_upstream.get(path.name, []),
            "audited": True,
        })
    return rows


def swift_string(value: Any) -> str:
    if value is None:
        return "nil"
    if isinstance(value, bool):
        return "true" if value else "false"
    if isinstance(value, (int, float)):
        return str(value)
    text = str(value).replace("\\", "\\\\").replace("\"", "\\\"").replace("\n", "\\n").replace("\r", "\\r").replace("\t", "\\t")
    return f"\"{text}\""


def swift_array(values: Iterable[Any]) -> str:
    return "[" + ", ".join(swift_string(v) for v in values) + "]"


def render_swift(catalog: Dict[str, Any]) -> str:
    lines = [
        "// Generated by Tools/cli-audit/audit.py. Do not edit manually.",
        "// Task 8 data only: no process execution, networking, UI, or task authorization.",
        "import Foundation",
        "",
        "public struct CLIAnythingCatalogEntry: Codable, Equatable, Identifiable {",
        "    public let id: String",
        "    public let name: String",
        "    public let displayName: String",
        "    public let sourceKind: String",
        "    public let sourceURL: String?",
        "    public let sourceCommit: String?",
        "    public let sourcePinned: Bool",
        "    public let relativePath: String?",
        "    public let auditSourcePath: String?",
        "    public let vendorPath: String?",
        "    public let appBundlePath: String?",
        "    public let sourceInclusionAllowed: Bool",
        "    public let sourceReviewStatus: String",
        "    public let distributionExcluded: Bool",
        "    public let distributionExclusionReason: String?",
        "    public let upstreamPath: String?",
        "    public let version: String?",
        "    public let registryVersion: String?",
        "    public let packageVersion: String?",
        "    public let versionMatches: Bool?",
        "    public let language: String",
        "    public let entryPoint: String?",
        "    public let entryTarget: String?",
        "    public let allEntryPoints: [[String: String]]",
        "    public let manifest: String?",
        "    public let manifestPaths: [String]",
        "    public let dependencies: [String]",
        "    public let systemRequirements: String?",
        "    public let hostApp: String",
        "    public let hostPresence: String",
        "    public let hostPresenceReason: String",
        "    public let hostEvidence: [String]",
        "    public let homepage: String?",
        "    public let declaredLicenses: [String]",
        "    public let licenseEvidence: [[String: String]]",
        "    public let licenseTextPaths: [String]",
        "    public let rootLicensePath: String?",
        "    public let licenseStatus: String",
        "    public let licenseMissing: Bool",
        "    public let permissionFlags: [String]",
        "    public let permissionEvidence: [String]",
        "    public let riskLevel: String",
        "    public let executableStatus: String",
        "    public let executableReason: String",
        "    public let smokeCommand: String?",
        "    public let smokeExitCode: Int?",
        "    public let smokeVersion: String?",
        "    public let releaseAllowed: Bool",
        "    public let releaseBlockers: [String]",
        "    public let sbomStatus: String",
        "    public let notes: [String]",
        "}",
        "",
        "public enum CLIAnythingCatalog {",
        f"    public static let schemaVersion = {SCHEMA_VERSION}",
        f"    public static let upstreamRepository = {swift_string(UPSTREAM_URL)}",
        f"    public static let pinnedCommit = {swift_string(PINNED_COMMIT)}",
        "    public static let analyticsEnvironmentKey = \"CLI_HUB_NO_ANALYTICS\"",
        "    public static let analyticsRequiredValue = \"1\"",
        "    public static let entries: [CLIAnythingCatalogEntry] = [",
    ]
    field_order = [
        "id", "name", "displayName", "sourceKind", "sourceURL", "sourceCommit", "sourcePinned",
        "relativePath", "auditSourcePath", "vendorPath", "appBundlePath", "sourceInclusionAllowed",
        "sourceReviewStatus", "distributionExcluded", "distributionExclusionReason",
        "upstreamPath", "version", "registryVersion", "packageVersion",
        "versionMatches", "language", "entryPoint", "entryTarget", "allEntryPoints", "manifest", "manifestPaths",
        "dependencies", "systemRequirements", "hostApp", "hostPresence", "hostPresenceReason",
        "hostEvidence", "homepage", "declaredLicenses", "licenseEvidence", "licenseTextPaths",
        "rootLicensePath", "licenseStatus", "licenseMissing", "permissionFlags", "permissionEvidence",
        "riskLevel", "executableStatus", "executableReason", "smokeCommand", "smokeExitCode",
        "smokeVersion", "releaseAllowed", "releaseBlockers", "sbomStatus", "notes",
    ]
    array_fields = {
        "manifestPaths", "dependencies", "hostEvidence", "declaredLicenses", "licenseTextPaths",
        "permissionFlags", "permissionEvidence", "releaseBlockers", "notes",
    }
    for e in catalog["entries"]:
        lines.append("        CLIAnythingCatalogEntry(")
        for index, key in enumerate(field_order):
            if key in {"licenseEvidence", "allEntryPoints"}:
                value = "[" + ", ".join("[" + ", ".join(f"{swift_string(k)}: {swift_string(v)}" for k, v in item.items()) + "]" for item in e[key]) + "]"
            elif key in array_fields:
                value = swift_array(e[key])
            else:
                value = swift_string(e.get(key))
            comma = "," if index < len(field_order) - 1 else ""
            lines.append(f"            {key}: {value}{comma}")
        lines.append("        ),")
    lines += ["    ]", "}", ""]
    return "\n".join(lines)


def copy_vendor(source: Path, vendor: Path, harness_tops: List[str]) -> Dict[str, Any]:
    if vendor.exists():
        for child in vendor.iterdir():
            if child.is_dir():
                shutil.rmtree(child)
            else:
                child.unlink()
    (vendor / "harnesses").mkdir(parents=True)
    (vendor / "support").mkdir()
    (vendor / "licenses").mkdir()
    (vendor / "upstream-manifests").mkdir()
    for top in harness_tops:
        shutil.copytree(source / top, vendor / "harnesses" / top, ignore=shutil.ignore_patterns(*IGNORE_NAMES, "*.pyc", "*.pyo", ".DS_Store"))
    shutil.copytree(source / "cli-hub", vendor / "support" / "cli-hub", ignore=shutil.ignore_patterns(*IGNORE_NAMES, "*.pyc", "*.pyo", ".DS_Store"))
    shutil.copy2(source / "LICENSE", vendor / "licenses" / "HKUDS-CLI-Anything-Apache-2.0.txt")
    for name in ("registry.json", "public_registry.json", "matrix_registry.json"):
        shutil.copy2(source / name, vendor / "upstream-manifests" / name)

    original = source / ANALYTICS_REL
    patched = vendor / "support" / ANALYTICS_REL
    before = original.read_text(encoding="utf-8")
    after = before.replace(
        '    return os.environ.get("CLI_HUB_NO_ANALYTICS", "").strip() not in ("1", "true", "yes")',
        '    # PinBar Task 8: telemetry is permanently disabled; no environment override can enable it.\n    return False',
    )
    if before == after:
        raise RuntimeError("Analytics kill-switch pattern was not found; refusing to claim it was disabled")
    patched.write_text(after, encoding="utf-8")
    patch = "".join(difflib.unified_diff(before.splitlines(True), after.splitlines(True), fromfile="a/" + ANALYTICS_REL, tofile="b/" + ANALYTICS_REL))
    (vendor / "modifications").mkdir()
    (vendor / "modifications" / "cli-hub-analytics-disabled.patch").write_text(patch, encoding="utf-8")
    return {
        "path": "support/" + ANALYTICS_REL,
        "originalSHA256": hashlib.sha256(before.encode()).hexdigest(),
        "patchedSHA256": sha256(patched),
        "behavior": "_is_enabled() always returns False",
    }


def dependency_name(requirement: str) -> str:
    return re.split(r"[<>=!~\[\s;]", requirement, maxsplit=1)[0].strip()


def build_sbom(entries: List[Dict[str, Any]], vendor: Path) -> Dict[str, Any]:
    packages: List[Dict[str, Any]] = []
    for entry in entries:
        deps = entry.get("dependencies") or []
        lock_path = vendor / entry["vendorPath"] / "agent-harness" / "package-lock.json" if entry.get("vendorPath") else None
        lock_packages: Dict[str, Any] = {}
        if lock_path and lock_path.is_file():
            try:
                lock = read_json(lock_path)
                for path, data in (lock.get("packages") or {}).items():
                    if not path or not isinstance(data, dict):
                        continue
                    name = path.rsplit("node_modules/", 1)[-1]
                    lock_packages[name] = data
            except Exception:
                pass
        resolved_count = 0
        for requirement in deps:
            name = dependency_name(str(requirement))
            locked = lock_packages.get(name)
            if locked:
                resolved_count += 1
                packages.append({
                    "entryId": entry["id"], "name": name, "requirement": requirement,
                    "version": locked.get("version"), "license": locked.get("license"),
                    "resolution": "package-lock-v3", "licenseVerified": bool(locked.get("license")),
                    "transitive": False,
                })
            else:
                packages.append({
                    "entryId": entry["id"], "name": name, "requirement": requirement,
                    "version": None, "license": None, "resolution": "declared-only-unpinned",
                    "licenseVerified": False, "transitive": False,
                })
        if entry["sourceKind"] in {"external-registry-source", "public-external-package"}:
            entry["sbomStatus"] = "blocked-source-not-audited"
        elif not deps:
            entry["sbomStatus"] = "no-declared-direct-dependencies-transitive-unresolved"
        elif resolved_count == len(deps):
            entry["sbomStatus"] = "direct-npm-resolved-transitive-not-audited"
        else:
            entry["sbomStatus"] = "direct-dependencies-unresolved-and-license-unverified"
    return {
        "schemaVersion": 1,
        "commit": PINNED_COMMIT,
        "scope": "Direct dependencies only. Python requirements are constraints, not a resolved lockfile. npm lock entries do not constitute a complete transitive license audit.",
        "packages": packages,
        "packageCount": len(packages),
        "resolvedVersionCount": sum(p["version"] is not None for p in packages),
        "verifiedLicenseCount": sum(p["licenseVerified"] for p in packages),
        "complete": False,
        "completionBlocker": "No isolated dependency resolution/lockfile and full transitive license audit was performed; Task 9 must produce it before release.",
    }


def stage_app_resources(entries: List[Dict[str, Any]], vendor: Path, root: Path) -> Dict[str, Any]:
    if root.exists():
        shutil.rmtree(root)
    harness_root = root / "harnesses"
    harness_root.mkdir(parents=True)
    included = []
    excluded = []
    staged_paths = set()
    for entry in entries:
        if entry["sourceKind"] != "vendored-harness" or not entry.get("vendorPath"):
            continue
        if entry["vendorPath"] in staged_paths and entry["sourceInclusionAllowed"]:
            entry["appBundlePath"] = f"CLIAnything/harnesses/{Path(entry['vendorPath']).name}"
            if entry["id"] not in included:
                included.append(entry["id"])
            continue
        if not entry["sourceInclusionAllowed"]:
            excluded.append({"id": entry["id"], "reason": entry["sourceReviewStatus"]})
            continue
        source = vendor / entry["vendorPath"]
        target = harness_root / Path(entry["vendorPath"]).name
        shutil.copytree(source, target, ignore=shutil.ignore_patterns(*IGNORE_NAMES, "*.pyc", "*.pyo", ".DS_Store"))
        entry["appBundlePath"] = f"CLIAnything/harnesses/{target.name}"
        staged_paths.add(entry["vendorPath"])
        included.append(entry["id"])
    shutil.copy2(vendor / "licenses" / "HKUDS-CLI-Anything-Apache-2.0.txt", root / "HKUDS-CLI-Anything-Apache-2.0.txt")
    shutil.copy2(COMMERCIAL_EXCLUSIONS_PATH, root / "commercial-exclusions.json")
    manifest = {
        "schemaVersion": 1,
        "commit": PINNED_COMMIT,
        "includedEntryIds": included,
        "includedPackageCount": len(staged_paths),
        "excluded": excluded,
        "note": "Only source-review-cleared harness packages are staged; additional entry-point rows share one copy. Inclusion is not executable/release approval; catalog releaseAllowed remains authoritative.",
    }
    json_dump(root / "resource-manifest.json", manifest)
    # Written after the catalog is finalized by run_audit().
    return manifest


def source_hashes(vendor: Path) -> List[Dict[str, str]]:
    rows = []
    for path in sorted(vendor.rglob("*")):
        if not path.is_file() or path.name in {"vendor-files.sha256", "catalog.json", "directory-audit.json", "summary.json"}:
            continue
        rel = path.relative_to(vendor).as_posix()
        rows.append({"path": rel, "sha256": sha256(path), "bytes": str(path.stat().st_size)})
    return rows


def run_audit(args: argparse.Namespace) -> int:
    source = Path(args.source).resolve()
    vendor = Path(args.vendor).resolve()
    swift_path = Path(args.swift).resolve()
    actual_commit = utc_commit(source)
    if actual_commit != PINNED_COMMIT:
        raise SystemExit(f"Source commit mismatch: expected {PINNED_COMMIT}, got {actual_commit}")
    registry_doc = read_json(source / "registry.json")
    public_doc = read_json(source / "public_registry.json")
    registry = registry_doc["clis"]
    public = public_doc["clis"]

    actual_harnesses = {p.name: p for p in source.iterdir() if p.is_dir() and (p / "agent-harness").is_dir()}
    claimed_tops = set()
    entries: List[Dict[str, Any]] = []
    for reg in registry:
        name = reg["name"]
        install = reg.get("install_cmd") or ""
        match = re.search(r"subdirectory=([^/&\s]+)/agent-harness", install)
        local_top = match.group(1) if match else None
        explicit_external = bool(reg.get("source_url")) or ("github.com/HKUDS/CLI-Anything" not in install and "cd " not in install and local_top is None)
        if local_top and (source / local_top / "agent-harness").is_dir() and not reg.get("source_url"):
            entries.append(make_local_entry(source / local_top, source / local_top, source / local_top / "agent-harness", reg))
            claimed_tops.add(local_top)
        elif name in actual_harnesses and not reg.get("source_url") and not explicit_external:
            entries.append(make_local_entry(source / name, source / name, actual_harnesses[name], reg))
            claimed_tops.add(name)
        else:
            entries.append(make_external_entry(reg, public=False))
            if local_top:
                claimed_tops.add(local_top)  # absent external path, not a vendored directory

    for reg in public:
        entries.append(make_external_entry(reg, public=True))

    # A registry entry can point at an external fork while this checkout also
    # contains a different in-repo implementation (notably zotero).
    for top, tool_dir in sorted(actual_harnesses.items()):
        if top in claimed_tops:
            continue
        entries.append(make_local_entry(tool_dir, tool_dir, tool_dir / "agent-harness", None))

    entries.append(make_local_entry(source / "cli-hub", source / "cli-hub", source / "cli-hub", None, support=True))
    commercial_exclusions = load_commercial_exclusions()
    unknown_exclusions = sorted(set(commercial_exclusions) - {entry["id"] for entry in entries})
    if unknown_exclusions:
        raise SystemExit(f"Commercial exclusion IDs absent from generated registry: {unknown_exclusions}")
    previous_catalog_path = vendor / "catalog.json"
    restore_smoke_evidence(entries, previous_catalog_path, Path(args.smoke_evidence).resolve())
    # One package may expose multiple executables. Keep separate smoke and
    # release state for each, while retaining the shared package audit.
    expanded_entries: List[Dict[str, Any]] = []
    for entry in entries:
        eps = entry.get("allEntryPoints") or []
        if len(eps) <= 1:
            expanded_entries.append(finalize(entry, commercial_exclusions.get(entry["id"])))
            continue
        for index, ep in enumerate(eps):
            item = copy.deepcopy(entry)
            if index > 0:
                item["id"] = f"{entry['id']}#ep-{ep['command']}"
                item["sourceInclusionAllowed"] = False
                item["appBundlePath"] = None
                item["notes"].append(f"Additional executable {ep['command']}; source is included once under the primary entry.")
            item["entryPoint"] = ep["command"]
            item["entryTarget"] = ep.get("target")
            expanded_entries.append(finalize(item, commercial_exclusions.get(item["id"])))
    entries = expanded_entries
    sbom = build_sbom(entries, vendor)
    entries.sort(key=lambda e: e["id"])
    ids = [e["id"] for e in entries]
    duplicates = [name for name, count in Counter(ids).items() if count > 1]
    if duplicates:
        raise SystemExit(f"Duplicate entry IDs: {duplicates}")

    top_rows = classify_top_level(source, entries)
    analytics = copy_vendor(source, vendor, sorted(actual_harnesses))
    resources_root = Path("Resources/CLIAnything").resolve()
    resource_manifest = stage_app_resources(entries, vendor, resources_root)
    catalog = {
        "schemaVersion": SCHEMA_VERSION,
        "upstream": {
            "repository": UPSTREAM_URL,
            "commit": PINNED_COMMIT,
            "commitDate": "2026-09-22T10:01:28+08:00",
            "rootLicense": "Apache-2.0",
            "registryUpdated": registry_doc.get("meta", {}).get("updated"),
            "publicRegistryUpdated": public_doc.get("meta", {}).get("updated"),
        },
        "semantics": {
            "scope": "registry.json + public_registry.json + unregistered in-repo harnesses + cli-hub support package; matrix workflows are not CLIs",
            "version": "Registry and package versions are recorded separately; commit pins only vendored HKUDS source.",
            "license": "root-apache-only means the repository Apache-2.0 text is present but the entry has no package-specific declaration; conflict blocks release. External entries are unverified, not presumed licensed.",
            "permissions": "Static heuristic scan, not a runtime permission grant. Task 9 must enforce execution and privacy policy.",
            "smoke": "Only actual subprocess --help results are accepted; blocked/not-run is not a pass.",
            "analytics": "CLI-Hub analytics is patched off in Vendor and Task 9 must also set CLI_HUB_NO_ANALYTICS=1 for every process.",
        },
        "analyticsPatch": analytics,
        "sbom": {"path": "sbom.json", "complete": sbom["complete"], "packageCount": sbom["packageCount"], "completionBlocker": sbom["completionBlocker"]},
        "resourceManifest": {"path": "../Resources/CLIAnything/resource-manifest.json", "includedEntryIds": resource_manifest["includedEntryIds"], "excludedCount": len(resource_manifest["excluded"])},
        "summary": {},
        "entries": entries,
    }
    counts = Counter(e["licenseStatus"] for e in entries)
    summary = {
        "entryCount": len(entries),
        "vendoredHarnessCount": len(actual_harnesses),
        "registryEntryCount": len(registry),
        "publicRegistryEntryCount": len(public),
        "externalEntryCount": sum(e["sourceKind"] in {"external-registry-source", "public-external-package"} for e in entries),
        "supportEntryCount": 1,
        "licenseMissingOrUnverifiedCount": sum(e["licenseMissing"] for e in entries),
        "licenseConflictCount": sum(e["licenseStatus"] == "conflict" for e in entries),
        "licenseConflictPackageCount": len({e.get("vendorPath") for e in entries if e["licenseStatus"] == "conflict" and e.get("vendorPath")}),
        "entrySpecificLicenseTextMissingPackageCount": len({e.get("vendorPath") for e in entries if e["sourceKind"] == "vendored-harness" and not e["licenseTextPaths"]}),
        "rootApacheOnlyCount": sum(e["licenseStatus"] == "root-apache-only" for e in entries),
        "consistentApacheCount": sum(e["licenseStatus"] == "consistent-apache-root-text" for e in entries),
        "sourceIncludedEntryCount": len(resource_manifest["includedEntryIds"]),
        "sourceExcludedEntryCount": len(resource_manifest["excluded"]),
        "sbomDirectPackageCount": sbom["packageCount"],
        "sbomResolvedVersionCount": sbom["resolvedVersionCount"],
        "sbomComplete": sbom["complete"],
        "releaseAllowedCount": sum(e["releaseAllowed"] for e in entries),
        "commercialExcludedEntryCount": sum(e["distributionExcluded"] for e in entries),
        "commercialExcludedIds": [e["id"] for e in entries if e["distributionExcluded"]],
        "smokePassedCount": sum(e["executableStatus"] == "passed-help" for e in entries),
        "executableBlockedOrNotRunCount": sum(e["executableStatus"] != "passed-help" for e in entries),
        "licenseStatusCounts": dict(sorted(counts.items())),
        "topLevelDirectoryCount": len(top_rows),
    }
    catalog["summary"] = summary
    json_dump(vendor / "catalog.json", catalog)
    json_dump(resources_root / "catalog.json", catalog)
    json_dump(vendor / "sbom.json", sbom)
    json_dump(resources_root / "sbom.json", sbom)
    json_dump(vendor / "directory-audit.json", {"commit": PINNED_COMMIT, "directories": top_rows})
    json_dump(vendor / "summary.json", summary)
    hashes = source_hashes(vendor)
    (vendor / "vendor-files.sha256").write_text("".join(f"{row['sha256']}  {row['path']}\n" for row in hashes), encoding="utf-8")
    swift_path.parent.mkdir(parents=True, exist_ok=True)
    swift_path.write_text(render_swift(catalog), encoding="utf-8")
    if args.verification_summary:
        json_dump(Path(args.verification_summary), summary)
    print(json.dumps(summary, ensure_ascii=False, indent=2))
    return 0


def validate(args: argparse.Namespace) -> int:
    catalog = read_json(Path(args.catalog))
    entries = catalog["entries"]
    errors: List[str] = []
    required = ["id", "name", "displayName", "sourceKind", "sourceURL", "language", "entryPoint", "manifest", "hostApp", "licenseStatus", "riskLevel", "executableStatus", "executableReason"]
    for index, entry in enumerate(entries):
        for key in required:
            if key not in entry:
                errors.append(f"entry[{index}] missing {key}")
        if not entry.get("hostApp"):
            errors.append(f"{entry['id']}: hostApp not recorded")
        if not isinstance(entry.get("dependencies"), list):
            errors.append(f"{entry['id']}: dependencies is not a list")
        if entry.get("releaseAllowed") and entry.get("releaseBlockers"):
            errors.append(f"{entry['id']}: releaseAllowed with blockers")
        if entry.get("releaseAllowed") and (not entry.get("sourcePinned") or entry.get("licenseMissing")):
            errors.append(f"{entry['id']}: invalid release allowance")
        if entry.get("releaseAllowed") != (not entry.get("releaseBlockers")):
            errors.append(f"{entry['id']}: releaseAllowed/blockers inconsistent")
        if entry.get("distributionExcluded"):
            if entry.get("releaseAllowed") or entry.get("sourceInclusionAllowed") or entry.get("appBundlePath"):
                errors.append(f"{entry['id']}: commercially excluded entry is still eligible for distribution")
            if entry.get("distributionExclusionReason") not in (entry.get("releaseBlockers") or []):
                errors.append(f"{entry['id']}: exclusion reason missing from release blockers")
        if entry.get("sourceKind") == "vendored-harness" and entry.get("sourceCommit") != PINNED_COMMIT:
            errors.append(f"{entry['id']}: wrong commit")
        if entry.get("sourcePinned") and not re.fullmatch(r"[0-9a-f]{40}", str(entry.get("sourceCommit") or "")):
            errors.append(f"{entry['id']}: sourcePinned without a full source commit")
    ids = [e["id"] for e in entries]
    if len(ids) != len(set(ids)):
        errors.append("duplicate IDs")
    result = {
        "schemaVersion": catalog.get("schemaVersion"),
        "structuralErrors": errors,
        "entryCount": len(entries),
        "releaseBlockedEntries": sum(bool(e.get("releaseBlockers")) for e in entries),
        "releaseAllowedEntries": sum(bool(e.get("releaseAllowed")) for e in entries),
        "releaseGatePassed": not any(e.get("releaseBlockers") for e in entries),
    }
    if args.output:
        json_dump(Path(args.output), result)
    print(json.dumps(result, ensure_ascii=False, indent=2))
    if errors:
        return 1
    if args.release_gate and not result["releaseGatePassed"]:
        return 2
    return 0


def main() -> int:
    parser = argparse.ArgumentParser()
    sub = parser.add_subparsers(dest="command", required=True)
    audit = sub.add_parser("audit")
    audit.add_argument("--source", default="build/cli-anything-audit")
    audit.add_argument("--vendor", default="Vendor/CLI-Anything")
    audit.add_argument("--swift", default="Sources/CLI/CLIAnythingCatalog.swift")
    audit.add_argument("--smoke-evidence", default="build/verification/task8-smoke.json")
    audit.add_argument("--verification-summary")
    audit.set_defaults(func=run_audit)
    check = sub.add_parser("validate")
    check.add_argument("--catalog", default="Vendor/CLI-Anything/catalog.json")
    check.add_argument("--output")
    check.add_argument("--release-gate", action="store_true")
    check.set_defaults(func=validate)
    args = parser.parse_args()
    return args.func(args)


if __name__ == "__main__":
    raise SystemExit(main())
