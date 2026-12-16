#!/usr/bin/env python3
"""Round-1 factual triage of CLI-Anything root-license contradictions.

Read-only with respect to Vendor, the inventory, catalog and compliance ledger.
The only default write is build/verification/local-conflict-remediation-round1.json.
No network access, package execution or legal approval is performed.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import re
from collections import Counter
from pathlib import Path
from typing import Any, Dict, Iterable, List, Optional, Tuple

SCHEMA_VERSION = 1
OUTPUT_REL = "build/verification/local-conflict-remediation-round1.json"
INVENTORY_REL = "build/verification/local-license-inventory.json"
ARTIFACT_REL = "build/verification/root-artifact-licenses.json"
CATALOG_REL = "Vendor/CLI-Anything/catalog.json"
LEDGER_REL = "build/verification/compliance-ledger.json"
RESOURCE_MANIFEST_REL = "Resources/CLIAnything/resource-manifest.json"
VENDOR_ROOT_REL = "Vendor/CLI-Anything"
FULL_UPSTREAM_REL = "build/cli-anything-audit"
CANONICAL_REPL_REL = "build/cli-anything-audit/cli-anything-plugin/repl_skin.py"

STAGED = (
    "zotero adguardhome cc-switch eth2-quickstart freecad intelwatch joplin "
    "mailchimp mermaid mubu openrefine sketch unimol_tools wiremock"
).split()

# These anchors identify observed integration/provenance facts, not legal
# conclusions. Line ranges are intentionally narrow and the whole file is
# hashed so later changes can be detected.
ANCHORS: Dict[str, List[Tuple[str, int, str]]] = {
    "harnesses/zotero": [
        ("agent-harness/ZOTERO.md", 55, "The implementation is derived from installed Zotero source."),
        ("agent-harness/ZOTERO.md", 63, "Named omni.ja source anchors; no host source snapshot is vendored here."),
        ("agent-harness/ZOTERO.md", 50, "Documented rule: do not reimplement translators or citeproc."),
        ("agent-harness/setup.py", 45, "Python dependencies only; no Zotero source package dependency declared."),
    ],
    "harnesses/adguardhome": [
        ("agent-harness/cli_anything/adguardhome/utils/adguardhome_backend.py", 40, "Install instructions reference AdGuardHome scripts/Docker."),
        ("agent-harness/ADGUARDHOME.md", 16, "References an OpenAPI specification in AdGuardHome source."),
    ],
    "harnesses/cc-switch": [
        ("agent-harness/CCSWITCH.md", 16, "Documents reads from the CC Switch SQLite database and config files."),
        ("agent-harness/cli_anything/ccswitch/README.md", 117, "States that the harness reads the local CC Switch database."),
    ],
    "harnesses/eth2-quickstart": [
        ("agent-harness/cli_anything/eth2_quickstart/core/project.py", 9, "ETH2QS_REPO_ROOT identifies a separate user-provided checkout."),
        ("agent-harness/cli_anything/eth2_quickstart/core/project.py", 29, "Requires scripts/eth2qs.sh in that separate checkout."),
        ("agent-harness/cli_anything/eth2_quickstart/utils/eth2qs_backend.py", 51, "Invokes the external wrapper and repository scripts."),
    ],
    "harnesses/freecad": [
        ("agent-harness/cli_anything/freecad/utils/freecad_backend.py", 25, "Locates/installs external FreeCADCmd; this is invocation evidence."),
        ("agent-harness/setup.py", 12, "Apache-2.0 harness declaration."),
    ],
    "harnesses/intelwatch": [
        ("agent-harness/cli_anything/intelwatch/intelwatch_cli.py", 18, "Executes npx intelwatch; no host source copy is indicated by this anchor."),
    ],
    "harnesses/joplin": [
        ("agent-harness/cli_anything/joplin/utils/joplin_backend.py", 14, "Locates the external joplin binary."),
        ("agent-harness/cli_anything/joplin/utils/joplin_backend.py", 107, "Runs the external binary via subprocess."),
    ],
    "harnesses/mailchimp": [
        ("agent-harness/cli_anything/mailchimp/_codegen/generate.py", 1, "Generator converts the Mailchimp Swagger specification into command modules."),
        ("agent-harness/cli_anything/mailchimp/_codegen/generate.py", 7, "Generated command files are committed; users do not run the generator."),
        ("agent-harness/cli_anything/mailchimp/_codegen/generate.py", 26, "Specification URL: mailchimp-client-lib-codegen/spec/marketing.json."),
        ("agent-harness/MAILCHIMP.md", 121, "Documents verbatim repl_skin.py copying from cli-anything-plugin."),
    ],
    "harnesses/mermaid": [
        ("agent-harness/cli_anything/mermaid/utils/mermaid_backend.py", 12, "Uses configurable Mermaid rendering/live web services."),
        ("agent-harness/cli_anything/mermaid/utils/mermaid_backend.py", 39, "Uses urllib requests to the renderer; not source-copy evidence."),
    ],
    "harnesses/mubu": [
        ("agent-harness/MUBU.md", 18, "Documents private Mubu API endpoints and local token/user context."),
        ("agent-harness/mubu_probe.py", 829, "Fetches a remote Mubu document through the API."),
    ],
    "harnesses/openrefine": [
        ("agent-harness/cli_anything/openrefine/utils/openrefine_backend.py", 14, "Requires a separately running OpenRefine backend."),
        ("agent-harness/e2e.backend.json", 12, "Test configuration points to an external OpenRefine release archive."),
    ],
    "harnesses/sketch": [
        ("agent-harness/package.json", 16, "Declares sketch-constructor and commander dependencies; no Sketch source dependency."),
        ("agent-harness/package-lock.json", 2804, "jszip 3.10.1 lock entry."),
        ("agent-harness/package-lock.json", 2808, "jszip license expression is (MIT OR GPL-3.0-or-later)."),
        ("agent-harness/package-lock.json", 3405, "Lock entry for direct dependency sketch-constructor 1.26.0."),
        ("agent-harness/package-lock.json", 3415, "sketch-constructor declares jszip ^3.4.0; this is a transitive lockfile relationship, not a harness GPL declaration."),
    ],
    "harnesses/unimol_tools": [
        ("agent-harness/cli_anything/unimol_tools/utils/unimol_backend.py", 8, "Imports MolTrain/MolPredict/UniMolRepr from installed unimol_tools."),
        ("agent-harness/cli_anything/unimol_tools/utils/weights.py", 20, "Imports weighthub from the installed package for model weights."),
        ("agent-harness/docs/README.md", 211, "Says the harness follows the same license as CLI-Anything and Uni-Mol Tools, without an identifier."),
    ],
    "harnesses/wiremock": [
        ("agent-harness/cli_anything/wiremock/utils/client.py", 2, "HTTP client using requests; API interaction is not source-copy evidence."),
    ],
    "harnesses/cloudcompare": [
        ("agent-harness/setup.py", 30, "GPLv3 classifier is on the harness package itself."),
        ("agent-harness/cli_anything/cloudcompare/utils/cc_backend.py", 9, "References CloudCompare command-line mode documentation."),
        ("agent-harness/cli_anything/cloudcompare/utils/cc_backend.py", 43, "Locates/invokes an external CloudCompare executable."),
    ],
    "harnesses/eez-studio": [
        ("agent-harness/setup.py", 37, "GPLv3 classifier is on the harness package itself."),
        ("agent-harness/cli_anything/eez_studio/utils/eez_studio_backend.py", 3, "Edits project JSON and invokes build/export tooling."),
        ("agent-harness/cli_anything/eez_studio/utils/eez_studio_backend.py", 24, "Install/build guidance references the separate eez-open/studio repository."),
    ],
    "harnesses/videocaptioner": [
        ("agent-harness/setup.py", 23, "GPLv3 classifier is on the harness package itself."),
        ("agent-harness/setup.py", 17, "Project URL points to WEIFENG2333/VideoCaptioner."),
        ("agent-harness/cli_anything/videocaptioner/utils/vc_backend.py", 1, "Describes a subprocess wrapper for the videocaptioner command."),
        ("agent-harness/cli_anything/videocaptioner/utils/vc_backend.py", 55, "Invokes the external command."),
    ],
    "harnesses/siyuan": [
        ("agent-harness/setup.py", 35, "MIT classifier conflicts with the README AGPL statement."),
        ("agent-harness/cli_anything/siyuan/README.md", 143, "AGPL-3.0 (same as SiYuan); scope and host version are not independently proven here."),
        ("agent-harness/cli_anything/siyuan/core/client.py", 67, "HTTP client to SiYuan; API use alone is not source-copy evidence."),
    ],
    "harnesses/browser": [
        ("agent-harness/setup.py", 29, "license=MIT plus MIT classifier."),
        ("agent-harness/cli_anything/browser/README.md", 264, "README says Apache License 2.0 and links to CLI-Anything."),
        ("agent-harness/cli_anything/browser/README.md", 258, "Links to the separate DOMShell project."),
        ("agent-harness/cli_anything/browser/utils/domshell_backend.py", 29, "Imports MCP client interfaces and communicates with DOMShell."),
    ],
    "harnesses/musescore": [
        ("agent-harness/setup.py", 26, "Harness classifier is MIT."),
        ("agent-harness/MUSESCORE.md", 9, "GPL v3 appears in the host software overview, not as the harness declaration."),
        ("agent-harness/MUSESCORE.md", 13, "Describes invoking the separate mscore binary for rendering/conversion."),
    ],
    "harnesses/notebooklm": [
        ("agent-harness/ATTRIBUTION.md", 23, "States a composition-over-copying boundary and no vendoring of NotebookLM implementation code."),
        ("agent-harness/THIRD_PARTY_NOTICES.md", 9, "Describes interoperability with the separate notebooklm-py CLI."),
    ],
    "harnesses/n8n": [
        ("agent-harness/setup.py", 30, "Named author metadata: Juan Jose Sanchez Bernal."),
        ("agent-harness/cli_anything/n8n/n8n_cli.py", 164, "Comment says repl_skin.py is a verbatim copy of the plugin's."),
    ],
}

SPECIAL_COPY = {
    "harnesses/zotero": {
        "status": "documented-derivation-host-comparison-not-completed",
        "conclusion": "The document says 'derived from' installed Zotero source and names source anchors. This is a lead, not file-level proof of copied code; the pinned host source/version and a similarity comparison are absent.",
        "hostSourceCorpusAvailable": False,
    },
    "harnesses/mailchimp": {
        "status": "generated-command-code-spec-provenance-review-needed",
        "conclusion": "Thirty command modules are documented as generated from an external Swagger/OpenAPI specification. This is not proof of copied Mailchimp host source; specification provenance and generated-code notice terms remain unreviewed.",
        "hostSourceCorpusAvailable": False,
    },
    "harnesses/notebooklm": {
        "status": "documented-composition-boundary-no-copy-lead",
        "conclusion": "Attribution expressly says composition over copying and no vendoring of NotebookLM implementation code; this statement was not independently verified against a host source corpus.",
        "hostSourceCorpusAvailable": False,
    },
}

HOST_REVIEW = {
    "harnesses/zotero": "Zotero copyright/license reviewer + HKUDS/package contributor; compare named Zotero 7.0.32 source files with staged harness before deciding whether derivative/copyleft obligations apply.",
    "harnesses/siyuan": "SiYuan maintainers/legal if any copied/adapted source is found; first reconcile the harness README AGPL and setup MIT statements with HKUDS contributors.",
    "harnesses/cloudcompare": "CloudCompare legal/host maintainers only if source copying or derivative bundling is found; reconcile the harness GPL classifier with its authors and HKUDS.",
    "harnesses/eez-studio": "EEZ Studio/EEZ framework maintainers only if host code is copied or their build artifacts are distributed; reconcile the harness GPL classifier with its authors and HKUDS.",
    "harnesses/videocaptioner": "VideoCaptioner maintainers and listed author Weifeng; determine whether the GPL classifier describes the harness or host and whether any host code was copied.",
    "harnesses/musescore": "No host-copied source indicator in this round; keep MuseScore host GPL review separate from the MIT harness metadata and review any distributed host binary separately.",
    "harnesses/mailchimp": "HKUDS/package contributors + Mailchimp specification/codegen rightsholder if the spec or generated output is redistributed; review API terms separately.",
    "harnesses/sketch": "Review sketch-constructor/jszip and other resolved npm dependencies before release; Sketch host application terms and any bundled Sketch SDK/assets are separate.",
    "harnesses/unimol_tools": "Uni-Mol Tools/model-weight rightsholders for the separately installed package, weights and any future bundled artifacts; clarify the ambiguous 'same license' sentence.",
    "harnesses/eth2-quickstart": "eth2-quickstart rightsholders for the separately supplied repository/scripts; this round did not establish that those scripts enter Resources.",
}

CATEGORY = {
    "harnesses/browser": "internal-mit-manifest-vs-apache-readme",
    "harnesses/siyuan": "internal-mit-manifest-vs-agpl-readme",
    "harnesses/musescore": "mit-harness-declaration-with-separate-host-gpl-reference",
    "harnesses/cloudcompare": "gpl3-harness-classifier-scope-and-authority-unconfirmed",
    "harnesses/eez-studio": "gpl3-harness-classifier-scope-and-authority-unconfirmed",
    "harnesses/videocaptioner": "gpl3-harness-classifier-scope-and-authority-unconfirmed",
}

PRIORITY = {
    "harnesses/zotero": "P0-host-derivation-lead",
    "harnesses/cloudcompare": "P0-copyleft-declaration",
    "harnesses/eez-studio": "P0-copyleft-declaration",
    "harnesses/videocaptioner": "P0-copyleft-declaration",
    "harnesses/siyuan": "P0-copyleft-and-internal-conflict",
    "harnesses/browser": "P1-internal-declaration-conflict",
    "harnesses/musescore": "P1-separate-host-gpl-reference",
    "harnesses/mailchimp": "P1-staged-generated-code-and-verbatim-template",
    "harnesses/eth2-quickstart": "P1-staged-external-script-boundary",
    "harnesses/sketch": "P1-staged-lockfile-copyleft-choice",
    "harnesses/unimol_tools": "P1-staged-ambiguous-host-license-and-weights",
}

COPY_PHRASE_RE = re.compile(
    r"(?i)(?:verbatim\s+copy|copied\s+from|ported\s+from|adapted\s+from|"
    r"vendored\s+from|borrowed\s+from|translated\s+from|"
    r"derived\s+from[^\n]{0,100}(?:source|implementation|code))"
)
SCAN_SUFFIXES = {".py", ".js", ".mjs", ".ts", ".cs", ".sh", ".md", ".json", ".toml"}
NOISE = (
    "exported from", "imported from", "copied from recorded locations",
    "derived from *base*", "derived from part", "derived from filename",
    "derived from preset", "derived from the project", "derived from pid",
    "summary of what will be exported", "could not be imported from",
)


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def file_sha(path: Path) -> str:
    return sha256_bytes(path.read_bytes())


def rel(path: Path, root: Path) -> str:
    return path.relative_to(root).as_posix()


def read_json(path: Path) -> Any:
    return json.loads(path.read_text(encoding="utf-8"))


def tree_hashes(root: Path) -> Dict[str, str]:
    if not root.exists():
        return {}
    result = {}
    for path in sorted(p for p in root.rglob("*") if p.is_file()):
        if "__pycache__" in path.parts or path.suffix == ".pyc":
            continue
        result[path.relative_to(root).as_posix()] = file_sha(path)
    return result


def aggregate_hashes(hashes: Dict[str, str]) -> str:
    h = hashlib.sha256()
    for path, digest in sorted(hashes.items()):
        h.update(path.encode("utf-8"))
        h.update(b"\0")
        h.update(digest.encode("ascii"))
        h.update(b"\n")
    return h.hexdigest()


def evidence(root: Path, vendor_root: Path, package_key: str, path_in_package: str,
             line: Optional[int] = None, note: Optional[str] = None) -> Dict[str, Any]:
    absolute = vendor_root / package_key / path_in_package
    item: Dict[str, Any] = {
        "path": f"{VENDOR_ROOT_REL}/{package_key}/{path_in_package}",
        "sha256": file_sha(absolute),
        "exists": absolute.is_file(),
    }
    if line is not None:
        item["line"] = line
        lines = absolute.read_text(encoding="utf-8", errors="replace").splitlines()
        if 1 <= line <= len(lines):
            item["excerpt"] = lines[line - 1].strip()[:1000]
    if note:
        item["note"] = note
    return item


def published_artifact(package: Dict[str, Any], artifact_package: Dict[str, Any],
                       root: Path) -> Dict[str, Any]:
    documents = []
    seen_docs = set()
    declarations = []
    seen_decls = set()
    for artifact in artifact_package.get("artifacts", []):
        relationship = artifact.get("versionRelationship")
        version = artifact.get("version")
        for decl in artifact.get("declarations", []):
            key = (relationship, decl.get("path"), decl.get("raw"),
                   tuple(decl.get("spdxCandidates", [])))
            if key in seen_decls:
                continue
            seen_decls.add(key)
            declarations.append({
                "version": version,
                "versionRelationship": relationship,
                "path": decl.get("path"),
                "raw": decl.get("raw"),
                "spdxCandidates": decl.get("spdxCandidates", []),
            })
        for doc in artifact.get("evidenceFiles", []):
            stored = doc.get("documentPath")
            stored_sha = None
            stored_verified = None
            if stored:
                stored_path = root / stored
                if stored_path.is_file():
                    stored_sha = file_sha(stored_path)
                    stored_verified = stored_sha == doc.get("sha256")
            key = (relationship, doc.get("archivePath"), doc.get("sha256"))
            if key in seen_docs:
                continue
            seen_docs.add(key)
            documents.append({
                "version": version,
                "versionRelationship": relationship,
                "archivePath": doc.get("archivePath"),
                "storedEvidencePath": stored,
                "archiveMemberSHA256": doc.get("sha256"),
                "storedDocumentSHA256": stored_sha,
                "storedDocumentMatchesArchiveHash": stored_verified,
                "detectedSpdx": doc.get("detectedSpdx", []),
                "fullTextCandidate": doc.get("fullTextCandidate"),
                "noticeLikeCopyrightLines": [
                    c for c in doc.get("copyrightLines", []) if c.get("noticeLike")
                ],
            })
    return {
        "status": artifact_package.get("status"),
        "requestedVersion": artifact_package.get("requestedVersion"),
        "selectedVersion": artifact_package.get("selectedVersion"),
        "selection": artifact_package.get("selection"),
        "sourceCommitCorrespondence": artifact_package.get("sourceCommitCorrespondenceStatus"),
        "pinnedRepositoryURLFound": (
            (artifact_package.get("registry", {}).get("identity") or {}).get("pinnedRepositoryURLFound")
        ),
        "declarationSignals": declarations,
        "licenseDocuments": documents,
        "limitation": "Registry metadata/artifacts do not prove source-commit correspondence; latest-fallback evidence cannot be assigned to the pinned Vendor tree without further provenance.",
    }


def copyleft_scope(key: str, package: Dict[str, Any]) -> Dict[str, Any]:
    """Separate harness metadata, host descriptions and dependency expressions."""
    signals = []
    for decl in package.get("declarations", []):
        spdx = decl.get("spdxCandidates", [])
        if not any(x in {"GPL-3.0", "AGPL-3.0"} for x in spdx):
            continue
        if key == "harnesses/siyuan":
            scope = "ambiguous-harness-readme-says-same-as-host-while-setup-classifier-says-MIT"
        elif key in {
            "harnesses/cloudcompare", "harnesses/eez-studio",
            "harnesses/videocaptioner",
        }:
            scope = "harness-package-classifier-not-merely-a-host-overview-reference; basis and rightsholder authority unresolved"
        else:
            scope = "unresolved-harness-declaration"
        signals.append({
            "spdxCandidates": spdx,
            "kind": decl.get("kind"),
            "path": f"{VENDOR_ROOT_REL}/{key}/{decl.get('path')}",
            "line": decl.get("line") or decl.get("firstDeclarationLine"),
            "raw": decl.get("raw"),
            "scopeClassification": scope,
            "provesHostCodeCopied": False,
        })
    if key == "harnesses/musescore":
        signals.append({
            "spdxCandidates": ["GPL-3.0"],
            "kind": "host-software-overview-only",
            "path": f"{VENDOR_ROOT_REL}/{key}/agent-harness/MUSESCORE.md",
            "line": 9,
            "raw": "License: GPL v3",
            "scopeClassification": "host-application-reference; the harness's own setup classifier remains MIT",
            "provesHostCodeCopied": False,
        })
    if key == "harnesses/sketch":
        signals.append({
            "spdxCandidates": ["MIT", "GPL-3.0-or-later"],
            "kind": "transitive-npm-lockfile-license-expression",
            "path": f"{VENDOR_ROOT_REL}/{key}/agent-harness/package-lock.json",
            "line": 2808,
            "raw": "(MIT OR GPL-3.0-or-later)",
            "packageName": "jszip",
            "relationship": "jszip <- sketch-constructor <- harness package.json",
            "scopeClassification": "dependency dual-license expression, not a harness/host GPL declaration; selected terms and actual installed dependency artifacts remain unaudited",
            "provesHostCodeCopied": False,
        })
    return {
        "hasGplOrAgplSignal": bool(signals),
        "signals": signals,
        "other55OrOtherPackagesNote": "Only the packages listed here received explicit GPL/AGPL scope classification in this round; absence of a signal does not clear transitive dependencies.",
    }


def scan_copy_phrases(vendor_package: Path, package_key: str) -> List[Dict[str, Any]]:
    hits = []
    for path in sorted(p for p in vendor_package.rglob("*") if p.is_file()):
        if path.suffix.lower() not in SCAN_SUFFIXES or "package-lock" in path.name:
            continue
        try:
            lines = path.read_text(encoding="utf-8", errors="replace").splitlines()
        except OSError:
            continue
        for lineno, line in enumerate(lines, 1):
            if not COPY_PHRASE_RE.search(line):
                continue
            low = line.lower()
            if any(noise in low for noise in NOISE):
                continue
            hits.append({
                "path": f"{VENDOR_ROOT_REL}/{package_key}/{path.relative_to(vendor_package).as_posix()}",
                "line": lineno,
                "sha256": file_sha(path),
                "excerpt": line.strip()[:500],
            })
    return hits


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, default=Path(__file__).resolve().parents[2])
    parser.add_argument("--output", type=Path)
    args = parser.parse_args()
    root = args.root.resolve()
    output = args.output or (root / OUTPUT_REL)

    inventory_path = root / INVENTORY_REL
    artifact_path = root / ARTIFACT_REL
    catalog_path = root / CATALOG_REL
    ledger_path = root / LEDGER_REL
    resource_manifest_path = root / RESOURCE_MANIFEST_REL
    vendor_root = root / VENDOR_ROOT_REL

    watched = [inventory_path, artifact_path, catalog_path, ledger_path, resource_manifest_path]
    before_hashes = {rel(p, root): file_sha(p) for p in watched}
    vendor_tree_before = aggregate_hashes(tree_hashes(vendor_root))

    inventory = read_json(inventory_path)
    artifacts = read_json(artifact_path)
    catalog = read_json(catalog_path)
    ledger = read_json(ledger_path)
    resource_manifest = read_json(resource_manifest_path)
    packages = inventory["packages"]
    artifact_by_key = {p["packageKey"]: p for p in artifacts["packages"]}
    catalog_by_id = {e["id"]: e for e in catalog["entries"]}
    included_ids = set(resource_manifest["includedEntryIds"])

    canonical_repl = root / CANONICAL_REPL_REL
    canonical_repl_sha = file_sha(canonical_repl)
    root_license_candidates = [
        ("requested-vendor-root", root / "Vendor/CLI-Anything/LICENSE"),
        ("vendor-mirror", root / "Vendor/CLI-Anything/licenses/HKUDS-CLI-Anything-Apache-2.0.txt"),
        ("full-pinned-upstream", root / "build/cli-anything-audit/LICENSE"),
        ("staged-resources-root", root / "Resources/CLIAnything/HKUDS-CLI-Anything-Apache-2.0.txt"),
    ]
    root_license_files = [
        {
            "role": role,
            "path": path.relative_to(root).as_posix(),
            "exists": path.is_file(),
            "sha256": file_sha(path) if path.is_file() else None,
        }
        for role, path in root_license_candidates
    ]
    canonical_contributing = root / FULL_UPSTREAM_REL / "CONTRIBUTING.md"
    contributing_text = canonical_contributing.read_text(encoding="utf-8")
    explicit_cla = bool(re.search(
        r"(?i)(?:contributor\s+license\s+agreement|copyright\s+assignment|"
        r"contributions?\s+(?:are|is)\s+(?:licensed|submitted)\s+under\s+(?:the\s+)?same)",
        contributing_text,
    ))
    upstream_root_notices = sorted(
        p.name for p in (root / FULL_UPSTREAM_REL).glob("NOTICE*") if p.is_file()
    )
    vendor_root_notices = sorted(
        p.name for p in vendor_root.glob("NOTICE*") if p.is_file()
    )

    items = []
    for package in packages:
        key = package["packageKey"]
        contradicts = package["contradictsRootApache"] is True
        staged_focus = key in {f"harnesses/{name}" for name in STAGED}
        if not (contradicts or staged_focus):
            continue
        if contradicts:
            category = CATEGORY.get(key, "mit-harness-manifest-or-readme-vs-root-apache")
        elif package["rootApacheRelation"] == "no-determinate-package-declaration":
            category = "no-package-declaration-root-apache-only"
        elif package["rootApacheRelation"] == "apache-only-declaration-consistent-text-not-cleared":
            category = "apache-harness-declaration-consistent-but-package-text-and-provenance-missing"
        else:
            category = "other-root-apache-relation"

        declaration_evidence = []
        for decl in package.get("declarations", []):
            declaration_evidence.append({
                "kind": decl.get("kind"),
                "pathInPackage": decl.get("path"),
                "evidencePath": f"{VENDOR_ROOT_REL}/{key}/{decl.get('path')}",
                "fileSHA256": file_sha(vendor_root / key / decl["path"]),
                "line": decl.get("line") or decl.get("firstDeclarationLine"),
                "raw": decl.get("raw"),
                "spdxCandidates": decl.get("spdxCandidates", []),
                "referencesRootLicense": decl.get("referencesRootLicense", False),
            })
        manifest_evidence = []
        for manifest in package.get("manifests", []):
            path = manifest.get("path")
            absolute = vendor_root / key / path
            manifest_evidence.append({
                "pathInPackage": path,
                "evidencePath": f"{VENDOR_ROOT_REL}/{key}/{path}",
                "fileSHA256": file_sha(absolute),
                "inventorySHA256": manifest.get("sha256"),
                "packageName": manifest.get("packageName"),
                "packageVersion": manifest.get("packageVersion"),
                "recognizedDeclaredLicenses": manifest.get("auditDeclaredLicenses", []),
            })

        package_vendor = vendor_root / key
        package_name = key.split("/", 1)[1] if "/" in key else key
        resources_package = root / "Resources" / "CLIAnything" / "harnesses" / package_name
        entry_ids = list(package["entryIds"])
        staged = resources_package.is_dir() and any(i in included_ids for i in entry_ids)
        vendor_hashes = tree_hashes(package_vendor)
        resource_hashes = tree_hashes(resources_package) if resources_package.is_dir() else {}
        mirror = None
        if staged:
            mirror = {
                "comparedFileCountVendor": len(vendor_hashes),
                "comparedFileCountResources": len(resource_hashes),
                "missingFromResources": sorted(set(vendor_hashes) - set(resource_hashes)),
                "extraInResources": sorted(set(resource_hashes) - set(vendor_hashes)),
                "changedFiles": sorted(
                    path for path in set(vendor_hashes) & set(resource_hashes)
                    if vendor_hashes[path] != resource_hashes[path]
                ),
                "allComparedFilesMatch": vendor_hashes == resource_hashes,
                "comparisonExcludes": ["__pycache__", "*.pyc"],
            }

        anchors = [
            evidence(root, vendor_root, key, path, line, note)
            for path, line, note in ANCHORS.get(key, [])
        ]
        phrase_hits = scan_copy_phrases(package_vendor, key)
        exact_repl = []
        repl_path = package_vendor / "agent-harness/cli_anything"
        if repl_path.exists():
            for path in repl_path.rglob("repl_skin.py"):
                digest = file_sha(path)
                if digest == canonical_repl_sha:
                    exact_repl.append({
                        "path": f"{VENDOR_ROOT_REL}/{key}/{path.relative_to(package_vendor).as_posix()}",
                        "sha256": digest,
                        "canonicalPath": CANONICAL_REPL_REL,
                        "classification": "exact-monorepo-plugin-template-copy-not-host-source",
                    })
        template_phrase_hits = [
            hit for hit in phrase_hits if "repl_skin" in hit.get("excerpt", "").lower()
        ]
        template_hash_discrepancy = []
        if template_phrase_hits and not exact_repl:
            for path in (repl_path.rglob("repl_skin.py") if repl_path.exists() else []):
                template_hash_discrepancy.append({
                    "path": f"{VENDOR_ROOT_REL}/{key}/{path.relative_to(package_vendor).as_posix()}",
                    "actualSHA256": file_sha(path),
                    "canonicalSHA256": canonical_repl_sha,
                    "finding": "A comment/document calls the file verbatim, but its pinned hash differs from the current pinned plugin template. Investigate version drift or local modification; do not infer host-source copying.",
                })
        special = SPECIAL_COPY.get(key, {
            "status": "no-explicit-host-copy-lead-in-round1-static-scan",
            "conclusion": "No positive host-source copying marker was established by the narrow phrase scan. This is not proof of independent authorship or absence of copied code; no host source similarity corpus was available for this package.",
            "hostSourceCorpusAvailable": False,
        })
        copy_evidence = {
            **special,
            "strongProvenancePhraseHitsAfterNoiseFilter": phrase_hits,
            "reviewedIntegrationAnchors": anchors,
            "exactInternalTemplateCopies": exact_repl,
            "templateVerbatimClaimButHashDiffers": template_hash_discrepancy,
            "importOrInvocationAloneTreatedAsCopy": False,
            "remainingTest": "If a host source version becomes available, compare named host files and generated/spec-derived material at file, fragment and structural levels; preserve results without assuming imports/APIs equal copying.",
        }

        local_notice_files = []
        for notice in package.get("noticeFiles", []):
            path = notice["path"]
            local_notice_files.append({
                "path": f"{VENDOR_ROOT_REL}/{key}/{path}",
                "sha256": notice.get("sha256") or file_sha(vendor_root / key / path),
                "categories": notice.get("categories", []),
                "fullTextCandidate": notice.get("fullTextCandidate"),
                "noticeOnlyCandidate": notice.get("noticeOnlyCandidate"),
            })
        copyright_lines = package.get("copyrightLines", [])
        catalog_entries = []
        for entry_id in entry_ids:
            entry = catalog_by_id.get(entry_id, {})
            catalog_entries.append({
                "entryId": entry_id,
                "licenseStatusReadOnly": entry.get("licenseStatus"),
                "releaseAllowedReadOnly": entry.get("releaseAllowed"),
                "homepage": entry.get("homepage"),
            })

        actions = [
            "Obtain an authorized harness-specific license/copyright decision from HKUDS and the actual authors/contributors; generic 'contributors' metadata is not a complete rightsholder list.",
            "Reconcile package manifest/README/root Apache statements before changing release status; this report does not select between conflicting terms.",
            "Preserve the applicable full license text and copyright/permission notice at package/entry level; do not substitute the root Apache text for MIT/GPL/AGPL terms.",
            "Complete host-source/dependency/API/service review where flagged; registry labels and imports do not resolve those boundaries.",
        ]
        if package.get("hasInternalDeclarationConflict"):
            actions.insert(0, "Resolve the internal MIT/Apache or MIT/AGPL contradiction with written authority from the harness authors; do not silently choose the more permissive label.")
        if staged:
            actions.insert(0, "Because this package is actually staged in Resources/CLIAnything, clear the distribution evidence gap before release; Vendor/Resources bytes matched in this round.")
        if key in HOST_REVIEW:
            actions.append(HOST_REVIEW[key])
        if local_notice_files:
            actions.append("Review the existing ATTRIBUTION/THIRD_PARTY_NOTICES content for completeness and include required notices in any distributed artifact; a notice link alone is not full license text.")
        else:
            actions.append("No package NOTICE/ATTRIBUTION file was found. Determine whether an upstream NOTICE or retained attribution notice applies; Apache-2.0 section 4(d) is triggered by a Work NOTICE file, so absence of a new NOTICE is not by itself a proven violation.")

        item = {
            "packageKey": key,
            "entryIds": entry_ids,
            "catalogEntryCount": len(entry_ids),
            "selectionReasons": [
                reason for reason, yes in (
                    ("contradictsRootApache", contradicts),
                    ("staged-focus-14", staged_focus),
                    ("priority-host-review", key in ANCHORS or key in CATEGORY),
                ) if yes
            ],
            "factCategory": category,
            "declaredLicenses": package.get("declaredLicenses", []),
            "copyleftScope": copyleft_scope(key, package),
            "rootApacheRelation": package.get("rootApacheRelation"),
            "internalDeclarationConflict": package.get("hasInternalDeclarationConflict"),
            "declarationAmbiguity": package.get("hasDeclarationAmbiguity"),
            "catalogEntriesReadOnly": catalog_entries,
            "declarationEvidence": declaration_evidence,
            "manifestEvidenceWithoutLicenseOrForCrossCheck": manifest_evidence,
            "actualResources": {
                "staged": staged,
                "resourcesPath": f"Resources/CLIAnything/harnesses/{package_name}" if staged else None,
                "includedEntryIds": [i for i in entry_ids if i in included_ids],
                "vendorPath": f"{VENDOR_ROOT_REL}/{key}",
                "mirrorComparison": mirror,
            },
            "copyEvidence": copy_evidence,
            "fullTextAndNotice": {
                "packageLevelLicenseFullTextMissing": package.get("packageLevelLicenseFullTextMissing"),
                "missingFullTextForDeclaredSpdx": package.get("missingFullTextForSpdx", []),
                "localLicenseFiles": package.get("licenseFiles", []),
                "noticeFileMissing": not bool(local_notice_files),
                "packageNoticeFiles": local_notice_files,
                "copyrightLineEvidence": copyright_lines,
                "noticeLikeCopyrightLineCount": sum(1 for c in copyright_lines if c.get("noticeLike")),
                "rootNoticeFilesAtPinnedCheckout": upstream_root_notices,
                "rootNoticeFilesInVendorMirror": vendor_root_notices,
                "noticeConclusion": (
                    "A package ATTRIBUTION/THIRD_PARTY_NOTICES file exists, but completeness and full license texts are unresolved."
                    if local_notice_files else
                    "No package NOTICE/ATTRIBUTION file was found; no root NOTICE file was found in the pinned checkout or Vendor mirror. Whether NOTICE is legally required remains undetermined."
                ),
                "copyrightAuthorizationGap": "Actual copyright holders and contributor authorization are not established by scanned metadata; absence of a notice-like line is not proof that no copyright exists.",
            },
            "authorMetadata": package.get("authorMetadata", []),
            "publishedArtifactEvidence": published_artifact(package, artifact_by_key[key], root),
            "rootApacheCoverage": {
                "rootTextPath": package.get("rootApacheEvidence", {}).get("vendorRootLicensePath") and f"{VENDOR_ROOT_REL}/{package['rootApacheEvidence']['vendorRootLicensePath']}",
                "rootLicenseFileAvailability": root_license_files,
                "requestedVendorRootLicenseAbsent": not (root / "Vendor/CLI-Anything/LICENSE").is_file(),
                "rootTextSHA256": inventory["rootLicense"]["sourceSHA256"],
                "rootCopyrightExcerpt": "Copyright [2026] [HKUDS CLI-Anything Team]",
                "rootCopyrightNoticeLikeInInventory": False,
                "packageSpecificGrantEstablished": False,
                "coverageConclusion": "The repository-root Apache text does not by itself prove a package-specific grant from every author/copyright holder; the bracketed appendix notice and absent package notices require authorized reconciliation.",
                "contributingPath": f"{FULL_UPSTREAM_REL}/CONTRIBUTING.md",
                "contributingSHA256": file_sha(canonical_contributing),
                "explicitCLAOrSameTermsContributionGrantFoundInReviewedContributing": explicit_cla,
                "governanceLimitation": "Only the pinned CONTRIBUTING.md phrase scan was performed; separate CLAs, signed agreements, commit history rights or other repository governance were not established.",
            },
            "reviewPriority": PRIORITY.get(key, "P2-bulk-declaration-reconciliation" if contradicts else "P1-staged-distribution-evidence"),
            "suggestedResponsibleParties": {
                "lead": "HKUDS CLI-Anything maintainers and the listed harness author(s)/actual contributors",
                "copyrightAuthorization": "Every copyright holder of the included harness, template, generated and modified files; obtain contributor list/CLA or other authority as applicable",
                "hostOrSpecReview": HOST_REVIEW.get(key, "Package maintainers; add host/dependency rightsholders if source copying, bundled host artifacts or unresolved dependency obligations are found"),
                "legalApproval": "PinBar legal/compliance reviewer; this factual triage is not legal approval",
            },
            "recommendedActions": actions,
            "unresolved": [
                "No legal conclusion about derivative works, copyleft scope, validity of metadata, dual licensing or sufficiency of notices is made.",
                "No host source similarity comparison, complete transitive dependency audit, service-terms review or contributor authorization audit was completed.",
            ],
        }
        items.append(item)

    category_counts = Counter(i["factCategory"] for i in items)
    contradicted = [i for i in items if "contradictsRootApache" in i["selectionReasons"]]
    staged_items = [i for i in items if i["actualResources"]["staged"]]
    artifact_fulltext = [
        i["packageKey"] for i in contradicted
        if any(d.get("fullTextCandidate") for d in i["publishedArtifactEvidence"]["licenseDocuments"])
    ]
    exact_repl_packages = [
        i["packageKey"] for i in items if i["copyEvidence"]["exactInternalTemplateCopies"]
    ]
    report = {
        "schemaVersion": SCHEMA_VERSION,
        "kind": "local-root-apache-conflict-remediation-round1-factual-triage",
        "deterministic": {
            "generatedAtOmitted": True,
            "sorting": "inventory order (packageKey sorted in source); no absolute paths",
            "network": "none",
            "packageCodeExecution": "none",
            "legalApproval": False,
        },
        "scope": {
            "inventoryPackages": len(packages),
            "contradictedPackagesRequested": 56,
            "stagedPackagesRequested": list(STAGED),
            "outputPackageCount": len(items),
            "contradictedPackageCount": len(contradicted),
            "contradictedCatalogEntryCount": sum(i["catalogEntryCount"] for i in contradicted),
            "stagedPackageCount": len(staged_items),
            "unionNote": "The 56 contradicted packages and 14 staged packages are disjoint at package level; all 70 inventory packages are therefore included once. FreeCAD and Mailchimp were consistent-Apache, and the other 12 staged packages had no determinate declaration.",
            "notModified": [INVENTORY_REL, ARTIFACT_REL, CATALOG_REL, LEDGER_REL],
        },
        "inputs": {
            "pathsAndSHA256": before_hashes,
            "inventoryInputSHA256": before_hashes[INVENTORY_REL],
            "artifactInputSHA256": before_hashes[ARTIFACT_REL],
            "catalogInputSHA256": before_hashes[CATALOG_REL],
            "complianceLedgerInputSHA256": before_hashes[LEDGER_REL],
            "resourceManifestInputSHA256": before_hashes[RESOURCE_MANIFEST_REL],
            "vendorTreeAggregateSHA256Before": vendor_tree_before,
            "vendorCommit": inventory["upstream"]["actualCommit"],
            "canonicalReplSkin": {
                "path": CANONICAL_REPL_REL,
                "sha256": canonical_repl_sha,
            },
        },
        "method": {
            "localEvidence": "Reused inventory declarations and recomputed SHA-256 for each referenced Vendor file; included manifests even when no license was recognized.",
            "resources": "Compared every non-pyc file under each staged package with its Vendor package using relative paths and SHA-256.",
            "copyEvidence": "Reviewed explicit provenance phrases and selected integration anchors; exact-matched repl_skin.py against the pinned plugin canonical file. Imports, API calls, SQLite access and subprocess invocation were not treated as copying. No host source corpus or similarity comparison was available.",
            "publishedArtifacts": "Reused root-artifact-licenses.json and verified saved license-document hashes where present. Registry/source commit correspondence remains unproven.",
            "rootApache": "Recorded the root text hash, appendix copyright line, CONTRIBUTING hash and absence of root NOTICE; did not infer either automatic coverage or automatic invalidity.",
            "notice": "Absence of NOTICE is reported as an evidence gap, not a per-se violation. MIT/GPL/AGPL text and copyright permission obligations differ and require legal review.",
        },
        "summary": {
            "factCategoryCounts": dict(sorted(category_counts.items())),
            "contradictedDeclarationSignalCounts": {
                "packagesContainingMIT": sum("MIT" in i["declaredLicenses"] for i in contradicted),
                "mitOnly": sum(i["declaredLicenses"] == ["MIT"] for i in contradicted),
                "gpl3": sum("GPL-3.0" in i["declaredLicenses"] for i in contradicted),
                "agpl3": sum("AGPL-3.0" in i["declaredLicenses"] for i in contradicted),
                "apache2": sum("Apache-2.0" in i["declaredLicenses"] for i in contradicted),
                "internalConflict": sum(bool(i["internalDeclarationConflict"]) for i in contradicted),
            },
            "staged": {
                "all14MatchedVendorResources": all(
                    i["actualResources"]["mirrorComparison"] and
                    i["actualResources"]["mirrorComparison"]["allComparedFilesMatch"]
                    for i in staged_items
                ),
                "all14FullTextMissing": all(i["fullTextAndNotice"]["packageLevelLicenseFullTextMissing"] for i in staged_items),
                "apacheDeclared": [i["packageKey"] for i in staged_items if "Apache-2.0" in i["declaredLicenses"]],
                "noDeterminateDeclaration": [i["packageKey"] for i in staged_items if not i["declaredLicenses"]],
                "contradictsRootApache": [i["packageKey"] for i in staged_items if i in contradicted],
                "documentedHostDerivationLead": ["harnesses/zotero"],
                "generatedSpecCodeLead": ["harnesses/mailchimp"],
                "externalScriptBoundary": ["harnesses/eth2-quickstart"],
                "lockfileMitOrGplExpression": ["harnesses/sketch"],
                "ambiguousSameLicenseSentence": ["harnesses/unimol_tools"],
            },
            "publishedArtifactFullTextAvailableForContradictedPackages": artifact_fulltext,
            "publishedArtifactFullTextPackageCount": len(artifact_fulltext),
            "exactInternalReplSkinCopyPackageCount": len(exact_repl_packages),
            "exactInternalReplSkinCopyPackages": exact_repl_packages,
            "rootNoticeFilesAtPinnedCheckout": upstream_root_notices,
            "rootNoticeFilesInVendorMirror": vendor_root_notices,
            "packageWithLocalNoticeFiles": [
                i["packageKey"] for i in items if i["fullTextAndNotice"]["packageNoticeFiles"]
            ],
            "legalApprovalGranted": False,
        },
        "crossCuttingRootApacheQuestions": {
            "canRootApacheCoverNewHarnesses": "undetermined-not-established",
            "whyNotAutomatic": [
                "The inventory found no package-level license text for any of the 70 packages and no notice-like copyright line in local package scans.",
                "The root LICENSE appendix retains 'Copyright [2026] [HKUDS CLI-Anything Team]' and does not enumerate individual contributors or other rightsholders.",
                "The reviewed CONTRIBUTING.md contains no explicit CLA/copyright-assignment/same-terms contribution grant phrase; this does not rule out separate agreements or contribution-law analysis.",
                "Fifty-six packages have non-Apache or internally conflicting signals; a root label cannot erase those statements without authorized clarification.",
                "Published MIT/Apache texts and named copyright notices for some releases do not prove that the pinned Vendor commit has the same grant or source provenance.",
            ],
            "missingEvidenceToObtain": [
                "Authoritative list of harness authors and all contributors, including generated/template/modified files and any different upstream copyright holders.",
                "Evidence of authority to license each contribution under the selected terms (CLA, signed grant, explicit contribution terms or copyright assignment as applicable), reviewed by legal.",
                "Reconciliation of root Apache versus package MIT/GPL/AGPL/README statements and any dual-licensing intent.",
                "Applicable full license texts and copyright/permission notices at package or entry level; NOTICE/attribution where triggered by upstream text or distribution.",
                "Host-source similarity/provenance results for zotero and any future positive lead; dependency/spec/model-weight notices for staged packages.",
            ],
        },
        "packages": items,
        "inputIntegrityAfterAnalysis": {
            "pathsAndSHA256": {rel(p, root): file_sha(p) for p in watched},
            "unchanged": before_hashes == {rel(p, root): file_sha(p) for p in watched},
            "vendorTreeAggregateSHA256After": aggregate_hashes(tree_hashes(vendor_root)),
            "vendorTreeUnchanged": vendor_tree_before == aggregate_hashes(tree_hashes(vendor_root)),
        },
    }

    # Structural assertions prevent silent coverage regressions.
    assert len(contradicted) == 56, len(contradicted)
    assert len(staged_items) == 14, len(staged_items)
    assert len(items) == 70, len(items)
    assert sum(i["catalogEntryCount"] for i in contradicted) == 57
    assert report["inputIntegrityAfterAnalysis"]["unchanged"]
    assert report["inputIntegrityAfterAnalysis"]["vendorTreeUnchanged"]

    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(json.dumps({
        "output": rel(output, root) if output.is_relative_to(root) else str(output),
        "packages": len(items),
        "contradicted": len(contradicted),
        "staged": len(staged_items),
        "categories": dict(sorted(category_counts.items())),
        "inputFilesUnchanged": True,
        "vendorTreeUnchanged": True,
    }, ensure_ascii=False, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
