#!/usr/bin/env python3
"""Merge read-only CLI provenance/license/SBOM evidence into one 107-row ledger.

The report distinguishes evidence collection from legal approval. It never
changes releaseAllowed, licenseStatus, sourceInclusionAllowed or the staged
source tree. Missing inputs remain explicitly missing, never vacuously complete.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import re
from collections import Counter, defaultdict
from pathlib import Path
from typing import Any, Dict, Iterable, List, Optional

from audit import PINNED_COMMIT, read_json, sha256

SCHEMA_VERSION = 1


def optional_json(path: Path) -> Optional[Dict[str, Any]]:
    if not path.is_file():
        return None
    value = read_json(path)
    return value if isinstance(value, dict) else None


def index_rows(doc: Optional[Dict[str, Any]], key: str = "id") -> Dict[str, Dict[str, Any]]:
    if not doc:
        return {}
    rows = doc.get("entries") or doc.get("packages") or []
    if isinstance(rows, dict):
        return {str(row_id): row for row_id, row in rows.items() if isinstance(row, dict)}
    return {row[key]: row for row in rows if isinstance(row, dict) and row.get(key)}


def package_identity(row: Dict[str, Any]) -> Optional[str]:
    for key in ("packageKey", "vendorPath"):
        if row.get(key):
            return row[key]
    return None


def root_artifact_index(doc: Optional[Dict[str, Any]]) -> Dict[str, Dict[str, Any]]:
    result: Dict[str, Dict[str, Any]] = {}
    if not doc:
        return result
    for row in doc.get("packages") or doc.get("entries") or []:
        if not isinstance(row, dict):
            continue
        key = package_identity(row)
        if key:
            result[key] = row
        for entry_id in row.get("catalogEntryIds") or row.get("entryIds") or []:
            result[entry_id] = row
    return result


def dependency_license_counts(packages: Iterable[Dict[str, Any]]) -> Dict[str, int]:
    declared = 0
    text_paths = 0
    legal_review = 0
    copyleft_candidates = 0
    for package in packages:
        license_doc = package.get("license") or {}
        if license_doc.get("declared") or license_doc.get("classifiers") or license_doc.get("spdxCandidates"):
            declared += 1
        if license_doc.get("licenseTextPaths"):
            text_paths += 1
        if license_doc.get("legalVerification") not in (None, "not-performed", "not-performed; catalog declaration/evidence only"):
            legal_review += 1
        values = " ".join(str(x) for x in (license_doc.get("spdxCandidates") or []))
        if any(token in values for token in ("GPL", "AGPL")):
            copyleft_candidates += 1
    return {
        "packageRecords": sum(1 for _ in packages),
        "withDeclarationCandidate": declared,
        "withLicenseTextPath": text_paths,
        "withRecordedLegalReview": legal_review,
        "gplOrAgplCandidateRecords": copyleft_candidates,
    }


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--catalog", default="Vendor/CLI-Anything/catalog.json")
    parser.add_argument("--provenance", default="build/verification/external-provenance.json")
    parser.add_argument("--local-inventory", default="build/verification/local-license-inventory.json")
    parser.add_argument("--root-artifacts", default="build/verification/root-artifact-licenses.json")
    parser.add_argument("--sbom", default="build/verification/sbom-resolution-current.json")
    parser.add_argument("--all-groups-sbom", default="build/verification/sbom-all-groups-final.json")
    parser.add_argument("--native-sbom", default="build/verification/native-sbom.json")
    parser.add_argument("--dependency-licenses", default="build/verification/dependency-licenses-current.json")
    parser.add_argument("--external-license-supplement", default="build/verification/external-license-supplement-round3.json")
    parser.add_argument("--dependency-license-supplement", default="build/verification/dependency-license-supplement-round1.json")
    parser.add_argument("--dependency-license-supplement-round2", default="build/verification/dependency-license-supplement-round2.json")
    parser.add_argument("--external-sbom-remediation", default="build/verification/external-sbom-remediation-round1.json")
    parser.add_argument("--local-conflict-remediation", default="build/verification/local-conflict-remediation-round1.json")
    parser.add_argument("--staged-origin-licenses", default="build/verification/staged-origin-license-round1.json")
    parser.add_argument("--sentry-fsl-review", default="build/verification/sentry-fsl-scope-review-round1.json")
    parser.add_argument("--veo-reconciliation", default="build/verification/veo-0.2.5-reconciliation.json")
    parser.add_argument("--output", default="build/verification/compliance-ledger.json")
    args = parser.parse_args()

    catalog_path = Path(args.catalog)
    catalog = read_json(catalog_path)
    entries = catalog.get("entries") or []
    provenance_doc = optional_json(Path(args.provenance))
    local_doc = optional_json(Path(args.local_inventory))
    root_doc = optional_json(Path(args.root_artifacts))
    sbom_doc = optional_json(Path(args.sbom))
    all_groups_doc = optional_json(Path(args.all_groups_sbom))
    native_doc = optional_json(Path(args.native_sbom))
    dependency_license_doc = optional_json(Path(args.dependency_licenses))
    dependency_license_summary = optional_json(Path(args.dependency_licenses).with_name("dependency-licenses.summary.json"))
    external_supplement_doc = optional_json(Path(args.external_license_supplement))
    dependency_supplement_doc = optional_json(Path(args.dependency_license_supplement))
    dependency_supplement2_doc = optional_json(Path(args.dependency_license_supplement_round2))
    external_sbom_remediation_doc = optional_json(Path(args.external_sbom_remediation))
    local_conflict_doc = optional_json(Path(args.local_conflict_remediation))
    staged_origin_doc = optional_json(Path(args.staged_origin_licenses))
    sentry_review_doc = optional_json(Path(args.sentry_fsl_review))
    veo_doc = optional_json(Path(args.veo_reconciliation))
    veo_sbom_path = ((((veo_doc or {}).get("dependencyResolution") or {}).get("sbom") or {}).get("path"))
    veo_sbom = optional_json(Path(veo_sbom_path)) if veo_sbom_path else None

    provenance = index_rows(provenance_doc)
    external_supplements = index_rows(external_supplement_doc)
    dependency_supplements = {
        item["artifactKey"]: item
        for item in (dependency_supplement_doc or {}).get("items") or []
        if item.get("artifactKey")
    }
    dependency_supplements2 = {
        item["artifactKey"]: item
        for item in (dependency_supplement2_doc or {}).get("items") or []
        if item.get("artifactKey")
    }
    external_sbom_remediation = index_rows(external_sbom_remediation_doc)
    local_conflict_packages = {row["packageKey"]: row for row in (local_conflict_doc or {}).get("packages") or [] if row.get("packageKey")}
    staged_origins = {row["packageKey"]: row for row in (staged_origin_doc or {}).get("packages") or [] if row.get("packageKey")}
    local_entries = index_rows(local_doc)
    local_packages = {row["packageKey"]: row for row in (local_doc or {}).get("packages", []) if row.get("packageKey")}
    root_artifacts = root_artifact_index(root_doc)
    sbom_entries = index_rows(sbom_doc)
    all_group_entries = index_rows(all_groups_doc)
    native_entries = index_rows(native_doc)
    dependency_artifacts_by_entry: Dict[str, List[Dict[str, Any]]] = defaultdict(list)
    for artifact in (dependency_license_doc or {}).get("artifacts") or []:
        for eid in artifact.get("entryIds") or []:
            dependency_artifacts_by_entry[eid].append(artifact)

    rows: List[Dict[str, Any]] = []
    for entry in entries:
        eid = entry["id"]
        is_external = entry.get("sourceKind") in {"public-external-package", "external-registry-source"}
        prov = provenance.get(eid) if is_external else None
        local = local_entries.get(eid) if not is_external else None
        package_key = (local or {}).get("packageKey") or entry.get("vendorPath")
        local_package = local_packages.get(package_key) if package_key else None
        local_conflict = local_conflict_packages.get(package_key) if package_key else None
        staged_origin = staged_origins.get(package_key) if package_key else None
        root_artifact = root_artifacts.get(package_key or "") or root_artifacts.get(eid)
        sbom = sbom_entries.get(eid)
        all_groups = all_group_entries.get(eid)
        native = native_entries.get(eid)
        external_supplement = external_supplements.get(eid)
        sbom_remediation = external_sbom_remediation.get(eid)
        sbom_packages = (sbom or {}).get("packages") or []
        native_packages = (native or {}).get("packages") or []
        blockers = list(entry.get("releaseBlockers") or [])
        evidence_gaps: List[str] = []
        legal_decisions: List[str] = []

        provenance_commit = ((prov or {}).get("source") or {}).get("resolvedCommit")
        source_is_pinned = bool(entry.get("sourcePinned") and entry.get("sourceCommit")) or bool(
            is_external and provenance_commit and re.fullmatch(r"[0-9a-f]{40}", str(provenance_commit))
        )
        if is_external:
            if not prov:
                evidence_gaps.append("external-provenance-report-missing")
            else:
                source = prov.get("source") or {}
                license_doc = prov.get("license") or {}
                if not provenance_commit:
                    evidence_gaps.append("external-source-not-pinned")
                exact_supplement_text = bool((external_supplement or {}).get("exactVersionLicenseFullTextFound"))
                if not license_doc.get("textRetrieved") and not exact_supplement_text:
                    evidence_gaps.append("external-license-text-missing")
                if not (license_doc.get("noticePaths") or []):
                    evidence_gaps.append("external-notice-not-established")
                if license_doc.get("restrictiveIndicators"):
                    legal_decisions.append("restrictive-license-indicators-require-scope-review")
                if "fsl-competing-use-restriction-and-future-apache-change" in (prov.get("blockers") or []):
                    legal_decisions.append("fsl-competing-use-and-future-apache-change-require-review")
                    if sentry_review_doc:
                        legal_decisions.append("sentry-external-commercial-distribution-and-internal-use-require-counsel")
                if any(item in {"proprietary-software-terms-observed", "redistribution-right-not-established-by-observed-terms"} for item in (prov.get("blockers") or [])):
                    legal_decisions.append("proprietary-terms-and-redistribution-rights-require-review")
                if source.get("authoritative") is False or source.get("verified") is False:
                    evidence_gaps.append("external-source-not-authoritative-or-unverified")
                if source.get("releaseArtifactRelationship") in {None, "unlinked", "snapshot-not-linked-to-release-artifact"} or (
                    source.get("resolvedCommit") and not source.get("linkedToResolvedPackage")
                ):
                    evidence_gaps.append("source-snapshot-not-linked-to-resolved-release-artifact")
                if not (prov.get("version") or {}).get("exactResolved"):
                    evidence_gaps.append("external-exact-version-unresolved")
                if prov.get("blocked"):
                    evidence_gaps.extend(prov.get("blockers") or [])
        else:
            if not local and not local_package:
                evidence_gaps.append("local-license-inventory-entry-missing")
            if local_package:
                if local_package.get("packageLevelLicenseFullTextMissing"):
                    evidence_gaps.append("package-level-license-text-missing")
                if local_package.get("contradictsRootApache"):
                    legal_decisions.append("package-declaration-conflicts-with-root-apache")
                if local_package.get("hasInternalDeclarationConflict"):
                    legal_decisions.append("internal-license-declaration-conflict")
                if local_package.get("hasDeclarationAmbiguity"):
                    legal_decisions.append("license-declaration-ambiguity")
                if not local_package.get("noticeFiles"):
                    evidence_gaps.append("notice-and-attribution-not-established")
                legal_decisions.append("copyright-ownership-and-authorization-not-adjudicated")
                if local_conflict:
                    legal_decisions.append("root-apache-coverage-of-contributions-not-established")
                    if local_conflict.get("factCategory") == "gpl3-harness-classifier-scope-and-authority-unconfirmed":
                        legal_decisions.append("gpl-scope-and-copyright-authority-require-review")
                    if (local_conflict.get("copyleftScope") or {}).get("hasGplOrAgplSignal"):
                        legal_decisions.append("copyleft-scope-and-distribution-obligations-require-review")
                if staged_origin:
                    legal_decisions.append("staged-origin-and-host-license-boundary-require-review")
                    origin_text = json.dumps(staged_origin, ensure_ascii=False).lower()
                    if "derived-from" in origin_text or "derived from" in origin_text:
                        legal_decisions.append("documented-host-derivation-requires-file-level-review")
                    if "custom" in origin_text and "mailchimp" in str(package_key).lower():
                        legal_decisions.append("mailchimp-codegen-custom-license-and-generated-output-scope-require-review")
            if root_artifact:
                coverage = root_artifact.get("coverage") or {}
                if not coverage.get("licenseTextSaved") and not coverage.get("licenseFileFound"):
                    evidence_gaps.append("published-root-artifact-license-not-found")
                if root_artifact.get("sourceCommitCorrespondenceStatus") != "proven":
                    evidence_gaps.append("published-artifact-to-pinned-commit-correspondence-unproven")

        if not sbom:
            evidence_gaps.append("runtime-sbom-entry-missing")
        else:
            if sbom.get("status") != "resolved":
                evidence_gaps.append(f"runtime-sbom-{sbom.get('status')}")
            if sbom.get("errors"):
                evidence_gaps.append("runtime-sbom-has-errors")
            if not sbom.get("locks"):
                evidence_gaps.append("runtime-dependency-lock-missing")
            if sbom.get("optionalNotRequested"):
                evidence_gaps.append("optional-dependency-groups-not-requested-in-runtime-sbom")
            if sbom.get("buildRequirementsNotResolved"):
                evidence_gaps.append("build-requirements-not-resolved")
        if not all_groups:
            evidence_gaps.append("all-groups-sbom-entry-missing")
        elif all_groups.get("status") == "resolved-with-non-target-exclusions":
            evidence_gaps.append("all-groups-partial-non-target-exclusions")
        elif all_groups.get("status") != "resolved":
            evidence_gaps.append(f"all-groups-sbom-{all_groups.get('status')}")
        if (all_groups or {}).get("buildRequirementsNotResolved"):
            evidence_gaps.append("all-groups-build-requirements-not-resolved")
        if (all_groups or {}).get("nonTargetNotRequested"):
            evidence_gaps.append("all-groups-non-target-requirements-not-covered")
        if sbom_remediation:
            evidence_gaps.append("external-sbom-remediation-evidence-not-a-complete-transitive-graph")
        if eid == "public:generate-veo-video" and veo_doc:
            evidence_gaps.append("veo-reconstructed-sbom-not-upstream-lock")
            evidence_gaps.append("veo-release-artifact-not-established")
        if native:
            for blocker in native.get("blockers") or []:
                code = blocker.get("code") if isinstance(blocker, dict) else str(blocker)
                if code:
                    evidence_gaps.append(f"native-{code}")
            if not native_packages and not native.get("blockers"):
                evidence_gaps.append("native-sbom-no-package-graph")

        dependency_artifacts = dependency_artifacts_by_entry.get(eid, [])
        restricted_artifacts = [a for a in dependency_artifacts if a.get("restrictionCandidates")]
        dependency_supplement_counts = Counter()
        for artifact in dependency_artifacts:
            supplement = dependency_supplements.get(artifact.get("key"))
            supplement2 = dependency_supplements2.get(artifact.get("key"))
            partial_supplement2 = bool(supplement2 and supplement2.get("newExactEvidence") and not supplement2.get("fullLicenseTextFound"))
            exact_supplement = bool(supplement and supplement.get("hasSupplementLicenseText") and not supplement.get("latestFallbackLeadOnly"))
            if supplement:
                if exact_supplement:
                    dependency_supplement_counts["exactOrSameVersionFamilyTextRecovered"] += 1
                elif supplement.get("latestFallbackLeadOnly"):
                    dependency_supplement_counts["differentVersionLeadOnly"] += 1
                else:
                    dependency_supplement_counts["stillMissing"] += 1
            if partial_supplement2:
                dependency_supplement_counts["partialDeclarationOrSourceHeaderOnly"] += 1
            if artifact.get("status") in {"metadata-or-readme-only", "no-license-evidence-found", "notice-or-attribution-only"} and not exact_supplement and not partial_supplement2:
                evidence_gaps.append("transitive-artifact-license-text-missing")
                break
        if restricted_artifacts:
            legal_decisions.append("transitive-copyleft-or-restriction-candidates-require-review")

        owners: List[str] = []
        next_actions: List[str] = []
        if entry.get("distributionExcluded"):
            owners.append("user-scope-decision")
            next_actions.append("Keep excluded from PinBar integration unless the user reverses the decision or a valid commercial license covering bundling and AI execution is recorded.")
        if any(item.startswith("package-declaration-conflicts") or item.startswith("internal-license") or item.startswith("license-declaration") for item in legal_decisions):
            owners.extend(["upstream-copyright-holders", "legal"])
            next_actions.append("Obtain package-specific copyright/license clarification and reconcile Apache/MIT/GPL/AGPL contradictions; preserve both declarations until resolved.")
        if "copyright-ownership-and-authorization-not-adjudicated" in legal_decisions:
            owners.extend(["upstream-copyright-holders", "legal"])
            next_actions.append("Establish copyright holders, contributor authorization and required NOTICE/attribution obligations; Git authorship alone is not a grant.")
        if "restrictive-license-indicators-require-scope-review" in legal_decisions and not entry.get("distributionExcluded"):
            owners.extend(["legal", "user-scope-decision"])
            next_actions.append("Review the actual proprietary/commercial terms against the user's no-commercial-integration scope.")
        technical_prefixes = ("external-", "source-", "install-", "runtime-", "all-groups-", "optional-", "build-", "published-", "notice-and-", "package-level-")
        if any(gap.startswith(technical_prefixes) for gap in evidence_gaps):
            owners.append("pinbar-engineering")
            if entry.get("distributionExcluded"):
                next_actions.append("Retain only the minimum provenance/legal evidence needed to justify the exclusion; do not stage source, resolve a release runtime, or enable AI registration unless the exclusion is reversed.")
            else:
                next_actions.append("Pin and hash the actual source/artifact, retrieve license/NOTICE texts, complete dependency locks and scope metadata, then run entry smoke in the intended runtime.")
        if any("sbom" in gap or "lock" in gap for gap in evidence_gaps) and not entry.get("distributionExcluded"):
            owners.append("pinbar-engineering")
        if not owners:
            owners.append("legal-and-release-engineering")
            next_actions.append("Review the complete evidence set and make an explicit release decision.")

        reproducible_install = None
        if is_external and prov:
            install = prov.get("install") or {}
            package = prov.get("package") or {}
            version_doc = prov.get("version") or {}
            exact_version = version_doc.get("resolvedVersion") if version_doc.get("exactResolved") else None
            manager = install.get("packageManager") or package.get("manager")
            package_name = package.get("name") or install.get("packageName")
            if manager == "npm" and package_name and exact_version:
                reproducible_install = f"npm install --ignore-scripts -g {package_name}@{exact_version}"
            elif manager == "pip" and package_name and exact_version:
                reproducible_install = f"python3 -m pip install --no-deps --only-binary=:all: {package_name}=={exact_version}"
            elif provenance_commit and source_is_pinned:
                repository = (prov.get("source") or {}).get("repository")
                if repository:
                    subdirectory = (prov.get("source") or {}).get("subdirectory")
                    fragment = f"#subdirectory={subdirectory}" if subdirectory else ""
                    reproducible_install = f"git+{repository}@{provenance_commit}{fragment}"

        rows.append({
            "id": eid,
            "name": entry.get("name"),
            "packageKey": package_key,
            "sourceKind": entry.get("sourceKind"),
            "distributionExcluded": bool(entry.get("distributionExcluded")),
            "distributionExclusionReason": entry.get("distributionExclusionReason"),
            "reproducibleAuditInstallReference": reproducible_install,
            "reproducibleInstallCaveat": "Evidence-only reference, not an approved installation command or release clearance. npm scripts disabled; pip wheel-only/no-deps form applies only where compatible wheels and a complete dependency lock exist. Git commit snapshots may not correspond to the registry artifact.",
            "source": {
                "pinned": source_is_pinned,
                "catalogPinned": bool(entry.get("sourcePinned")),
                "commit": entry.get("sourceCommit") or provenance_commit,
                "provenanceVerified": bool((prov or {}).get("source", {}).get("verified")),
                "packageVersion": (prov or {}).get("version", {}).get("resolvedVersion") or entry.get("packageVersion") or entry.get("version"),
                "exactVersionResolved": bool((prov or {}).get("version", {}).get("exactResolved")) if is_external else entry.get("versionMatches") is not False,
            },
            "license": {
                "catalogStatus": entry.get("licenseStatus"),
                "catalogMissing": entry.get("licenseMissing"),
                "declared": entry.get("declaredLicenses") or [],
                "externalTextRetrieved": bool(((prov or {}).get("license") or {}).get("textRetrieved")),
                "externalDetectedCandidates": ((prov or {}).get("license") or {}).get("detectedSPDXCandidates") or [],
                "externalRestrictiveIndicators": ((prov or {}).get("license") or {}).get("restrictiveIndicators") or [],
                "sentryFslScopeReview": ({
                    "overallStatus": sentry_review_doc.get("overallStatus"),
                    "summary": sentry_review_doc.get("summary"),
                    "factMatrix": sentry_review_doc.get("factMatrix") or [],
                    "legalQuestions": sentry_review_doc.get("legalQuestionsRequiringCounsel") or [],
                    "candidateScenarios": sentry_review_doc.get("candidateUseScenariosForLegalReview") or [],
                    "releaseApprovalGranted": False,
                    "report": args.sentry_fsl_review,
                } if eid == "public:sentry" and sentry_review_doc else None),
                "externalRound3Supplement": {
                    "exactVersionLicenseFullTextFound": bool((external_supplement or {}).get("exactVersionLicenseFullTextFound")),
                    "status": (external_supplement or {}).get("status"),
                    "notFoundReasons": (external_supplement or {}).get("notFoundReasons") or [],
                    "versionDifference": (external_supplement or {}).get("versionDifference"),
                    "report": args.external_license_supplement if external_supplement else None,
                } if external_supplement else None,
                "localFullTextStatus": (local_package or {}).get("licenseFullTextStatus"),
                "localRequiredEvidenceCodes": (local_package or {}).get("requiredEvidenceCodes") or [],
                "localConflictFactCategory": (local_conflict or {}).get("factCategory"),
                "localConflictCopyleftScope": (local_conflict or {}).get("copyleftScope"),
                "localConflictActualResources": (local_conflict or {}).get("actualResources"),
                "localConflictCopyEvidence": (local_conflict or {}).get("copyEvidence"),
                "localConflictRootApacheCoverage": (local_conflict or {}).get("rootApacheCoverage"),
                "localConflictUnresolved": (local_conflict or {}).get("unresolved") or [],
                "stagedOriginReview": ({
                    "origins": [
                        {
                            "originKey": origin.get("originKey"),
                            "name": origin.get("name"),
                            "category": origin.get("category"),
                            "authoritativeURL": origin.get("authoritativeURL"),
                            "version": origin.get("version"),
                            "applicableBoundary": origin.get("applicableBoundary"),
                            "licenseEvidence": origin.get("licenseEvidence") or [],
                            "stillMissing": origin.get("stillMissing") or [],
                        }
                        for origin in staged_origin.get("origins") or []
                    ],
                    "pythonDependencyEvidenceCount": len(staged_origin.get("pythonDependencyEvidence") or []),
                    "specialRisks": staged_origin.get("specialRisks") or staged_origin.get("specialHighRisk"),
                    "harnessLicenseTextCopied": False,
                    "report": args.staged_origin_licenses,
                } if staged_origin else None),
                "rootArtifactStatus": root_artifact.get("status") if root_artifact else None,
                "rootArtifactLicenseTextSaved": bool((root_artifact.get("coverage") or {}).get("licenseTextSaved")) if root_artifact else None,
                "rootArtifactSourceCommitCorrespondenceProven": (root_artifact.get("sourceCommitCorrespondenceStatus") == "proven") if root_artifact else False,
                "noticePaths": ((prov or {}).get("license") or {}).get("noticePaths") or (local_package or {}).get("noticeFiles") or [],
                "legalApproval": "not-granted",
            },
            "sbom": {
                "runtimeStatus": (sbom or {}).get("status"),
                "runtimePackageCount": len(sbom_packages),
                "runtimeLocks": (sbom or {}).get("locks") or [],
                "runtimeErrors": [{"code": e.get("code"), "message": str(e.get("message") or "")[:500]} for e in (sbom or {}).get("errors") or []],
                "allGroupsStatus": (all_groups or {}).get("status"),
                "allGroupsPackageCount": len((all_groups or {}).get("packages") or []),
                "allGroupsLocks": (all_groups or {}).get("locks") or [],
                "nativeStatus": "collected-with-blockers" if native else None,
                "nativePackageCount": len(native_packages),
                "nativeBlockerCodes": [b.get("code") if isinstance(b, dict) else str(b) for b in (native or {}).get("blockers") or []],
                "externalRemediation": ({
                    "classification": sbom_remediation.get("classification"),
                    "mainSBOMStatusChanged": bool(sbom_remediation.get("mainSBOMStatusChanged")),
                    "independentEvidence": sbom_remediation.get("independentEvidence") or [],
                    "staticDirectDependencies": sbom_remediation.get("staticDirectDependencies"),
                    "blockers": sbom_remediation.get("blockers") or [],
                    "completeTransitiveGraphEstablished": bool(((sbom_remediation.get("staticDirectDependencies") or {}).get("completeTransitiveGraphEstablished"))),
                    "report": args.external_sbom_remediation,
                } if sbom_remediation else None),
                "versionQuarantinedNativeGraph": bool(native and any((b.get("code") if isinstance(b, dict) else str(b)) == "audited-snapshot-version-differs-from-catalog" for b in native.get("blockers") or [])),
                "reconstructedVeo025": ({
                    "sourceCommit": (veo_doc.get("versionAuthority") or {}).get("pinnedSourceCommit"),
                    "packageCount": len((veo_sbom or {}).get("packages") or []),
                    "resolutionKind": "reconstructed-release-time-not-upstream-lock",
                    "sbomPath": ((veo_doc.get("dependencyResolution") or {}).get("sbom") or {}).get("path"),
                    "sbomSHA256": ((veo_doc.get("dependencyResolution") or {}).get("sbom") or {}).get("sha256"),
                } if eid == "public:generate-veo-video" and veo_doc else None),
                "scopeComplete": bool((sbom_doc or {}).get("requestedScopeComplete")) and bool((all_groups_doc or {}).get("requestedScopeComplete")),
                "fullLicenseVerificationComplete": False,
            },
            "dependencyLicenseEvidence": {
                "artifactCount": len(dependency_artifacts),
                "licenseTextArtifactCount": sum(bool(a.get("hasLicenseText")) for a in dependency_artifacts),
                "noticeArtifactCount": sum(bool(a.get("hasNotice")) for a in dependency_artifacts),
                "missingTextArtifactCount": sum(
                    a.get("status") in {"metadata-or-readme-only", "no-license-evidence-found", "notice-or-attribution-only"}
                    and not ((dependency_supplements.get(a.get("key")) or {}).get("hasSupplementLicenseText") and not (dependency_supplements.get(a.get("key")) or {}).get("latestFallbackLeadOnly"))
                    for a in dependency_artifacts
                ),
                "supplementRecoveredArtifactCount": dependency_supplement_counts["exactOrSameVersionFamilyTextRecovered"],
                "supplementDifferentVersionLeadOnlyCount": dependency_supplement_counts["differentVersionLeadOnly"],
                "restrictedCandidateCount": len(restricted_artifacts),
                "restrictedCandidates": [
                    {
                        "names": [i.get("name") for i in a.get("packageIdentities") or []],
                        "version": (a.get("packageIdentities") or [{}])[0].get("version"),
                        "artifactSHA256": a.get("artifactSHA256"),
                        "categories": sorted({r.get("category") for r in a.get("restrictionCandidates") or [] if r.get("category")}),
                        "candidates": sorted({str(r.get("candidate")) for r in a.get("restrictionCandidates") or [] if r.get("candidate")}),
                        "primarySbomDeclarations": a.get("sbomDeclaredSpdxCandidates") or [],
                        "documentDirectory": a.get("documentDirectory"),
                        "reviewStatus": "unreviewed-pattern-candidate; may include third-party notices or false positives; not a legal conclusion",
                    }
                    for a in restricted_artifacts
                ],
            },
            "smoke": {
                "status": entry.get("executableStatus"),
                "exitCode": entry.get("smokeExitCode"),
                "evidence": "build/verification/task8-smoke.json" if entry.get("smokeCommand") else None,
            },
            "releaseAllowed": bool(entry.get("releaseAllowed")),
            "releaseBlockers": blockers,
            "evidenceGaps": sorted(set(evidence_gaps)),
            "legalDecisionsRequired": sorted(set(legal_decisions)),
            "unblockOwners": sorted(set(owners)),
            "nextActions": next_actions,
        })

    summary = {
        "entryCount": len(rows),
        "uniqueIds": len({row["id"] for row in rows}),
        "externalCount": sum(row["sourceKind"] in {"public-external-package", "external-registry-source"} for row in rows),
        "localEntryCount": sum(row["sourceKind"] not in {"public-external-package", "external-registry-source"} for row in rows),
        "localPackageCount": len({row["packageKey"] for row in rows if row["packageKey"]}),
        "commercialExcludedCount": sum(row["distributionExcluded"] for row in rows),
        "sourcePinnedCount": sum(row["source"]["pinned"] for row in rows),
        "externalProvenanceVerifiedCount": sum(row["source"]["provenanceVerified"] for row in rows if row["sourceKind"] in {"public-external-package", "external-registry-source"}),
        "externalLicenseTextRetrievedCount": sum(row["license"]["externalTextRetrieved"] or bool((row["license"].get("externalRound3Supplement") or {}).get("exactVersionLicenseFullTextFound")) for row in rows if row["sourceKind"] in {"public-external-package", "external-registry-source"}),
        "externalLicenseTextOriginallyRetrievedCount": sum(row["license"]["externalTextRetrieved"] for row in rows if row["sourceKind"] in {"public-external-package", "external-registry-source"}),
        "localEntryLicenseTextMissingCount": sum("package-level-license-text-missing" in row["evidenceGaps"] for row in rows),
        "localPackagesWithLicenseTextMissingCount": len({row["packageKey"] for row in rows if "package-level-license-text-missing" in row["evidenceGaps"]}),
        "legalDecisionRequiredCount": sum(bool(row["legalDecisionsRequired"]) for row in rows),
        "runtimeSbomResolvedEntryCount": sum(row["sbom"]["runtimeStatus"] == "resolved" for row in rows),
        "allGroupsSbomResolvedEntryCount": sum(row["sbom"]["allGroupsStatus"] == "resolved" for row in rows),
        "allGroupsSbomPartialEntryCount": sum(row["sbom"]["allGroupsStatus"] == "resolved-with-non-target-exclusions" for row in rows),
        "releaseArtifactLinkedExternalSourceCount": sum(
            row["sourceKind"] in {"public-external-package", "external-registry-source"}
            and "source-snapshot-not-linked-to-resolved-release-artifact" not in row["evidenceGaps"]
            and bool(row["source"]["commit"])
            for row in rows
        ),
        "runtimePackageRecordCount": sum(row["sbom"]["runtimePackageCount"] for row in rows),
        "allGroupsPackageRecordCount": sum(row["sbom"]["allGroupsPackageCount"] for row in rows),
        "nativePackageRecordCount": sum(row["sbom"]["nativePackageCount"] for row in rows),
        "nativeSbomEntryCount": sum(row["sbom"]["nativeStatus"] is not None for row in rows),
        "dependencyLicenseEvidence": (dependency_license_summary or {}).get("summary", dependency_license_summary),
        "dependencyLicenseSupplement": (dependency_supplement_doc or {}).get("summary"),
        "externalLicenseSupplementRound3": (external_supplement_doc or {}).get("summary"),
        "dependencyLicenseSupplementRound2": (dependency_supplement2_doc or {}).get("summary"),
        "externalSbomRemediationRound1": (external_sbom_remediation_doc or {}).get("summary"),
        "localConflictRemediationRound1": (local_conflict_doc or {}).get("summary"),
        "stagedOriginLicenseRound1": (staged_origin_doc or {}).get("summary"),
        "sentryFslScopeReview": (sentry_review_doc or {}).get("summary"),
        "rootApacheCoverage": (local_conflict_doc or {}).get("crossCuttingRootApacheQuestions"),
        "veo025Reconstruction": {
            "sourceCommit": (veo_doc.get("versionAuthority") or {}).get("pinnedSourceCommit"),
            "packageCount": len((veo_sbom or {}).get("packages") or []),
            "upstreamLockAvailable": (veo_doc.get("dependencyResolution") or {}).get("upstreamLockAvailable"),
            "notAnExactReleaseProof": True,
        } if veo_doc else None,
        "entriesWithTransitiveRestrictionCandidates": sum(row["dependencyLicenseEvidence"]["restrictedCandidateCount"] > 0 for row in rows),
        "manualPrimaryDeclarationReviewNotes": [
            "lxml 6.2.1 primary METADATA license is BSD-3-Clause; UNLICENSED candidate came from aggregated text and is not a commercial exclusion.",
            "packaging 26.4 primary METADATA expression is Apache-2.0 OR BSD-2-Clause; setuptools 84.2.1 primary expression is MIT.",
            "numpy 2.5.5 primary expression is BSD-3-Clause AND 0BSD AND MIT AND Zlib AND CC0-1.0; GPL candidates in aggregated texts require component-level attribution review, not blanket GPL classification.",
            "CloakBrowser wrapper MIT does not cover its proprietary no-redistribution Chromium binary; public:cloakbrowser is explicitly excluded.",
        ],
        "releaseAllowedCount": sum(row["releaseAllowed"] for row in rows),
        "blockedCount": sum(bool(row["releaseBlockers"]) for row in rows),
        "smokePassedCount": sum(row["smoke"]["status"] == "passed-help" for row in rows),
        "evidenceGapCounts": dict(sorted(Counter(gap for row in rows for gap in row["evidenceGaps"]).items())),
        "legalDecisionCounts": dict(sorted(Counter(item for row in rows for item in row["legalDecisionsRequired"]).items())),
        "unblockOwnerEntryCounts": dict(sorted(Counter(item for row in rows for item in row["unblockOwners"]).items())),
        "important": "No legal approval is inferred. A package artifact license candidate, registry declaration, resolved version, or lock hash is not redistribution approval.",
    }
    result = {
        "schemaVersion": SCHEMA_VERSION,
        "commit": PINNED_COMMIT,
        "catalogSHA256": sha256(catalog_path),
        "inputs": {
            path: {"present": Path(path).is_file(), "sha256": sha256(Path(path)) if Path(path).is_file() else None}
            for path in (args.provenance, args.local_inventory, args.root_artifacts, args.sbom, args.all_groups_sbom, args.native_sbom, args.dependency_licenses, args.external_license_supplement, args.dependency_license_supplement, args.dependency_license_supplement_round2, args.external_sbom_remediation, args.local_conflict_remediation, args.staged_origin_licenses, args.sentry_fsl_review, args.veo_reconciliation)
        },
        "summary": summary,
        "entries": rows,
    }
    output = Path(args.output)
    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    summary_path = output.with_suffix(".summary.json")
    summary_path.write_text(json.dumps({"schemaVersion": SCHEMA_VERSION, "catalogSHA256": result["catalogSHA256"], "inputs": result["inputs"], "summary": summary}, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(json.dumps(summary, ensure_ascii=False, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
