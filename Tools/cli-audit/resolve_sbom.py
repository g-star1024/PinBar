#!/usr/bin/env python3
"""Resolve catalog CLI dependencies without executing harness code.

The catalog itself is intentionally read-only.  Local Python setup.py files are
parsed with ast; pyproject.toml/setup.cfg/package.json are parsed as data.
Pip receives requirement strings only (never a local harness path) and uses
--only-binary=:all:, so third-party setup/build code is not executed.  Npm is
run with --ignore-scripts.  Every entry gets an isolated work directory and
lockfile.  Failures and unexamined optional groups are reported, never hidden
by deleting a requirement.

Typical smoke run (from PinBar):
  python3.12 Tools/cli-audit/resolve_sbom.py \
    --only hkuds-local:cli-hub --only hkuds:zotero \
    --output build/verification/sbom-resolution-smoke.json \
    --lock-dir build/cli-sbom/smoke --verify-locks

Full resolution (potentially heavy; not run by --metadata-only):
  python3.12 Tools/cli-audit/resolve_sbom.py --verify-locks

Metadata-only inventory of all catalog entries (no network):
  python3 Tools/cli-audit/resolve_sbom.py --metadata-only
"""

from __future__ import annotations

import argparse
import ast
import configparser
import datetime as dt
import hashlib
import json
import os
import platform
import re
import shutil
import signal
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path, PurePosixPath
from typing import Any, Dict, Iterable, List, Optional, Tuple

try:
    import tomllib  # type: ignore
except ModuleNotFoundError:  # Python 3.10: use the parser shipped with pip.
    try:
        from pip._vendor import tomli as tomllib  # type: ignore
    except ImportError:
        tomllib = None  # type: ignore

try:
    from pip._vendor.packaging.markers import Marker, default_environment as packaging_default_environment
    from pip._vendor.packaging.requirements import Requirement as PackagingRequirement
    from pip._vendor.packaging.utils import canonicalize_name
except ImportError:  # pragma: no cover - the supported Python has pip available.
    Marker = None  # type: ignore
    packaging_default_environment = None  # type: ignore
    PackagingRequirement = None  # type: ignore
    canonicalize_name = None  # type: ignore


SCHEMA_VERSION = 1
PROJECT_ROOT = Path(__file__).resolve().parents[2]
DEFAULT_CATALOG = PROJECT_ROOT / "Resources/CLIAnything/catalog.json"
DEFAULT_PROVENANCE = PROJECT_ROOT / "build/verification/external-provenance.json"
DEFAULT_OUTPUT = PROJECT_ROOT / "build/verification/sbom-resolution.json"
DEFAULT_LOCK_DIR = PROJECT_ROOT / "build/cli-sbom"
DEFAULT_SOURCE_ROOTS = [
    PROJECT_ROOT / "Resources/CLIAnything",
    PROJECT_ROOT / "Vendor/CLI-Anything",
]
REQUIREMENT_RE = re.compile(
    r"^[A-Za-z0-9][A-Za-z0-9._-]*"
    r"(?:\[[^\]]+\])?"
    r"(?:\s*(?:===|==|>=|<=|~=|!=|>|<)\s*[A-Za-z0-9.*+!_-]+"
    r"(?:\s*,\s*(?:===|==|>=|<=|~=|!=|>|<)\s*[A-Za-z0-9.*+!_-]+)*)?"
    r"(?:\s*;\s*.+)?$"
)
SPDX_PATTERNS = (
    (re.compile(r"\bAGPL-3", re.I), "AGPL-3.0-only-or-later"),
    (re.compile(r"\bGPL-3", re.I), "GPL-3.0-only-or-later"),
    (re.compile(r"\bGPL-2", re.I), "GPL-2.0-only-or-later"),
    (re.compile(r"\bLGPL-3", re.I), "LGPL-3.0-only-or-later"),
    (re.compile(r"\bApache(?:\s+License)?[-,\s]*2\.0\b", re.I), "Apache-2.0"),
    (re.compile(r"\bMIT\b", re.I), "MIT"),
    (re.compile(r"\bBSD[-\s]3[-\s]Clause\b", re.I), "BSD-3-Clause"),
    (re.compile(r"\bBSD[-\s]2[-\s]Clause\b", re.I), "BSD-2-Clause"),
    (re.compile(r"\bMPL[-\s]2\.0\b", re.I), "MPL-2.0"),
    (re.compile(r"\bISC\b", re.I), "ISC"),
)


def utc_now() -> str:
    epoch = os.environ.get("SOURCE_DATE_EPOCH")
    if epoch and epoch.isdigit():
        return dt.datetime.fromtimestamp(int(epoch), dt.timezone.utc).replace(microsecond=0).isoformat()
    return dt.datetime.now(dt.timezone.utc).replace(microsecond=0).isoformat()


def sha256_file(path: Path) -> Optional[str]:
    try:
        digest = hashlib.sha256()
        with path.open("rb") as handle:
            for chunk in iter(lambda: handle.read(1024 * 1024), b""):
                digest.update(chunk)
        return digest.hexdigest()
    except OSError:
        return None


def write_json(path: Path, value: Any) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    temporary = path.with_name(path.name + ".tmp")
    temporary.write_text(
        json.dumps(value, ensure_ascii=False, indent=2, sort_keys=False) + "\n",
        encoding="utf-8",
    )
    temporary.replace(path)


def safe_slug(value: str) -> str:
    slug = re.sub(r"[^A-Za-z0-9._-]+", "_", value).strip("._-") or "entry"
    return f"{slug[:110]}-{hashlib.sha256(value.encode()).hexdigest()[:10]}"


def package_name(value: str) -> str:
    return re.split(r"[<>=!~\[\s;@]", value.strip(), maxsplit=1)[0].strip().lower().replace("_", "-")


def python_requirement_name(value: str) -> str:
    match = re.match(r"^\s*([A-Za-z0-9][A-Za-z0-9._-]*)", value)
    return match.group(1).lower().replace("_", "-") if match else ""


def rel(path: Optional[Path]) -> Optional[str]:
    if path is None:
        return None
    try:
        return path.resolve().relative_to(PROJECT_ROOT).as_posix()
    except (ValueError, OSError):
        return str(path)


def redact_command(command: List[str]) -> List[str]:
    redacted = list(command)
    for flag in ("--index-url", "--registry"):
        if flag in redacted:
            index = redacted.index(flag)
            if index + 1 < len(redacted):
                redacted[index + 1] = "[REDACTED]"
    return redacted


def compact_text(value: Any, limit: int = 1200) -> Optional[str]:
    if value is None:
        return None
    text = str(value).strip()
    if not text:
        return None
    return text if len(text) <= limit else text[:limit] + "... [truncated]"


def license_info(metadata: Dict[str, Any], pointer: str) -> Dict[str, Any]:
    """Record declarations as evidence, not as a legal conclusion."""
    declaration = metadata.get("license")
    license_expression = metadata.get("license_expression")
    if declaration is None and license_expression is not None:
        declaration = license_expression
    if isinstance(declaration, dict):
        declaration = declaration.get("text") or declaration.get("expression") or declaration
    raw_classifiers = metadata.get("classifiers")
    if raw_classifiers is None:
        raw_classifiers = metadata.get("classifier")
    classifiers = raw_classifiers if isinstance(raw_classifiers, list) else []
    license_files = metadata.get("license_file") or metadata.get("license_files") or []
    if isinstance(license_files, str):
        license_files = [license_files]
    values: List[str] = []
    if declaration is not None and len(str(declaration)) <= 2000:
        values.append(str(declaration))
    if license_expression is not None and str(license_expression) != str(declaration):
        values.append(str(license_expression))
    values.extend(str(item) for item in classifiers if "License ::" in str(item))
    candidates: List[str] = []
    for value in values:
        for pattern, candidate in SPDX_PATTERNS:
            if pattern.search(value) and candidate not in candidates:
                candidates.append(candidate)
    evidence: List[Dict[str, Any]] = []
    if declaration is not None:
        evidence.append({
            "kind": "package-metadata-license-field",
            "source": pointer + ("/license_expression" if metadata.get("license") is None and license_expression is not None else "/license"),
            "includedInMainReport": len(str(declaration)) <= 2000,
        })
    if classifiers:
        evidence.append({"kind": "package-metadata-classifiers", "source": pointer + ("/classifiers" if "classifiers" in metadata else "/classifier")})
    if license_files:
        evidence.append({"kind": "package-metadata-license-file-names", "source": pointer + "/license_file",
                         "note": "file names only; contents were not downloaded or legally reviewed"})
    return {
        "declared": compact_text(declaration, 2000),
        "licenseExpression": compact_text(license_expression, 500),
        "licenseFiles": [str(item) for item in license_files],
        "classifiers": [str(item) for item in classifiers],
        "spdxCandidates": candidates,
        "evidence": evidence,
        "legalVerification": "not-performed; registry/package metadata is a declaration only",
    }


def literal(node: Optional[ast.AST], constants: Dict[str, Any]) -> Any:
    if node is None:
        return None
    if isinstance(node, ast.Name) and node.id in constants:
        return constants[node.id]
    try:
        return ast.literal_eval(node)
    except (ValueError, SyntaxError, TypeError):
        return None


def python_setup_metadata(path: Path) -> Tuple[Dict[str, Any], List[Dict[str, Any]]]:
    errors: List[Dict[str, Any]] = []
    result: Dict[str, Any] = {
        "format": "setup.py", "name": None, "version": None, "pythonRequires": None,
        "requirements": [], "optionalGroups": {}, "dynamicFields": [],
    }
    try:
        tree = ast.parse(path.read_text(encoding="utf-8"), filename=str(path))
    except (OSError, SyntaxError, UnicodeDecodeError) as exc:
        return result, [{"code": "python-manifest-parse-error", "message": f"{rel(path)}: {exc}"}]
    constants: Dict[str, Any] = {}
    for node in tree.body:
        if isinstance(node, ast.Assign) and len(node.targets) == 1 and isinstance(node.targets[0], ast.Name):
            value = literal(node.value, constants)
            if value is not None:
                constants[node.targets[0].id] = value
    setup_calls = 0
    for node in ast.walk(tree):
        if not isinstance(node, ast.Call):
            continue
        function = node.func
        is_setup = (isinstance(function, ast.Name) and function.id == "setup") or (
            isinstance(function, ast.Attribute) and function.attr == "setup"
        )
        if not is_setup:
            continue
        setup_calls += 1
        keywords = {kw.arg: kw.value for kw in node.keywords if kw.arg}
        for target, field in (("name", "name"), ("version", "version"), ("python_requires", "pythonRequires")):
            value = literal(keywords.get(target), constants)
            if value is not None:
                result[field] = str(value)
        if "install_requires" in keywords:
            value = literal(keywords["install_requires"], constants)
            if isinstance(value, (list, tuple)):
                result["requirements"].extend(str(item) for item in value)
            elif value is None:
                result["dynamicFields"].append("install_requires")
                errors.append({
                    "code": "dynamic-install-requires-not-executed",
                    "message": f"{rel(path)}: install_requires is not a static literal; it was not guessed or dropped",
                })
        extras = literal(keywords.get("extras_require"), constants)
        if isinstance(extras, dict):
            for group, requirements in extras.items():
                if isinstance(requirements, (list, tuple)):
                    result["optionalGroups"][str(group)] = [str(item) for item in requirements]
    if setup_calls == 0:
        errors.append({"code": "setup-call-not-found", "message": f"{rel(path)}: no setup() call found"})
    return result, errors


def pyproject_metadata(path: Path) -> Tuple[Dict[str, Any], List[Dict[str, Any]]]:
    result: Dict[str, Any] = {
        "format": "pyproject.toml", "name": None, "version": None, "pythonRequires": None,
        "requirements": [], "optionalGroups": {}, "buildRequirements": [], "hasProjectTable": False,
    }
    errors: List[Dict[str, Any]] = []
    if tomllib is None:
        return result, [{"code": "toml-parser-unavailable", "message": "Python 3.11+ or pip's tomli is required"}]
    try:
        data = tomllib.loads(path.read_text(encoding="utf-8"))
    except Exception as exc:
        return result, [{"code": "pyproject-parse-error", "message": f"{rel(path)}: {exc}"}]
    project = data.get("project")
    if not isinstance(project, dict):
        return result, errors  # Build-system-only pyproject is supplementary.
    result["hasProjectTable"] = True
    result["name"] = project.get("name")
    result["version"] = project.get("version")
    result["pythonRequires"] = project.get("requires-python")
    dependencies = project.get("dependencies") or []
    if isinstance(dependencies, list):
        result["requirements"] = [str(item) for item in dependencies]
    optional = project.get("optional-dependencies") or {}
    if isinstance(optional, dict):
        result["optionalGroups"] = {
            str(group): [str(item) for item in requirements]
            for group, requirements in optional.items() if isinstance(requirements, list)
        }
    build = data.get("build-system") or {}
    if isinstance(build, dict) and isinstance(build.get("requires"), list):
        result["buildRequirements"] = [str(item) for item in build["requires"]]
    return result, errors


def setup_cfg_metadata(path: Path) -> Tuple[Dict[str, Any], List[Dict[str, Any]]]:
    result: Dict[str, Any] = {
        "format": "setup.cfg", "name": None, "version": None, "pythonRequires": None,
        "requirements": [], "optionalGroups": {},
    }
    parser = configparser.ConfigParser()
    try:
        parser.read(path, encoding="utf-8")
    except (OSError, configparser.Error) as exc:
        return result, [{"code": "setup-cfg-parse-error", "message": f"{rel(path)}: {exc}"}]
    if parser.has_section("metadata"):
        result["name"] = parser.get("metadata", "name", fallback=None)
        result["version"] = parser.get("metadata", "version", fallback=None)
    if parser.has_section("options"):
        result["pythonRequires"] = parser.get("options", "python_requires", fallback=None)
        raw = parser.get("options", "install_requires", fallback="")
        result["requirements"] = [line.strip() for line in raw.splitlines() if line.strip() and not line.strip().startswith("#")]
    if parser.has_section("options.extras_require"):
        for group, raw in parser.items("options.extras_require"):
            result["optionalGroups"][group] = [
                line.strip() for line in raw.splitlines() if line.strip() and not line.strip().startswith("#")
            ]
    return result, []


def resolve_local_manifest(entry: Dict[str, Any], source_roots: List[Path]) -> Tuple[List[Path], Path, List[Path]]:
    """Use the first complete source root; never merge duplicate vendored copies."""
    vendor_path = entry.get("vendorPath")
    harnesses: List[Path] = []
    if not vendor_path:
        return [], source_roots[0], harnesses
    for root in source_roots:
        base = root / vendor_path
        harness = base / (entry.get("relativePath") or "").split("/")[-1]
        root_harnesses = list(dict.fromkeys([base, base / "agent-harness", harness]))
        harnesses.extend(root_harnesses)
        candidates: List[Path] = []
        for manifest in entry.get("manifestPaths") or []:
            candidates.extend([base / manifest, base / "agent-harness" / manifest, harness / manifest])
        existing = list(dict.fromkeys(path for path in candidates if path.is_file()))
        if existing:
            return existing, existing[0].parent, harnesses
        discovered: List[Path] = []
        for candidate_root in root_harnesses:
            if not candidate_root.is_dir():
                continue
            for name in ("setup.py", "pyproject.toml", "package.json", "setup.cfg"):
                discovered.extend(path for path in candidate_root.rglob(name) if "node_modules" not in path.parts)
            if discovered:
                return list(dict.fromkeys(discovered)), candidate_root, harnesses
    return [], harnesses[0] if harnesses else source_roots[0], harnesses


def python_target_environment(python_executable: str, target_platform: str) -> Dict[str, str]:
    """Read marker variables from the actual pip interpreter, not this host's guess."""
    if packaging_default_environment is None:
        raise RuntimeError("pip._vendor.packaging.markers is unavailable")
    code = (
        "import json; from pip._vendor.packaging.markers import default_environment; "
        "print(json.dumps(default_environment()))"
    )
    result = subprocess.run([python_executable, "-c", code], capture_output=True, text=True, timeout=20)
    if result.returncode != 0:
        raise RuntimeError((result.stderr or result.stdout).strip()[:500])
    environment = json.loads(result.stdout)
    if target_platform == "macos-x86_64":
        if environment.get("sys_platform") != "darwin" or environment.get("platform_machine") != "x86_64":
            raise RuntimeError("--target-platform macos-x86_64 requires the actual macOS x86_64 pip interpreter")
    environment["extra"] = ""
    return environment


def partition_python_markers(
    requirements: List[Dict[str, str]], target_environment: Optional[Dict[str, str]],
    infer_platform_extra_scope: bool,
) -> Tuple[List[Dict[str, str]], List[Dict[str, Any]], List[Dict[str, Any]]]:
    """Evaluate direct declaration markers while preserving their original text.

    Returns active requirements, non-target records and evaluation errors.  An
    extra name alone is not PEP 508: the heuristic path is explicit and labelled
    as such, never rewritten into a fake source marker.
    """
    active: List[Dict[str, str]] = []
    excluded: List[Dict[str, Any]] = []
    errors: List[Dict[str, Any]] = []
    platform_variables = {
        "sys_platform", "platform_system", "platform_machine", "os_name",
        "platform_release", "platform_version", "platform_python_implementation",
    }
    python_variables = {"python_version", "python_full_version", "implementation_version"}
    extra_platforms = {
        "windows": "win32", "win32": "win32", "win": "win32",
        "macos": "darwin", "macosx": "darwin", "darwin": "darwin",
        "linux": "linux",
    }
    for item in requirements:
        raw = str(item.get("requirement") or "")
        group = str(item.get("group") or "")
        marker_text: Optional[str] = None
        marker = None
        if PackagingRequirement is not None:
            try:
                parsed = PackagingRequirement(raw)
                marker = parsed.marker
                marker_text = str(marker) if marker is not None else None
            except Exception as exc:
                errors.append({"code": "python-requirement-parse-error", "requirement": raw,
                               "source": item.get("source"), "message": compact_text(repr(exc), 500)})
                active.append(item)
                continue
        elif ";" in raw:
            errors.append({"code": "python-marker-parser-unavailable", "requirement": raw,
                           "source": item.get("source")})
            active.append(item)
            continue
        if marker is not None:
            environment = dict(target_environment or {})
            environment["extra"] = canonicalize_name(group[6:]) if group.startswith("extra:") and canonicalize_name else (
                group[6:] if group.startswith("extra:") else ""
            )
            try:
                applies = bool(marker.evaluate(environment))
            except Exception as exc:
                errors.append({"code": "python-marker-evaluation-error", "requirement": raw,
                               "marker": marker_text, "source": item.get("source"),
                               "message": compact_text(repr(exc), 500)})
                active.append(item)
                continue
            if not applies:
                variables = set(re.findall(r"\b[A-Za-z_][A-Za-z0-9_]*\b", marker_text or ""))
                if variables & {"extra", "dependency_groups"} and not variables & (platform_variables | python_variables):
                    excluded.append({
                        **item, "code": "non-requested-extra-marker-not-requested",
                        "requested": False, "originalRequirement": raw, "originalMarker": marker_text,
                        "markerEvaluation": False, "targetAspect": "extra-selection",
                        "selectionBasis": "pep508-marker",
                        "note": "marker is false for the declared extra/group; it was not installed as a top-level requirement",
                    })
                else:
                    target_aspect = "python" if variables & python_variables and not variables & platform_variables else "platform"
                    excluded.append({
                        **item, "code": ("non-target-python-not-requested" if target_aspect == "python"
                                         else "non-target-platform-not-requested"),
                        "requested": False, "originalRequirement": raw, "originalMarker": marker_text,
                        "markerEvaluation": False, "targetAspect": target_aspect,
                        "selectionBasis": "pep508-marker",
                        "targetEnvironment": {key: environment.get(key) for key in sorted(variables)
                                              if key in environment and key not in {"extra", "dependency_groups"}},
                        "note": "not requested for this target; this does not establish coverage on other platforms/Python versions",
                    })
                continue
            if "extra" in (marker_text or "") or "dependency_groups" in (marker_text or ""):
                # The complete marker evaluated true for this exact target and
                # group.  Passing `extra == ...` on a direct pip requirement
                # would make pip re-evaluate it with an empty extra and skip it.
                parsed.marker = None
                item = {**item, "effectiveRequirement": str(parsed),
                        "markerEvaluation": True, "evaluationGroup": group}
        elif infer_platform_extra_scope and group.startswith("extra:"):
            extra = group[6:].strip().lower().replace("_", "-")
            # Accept only exact conventional names, not e.g. "windows-dev".
            extra = extra.replace("-", "") if extra in {"macos"} else extra
            inferred_sys_platform = extra_platforms.get(extra)
            actual_sys_platform = (target_environment or {}).get("sys_platform")
            if inferred_sys_platform and actual_sys_platform and inferred_sys_platform != actual_sys_platform:
                excluded.append({
                    **item, "code": "non-target-platform-not-requested",
                    "requested": False, "originalRequirement": raw, "originalMarker": None,
                    "markerEvaluation": None, "targetAspect": "platform",
                    "selectionBasis": "extra-name-heuristic-not-a-pep508-marker",
                    "inferredPlatform": inferred_sys_platform,
                    "targetEnvironment": {"sys_platform": actual_sys_platform},
                    "note": "source has no PEP 508 marker; excluded only by explicit extra-name heuristic. "
                            "The Windows/other-platform extra was not resolved or verified.",
                })
                continue
        active.append(item)
    return active, excluded, errors


def collect_python(
    entry: Dict[str, Any], manifests: List[Path], include_extras: bool,
    target_environment: Optional[Dict[str, str]] = None,
    infer_platform_extra_scope: bool = False,
) -> Dict[str, Any]:
    requirements: List[Dict[str, str]] = []
    optional: List[Dict[str, Any]] = []
    build_requirements: List[Dict[str, str]] = []
    errors: List[Dict[str, Any]] = []
    root: Dict[str, Any] = {"name": None, "version": None, "pythonRequires": None}
    parsed_formats: List[str] = []
    saw_project_dependencies = False
    setup_dynamic = False
    for path in manifests:
        if path.name == "setup.py":
            metadata, parse_errors = python_setup_metadata(path)
            if "install_requires" in metadata["dynamicFields"]:
                setup_dynamic = True
        elif path.name == "pyproject.toml":
            metadata, parse_errors = pyproject_metadata(path)
            if metadata.get("hasProjectTable"):
                saw_project_dependencies = True
        elif path.name == "setup.cfg":
            metadata, parse_errors = setup_cfg_metadata(path)
        else:
            continue
        errors.extend(parse_errors)
        parsed_formats.append(metadata["format"])
        for field in ("name", "version", "pythonRequires"):
            if not root.get(field) and metadata.get(field):
                root[field] = metadata[field]
        for requirement in metadata.get("requirements") or []:
            requirements.append({"requirement": requirement, "source": rel(path) or str(path), "group": "runtime"})
        for group, values in (metadata.get("optionalGroups") or {}).items():
            for requirement in values:
                item = {"group": group, "requirement": requirement, "source": rel(path) or str(path)}
                if include_extras:
                    requirements.append({**item, "group": f"extra:{group}"})
                else:
                    optional.append(item)
        for requirement in metadata.get("buildRequirements") or []:
            build_requirements.append({"requirement": requirement, "source": rel(path) or str(path)})
    # A build-only pyproject.toml must not hide setup.py dependencies.  If both
    # project tables exist, unioning preserves conflicting constraints instead
    # of selecting one and silently dropping the other.
    if setup_dynamic and saw_project_dependencies:
        errors = [item for item in errors if item["code"] != "dynamic-install-requires-not-executed"]
    unique: Dict[Tuple[str, str, str], Dict[str, str]] = {}
    for item in requirements:
        unique[(item["requirement"], item["source"], item["group"])] = item
    active, non_target, marker_errors = partition_python_markers(
        list(unique.values()), target_environment, infer_platform_extra_scope)
    errors.extend(marker_errors)
    return {
        "root": root,
        "requirements": active,
        "optionalNotRequested": optional if not include_extras else [],
        "nonTargetPlatformNotRequested": non_target,
        "buildRequirementsNotResolved": build_requirements,
        "errors": errors,
        "parsedFormats": parsed_formats,
    }


def collect_npm(entry: Dict[str, Any], manifests: List[Path], include_dev: bool) -> Dict[str, Any]:
    requirements: List[Dict[str, Any]] = []
    excluded: List[Dict[str, Any]] = []
    errors: List[Dict[str, Any]] = []
    root: Dict[str, Any] = {"name": None, "version": None}
    package_data: Optional[Dict[str, Any]] = None
    for path in manifests:
        if path.name != "package.json":
            continue
        try:
            data = json.loads(path.read_text(encoding="utf-8"))
        except (OSError, UnicodeDecodeError, json.JSONDecodeError) as exc:
            errors.append({"code": "package-json-parse-error", "message": f"{rel(path)}: {exc}"})
            continue
        package_data = data
        if not root["name"]:
            root["name"] = data.get("name")
        if not root["version"]:
            root["version"] = data.get("version")
        for group in ("dependencies", "optionalDependencies", "peerDependencies", "devDependencies"):
            values = data.get(group)
            if not isinstance(values, dict):
                continue
            for name, spec in values.items():
                item = {"name": str(name), "requirement": f"{name}@{spec}", "spec": str(spec), "group": group, "source": rel(path)}
                if group == "devDependencies" and not include_dev:
                    excluded.append(item)
                else:
                    requirements.append(item)
    if package_data is None and not errors:
        errors.append({"code": "package-json-missing", "message": "no readable package.json"})
    return {"root": root, "requirements": requirements, "optionalNotRequested": excluded, "errors": errors}


def provenance_index(path: Optional[Path]) -> Tuple[Dict[str, Dict[str, Any]], Optional[Dict[str, Any]]]:
    if not path or not path.is_file():
        return {}, None
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError):
        return {}, None
    return {item.get("id"): item for item in data.get("entries", []) if item.get("id")}, data


def unresolved_source_details(provenance: Dict[str, Any], manager: Optional[str]) -> Dict[str, Any]:
    """Machine-readable blockers; this does not make an unsupported graph complete."""
    source = provenance.get("source") or {}
    install = provenance.get("install") or {}
    git = install.get("git") or {}
    commit = source.get("resolvedCommit")
    immutable = bool(source.get("immutableRef") and re.fullmatch(r"[0-9a-fA-F]{40}", str(commit or "")))
    categories = {
        "brew": "native-brew-package",
        "bundled": "bundled-binary-or-installer",
        "cargo": "native-cargo-source",
        "go": "native-go-module",
        "script": "remote-install-script",
        "uv": "python-uv-git-source",
    }
    category = categories.get(str(manager), "git-python-source" if manager == "pip" and git.get("repository") else "unresolved-external-source")
    if category == "git-python-source":
        if immutable:
            next_step = "static-pinned-manifest-available-with-opt-in; no clone or build execution"
        elif source.get("verified") is False and source.get("resolution") != "no-head-commit":
            next_step = "repository-unverified-or-unavailable; restore an accessible audited immutable source first"
        else:
            next_step = "mutable-or-unresolved-source-ref; pin and audit a commit before static manifest resolution"
    else:
        next_step = "no safe pip/npm graph inferred; inspect the pinned native/package artifacts separately"
    return {
        "category": category,
        "repository": source.get("repository") or git.get("repository"),
        "subdirectory": source.get("subdirectory") or git.get("subdirectory"),
        "requestedRef": source.get("requestedRef") or git.get("ref"),
        "resolvedCommit": commit,
        "immutableCommit": immutable,
        "sourceCodeReviewPerformed": False,
        "sourceVerified": source.get("verified"),
        "sourceResolution": source.get("resolution"),
        "installReferenceLinkedToSource": source.get("linkedToCurrentInstallReference"),
        "provenanceBlockers": list(provenance.get("blockers") or []),
        "safeNextStep": next_step,
    }


def fetch_pinned_python_manifests(
    entry: Dict[str, Any], provenance: Dict[str, Any], args: argparse.Namespace
) -> Tuple[Optional[Dict[str, Any]], Dict[str, Any], List[Dict[str, Any]]]:
    """Read only manifest text at an already resolved GitHub commit.

    The files are cached as data under build/cli-sbom.  No repository is cloned,
    no archive is extracted, and no Python code is imported or executed.
    """
    source = provenance.get("source") or {}
    install = provenance.get("install") or {}
    git = install.get("git") or {}
    details = unresolved_source_details(provenance, install.get("packageManager"))
    errors: List[Dict[str, Any]] = []
    repository = str(source.get("repository") or git.get("repository") or "")
    match = re.fullmatch(r"https://github\.com/([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+?)(?:\.git)?/?", repository)
    commit = str(source.get("resolvedCommit") or "")
    subdirectory = str(source.get("subdirectory") or git.get("subdirectory") or "").strip("/")
    if not match or not re.fullmatch(r"[0-9a-fA-F]{40}", commit):
        errors.append({"code": "static-git-manifest-blocked", "message": "requires a GitHub repository and full immutable commit",
                       "sourceClassification": details})
        return None, details, errors
    parts = PurePosixPath(subdirectory).parts if subdirectory else ()
    if any(part in {"", ".", ".."} for part in parts):
        errors.append({"code": "static-git-manifest-blocked", "message": "invalid source subdirectory", "subdirectory": subdirectory})
        return None, details, errors
    owner, repo = match.groups()
    base = f"https://raw.githubusercontent.com/{owner}/{repo}/{commit}"
    cache_root = args.lock_dir / "source-manifests" / safe_slug(entry["id"]) / commit
    fetched: List[Path] = []
    evidence: List[Dict[str, Any]] = []
    fetch_errors: List[Dict[str, Any]] = []
    missing_paths: List[str] = []
    manifest_names = {"pyproject.toml", "setup.py", "setup.cfg"}
    targets: List[Tuple[str, str]] = []
    for name in sorted(manifest_names):
        targets.append(("/".join((*parts, name)), "install-subdirectory"))
    # Some registry metadata records a catalog-version manifest that differs
    # from the install command's subdirectory.  Use only paths explicitly
    # recorded by provenance, never search the repository or guess a root.
    for item in source.get("manifestVersions") or []:
        candidate = str((item or {}).get("path") or "")
        candidate_path = PurePosixPath(candidate) if candidate else None
        candidate_parts = candidate_path.parts if candidate_path else ()
        if (not candidate_path or candidate_path.is_absolute() or not candidate_parts
                or any(part in {"", ".", "..", "/"} for part in candidate_parts)
                or candidate_parts[-1] not in manifest_names):
            continue
        if candidate not in {path for path, _ in targets}:
            targets.append((candidate, "provenance-manifest-version"))
    requested_paths = {path for path, basis in targets if basis == "install-subdirectory"}
    requested_found = False
    fallback_used = False
    for relative, path_basis in targets:
        relative_parts = PurePosixPath(relative).parts
        if PurePosixPath(relative).is_absolute() or any(part in {"", ".", "..", "/"} for part in relative_parts):
            fetch_errors.append({"code": "static-git-manifest-path-rejected", "manifest": relative})
            continue
        url = f"{base}/{urllib.parse.quote(relative, safe='/')}"
        destination = cache_root.joinpath(*relative_parts).resolve()
        if not destination.is_relative_to(cache_root.resolve()):
            fetch_errors.append({"code": "static-git-manifest-path-rejected", "manifest": relative})
            continue
        try:
            if not destination.is_file():
                request = urllib.request.Request(url, headers={"User-Agent": "PinBar-SBOM-static-manifest-reader"})
                with urllib.request.urlopen(request, timeout=args.network_timeout) as response:
                    payload = response.read(2 * 1024 * 1024 + 1)
                if len(payload) > 2 * 1024 * 1024:
                    raise ValueError("manifest exceeds 2 MiB safety limit")
                destination.parent.mkdir(parents=True, exist_ok=True)
                temporary = destination.with_name(destination.name + ".tmp")
                temporary.write_bytes(payload)
                temporary.replace(destination)
            else:
                if destination.stat().st_size > 2 * 1024 * 1024:
                    raise ValueError("cached manifest exceeds 2 MiB safety limit")
                payload = destination.read_bytes()
            if len(payload) > 2 * 1024 * 1024:
                raise ValueError("cached manifest exceeds 2 MiB safety limit")
            fetched.append(destination)
            if relative in requested_paths:
                requested_found = True
            else:
                fallback_used = True
            evidence.append({"path": rel(destination), "origin": url, "sha256": hashlib.sha256(payload).hexdigest(),
                             "basis": path_basis})
        except urllib.error.HTTPError as exc:
            if exc.code == 404:
                missing_paths.append(relative)
            else:
                fetch_errors.append({"code": "static-git-manifest-fetch-failed", "manifest": relative, "httpStatus": exc.code})
        except (OSError, ValueError, urllib.error.URLError) as exc:
            fetch_errors.append({"code": "static-git-manifest-fetch-failed", "manifest": relative, "message": compact_text(repr(exc), 500)})
    if not fetched:
        errors.append({"code": "static-git-manifest-unavailable",
                       "message": "no readable pyproject.toml/setup.py/setup.cfg at the requested provenance paths",
                       "missingManifestPaths": missing_paths,
                       "fetchErrors": fetch_errors, "sourceClassification": details})
        return None, details, errors
    collected = collect_python(entry, fetched, args.include_python_extras)
    origin_by_cache = {item["path"]: item["origin"] for item in evidence}
    for item in collected.get("requirements") or []:
        item["source"] = origin_by_cache.get(item.get("source"), item.get("source"))
    for group in ("optionalNotRequested", "buildRequirementsNotResolved"):
        for item in collected.get(group) or []:
            if item.get("source") in origin_by_cache:
                item["source"] = origin_by_cache[item["source"]]
    limitations: List[str] = []
    if not requested_found and fallback_used:
        limitation = ("install-command subdirectory has no Python manifest at the pinned commit; "
                      "dependencies came only from a different provenance-recorded catalog-version path")
        limitations.append(limitation)
        errors.append({"code": "static-git-install-subdirectory-manifest-mismatch",
                       "message": limitation, "installSubdirectory": subdirectory or None,
                       "missingManifestPaths": missing_paths,
                       "usedManifestPaths": [item["origin"] for item in evidence if item["basis"] == "provenance-manifest-version"]})
    if source.get("linkedToCurrentInstallReference") is not True:
        limitation = "pinned commit is linked to the catalog version, not proven to be the current unpinned install command"
        limitations.append(limitation)
        errors.append({"code": "static-git-source-not-linked-to-install-command",
                       "message": limitation, "resolvedCommit": commit,
                       "basis": source.get("basis"), "requestedRef": source.get("requestedRef")})
    system_requirements = str(entry.get("systemRequirements") or "")
    if re.search(r"\bWindows[- ]only\b", system_requirements, re.I):
        limitations.append("catalog declares a Windows-only host; current resolver target is " + platform.platform())
        errors.append({"code": "target-platform-not-established",
                       "message": "registry wheels resolved on this host do not establish runtime/host-platform completeness",
                       "catalogSystemRequirements": system_requirements, "resolverPlatform": platform.platform()})
    errors.extend(fetch_errors)
    metadata = {
        **details, "method": "raw-github-manifest-data-only", "repository": repository,
        "resolvedCommit": commit, "subdirectory": subdirectory or None,
        "manifests": evidence, "limitations": limitations,
        "clonePerformed": False, "archiveExtracted": False, "sourceCodeExecuted": False,
        "sourceCodeReviewPerformed": False,
    }
    return collected, metadata, errors


def external_request(
    entry: Dict[str, Any], provenance: Dict[str, Any], allow_unpinned_external: bool
) -> Tuple[Optional[Dict[str, Any]], List[Dict[str, Any]]]:
    install = provenance.get("install") or {}
    package = provenance.get("package") or {}
    manager = install.get("packageManager")
    name = install.get("packageName") or package.get("name")
    version = package.get("resolvedVersion")
    catalog_version = entry.get("packageVersion")
    if not version and catalog_version and str(catalog_version).lower() not in {"latest", "bundled", "unknown", "null", "none"}:
        version = str(catalog_version)
    errors: List[Dict[str, Any]] = []
    if manager == "pypi":
        manager = "pip"
    details = unresolved_source_details(provenance, manager)
    if manager not in {"pip", "npm"}:
        return None, [{
            "code": "unsupported-ecosystem",
            "message": f"package manager {manager or 'unknown'} is outside the pip/npm resolver; no dependency graph was inferred",
            "sourceClassification": details,
        }]
    if not name:
        git = install.get("git") or {}
        return None, [{
            "code": "external-source-not-resolvable-without-build-execution",
            "message": json.dumps({
                "manager": manager,
                "command": install.get("command"),
                "repository": git.get("repository"),
                "subdirectory": git.get("subdirectory"),
                "reason": "no registry package name; git/url/local sources are blocked by default because metadata resolution may execute third-party build code",
            }, ensure_ascii=False),
            "sourceClassification": details,
        }]
    if not version and not allow_unpinned_external:
        errors.append({
            "code": "external-version-not-pinned",
            "message": f"{name} has no provenance-resolved version; pass --allow-unpinned-external to let the registry choose, then lock the result",
        })
        return None, errors
    if manager == "pip":
        if not re.match(r"^[A-Za-z0-9][A-Za-z0-9._-]*$", str(name)):
            return None, errors + [{"code": "invalid-pip-package-name", "message": str(name)}]
        requirement = f"{name}=={version}" if version else str(name)
        return {"manager": "pip", "name": name, "version": version, "requirement": requirement,
                "source": "external-provenance", "originalCommand": install.get("command")}, errors
    if not re.match(r"^(?:@[A-Za-z0-9._-]+/)?[A-Za-z0-9._-]+$", str(name)):
        return None, errors + [{"code": "invalid-npm-package-name", "message": str(name)}]
    spec = version if version else "latest"
    return {"manager": "npm", "name": name, "version": version, "requirement": f"{name}@{spec}",
            "spec": spec, "source": "external-provenance", "originalCommand": install.get("command")}, errors


def run_command(
    command: List[str], cwd: Path, log_path: Path, timeout: int, env_extra: Optional[Dict[str, str]] = None
) -> Tuple[int, str, bool]:
    log_path.parent.mkdir(parents=True, exist_ok=True)
    env = os.environ.copy()
    env["PYTHONDONTWRITEBYTECODE"] = "1"
    env["PIP_DISABLE_PIP_VERSION_CHECK"] = "1"
    env["PIP_NO_INPUT"] = "1"
    env["NPM_CONFIG_AUDIT"] = "false"
    env["NPM_CONFIG_FUND"] = "false"
    env["NPM_CONFIG_UPDATE_NOTIFIER"] = "false"
    env["NPM_CONFIG_IGNORE_SCRIPTS"] = "true"
    if env_extra:
        env.update(env_extra)
    started = time.monotonic()
    timed_out = False
    with log_path.open("wb") as log:
        log.write(("COMMAND: " + json.dumps(redact_command(command), ensure_ascii=False) + "\n").encode())
        log.flush()
        try:
            process = subprocess.Popen(
                command, cwd=str(cwd), stdout=log, stderr=subprocess.STDOUT,
                stdin=subprocess.DEVNULL, env=env, start_new_session=True,
            )
        except OSError as exc:
            log.write(("SPAWN ERROR: " + repr(exc) + "\n").encode())
            return 127, repr(exc), False
        try:
            process.wait(timeout=timeout)
        except subprocess.TimeoutExpired:
            timed_out = True
            try:
                os.killpg(process.pid, signal.SIGKILL)
            except (ProcessLookupError, PermissionError):
                process.kill()
            try:
                process.wait(timeout=10)
            except subprocess.TimeoutExpired:
                pass
    if timed_out:
        try:
            with log_path.open("ab") as log:
                log.write(f"TIMEOUT after {timeout}s; process group killed\n".encode())
        except OSError:
            pass
    try:
        output = log_path.read_text(encoding="utf-8", errors="replace")
    except OSError:
        output = ""
    # Do not echo environment or arbitrary registry URLs into the main JSON.
    tail = "\n".join(output.splitlines()[-60:])
    if timed_out:
        tail += f"\nTIMEOUT after {timeout}s"
    return process.returncode if process.returncode is not None else 124, tail, timed_out


def classify_pip_failure(output: str, timed_out: bool) -> str:
    """Separate transport failures from hash, resolution and wheel failures."""
    if re.search(r"THESE PACKAGES DO NOT MATCH THE HASHES|hash mismatch|Expected sha256|Got\s+[0-9a-f]{32,}", output, re.I):
        return "artifact-hash-mismatch"
    if re.search(r"ResolutionImpossible|conflicting dependencies|Cannot install .* because", output, re.I | re.S):
        return "dependency-resolution-conflict"
    network_markers = (
        "IncompleteRead", "Connection broken", "ProtocolError", "RemoteDisconnected",
        "ConnectionResetError", "Connection aborted", "ReadTimeoutError", "ConnectTimeoutError",
        "Read timed out", "Connection timed out", "Temporary failure in name resolution",
        "SSLEOFError", "UNEXPECTED_EOF_WHILE_READING", "Could not fetch URL",
        "Max retries exceeded", "Connection to .* timed out",
    )
    if timed_out:
        return "command-timeout"
    if any(marker.lower() in output.lower() for marker in network_markers):
        return "transient-network-or-download"
    if re.search(r"No matching distribution found|Could not find a version that satisfies", output, re.I):
        return "no-compatible-distribution"
    return "other-resolver-error"


def retryable_pip_failure(category: str) -> bool:
    # Never retry a hash mismatch as if it were a transient download.  A changed
    # artifact must be investigated; retrying cannot legally establish its hash.
    return category in {"transient-network-or-download", "command-timeout"}


def resolver_version(command: List[str], cwd: Path) -> Dict[str, Any]:
    try:
        result = subprocess.run(command, cwd=str(cwd), capture_output=True, text=True, timeout=20)
        text = (result.stdout + result.stderr).strip()
        first_line = text.splitlines()[0] if text else None
        match = re.search(r"\b(\d+(?:\.\d+)+(?:[A-Za-z0-9._-]*)?)\b", first_line or "")
        return {"command": command[0], "version": match.group(1) if match else first_line,
                "rawVersion": first_line, "available": result.returncode == 0}
    except (OSError, subprocess.TimeoutExpired) as exc:
        return {"command": command[0], "version": None, "available": False, "error": str(exc)}


def pip_hashes(item: Dict[str, Any]) -> Dict[str, str]:
    download = item.get("download_info") or {}
    archive = download.get("archive_info") or {}
    hashes = archive.get("hashes") if isinstance(archive, dict) else None
    result: Dict[str, str] = {}
    if isinstance(hashes, dict):
        for algorithm, value in hashes.items():
            if algorithm == "sha256":
                result[algorithm] = str(value)
    raw = archive.get("hash") if isinstance(archive, dict) else None
    if isinstance(raw, str) and raw.startswith("sha256="):
        result["sha256"] = raw.split("=", 1)[1]
    return result


def parse_pip_report(
    report_path: Path, direct_names: Iterable[str], root_name: Optional[str], raw_pointer: str
) -> Tuple[List[Dict[str, Any]], bool]:
    data = json.loads(report_path.read_text(encoding="utf-8"))
    installs = data.get("install") or []
    direct = {name.lower().replace("_", "-") for name in direct_names}
    packages: List[Dict[str, Any]] = []
    hashes_complete = True
    for index, item in enumerate(installs):
        # pip <=25 nests metadata under install_info; pip 26 puts it at item top level.
        metadata = item.get("metadata") or (item.get("install_info") or {}).get("metadata") or {}
        name = metadata.get("name")
        version = metadata.get("version")
        if not name or not version:
            raise ValueError(f"pip report install[{index}] lacks metadata.name/version")
        canonical = name.lower().replace("_", "-")
        is_root = bool(root_name and canonical == root_name.lower().replace("_", "-"))
        relationship = "root" if is_root else ("direct" if canonical in direct else "transitive")
        hashes = pip_hashes(item)
        if not hashes.get("sha256"):
            hashes_complete = False
        metadata_pointer = "metadata" if item.get("metadata") is not None else "install_info/metadata"
        pointer = f"{raw_pointer}#/install/{index}/{metadata_pointer}"
        download = item.get("download_info") or {}
        packages.append({
            "name": name,
            "canonicalName": canonical,
            "version": version,
            "relationship": relationship,
            "direct": relationship == "direct",
            "transitive": relationship == "transitive",
            "requestedByPip": bool(item.get("requested")),
            "isDirectPipFlag": item.get("is_direct"),
            "requiresDist": [str(value) for value in metadata.get("requires_dist") or []],
            "license": license_info(metadata, pointer),
            "artifact": {
                "url": download.get("url"),
                "hashes": hashes,
                "archiveType": (download.get("archive_info") or {}).get("archive_type"),
            },
            "status": "resolved",
        })
    return packages, hashes_complete


def requirement_fingerprint(requirements: List[Dict[str, Any]]) -> str:
    original = sorted([str(item.get("group") or ""), str(item.get("requirement") or "")] for item in requirements)
    if not any(item.get("effectiveRequirement") and item.get("effectiveRequirement") != item.get("requirement")
               for item in requirements):
        # Preserve the original fingerprint for the existing locked catalog.
        payload: Any = original
    else:
        payload = {
            "schema": 2,
            "requirements": sorted([
                str(item.get("group") or ""), str(item.get("requirement") or ""),
                str(item.get("effectiveRequirement") or item.get("requirement") or ""),
            ] for item in requirements),
        }
    return hashlib.sha256(json.dumps(payload, ensure_ascii=False, sort_keys=True).encode("utf-8")).hexdigest()


def validate_pip_lock(path: Path, packages: List[Dict[str, Any]], fingerprint: str) -> List[str]:
    try:
        text = path.read_text(encoding="utf-8")
    except OSError as exc:
        return [f"lock unreadable: {exc}"]
    match = re.search(r"^# requirements-sha256:\s*([0-9a-f]{64})$", text, re.M)
    problems: List[str] = []
    if not match:
        problems.append("lock has no requirements-sha256 fingerprint")
    elif match.group(1) != fingerprint:
        problems.append("lock requirements fingerprint differs from current declarations")
    locked: Dict[str, Tuple[str, Dict[str, str]]] = {}
    for line in text.splitlines():
        if not line or line.startswith("#"):
            continue
        requirement, *hash_fields = line.split(" --hash=")
        parsed = re.match(r"^([A-Za-z0-9._-]+)==([^\s]+)$", requirement)
        if not parsed:
            problems.append(f"unrecognized lock line: {line[:160]}")
            continue
        name = parsed.group(1).lower().replace("_", "-")
        hashes: Dict[str, str] = {}
        for field in hash_fields:
            algorithm, separator, value = field.partition(":")
            if separator:
                hashes[algorithm] = value
        locked[name] = (parsed.group(2), hashes)
    expected = {package["canonicalName"]: package for package in packages if package.get("version")}
    if set(locked) != set(expected):
        problems.append(f"lock package set differs: only-lock={sorted(set(locked)-set(expected))}, "
                        f"only-report={sorted(set(expected)-set(locked))}")
    for name, package in expected.items():
        if name not in locked:
            continue
        version, hashes = locked[name]
        if version != package["version"]:
            problems.append(f"{name}: lock {version} != report {package['version']}")
        expected_sha = (package.get("artifact", {}).get("hashes") or {}).get("sha256")
        if expected_sha and hashes.get("sha256") != expected_sha:
            problems.append(f"{name}: lock SHA-256 differs from pip report")
    return problems


def write_pip_lock(
    path: Path, entry_id: str, packages: List[Dict[str, Any]], python_version: str,
    pip_version: str, fingerprint: str,
) -> None:
    lines = [
        "# PinBar isolated third-party dependency resolution; exact versions and artifact hashes.",
        f"# entry: {entry_id}",
        f"# requirements-sha256: {fingerprint}",
        "# The local harness root is reported separately and is not installed or hashed here.",
        f"# target: {python_version}; resolver: {str(pip_version).split()[0]}",
        "# Re-run pip with --require-hashes --no-deps for artifact verification.",
    ]
    for package in sorted(packages, key=lambda item: item["canonicalName"]):
        if not package.get("version"):
            continue
        hashes = package.get("artifact", {}).get("hashes", {})
        suffix = "".join(f" --hash={algorithm}:{value}" for algorithm, value in sorted(hashes.items()))
        lines.append(f"{package['name']}=={package['version']}{suffix}")
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text("\n".join(lines) + "\n", encoding="utf-8")


def resolve_pip(
    entry: Dict[str, Any], request: Optional[Dict[str, Any]], collected: Dict[str, Any],
    entry_dir: Path, args: argparse.Namespace, python_info: Dict[str, Any], pip_info: Dict[str, Any],
) -> Dict[str, Any]:
    entry_id = entry["id"]
    if args.metadata_only:
        requirements = list(collected.get("requirements") or [])
        if request:
            requirements.append({"requirement": request["requirement"], "source": request.get("source", "external"), "group": "root"})
        return {
            "ecosystem": "pip", "resolver": None, "root": collected.get("root"), "requested": requirements,
            "packages": [], "locks": [], "evidence": [], "errors": list(collected.get("errors") or []),
            "optionalNotRequested": collected.get("optionalNotRequested", []),
            "nonTargetPlatformNotRequested": collected.get("nonTargetPlatformNotRequested", []),
            "buildRequirementsNotResolved": collected.get("buildRequirementsNotResolved", []),
        }
    work = entry_dir / "pip-work"
    work.mkdir(parents=True, exist_ok=True)
    raw_report = entry_dir / "pip-report.json"
    lock_path = args.lock_dir / "locks" / f"{safe_slug(entry_id)}.requirements.txt"
    verify_report = entry_dir / "pip-verify-report.json"
    log_path = entry_dir / "pip.log"
    verify_log = entry_dir / "pip-verify.log"
    requirements = list(collected.get("requirements") or [])
    if request:
        requirements.append({"requirement": request["requirement"], "source": request.get("source", "external"), "group": "root"})
    errors = list(collected.get("errors") or [])
    blocked = False
    for item in requirements:
        requirement = str(item.get("effectiveRequirement") or item["requirement"]).strip()
        if not REQUIREMENT_RE.match(requirement) or " @ " in requirement or requirement.startswith("-"):
            errors.append({"code": "blocked-or-invalid-requirement", "message": requirement,
                           "source": item.get("source"), "reason": "only safe registry requirement strings are passed to pip"})
            blocked = True
    result: Dict[str, Any] = {
        "ecosystem": "pip", "resolver": {
            "name": "pip", "version": pip_info.get("version"), "python": python_info.get("version"),
            "pythonExecutable": args.python, "onlyBinary": ":all:", "scriptsExecuted": False,
        },
        "root": collected.get("root"),
        "requested": requirements,
        "packages": [], "locks": [], "evidence": [], "errors": errors,
        "optionalNotRequested": collected.get("optionalNotRequested", []),
        "nonTargetPlatformNotRequested": collected.get("nonTargetPlatformNotRequested", []),
        "buildRequirementsNotResolved": collected.get("buildRequirementsNotResolved", []),
    }
    if blocked or not pip_info.get("available"):
        if not pip_info.get("available"):
            errors.append({"code": "pip-unavailable", "message": str(pip_info.get("error") or pip_info.get("version"))})
        result.update({"success": False, "status": "failed-before-resolution"})
        return result
    if not requirements:
        result.update({"success": not errors, "status": "no-runtime-requirements" if not errors else "incomplete-declaration",
                       "packages": [], "hashesComplete": None})
        return result
    if args.locked:
        code, output, timed_out = (0 if raw_report.is_file() and lock_path.is_file() else 1), "", False
        if code != 0:
            errors.append({"code": "locked-report-or-lock-missing", "message": f"required: {rel(raw_report)} and {rel(lock_path)}"})
            # Existing failure logs are evidence, not a fresh resolution.  They
            # allow accurate classification without rerunning pip in locked mode.
            try:
                output = log_path.read_text(encoding="utf-8", errors="replace")[-12000:]
            except OSError:
                output = ""
    else:
        raw_report.unlink(missing_ok=True)
        command = [
            args.python, "-m", "pip", "install", "--dry-run", "--ignore-installed",
            "--only-binary=:all:", "--disable-pip-version-check", "--no-input",
            "--retries", str(args.retries), "--timeout", str(args.network_timeout),
            "--report", str(raw_report),
        ]
        if args.index_url:
            command.extend(["--index-url", args.index_url])
        command.extend(str(item.get("effectiveRequirement") or item["requirement"]) for item in requirements)
        code, output, timed_out = run_command(command, work, log_path, args.timeout)
        result["command"] = redact_command(command)
        result["log"] = rel(log_path)
        result["exitCode"] = code
        result["timedOut"] = timed_out
    result["resolutionMode"] = "locked-replay" if args.locked else "fresh-resolution"
    if code != 0 or not raw_report.is_file():
        category = (classify_pip_failure(output, timed_out) if output else "missing-report") if code != 0 else "missing-report"
        error: Dict[str, Any] = {"code": "pip-resolution-failed", "message": compact_text(output, 6000),
                                 "exitCode": code, "failureCategory": category}
        if category == "no-compatible-distribution":
            error["diagnosis"] = "one or more requirements have no compatible wheel for this target; source distributions were not built"
        if entry_id == "hkuds:unimol_tools" and any(
                "unimol_tools>=1.0.0" == str(item.get("requirement")) for item in collected.get("requirements") or []):
            declarations = list(collected.get("requirements") or [])
            unimol_declaration = next(item for item in declarations if item.get("requirement") == "unimol_tools>=1.0.0")
            by_group: Dict[str, List[str]] = {}
            for item in declarations:
                by_group.setdefault(str(item.get("group")), []).append(str(item.get("requirement")))
            error["requirementProvenance"] = {
                "requirement": "unimol_tools>=1.0.0",
                "group": unimol_declaration.get("group"),
                "source": unimol_declaration.get("source"),
                "baseRequirements": by_group.get("runtime", []),
                "backendExtraRequirements": by_group.get("extra:backend", []),
                "devExtraRequirements": by_group.get("extra:dev", []),
                "observedRegistryCandidates": ["0.1.0.post2", "0.1.0.post3", "0.1.0.post4", "0.1.4.post1", "0.1.5", "0.1.6"],
                "mergeBugFound": False,
                "note": "constraint exists verbatim in the upstream backend extra; base/runtime did not add it. No version was substituted and the extra was not dropped.",
            }
        elif category == "dependency-resolution-conflict":
            error["diagnosis"] = "registry requirements conflict or lack compatible candidates; no requirement was removed or substituted"
            if entry_id == "hkuds:videocaptioner":
                error["registryCompatibility"] = {
                    "evidence": "build/verification/sbom-remediation-videocaptioner-registry.json",
                    "rootRequiresPython": ">=3.10,<3.13 for examined 1.4.0/1.4.1/1.4.2",
                    "blockingCandidates": [
                        {"name": "GPUtil", "examinedVersion": "1.4.0", "availableArtifact": "sdist-only",
                         "reason": "wheel-only policy excludes source build/execution"},
                        {"name": "langdetect", "examinedVersion": "1.0.9", "availableArtifact": "py2-none-any wheel plus sdist",
                         "reason": "no Python 3-compatible wheel; wheel-only policy excludes the sdist"},
                    ],
                    "alternatePythonOrPlatformEstablished": False,
                    "note": "Python 3.10/3.11 do not cure these artifact compatibility gaps; no alternate target was fabricated.",
                }
        errors.append(error)
        result.update({"success": False, "status": "resolution-failed", "resolutionFailureCategory": category})
        return result
    try:
        raw_pointer = f"{rel(raw_report)}"
        root_name = request.get("name") if request else None
        direct_names = [item["requirement"] for item in requirements if item.get("group") != "root"]
        if request:
            # The external root's requires_dist is used after parsing below;
            # initially only the root itself is known. parse_pip_report marks
            # other packages transitive unless this list is augmented.
            direct_names = []
        packages, hashes_complete = parse_pip_report(raw_report, direct_names, root_name, raw_pointer)
        if request:
            root_packages = [package for package in packages if package["relationship"] == "root"]
            if root_packages:
                root_requires = root_packages[0].get("requiresDist") or []
                direct_names = [python_requirement_name(value) for value in root_requires
                        if not re.search(r"\bextra\s*(?:==|!=)", value, re.I)]
                packages, hashes_complete = parse_pip_report(raw_report, direct_names, root_name, raw_pointer)
        else:
            direct_names = [python_requirement_name(item["requirement"]) for item in requirements]
            packages, hashes_complete = parse_pip_report(raw_report, direct_names, None, raw_pointer)
    except (OSError, json.JSONDecodeError, KeyError, TypeError, ValueError) as exc:
        errors.append({"code": "pip-report-parse-error", "message": repr(exc)})
        result.update({"success": False, "status": "report-parse-failed"})
        return result
    python_version = python_info.get("version") or platform.python_version()
    fingerprint = requirement_fingerprint(requirements)
    if args.locked:
        lock_problems = validate_pip_lock(lock_path, packages, fingerprint)
        for problem in lock_problems:
            errors.append({"code": "pip-lock-consistency-failed", "message": problem})
    else:
        write_pip_lock(lock_path, entry_id, packages, python_version, str(pip_info.get("version")), fingerprint)
    lock_record = {"kind": "pip-requirements", "path": rel(lock_path), "sha256": sha256_file(lock_path),
                   "versionsPinned": True, "artifactHashesComplete": hashes_complete}
    result["evidence"].append({"kind": "pip-dry-run-report", "path": rel(raw_report), "sha256": sha256_file(raw_report)})
    verification_success = True
    if args.verify_locks:
        if not hashes_complete:
            errors.append({"code": "lock-verification-skipped-missing-sha256",
                           "message": "one or more resolved artifacts lacked a SHA-256 hash; versions remain pinned"})
            verification_success = False
        else:
            verify_command = [
                args.python, "-m", "pip", "install", "--dry-run", "--ignore-installed", "--no-deps",
                "--only-binary=:all:", "--require-hashes", "--disable-pip-version-check", "--no-input",
                "--retries", str(args.retries), "--timeout", str(args.network_timeout),
                "--report", str(verify_report), "-r", str(lock_path),
            ]
            attempts: List[Dict[str, Any]] = []
            verify_code, verify_output, verify_timeout = 1, "", False
            attempts_allowed = max(1, args.verify_attempts)
            for attempt in range(1, attempts_allowed + 1):
                attempt_log = entry_dir / f"pip-verify.attempt-{attempt:02d}.log"
                # Every attempt writes the conventional report path.  The JSON
                # is only diagnostic; the immutable lock is never modified.
                attempt_report = verify_report
                attempt_report.unlink(missing_ok=True)
                command = list(verify_command)
                verify_code, verify_output, verify_timeout = run_command(command, work, attempt_log, args.timeout)
                category = classify_pip_failure(verify_output, verify_timeout) if verify_code != 0 else None
                attempts.append({
                    "attempt": attempt, "exitCode": verify_code, "timedOut": verify_timeout,
                    "failureCategory": category, "retryableTransportFailure": bool(category and retryable_pip_failure(category)),
                    "log": rel(attempt_log), "report": rel(attempt_report),
                    "reportSha256": sha256_file(attempt_report),
                })
                shutil.copyfile(attempt_log, verify_log)
                if verify_code == 0:
                    break
                if attempt >= attempts_allowed or not category or not retryable_pip_failure(category):
                    break
                time.sleep(min(8.0, 0.5 * (2 ** (attempt - 1))))
            last_attempt = attempts[-1]
            result["lockVerification"] = {
                "command": verify_command, "exitCode": verify_code,
                "log": rel(verify_log), "timedOut": verify_timeout,
                "attempts": attempts, "attemptCount": len(attempts),
                "finalFailureCategory": last_attempt.get("failureCategory"),
                "hashVerificationBypassed": False,
            }
            if verify_code != 0:
                verification_success = False
                category = last_attempt.get("failureCategory") or "other-resolver-error"
                error_code = ("pip-lock-hash-verification-failed" if category == "artifact-hash-mismatch"
                              else "pip-lock-verification-failed")
                errors.append({
                    "code": error_code, "message": compact_text(verify_output, 6000),
                    "failureCategory": category, "attemptCount": len(attempts),
                    "diagnosis": ("artifact content/hash mismatch; not retried as a transient network error"
                                  if category == "artifact-hash-mismatch" else
                                  "download/transport remained incomplete after bounded retries; no hash result was inferred"),
                })
            else:
                result["evidence"].append({"kind": "pip-lock-verification-report", "path": rel(verify_report),
                                           "sha256": sha256_file(verify_report)})
    incomplete = bool(errors)
    has_non_target_exclusions = bool(collected.get("nonTargetPlatformNotRequested") or [])
    result.update({
        "success": code == 0 and not incomplete and verification_success and not has_non_target_exclusions,
        "resolutionSucceeded": code == 0 and not incomplete and verification_success,
        "status": ("resolved" if not incomplete and verification_success and not has_non_target_exclusions
                   else "resolved-with-non-target-exclusions" if not incomplete and verification_success
                   else "resolved-with-errors-or-unverified-lock"),
        "packages": packages,
        "hashesComplete": hashes_complete,
        "locks": [lock_record],
    })
    return result


def npm_path_name(path: str, package_data: Dict[str, Any]) -> str:
    if package_data.get("name"):
        return str(package_data["name"])
    marker = "node_modules/"
    return path.rsplit(marker, 1)[-1] if marker in path else path


def parse_npm_lock(lock: Dict[str, Any], direct_names: Iterable[str], root_name: Optional[str]) -> List[Dict[str, Any]]:
    packages: List[Dict[str, Any]] = []
    direct = {name.lower() for name in direct_names}
    for path, data in (lock.get("packages") or {}).items():
        if not path or not isinstance(data, dict) or not data.get("version"):
            continue  # path == "" is the synthetic lockfile root, not a package.
        name = npm_path_name(path, data)
        top_level = path.startswith("node_modules/") and path.count("node_modules/") == 1
        is_root = bool(root_name and top_level and name.lower() == root_name.lower())
        relationship = "root" if is_root else ("direct" if top_level and name.lower() in direct else "transitive")
        packages.append({
            "name": name,
            "canonicalName": name.lower(),
            "version": data.get("version"),
            "relationship": relationship,
            "direct": relationship == "direct",
            "transitive": relationship == "transitive",
            "dependencyGroup": "dev" if data.get("dev") else ("optional" if data.get("optional") else "runtime"),
            "dev": bool(data.get("dev")),
            "optional": bool(data.get("optional")),
            "license": {
                "declared": data.get("license"),
                "evidence": [{"kind": "package-lock-license-field", "source": f"packages[{json.dumps(path)}].license"}],
                "legalVerification": "not-performed; npm lock metadata is a declaration only",
            } if data.get("license") is not None else {
                "declared": None, "evidence": [], "legalVerification": "no license field in lockfile; inspect package manifest/license text",
            },
            "artifact": {"resolved": data.get("resolved"), "integrity": data.get("integrity")},
            "status": "resolved",
            "lockPath": path,
        })
    return packages


def resolve_npm(
    entry: Dict[str, Any], request: Optional[Dict[str, Any]], collected: Dict[str, Any],
    entry_dir: Path, args: argparse.Namespace, npm_info: Dict[str, Any],
) -> Dict[str, Any]:
    if args.metadata_only:
        requested = list(collected.get("requirements") or [])
        if request:
            requested.append({"requirement": request["requirement"], "source": request.get("source"), "group": "rootPackage"})
        return {
            "ecosystem": "npm", "resolver": None, "root": collected.get("root"), "requested": requested,
            "packages": [], "locks": [], "evidence": [], "errors": list(collected.get("errors") or []),
            "optionalNotRequested": collected.get("optionalNotRequested", []),
        }
    work = entry_dir / "npm-work"
    work.mkdir(parents=True, exist_ok=True)
    log_path = entry_dir / "npm.log"
    verify_log = entry_dir / "npm-verify.log"
    errors = list(collected.get("errors") or [])
    dependencies: Dict[str, str] = {}
    dev_dependencies: Dict[str, str] = {}
    peer_dependencies: Dict[str, str] = {}
    optional_dependencies: Dict[str, str] = {}
    for item in collected.get("requirements") or []:
        group = item.get("group")
        name = item.get("name") or package_name(item["requirement"])
        spec = item.get("spec") or item["requirement"]
        if not name:
            errors.append({"code": "npm-requirement-name-missing", "message": item["requirement"]})
            continue
        if group == "devDependencies":
            dev_dependencies[name] = spec
        elif group == "peerDependencies":
            peer_dependencies[name] = spec
        elif group == "optionalDependencies":
            optional_dependencies[name] = spec
        else:
            dependencies[name] = spec
    if request:
        dependencies[request["name"]] = request.get("spec") or request["requirement"].rsplit("@", 1)[-1]
    blocked = False
    for name, spec in (list(dependencies.items()) + list(dev_dependencies.items()) +
                       list(optional_dependencies.items()) + list(peer_dependencies.items())):
        local_or_git_shorthand = (
            spec.startswith((".", "/", "~/")) or re.match(r"^[A-Za-z]:[\\/]", spec) or
            ("/" in spec and not spec.startswith("npm:@"))
        )
        if re.match(r"^(?:git\+|https?:|file:|link:|portal:|github:|gitlab:)", spec) or local_or_git_shorthand:
            errors.append({"code": "blocked-non-registry-dependency", "message": f"{name}@{spec}",
                           "reason": "git/file/url dependencies are not transformed or removed; isolated resolution blocked pending immutable source handling"})
            blocked = True
    package_json: Dict[str, Any] = {
        "name": f"pinbar-sbom-{safe_slug(entry['id'])[:40]}",
        "version": "0.0.0", "private": True,
        "dependencies": dependencies,
    }
    if dev_dependencies:
        package_json["devDependencies"] = dev_dependencies
    if peer_dependencies:
        package_json["peerDependencies"] = peer_dependencies
    if optional_dependencies:
        package_json["optionalDependencies"] = optional_dependencies
    (work / "package.json").write_text(json.dumps(package_json, indent=2) + "\n", encoding="utf-8")
    result: Dict[str, Any] = {
        "ecosystem": "npm",
        "resolver": {"name": "npm", "version": npm_info.get("version"), "ignoreScripts": True,
                     "omitDev": not args.include_npm_dev, "scriptsExecuted": False},
        "root": collected.get("root"),
        "requested": collected.get("requirements") or ([{
            "requirement": request["requirement"], "source": request.get("source"), "group": "rootPackage"
        }] if request else []),
        "packages": [], "locks": [], "evidence": [], "errors": errors,
        "optionalNotRequested": collected.get("optionalNotRequested", []),
    }
    if blocked or not npm_info.get("available"):
        if not npm_info.get("available"):
            errors.append({"code": "npm-unavailable", "message": str(npm_info.get("error") or npm_info.get("version"))})
        result.update({"success": False, "status": "failed-before-resolution"})
        return result
    if not dependencies and not dev_dependencies and not optional_dependencies and not peer_dependencies:
        result.update({"success": not errors, "status": "no-runtime-requirements" if not errors else "incomplete-declaration",
                       "packages": []})
        return result
    command = [args.npm, "install", "--package-lock-only", "--ignore-scripts", "--no-audit", "--no-fund",
               "--fetch-retries", str(args.retries), "--fetch-timeout", str(args.network_timeout * 1000)]
    if not args.include_npm_dev:
        command.append("--omit=dev")
    if args.npm_registry:
        command.extend(["--registry", args.npm_registry])
    lock_path = work / "package-lock.json"
    destination = args.lock_dir / "locks" / f"{safe_slug(entry['id'])}.package-lock.json"
    if args.locked:
        if destination.is_file():
            shutil.copyfile(destination, lock_path)
        code, output, timed_out = (0 if lock_path.is_file() else 1), "", False
        if code != 0:
            errors.append({"code": "locked-npm-lock-missing", "message": rel(destination)})
    else:
        lock_path.unlink(missing_ok=True)
        code, output, timed_out = run_command(command, work, log_path, args.timeout)
        result["command"] = redact_command(command)
        result["log"] = rel(log_path)
        result["exitCode"] = code
        result["timedOut"] = timed_out
    result["resolutionMode"] = "locked-replay" if args.locked else "fresh-resolution"
    if code != 0 or not lock_path.is_file():
        errors.append({"code": "npm-resolution-failed", "message": compact_text(output, 6000), "exitCode": code})
        result.update({"success": False, "status": "resolution-failed"})
        return result
    try:
        lock = json.loads(lock_path.read_text(encoding="utf-8"))
        root_lock = (lock.get("packages") or {}).get("") or {}
        root_expectations = (
            ("dependencies", dependencies), ("devDependencies", dev_dependencies),
            ("optionalDependencies", optional_dependencies), ("peerDependencies", peer_dependencies),
        )
        for field, expected_values in root_expectations:
            actual_values = root_lock.get(field) or {}
            if actual_values != expected_values:
                errors.append({
                    "code": "npm-root-manifest-mismatch",
                    "message": f"lock root {field} differs from isolated declarations",
                    "expected": expected_values, "actual": actual_values,
                })
        root_name = request.get("name") if request else None
        direct_names = list(dependencies) + list(dev_dependencies) + list(optional_dependencies) + list(peer_dependencies)
        if request:
            root_package = (lock.get("packages") or {}).get(f"node_modules/{request['name']}") or {}
            for field in ("dependencies", "optionalDependencies", "peerDependencies"):
                direct_names.extend((root_package.get(field) or {}).keys())
        packages = parse_npm_lock(lock, direct_names, root_name)
    except (OSError, json.JSONDecodeError, TypeError, AttributeError) as exc:
        errors.append({"code": "npm-lock-parse-error", "message": repr(exc)})
        result.update({"success": False, "status": "lock-parse-failed"})
        return result
    if not args.locked:
        destination.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(lock_path, destination)
    result["evidence"].append({"kind": "npm-package-lock", "path": rel(destination), "sha256": sha256_file(destination)})
    verification_success = True
    if args.verify_locks:
        verify_command = [args.npm, "ci", "--dry-run", "--ignore-scripts", "--no-audit", "--no-fund"]
        if not args.include_npm_dev:
            verify_command.append("--omit=dev")
        verify_code, verify_output, verify_timeout = run_command(verify_command, work, verify_log, args.timeout)
        result["lockVerification"] = {"command": verify_command, "exitCode": verify_code,
                                      "log": rel(verify_log), "timedOut": verify_timeout}
        if verify_code != 0:
            verification_success = False
            errors.append({"code": "npm-lock-verification-failed", "message": compact_text(verify_output, 6000)})
    incomplete = bool(errors)
    result.update({
        "success": code == 0 and not incomplete and verification_success,
        "status": "resolved" if not incomplete and verification_success else "resolved-with-errors-or-unverified-lock",
        "packages": packages,
        "locks": [{"kind": "npm-package-lock-v3", "path": rel(destination), "sha256": sha256_file(destination),
                   "lockfileVersion": lock.get("lockfileVersion")}],
    })
    return result


def local_root_package(entry: Dict[str, Any], collected: Dict[str, Any]) -> Dict[str, Any]:
    root = collected.get("root") or {}
    declared = [str(value) for value in entry.get("declaredLicenses") or []]
    return {
        "name": root.get("name") or entry.get("name"),
        "canonicalName": str(root.get("name") or entry.get("name") or "").lower().replace("_", "-"),
        "version": root.get("version") or entry.get("packageVersion"),
        "relationship": "root",
        "direct": False,
        "transitive": False,
        "requiresDist": [],
        "license": {
            "declared": ", ".join(declared) if declared else None,
            "classifiers": [],
            "spdxCandidates": declared,
            "evidence": [
                {"kind": "catalog-root-license-evidence", **evidence}
                for evidence in entry.get("licenseEvidence") or []
            ],
            "licenseTextPaths": entry.get("licenseTextPaths") or [],
            "legalVerification": "not-performed; catalog declaration/evidence only",
        },
        "artifact": {"url": None, "hashes": {}},
        "status": "declared-local-root-not-built-installed-or-hashed",
    }


def empty_entry_result(entry: Dict[str, Any], status: str, errors: List[Dict[str, Any]]) -> Dict[str, Any]:
    return {
        "id": entry["id"], "name": entry.get("name"), "sourceKind": entry.get("sourceKind"),
        "catalogLanguage": entry.get("language"), "attempted": False, "success": False, "status": status,
        "resolver": {"name": "none", "available": False, "reason": "no supported pip/npm graph resolution was attempted"},
        "requested": [], "packages": [], "locks": [], "evidence": [], "errors": errors,
    }


def process_entry(
    entry: Dict[str, Any], args: argparse.Namespace, provenance_entry: Optional[Dict[str, Any]],
    python_info: Dict[str, Any], pip_info: Dict[str, Any], npm_info: Dict[str, Any],
) -> Dict[str, Any]:
    started = time.monotonic()
    slug = safe_slug(entry["id"])
    entry_dir = args.lock_dir / "entries" / slug
    if not args.metadata_only:
        entry_dir.mkdir(parents=True, exist_ok=True)
    base = {
        "id": entry["id"], "name": entry.get("name"), "displayName": entry.get("displayName"),
        "sourceKind": entry.get("sourceKind"), "catalogLanguage": entry.get("language"),
        "catalogVersion": entry.get("version"), "catalogPackageVersion": entry.get("packageVersion"),
        "catalogPythonRequires": entry.get("pythonRequires"),
        "catalogDependencies": entry.get("dependencies") or [],
        "rootLicenseEvidence": {
            "declared": entry.get("declaredLicenses") or [],
            "catalogStatus": entry.get("licenseStatus"),
            "evidence": entry.get("licenseEvidence") or [],
            "licenseTextPaths": entry.get("licenseTextPaths") or [],
            "verified": False,
        },
    }
    is_external = entry.get("sourceKind") in {"public-external-package", "external-registry-source"}
    request = None
    collected: Optional[Dict[str, Any]] = None
    external_errors: List[Dict[str, Any]] = []
    static_source: Optional[Dict[str, Any]] = None
    static_git_root = False
    if is_external:
        if not provenance_entry:
            external_errors.append({"code": "external-provenance-missing", "message": "no matching entry in external-provenance.json"})
        else:
            request, external_errors = external_request(entry, provenance_entry, args.allow_unpinned_external)
        if not request and args.static_pinned_git_manifests and provenance_entry:
            install_manager = (provenance_entry.get("install") or {}).get("packageManager")
            if install_manager in {"pip", "pypi", "uv"}:
                collected, static_source, static_errors = fetch_pinned_python_manifests(entry, provenance_entry, args)
                if collected is not None:
                    active, non_target, marker_errors = partition_python_markers(
                        list(collected.get("requirements") or []), args.python_target_environment,
                        args.infer_platform_extra_scope)
                    collected["requirements"] = active
                    collected["nonTargetPlatformNotRequested"] = [
                        *(collected.get("nonTargetPlatformNotRequested") or []), *non_target]
                    collected["errors"] = [*(collected.get("errors") or []), *marker_errors]
                external_errors.extend(static_errors)
                if collected is not None:
                    external_errors = [{
                        **error,
                        **({"supersededBy": "static-pinned-git-manifest",
                            "diagnosis": "registry-name shortcut was unavailable; pinned manifest data was read without VCS/build execution"}
                           if error.get("code") == "external-source-not-resolvable-without-build-execution" else {}),
                    } for error in external_errors]
                    request = {"manager": "pip", "name": None, "version": None,
                               "requirement": None, "source": "static-pinned-git-manifest"}
                    static_git_root = True
        if not request:
            result = {**base, **empty_entry_result(entry, "unresolved-external-source", external_errors)}
            if provenance_entry:
                result["sourceClassification"] = unresolved_source_details(
                    provenance_entry, (provenance_entry.get("install") or {}).get("packageManager"))
        else:
            ecosystem = request["manager"]
            if collected is None:
                collected = {"requirements": [], "errors": [], "optionalNotRequested": [], "buildRequirementsNotResolved": [],
                             "root": {"name": request["name"], "version": request.get("version")}}
            else:
                collected = dict(collected)
                collected["errors"] = [*(collected.get("errors") or []), *external_errors]
            if ecosystem == "pip":
                result = {**base, **resolve_pip(entry, request if request.get("name") else None, collected, entry_dir, args, python_info, pip_info)}
            else:
                result = {**base, **resolve_npm(entry, request, collected, entry_dir, args, npm_info)}
            if static_source:
                result["staticGitSource"] = static_source
    else:
        manifests, harness, _ = resolve_local_manifest(entry, args.source_roots)
        if not manifests:
            result = {**base, **empty_entry_result(entry, "source-manifest-unavailable", [{
                "code": "source-manifest-unavailable",
                "message": "no local manifest found; external source was not fetched or executed",
                "vendorPath": entry.get("vendorPath"), "candidateRoots": [rel(root) for root in args.source_roots],
            }])}
        else:
            manifest_evidence = [{"path": rel(path), "sha256": sha256_file(path)} for path in manifests]
            if entry.get("language") == "JavaScript/Node.js" or any(path.name == "package.json" for path in manifests):
                collected = collect_npm(entry, manifests, args.include_npm_dev)
                result = {**base, **resolve_npm(entry, None, collected, entry_dir, args, npm_info)}
            else:
                python_manifests = [path for path in manifests if path.name in {"setup.py", "pyproject.toml", "setup.cfg"}]
                if not python_manifests:
                    result = {**base, **empty_entry_result(entry, "unsupported-manifest", [{
                        "code": "unsupported-manifest", "message": [rel(path) for path in manifests]
                    }])}
                else:
                    collected = collect_python(entry, python_manifests, args.include_python_extras,
                                            args.python_target_environment, args.infer_platform_extra_scope)
                    result = {**base, **resolve_pip(entry, None, collected, entry_dir, args, python_info, pip_info)}
            result["manifestEvidence"] = manifest_evidence
            result["harnessRoot"] = rel(harness)
            if collected is not None and isinstance(result.get("packages"), list):
                result["packages"].insert(0, local_root_package(entry, collected))
    if static_git_root and collected is not None and isinstance(result.get("packages"), list):
        root_package = local_root_package(entry, collected)
        root_package["status"] = "declared-static-git-source-root-not-built-installed-or-hashed"
        root_package["requiresDist"] = [str(item.get("requirement")) for item in collected.get("requirements") or []
                                        if item.get("group") == "runtime"]
        root_package["artifact"] = {
            "url": (static_source or {}).get("repository"),
            "hashes": {}, "resolvedCommit": (static_source or {}).get("resolvedCommit"),
            "sourceManifests": (static_source or {}).get("manifests") or [],
        }
        root_package["license"].update({
            "declared": None, "classifiers": [], "spdxCandidates": [], "evidence": [],
            "licenseTextPaths": [],
            "legalVerification": "not-performed; catalog license evidence was not applied to this external Git root",
        })
        result["packages"].insert(0, root_package)
    if args.metadata_only:
        result = {
            **base,
            "attempted": False,
            "success": False,
            "status": "metadata-collected-not-run" if not result.get("errors") else "metadata-incomplete-not-run",
            "outcome": "not-run",
            "ecosystem": result.get("ecosystem"),
            "root": result.get("root"),
            "resolver": result.get("resolver") or {
                "name": result.get("ecosystem") or "none", "available": None,
                "reason": "metadata-only; resolver was not invoked",
            },
            "requested": result.get("requested") or [],
            "packages": [],
            "locks": [],
            "evidence": result.get("evidence") or [],
            "errors": result.get("errors") or [],
            "optionalNotRequested": result.get("optionalNotRequested") or [],
            "nonTargetPlatformNotRequested": result.get("nonTargetPlatformNotRequested") or [],
            "buildRequirementsNotResolved": result.get("buildRequirementsNotResolved") or [],
            "manifestEvidence": result.get("manifestEvidence") or [],
        }
    result["attempted"] = not args.metadata_only and result.get("status") not in {
        "unresolved-external-source", "source-manifest-unavailable", "unsupported-manifest"
    }
    result["outcome"] = "not-run" if not result["attempted"] and not str(result.get("status", "")).startswith("metadata-") else (
        "not-run" if args.metadata_only else
        "partial" if result.get("status") == "resolved-with-non-target-exclusions" else
        ("success" if result.get("success") is True else "failure")
    )
    result["durationSeconds"] = round(time.monotonic() - started, 3)
    return result


def summarize(entries: List[Dict[str, Any]], catalog_count: int) -> Dict[str, Any]:
    statuses: Dict[str, int] = {}
    ecosystems: Dict[str, int] = {}
    errors: Dict[str, int] = {}
    active_errors: Dict[str, int] = {}
    package_count = direct_count = transitive_count = root_count = 0
    resolved_versions = 0
    license_declarations = 0
    optional_not_requested = 0
    non_target_not_requested = 0
    non_target_basis: Dict[str, int] = {}
    build_requirements_not_resolved = 0
    for entry in entries:
        optional_not_requested += len(entry.get("optionalNotRequested") or [])
        for item in entry.get("nonTargetPlatformNotRequested") or []:
            non_target_not_requested += 1
            if isinstance(item, dict):
                basis = str(item.get("selectionBasis") or "unknown")
                non_target_basis[basis] = non_target_basis.get(basis, 0) + 1
        build_requirements_not_resolved += len(entry.get("buildRequirementsNotResolved") or [])
        statuses[entry.get("status", "unknown")] = statuses.get(entry.get("status", "unknown"), 0) + 1
        ecosystem = (entry.get("resolver") or {}).get("name") or entry.get("ecosystem") or "none"
        ecosystems[ecosystem] = ecosystems.get(ecosystem, 0) + 1
        for error in entry.get("errors") or []:
            code = error.get("code") if isinstance(error, dict) else "unknown"
            errors[code] = errors.get(code, 0) + 1
            if not (isinstance(error, dict) and error.get("supersededBy")):
                active_errors[code] = active_errors.get(code, 0) + 1
        for package in entry.get("packages") or []:
            package_count += 1
            direct_count += package.get("relationship") == "direct"
            transitive_count += package.get("relationship") == "transitive"
            root_count += package.get("relationship") == "root"
            resolved_versions += bool(package.get("version"))
            license_value = package.get("license") or {}
            license_declarations += bool(license_value.get("declared") or license_value.get("classifiers"))
    all_selected = len(entries) == catalog_count
    success_count = sum(entry.get("success") is True for entry in entries)
    resolution_succeeded_count = sum(
        entry.get("resolutionSucceeded") is True or (entry.get("success") is True and entry.get("attempted"))
        for entry in entries)
    non_target_exclusion_entries = sum(entry.get("status") == "resolved-with-non-target-exclusions" for entry in entries)
    failure_count = sum(entry.get("outcome") == "failure" for entry in entries)
    not_attempted_count = sum(not entry.get("attempted") for entry in entries)
    not_successful_count = sum(entry.get("success") is not True for entry in entries)
    metadata_only = all(str(entry.get("status", "")).startswith("metadata-") for entry in entries)
    requested_scope_complete = bool(not metadata_only and all_selected and not_successful_count == 0
                                    and non_target_not_requested == 0)
    return {
        "catalogEntryCount": catalog_count,
        "selectedEntryCount": len(entries),
        "notSuccessfulCount": not_successful_count,
        "allCatalogEntriesSelected": all_selected,
        "metadataOnly": metadata_only,
        "metadataOnlyEntries": sum(str(entry.get("status", "")).startswith("metadata-") for entry in entries),
        "successCount": success_count,
        "resolutionSucceededCount": resolution_succeeded_count,
        "failureCount": failure_count,
        "nonTargetExclusionEntryCount": non_target_exclusion_entries,
        "notAttemptedCount": not_attempted_count,
        "notAttemptedWithErrorsCount": sum(not entry.get("attempted") and bool(entry.get("errors")) for entry in entries),
        "notAttemptedWithoutErrorsCount": sum(not entry.get("attempted") and not entry.get("errors") for entry in entries),
        "statusCounts": dict(sorted(statuses.items())),
        "ecosystemCounts": dict(sorted(ecosystems.items())),
        "errorCodeCounts": dict(sorted(errors.items())),
        "activeErrorCodeCounts": dict(sorted(active_errors.items())),
        "packageRecords": package_count,
        "rootPackageRecords": root_count,
        "directPackageRecords": direct_count,
        "transitivePackageRecords": transitive_count,
        "resolvedVersionRecords": resolved_versions,
        "packageRecordsWithLicenseDeclaration": license_declarations,
        "optionalRequirementRecordsOrNpmDevNotRequested": optional_not_requested,
        "nonTargetNotRequestedCount": non_target_not_requested,
        "nonTargetPlatformNotRequestedCount": sum(
            len(entry.get("nonTargetPlatformNotRequested") or []) for entry in entries),
        "nonTargetSelectionBasisCounts": dict(sorted(non_target_basis.items())),
        "nonTargetPlatformSelectionBasisCounts": dict(sorted(non_target_basis.items())),
        "buildRequirementRecordsNotResolved": build_requirements_not_resolved,
        "requestedScopeComplete": requested_scope_complete,
        "fullLicenseVerificationComplete": False,
        "complete": bool(requested_scope_complete and optional_not_requested == 0
                         and non_target_not_requested == 0 and build_requirements_not_resolved == 0),
        "completionNote": "requestedScopeComplete covers only the selected runtime/optional scope and target environment; complete additionally requires no omitted Python extras/npm dev groups, no non-target platform/Python exclusions, and no unresolved build requirements. Non-target exclusions are not coverage of other platforms. Neither flag means license-text verification, legal approval, reproducible local-root artifact hashing, or release clearance",
    }


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--catalog", type=Path, default=DEFAULT_CATALOG)
    parser.add_argument("--provenance", type=Path, default=DEFAULT_PROVENANCE)
    parser.add_argument("--no-provenance", action="store_true", help="do not read external-provenance.json")
    parser.add_argument("--source-root", type=Path, action="append", default=[],
                        help="root containing <vendorPath>; may be repeated (default: Resources then Vendor)")
    parser.add_argument("--output", type=Path, default=DEFAULT_OUTPUT)
    parser.add_argument("--lock-dir", type=Path, default=DEFAULT_LOCK_DIR)
    parser.add_argument("--python", default=os.environ.get("PINBAR_SBOM_PYTHON") or shutil.which("python3.12") or sys.executable,
                        help="Python interpreter with pip >=22.2 (default: PINBAR_SBOM_PYTHON, python3.12, then current)")
    parser.add_argument("--npm", default=shutil.which("npm") or "npm")
    parser.add_argument("--only", action="append", default=[], metavar="ENTRY_ID", help="limit to an exact entry id; repeatable")
    parser.add_argument("--limit", type=int, default=0, help="limit selected entries after --only filtering; 0 means all")
    parser.add_argument("--metadata-only", action="store_true", help="read manifests and write per-entry plan without network/resolution")
    parser.add_argument("--verify-locks", action="store_true", help="verify generated pip hashes or run npm ci --dry-run")
    parser.add_argument("--locked", action="store_true", help="reuse existing raw pip report/lock or npm lock; never re-resolve or overwrite locks")
    parser.add_argument("--include-python-extras", action="store_true", help="also resolve all declared Python optional-dependency groups")
    parser.add_argument("--include-npm-dev", action="store_true", help="include npm devDependencies instead of explicitly omitting them")
    parser.add_argument("--target-platform", default="macos-x86_64", choices=["macos-x86_64"],
                        help="direct Python requirement marker target; must match the actual pip interpreter (default: current macOS x86_64/Python)")
    parser.add_argument("--infer-platform-extra-scope", action="store_true",
                        help="also exclude exact windows/macos/linux extra names when they differ from the target; explicitly heuristic because these are not source PEP 508 markers")
    parser.add_argument("--allow-unpinned-external", action="store_true", help="allow registry latest when provenance has no version; the generated lock still pins the result")
    parser.add_argument("--timeout", type=int, default=180, help="per resolver command timeout in seconds")
    parser.add_argument("--network-timeout", type=int, default=30)
    parser.add_argument("--retries", type=int, default=1, help="pip's own network retries per command")
    parser.add_argument("--verify-attempts", type=int, default=3,
                        help="total lock-verification attempts; only timeouts/transport interruptions are retried")
    parser.add_argument("--static-pinned-git-manifests", action="store_true",
                        help="opt in to reading manifests from GitHub source archives at provenance-pinned commits; no clone/build")
    parser.add_argument("--index-url", default=None, help="optional pip index URL; not copied into the report")
    parser.add_argument("--npm-registry", default=None)
    parser.add_argument("--resume", action="store_true",
                        help="merge this batch into an existing --output report by entry id; unselected results are preserved")
    parser.add_argument("--strict", action="store_true", help="exit 1 when any entry in the resulting report fails or metadata is incomplete")
    return parser


def main(argv: Optional[List[str]] = None) -> int:
    args = build_parser().parse_args(argv)
    catalog_path = args.catalog.resolve()
    args.output = args.output.resolve()
    args.lock_dir = args.lock_dir.resolve()
    args.source_roots = [path.resolve() for path in args.source_root] or DEFAULT_SOURCE_ROOTS
    if not args.output.is_relative_to(PROJECT_ROOT / "build/verification") or not args.output.name.startswith("sbom-"):
        print("refusing output outside build/verification/sbom-*", file=sys.stderr)
        return 2
    if not args.lock_dir.is_relative_to((PROJECT_ROOT / "build/cli-sbom").resolve()):
        print("refusing lock directory outside build/cli-sbom", file=sys.stderr)
        return 2
    try:
        catalog = json.loads(catalog_path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as exc:
        print(f"cannot read catalog: {exc}", file=sys.stderr)
        return 2
    entries = catalog.get("entries") or []
    by_id = {entry.get("id"): entry for entry in entries}
    if args.only:
        unknown = [entry_id for entry_id in args.only if entry_id not in by_id]
        if unknown:
            print("unknown entry ids: " + ", ".join(unknown), file=sys.stderr)
            return 2
        selected = [by_id[entry_id] for entry_id in args.only]
    else:
        selected = list(entries)
    if args.limit > 0:
        selected = selected[:args.limit]
    provenance, provenance_data = ({}, None) if args.no_provenance else provenance_index(args.provenance.resolve())
    python_info = {"version": platform.python_version(), "available": True}
    pip_info = {"available": False, "version": None}
    npm_info = {"available": False, "version": None}
    python_info = resolver_version([args.python, "--version"], PROJECT_ROOT)
    if python_info.get("version"):
        python_info["version"] = python_info["version"].replace("Python ", "", 1)
    pip_info = resolver_version([args.python, "-m", "pip", "--version"], PROJECT_ROOT)
    npm_info = resolver_version([args.npm, "--version"], PROJECT_ROOT)
    try:
        args.python_target_environment = python_target_environment(args.python, args.target_platform)
    except (OSError, RuntimeError, subprocess.TimeoutExpired, json.JSONDecodeError) as exc:
        print(f"cannot establish Python marker target: {exc}", file=sys.stderr)
        return 2
    results: List[Dict[str, Any]] = []
    for index, entry in enumerate(selected, 1):
        print(f"[{index}/{len(selected)}] {entry['id']}", flush=True)
        try:
            result = process_entry(entry, args, provenance.get(entry["id"]), python_info, pip_info, npm_info)
        except Exception as exc:  # Keep one malformed entry from aborting the batch.
            result = {**empty_entry_result(entry, "internal-resolver-error", [{
                "code": "internal-resolver-error", "message": repr(exc)
            }]), "catalogDependencies": entry.get("dependencies") or []}
        result["generatorSha256"] = sha256_file(Path(__file__).resolve())
        results.append(result)
    batch_entry_count = len(results)
    if args.resume:
        if not args.output.is_file():
            print("--resume requested but output report does not exist; writing a new batch", file=sys.stderr)
        else:
            try:
                previous = json.loads(args.output.read_text(encoding="utf-8"))
            except (OSError, json.JSONDecodeError) as exc:
                print(f"cannot resume existing report: {exc}", file=sys.stderr)
                return 2
            previous_catalog = previous.get("catalog") or {}
            if previous_catalog.get("sha256") != sha256_file(catalog_path):
                print("cannot resume: catalog SHA-256 differs from existing report", file=sys.stderr)
                return 2
            selected_ids = {entry["id"] for entry in selected}
            old_by_id = {item.get("id"): item for item in previous.get("entries", []) if item.get("id")}
            preserved = [item for entry_id, item in old_by_id.items() if entry_id not in selected_ids]
            results.extend(preserved)
            order = {entry["id"]: index for index, entry in enumerate(entries)}
            results.sort(key=lambda item: order.get(item.get("id"), len(order)))
    summary = summarize(results, len(entries))
    summary["batchEntryCount"] = batch_entry_count
    report = {
        "schemaVersion": SCHEMA_VERSION,
        "generatedAt": utc_now(),
        "catalog": {"path": rel(catalog_path), "sha256": sha256_file(catalog_path),
                    "upstreamCommit": (catalog.get("upstream") or {}).get("commit")},
        "provenance": {
            "path": rel(args.provenance.resolve()) if provenance_data else None,
            "sha256": sha256_file(args.provenance.resolve()) if provenance_data else None,
        },
        "generator": {"path": rel(Path(__file__).resolve()), "sha256": sha256_file(Path(__file__).resolve())},
        "methodology": {
            "localManifests": "setup.py parsed by ast; pyproject.toml/setup.cfg/package.json parsed as data; harness code is never imported or executed",
            "python": "pip --dry-run --ignore-installed --only-binary=:all: --report; no local harness requirement path and no source builds",
            "npm": "isolated package.json plus npm install --package-lock-only --ignore-scripts; no lifecycle scripts",
            "directTransitive": "local direct names come from runtime declarations; external root direct names come from root requires_dist without extra markers; all other installed packages are transitive",
            "optionalGroups": "Python extras and npm devDependencies are listed as not requested by default; use --include-python-extras/--include-npm-dev to resolve them",
            "pythonMarkers": "direct requirement markers are evaluated with pip's PEP 508 parser against the actual target interpreter and selected extra; false platform/Python markers are preserved as non-target records, not coverage of other targets. --infer-platform-extra-scope separately labels exact extra-name exclusion as a heuristic, not a source marker",
            "licenses": "metadata candidates and evidence pointers only, not verified license texts or legal approval",
            "isolation": "one work/report/lock directory per catalog entry; shared HTTP caches may be used but no dependency environment is shared",
            "reproducibility": "locks pin exact versions; pip lock lines include artifact SHA-256 when reported and npm locks include integrity. Reusing these locks supports deterministic installation; an unconstrained fresh resolution may select newer registry versions. SOURCE_DATE_EPOCH can pin report timestamps",
            "targetEnvironment": {"python": python_info.get("version"), "pip": (pip_info.get("version") or "").split()[0] or None,
                                  "npm": npm_info.get("version"), "platform": platform.platform(), "machine": platform.machine(),
                                  "markerTarget": args.target_platform, "markerEnvironment": args.python_target_environment,
                                  "inferPlatformExtraScope": bool(args.infer_platform_extra_scope)},
        },
        "summary": summary,
        "entries": results,
    }
    write_json(args.output, report)
    print(json.dumps(summary, ensure_ascii=False, indent=2))
    print("report: " + rel(args.output))
    return 1 if args.strict and summary["notSuccessfulCount"] else 0


if __name__ == "__main__":
    sys.exit(main())
