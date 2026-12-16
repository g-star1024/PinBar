#!/usr/bin/env python3
"""Classify unresolved external SBOM entries using preserved evidence only.

This is an independent round-1 remediation report.  It does not regenerate or
modify the main SBOM, native SBOM, CycloneDX export, provenance ledger, or
catalog.  Source archives and manifests are parsed as data; no upstream code,
package manager resolver, installer, or build script is executed.
"""

from __future__ import annotations

import argparse
import ast
import datetime as dt
import hashlib
import json
import re
import tarfile
from pathlib import Path
from typing import Any, Dict, Iterable, List, Optional, Tuple

try:
    import tomllib
except ModuleNotFoundError:  # pragma: no cover - Python 3.11+ is required.
    tomllib = None  # type: ignore


ROOT = Path(__file__).resolve().parents[2]
VERIFICATION = ROOT / "build/verification"
DEFAULT_OUTPUT = VERIFICATION / "external-sbom-remediation-round1.json"
DEFAULT_EVIDENCE_DIR = ROOT / "build/cli-sbom/remediation/external-round1"
ARCHIVE_DIR = VERIFICATION / "external-provenance-work/source-archives"
TARGET_COUNT = 20

# Manifest members are relative to the single top-level directory in each
# preserved GitHub commit archive.  These are intentionally explicit: no
# recursive "choose whichever manifest looks relevant" heuristic is used.
GIT_MANIFESTS: Dict[str, List[str]] = {
    "public:arcgis-pro": ["pyproject.toml"],
    "public:browser-cdp": ["pyproject.toml"],
    "public:pieces": ["setup.py"],
    "public:suno": ["pyproject.toml"],
    "registry-external:hacker-feeds-cli": ["setup.py", "package.json"],
    "registry-external:magnific": ["pyproject.toml", "package.json", "package-lock.json"],
    "registry-external:openwebui": ["setup.py", "pyproject.toml"],
    "registry-external:palmier": ["pyproject.toml"],
    "registry-external:stata": ["setup.py"],
    "registry-external:ueatelier": ["Tools/UEAtelierCli/pyproject.toml"],
    "registry-external:ve-twini": ["agent-harness/setup.py"],
}

EXISTING_STATIC_GRAPH = {
    "public:arcgis-pro": {
        "packageCount": 2,
        "directCount": 1,
        "closureLevel": "resolved-wheel-dependency-candidates; Windows/arcpy target not established",
        "sourceLink": "install-command-tag-linked",
    },
    "public:browser-cdp": {
        "packageCount": 3,
        "directCount": 1,
        "closureLevel": "candidate cdp-agent-kit root only; not proven to be the installed contrib harness",
        "sourceLink": "catalog-version-tag-only; install subdirectory mismatch",
    },
    "registry-external:ueatelier": {
        "packageCount": 7,
        "directCount": 2,
        "closureLevel": "resolved wheel graph for the tagged Tools/UEAtelierCli manifest; current unpinned install not linked",
        "sourceLink": "catalog-version-tag-only; install ref unpinned",
    },
}

NATIVE = {
    "public:deployhq": {
        "kind": "go",
        "manifestNames": ["go.mod", "go.sum"],
        "graph": "selected MVS modules from native report; not import/linked-binary closure",
    },
    "public:x-twitter-scraper": {
        "kind": "go",
        "manifestNames": ["go.mod", "go.sum"],
        "graph": "selected MVS modules from native report; not import/linked-binary closure",
    },
    "registry-external:clibrowser": {
        "kind": "cargo",
        "manifestNames": ["Cargo.toml", "Cargo.lock"],
        "graph": "Cargo.lock package graph; crate archives not hash-verified",
    },
}

NO_MANIFEST = {
    "public:1password-cli": {
        "classification": "embedded-go-build-info-only",
        "detail": "No source repository or fixed-commit go.mod was established; preserved binary build info names modules but does not identify direct versus transitive dependencies or a complete CGO/asset closure.",
        "owner": "1Password provenance owner / PinBar SBOM integrator",
        "next": "Obtain authoritative source/go.mod for the observed vcs.revision, or explicitly accept build-info as a partial binary inventory and obtain vendor SBOM.",
        "blockers": ["source-repository-and-fixed-go-mod-unavailable", "closed-binary-transitive-sbom-unavailable", "catalog-latest-not-version-bound"],
    },
    "public:android-cli": {
        "classification": "no-pinned-source-or-dependency-manifest",
        "detail": "Only a mutable latest binary observation and static system-library inspection exist; it is not bound to catalog 0.7 and has no source/lock graph.",
        "owner": "Android CLI vendor / PinBar provenance owner",
        "next": "Bind a versioned binary and its digest to catalog 0.7, then obtain the corresponding source lock graph or vendor SBOM; do not infer one from system dynamic libraries.",
        "blockers": ["android-pinned-binary-and-dependency-sbom-missing", "mutable-latest-artifact", "third-party-tap-not-resolved"],
    },
    "public:jimeng": {
        "classification": "embedded-go-build-info-only",
        "detail": "Private main-module build info is preserved, but no authoritative public source/go.mod or complete dependency graph is available and market version metadata is not bound to the binary.",
        "owner": "Jimeng/Dreamina vendor / PinBar release owner",
        "next": "Obtain a version-bound artifact and vendor/source SBOM; keep build info explicitly partial and do not fetch private modules as if public evidence were complete.",
        "blockers": ["jimeng-dependency-sbom-unavailable", "installer-and-binary-version-binding-incomplete", "private-main-module"],
    },
    "public:obsidian-cli": {
        "classification": "proprietary-bundled-binary-no-independent-manifest",
        "detail": "The CLI is bundled with the proprietary desktop application; release metadata does not provide an independent CLI version, binary digest, or dependency graph.",
        "owner": "Obsidian vendor / PinBar commercial-release owner",
        "next": "Resolve redistribution scope first; if retained, obtain a CLI-specific signed artifact and SBOM or inspect an approved release binary under a separate policy.",
        "blockers": ["obsidian-bundled-cli-independent-version-and-sbom-missing", "proprietary-distribution-restriction"],
    },
}

GIT_NEXT = {
    "public:pieces": (
        "PinBar provenance owner then wheel-only SBOM resolver",
        "Pin the unpinned VCS install to the audited commit or a verified release tag, establish catalog-version correspondence, then resolve click and the transitive wheel closure independently.",
        ["install-ref-not-pinned", "catalog-version-to-commit-not-established", "transitive-graph-not-resolved"],
    ),
    "public:suno": (
        "PinBar provenance owner then wheel-only SBOM resolver",
        "Pin the install reference and resolve the five declared Python runtime requirements; preserve the distinction between latest catalog metadata and the audited main-branch snapshot.",
        ["install-ref-not-pinned", "mutable-main-snapshot", "transitive-graph-not-resolved"],
    ),
    "registry-external:hacker-feeds-cli": (
        "Dual Python/Node SBOM owner and upstream maintainer",
        "Pin the wrapper source, then independently resolve both click and the pinned Node package.json/npm closure; the Python wrapper alone is not the complete runtime.",
        ["install-ref-not-pinned", "mutable-main-snapshot", "dual-python-node-runtime", "upstream-npm-lock-absent", "transitive-graph-not-resolved"],
    ),
    "registry-external:magnific": (
        "PinBar SBOM integrator and provenance owner",
        "Normalize/verify the preserved npm lock as a separate Node graph and separately resolve the Python click graph; first bind the snapshot to catalog 0.1.0 and the unpinned install reference.",
        ["install-ref-not-pinned", "mutable-main-snapshot", "dual-python-node-runtime", "python-transitive-graph-not-resolved", "catalog-version-to-commit-not-established"],
    ),
    "registry-external:openwebui": (
        "PinBar provenance owner then wheel-only SBOM resolver",
        "Pin and authenticate the source snapshot, preserve setup.py as the dependency authority (the build-only pyproject has no [project] table), and resolve all five runtime requirements.",
        ["install-ref-not-pinned", "mutable-main-snapshot", "transitive-graph-not-resolved"],
    ),
    "registry-external:palmier": (
        "PinBar provenance owner then wheel-only SBOM resolver",
        "Bind the source snapshot to catalog 0.1.0 and pin the install ref before resolving click; do not use the repository Homepage field as source evidence.",
        ["install-ref-not-pinned", "catalog-version-to-commit-not-established", "transitive-graph-not-resolved"],
    ),
    "registry-external:stata": (
        "PinBar provenance owner / upstream Stata CLI maintainer",
        "Resolve the repository rename and third-party preservation-mirror attribution before treating the commit as authoritative; then pin the install and resolve click/prompt-toolkit.",
        ["non-authoritative-or-mirror-source", "install-ref-not-pinned", "transitive-graph-not-resolved", "commercial-Stata-runtime-boundary"],
    ),
    "registry-external:ve-twini": (
        "PinBar provenance owner then wheel-only SBOM resolver",
        "Pin the agent-harness subdirectory install to an immutable commit and establish catalog 1.0.0 correspondence; resolve click separately from the root scripts' undeclared runtime imports.",
        ["install-ref-not-pinned", "mutable-master-snapshot", "catalog-version-to-commit-not-established", "root-script-dependencies-not-declared-in-harness-manifest", "transitive-graph-not-resolved"],
    ),
}

INITIAL_PROTECTED_HASHES = {
    "build/verification/sbom-resolution-current.json": "e05bfe99be3fd7f494076c0c64d6f0b136d15c123814cf0b42e9d54aa3a49a9a",
    "build/verification/sbom-all-groups-final.json": "dd58c2e78fc9c95e16ce91d1b845224d940ed403021f8a4e9f0f4e8045ed16f1",
    "build/verification/native-sbom.json": "72cce49c8487867b09c59f83ae88eca6945907ba86e715868f4fd485b546376c",
    "build/verification/external-provenance.json": "cf5d07cdf77558fce7534b37636817d7bdeb5d7dbf102225dd2dc69277cd0b69",
}

SOURCE_IDENTITY_ANOMALIES = {
    "public:pieces": {
        "code": "manifest-repository-url-differs-from-install-source",
        "detail": "setup.py declares goddardenoven110907/cli-anything-pieces (extra 'n'), while the install/provenance source is goddardoven110907/cli-anything-pieces. Verify redirect/ownership and source identity before merging.",
    },
    "registry-external:hacker-feeds-cli": {
        "code": "node-package-upstream-repository-differs-from-install-fork",
        "detail": "package.json names Mayandev/hacker-feeds-cli and version 0.5.0, while the Python wrapper install source is collectivewinca/hacker-feeds-cli and wrapper version 1.0.0. Prove the fork/runtime provenance and version binding; do not attribute the Node graph automatically to Mayandev release 0.5.0.",
    },
}


def utc_now() -> str:
    epoch = __import__("os").environ.get("SOURCE_DATE_EPOCH")
    if epoch and epoch.isdigit():
        return dt.datetime.fromtimestamp(int(epoch), dt.timezone.utc).replace(microsecond=0).isoformat()
    return dt.datetime.now(dt.timezone.utc).replace(microsecond=0).isoformat()


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def file_evidence(path: Path) -> Dict[str, Any]:
    if not path.is_file():
        return {"path": path.relative_to(ROOT).as_posix(), "exists": False}
    data = path.read_bytes()
    return {
        "path": path.relative_to(ROOT).as_posix(),
        "exists": True,
        "bytes": len(data),
        "sha256": sha256_bytes(data),
    }


def verify_recorded_hashes(value: Any) -> Dict[str, Any]:
    """Recheck every local path+sha256 evidence tuple in the report tree."""
    verified: Dict[str, str] = {}
    references = 0

    def walk(node: Any) -> None:
        nonlocal references
        if isinstance(node, dict):
            path_value = node.get("path")
            expected = node.get("sha256")
            if isinstance(path_value, str) and isinstance(expected, str) and "://" not in path_value:
                path = Path(path_value)
                if not path.is_absolute():
                    path = ROOT / path
                if not path.is_file():
                    raise ValueError(f"recorded evidence is missing: {path_value}")
                actual = sha256_bytes(path.read_bytes())
                if actual != expected:
                    raise ValueError(f"recorded evidence hash mismatch: {path_value}: {actual} != {expected}")
                if path_value in verified and verified[path_value] != expected:
                    raise ValueError(f"conflicting recorded hashes: {path_value}")
                verified[path_value] = expected
                references += 1
            for child in node.values():
                walk(child)
        elif isinstance(node, list):
            for child in node:
                walk(child)

    walk(value)
    return {"allRecordedLocalEvidenceHashesVerified": True, "hashReferenceCount": references,
            "uniqueFileCount": len(verified), "failures": []}


def write_json(path: Path, value: Any) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(value, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")


def safe_slug(entry_id: str) -> str:
    return re.sub(r"[^A-Za-z0-9._-]+", "_", entry_id)


def setup_requirements(data: bytes, member: str) -> Tuple[Optional[str], Optional[str], List[str], List[str]]:
    tree = ast.parse(data.decode("utf-8"), filename=member)
    constants: Dict[str, Any] = {}
    for node in tree.body:
        if isinstance(node, ast.Assign) and len(node.targets) == 1 and isinstance(node.targets[0], ast.Name):
            try:
                value = ast.literal_eval(node.value)
            except (ValueError, SyntaxError):
                continue
            constants[node.targets[0].id] = value
    name = version = None
    requirements: List[str] = []
    dynamic: List[str] = []
    found = False
    for node in ast.walk(tree):
        if not isinstance(node, ast.Call):
            continue
        function = node.func
        if not ((isinstance(function, ast.Name) and function.id == "setup") or
                (isinstance(function, ast.Attribute) and function.attr == "setup")):
            continue
        found = True
        for keyword in node.keywords:
            if keyword.arg not in {"name", "version", "install_requires"}:
                continue
            try:
                value = ast.literal_eval(keyword.value)
            except (ValueError, SyntaxError):
                if keyword.arg == "install_requires":
                    dynamic.append("install_requires")
                continue
            if keyword.arg == "name" and name is None:
                name = str(value)
            elif keyword.arg == "version" and version is None:
                version = str(value)
            elif keyword.arg == "install_requires" and isinstance(value, (list, tuple)):
                requirements.extend(str(item) for item in value)
    if not found:
        dynamic.append("setup-call-not-found")
    return name, version, requirements, dynamic


def pyproject_requirements(data: bytes) -> Tuple[Optional[str], Optional[str], List[str], Dict[str, List[str]], List[str]]:
    if tomllib is None:
        raise RuntimeError("Python 3.11+ tomllib is required")
    value = tomllib.loads(data.decode("utf-8"))
    project = value.get("project")
    if not isinstance(project, dict):
        return None, None, [], {}, []
    optional_raw = project.get("optional-dependencies") or {}
    optional = {
        str(group): [str(item) for item in values]
        for group, values in optional_raw.items() if isinstance(values, list)
    } if isinstance(optional_raw, dict) else {}
    build = value.get("build-system") or {}
    build_requirements = [str(item) for item in build.get("requires", [])] if isinstance(build, dict) else []
    return (
        project.get("name"), project.get("version"),
        [str(item) for item in project.get("dependencies") or []],
        optional, build_requirements,
    )


def resolve_archive(entry: Dict[str, Any], provenance_entry: Dict[str, Any]) -> Tuple[Path, str, Dict[str, Any]]:
    commit = (provenance_entry.get("source") or {}).get("resolvedCommit")
    if not commit:
        raise ValueError(f"no fixed commit for {entry['id']}")
    matches = sorted(ARCHIVE_DIR.glob(f"*--{commit[:12]}.tar.gz"))
    if len(matches) != 1:
        raise ValueError(f"expected one archive for {entry['id']} {commit[:12]}, found {matches}")
    archive = matches[0]
    observed = sha256_bytes(archive.read_bytes())
    registered = (provenance_entry.get("source") or {}).get("evidenceArchiveSHA256")
    if registered and observed != registered:
        raise ValueError(f"archive hash mismatch for {entry['id']}: {observed} != {registered}")
    return archive, commit, {
        **file_evidence(archive),
        "registeredSHA256": registered,
        "matchesProvenanceRegistration": observed == registered if registered else None,
    }


def read_archive_members(archive: Path, members: Iterable[str]) -> Dict[str, bytes]:
    wanted = set(members)
    output: Dict[str, bytes] = {}
    with tarfile.open(archive, "r:gz") as bundle:
        for info in bundle.getmembers():
            if not info.isfile() or "/" not in info.name:
                continue
            relative = info.name.split("/", 1)[1]
            if relative in wanted:
                extracted = bundle.extractfile(info)
                if extracted is not None:
                    output[relative] = extracted.read()
    missing = wanted - set(output)
    if missing:
        raise ValueError(f"missing archive members: {sorted(missing)}")
    return output


def normalized_npm_lock(data: bytes) -> Dict[str, Any]:
    lock = json.loads(data.decode("utf-8"))
    packages_raw = lock.get("packages")
    if not isinstance(packages_raw, dict):
        raise ValueError("package-lock has no packages object")
    records = []
    for package_path, info in sorted(packages_raw.items()):
        if not isinstance(info, dict):
            continue
        records.append({
            "path": package_path or "<root>",
            "name": info.get("name") or (package_path.rsplit("node_modules/", 1)[-1] if package_path else lock.get("name")),
            "version": info.get("version"),
            "dev": info.get("dev") is True,
            "optional": info.get("optional") is True,
            "resolved": info.get("resolved"),
            "integrity": info.get("integrity"),
        })
    non_root = [item for item in records if item["path"] != "<root>"]
    return {
        "schemaVersion": 1,
        "format": "normalized-npm-package-lock-data",
        "lockfileVersion": lock.get("lockfileVersion"),
        "rootName": lock.get("name"),
        "rootVersion": lock.get("version"),
        "packageRecordCountIncludingRoot": len(records),
        "packageRecordCountExcludingRoot": len(non_root),
        "devFlaggedCount": sum(item["dev"] for item in non_root),
        "optionalFlaggedCount": sum(item["optional"] for item in non_root),
        "scopeNote": "All lock entries, including dev/optional/platform records. This is not one installed runtime closure and was not merged into the main SBOM.",
        "packages": records,
    }


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, default=DEFAULT_OUTPUT)
    parser.add_argument("--evidence-dir", type=Path, default=DEFAULT_EVIDENCE_DIR)
    args = parser.parse_args()

    for relative, expected_hash in INITIAL_PROTECTED_HASHES.items():
        observed_hash = sha256_bytes((ROOT / relative).read_bytes())
        if observed_hash != expected_hash:
            raise ValueError(f"round-1 protected input changed before analysis: {relative}")

    current_path = VERIFICATION / "sbom-resolution-current.json"
    all_groups_path = VERIFICATION / "sbom-all-groups-final.json"
    native_path = VERIFICATION / "native-sbom.json"
    provenance_path = VERIFICATION / "external-provenance.json"
    current = json.loads(current_path.read_text(encoding="utf-8"))
    all_groups = json.loads(all_groups_path.read_text(encoding="utf-8"))
    native = json.loads(native_path.read_text(encoding="utf-8"))
    provenance = json.loads(provenance_path.read_text(encoding="utf-8"))
    current_entries = {item["id"]: item for item in current["entries"]}
    all_entries = {item["id"]: item for item in all_groups["entries"]}
    native_entries = {item["id"]: item for item in native["entries"]}
    provenance_entries = {item["id"]: item for item in provenance["entries"]}

    targets = [entry for entry in current["entries"] if entry.get("status") in {"unresolved-external-source", "resolution-failed"}]
    expected = set(GIT_MANIFESTS) | set(NATIVE) | set(NO_MANIFEST) | {"public:generate-veo-video", "hkuds:videocaptioner"}
    if len(current["entries"]) != 107 or len(targets) != TARGET_COUNT or {item["id"] for item in targets} != expected:
        raise ValueError(f"target scope mismatch: entries={len(current['entries'])}, targets={len(targets)}, missing={expected - {i['id'] for i in targets}}")

    evidence_files = [
        "build/verification/sbom-resolution-current.json",
        "build/verification/sbom-all-groups-final.json",
        "build/verification/native-sbom.json",
        "build/verification/external-provenance.json",
        "build/verification/sbom-remediation-final-static-git.json",
        "build/verification/sbom-remediation-videocaptioner-registry.json",
        "build/verification/sbom-remediation-videocaptioner-fresh.json",
        "build/verification/sbom-remediation-videocaptioner.json",
        "build/verification/veo-0.2.5-reconciliation.json",
        "build/verification/sbom-remediation-unresolved-classified.json",
        "build/cli-sbom/all-groups/entries/hkuds_unimol_tools-293a19b32a/pip.log",
        "Resources/CLIAnything/harnesses/unimol_tools/agent-harness/pyproject.toml",
    ]
    input_evidence = [file_evidence(ROOT / path) for path in evidence_files]

    final_static_path = VERIFICATION / "sbom-remediation-final-static-git.json"
    final_static = json.loads(final_static_path.read_text(encoding="utf-8"))
    static_entries = {item["id"]: item for item in final_static["entries"]}
    veo_reconciliation_path = VERIFICATION / "veo-0.2.5-reconciliation.json"
    veo = json.loads(veo_reconciliation_path.read_text(encoding="utf-8"))
    video_registry_path = VERIFICATION / "sbom-remediation-videocaptioner-registry.json"

    records: List[Dict[str, Any]] = []
    for entry in targets:
        entry_id = entry["id"]
        prov = provenance_entries.get(entry_id, {})
        source = prov.get("source") or {}
        install = prov.get("install") or {}
        item: Dict[str, Any] = {
            "id": entry_id,
            "name": entry.get("name"),
            "catalogVersion": entry.get("catalogVersion"),
            "currentStatus": entry.get("status"),
            "currentErrorCodes": [error.get("code") for error in entry.get("errors", [])],
            "mainSBOMStatusChanged": False,
            "sourceReference": {
                "repository": source.get("repository"),
                "subdirectory": source.get("subdirectory"),
                "requestedRef": source.get("requestedRef"),
                "resolvedCommit": source.get("resolvedCommit"),
                "resolutionBasis": source.get("basis"),
                "linkedToCurrentVcsInstall": source.get("linkedToCurrentVcsInstall"),
                "linkedToCurrentInstallReference": source.get("linkedToCurrentInstallReference"),
                "installCommand": install.get("command"),
                "installReferencePinned": install.get("installReferencePinned"),
            },
            "independentEvidence": [],
            "staticDirectDependencies": {
                "available": False,
                "fixedCommit": None,
                "manifests": [],
                "directRequirements": [],
                "dynamicOrUnparsedRequirements": [],
                "completeTransitiveGraphEstablished": False,
            },
            "blockers": [],
            "nextAction": {},
        }

        if entry_id in NO_MANIFEST:
            config = NO_MANIFEST[entry_id]
            item["classification"] = config["classification"]
            item["classificationDetail"] = config["detail"]
            item["blockers"] = [{"code": code} for code in config["blockers"]]
            item["nextAction"] = {"owner": config["owner"], "action": config["next"]}
            native_entry = native_entries.get(entry_id)
            if native_entry:
                item["independentEvidence"].append({
                    "kind": "native-sbom-entry",
                    **file_evidence(native_path),
                    "jsonPointer": f"/entries/{native['entries'].index(native_entry)}",
                    "packageRecordCount": native_entry.get("packageCount"),
                    "limitation": "Partial embedded build-info/binary evidence only; not a complete source or linked-binary SBOM.",
                })
                for manifest in native_entry.get("sourceReportFiles", []):
                    item["independentEvidence"].append({
                        "kind": "preserved-native-build-info",
                        "path": manifest.get("path"),
                        "sha256": manifest.get("sha256"),
                        "bytes": manifest.get("bytes"),
                    })

        elif entry_id in NATIVE:
            config = NATIVE[entry_id]
            native_entry = native_entries[entry_id]
            item["classification"] = "native-package-graph-existing"
            item["classificationDetail"] = config["graph"]
            item["staticDirectDependencies"]["available"] = True
            item["staticDirectDependencies"]["fixedCommit"] = source.get("resolvedCommit")
            item["staticDirectDependencies"]["completeTransitiveGraphEstablished"] = True
            direct = [
                f"{package['name']}@{package['version']}"
                for package in native_entry.get("packages", [])
                if package.get("direct") is True and package.get("relationship") != "root"
            ]
            item["staticDirectDependencies"]["directRequirements"] = direct
            item["staticDirectDependencies"]["basis"] = "Exact selected/locked versions recorded by native SBOM; source ranges remain in the manifests."
            for manifest in native_entry.get("manifests", []):
                item["staticDirectDependencies"]["manifests"].append({
                    "kind": manifest.get("kind"),
                    "path": manifest.get("path"),
                    "sha256": manifest.get("sha256"),
                    "bytes": manifest.get("bytes"),
                    "exists": manifest.get("exists"),
                })
            item["independentEvidence"].append({
                "kind": "native-sbom-entry",
                **file_evidence(native_path),
                "jsonPointer": f"/entries/{native['entries'].index(native_entry)}",
                "packageRecordCount": native_entry.get("packageCount"),
                "directDependencyCountExcludingRoot": len(direct),
            })
            for manifest in native_entry.get("sourceReportFiles", []):
                item["independentEvidence"].append({
                    "kind": "native-source-manifest",
                    "path": manifest.get("path"),
                    "sha256": manifest.get("sha256"),
                    "bytes": manifest.get("bytes"),
                })
            blockers = [blocker.get("code") for blocker in native_entry.get("blockers", [])]
            item["blockers"] = [{"code": code} for code in blockers]
            item["nextAction"] = {
                "owner": "PinBar SBOM integrator / upstream maintainer",
                "action": "Reconcile the listed native lock/checksum and version-binding blockers before merging; keep Go/Cargo records in their native ecosystem and do not relabel them pip/npm.",
            }

        elif entry_id == "public:generate-veo-video":
            item["classification"] = "independent-reconstructed-0.2.5-graph-existing"
            item["classificationDetail"] = "The 38-package reconstructed release-time uv graph applies only to separately verified 0.2.5 source commits. It is reproducible candidate resolution under a time cutoff, not a preserved upstream lock or proof of original exact resolution."
            item["sourceReference"]["catalogApplicableCommit"] = veo["versionAuthority"]["pinnedSourceCommit"]
            item["sourceReference"]["versionBumpCommit"] = veo["versionAuthority"]["versionBumpCommit"]
            item["sourceReference"]["nonSubstitution"] = veo["nonSubstitution"]
            pyproject = ROOT / veo["evidence"]["pyproject"]["path"]
            py_data = pyproject.read_bytes()
            name, version, requirements, optional, build_reqs = pyproject_requirements(py_data)
            item["staticDirectDependencies"] = {
                "available": True,
                "fixedCommit": veo["versionAuthority"]["pinnedSourceCommit"],
                "manifests": [{**file_evidence(pyproject), "memberPath": "pyproject.toml"}],
                "rootName": name,
                "rootVersion": version,
                "directRequirements": requirements,
                "optionalGroups": optional,
                "buildRequirements": build_reqs,
                "dynamicOrUnparsedRequirements": [],
                "completeTransitiveGraphEstablished": True,
                "transitiveGraphQualification": "Reconstructed uv lock/SBOM, including uv groups and markers; not one platform runtime closure and not upstream-original exact resolution.",
            }
            item["independentEvidence"] = [
                {"kind": "veo-0.2.5-reconciliation", **file_evidence(veo_reconciliation_path)},
                {"kind": "reconstructed-uv-lock", **file_evidence(ROOT / veo["dependencyResolution"]["reconstructedLock"]["path"]),
                 "reproduction": veo["dependencyResolution"]["reproductionCheckResult"]},
                {"kind": "reconstructed-sbom", **file_evidence(ROOT / veo["dependencyResolution"]["sbom"]["path"]),
                 "packageRecordCount": veo["dependencyResolution"]["packageCount"]},
            ]
            wrong_lock = next((m for m in native_entries[entry_id].get("manifests", []) if m.get("kind") == "uv-lock"), None)
            if wrong_lock:
                item["excludedEvidence"] = [{
                    "kind": "wrong-version-0.4.0-uv-lock",
                    "path": wrong_lock.get("path"),
                    "sha256": wrong_lock.get("sha256"),
                    "reason": "Audited snapshot b5904c569adf is 0.4.0 and must not substitute for catalog 0.2.5.",
                }]
            item["blockers"] = [{"code": blocker["code"], "detail": blocker["message"]} for blocker in veo.get("blockers", [])]
            item["blockers"].append({"code": "reconstructed-graph-not-yet-merged-and-not-upstream-original"})
            item["nextAction"] = {
                "owner": "PinBar SBOM integrator / release provenance owner",
                "action": "Carry the separately labelled 0.2.5 reconstruction into the next integration decision; preserve cutoff/reproduction limitations and never map the 0.4.0 graph to 0.2.5.",
            }

        elif entry_id == "hkuds:videocaptioner":
            item["classification"] = "wheel-only-no-build-artifact-blocked"
            item["classificationDetail"] = "The local harness declarations are readable, but examined videocaptioner 1.4.0-1.4.2 releases do not yield a compatible Python 3.12 wheel-only resolution: GPUtil 1.4.0 is sdist-only and langdetect 1.0.9 has only a py2-none-any wheel plus sdist. 1.4.2 also makes formerly GUI-extra dependencies unconditional."
            setup_path = ROOT / "Vendor/CLI-Anything/harnesses/videocaptioner/agent-harness/setup.py"
            name, version, requirements, dynamic = setup_requirements(setup_path.read_bytes(), "setup.py")
            item["staticDirectDependencies"] = {
                "available": True,
                "fixedCommit": None,
                "basis": "current vendored harness, not a fixed external commit",
                "manifests": [file_evidence(setup_path)],
                "rootName": name,
                "rootVersion": version,
                "directRequirements": requirements,
                "dynamicOrUnparsedRequirements": dynamic,
                "completeTransitiveGraphEstablished": False,
            }
            item["independentEvidence"] = [
                {"kind": "pypi-artifact-and-requirement-metadata", **file_evidence(video_registry_path)},
                {"kind": "fresh-resolution-failure-report", **file_evidence(VERIFICATION / "sbom-remediation-videocaptioner-fresh.json")},
                {"kind": "locked-replay-missing-report", **file_evidence(VERIFICATION / "sbom-remediation-videocaptioner.json")},
            ]
            registry = json.loads(video_registry_path.read_text(encoding="utf-8"))
            item["blockers"] = [{"code": blocker["code"], "detail": blocker["detail"]} for blocker in registry.get("blockers", [])]
            item["nextAction"] = {
                "owner": "VideoCaptioner upstream maintainer / PinBar dependency policy owner",
                "action": "Obtain Python-3-compatible wheels or reviewed fixed source artifacts and a pinned compatible release set; any sdist/build execution or requirement removal requires a separate explicit policy decision. Do not silently substitute versions.",
            }

        elif entry_id in GIT_MANIFESTS:
            archive, commit, archive_evidence = resolve_archive(entry, prov)
            members = GIT_MANIFESTS[entry_id]
            contents = read_archive_members(archive, members)
            entry_dir = args.evidence_dir / safe_slug(entry_id) / commit
            copied_manifests = []
            direct: List[str] = []
            optional: Dict[str, List[str]] = {}
            build_requirements: List[str] = []
            dynamic: List[str] = []
            root_name = root_version = None
            for member in members:
                data = contents[member]
                digest = sha256_bytes(data)
                prior_path: Optional[Path] = None
                if entry_id in EXISTING_STATIC_GRAPH:
                    candidate = ROOT / "build/cli-sbom/remediation/source-manifests"
                    matches = list(candidate.glob(f"*/{commit}/{member}"))
                    if len(matches) == 1 and matches[0].is_file():
                        prior_path = matches[0]
                        if sha256_bytes(prior_path.read_bytes()) != digest:
                            raise ValueError(f"prior manifest differs from archive: {prior_path}")
                if prior_path is not None:
                    output_path = prior_path
                    disposition = "verified-existing-independent-copy"
                else:
                    output_path = entry_dir / member
                    output_path.parent.mkdir(parents=True, exist_ok=True)
                    output_path.write_bytes(data)
                    disposition = "new-fixed-commit-copy"
                evidence = {
                    **file_evidence(output_path),
                    "memberPath": member,
                    "sourceArchivePath": archive_evidence["path"],
                    "sourceArchiveSHA256": archive_evidence["sha256"],
                    "origin": f"{source.get('repository')}/raw/{commit}/{member}",
                    "disposition": disposition,
                }
                copied_manifests.append(evidence)
                if member.endswith("pyproject.toml"):
                    name, version, reqs, groups, builds = pyproject_requirements(data)
                    if name and root_name is None:
                        root_name, root_version = name, version
                    direct.extend(reqs)
                    for group, values in groups.items():
                        optional.setdefault(group, []).extend(values)
                    build_requirements.extend(builds)
                elif member.endswith("setup.py"):
                    name, version, reqs, dyn = setup_requirements(data, member)
                    if name and root_name is None:
                        root_name, root_version = name, version
                    direct.extend(reqs)
                    dynamic.extend(dyn)
                elif member == "package.json":
                    package = json.loads(data.decode("utf-8"))
                    if root_name is None:
                        root_name, root_version = package.get("name"), package.get("version")
                    for name, constraint in (package.get("dependencies") or {}).items():
                        direct.append(f"npm:{name}@{constraint}")
                    for name, constraint in (package.get("devDependencies") or {}).items():
                        optional.setdefault("npm-dev", []).append(f"npm:{name}@{constraint}")
                elif member == "package-lock.json":
                    # Parsed below only for magnific; do not treat the lock as
                    # a declaration of direct dependencies.
                    pass

            item["staticDirectDependencies"] = {
                "available": not dynamic,
                "fixedCommit": commit,
                "rootName": root_name,
                "rootVersion": root_version,
                "manifests": copied_manifests,
                "directRequirements": direct,
                "optionalGroups": optional,
                "buildRequirements": build_requirements,
                "dynamicOrUnparsedRequirements": dynamic,
                "completeTransitiveGraphEstablished": entry_id in EXISTING_STATIC_GRAPH,
                "sourceArchive": archive_evidence,
            }
            item["independentEvidence"].append({
                "kind": "fixed-commit-source-archive",
                **archive_evidence,
                "resolvedCommit": commit,
            })
            if entry_id in EXISTING_STATIC_GRAPH:
                config = EXISTING_STATIC_GRAPH[entry_id]
                resolved_entry = static_entries[entry_id]
                locks = resolved_entry.get("locks", [])
                report_paths = [ev for ev in resolved_entry.get("evidence", []) if ev.get("kind") == "pip-dry-run-report"]
                item["classification"] = "reconstructed-wheel-graph-existing-with-link-or-target-blockers"
                item["classificationDetail"] = config["closureLevel"]
                item["independentEvidence"].append({
                    "kind": "existing-static-git-reconstruction-report",
                    **file_evidence(final_static_path),
                    "jsonPointer": f"/entries/{final_static['entries'].index(resolved_entry)}",
                    "packageRecordCount": config["packageCount"],
                    "directCount": config["directCount"],
                    "sourceLink": config["sourceLink"],
                })
                for lock in locks:
                    item["independentEvidence"].append({"kind": "verified-pip-lock", **lock})
                for evidence in report_paths:
                    item["independentEvidence"].append({"kind": evidence.get("kind"), **{k: v for k, v in evidence.items() if k != "kind"}})
                for error in resolved_entry.get("errors", []):
                    if error.get("code") != "external-source-not-resolvable-without-build-execution":
                        item["blockers"].append({"code": error.get("code"), "detail": error.get("message")})
                item["blockers"].append({"code": "independent-reconstruction-not-merged-into-main-runtime-sbom"})
                item["nextAction"] = {
                    "owner": "PinBar SBOM/provenance integrator and target-runtime owner",
                    "action": "Review the preserved reconstruction and its active blockers; merge only after install-source identity and target scope are accepted. Do not count lock verification alone as source-link closure.",
                }
            else:
                owner, action, blockers = GIT_NEXT[entry_id]
                has_npm_lock = any(member.endswith("package-lock.json") for member in members)
                if has_npm_lock:
                    lock_member = next(member for member in members if member.endswith("package-lock.json"))
                    lock_data = contents[lock_member]
                    normalized = normalized_npm_lock(lock_data)
                    graph_path = entry_dir / "npm-lock-graph.json"
                    write_json(graph_path, normalized)
                    item["classification"] = "static-direct-manifests-plus-exact-upstream-npm-lock"
                    item["classificationDetail"] = "Python and Node declarations were read statically; the preserved npm lock yields exact package records, but the Python transitive graph and install-to-catalog identity remain open."
                    item["independentEvidence"].append({
                        "kind": "normalized-upstream-npm-lock",
                        **file_evidence(graph_path),
                        "packageRecordCountExcludingRoot": normalized["packageRecordCountExcludingRoot"],
                        "devFlaggedCount": normalized["devFlaggedCount"],
                        "optionalFlaggedCount": normalized["optionalFlaggedCount"],
                    })
                else:
                    item["classification"] = "static-direct-manifest-only"
                    item["classificationDetail"] = "Direct runtime declarations and fixed-commit manifest bytes are preserved; no complete exact-version transitive graph was reconstructed in this round."
                item["blockers"] = [{"code": code} for code in blockers]
                if entry_id in SOURCE_IDENTITY_ANOMALIES:
                    anomaly = SOURCE_IDENTITY_ANOMALIES[entry_id]
                    item["sourceIdentityAnomaly"] = anomaly
                    item["blockers"].append({"code": anomaly["code"], "detail": anomaly["detail"]})
                item["blockers"].append({"code": "main-status-unchanged-until-exact-version-graph-and-source-identity-review"})
                item["nextAction"] = {"owner": owner, "action": action}
        else:
            raise ValueError(f"unclassified target {entry_id}")

        records.append(item)

    unimol_current = current_entries["hkuds:unimol_tools"]
    unimol_all = all_entries["hkuds:unimol_tools"]
    unimol_pyproject = ROOT / "Resources/CLIAnything/harnesses/unimol_tools/agent-harness/pyproject.toml"
    _, _, runtime, optional, _ = pyproject_requirements(unimol_pyproject.read_bytes())
    unimol_log = ROOT / "build/cli-sbom/all-groups/entries/hkuds_unimol_tools-293a19b32a/pip.log"
    unimol_note = {
        "id": "hkuds:unimol_tools",
        "inTargetCount": False,
        "scopeNote": "Adjacent all-groups evidence only; this entry is not one of the 19 unresolved-external-source records or the videocaptioner failure and was not added to/removed from the 107-item scope.",
        "currentRuntimeStatus": unimol_current.get("status"),
        "allGroupsStatus": unimol_all.get("status"),
        "runtimeRequirements": runtime,
        "optionalGroups": optional,
        "failingConstraint": "optional extra backend requests unimol_tools>=1.0.0; existing pip evidence lists available releases only through 0.1.6. This is not a package named backend>=1.0.0.",
        "evidence": [file_evidence(unimol_pyproject), file_evidence(unimol_log), file_evidence(all_groups_path)],
        "upstreamCodeExecuted": False,
        "mainStatusChanged": False,
    }

    classification_counts: Dict[str, int] = {}
    for item in records:
        classification_counts[item["classification"]] = classification_counts.get(item["classification"], 0) + 1
    git_python_ids = set(GIT_MANIFESTS)
    package_graph_ids = {
        "public:deployhq", "public:x-twitter-scraper", "registry-external:clibrowser",
        "public:arcgis-pro", "public:browser-cdp", "registry-external:ueatelier",
        "public:generate-veo-video",
    }
    build_info_only_ids = {"public:1password-cli", "public:jimeng"}
    no_manifest_ids = set(NO_MANIFEST)
    static_true = [item["id"] for item in records if item["id"] != "hkuds:videocaptioner" and item["staticDirectDependencies"]["available"]]
    for item in records:
        entry_id = item["id"]
        item["evidenceFlags"] = {
            "hasIndependentNativeOrReconstructedPackageGraph": entry_id in package_graph_ids,
            "hasOnlyEmbeddedBuildInfo": entry_id in build_info_only_ids,
            "canStaticallyReadDirectDeclarations": item["staticDirectDependencies"]["available"],
            "hasFixedCommitDirectManifest": entry_id in static_true,
            "hasCompleteExactVersionTransitiveGraph": item["staticDirectDependencies"]["completeTransitiveGraphEstablished"],
            "hasTargetRuntimeOrLinkedBinaryClosure": False,
            "mainStatusChangeRecommendedNow": False,
        }
    summary = {
        "targetCount": len(records),
        "currentStatusCounts": {
            "unresolved-external-source": sum(item["currentStatus"] == "unresolved-external-source" for item in records),
            "resolution-failed": sum(item["currentStatus"] == "resolution-failed" for item in records),
        },
        "classificationCounts": dict(sorted(classification_counts.items())),
        "independentNativeOrReconstructedPackageGraphCount": len(package_graph_ids),
        "independentPackageGraphIds": sorted(package_graph_ids),
        "embeddedBuildInfoOnlyCount": len(build_info_only_ids),
        "upstreamNpmLockNormalizedThisRoundCount": 1,
        "fixedCommitStaticDirectDependenciesAvailableCount": len(static_true),
        "fixedCommitStaticDirectDependenciesIds": sorted(static_true),
        "gitPythonSourceCount": len(git_python_ids),
        "gitPythonSourceWithDirectManifestCount": sum(
            item["id"] in git_python_ids and item["staticDirectDependencies"]["available"] for item in records
        ),
        "existingReconstructedGitGraphCount": len(EXISTING_STATIC_GRAPH),
        "newStaticManifestEvidenceEntryCount": len(git_python_ids - set(EXISTING_STATIC_GRAPH)),
        "noSourceManifestOrClosedBundledCount": len(no_manifest_ids),
        "wheelOnlyNoBuildFailureCount": 1,
        "mainSBOMStatusChanges": 0,
        "note": "Counts are intentionally non-additive across evidence types: static direct declarations do not imply a transitive graph, and the normalized npm lock covers only the Node side of magnific. Seven entries have native/reconstructed package records; 1Password and jimeng have only embedded build info; magnific additionally has an exact upstream npm lock normalized in this round.",
    }

    report = {
        "schemaVersion": 1,
        "generatedAt": utc_now(),
        "scope": {
            "fullCatalogEntryCount": len(current["entries"]),
            "selectedTargetCount": len(records),
            "targetDefinition": "all 19 current unresolved-external-source entries plus hkuds:videocaptioner, the single current resolution-failed entry",
            "scopeWasNotNarrowed": True,
            "full107EntryScopePreserved": True,
            "mainSBOMWasNotRegenerated": True,
            "excludedAdjacentNote": "hkuds:unimol_tools is documented separately because its optional backend extra fails only in the all-groups run; it is not counted as a 20th target.",
        },
        "methodology": {
            "execution": "Read existing JSON/log evidence and preserved GitHub source archives; parse TOML/AST-literal setup.py/package.json/package-lock.json as data. No network, clone, install, resolver invocation, upstream import, build, or test execution.",
            "statusRule": "Main statuses remain untouched. Direct requirement ranges, source snapshots, reconstructed candidate locks, and partial build info are not sufficient to mark the corresponding main entry resolved without exact-version dependency evidence and source-identity review.",
            "hashRule": "Every newly copied manifest is SHA-256 hashed; source archive bytes are checked against external-provenance.json when a registered archive hash exists. Existing report/lock hashes are recorded without rewriting those files.",
            "evidenceBoundary": "Native Go/Cargo and reconstructed uv/pip/npm records are separate evidence, not a merged CycloneDX or proof of import/linked-binary/runtime-platform closure.",
        },
        "generator": file_evidence(Path(__file__).resolve()),
        "summary": summary,
        "inputEvidence": input_evidence,
        "entries": records,
        "adjacentEvidenceNotRescoped": unimol_note,
        "protectedFilesNotModified": [
            "build/verification/sbom-resolution-current.json",
            "build/verification/sbom-all-groups-final.json",
            "build/verification/native-sbom.json",
            "build/verification/external-provenance.json",
            "build/verification/cli-sbom.cdx.json",
            "build/verification/compliance-ledger.json",
            "Resources/CLIAnything/catalog.json",
        ],
        "protectedFileEvidence": [
            file_evidence(ROOT / path) for path in [
                "build/verification/sbom-resolution-current.json",
                "build/verification/sbom-all-groups-final.json",
                "build/verification/native-sbom.json",
                "build/verification/external-provenance.json",
                "build/verification/cli-sbom.cdx.json",
                "build/verification/compliance-ledger.json",
                "Resources/CLIAnything/catalog.json",
            ]
        ],
        "reproduction": {
            "command": "python3.12 Tools/cli-audit/external_sbom_round1.py",
            "defaultOutput": DEFAULT_OUTPUT.relative_to(ROOT).as_posix(),
            "defaultEvidenceDir": args.evidence_dir.relative_to(ROOT).as_posix(),
        },
    }
    report["verification"] = verify_recorded_hashes(report)
    write_json(args.output, report)
    print(json.dumps(summary, ensure_ascii=False, indent=2))
    print(json.dumps(report["verification"], ensure_ascii=False))
    print(f"wrote {args.output.relative_to(ROOT)}")


if __name__ == "__main__":
    main()
