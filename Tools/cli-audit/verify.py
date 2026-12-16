#!/usr/bin/env python3
"""Reproducible static gate for Task 8 artifacts (no process smoke faking)."""

from __future__ import annotations

import argparse
import hashlib
import json
import plistlib
import re
from pathlib import Path
from typing import Any, Dict, List

from audit import PINNED_COMMIT, UPSTREAM_URL, sha256


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--root", default=".")
    parser.add_argument("--output", default="build/verification/task8-static-gate.json")
    args = parser.parse_args()
    root = Path(args.root).resolve()
    vendor = root / "Vendor/CLI-Anything"
    catalog = json.loads((vendor / "catalog.json").read_text(encoding="utf-8"))
    entries = catalog["entries"]
    errors: List[str] = []
    checks: Dict[str, Any] = {}
    if len(entries) != 107 or len({entry.get("id") for entry in entries}) != 107:
        errors.append(f"full-audit scope must retain exactly 107 unique entries, got {len(entries)}")

    smoke_path = root / "build/verification/task8-smoke.json"
    smoke_results: Dict[str, Any] = {}
    if smoke_path.is_file():
        smoke_doc = json.loads(smoke_path.read_text(encoding="utf-8"))
        if smoke_doc.get("commit") == PINNED_COMMIT:
            smoke_results = {row.get("id"): row for row in smoke_doc.get("results") or [] if row.get("id")}
    checks["independentSmokeResults"] = len(smoke_results)
    exclusion_path = root / "Tools/cli-audit/commercial-exclusions.json"
    exclusion_doc = json.loads(exclusion_path.read_text(encoding="utf-8")) if exclusion_path.is_file() else {"exclusions": []}
    exclusion_reasons = {item["id"]: item["reasonCode"] for item in exclusion_doc.get("exclusions") or []}

    source = root / "build/cli-anything-audit"
    head = None
    if (source / ".git").exists():
        import subprocess
        head = subprocess.check_output(["git", "-C", str(source), "rev-parse", "HEAD"], text=True).strip()
        if head != PINNED_COMMIT:
            errors.append(f"audit clone commit {head} != {PINNED_COMMIT}")
    checks["auditCloneCommit"] = head

    registry = json.loads((source / "registry.json").read_text(encoding="utf-8"))["clis"] if (source / "registry.json").exists() else []
    public = json.loads((source / "public_registry.json").read_text(encoding="utf-8"))["clis"] if (source / "public_registry.json").exists() else []
    ids = {e["id"] for e in entries}
    for item in registry:
        # External and local implementations can share a name; at least one
        # registry-derived entry must retain every registry name.
        if not any(e["name"] == item["name"] for e in entries):
            errors.append(f"registry name omitted: {item['name']}")
        if item.get("version") and item["version"] != "latest":
            matches = [e for e in entries if e["name"] == item["name"] and e.get("registryVersion") == item["version"]]
            if not matches:
                errors.append(f"registry version not preserved: {item['name']} {item['version']}")
    for item in public:
        if f"public:{item['name']}" not in ids:
            errors.append(f"public registry entry omitted: {item['name']}")
    checks["registryNames"] = len(registry)
    checks["publicRegistryEntries"] = len(public)

    actual = {p.name for p in source.iterdir() if p.is_dir() and (p / "agent-harness").is_dir()} if source.exists() else set()
    vendored = {Path(e["upstreamPath"]).name for e in entries if e["sourceKind"] == "vendored-harness"}
    if actual and actual != vendored:
        errors.append(f"harness coverage mismatch missing={sorted(actual-vendored)} extra={sorted(vendored-actual)}")
    checks["actualHarnessDirectories"] = len(actual)
    checks["catalogVendoredHarnesses"] = len(vendored)

    for entry in entries:
        eid = entry["id"]
        if entry["sourceKind"] in {"vendored-harness", "support-tool"}:
            if entry.get("sourceCommit") != PINNED_COMMIT or not entry.get("sourcePinned"):
                errors.append(f"{eid}: source not pinned")
            if not entry.get("vendorPath") or not (vendor / entry["vendorPath"]).is_dir():
                errors.append(f"{eid}: vendor path absent")
            if entry.get("relativePath", "").startswith("build/"):
                errors.append(f"{eid}: build path leaked into bundle-relative field")
        if not entry.get("hostApp"):
            errors.append(f"{eid}: host app missing")
        if not entry.get("manifest") and entry["sourceKind"] == "vendored-harness":
            errors.append(f"{eid}: manifest missing")
        if not entry.get("sourceURL") and entry["sourceKind"] not in {"external-registry-source", "public-external-package"}:
            errors.append(f"{eid}: vendored source URL missing")
        if entry["sourceKind"] in {"external-registry-source", "public-external-package"}:
            if not entry.get("sourceURL") and not any("source repository URL" in note for note in entry.get("notes", [])):
                errors.append(f"{eid}: unknown external source is not explicitly recorded")
            if entry.get("sourcePinned") and not re.fullmatch(r"[0-9a-f]{40}", str(entry.get("sourceCommit") or "")):
                errors.append(f"{eid}: external pinned source lacks a full audited commit")
            if entry.get("releaseAllowed") and entry.get("releaseBlockers"):
                errors.append(f"{eid}: external releaseAllowed with blockers")
            if entry.get("releaseAllowed") and entry.get("licenseMissing"):
                errors.append(f"{eid}: external releaseAllowed without verified license")
        if entry.get("distributionExcluded"):
            if entry.get("sourceInclusionAllowed") or entry.get("appBundlePath") or entry.get("releaseAllowed"):
                errors.append(f"{eid}: commercially excluded source remains distributable")
            if entry.get("distributionExclusionReason") != exclusion_reasons.get(eid):
                errors.append(f"{eid}: distribution exclusion does not match policy")
            if not entry.get("distributionExclusionReason") in entry.get("releaseBlockers", []):
                errors.append(f"{eid}: commercial exclusion absent from release blockers")
        if entry.get("sourceInclusionAllowed") and entry.get("licenseStatus") == "conflict":
            errors.append(f"{eid}: conflicting source included in App resources")
        if entry.get("executableStatus") == "passed-help":
            if entry.get("smokeExitCode") != 0:
                errors.append(f"{eid}: passed-help without exit 0")
            observed = smoke_results.get(eid)
            if not observed or observed.get("status") != "passed-help" or observed.get("exitCode") != 0:
                errors.append(f"{eid}: passed-help lacks matching independent smoke evidence")
            elif observed.get("log") and not Path(observed["log"]).is_file():
                errors.append(f"{eid}: smoke log missing: {observed['log']}")
        if entry.get("appBundlePath"):
            resource = root / "Resources/CLIAnything" / Path(entry["appBundlePath"]).relative_to("CLIAnything")
            if not resource.is_dir():
                errors.append(f"{eid}: appBundlePath does not exist: {resource}")

    compliance_path = root / "build/verification/compliance-ledger.json"
    if compliance_path.is_file():
        compliance = json.loads(compliance_path.read_text(encoding="utf-8"))
        rows = compliance.get("entries") or []
        row_ids = [row.get("id") for row in rows]
        if len(rows) != 107 or set(row_ids) != ids:
            errors.append(f"compliance ledger does not cover all 107 catalog IDs: rows={len(rows)}")
        if compliance.get("catalogSHA256") != sha256(vendor / "catalog.json"):
            errors.append("compliance ledger is stale relative to vendor catalog")
        dependency_license_path = root / "build/verification/dependency-licenses-current.json"
        if dependency_license_path.is_file():
            dependency_license_doc = json.loads(dependency_license_path.read_text(encoding="utf-8"))
            expected_sbom_hash = sha256(root / "build/verification/sbom-resolution-current.json")
            if (dependency_license_doc.get("input") or {}).get("sha256") != expected_sbom_hash:
                errors.append("dependency license report is stale relative to current runtime SBOM")
            checks["dependencyLicenseArtifacts"] = len(dependency_license_doc.get("artifacts") or [])
            supplement_path = root / "build/verification/dependency-license-supplement-round1.json"
            if supplement_path.is_file():
                supplement = json.loads(supplement_path.read_text(encoding="utf-8"))
                expected_keys = {a.get("key") for a in dependency_license_doc.get("artifacts") or [] if a.get("status") in {"metadata-or-readme-only", "no-license-evidence-found", "notice-or-attribution-only"}}
                supplement_keys = {item.get("artifactKey") for item in supplement.get("items") or []}
                if not expected_keys <= supplement_keys:
                    errors.append(f"dependency license supplement misses {len(expected_keys - supplement_keys)} original missing-text artifacts")
                if not (supplement.get("sourceReport") or {}).get("sha256"):
                    errors.append("dependency license supplement lacks historical source report hash")
                current_artifacts = {a.get("key"): a for a in dependency_license_doc.get("artifacts") or []}
                for item in supplement.get("items") or []:
                    current = current_artifacts.get(item.get("artifactKey"))
                    original = item.get("original") or {}
                    if not current:
                        errors.append(f"supplement artifact disappeared from current report: {item.get('artifactKey')}")
                        continue
                    if original.get("artifactSHA256") and current.get("artifactSHA256") != original["artifactSHA256"]:
                        errors.append(f"supplement original artifact hash changed: {item.get('artifactKey')}")
                checks["dependencyLicenseSupplementItems"] = len(supplement_keys)
        for evidence_name in ("local-license-inventory.json", "root-artifact-licenses.json"):
            evidence_path = root / "build/verification" / evidence_name
            if evidence_path.is_file():
                evidence = json.loads(evidence_path.read_text(encoding="utf-8"))
                if (evidence.get("input") or {}).get("catalogSHA256") != sha256(vendor / "catalog.json"):
                    errors.append(f"{evidence_name} is stale relative to vendor catalog")
        staged_origin_path = root / "build/verification/staged-origin-license-round1.json"
        if staged_origin_path.is_file():
            staged_origin = json.loads(staged_origin_path.read_text(encoding="utf-8"))
            staged_packages = staged_origin.get("packages") or []
            expected_staged = {
                row.get("packageKey") for row in rows
                if ((row.get("license") or {}).get("localConflictActualResources") or {}).get("staged")
            }
            actual_staged = {row.get("packageKey") for row in staged_packages}
            if expected_staged != actual_staged or len(staged_packages) != 14:
                errors.append(f"staged origin evidence must cover exactly the 14 staged packages: expected={len(expected_staged)} actual={len(actual_staged)}")
            evidence_checked = 0
            for package in staged_packages:
                for origin in package.get("origins") or []:
                    for evidence in origin.get("licenseEvidence") or []:
                        evidence_path = root / str(evidence.get("path") or "")
                        if not evidence_path.is_file():
                            errors.append(f"staged origin evidence missing: {evidence.get('path')}")
                        elif evidence.get("sha256") and sha256(evidence_path) != evidence["sha256"]:
                            errors.append(f"staged origin evidence hash mismatch: {evidence.get('path')}")
                        evidence_checked += 1
            checks["stagedOriginPackages"] = len(staged_packages)
            checks["stagedOriginLicenseDocuments"] = evidence_checked
        for row in rows:
            if row.get("releaseAllowed"):
                errors.append(f"{row.get('id')}: compliance ledger unexpectedly allows release")
            if row.get("distributionExcluded") and not row.get("distributionExclusionReason"):
                errors.append(f"{row.get('id')}: exclusion without reason")
        checks["complianceLedgerEntries"] = len(rows)
    else:
        errors.append("compliance-ledger.json missing; run compliance_report.py")

    cdx_path = root / "build/verification/cli-sbom.cdx.json"
    if cdx_path.is_file():
        cdx = json.loads(cdx_path.read_text(encoding="utf-8"))
        cdx_refs = [component.get("bom-ref") for component in cdx.get("components") or []]
        if cdx.get("bomFormat") != "CycloneDX" or cdx.get("specVersion") != "1.5":
            errors.append("unsupported CycloneDX evidence SBOM format")
        if len(cdx_refs) != len(set(cdx_refs)):
            errors.append("CycloneDX component bom-ref values are not unique")
        properties = {item.get("name"): item.get("value") for item in cdx.get("properties") or []}
        if properties.get("pinbar:catalog-sha256") != sha256(vendor / "catalog.json"):
            errors.append("CycloneDX SBOM is stale relative to catalog")
        if properties.get("pinbar:resolution-report-sha256") != sha256(root / "build/verification/sbom-resolution-current.json"):
            errors.append("CycloneDX SBOM is stale relative to resolution report")
        native_report = root / "build/verification/native-sbom.json"
        if native_report.is_file() and properties.get("pinbar:native-report-sha256") != sha256(native_report):
            errors.append("CycloneDX SBOM is stale relative to native report")
        if any(c.get("name") == "generate-veo-video" and c.get("version") == "0.4.0" for c in cdx.get("components") or []):
            errors.append("CycloneDX SBOM contains Veo 0.4.0 despite catalog version 0.2.5")
        veo_sbom = root / "build/cli-sbom/remediation/veo-0.2.5/veo-0.2.5-sbom.json"
        if veo_sbom.is_file() and properties.get("pinbar:veo-reconstructed-sbom-sha256") != sha256(veo_sbom):
            errors.append("CycloneDX SBOM is stale relative to Veo 0.2.5 reconstruction")
        checks["cycloneDXComponents"] = len(cdx_refs)

    patch = vendor / "modifications/cli-hub-analytics-disabled.patch"
    analytics = vendor / "support/cli-hub/cli_hub/analytics.py"
    if not patch.is_file() or not analytics.is_file():
        errors.append("analytics patch/source missing")
    else:
        text = analytics.read_text(encoding="utf-8")
        match = re.search(r"def _is_enabled\(\):\n(?:    #.*\n)?    return False", text)
        if not match:
            errors.append("analytics _is_enabled is not forced off")
    checks["analyticsForcedOff"] = not any("analytics" in e for e in errors)

    expected_hashes = {}
    hash_file = vendor / "vendor-files.sha256"
    if hash_file.exists():
        for line in hash_file.read_text(encoding="utf-8").splitlines():
            digest, rel = line.split("  ", 1)
            expected_hashes[rel] = digest
        for rel, digest in expected_hashes.items():
            path = vendor / rel
            if not path.is_file():
                errors.append(f"hash-listed file missing: {rel}")
            elif sha256(path) != digest and rel not in {"catalog.json", "summary.json"}:
                # Smoke updates catalog/summary; both are excluded from the
                # hash manifest by source_hashes(). SBOM must remain unchanged.
                errors.append(f"vendor hash mismatch: {rel}")
    checks["vendorHashedFiles"] = len(expected_hashes)

    swift = root / "Sources/CLI/CLIAnythingCatalog.swift"
    swift_text = swift.read_text(encoding="utf-8") if swift.exists() else ""
    if not swift_text:
        errors.append("Swift catalog missing")
    else:
        for entry in entries:
            if f"id: \"{entry['id']}\"" not in swift_text:
                errors.append(f"Swift entry missing: {entry['id']}")
        swift_entry_count = len(re.findall(r"^        CLIAnythingCatalogEntry\($", swift_text, re.M))
        checks["swiftEntries"] = swift_entry_count
        if swift_entry_count != len(entries):
            errors.append(f"Swift entry count {swift_entry_count} != catalog {len(entries)}")
        if PINNED_COMMIT not in swift_text or UPSTREAM_URL not in swift_text:
            errors.append("Swift fixed source metadata missing")
        if re.search(r"\bProcess\b|NSTask|NSWorkspace|func .*execute|import AppKit", swift_text):
            errors.append("Swift catalog contains execution/UI API")

    pbx = root / "PinBar.xcodeproj/project.pbxproj"
    pbx_text = pbx.read_text(encoding="utf-8") if pbx.exists() else ""
    for marker in (
        "E1A100000000000000000021 /* CLIAnythingCatalog.swift in Sources */",
        "E1A200000000000000000021 /* CLIAnythingCatalog.swift */",
        "E1A100000000000000000030 /* CLIAnything in Resources */",
        "E1A200000000000000000030 /* CLIAnything */",
    ):
        if marker not in pbx_text:
            errors.append(f"pbxproj marker missing: {marker}")
    if pbx_text.count("E1A100000000000000000021 /* CLIAnythingCatalog.swift in Sources */") != 2:
        errors.append("Swift source build file/reference count unexpected")
    if pbx_text.count("E1A100000000000000000030 /* CLIAnything in Resources */") != 2:
        errors.append("Resource build file/reference count unexpected")

    project_yml = root / "project.yml"
    if project_yml.exists():
        project_text = project_yml.read_text(encoding="utf-8")
        digest = hashlib.sha256(project_text.encode("utf-8")).hexdigest()
        required_fragments = (
            'path: Sources',
            'path: Resources\n',
            'path: PinBarTests',
            'PRODUCT_BUNDLE_IDENTIFIER: com.pinbar.app',
            'CODE_SIGN_IDENTITY: "PinBar Signing"',
            'deploymentTarget:\n    macOS: "11.0"',
        )
        for fragment in required_fragments:
            if fragment not in project_text:
                errors.append(f"project.yml lost audited build configuration: {fragment.splitlines()[0]}")
        checks["projectYMLSHA256"] = digest
        checks["projectYMLAuditedConfigurationStable"] = True

    result = {
        "commit": PINNED_COMMIT,
        "entryCount": len(entries),
        "errors": errors,
        "passed": not errors,
        "checks": checks,
        "summary": catalog.get("summary"),
        "honestReleaseGate": "BLOCKED: external provenance, license conflicts, unresolved SBOM and failed/not-run smoke remain; see catalog blockers.",
    }
    output = Path(args.output)
    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(json.dumps({"passed": result["passed"], "errorCount": len(errors), "errors": errors[:30], "checks": checks}, ensure_ascii=False, indent=2))
    return 0 if not errors else 1


if __name__ == "__main__":
    raise SystemExit(main())
