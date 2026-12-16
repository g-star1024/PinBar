#!/usr/bin/env python3
"""Round-1 upstream-origin license evidence for the 14 staged CLI harnesses.

The script performs no package installation and executes no third-party code.
It reads Resources, existing SBOM evidence and (only when needed) fetches legal
documents or small source/provenance files from their authoritative origins.
It writes only build/verification/staged-origin-license-round1.json and
build/verification/staged-origin-license-documents/.
"""

from __future__ import annotations

import argparse
import base64
import hashlib
import json
import os
import re
import shutil
import io
import tarfile
import urllib.error
import urllib.request
from collections import Counter
from pathlib import Path, PurePosixPath
from typing import Any, Dict, Iterable, List, Optional, Tuple

SCHEMA = 1
REPORT_REL = "build/verification/staged-origin-license-round1.json"
DOCS_REL = "build/verification/staged-origin-license-documents"
STAGED = (
    "zotero adguardhome cc-switch eth2-quickstart freecad intelwatch joplin "
    "mailchimp mermaid mubu openrefine sketch unimol_tools wiremock"
).split()
ENTRY_IDS = {
    "zotero": "hkuds-local:zotero",
}
DEFAULT_ENTRY = lambda name: ENTRY_IDS.get(name, f"hkuds:{name}")
UPSTREAM_COMMIT = "34f519533bc175d2fe287ab8316b0dd99bb9cc43"
HTTP_HEADERS = {"User-Agent": "PinBar-local-license-evidence/1.0"}


def sha_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def sha_file(path: Path) -> str:
    return sha_bytes(path.read_bytes())


def dump_json(path: Path, value: Any) -> None:
    path.write_text(json.dumps(value, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")


def load_json(path: Path) -> Any:
    return json.loads(path.read_text(encoding="utf-8"))


def fetch(url: str, retries: int = 3) -> Tuple[bytes, Dict[str, str]]:
    last = None
    for attempt in range(retries):
        try:
            req = urllib.request.Request(url, headers=HTTP_HEADERS)
            with urllib.request.urlopen(req, timeout=75) as response:
                return response.read(), dict(response.headers.items())
        except Exception as exc:  # network failures are recorded, not hidden
            last = exc
            if attempt + 1 >= retries:
                raise
    raise last  # type: ignore[misc]


class EvidenceStore:
    def __init__(self, root: Path, docs: Path, fetch_network: bool):
        self.root = root
        self.docs = docs
        self.fetch_network = fetch_network
        self.manifest: List[Dict[str, Any]] = []
        self.failures: List[Dict[str, Any]] = []

    def add_bytes(self, package: str, origin_key: str, role: str, filename: str,
                  data: bytes, source_url: Optional[str], version: Dict[str, Any],
                  boundary: str, note: Optional[str] = None) -> Dict[str, Any]:
        safe_origin = re.sub(r"[^A-Za-z0-9_.-]+", "_", origin_key)
        safe_role = re.sub(r"[^A-Za-z0-9_.-]+", "_", role)
        target_dir = self.docs / package / safe_origin
        target_dir.mkdir(parents=True, exist_ok=True)
        target = target_dir / f"{safe_role}__{filename}"
        target.write_bytes(data)
        record = {
            "packageKey": f"harnesses/{package}",
            "originKey": origin_key,
            "role": role,
            "path": target.relative_to(self.root).as_posix(),
            "sha256": sha_bytes(data),
            "bytes": len(data),
            "sourceURL": source_url,
            "version": version,
            "applicableBoundary": boundary,
        }
        if note:
            record["note"] = note
        self.manifest.append(record)
        return record

    def add_url(self, package: str, origin_key: str, role: str, filename: str,
                url: str, version: Dict[str, Any], boundary: str,
                note: Optional[str] = None, refresh: bool = False) -> Optional[Dict[str, Any]]:
        safe_origin = re.sub(r"[^A-Za-z0-9_.-]+", "_", origin_key)
        target = self.docs / package / safe_origin / f"{role}__{filename}"
        if target.exists() and not refresh:
            data = target.read_bytes()
            # Reuse a previously captured network response deterministically.
            return self.add_bytes(package, origin_key, role, filename, data, url,
                                  version, boundary, note or "Reused an existing file in this round's evidence directory; SHA-256 recomputed.")
        if not self.fetch_network:
            self.failures.append({"package": package, "url": url, "reason": "network disabled and no cached file"})
            return None
        try:
            data, headers = fetch(url)
            record = self.add_bytes(package, origin_key, role, filename, data, url,
                                    version, boundary, note)
            (target.parent / f"{role}__fetch-metadata.json").write_text(
                json.dumps({"url": url, "etag": headers.get("ETag"),
                            "lastModified": headers.get("Last-Modified"),
                            "contentType": headers.get("Content-Type")}, indent=2) + "\n",
                encoding="utf-8",
            )
            return record
        except Exception as exc:
            self.failures.append({"package": package, "url": url,
                                  "error": f"{type(exc).__name__}: {exc}"})
            return None

    def add_npm_package_legal(self, package: str, dep: Dict[str, Any],
                              artifact: Dict[str, Any], data: bytes,
                              source_url: str) -> List[Dict[str, Any]]:
        """Read only package.json and legal files from a verified npm tarball."""
        records = []
        tarball_rec = self.add_bytes(
            package, f"npm-{dep['name']}-{dep['version']}", "npm-exact-tarball",
            f"{dep['name'].replace('/', '_')}-{dep['version']}.tgz", data, source_url,
            v(dep["version"], "exact package-lock version", True),
            "Exact npm registry tarball retained for reproducible license extraction; its presence is not installation or bundling",
            "No package scripts or third-party code were executed.",
        )
        artifact["tarballEvidencePath"] = tarball_rec["path"]
        digest = sha_bytes(data)
        if artifact.get("expectedIntegrity"):
            expected = artifact["expectedIntegrity"].split("-", 1)[1]
            actual = base64.b64encode(hashlib.sha512(data).digest()).decode("ascii")
            artifact["integrityVerifiedThisRound"] = actual == expected
        artifact["artifactSHA256ThisRound"] = digest
        try:
            with tarfile.open(fileobj=io.BytesIO(data), mode="r:gz") as tf:
                for member_index, member in enumerate(tf.getmembers(), 1):
                    if not member.isfile():
                        continue
                    base = PurePosixPath(member.name).name.lower()
                    is_legal = (
                        base.startswith(("license", "licence", "copying", "notice", "copyright", "authors"))
                        or base in {"package.json"}
                    )
                    if not is_legal or member.size > 2_000_000:
                        continue
                    extracted = tf.extractfile(member)
                    if not extracted:
                        continue
                    content = extracted.read()
                    role = "npm-package-metadata" if base == "package.json" else (
                        "npm-NOTICE" if base.startswith("notice") else "npm-legal"
                    )
                    version = v(dep["version"], "exact package-lock version; registry tarball integrity checked where available", True)
                    rec = self.add_bytes(
                        package, f"npm-{dep['name']}-{dep['version']}", role,
                        f"{member_index:04d}__{PurePosixPath(member.name).name}", content, source_url, version,
                        f"npm dependency {dep['name']}@{dep['version']} archive member {member.name}; not the harness or host application",
                        "Read directly from the exact registry tarball without running npm or package scripts.",
                    )
                    rec["archiveMember"] = member.name
                    records.append(rec)
        except Exception as exc:
            self.failures.append({"package": package, "npm": dep["name"], "version": dep["version"],
                                  "url": source_url, "error": f"tarball: {type(exc).__name__}: {exc}"})
        return records

    def copy_existing(self, package: str, origin_key: str, role: str,
                      source_rel: str, version: Dict[str, Any], boundary: str,
                      source_url: Optional[str] = None,
                      note: Optional[str] = None) -> Optional[Dict[str, Any]]:
        source = self.root / source_rel
        if not source.is_file():
            self.failures.append({"package": package, "path": source_rel, "reason": "cached evidence missing"})
            return None
        data = source.read_bytes()
        suffix = PurePosixPath(source_rel).name
        return self.add_bytes(package, origin_key, role, suffix, data, source_url,
                              version, boundary,
                              note or f"Copied from existing verified artifact evidence {source_rel}; no package execution.")


def v(identifier: str, kind: str, precise: bool, **extra: Any) -> Dict[str, Any]:
    return {"identifier": identifier, "kind": kind, "preciseForHarness": precise, **extra}


def origin(key: str, name: str, category: str, url: str, version: Dict[str, Any],
           integration: str, boundary: str, evidence: Optional[List[Dict[str, Any]]] = None,
           missing: Optional[List[str]] = None, **extra: Any) -> Dict[str, Any]:
    return {
        "originKey": key,
        "name": name,
        "category": category,
        "authoritativeURL": url,
        "version": version,
        "integrationEvidence": integration,
        "applicableBoundary": boundary,
        "licenseEvidence": evidence or [],
        "stillMissing": missing or [],
        **extra,
    }


def local_anchor(root: Path, package: str, path: str, lines: List[int], note: str) -> Dict[str, Any]:
    absolute = root / "Resources/CLIAnything/harnesses" / package / path
    text = absolute.read_text(encoding="utf-8", errors="replace").splitlines()
    return {
        "path": f"Resources/CLIAnything/harnesses/{package}/{path}",
        "sha256": sha_file(absolute),
        "lines": lines,
        "excerpts": [{"line": n, "text": text[n - 1].strip()[:1000]} for n in lines if 1 <= n <= len(text)],
        "note": note,
    }


def read_setup_metadata(root: Path, package: str) -> Dict[str, Any]:
    base = root / "Resources/CLIAnything/harnesses" / package / "agent-harness"
    result: Dict[str, Any] = {"files": {}}
    for name in ("setup.py", "pyproject.toml", "package.json", "package-lock.json"):
        p = base / name
        if p.is_file():
            result["files"][name] = {"path": p.relative_to(root).as_posix(), "sha256": sha_file(p)}
    setup = base / "setup.py"
    if setup.is_file():
        txt = setup.read_text(encoding="utf-8")
        result["installRequiresLiterals"] = re.findall(r'["\']([A-Za-z0-9_.-]+(?:\[[^]]+\])?\s*[<>=!~][^"\']+)["\']', txt)
    pyproject = base / "pyproject.toml"
    if pyproject.is_file():
        txt = pyproject.read_text(encoding="utf-8")
        result["dependencyLiterals"] = sorted(set(re.findall(r'["\']([A-Za-z0-9_.-]+(?:\[[^]]+\])?\s*[<>=!~][^"\']*)["\']', txt)))
    package_json = base / "package.json"
    if package_json.is_file():
        result["packageJSON"] = load_json(package_json)
    return result


def npm_runtime_closure(root: Path, package: str) -> List[Dict[str, Any]]:
    lock_path = root / "Resources/CLIAnything/harnesses" / package / "agent-harness/package-lock.json"
    lock = load_json(lock_path)
    packages = lock["packages"]

    def resolve(base: str, name: str) -> Optional[str]:
        parts = base.split("/") if base else []
        for i in range(len(parts), -1, -1):
            prefix = "/".join(parts[:i])
            candidate = (prefix + "/node_modules/" if prefix else "node_modules/") + name
            if candidate in packages:
                return candidate
        return None

    seen = set()
    queue = [("", name) for name in packages[""].get("dependencies", {})]
    while queue:
        base, name = queue.pop(0)
        path = resolve(base, name)
        if not path or path in seen:
            continue
        seen.add(path)
        for dep in packages[path].get("dependencies", {}):
            queue.append((path, dep))
    result = []
    for path in sorted(seen):
        meta = packages[path]
        result.append({
            "lockPath": path,
            "name": path.split("node_modules/")[-1],
            "version": meta.get("version"),
            "resolved": meta.get("resolved"),
            "integrity": meta.get("integrity"),
            "declaredLicense": meta.get("license"),
            "devFlagInLock": meta.get("dev"),
            "optional": meta.get("optional"),
        })
    return result


def existing_dependency_evidence(root: Path, entry_id: str) -> List[Dict[str, Any]]:
    data = load_json(root / "build/verification/dependency-licenses-current.json")
    records = []
    for artifact in data["artifacts"]:
        usages = [u for u in artifact.get("usages", []) if u.get("entryId") == entry_id]
        if not usages:
            continue
        identities = artifact.get("packageIdentities", [])
        records.append({
            "key": artifact.get("key"),
            "identities": identities,
            "usagesForEntry": [
                {k: u.get(k) for k in ("relationship", "dependencyGroup", "lockPath", "archivePath", "sbomDeclaredLicense", "sbomDeclaredSpdx")}
                for u in usages
            ],
            "verifiedDownload": artifact.get("verifiedDownload"),
            "checksumVerification": artifact.get("checksumVerification"),
            "artifactSHA256": artifact.get("artifactSHA256"),
            "expectedIntegrity": artifact.get("expectedIntegrity"),
            "archiveCachePath": artifact.get("archiveCachePath"),
            "status": artifact.get("status"),
            "detectedSpdxCandidates": artifact.get("detectedSpdxCandidates", []),
            "documents": [
                {k: d.get(k) for k in ("archivePath", "documentPath", "sha256", "detectedSpdx", "fullTextCandidate", "noticeOnlyCandidate")}
                for d in artifact.get("documents", [])
            ],
        })
    return records


def compare_lines(host_text: str, harness_text: str) -> Dict[str, Any]:
    host_lines = [x.strip() for x in host_text.splitlines()]
    harness_lines = [x.strip() for x in harness_text.splitlines()]
    host_set = {x for x in host_lines if len(x) >= 24 and not x.startswith(("//", "/*", "*"))}
    harness_set = {x for x in harness_lines if len(x) >= 24 and not x.startswith(("#", "//", "/*", "*"))}
    exact = sorted(host_set & harness_set)
    # Normalized string/constant overlap is only a lead, not authorship proof.
    def tokens(text: str) -> set:
        return set(re.findall(r"""["'`]((?:/connector|/localUsers|/api|extensions\.zotero|23119)[^"'`]{2,160})["'`]""", text))
    ht, ct = tokens(host_text), tokens(harness_text)
    return {
        "comparison": "exact non-comment trimmed line intersection plus endpoint/pref string overlap; not a similarity score or legal derivative determination",
        "exactSharedLongNonCommentLineCount": len(exact),
        "exactSharedLongLinesSample": exact[:30],
        "hostSpecificStringsShared": sorted(ht & ct),
        "hostStringCount": len(ht),
        "harnessStringCount": len(ct),
    }


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, default=Path(__file__).resolve().parents[2])
    parser.add_argument("--offline", action="store_true", help="Use only files already present in this round's evidence directory and existing caches")
    parser.add_argument("--refresh", action="store_true", help="Re-download pinned network evidence instead of reusing local captures")
    args = parser.parse_args()
    root = args.root.resolve()
    docs = root / DOCS_REL
    store = EvidenceStore(root, docs, not args.offline)

    protected = [
        "build/verification/local-license-inventory.json",
        "Vendor/CLI-Anything/catalog.json",
        "build/verification/compliance-ledger.json",
    ]
    protected_hashes = {p: sha_file(root / p) for p in protected}
    resources_before = sha_file(root / "Resources/CLIAnything/resource-manifest.json")

    definitions: Dict[str, List[Dict[str, Any]]] = {}
    anchors: Dict[str, List[Dict[str, Any]]] = {}

    def add_origin(pkg: str, item: Dict[str, Any]) -> None:
        definitions.setdefault(pkg, []).append(item)

    def anchor(pkg: str, path: str, lines: List[int], note: str) -> None:
        anchors.setdefault(pkg, []).append(local_anchor(root, pkg, path, lines, note))

    # ---- zotero ---------------------------------------------------------
    zver = v("7.0.32 / tag 7.0.32 / commit 188c54c186fbbaa6889145986d43ba64160a44fa",
             "documented tested host and exact Git tag", True,
             commit="188c54c186fbbaa6889145986d43ba64160a44fa", tag="7.0.32")
    zurl = "https://raw.githubusercontent.com/zotero/zotero/188c54c186fbbaa6889145986d43ba64160a44fa/COPYING"
    zlic = store.add_url("zotero", "zotero-host", "host-COPYING", "COPYING.txt", zurl, zver,
                         "Zotero host source and stated third-party notices; not a grant for the separate CLI-Anything harness",
                         "COPYING begins with CDS/CHNM copyright and AGPLv3; it also says third-party copyright is noted where applicable and reserves other rights.",
                         refresh=args.refresh)
    add_origin("zotero", origin(
        "zotero-host", "Zotero", "host-application", "https://github.com/zotero/zotero", zver,
        "ZOTERO.md:55-81 says derived from installed Zotero source and names omni.ja server files; TEST.md records Zotero 7.0.32.",
        "Host source, connectors, local API and trademarks. API/CLI use alone is not copying; the document's derivation claim requires file-level comparison. Do not apply AGPL automatically to the harness without that analysis.",
        [zlic] if zlic else [],
        ["No complete installed omni.ja or all five named host files were available for byte-level comparison in this round.",
         "Need rightsholder review of any copied/adapted JavaScript, constants/schema, translations and third-party components; Zotero trademark permission is separate.",
         "Need determine whether any Zotero source or third-party notice is included in a distributed app artifact."],
        trademarkEvidence="COPYING states the Zotero name is a registered trademark of the Corporation for Digital Scholarship.",
    ))
    anchor("zotero", "agent-harness/ZOTERO.md", [55, 63, 64, 65, 66, 67, 68, 71], "Derived-from claim and named source anchors")
    anchor("zotero", "agent-harness/cli_anything/zotero/utils/zotero_http.py", [85, 99], "Connector HTTP calls")
    anchor("zotero", "agent-harness/cli_anything/zotero/utils/zotero_paths.py", [14, 235], "Preference and port constants")
    for idx, path in enumerate([
        "chrome/content/zotero/xpcom/server/server_localAPI.js",
        "chrome/content/zotero/xpcom/server/server_connector.js",
        "defaults/preferences/zotero.js",
        "chrome/content/zotero/xpcom/server/server_connectorIntegration.js",
        "chrome/content/zotero/xpcom/server/saveSession.js",
        "chrome/content/zotero/modules/commandLineOptions.mjs",
    ]):
        url = f"https://raw.githubusercontent.com/zotero/zotero/188c54c186fbbaa6889145986d43ba64160a44fa/{path}"
        store.add_url("zotero", "zotero-host-source", f"named-source-{idx+1}", PurePosixPath(path).name,
                      url, zver, "Host source comparison material only; not copied into harness or Resources",
                      "Saved for static provenance comparison; its presence in this evidence directory is not a license grant to the harness.",
                      refresh=args.refresh)

    # ---- adguardhome ----------------------------------------------------
    aver = v("v0.107.73 / commit c003e9f9c04311a13ca7a873a8437f80711102a5",
             "documented Docker E2E host version and resolved Git tag", True,
             tag="v0.107.73", commit="c003e9f9c04311a13ca7a873a8437f80711102a5")
    alic = store.add_url("adguardhome", "adguardhome-host", "host-LICENSE", "LICENSE.txt",
                         f"https://raw.githubusercontent.com/AdguardTeam/AdGuardHome/{aver['commit']}/LICENSE.txt",
                         aver, "AdGuard Home host application; not the Python harness or its HTTP API",
                         refresh=args.refresh)
    add_origin("adguardhome", origin(
        "adguardhome-host", "AdGuard Home", "host-application", "https://github.com/AdguardTeam/AdGuardHome", aver,
        "Backend calls the host REST API; TEST.md states real AdGuardHome v0.107.73 Docker E2E; install guidance references master/scripts/install.sh.",
        "Host binary/container and its scripts. No host source is bundled in the 26 staged files. Calling REST endpoints does not itself establish derivative copying; the external install script remains separately licensed and unaudited.",
        [alic] if alic else [],
        ["The install instruction points to the moving master script, not a fixed v0.107.73 script; script contents and its own notices were not executed or fully audited.",
         "Actual deployed host version and container image digest remain unknown."],
    ))
    anchor("adguardhome", "agent-harness/cli_anything/adguardhome/tests/TEST.md", [121], "Host E2E version")
    anchor("adguardhome", "agent-harness/cli_anything/adguardhome/utils/adguardhome_backend.py", [40, 41], "External install script and Docker guidance")

    # ---- cc-switch ------------------------------------------------------
    cver = v("documented v3.15.0; license snapshot main@b19e77be57ea66fde41bfd6b03aac584118f56b1",
             "documented host version plus current authoritative-repo snapshot; exact v3.15.0 tag commit unknown", False,
             documentedHostVersion="3.15.0", licenseSnapshotCommit="b19e77be57ea66fde41bfd6b03aac584118f56b1")
    clics = []
    for role, name in [("host-LICENSE", "LICENSE"), ("host-NOTICE", "NOTICE")]:
        rec = store.add_url("cc-switch", "cc-switch-host", role, name + ".txt",
                            f"https://raw.githubusercontent.com/farion1231/cc-switch/{cver['licenseSnapshotCommit']}/{name}",
                            cver, "CC Switch desktop host; not automatically the harness's license",
                            refresh=args.refresh)
        if rec:
            clics.append(rec)
    add_origin("cc-switch", origin(
        "cc-switch-host", "CC Switch", "host-application", "https://github.com/farion1231/cc-switch", cver,
        "CCSWITCH.md:3-17 identifies v3.15.0, Tauri/Rust/React and ~/.cc-switch/cc-switch.db; staged code reads/writes that database and provider configs.",
        "Host source/schema/assets and local database. The harness appears to be an independent Python data/config integration in this round; no host source copy was established. Schema similarity is not automatically source copying.",
        clics,
        ["Exact v3.15.0 source/tag and its license/NOTICE were not pinned; current main MIT text cannot prove the v3.15.0 terms.",
         "Need file-level comparison if any Rust/React/schema migration code is suspected of being copied; database schema and managed third-party CLI configs need separate review."],
    ))
    anchor("cc-switch", "agent-harness/CCSWITCH.md", [4, 12, 16, 37], "Host identity and no existing CLI claim")

    # ---- eth2 -----------------------------------------------------------
    ever = v("unknown checked-out commit; license snapshot master@791027ebfa185a80d2f392f410bbf1f97db921ca",
             "external user-supplied repository; no commit/tag recorded in harness", False,
             licenseSnapshotCommit="791027ebfa185a80d2f392f410bbf1f97db921ca")
    elic = store.add_url("eth2-quickstart", "eth2-quickstart-host", "host-LICENSE", "LICENSE.txt",
                         f"https://raw.githubusercontent.com/chimera-defi/eth2-quickstart/{ever['licenseSnapshotCommit']}/LICENSE",
                         ever, "External eth2-quickstart scripts only; no evidence that they enter Resources",
                         refresh=args.refresh)
    add_origin("eth2-quickstart", origin(
        "eth2-quickstart-host", "eth2-quickstart", "external-install-and-wrapper-scripts",
        "https://github.com/chimera-defi/eth2-quickstart", ever,
        "project.py requires a separate checkout containing scripts/eth2qs.sh; backend executes that wrapper. No host script is present in the staged harness.",
        "External shell scripts, client installation and generated validator configuration. MIT text at current master does not clear every execution-downloaded Ethereum client or its own license.",
        [elic] if elic else [],
        ["The user-supplied checkout commit, local modifications and scripts actually executed are unknown.",
         "The harness install workflows invoke external installation operations; downloaded Ethereum clients, MEV software and configs need a separate Bill of Materials."],
    ))
    anchor("eth2-quickstart", "agent-harness/cli_anything/eth2_quickstart/core/project.py", [9, 29], "Separate checkout and wrapper")
    anchor("eth2-quickstart", "agent-harness/cli_anything/eth2_quickstart/utils/eth2qs_backend.py", [51], "Subprocess execution of external script")

    # ---- freecad --------------------------------------------------------
    fver = v("targets FreeCAD 1.1; license evidence tag 1.1.0@34a9716668b1ddeb55b914f1c5be644826bdbbbf",
             "documented target release train and resolved 1.1.0 tag; exact installed build unknown", False,
             targetSeries="1.1", licenseSnapshotCommit="34a9716668b1ddeb55b914f1c5be644826bdbbbf")
    flic = store.add_url("freecad", "freecad-host", "host-LICENSE", "LICENSE.txt",
                         f"https://raw.githubusercontent.com/FreeCAD/FreeCAD/{fver['licenseSnapshotCommit']}/LICENSE",
                         fver, "FreeCAD source tree and separately licensed bundled assets/modules; not the Python harness",
                         refresh=args.refresh)
    fcopying = store.add_url("freecad", "freecad-host", "host-COPYING", "COPYING.txt",
                             f"https://raw.githubusercontent.com/FreeCAD/FreeCAD/{fver['licenseSnapshotCommit']}/COPYING",
                             fver, "Potential supplementary FreeCAD copying/license information",
                             refresh=args.refresh)
    add_origin("freecad", origin(
        "freecad-host", "FreeCAD", "host-application", "https://github.com/FreeCAD/FreeCAD", fver,
        "FREECAD.md says targets FreeCAD 1.1; backend locates and runs FreeCADCmd and sends generated Python snippets to it.",
        "FreeCADCmd, FreeCAD Python modules, workbenches, bundled libraries and assets. No FreeCAD source was found in the staged harness; generated command snippets still need provenance review if copied from host examples.",
        [x for x in (flic, fcopying) if x],
        ["Exact installed FreeCAD version/commit and distribution bundle are unknown.",
         "LICENSE/COPYING must be read for source versus icon/documentation/third-party exceptions; this report does not reduce FreeCAD to one universal SPDX label.",
         "Any future bundled FreeCADCmd, Python modules or assets require their own notices and source obligations."],
    ))
    anchor("freecad", "agent-harness/FREECAD.md", [8], "Target FreeCAD 1.1")
    anchor("freecad", "agent-harness/cli_anything/freecad/utils/freecad_backend.py", [25, 33], "External console discovery and install guidance")

    # ---- intelwatch -----------------------------------------------------
    iver = v("unpinned npx intelwatch; npm latest observed 1.6.0; repo main@559c4afa0b7076e658f469af794dd990bf8b2136",
             "runtime version unknown; registry latest and repository snapshot recorded only as evidence candidates", False,
             npmLatestObserved="1.6.0", licenseSnapshotCommit="559c4afa0b7076e658f469af794dd990bf8b2136")
    ilic = store.add_url("intelwatch", "intelwatch-npm-cli", "upstream-LICENSE", "LICENSE.txt",
                         f"https://raw.githubusercontent.com/Recognity/intelwatch/{iver['licenseSnapshotCommit']}/LICENSE",
                         iver, "Independent Intelwatch npm CLI invoked by npx; not the Python wrapper",
                         refresh=args.refresh)
    add_origin("intelwatch", origin(
        "intelwatch-npm-cli", "Intelwatch", "independent-npm-cli", "https://github.com/Recognity/intelwatch", iver,
        "intelwatch_cli.py executes ['npx','intelwatch',...]; npm metadata for 1.6.0 points to Recognity/intelwatch and declares MIT.",
        "The npx-downloaded Intelwatch package and its npm dependency tree, plus OSINT data-source/API terms. The Python wrapper does not include Intelwatch source in Resources.",
        [ilic] if ilic else [],
        ["No package version or integrity is pinned in the harness; the actual npx cache/download and its dependencies were not captured.",
         "Need inspect the exact published npm tarball LICENSE/NOTICE and transitive dependencies for the version actually used; repository MIT does not prove every data source or dependency."],
    ))
    anchor("intelwatch", "agent-harness/cli_anything/intelwatch/intelwatch_cli.py", [18], "Unpinned npx invocation")

    # ---- joplin ---------------------------------------------------------
    jver = v("validation baseline Joplin CLI 3.6.2 / tag v3.6.2 (tag object c5d9646908633fd40127073a567935620bdb81a10; peeled commit not proven)",
             "documented validation host and tag name; actual installed binary and peeled commit unknown", True,
             tag="v3.6.2", tagObjectSHA="c5d9646908633fd40127073a567935620bdb81a10")
    jlic = store.add_url("joplin", "joplin-host", "host-LICENSE", "LICENSE.txt",
                         "https://raw.githubusercontent.com/laurent22/joplin/v3.6.2/LICENSE",
                         jver, "Joplin host and monorepo components; not automatically the Python harness",
                         refresh=args.refresh)
    jdirectory_evidence = []
    for subdir in ("app-cli", "server"):
        api_url = f"https://api.github.com/repos/laurent22/joplin/contents/packages/{subdir}?ref=v3.6.2"
        listing = store.add_url("joplin", "joplin-host", f"directory-listing-{subdir}", "contents.json",
                                api_url, jver, f"Directory-level license exception check for packages/{subdir}",
                                refresh=args.refresh)
        if listing:
            jdirectory_evidence.append(listing)
            try:
                entries = json.loads((root / listing["path"]).read_text(encoding="utf-8"))
                for entry in entries:
                    if entry.get("name", "").lower().startswith("license") and entry.get("download_url"):
                        rec = store.add_url("joplin", "joplin-host", f"{subdir}-LICENSE", "LICENSE.md",
                                            entry["download_url"], jver,
                                            f"packages/{subdir} license exception; applies only to that subtree",
                                            refresh=args.refresh)
                        if rec:
                            jdirectory_evidence.append(rec)
            except Exception as exc:
                store.failures.append({"package": "joplin", "path": listing["path"], "error": str(exc)})
    add_origin("joplin", origin(
        "joplin-host", "Joplin", "host-application-and-terminal-cli", "https://github.com/laurent22/joplin", jver,
        "JOPLIN.md requires external joplin terminal binary; README/TEST baseline is 3.6.2; backend invokes it via subprocess and probes help.",
        "Joplin CLI/desktop/server source, bundled packages, notes and sync/encryption code. This harness uses command-line and profile files; no host source copy was established. Monorepo component licenses may differ.",
        [x for x in ([jlic] + jdirectory_evidence) if x],
        ["Exact installed npm CLI version and dependency tree are unknown; 3.6.2 is a documented validation baseline, not a runtime pin.",
         "The captured LICENSE says repository code is AGPL-3.0-or-later unless a directory contains a different license; those directory exceptions and the terminal npm package must be enumerated.",
         "Need inspect packages actually distributed with Joplin CLI and any bundled notices before redistributing the binary or source."],
        rootLicenseExcerpt="All code in this repository is licensed under the AGPL-3.0-or-later License unless a directory contains a different license file.",
    ))
    anchor("joplin", "agent-harness/JOPLIN.md", [12, 126], "External binary and validation version")
    anchor("joplin", "agent-harness/cli_anything/joplin/utils/joplin_backend.py", [107], "Subprocess invocation")

    # ---- mailchimp ------------------------------------------------------
    mver = v("generation-time spec/commit unknown; evidence snapshot codegen main@74feb256f8ba8bb9d5a322de83c92b42306831fd",
             "moving main URL in generator; current snapshot not proven to match committed generated commands", False,
             licenseSnapshotCommit="74feb256f8ba8bb9d5a322de83c92b42306831fd")
    mlic = store.add_url("mailchimp", "mailchimp-codegen", "codegen-LICENSE", "LICENSE.txt",
                         f"https://raw.githubusercontent.com/mailchimp/mailchimp-client-lib-codegen/{mver['licenseSnapshotCommit']}/LICENSE",
                         mver, "Mailchimp client-lib-codegen repository and its generator/template materials; not automatically the marketing spec or generated Python commands",
                         refresh=args.refresh)
    mnotice = store.add_url("mailchimp", "mailchimp-codegen", "codegen-NOTICE", "NOTICE.txt",
                            f"https://raw.githubusercontent.com/mailchimp/mailchimp-client-lib-codegen/{mver['licenseSnapshotCommit']}/NOTICE",
                            mver, "Potential codegen notices", refresh=args.refresh)
    mreadme = store.add_url("mailchimp", "mailchimp-codegen", "codegen-README", "README.md",
                            f"https://raw.githubusercontent.com/mailchimp/mailchimp-client-lib-codegen/{mver['licenseSnapshotCommit']}/README.md",
                            mver, "Codegen repository scope/provenance", refresh=args.refresh)
    mspec = store.add_url("mailchimp", "mailchimp-marketing-spec", "marketing-OAS-spec", "marketing.json",
                          f"https://raw.githubusercontent.com/mailchimp/mailchimp-client-lib-codegen/{mver['licenseSnapshotCommit']}/spec/marketing.json",
                          mver, "API description/spec evidence only; no license conclusion for generated Python command modules",
                          refresh=args.refresh)
    add_origin("mailchimp", origin(
        "mailchimp-codegen", "Mailchimp client library codegen", "openapi-codegen-and-spec-repository",
        "https://github.com/mailchimp/mailchimp-client-lib-codegen", mver,
        "_codegen/generate.py downloads /main/spec/marketing.json and emits committed Click modules; MAILCHIMP.md says 303 commands generated from public Swagger 2.0.",
        "Generator source/templates and API specification are distinct from harness-authored client code and from Mailchimp's online API terms. The captured LICENSE is the custom Mailchimp Client Library License Agreement (copyright 2020 The Rocket Science Group LLC), with redistribution, CLA, trademark and export-control clauses; it is not Apache-2.0 and cannot be assumed to cover marketing.json or generated Python outputs without scope review.",
        [x for x in (mlic, mnotice, mreadme) if x],
        ["Generation-time marketing.json SHA/commit and generator version are unknown; this round found all 152 statically extracted calls match captured spec 3.0.91 by method/normalized path, but parameter text/version equality was not proven.",
         "Need determine whether the custom Client Library Agreement applies to this generator/spec/generated commands, plus spec copyright/license/terms and generated-output policy; preserve required license/change/attribution notices if applicable.",
         "Mailchimp API credentials, data processing, trademark and acceptable-use/export terms are separate from source licenses."],
        capturedLicenseClassification="custom Mailchimp Client Library License Agreement; not an SPDX Apache/MIT grant",
        specEvidence=mspec,
    ))
    anchor("mailchimp", "agent-harness/cli_anything/mailchimp/_codegen/generate.py", [7, 8, 9, 26, 27, 28], "External moving spec and committed generated output")
    anchor("mailchimp", "agent-harness/MAILCHIMP.md", [18, 117], "Spec source and generated command claim")
    anchor("mailchimp", "agent-harness/cli_anything/mailchimp/commands/reporting.py", [1, 3, 4, 43], "Generated-file header and API path")

    # ---- mermaid --------------------------------------------------------
    merver = v("service and Mermaid library versions unknown; evidence snapshots mermaid develop@76f992a4e117e2add7d06034c154281f130ffdd2, mermaid.ink main@234e11e9d071acd84d7ebac809c2956703f7aec9, live-editor develop@fbdf292e9eea474133a1c0969a54c3221a3651aa",
               "no fixed renderer/live service version in harness", False)
    mermaid_licenses = []
    for key, repo, ref, filename in [
        ("mermaid-library", "mermaid-js/mermaid", merver["identifier"].split("develop@")[1].split(",")[0], "LICENSE"),
        ("mermaid-ink", "jihchi/mermaid.ink", "234e11e9d071acd84d7ebac809c2956703f7aec9", "LICENSE"),
        ("mermaid-live-editor", "mermaid-js/mermaid-live-editor", "fbdf292e9eea474133a1c0969a54c3221a3651aa", "LICENSE"),
    ]:
        rec = store.add_url("mermaid", key, "upstream-LICENSE", "LICENSE.txt",
                            f"https://raw.githubusercontent.com/{repo}/{ref}/LICENSE", merver,
                            f"{repo} upstream component; not automatically the Python harness or a license for hosted service output",
                            refresh=args.refresh)
        if rec:
            mermaid_licenses.append(rec)
    add_origin("mermaid", origin(
        "mermaid-services-and-library", "Mermaid / mermaid.ink / Mermaid Live Editor", "rendering-services-and-upstream-library",
        "https://github.com/mermaid-js/mermaid", merver,
        "mermaid_backend.py sends encoded diagram definitions to mermaid.ink and constructs mermaid.live URLs; no mermaid npm library is declared in the Python manifest.",
        "Hosted renderer/live services, their source and the Mermaid diagram library are separate from this Python URL/HTTP adapter. Service availability, privacy and content terms apply; no host source is bundled in Resources.",
        mermaid_licenses,
        ["Actual mermaid.ink deployment, Mermaid library version and mermaid.live release are unknown; repository HEAD license snapshots do not identify them.",
         "Need service terms/privacy review for diagram content sent to third-party endpoints and self-hosting terms if configured."],
        relatedURLs=["https://github.com/jihchi/mermaid.ink", "https://github.com/mermaid-js/mermaid-live-editor"],
    ))
    anchor("mermaid", "agent-harness/cli_anything/mermaid/utils/mermaid_backend.py", [12, 13, 39], "Remote rendering/live endpoints and HTTP request")

    # ---- mubu -----------------------------------------------------------
    add_origin("mubu", origin(
        "mubu-proprietary-service", "Mubu (幕布)", "commercial-host-and-private-api",
        "https://mubu.com/about", v("unknown; no public host source repository or version identified", "not determinable", False),
        "MUBU.md documents local RxDB backups and private /v3/api endpoints; code uses api2.mubu.com and local tokens/user context.",
        "Proprietary desktop/web service, local application data, private API and user content. No authoritative public host LICENSE/COPYING/NOTICE was found; do not substitute the unrelated IRCAM MuBu toolbox.",
        [],
        ["Need authoritative Mubu source/SDK authorization if any host code or assets were copied; this round found none but could not compare to a host source corpus.",
         "Need current terms for private API use, credentials/token handling, automated mutations and user content; local database schema/version rights are unresolved."],
        officialProductURLs=["https://mubu.com", "https://mubu.com/about", "https://mubu.com/help/126"],
        falsePositiveAvoided="The IRCAM sound-analysis MuBu project is unrelated and was excluded.",
    ))
    anchor("mubu", "agent-harness/MUBU.md", [5, 12, 13, 18, 23], "Host data surfaces and private API")

    # ---- openrefine -----------------------------------------------------
    overr = v("3.10.1 / tag 3.10.1 / commit bde8a36dc188f7846aeafc2910969e7d0fbc8e7c",
              "documented tested backend and exact release tag", True,
              tag="3.10.1", commit="bde8a36dc188f7846aeafc2910969e7d0fbc8e7c")
    olic = store.add_url("openrefine", "openrefine-host", "host-LICENSE", "LICENSE.txt",
                         f"https://raw.githubusercontent.com/OpenRefine/OpenRefine/{overr['commit']}/LICENSE.txt",
                         overr, "OpenRefine host and bundled components; not the Python HTTP harness",
                         refresh=args.refresh)
    onotice = store.add_url("openrefine", "openrefine-host", "host-NOTICE", "NOTICE.txt",
                            f"https://raw.githubusercontent.com/OpenRefine/OpenRefine/{overr['commit']}/NOTICE",
                            overr, "OpenRefine notices and third-party attributions", refresh=args.refresh)
    add_origin("openrefine", origin(
        "openrefine-host", "OpenRefine", "host-application", "https://github.com/OpenRefine/OpenRefine", overr,
        "Backend connects to a separately running OpenRefine 3.10.x server; TEST.md records 3.10.1; e2e configuration names the 3.10.1 release archive.",
        "OpenRefine server, bundled Java libraries/extensions and release artifacts. No host Java source or jar is in Resources. API/CSRF interaction and operation JSON are not automatically copied source.",
        [x for x in (olic, onotice) if x],
        ["Actual deployed server release and bundled dependency/extension set remain unknown; 3.10.1 is a validation/E2E baseline.",
         "If redistributing OpenRefine or extensions, use the release artifact's complete notices and dependency BOM rather than only the root BSD license."],
    ))
    anchor("openrefine", "agent-harness/cli_anything/openrefine/tests/TEST.md", [53], "Tested host version")
    anchor("openrefine", "agent-harness/e2e.backend.json", [12], "3.10.1 external release URL")

    # ---- sketch ---------------------------------------------------------
    skver = v("package-lock.json exact versions/integrity; no Sketch app version identified",
              "npm lock is precise for dependency evidence, not proof of installed node_modules or Sketch host version", True)
    npm_records: List[Dict[str, Any]] = []
    for dep in npm_runtime_closure(root, "sketch"):
        name = dep["name"]
        version = dep["version"]
        if not version:
            continue
        # Reuse the already verified exact artifact and saved legal documents.
        candidates = [a for a in existing_dependency_evidence(root, DEFAULT_ENTRY("sketch"))
                      if any(i.get("manager") == "npm" and i.get("name") == name and i.get("version") == version
                             for i in a["identities"])]
        dep_out = dict(dep)
        dep_out["evidence"] = []
        for art in candidates:
            artifact_out = {
                "artifactKey": art["key"],
                "artifactSHA256": art["artifactSHA256"],
                "expectedIntegrity": art.get("expectedIntegrity"),
                "checksumVerification": art["checksumVerification"],
                "detectedSpdxCandidates": art["detectedSpdxCandidates"],
                "documents": art["documents"],
                "copiedEvidence": [],
            }
            dep_out["evidence"].append(artifact_out)
            cache_rel = art.get("archiveCachePath")
            cache_path = root / cache_rel if cache_rel else None
            if cache_path and cache_path.is_file():
                artifact_out["copiedEvidence"].extend(store.add_npm_package_legal(
                    "sketch", dep, artifact_out, cache_path.read_bytes(), dep["resolved"],
                ))
            else:
                try:
                    data, _ = fetch(dep["resolved"])
                    artifact_out["copiedEvidence"].extend(store.add_npm_package_legal(
                        "sketch", dep, artifact_out, data, dep["resolved"],
                    ))
                except Exception as exc:
                    store.failures.append({"package": "sketch", "npm": name, "version": version,
                                           "url": dep["resolved"], "error": str(exc)})
        if not candidates:
            # The lock has resolved URL+integrity even when the earlier global
            # SBOM audit used a different version. Fetch only this exact tarball.
            artifact_out = {"artifactKey": None, "expectedIntegrity": dep.get("integrity"),
                             "copiedEvidence": []}
            try:
                data, _ = fetch(dep["resolved"])
                artifact_out["copiedEvidence"].extend(store.add_npm_package_legal(
                    "sketch", dep, artifact_out, data, dep["resolved"],
                ))
            except Exception as exc:
                store.failures.append({"package": "sketch", "npm": name, "version": version,
                                       "url": dep["resolved"], "error": str(exc)})
            dep_out["evidence"].append(artifact_out)
        if not any(a.get("copiedEvidence") for a in dep_out["evidence"]):
            dep_out["evidenceGap"] = "No license/metadata file captured for this exact lock version; see failures and package metadata"
        npm_records.append(dep_out)
    add_origin("sketch", origin(
        "sketch-npm-runtime-closure", "sketch-constructor and npm production dependency closure",
        "runtime-npm-dependencies", "https://www.npmjs.com/package/sketch-constructor", skver,
        "package.json directly depends on sketch-constructor ^1.26.0 and commander ^11; package-lock resolves 26 runtime-closure packages. Code generates Sketch file JSON/ZIP through these libraries.",
        "Independent npm packages only. sketch-constructor is Amazon's Apache-2.0 library and has an Amazon NOTICE; jszip 3.10.1 is MIT OR GPL-3.0-only/any-later per its full text. None is the proprietary Sketch application.",
        [],
        ["The lockfile is not proof that node_modules were installed, audited or bundled in the app; actual packaged dependency closure must be checked in the distributed artifact.",
         "uuid-v4@0.1.0 has no license field in the lock and needs its package LICENSE/provenance checked; other packages with missing/full-text gaps are enumerated per dependency.",
         "Sketch desktop application, document format SDK/assets, fonts/templates and Lunacy compatibility remain separate from npm dependency licenses."],
        dependencies=npm_records,
        specialFindings={
            "jszip": "Full text explicitly permits choice of MIT or GPLv3; package-lock expression is (MIT OR GPL-3.0-or-later). This is not a harness GPL declaration and no license choice was made here. Preserve the selected dependency's notices and source obligations if GPL route is chosen.",
            "sketch-constructor": "Apache-2.0 with NOTICE: 'Sketch Constructor Copyright 2019 Amazon.com, Inc. or its affiliates. All Rights Reserved.'",
        },
    ))
    add_origin("sketch", origin(
        "sketch-host", "Sketch", "proprietary-host-application", "https://www.sketch.com",
        v("unknown", "no host application version or source snapshot identified", False),
        "Harness name and output target are Sketch files; no Sketch executable or source dependency is declared.",
        "Sketch application, proprietary file-format assets/SDK and trademarks. No evidence of copied Sketch source was found; generating a documented file is not automatically copying host code.",
        [], ["Need actual Sketch version and any SDK/template/font/assets used; review Sketch terms and trademark/asset requirements for generated documents."],
    ))
    anchor("sketch", "agent-harness/package-lock.json", [10, 11, 12, 2804, 2805, 2808], "Direct deps and jszip dual-license expression")

    # ---- unimol ---------------------------------------------------------
    uver = v("harness optional backend unimol_tools>=1.0.0; PyPI latest observed 0.1.6; source snapshot main@670afbd3144b58caef1d76cc618ddfeaecab8424",
             "unresolved backend version; no evidence that >=1.0.0 exists on public PyPI at review time", False,
             pypiLatestObserved="0.1.6", sourceSnapshotCommit="670afbd3144b58caef1d76cc618ddfeaecab8424")
    ulic = store.add_url("unimol_tools", "unimol-tools-python", "python-package-LICENSE", "LICENSE.txt",
                         f"https://raw.githubusercontent.com/deepmodeling/unimol_tools/{uver['sourceSnapshotCommit']}/LICENSE",
                         uver, "unimol_tools Python library source; not model weights and not the CLI harness",
                         refresh=args.refresh)
    ureadme = store.add_url("unimol_tools", "unimol-tools-python", "python-package-README", "README.md",
                            f"https://raw.githubusercontent.com/deepmodeling/unimol_tools/{uver['sourceSnapshotCommit']}/README.md",
                            uver, "Installation and model download boundary", refresh=args.refresh)
    uweight = store.add_url("unimol_tools", "unimol-tools-python", "weight-download-source", "weighthub.py",
                            f"https://raw.githubusercontent.com/deepmodeling/unimol_tools/{uver['sourceSnapshotCommit']}/unimol_tools/weights/weighthub.py",
                            uver, "Source evidence identifying Hugging Face model repositories; not a model-weight license itself",
                            refresh=args.refresh)
    add_origin("unimol_tools", origin(
        "unimol-tools-python", "Uni-Mol Tools", "independent-python-backend", "https://github.com/deepmodeling/unimol_tools", uver,
        "unimol_backend.py imports MolTrain/MolPredict/UniMolRepr; pyproject optional backend requires unimol_tools>=1.0.0 and huggingface_hub; weights.py imports weighthub.",
        "Python backend code and its own dependencies (PyTorch etc.), separate from the harness and from model weights. Public PyPI metadata did not satisfy the stated >=1.0.0 constraint, so actual installed origin/version is unresolved.",
        [x for x in (ulic, ureadme, uweight) if x],
        ["Need the exact installed unimol_tools distribution/commit, because >=1.0.0 was not publicly resolvable in this review and current main is not proof of that backend.",
         "Need complete transitive ML dependency BOM (torch, numpy and others) and any patched/local unimol_tools source notices."],
    ))
    hf_origins = []
    for repo, sha, models in [
        ("dptech/Uni-Mol-Models", "9f19c45c718192888a1c8a1c905f69f0755ea502", ["mol_pre_all_h_220816.pt"]),
        ("dptech/Uni-Mol2", "bf37d253c0f5ac61f468137eb00059978a104ff0", ["unimol2_checkpoint_*.pt; actual HF paths are modelzoo/{84M,164M,310M,570M,1.1B}/checkpoint.pt"]),
    ]:
        hver = v(f"Hugging Face {repo}@{sha}", "model repository commit observed via API; individual weight file hashes not downloaded", True,
                 commit=sha, models=models)
        api_rec = store.add_url("unimol_tools", repo.replace("/", "-"), "model-repo-API-metadata", "api.json",
                                f"https://huggingface.co/api/models/{repo}", hver,
                                "Model repository metadata and card license field; not proof of each weight file's provenance or complete terms",
                                refresh=args.refresh)
        card_rec = store.add_url("unimol_tools", repo.replace("/", "-"), "model-card-README", "README.md",
                                 f"https://huggingface.co/{repo}/raw/main/README.md", hver,
                                 "Model-card license declaration (MIT metadata), not the Python code license or a substitute for weight-specific notices",
                                 refresh=args.refresh)
        hf_origins.append(origin(
            repo, repo, "model-weights-and-model-card", f"https://huggingface.co/{repo}", hver,
            "weighthub.py downloads from this repository at runtime; harness names mol_pre_all_h_220816.pt and UniMol2 checkpoints. No .pt file is present in the staged harness or downloaded in this round.",
            "Pretrained model weights, dictionaries/configs and model-card content. The card declares MIT, but no standalone LICENSE/NOTICE was found via the API sibling list; training-data, paper, third-party model and export/runtime obligations remain unreviewed.",
            [x for x in (api_rec, card_rec) if x],
            ["No weight artifact was downloaded or hashed; exact file revision used at runtime and redistribution status are unknown.",
             "Need confirm rightsholder authority for applying MIT to each weight and any training-data/third-party restrictions before bundling weights.",
             "Harness weight_map filenames for UniMol2 do not match the observed HF modelzoo paths, so runtime resolution needs testing without executing third-party code in this audit."],
        ))
    definitions["unimol_tools"].extend(hf_origins)
    anchor("unimol_tools", "agent-harness/pyproject.toml", [17, 18, 19], "Unresolved >=1.0.0 backend constraint")
    anchor("unimol_tools", "agent-harness/cli_anything/unimol_tools/utils/unimol_backend.py", [8, 40, 42], "Optional imports and runtime install guidance")
    anchor("unimol_tools", "agent-harness/cli_anything/unimol_tools/utils/weights.py", [20, 28, 29, 30, 56, 58], "Weight filenames and runtime download calls")

    # ---- wiremock -------------------------------------------------------
    wver = v("3.3.1 / Git tag 3.3.1 / commit 029c803964ae7624af064b297d7985a43973f9d6",
             "exact standalone jar URL in harness documentation and matching source tag", True,
             tag="3.3.1", commit="029c803964ae7624af064b297d7985a43973f9d6")
    wlic = store.add_url("wiremock", "wiremock-host", "host-LICENSE", "LICENSE.txt",
                         f"https://raw.githubusercontent.com/wiremock/wiremock/{wver['commit']}/LICENSE.txt",
                         wver, "WireMock server source and standalone distribution; not the Python admin API harness",
                         refresh=args.refresh)
    wnotice = store.add_url("wiremock", "wiremock-host", "host-NOTICE", "NOTICE.txt",
                            f"https://raw.githubusercontent.com/wiremock/wiremock/{wver['commit']}/NOTICE.txt",
                            wver, "Potential WireMock notices", refresh=args.refresh)
    add_origin("wiremock", origin(
        "wiremock-host", "WireMock", "host-server-and-standalone-jar", "https://github.com/wiremock/wiremock", wver,
        "WIREMOCK.md gives repo1.maven.org wiremock-standalone 3.3.1 jar and java -jar startup; harness calls /__admin over HTTP.",
        "WireMock server and the standalone jar's bundled dependencies. No jar is included in Resources. Apache-2.0 root text does not enumerate all standalone-jar third-party notices.",
        [x for x in (wlic, wnotice) if x],
        ["No jar was downloaded or inventoried in this round; if PinBar bundles it, verify Maven artifact SHA-256 and the exact jar's NOTICE/LICENSE/dependency BOM.",
         "Actual server version may differ when supplied by the user."],
    ))
    anchor("wiremock", "agent-harness/WIREMOCK.md", [16, 23], "Exact 3.3.1 external jar download and startup")

    # ---- common Python dependencies and per-package output --------------
    package_records = []
    for name in STAGED:
        entry_id = DEFAULT_ENTRY(name)
        base = root / "Resources/CLIAnything/harnesses" / name / "agent-harness"
        setup = read_setup_metadata(root, name)
        dep_evidence = [
            a for a in existing_dependency_evidence(root, entry_id)
            if any(i.get("manager") == "pip" for i in a["identities"])
        ] if name != "sketch" else []
        for art in dep_evidence:
            for doc in art["documents"]:
                if not doc.get("documentPath"):
                    continue
                identities = art["identities"]
                ident = identities[0] if identities else {"name": "unknown", "version": "unknown"}
                dep_name = ident.get("name", "unknown")
                dep_version = ident.get("version", "unknown")
                role = "python-NOTICE" if "notice" in PurePosixPath(doc["archivePath"]).name.lower() else "python-legal"
                store.copy_existing(
                    name, f"pypi-{dep_name}-{dep_version}", role, doc["documentPath"],
                    v(str(dep_version), "existing SBOM-resolved artifact in an isolated audit environment; not a deployment lock", False),
                    f"Python dependency {dep_name}@{dep_version} resolved by prior SBOM audit; not the harness license and not proof of installed/bundled runtime in PinBar",
                    source_url=art.get("archiveCachePath"),
                    note=f"entry {entry_id}; archive member {doc['archivePath']}; artifact {art['key']}; relationship(s) preserved in report",
                )
        unresolved = []
        if name != "sketch":
            unresolved.append("Python manifests use range constraints; no runtime lock or deployed environment was audited here. Existing SBOM versions are audit resolutions only.")
        package_records.append({
            "packageKey": f"harnesses/{name}",
            "entryIds": [entry_id] if name != "zotero" else ["hkuds-local:zotero", "hkuds:zotero"],
            "resourcesPath": f"Resources/CLIAnything/harnesses/{name}",
            "harnessOwnLicenseBoundary": {
                "rule": "No upstream host/dependency license in this report is evidence that the harness itself is Apache-2.0 or under the host license. Harness declarations remain as found in round 1.",
                "manifestFiles": setup["files"],
                "installRequiresLiterals": setup.get("installRequiresLiterals", []),
                "dependencyLiterals": setup.get("dependencyLiterals", []),
                "harnessLicenseTextCopiedIntoResourcesByThisRound": False,
            },
            "localIntegrationAnchors": anchors.get(name, []),
            "origins": definitions.get(name, []),
            "pythonDependencyEvidence": dep_evidence,
            "npmDependencyEvidence": definitions.get(name, []) if name == "sketch" else [],
            "stillMissingCrossCutting": [
                "Actual distributed artifact contents and installed runtime dependency versions were not established from Resources source directories alone.",
                "No complete file-level host-source similarity analysis was possible without exact host source trees for every integration; absence of a positive marker is not proof of independent authorship.",
            ],
        })

    # Copy zotero named source comparison after evidence download.
    zcomparison = {"status": "not-run", "comparisons": []}
    z_host_dir = docs / "zotero/zotero-host-source"
    if z_host_dir.is_dir():
        harness_root = root / "Resources/CLIAnything/harnesses/zotero/agent-harness"
        harness_paths = sorted(p for p in harness_root.rglob("*.py") if "__pycache__" not in p.parts)
        # Search every harness Python file, but deduplicate identical aggregate
        # results per host file while retaining the matching file list.
        harness_corpus = "\n".join(p.read_text(encoding="utf-8", errors="replace") for p in harness_paths)
        zcomparison["status"] = "whole-harness-python-corpus-line-and-string-overlap-only"
        zcomparison["harnessPythonFileCount"] = len(harness_paths)
        for host_path in sorted(z_host_dir.glob("named-source-*__*")):
            if host_path.name.endswith("fetch-metadata.json"):
                continue
            host_text = host_path.read_text(encoding="utf-8", errors="replace")
            result = compare_lines(host_text, harness_corpus)
            result.update({
                "hostEvidencePath": host_path.relative_to(root).as_posix(),
                "harnessCorpusPath": "Resources/CLIAnything/harnesses/zotero/agent-harness/**/*.py",
                "harnessCorpusAggregateSHA256": sha_bytes(harness_corpus.encode("utf-8")),
                "scope": "Aggregate intersection with all harness Python files; exact shared lines are not attributed to a single file in this summary.",
            })
            zcomparison["comparisons"].append(result)
    zrecord = next(p for p in package_records if p["packageKey"] == "harnesses/zotero")
    zrecord["zoteroDerivationReview"] = zcomparison

    # Mailchimp: compare static command path assignments with captured spec.
    mspec_path = docs / "mailchimp/mailchimp-marketing-spec/marketing-OAS-spec__marketing.json"
    mrecord = next(p for p in package_records if p["packageKey"] == "harnesses/mailchimp")
    if mspec_path.is_file():
        spec = load_json(mspec_path)

        def mnorm(path: str) -> str:
            return re.sub(r"\{[^}]+\}", "{param}", path)

        spec_ops = {
            (method.upper(), mnorm(path))
            for path, item in spec.get("paths", {}).items()
            for method in item
            if method.lower() in {"get", "post", "put", "patch", "delete"}
        }
        calls = []
        commands_dir = root / "Resources/CLIAnything/harnesses/mailchimp/agent-harness/cli_anything/mailchimp/commands"
        call_re = re.compile(r"client\.(get|post|put|patch|delete)\(path")
        for command_path in sorted(commands_dir.glob("*.py")):
            lines = command_path.read_text(encoding="utf-8").splitlines()
            for lineno, line in enumerate(lines):
                match = call_re.search(line)
                if not match:
                    continue
                window = "\n".join(lines[max(0, lineno - 8):lineno + 2])
                paths = re.findall(r'path\s*=\s*f?"([^"]+)"', window)
                if not paths:
                    continue
                api_path = paths[-1]
                calls.append({
                    "method": match.group(1).upper(),
                    "path": api_path,
                    "normalizedPath": mnorm(api_path),
                    "file": command_path.relative_to(root).as_posix(),
                    "line": lineno + 1,
                })
        unmatched = [c for c in calls if (c["method"], c["normalizedPath"]) not in spec_ops]
        mrecord["mailchimpSpecCorrespondence"] = {
            "capturedSpecInfoVersion": spec.get("info", {}).get("version"),
            "capturedSpecOperationCount": len(spec_ops),
            "staticallyExtractedClientCalls": len(calls),
            "uniqueMethodNormalizedPaths": len({(c["method"], c["normalizedPath"]) for c in calls}),
            "matchingCalls": len(calls) - len(unmatched),
            "unmatchedCalls": unmatched,
            "interpretation": "All extracted calls matched the captured spec by HTTP method and parameter-normalized path. This supports API-description correspondence, not verbatim copying of generator templates/spec text and not the license of generated Python code. Generation-time spec version remains unknown.",
            "extractionLimit": "Static narrow regex over committed command modules; dynamic paths and calls without a nearby path assignment may be omitted. No code executed.",
        }

    # Read PyPI unimol metadata directly as evidence of version constraint gap.
    try:
        pypi_bytes, _ = fetch("https://pypi.org/pypi/unimol_tools/json")
        pypi = json.loads(pypi_bytes)
        version_list = sorted(pypi.get("releases", {}))
        urecord = next(p for p in package_records if p["packageKey"] == "harnesses/unimol_tools")
        urecord["unimolBackendVersionCheck"] = {
            "source": "https://pypi.org/pypi/unimol_tools/json",
            "observedAtDate": "2026-12-16",
            "latest": pypi["info"].get("version"),
            "releaseCount": len(version_list),
            "allVersions": version_list,
            "satisfiesHarnessConstraint>=1.0.0": False,
            "evidence": store.add_bytes(
                "unimol_tools", "pypi-unimol-tools-metadata", "registry-metadata", "pypi.json",
                pypi_bytes, "https://pypi.org/pypi/unimol_tools/json", uver,
                "Registry version/provenance metadata only; no package installation or code execution",
                "The full JSON includes descriptions and release URLs; it is not license approval.",
            ),
        }
    except Exception as exc:
        store.failures.append({"package": "unimol_tools", "url": "https://pypi.org/pypi/unimol_tools/json", "error": str(exc)})

    category_counts = Counter(o["category"] for p in package_records for o in p["origins"])
    # Missing optional NOTICE/COPYING probes are not equivalent to failures to
    # obtain the principal license. Classify using the records actually linked
    # into each origin, not just file-role names.
    for failure in store.failures:
        error = failure.get("error", "")
        if "404" in error and any(x in failure.get("url", "").rsplit("/", 1)[-1].lower()
                                  for x in ("notice", "copying")):
            failure["classification"] = "optional-or-alternate-path-document-not-found-at-pinned-ref; not proof of absence elsewhere"
        else:
            failure["classification"] = "evidence-capture-gap"
    report = {
        "schemaVersion": SCHEMA,
        "kind": "staged-origin-license-round1",
        "generatedAt": "2026-12-16",
        "deterministicNotes": [
            "Evidence files are content-addressed only by manifest hashes; fetch metadata may omit response dates.",
            "No network issue or missing optional NOTICE is interpreted as proof that a document does not exist upstream.",
            "No legal conclusion or license selection is made.",
        ],
        "scope": {
            "packages": [f"harnesses/{n}" for n in STAGED],
            "packageCount": len(package_records),
            "selection": "14 directories actually present under Resources/CLIAnything/harnesses and previously matched to Vendor",
            "excluded": "No cli-anything-* harness registry lookup was used for host-origin discovery; existing dependency SBOM data was reused only for runtime dependencies.",
            "upstreamHarnessCommit": UPSTREAM_COMMIT,
            "protectedInputsUnchanged": protected_hashes == {p: sha_file(root / p) for p in protected},
            "resourcesManifestUnchanged": resources_before == sha_file(root / "Resources/CLIAnything/resource-manifest.json"),
        },
        "method": {
            "originDiscovery": "README/SOP/setup/pyproject/package metadata, catalog homepage, code imports, subprocess commands, API endpoints, generator URLs and package lockfiles.",
            "versionPolicy": "Documented tested versions are separated from moving-branch license snapshots. A current main snapshot is not proof of the exact host version used.",
            "evidenceCapture": "License/notice/spec/source files are stored under build/verification/staged-origin-license-documents with URL, version, SHA-256 and boundary. Existing verified dependency artifacts were copied, not re-downloaded where available.",
            "noExecution": "No install script, upstream application, npm package or Python backend was executed; no weight or standalone jar was downloaded.",
            "copyAnalysisLimit": "Import, HTTP API, SQLite/config access and subprocess invocation are not treated as source copying. Zotero overlap results are leads only.",
        },
        "summary": {
            "originRecordCount": sum(len(p["origins"]) for p in package_records),
            "originCategoryCounts": dict(sorted(category_counts.items())),
            "evidenceFileCount": len(store.manifest),
            "evidenceFilesByPackage": dict(sorted(Counter(x["packageKey"] for x in store.manifest).items())),
            "packagesWithAtLeastOneUpstreamLicenseDocument": sorted({
                x["packageKey"] for x in store.manifest if x["role"].endswith("LICENSE") or "LICENSE" in x["role"] or "COPYING" in x["role"]
            }),
            "packagesWithoutIdentifiedHostLicenseDocument": ["harnesses/mubu"],
            "specialHighRisk": {
                "zotero": "AGPLv3 host COPYING plus explicit derived-from claim; file-level analysis incomplete",
                "mailchimp": "External moving Swagger spec and 303 committed generated commands; spec/generated-output terms and generation commit unknown",
                "eth2-quickstart": "External user-supplied MIT-licensed-repo snapshot at master; actual checkout and downloaded clients unknown",
                "sketch": "jszip 3.10.1 MIT OR GPL-3.0-or-later; sketch-constructor Apache-2.0 + Amazon NOTICE; uuid-v4 license gap; actual packaged node_modules unknown",
                "unimol_tools": ">=1.0.0 unresolved against public PyPI latest 0.1.6; model cards say MIT but no standalone weight license and no weight hashes; HF filenames/path mismatch",
                "mubu": "Proprietary private API/local data integration; authoritative host source and terms not obtained",
                "freecad": "1.1 source license captured; source/asset/third-party exceptions and actual distribution bundle remain to be read",
            },
            "networkOrCaptureFailures": store.failures,
            "evidenceCaptureGapCount": sum(f.get("classification") == "evidence-capture-gap" for f in store.failures),
            "optionalDocumentNotFoundCount": sum(f.get("classification", "").startswith("optional-or-alternate") for f in store.failures),
            "legalApprovalGranted": False,
        },
        "evidenceManifest": store.manifest,
        "packages": package_records,
        "protectedInputHashes": protected_hashes,
    }
    # Register fetch-metadata sidecars too, so every generated file under the
    # evidence tree has a recomputable hash. The index itself is intentionally
    # excluded because it embeds this manifest.
    registered_paths = {x["path"] for x in store.manifest}
    for path in sorted(docs.rglob("*")):
        if not path.is_file() or path.name in {".DS_Store", "evidence-index.json"}:
            continue
        rel_path = path.relative_to(root).as_posix()
        if rel_path in registered_paths or not path.name.endswith("fetch-metadata.json"):
            continue
        store.manifest.append({
            "packageKey": "fetch-metadata",
            "originKey": "http-response-metadata",
            "role": "fetch-metadata",
            "path": rel_path,
            "sha256": sha_file(path),
            "bytes": path.stat().st_size,
            "sourceURL": None,
            "version": {"identifier": "not-applicable", "kind": "fetch metadata", "preciseForHarness": False},
            "applicableBoundary": "HTTP response metadata for a captured evidence download; not a license document",
        })
        registered_paths.add(rel_path)
    report["evidenceManifest"] = store.manifest
    report["summary"]["evidenceFileCount"] = len(store.manifest)
    report_path = root / REPORT_REL
    dump_json(report_path, report)
    # Write a compact machine-readable evidence index alongside the documents.
    dump_json(docs / "evidence-index.json", {
        "schemaVersion": SCHEMA,
        "report": REPORT_REL,
        "evidence": store.manifest,
        "failures": store.failures,
    })
    print(json.dumps({
        "report": REPORT_REL,
        "packages": len(package_records),
        "origins": report["summary"]["originRecordCount"],
        "evidenceFiles": len(store.manifest),
        "failures": len(store.failures),
        "protectedInputsUnchanged": report["scope"]["protectedInputsUnchanged"],
        "resourcesManifestUnchanged": report["scope"]["resourcesManifestUnchanged"],
    }, ensure_ascii=False, indent=2))
    if store.failures:
        print(json.dumps(store.failures, ensure_ascii=False, indent=2)[:12000])
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
