#!/usr/bin/env python3
"""Export resolved PinBar CLI dependency evidence as CycloneDX 1.5 JSON.

This is an evidence SBOM, not a claim of completeness or legal approval.
Unresolved entries are listed as components with resolution status and errors
but without fabricated versions/hashes. Commercial-excluded roots are never
listed as included App components.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import uuid
from collections import defaultdict
from pathlib import Path
from typing import Any, Dict, Iterable, List, Optional, Tuple

from audit import PINNED_COMMIT, read_json, sha256


def purl(package: Dict[str, Any], ecosystem: str) -> Optional[str]:
    name = package.get("name")
    version = package.get("version")
    if not name or not version:
        return None
    if ecosystem == "npm" or str(name).startswith("@"):
        if str(name).startswith("@") and "/" in name:
            scope, simple = str(name).split("/", 1)
            return f"pkg:npm/{scope.lstrip('@')}%2F{simple}@{version}"
        return f"pkg:npm/{name}@{version}"
    if ecosystem == "cargo":
        return f"pkg:cargo/{name}@{version}"
    if ecosystem in {"go", "go-build-info"}:
        return f"pkg:golang/{str(name).lstrip('/')}@{version}"
    normalized = str(name).replace("_", "-").lower()
    return f"pkg:pypi/{normalized}@{version}"


def declared_licenses(package: Dict[str, Any]) -> List[Dict[str, Any]]:
    doc = package.get("license") or {}
    values: List[str] = []
    if doc.get("declared"):
        values.append(str(doc["declared"]))
    values.extend(str(x) for x in doc.get("spdxCandidates") or [])
    values.extend(str(x) for x in package.get("licenseDeclaration") or [])
    result = []
    seen = set()
    for value in values:
        if value in seen or not value:
            continue
        seen.add(value)
        # Registry declarations and pattern candidates are assertions, not
        # concluded licenses. CycloneDX expression still preserves that text.
        result.append({"expression": value})
    return result


def component_key(package: Dict[str, Any], ecosystem: str) -> Tuple[str, Optional[str], Optional[str]]:
    artifact = package.get("artifact") or {}
    digest = (artifact.get("hashes") or {}).get("sha256") or artifact.get("integrity")
    return (ecosystem, str(package.get("canonicalName") or package.get("name") or ""), str(package.get("version") or ""), digest)


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--catalog", default="Vendor/CLI-Anything/catalog.json")
    parser.add_argument("--sbom", default="build/verification/sbom-resolution-current.json")
    parser.add_argument("--native-sbom", default="build/verification/native-sbom.json")
    parser.add_argument("--veo-reconciliation", default="build/verification/veo-0.2.5-reconciliation.json")
    parser.add_argument("--veo-sbom", default="build/cli-sbom/remediation/veo-0.2.5/veo-0.2.5-sbom.json")
    parser.add_argument("--output", default="build/verification/cli-sbom.cdx.json")
    args = parser.parse_args()
    catalog = read_json(Path(args.catalog))
    report = read_json(Path(args.sbom))
    entries = {row["id"]: row for row in catalog.get("entries") or []}
    excluded = {eid for eid, row in entries.items() if row.get("distributionExcluded")}

    components: Dict[Tuple[Any, ...], Dict[str, Any]] = {}
    used_by: Dict[Tuple[Any, ...], set] = defaultdict(set)
    root_for_entry: Dict[str, List[Tuple[Any, ...]]] = defaultdict(list)
    unresolved: List[Dict[str, Any]] = []
    quarantined_native_entries: List[Dict[str, Any]] = []
    reconstructed_entry_ids: set = set()

    for entry in report.get("entries") or []:
        eid = entry.get("id")
        if not eid or eid in excluded:
            continue
        ecosystem = entry.get("ecosystem") or "unknown"
        for package in entry.get("packages") or []:
            if not package.get("name"):
                continue
            key = component_key(package, ecosystem)
            used_by[key].add(eid)
            if package.get("relationship") == "root":
                root_for_entry[eid].append(key)
            if key in components:
                continue
            artifact = package.get("artifact") or {}
            digest = (artifact.get("hashes") or {}).get("sha256") or artifact.get("integrity")
            hashes = []
            for algorithm, value in (artifact.get("hashes") or {}).items():
                alg = {"sha256": "SHA-256", "sha512": "SHA-512", "sha1": "SHA-1"}.get(algorithm.lower())
                if alg and value:
                    hashes.append({"alg": alg, "content": value})
            if artifact.get("integrity", "").startswith("sha512-"):
                # npm integrity is base64, whereas CycloneDX content is hex.
                import base64
                try:
                    raw = base64.b64decode(artifact["integrity"].split("-", 1)[1])
                    hashes.append({"alg": "SHA-512", "content": raw.hex()})
                except Exception:
                    pass
            purl_value = purl(package, ecosystem)
            artifact_suffix = f":{digest[:16]}" if digest else ""
            bom_ref = f"pinbar:{ecosystem}:{package.get('canonicalName') or package.get('name')}@{package.get('version') or 'unresolved'}{artifact_suffix}"
            component: Dict[str, Any] = {
                "type": "library",
                "bom-ref": bom_ref,
                "name": package.get("name"),
                "version": package.get("version") or "unresolved",
                "scope": "required" if package.get("dev") is not True else "excluded",
                "purl": purl_value,
                "hashes": hashes,
                "licenses": declared_licenses(package),
                "properties": [
                    {"name": "pinbar:resolution-status", "value": str(package.get("status") or entry.get("status") or "unknown")},
                    {"name": "pinbar:relationship", "value": str(package.get("relationship") or "unknown")},
                    {"name": "pinbar:license-verification", "value": str((package.get("license") or {}).get("legalVerification") or "not-performed")},
                ],
            }
            if artifact.get("url") or artifact.get("resolved"):
                component["externalReferences"] = [{
                    "type": "distribution",
                    "url": artifact.get("url") or artifact.get("resolved"),
                }]
            components[key] = component
        if entry.get("status") != "resolved":
            unresolved.append({
                "id": eid,
                "status": entry.get("status"),
                "errors": [{"code": e.get("code"), "message": str(e.get("message") or "")[:1000]} for e in entry.get("errors") or []],
            })

    native_path = Path(args.native_sbom)
    native_report = read_json(native_path) if native_path.is_file() else {"entries": []}
    for entry in native_report.get("entries") or []:
        eid = entry.get("id")
        if not eid or eid in excluded:
            continue
        native_summary = entry.get("nativeSummary") or {}
        uv_summary = native_summary.get("uv") or {}
        audited_snapshot_version = native_summary.get("auditedSnapshotVersion") or uv_summary.get("auditedSnapshotVersion")
        catalog_version = native_summary.get("catalogVersion") or uv_summary.get("catalogVersion") or entry.get("catalogVersion")
        if audited_snapshot_version and catalog_version and audited_snapshot_version != catalog_version:
            quarantined_native_entries.append({
                "id": eid,
                "catalogVersion": catalog_version,
                "auditedSnapshotVersion": audited_snapshot_version,
                "packageCountExcludedFromCurrentVersionBom": len(entry.get("packages") or []),
                "reason": "Dependency graph belongs to a different snapshot version and must not be represented as the catalog release.",
            })
            continue
        for package in entry.get("packages") or []:
            name = package.get("name")
            version = package.get("version")
            if not name or not version:
                continue
            ecosystem = package.get("ecosystem") or "native"
            source = package.get("source") or {}
            normalized = {
                "name": name,
                "canonicalName": name,
                "version": version,
                "relationship": package.get("relationship"),
                "status": package.get("licenseStatus") or "native-evidence",
                "artifact": {
                    "hashes": {"sha256": source.get("checksum")} if source.get("checksum") else {},
                    "url": source.get("url") or source.get("locator"),
                },
                "licenseDeclaration": package.get("licenseDeclaration") or [],
                "license": {"legalVerification": package.get("licenseStatus") or "not-performed"},
            }
            key = component_key(normalized, ecosystem)
            used_by[key].add(eid)
            if key in components:
                continue
            hashes = [{"alg": "SHA-256", "content": source["checksum"]}] if source.get("checksum") else []
            suffix = f":{source['checksum'][:16]}" if source.get("checksum") else ""
            relationship = str(package.get("relationship") or "unknown")
            bom_ref = f"pinbar:{ecosystem}:{name}@{version}{suffix}:{relationship}"
            components[key] = {
                "type": "library",
                "bom-ref": bom_ref,
                "name": name,
                "version": version,
                "scope": "required",
                "purl": purl(normalized, ecosystem),
                "hashes": hashes,
                "licenses": declared_licenses(normalized),
                "properties": [
                    {"name": "pinbar:resolution-status", "value": str(package.get("licenseStatus") or "native-lock-evidence")},
                    {"name": "pinbar:relationship", "value": str(package.get("relationship") or "unknown")},
                    {"name": "pinbar:license-verification", "value": str(package.get("licenseStatus") or "not-performed")},
                    {"name": "pinbar:artifact-bytes-verified", "value": str(bool(source.get("artifactBytesDownloadedAndVerified"))).lower()},
                    {"name": "pinbar:source-kind", "value": str(source.get("kind") or "unknown")},
                ],
            }

    reconciliation_path = Path(args.veo_reconciliation)
    veo_sbom_path = Path(args.veo_sbom)
    if reconciliation_path.is_file() and veo_sbom_path.is_file():
        reconciliation = read_json(reconciliation_path)
        veo = read_json(veo_sbom_path)
        veo_id = veo.get("entryId")
        expected_sbom = (((reconciliation.get("dependencyResolution") or {}).get("sbom") or {}))
        if veo_id != "public:generate-veo-video" or veo.get("version") != "0.2.5":
            raise ValueError("Veo reconstruction identity/version mismatch; refusing BOM export")
        if expected_sbom.get("sha256") != sha256(veo_sbom_path):
            raise ValueError("Veo reconstruction SBOM hash does not match reconciliation report; refusing BOM export")
        reconstructed_entry_ids.add(veo_id)
        for package in veo.get("packages") or []:
            name = package.get("name")
            version = package.get("version")
            if not name or not version:
                continue
            ecosystem = package.get("ecosystem") or "pypi"
            source = package.get("source") or {}
            artifacts = package.get("artifacts") or []
            artifact = artifacts[0] if artifacts else {}
            digest = str(artifact.get("hash") or "").removeprefix("sha256:") or None
            normalized = {
                "name": name,
                "canonicalName": name,
                "version": version,
                "relationship": package.get("relationship"),
                "status": "reconstructed-release-time-resolution-not-upstream-lock",
                "artifact": {"hashes": {"sha256": digest} if digest else {}, "url": artifact.get("url")},
                "licenseDeclaration": package.get("licenseDeclaration") or [],
                "license": {"legalVerification": "not-performed"},
            }
            key = ("veo-0.2.5-reconstructed",) + component_key(normalized, ecosystem)
            used_by[key].add(veo_id)
            if key in components:
                continue
            bom_ref = f"pinbar:{ecosystem}:{name}@{version}:veo-0.2.5-reconstructed"
            components[key] = {
                "type": "library",
                "bom-ref": bom_ref,
                "name": name,
                "version": version,
                "scope": "required",
                "purl": purl(normalized, ecosystem),
                "hashes": [{"alg": "SHA-256", "content": digest}] if digest else [],
                "licenses": [],
                "properties": [
                    {"name": "pinbar:resolution-status", "value": "reconstructed-release-time-resolution"},
                    {"name": "pinbar:relationship", "value": str(package.get("relationship") or "unknown")},
                    {"name": "pinbar:source-commit", "value": str(veo.get("sourceCommit") or "")},
                    {"name": "pinbar:upstream-lock", "value": "false"},
                    {"name": "pinbar:warning", "value": str(veo.get("warning") or "")[:4000]},
                ],
            }

    # A stable UUID is derived from content; regenerating identical evidence
    # does not create a new serial number.
    canonical = json.dumps({"commit": PINNED_COMMIT, "components": sorted(c["bom-ref"] for c in components.values())}, sort_keys=True).encode()
    serial_uuid = str(uuid.UUID(hashlib.md5(canonical).hexdigest()))
    component_list = []
    dependencies = []
    for key, component in sorted(components.items(), key=lambda item: item[1]["bom-ref"]):
        row = dict(component)
        row["properties"] = list(row["properties"]) + [{
            "name": "pinbar:used-by-entry-count", "value": str(len(used_by[key]))
        }]
        row["properties"].append({
            "name": "pinbar:used-by-entries", "value": ",".join(sorted(used_by[key]))[:8000]
        })
        component_list.append(row)
        roots = sorted({components[k]["bom-ref"] for k in root_for_entry if k in components})
        dependencies.append({"ref": row["bom-ref"], "dependsOn": []})

    result = {
        "bomFormat": "CycloneDX",
        "specVersion": "1.5",
        "serialNumber": f"urn:uuid:{serial_uuid}",
        "version": 1,
        "metadata": {
            "timestamp": report.get("generatedAt"),
            "tools": [{"vendor": "PinBar", "name": "cli-sbom-evidence-export", "version": "1"}],
            "component": {
                "type": "application",
                "bom-ref": "pinbar:cli-anything-audit",
                "name": "PinBar CLI-Anything integration audit",
                "version": PINNED_COMMIT,
                "properties": [
                    {"name": "pinbar:complete", "value": str(bool(report.get("complete"))).lower()},
                    {"name": "pinbar:requested-scope-complete", "value": str(bool(report.get("requestedScopeComplete"))).lower()},
                    {"name": "pinbar:full-license-verification-complete", "value": str(bool(report.get("fullLicenseVerificationComplete"))).lower()},
                    {"name": "pinbar:excluded-entry-count", "value": str(len(excluded))},
                    {"name": "pinbar:unresolved-entry-count", "value": str(len(unresolved))},
                    {"name": "pinbar:version-quarantined-native-entry-count", "value": str(len(quarantined_native_entries))},
                    {"name": "pinbar:version-quarantined-native-packages", "value": str(sum(row["packageCountExcludedFromCurrentVersionBom"] for row in quarantined_native_entries))},
                    {"name": "pinbar:reconstructed-entry-ids", "value": ",".join(sorted(reconstructed_entry_ids))},
                    {"name": "pinbar:notice", "value": "Evidence SBOM only; declarations and candidates are not legal approval; dependency graph edges are not inferred from flat pip/npm reports. Native graphs for mismatched versions are quarantined; reconstructed graphs are not upstream locks or exact release proof."},
                ],
            },
        },
        "components": component_list,
        "dependencies": dependencies,
        "vulnerabilities": [],
        "properties": [
            {"name": "pinbar:unresolved-entries-json", "value": json.dumps(unresolved, ensure_ascii=False)[:120000]},
            {"name": "pinbar:catalog-sha256", "value": sha256(Path(args.catalog))},
            {"name": "pinbar:resolution-report-sha256", "value": sha256(Path(args.sbom))},
            {"name": "pinbar:native-report-sha256", "value": sha256(native_path) if native_path.is_file() else "missing"},
            {"name": "pinbar:version-quarantined-native-entries-json", "value": json.dumps(quarantined_native_entries, ensure_ascii=False)},
            {"name": "pinbar:veo-reconciliation-sha256", "value": sha256(reconciliation_path) if reconciliation_path.is_file() else "missing"},
            {"name": "pinbar:veo-reconstructed-sbom-sha256", "value": sha256(veo_sbom_path) if veo_sbom_path.is_file() else "missing"},
        ],
    }
    output = Path(args.output)
    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(json.dumps({"output": str(output), "components": len(component_list), "unresolvedEntries": len(unresolved), "excludedEntries": len(excluded), "quarantinedNativeEntries": len(quarantined_native_entries), "quarantinedNativePackages": sum(row["packageCountExcludedFromCurrentVersionBom"] for row in quarantined_native_entries), "reconstructedEntryIds": sorted(reconstructed_entry_ids), "complete": False, "dependencyEdgesInferred": 0}, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
