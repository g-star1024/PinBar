#!/usr/bin/env python3
"""Build a read-only license/copyright/NOTICE evidence ledger for local CLIs.

This script complements audit.py; it does not decide legal sufficiency and it
never changes catalog licenseStatus/releaseAllowed.  Python manifests are
parsed with ast through audit.py helpers.  No manifest, setup.py, package
install hook, network endpoint, or upstream program is executed.

The repository-root Apache text is recorded only as root evidence.  It is not
copied into, or treated as package-specific authority for, any harness.
"""

from __future__ import annotations

import argparse
import ast
import hashlib
import json
import re
import sys
from collections import Counter, defaultdict
from pathlib import Path
from typing import Any, Dict, Iterable, List, Optional, Sequence, Tuple

try:  # Support both ``python path/script.py`` and package-style imports.
    from . import audit as audit_lib
except ImportError:  # pragma: no cover - exercised by the documented CLI.
    import audit as audit_lib  # type: ignore


SCHEMA_VERSION = 1
PINNED_COMMIT = audit_lib.PINNED_COMMIT
MAX_TEXT_BYTES = 16 * 1024 * 1024

TEXT_SUFFIXES = {
    ".py", ".md", ".markdown", ".rst", ".txt", ".toml", ".json", ".js",
    ".jsx", ".ts", ".tsx", ".swift", ".sh", ".bash", ".zsh", ".yaml",
    ".yml", ".cfg", ".ini", ".html", ".htm", ".css", ".scss", ".xml",
    ".csv", ".tsv", ".sql", ".go", ".rs", ".java", ".c", ".cc", ".cpp",
    ".h", ".hpp", ".rb", ".php", ".pl", ".lua", ".vue", ".svelte",
}
README_NAMES = {"readme", "readme.md", "readme.rst", "readme.txt"}
LICENSE_DIR_NAMES = {"license", "licenses", "licence", "licences"}
NOTICE_RE = re.compile(
    r"^(?:notice|notices|third[_-]party[_-]notices?|third[_-]party[_-]license[s]?"
    r"|third[_-]party[_-]copyright[s]?)(?:[._-].*)?$",
    re.I,
)
AUTHORS_RE = re.compile(r"^(?:authors?|author[s]?)(?:[._-].*)?$", re.I)
COPYRIGHT_NAME_RE = re.compile(r"^(?:copyright|copyrights)(?:[._-].*)?$", re.I)
ATTRIBUTION_RE = re.compile(r"^(?:attribution|attributions)(?:[._-].*)?$", re.I)
LICENSE_NAME_RE = re.compile(
    r"^(?:licen[cs]e|licen[cs]es|copying)(?:[._-].*)?$", re.I
)
COPYRIGHT_LINE_RE = re.compile(
    r"(?i)(?:copyright|spdx-filecopyrighttext|©|版权所有|著作权所有)"
)
NOTICE_LIKE_COPYRIGHT_RE = re.compile(
    r"(?i)(?:spdx-filecopyrighttext|copyright\s*(?:\(c\)|©)?\s*\d{4}"
    r"|copyright\s*(?:\(c\)|©)|©\s*\d{4}|版权所有|著作权所有)"
)
SPDX_HEADER_RE = re.compile(r"SPDX-License-Identifier\s*:\s*(.+)", re.I)
INLINE_LICENSE_RE = re.compile(
    r"(?i)\b(?:licensed|released|distributed)\s+under\b|@license\b"
)
ROOT_LICENSE_LINK_RE = re.compile(
    r"(?i)(?:"
    r"github\.com/HKUDS/CLI-Anything/(?:blob|tree)/[^\s)]*LICENSE"
    r"|\[[^\]]*\]\([^)]*(?:^|[/(])LICENSE(?:\.[A-Za-z0-9]+)?(?:[?#][^)]*)?\)"
    r"|(?:\.\./)+LICENSE(?:\.[A-Za-z0-9]+)?"
    r"|\./LICENSE(?:\.[A-Za-z0-9]+)?"
    r"|`LICENSE(?:\.[A-Za-z0-9]+)?`"
    r")"
)

# Each pattern is an evidence classifier, not a conclusion that the complete
# text is valid, applicable, or sufficient for distribution.
LICENSE_PATTERNS: Sequence[Tuple[str, re.Pattern[str]]] = [
    ("AGPL-3.0", audit_lib.AGPL3_RE),
    ("LGPL-3.0", re.compile(r"GNU Lesser General Public License\s+v?3|LGPL-3\.0", re.I)),
    ("GPL-3.0", audit_lib.GPL3_RE),
    ("MPL-2.0", re.compile(r"Mozilla Public License\s+(?:Version\s+)?2\.0|MPL-2\.0", re.I)),
    ("Apache-2.0", audit_lib.LICENSE_RE),
    ("MIT", audit_lib.MIT_RE),
    ("ISC", re.compile(r"\bISC\s+License\b|Permission to use, copy, modify, and/or distribute this software", re.I)),
    ("BSD-3-Clause", re.compile(r"BSD\s+3-Clause|Redistribution and use in source and binary forms.*Neither the name", re.I | re.S)),
    ("BSD-2-Clause", re.compile(r"BSD\s+2-Clause|Redistributions of source code must retain the above copyright notice", re.I)),
    ("Proprietary", re.compile(r"\bAll rights reserved\b|\bproprietary\s+license\b|commercial license required", re.I)),
]
FAMILY_PATTERNS: Sequence[Tuple[str, str, re.Pattern[str]]] = [
    ("Apache-Software-License", "Apache", re.compile(r"License\s*::\s*OSI Approved\s*::\s*Apache Software License", re.I)),
    ("BSD", "BSD", re.compile(r"License\s*::\s*OSI Approved\s*::\s*BSD License", re.I)),
]


def read_json(path: Path) -> Any:
    return json.loads(path.read_text(encoding="utf-8"))


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def file_sha256(path: Path) -> Optional[str]:
    try:
        return sha256_bytes(path.read_bytes())
    except OSError:
        return None


def json_dump(path: Path, value: Any) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(
        json.dumps(value, ensure_ascii=False, indent=2, sort_keys=False) + "\n",
        encoding="utf-8",
    )


def clean_line(line: str) -> str:
    return line.rstrip("\r\n")[:2000]


def relative_posix(path: Path, root: Path) -> str:
    return path.relative_to(root).as_posix()


def detect_spdx(text: str, declaration_context: bool = False) -> List[str]:
    found = {spdx for spdx, pattern in LICENSE_PATTERNS if pattern.search(text)}
    # GPL-3.0 is a substring of AGPL-3.0/LGPL-3.0; those identifiers must not
    # create a phantom second declaration/internal conflict.
    if {"AGPL-3.0", "LGPL-3.0"} & found:
        found.discard("GPL-3.0")
    # Bare MIT is common in setup(license="MIT"), SPDX expressions and README
    # headings, but matching it in arbitrary full text would be noisy.
    if declaration_context and re.search(r"(?<![A-Za-z0-9.])MIT(?![A-Za-z0-9.])", text):
        found.add("MIT")
    return sorted(found)


def license_families(text: str) -> List[str]:
    families = [name for name, _family, pattern in FAMILY_PATTERNS if pattern.search(text)]
    if re.search(r"\bApache(?:\s+Software\s+License)?\b", text, re.I):
        families.append("Apache")
    if re.search(r"\bBSD\b", text, re.I):
        families.append("BSD")
    return sorted(set(families))


def full_text_markers(text: str) -> List[str]:
    markers: List[str] = []
    if re.search(r"Apache License\s+Version\s+2\.0", text, re.I):
        markers.append("apache-2.0-full-text-preamble")
    if re.search(r"GNU AFFERO GENERAL PUBLIC LICENSE\s+Version 3", text, re.I):
        markers.append("agpl-3.0-full-text-preamble")
    if re.search(r"GNU LESSER GENERAL PUBLIC LICENSE\s+Version 3", text, re.I):
        markers.append("lgpl-3.0-full-text-preamble")
    if re.search(r"GNU GENERAL PUBLIC LICENSE\s+Version 3", text, re.I):
        markers.append("gpl-3.0-full-text-preamble")
    if re.search(r"MIT License", text, re.I) and re.search(r"Permission is hereby granted, free of charge", text, re.I):
        markers.append("mit-full-permission-notice")
    if re.search(r"BSD 2-Clause|BSD 3-Clause", text, re.I) and re.search(r"Redistribution and use in source and binary forms", text, re.I | re.S):
        markers.append("bsd-full-redistribution-notice")
    return markers


def sanitize_message(message: str) -> str:
    return re.sub(
        r"/(?:[^/\s'\"]+/)+(?=(?:setup\.py|pyproject\.toml|package\.json)\b)",
        "<path>/", message,
    )


def sanitize_error(exc: BaseException) -> str:
    return sanitize_message(f"{type(exc).__name__}: {exc}")


def classify_declaration(raw: Any, kind: str, path: str, line: int,
                         excerpt: Optional[str] = None,
                         extra: Optional[Dict[str, Any]] = None) -> Dict[str, Any]:
    text = str(raw or "")
    spdx = detect_spdx(text, declaration_context=True)
    families = license_families(text)
    record: Dict[str, Any] = {
        "kind": kind,
        "path": path,
        "line": line,
        "raw": text[:2000],
        "spdxCandidates": sorted(set(spdx)),
        "classifier": "License ::" in text or kind == "package-classifier",
        "versionExplicit": bool(spdx),
        "licenseFamilies": sorted(set(families)),
        "excerpt": clean_line(excerpt) if excerpt is not None else None,
    }
    if extra:
        record.update(extra)
    return record


def setup_constants(tree: ast.AST) -> Dict[str, Any]:
    constants: Dict[str, Any] = {}
    for node in tree.body:  # type: ignore[attr-defined]
        if isinstance(node, ast.Assign) and len(node.targets) == 1 and isinstance(node.targets[0], ast.Name):
            value = audit_lib.literal(node.value, constants)
            if value is not None:
                constants[node.targets[0].id] = value
    return constants


def setup_declaration_evidence(path: Path, rel: str) -> Tuple[List[Dict[str, Any]], List[Dict[str, Any]], Optional[str]]:
    declarations: List[Dict[str, Any]] = []
    authors: List[Dict[str, Any]] = []
    try:
        source = path.read_text(encoding="utf-8")
        tree = ast.parse(source, filename=str(path))
    except (OSError, SyntaxError, UnicodeDecodeError) as exc:
        return declarations, authors, sanitize_error(exc)
    lines = source.splitlines()
    constants = setup_constants(tree)

    def line_text(lineno: int) -> str:
        return lines[lineno - 1] if 0 < lineno <= len(lines) else ""

    for node in ast.walk(tree):
        if not isinstance(node, ast.Call):
            continue
        func = node.func
        is_setup = (
            isinstance(func, ast.Name) and func.id == "setup"
        ) or (isinstance(func, ast.Attribute) and func.attr == "setup")
        if not is_setup:
            continue
        for keyword in node.keywords:
            if not keyword.arg:
                continue
            lineno = getattr(keyword.value, "lineno", getattr(keyword, "lineno", 1))
            if keyword.arg == "license":
                value = audit_lib.literal(keyword.value, constants)
                declarations.append(classify_declaration(
                    value if value is not None else ast.get_source_segment(source, keyword.value),
                    "setup-license", rel, lineno, line_text(lineno),
                    {"astResolved": value is not None},
                ))
            elif keyword.arg in {"license_file", "license_files"}:
                value = audit_lib.literal(keyword.value, constants)
                declarations.append({
                    "kind": "setup-license-file-reference",
                    "path": rel,
                    "line": lineno,
                    "raw": str(value if value is not None else ast.get_source_segment(source, keyword.value)),
                    "spdxCandidates": [],
                    "classifier": False,
                    "licenseFileReference": True,
                    "excerpt": clean_line(line_text(lineno)),
                })
            elif keyword.arg in {"author", "author_email", "maintainer", "maintainer_email"}:
                value = audit_lib.literal(keyword.value, constants)
                authors.append({
                    "kind": f"setup-{keyword.arg}",
                    "path": rel,
                    "line": lineno,
                    "value": value if value is not None else ast.get_source_segment(source, keyword.value),
                })
    for node in ast.walk(tree):
        if isinstance(node, ast.Constant) and isinstance(node.value, str) and "License ::" in node.value:
            declarations.append(classify_declaration(
                node.value, "package-classifier", rel, getattr(node, "lineno", 1),
                line_text(getattr(node, "lineno", 1)),
            ))
    return declarations, authors, None


def pyproject_declaration_evidence(path: Path, rel: str) -> Tuple[List[Dict[str, Any]], List[Dict[str, Any]], Optional[str]]:
    declarations: List[Dict[str, Any]] = []
    authors: List[Dict[str, Any]] = []
    try:
        text = path.read_text(encoding="utf-8")
    except OSError as exc:
        return declarations, authors, str(exc)
    section = ""
    for lineno, line in enumerate(text.splitlines(), 1):
        section_match = re.match(r"^\s*\[([^\]]+)\]\s*$", line)
        if section_match:
            section = section_match.group(1).strip()
            continue
        if section != "project":
            continue
        if "License ::" in line:
            for raw in re.findall(r"[\"']([^\"']*License ::[^\"']*)[\"']", line) or [line]:
                declarations.append(classify_declaration(raw, "package-classifier", rel, lineno, line))
        elif re.match(r"^\s*license\s*=", line, re.I):
            strings = re.findall(r"[\"']([^\"']+)[\"']", line)
            file_match = re.search(r"\bfile\s*=\s*[\"']([^\"']+)[\"']", line)
            if file_match:
                declarations.append({
                    "kind": "pyproject-license-file-reference",
                    "path": rel,
                    "line": lineno,
                    "raw": file_match.group(1),
                    "spdxCandidates": [],
                    "classifier": False,
                    "licenseFileReference": True,
                    "excerpt": clean_line(line),
                })
            else:
                raw = " ".join(strings) if strings else line
                declarations.append(classify_declaration(raw, "pyproject-license", rel, lineno, line))
        elif re.match(r"^\s*authors?\s*=", line, re.I):
            authors.append({"kind": "pyproject-authors", "path": rel, "line": lineno, "value": line.strip()[:2000]})
    return declarations, authors, None


def package_json_declaration_evidence(path: Path, rel: str) -> Tuple[List[Dict[str, Any]], List[Dict[str, Any]], Optional[str]]:
    declarations: List[Dict[str, Any]] = []
    authors: List[Dict[str, Any]] = []
    try:
        text = path.read_text(encoding="utf-8")
    except OSError as exc:
        return declarations, authors, str(exc)
    for lineno, line in enumerate(text.splitlines(), 1):
        if re.search(r"[\"']license(?:s)?[\"']\s*:", line, re.I):
            raw_values = re.findall(r"[\"']([^\"']+)[\"']", line)
            # The first quoted token is the field name, not its value.
            if raw_values and raw_values[0].lower().rstrip("s") == "license":
                raw_values = raw_values[1:]
            raw = " ".join(raw_values) if raw_values else line
            declarations.append(classify_declaration(raw, "package-json-license", rel, lineno, line))
        elif re.search(r"[\"'](?:author|authors|maintainers?)[\"']\s*:", line, re.I):
            authors.append({"kind": "package-json-author", "path": rel, "line": lineno, "value": line.strip()[:2000]})
    return declarations, authors, None


def manifest_evidence(harness: Path, package_root: Path, manifest_paths: Sequence[str]) -> Tuple[List[Dict[str, Any]], List[Dict[str, Any]], List[Dict[str, Any]]]:
    declarations: List[Dict[str, Any]] = []
    authors: List[Dict[str, Any]] = []
    manifests: List[Dict[str, Any]] = []
    for manifest_rel in manifest_paths:
        path = harness / manifest_rel
        if not path.is_file() or path.is_symlink():
            continue
        package_rel = relative_posix(path, package_root)
        raw = path.read_bytes()
        parse_error: Optional[str] = None
        if path.name == "setup.py":
            metadata = audit_lib.setup_metadata(path)
            found, found_authors, parse_error = setup_declaration_evidence(path, package_rel)
        elif path.name == "pyproject.toml":
            metadata = audit_lib.pyproject_metadata(path)
            found, found_authors, parse_error = pyproject_declaration_evidence(path, package_rel)
        else:
            metadata = audit_lib.package_json_metadata(path)
            found, found_authors, parse_error = package_json_declaration_evidence(path, package_rel)
        declarations.extend(found)
        authors.extend(found_authors)
        manifests.append({
            "path": package_rel,
            "sha256": sha256_bytes(raw),
            "bytes": len(raw),
            "name": path.name,
            "packageName": metadata.get("name"),
            "packageVersion": metadata.get("version"),
            "auditDeclaredLicenses": metadata.get("declaredLicenses") or [],
            "parseError": parse_error or metadata.get("parseError"),
        })
    return declarations, authors, manifests


def file_categories(rel: str) -> List[str]:
    path = Path(rel)
    name = path.name
    lower = name.lower()
    categories: List[str] = []
    if any(part.lower() in LICENSE_DIR_NAMES for part in path.parts[:-1]):
        categories.append("license-text")
    if LICENSE_NAME_RE.match(name):
        categories.append("license-text")
    if COPYRIGHT_NAME_RE.match(name):
        categories.append("copyright")
        if "license-text" not in categories:
            categories.append("copyright-file")
    if NOTICE_RE.match(name) or ATTRIBUTION_RE.match(name) or lower.startswith("third_party_notices") or lower.startswith("third-party-notices"):
        categories.append("notice")
    if AUTHORS_RE.match(name):
        categories.append("authors")
    return list(dict.fromkeys(categories))


def read_limited(path: Path, skipped: List[Dict[str, Any]], rel: str) -> Optional[bytes]:
    try:
        size = path.stat().st_size
        if size > MAX_TEXT_BYTES:
            skipped.append({"path": rel, "reason": "text-file-too-large", "bytes": size})
            return None
        return path.read_bytes()
    except OSError as exc:
        skipped.append({"path": rel, "reason": f"read-error: {type(exc).__name__}"})
        return None


def vendor_file_info(vendor_root: Path, vendor_rel: str, rel: str,
                     source_hash: str) -> Dict[str, Any]:
    path = vendor_root / vendor_rel / rel
    if not path.is_file() or path.is_symlink():
        return {"vendorPath": f"{vendor_rel}/{rel}", "vendorSHA256": None, "vendorMirrorMatches": None}
    vendor_hash = file_sha256(path)
    return {
        "vendorPath": f"{vendor_rel}/{rel}",
        "vendorSHA256": vendor_hash,
        "vendorMirrorMatches": vendor_hash == source_hash,
    }


def license_file_record(path: Path, rel: str, data: bytes, text: str,
                        vendor_root: Path, vendor_rel: str) -> Dict[str, Any]:
    categories = file_categories(rel)
    spdx = detect_spdx(text, declaration_context=bool(categories))
    full_markers = full_text_markers(text)
    notice_only = "notice" in categories and not full_markers and not spdx
    preview = re.sub(r"\s+", " ", text.strip())[:800]
    record = {
        "path": rel,
        "categories": categories,
        "bytes": len(data),
        "sha256": sha256_bytes(data),
        "textCandidate": bool(spdx or full_markers or categories),
        "detectedSpdx": spdx,
        "fullTextMarkers": full_markers,
        "fullTextCandidate": bool(full_markers),
        "noticeOnlyCandidate": notice_only,
        "preview": preview,
    }
    record.update(vendor_file_info(vendor_root, vendor_rel, rel, record["sha256"]))
    return record


def scan_package_text_files(package_root: Path, vendor_root: Path, vendor_rel: str,
                            ignored: Sequence[str]) -> Dict[str, Any]:
    license_files: List[Dict[str, Any]] = []
    readme_declarations: List[Dict[str, Any]] = []
    copyright_lines: List[Dict[str, Any]] = []
    spdx_headers: List[Dict[str, Any]] = []
    source_notices: List[Dict[str, Any]] = []
    skipped: List[Dict[str, Any]] = []
    symlinks: List[str] = []
    scanned_text_files = 0

    paths = sorted(p for p in package_root.rglob("*") if p.is_file() or p.is_symlink())
    for path in paths:
        rel = relative_posix(path, package_root)
        if audit_lib.should_ignore(Path(rel)):
            continue
        if path.is_symlink():
            symlinks.append(rel)
            continue
        if not path.is_file():
            continue
        categories = file_categories(rel)
        is_readme = path.name.lower() in README_NAMES or (
            path.name.lower().startswith("readme") and path.suffix.lower() in {".md", ".rst", ".txt"}
        )
        is_text = path.suffix.lower() in TEXT_SUFFIXES or path.name in {"LICENSE", "LICENCE", "COPYING", "NOTICE", "AUTHORS", "COPYRIGHT"} or bool(categories)
        if not (categories or is_readme or is_text):
            continue
        data = read_limited(path, skipped, rel)
        if data is None:
            continue
        scanned_text_files += 1
        text = data.decode("utf-8", errors="replace")
        source_hash = sha256_bytes(data)

        if categories:
            license_files.append(license_file_record(path, rel, data, text, vendor_root, vendor_rel))

        if is_readme:
            lines = text.splitlines()
            heading_indices = [
                index for index, line in enumerate(lines)
                if re.match(r"^#{1,6}\s*(?:license|licence|licensing)\s*$", line, re.I)
            ]
            license_section_ranges: List[Tuple[int, int]] = []
            for heading_index in heading_indices:
                heading_line = lines[heading_index]
                section_lines: List[str] = []
                declaration_lines: List[int] = []
                end_index = len(lines) - 1
                for offset in range(heading_index + 1, len(lines)):
                    if re.match(r"^#{1,6}\s+", lines[offset]):
                        end_index = offset - 1
                        break
                    section_lines.append(lines[offset])
                    if detect_spdx(lines[offset], declaration_context=True) or re.search(r"(?i)\blicense\b", lines[offset]):
                        declaration_lines.append(offset + 1)
                license_section_ranges.append((heading_index + 1, end_index + 1))
                section = "\n".join(section_lines)[:12000]
                spdx = detect_spdx(section, declaration_context=True)
                root_link = bool(ROOT_LICENSE_LINK_RE.search(section))
                raw_section = re.sub(r"\s+", " ", section.strip())[:2000]
                first_declaration_line = declaration_lines[0] if declaration_lines else heading_index + 1
                readme_declarations.append({
                    "kind": "readme-license-section",
                    "path": rel,
                    "line": heading_index + 1,
                    "declarationLines": declaration_lines,
                    "firstDeclarationLine": first_declaration_line,
                    "raw": raw_section,
                    "hasDeclarationText": bool(raw_section),
                    "spdxCandidates": spdx,
                    "classifier": False,
                    "referencesRootLicense": root_link,
                    "heading": clean_line(heading_line),
                })
            for lineno, line in enumerate(text.splitlines(), 1):
                badge_match = re.search(
                    r"(?i)(?:!\[[^\]]*licen[cs]e[^\]]*\]\([^)]+\)"
                    r"|https?://img\.shields\.io/badge/[^\s)]*licen[cs]e[^\s)]*)",
                    line,
                )
                inline_field_match = re.match(
                    r"^\s*(?:[-*]\s*)?(?:\*\*)?licen[cs]e(?:\*\*)?\s*:\s*(.+)$",
                    line, re.I,
                )
                if not (SPDX_HEADER_RE.search(line) or INLINE_LICENSE_RE.search(line)
                        or badge_match or inline_field_match):
                    continue
                in_license_section = any(start <= lineno <= end for start, end in license_section_ranges)
                if in_license_section and not SPDX_HEADER_RE.search(line):
                    continue
                if any(item["path"] == rel and item["line"] == lineno for item in spdx_headers):
                    continue
                spdx = detect_spdx(line, declaration_context=True)
                if badge_match:
                    normalized_badge = re.sub(r"[_-]+", " ", badge_match.group(0))
                    spdx = sorted(set(spdx) | set(detect_spdx(normalized_badge, declaration_context=True)))
                if SPDX_HEADER_RE.search(line):
                    match = SPDX_HEADER_RE.search(line)
                    expression = match.group(1).strip().rstrip("*/ ").strip() if match else line.strip()
                    spdx_headers.append({
                        "kind": "spdx-header",
                        "path": rel,
                        "line": lineno,
                        "raw": expression[:500],
                        "spdxCandidates": spdx,
                        "classifier": False,
                        "sha256": source_hash,
                    })
                else:
                    inside_existing_section = any(
                        item["path"] == rel
                        and item["line"] <= lineno <= max(item.get("declarationLines") or [item["line"]])
                        for item in readme_declarations
                    )
                    if inside_existing_section and not badge_match and not inline_field_match:
                        continue
                    kind = "readme-license-badge" if badge_match else "readme-inline-license-statement"
                    readme_declarations.append({
                        "kind": kind,
                        "path": rel,
                        "line": lineno,
                        "declarationLines": [lineno],
                        "firstDeclarationLine": lineno,
                        "raw": line.strip()[:2000],
                        "hasDeclarationText": True,
                        "spdxCandidates": spdx,
                        "classifier": False,
                        "referencesRootLicense": bool(ROOT_LICENSE_LINK_RE.search(line)),
                        "evidenceLimitation": "README badge/inline label only; not full license text or proof of grant.",
                    })

        for lineno, line in enumerate(text.splitlines(), 1):
            if COPYRIGHT_LINE_RE.search(line):
                copyright_lines.append({
                    "path": rel,
                    "line": lineno,
                    "text": clean_line(line.strip()),
                    "noticeLike": bool(NOTICE_LIKE_COPYRIGHT_RE.search(line)),
                    "sha256": source_hash,
                })
            if not is_readme and not categories:
                if SPDX_HEADER_RE.search(line):
                    match = SPDX_HEADER_RE.search(line)
                    expression = match.group(1).strip().rstrip("*/ ").strip() if match else line.strip()
                    spdx_headers.append({
                        "kind": "source-spdx-header",
                        "path": rel,
                        "line": lineno,
                        "raw": expression[:500],
                        "spdxCandidates": detect_spdx(expression, declaration_context=True) or detect_spdx(line, declaration_context=True),
                        "classifier": False,
                        "sha256": source_hash,
                    })
                elif INLINE_LICENSE_RE.search(line):
                    source_notices.append({
                        "kind": "source-license-notice",
                        "path": rel,
                        "line": lineno,
                        "text": clean_line(line.strip()),
                        "spdxCandidates": detect_spdx(line),
                        "sha256": source_hash,
                    })

    return {
        "files": license_files,
        "readmeDeclarations": readme_declarations,
        "copyrightLines": copyright_lines,
        "spdxHeaders": spdx_headers,
        "sourceNotices": source_notices,
        "skippedFiles": skipped,
        "symlinksNotFollowed": symlinks,
        "scannedTextFileCount": scanned_text_files,
        "ignoredPathParts": sorted(audit_lib.IGNORE_NAMES),
    }


def unique_declarations(items: Iterable[Dict[str, Any]]) -> List[Dict[str, Any]]:
    unique: Dict[Tuple[str, str, int, str, str], Dict[str, Any]] = {}
    for item in items:
        key = (
            str(item.get("kind")), str(item.get("path")), int(item.get("line") or 0),
            str(item.get("raw")), json.dumps(item.get("spdxCandidates") or []),
        )
        unique[key] = item
    return [unique[key] for key in sorted(unique, key=lambda k: (k[1], k[2], k[0], k[3]))]


def declaration_ids(items: Sequence[Dict[str, Any]]) -> List[str]:
    return sorted({spdx for item in items for spdx in item.get("spdxCandidates") or []})


def catalog_declared_ids(values: Sequence[Any]) -> List[str]:
    result = set()
    for value in values:
        text = str(value)
        normalized = audit_lib.normalize_license(text)
        if normalized:
            result.add(normalized)
        # catalog.json stores already-normalized values such as "MIT"; the
        # legacy text regex alone does not recognize that bare token.
        result.update(detect_spdx(text, declaration_context=True))
    return sorted(result)


def required_evidence_codes(declared: Sequence[str], unknown: Sequence[Dict[str, Any]],
                            empty_declarations: Sequence[Dict[str, Any]],
                            relation: str, internal_conflict: bool,
                            root_link_ambiguity: bool, copyright_lines: Sequence[Dict[str, Any]],
                            notices: Sequence[Dict[str, Any]], missing_text: Sequence[str],
                            no_package_text: bool) -> List[str]:
    codes = ["package-specific-copyright-and-license-grant"]
    if missing_text or no_package_text:
        codes.append("entry-level-full-license-text")
    if relation == "non-apache-inconsistent":
        codes.append("root-apache-statement-reconciliation")
    if internal_conflict:
        codes.append("internal-declaration-conflict-reconciliation")
    if unknown:
        codes.append("unrecognized-or-version-ambiguous-declaration-review")
    if empty_declarations:
        codes.append("empty-readme-license-section-clarification")
    if root_link_ambiguity:
        codes.append("readme-root-license-link-clarification")
    if not any(line.get("noticeLike") for line in copyright_lines):
        codes.append("author-and-contributor-copyright-provenance")
    else:
        codes.append("complete-author-and-contributor-notice-review")
    if notices:
        codes.append("notice-and-third-party-attribution-review")
    if "GPL-3.0" in declared or "AGPL-3.0" in declared or "LGPL-3.0" in declared:
        codes.append("copyleft-source-and-distribution-obligation-review")
    return codes


def evidence_actions(codes: Sequence[str], declared: Sequence[str], missing_text: Sequence[str]) -> List[str]:
    actions = {
        "package-specific-copyright-and-license-grant":
            "Obtain authoritative evidence for this package's copyright holders/contributors and its grant at the pinned commit; the repository-root Apache text alone does not establish that grant.",
        "entry-level-full-license-text":
            "Preserve a package-specific LICENSE/COPYING full text and hash, or obtain the exact text from the rightsholder; do not substitute the root Apache file for another license or for missing package authority.",
        "root-apache-statement-reconciliation":
            "Reconcile the non-Apache package declaration(s) with the single root Apache-2.0 statement through authorized rightsholder clarification and legal review; a metadata label is not proof of dual licensing.",
        "internal-declaration-conflict-reconciliation":
            "Resolve conflicting setup/classifier/README/SPDX statements within this same package and identify which source is authoritative before distribution.",
        "unrecognized-or-version-ambiguous-declaration-review":
            "Identify the exact license/version behind the unrecognized or version-ambiguous classifier or declaration; do not silently map an Apache family label to Apache-2.0.",
        "empty-readme-license-section-clarification":
            "The README has a License heading without usable license terms. Obtain an explicit authoritative grant and full text; an empty heading is not evidence of licensing.",
        "readme-root-license-link-clarification":
            "Clarify whether the README license label or the linked repository-root Apache terms govern; the label and root link are ambiguous evidence.",
        "author-and-contributor-copyright-provenance":
            "No notice-like copyright line was found in the scanned text. Obtain author/contributor provenance and copyright notices; absence of a line does not mean absence of copyright.",
        "complete-author-and-contributor-notice-review":
            "Review all found copyright/SPDX file-copyright lines and collect omitted contributor/NOTICE attributions; scanning does not prove completeness.",
        "notice-and-third-party-attribution-review":
            "Review NOTICE/THIRD_PARTY files separately from the harness's own license grant and preserve required third-party attributions.",
        "copyleft-source-and-distribution-obligation-review":
            "Have counsel review GPL/AGPL/LGPL scope, corresponding-source, notice, and network/distribution obligations; this ledger records evidence only.",
    }
    result = [actions[code] for code in codes if code in actions]
    if missing_text:
        result.append("Missing package-level full-text candidates for: " + ", ".join(missing_text) + ".")
    elif not declared:
        result.append("No recognized package-level license declaration was found; the required license and full text are undetermined, not Apache-cleared.")
    return result


def build_package(entry: Dict[str, Any], entries_by_package: Dict[str, List[Dict[str, Any]]],
                  source_root: Path, vendor_root: Path) -> Dict[str, Any]:
    upstream_rel = str(entry.get("upstreamPath") or "").strip("/")
    vendor_rel = str(entry.get("vendorPath") or "").strip("/")
    if not upstream_rel or not vendor_rel:
        raise SystemExit(f"Local entry lacks upstream/vendor path: {entry.get('id')}")
    package_root = source_root / upstream_rel
    harness_rel = str(entry.get("relativePath") or "").strip("/")
    harness = source_root / harness_rel if harness_rel else package_root / "agent-harness"
    if not harness.is_dir():
        # cli-hub uses relativePath=cli-hub; this fallback keeps errors explicit.
        harness = package_root
    vendor_package_root = vendor_root / vendor_rel
    root_exists = package_root.is_dir()
    if not root_exists:
        raise SystemExit(f"Missing upstream package directory for {entry['id']}: {upstream_rel}")

    primary, audit_meta, audit_manifest_paths = audit_lib.inspect_manifest(harness)
    catalog_manifest_paths = entry.get("manifestPaths") or []
    manifest_paths = list(dict.fromkeys(audit_manifest_paths or catalog_manifest_paths))
    declarations, authors, manifests = manifest_evidence(harness, package_root, manifest_paths)
    scan = scan_package_text_files(package_root, vendor_root, vendor_rel, audit_lib.IGNORE_NAMES)
    declarations.extend(scan["readmeDeclarations"])
    declarations.extend(scan["spdxHeaders"])
    declarations = unique_declarations(declarations)
    declared = declaration_ids(declarations)
    all_unresolved = [
        item for item in declarations
        if not item.get("spdxCandidates")
        and not item.get("licenseFileReference")
        and item.get("kind") != "source-spdx-header"
    ]
    # SPDX expressions can contain non-pattern IDs; retain them for review even
    # when a known token elsewhere in the same expression was recognized.
    for item in declarations:
        raw = str(item.get("raw") or "")
        if item.get("kind", "").endswith("spdx-header") and raw and not item.get("spdxCandidates"):
            if item not in all_unresolved:
                all_unresolved.append(item)

    # An unversioned Apache classifier is not a second, conflicting license
    # when the same package explicitly says Apache-2.0.  It remains visible in
    # the evidence list, but no longer drives ambiguity or contradiction.
    unresolved: List[Dict[str, Any]] = []
    for item in all_unresolved:
        families = item.get("licenseFamilies") or []
        resolved_by: Optional[str] = None
        if set(families) <= {"Apache", "Apache-Software-License"} and "Apache-2.0" in declared:
            resolved_by = "explicit-apache-2.0-declaration-in-same-package"
        elif set(families) <= {"BSD"} and any(x.startswith("BSD-") for x in declared):
            resolved_by = "explicit-bsd-clause-declaration-in-same-package"
        if resolved_by:
            item["resolvedByOtherDeclaration"] = resolved_by
        else:
            unresolved.append(item)
    unknown = unresolved
    substantive_unknown = [item for item in unknown if item.get("hasDeclarationText", True)]
    empty_declarations = [item for item in unknown if item.get("hasDeclarationText") is False]

    catalog_declared = catalog_declared_ids(entry.get("declaredLicenses") or [])
    audit_declared, audit_license_evidence, audit_texts = audit_lib.license_evidence(package_root, harness)
    audit_declared = sorted(set(audit_declared) | set(catalog_declared_ids(audit_meta.get("declaredLicenses") or [])))

    non_apache = [spdx for spdx in declared if spdx != "Apache-2.0"]
    if non_apache:
        relation = "non-apache-inconsistent"
        contradicts: Optional[bool] = True
    elif declared == ["Apache-2.0"] and not substantive_unknown:
        relation = "apache-only-declaration-consistent-text-not-cleared"
        contradicts = False
    else:
        relation = "no-determinate-package-declaration" if not declared else "declaration-needs-review"
        contradicts = None
    internal_conflict = len(declared) > 1
    root_link_ambiguity = any(
        item.get("referencesRootLicense")
        and (item.get("spdxCandidates") or item.get("hasDeclarationText"))
        for item in scan["readmeDeclarations"]
    )

    full_text_spdx = sorted({
        spdx
        for file_record in scan["files"]
        if file_record.get("fullTextCandidate")
        for spdx in file_record.get("detectedSpdx") or []
    })
    missing_text = [spdx for spdx in declared if spdx not in full_text_spdx]
    license_files = [f for f in scan["files"] if "license-text" in f.get("categories", [])]
    notice_files = [f for f in scan["files"] if "notice" in f.get("categories", [])]
    author_files = [f for f in scan["files"] if "authors" in f.get("categories", [])]
    copyright_files = [f for f in scan["files"] if "copyright" in f.get("categories", [])]
    no_package_text = not any(f.get("fullTextCandidate") for f in license_files + copyright_files)
    full_text_status = (
        "no-package-license-full-text-found" if no_package_text and not declared
        else "missing-for-all-declared-licenses" if missing_text and len(missing_text) == len(declared) and declared
        else "missing-for-some-declared-licenses" if missing_text
        else "full-text-found-for-recognized-declarations" if declared
        else "license-text-found-but-declaration-unresolved"
    )
    package_full_text_missing = bool(missing_text) or no_package_text
    codes = required_evidence_codes(
        declared, unknown, empty_declarations, relation, internal_conflict,
        root_link_ambiguity, scan["copyrightLines"], notice_files, missing_text,
        no_package_text,
    )
    actions = evidence_actions(codes, declared, missing_text)
    entry_ids = sorted(item["id"] for item in entries_by_package[vendor_rel])
    catalog_statuses = sorted({item.get("licenseStatus") for item in entries_by_package[vendor_rel]})
    expected_status = (
        "conflict" if non_apache or len(declared) > 1
        else "consistent-apache-root-text" if declared == ["Apache-2.0"] and not substantive_unknown
        else "root-apache-only"
    )
    vendor_manifest_match: Optional[bool] = None
    if manifests:
        matches = []
        for manifest in manifests:
            # manifest.path already includes the package directory name, e.g.
            # agent-harness/setup.py; vendor_package_root is its mirror root.
            candidate = vendor_package_root / manifest["path"]
            if candidate.is_file() and not candidate.is_symlink():
                matches.append(file_sha256(candidate) == manifest["sha256"])
            else:
                matches.append(None)
        vendor_manifest_match = all(matches) if all(x is not None for x in matches) else None

    return {
        "packageKey": vendor_rel,
        "entryIds": entry_ids,
        "entryCount": len(entry_ids),
        "sourceKind": entry.get("sourceKind"),
        "upstreamPath": upstream_rel,
        "vendorPath": vendor_rel,
        "relativePath": harness_rel,
        "harnessPath": relative_posix(harness, source_root),
        "vendorPackagePath": vendor_rel,
        "packageRootExists": root_exists,
        "vendorPackageExists": vendor_package_root.is_dir(),
        "manifest": primary.name if primary else entry.get("manifest"),
        "catalogManifest": entry.get("manifest"),
        "primaryManifestPath": relative_posix(primary, source_root) if primary else None,
        "manifests": manifests,
        "manifestVendorMirrorMatches": vendor_manifest_match,
        "packageName": next((m.get("packageName") for m in manifests if m.get("packageName")), None),
        "packageVersion": next((m.get("packageVersion") for m in manifests if m.get("packageVersion")), None),
        "declaredLicenses": declared,
        "catalogDeclaredLicenses": catalog_declared,
        "declarations": declarations,
        "classifiers": [item for item in declarations if item.get("classifier")],
        "unknownOrUnversionedDeclarations": unknown,
        "resolvedUnversionedDeclarations": [item for item in all_unresolved if item.get("resolvedByOtherDeclaration")],
        "emptyReadmeLicenseSections": empty_declarations,
        "spdxHeaders": scan["spdxHeaders"],
        "readmeDeclarations": scan["readmeDeclarations"],
        "sourceLicenseNotices": scan["sourceNotices"],
        "authorMetadata": authors,
        "licenseFiles": license_files,
        "noticeFiles": notice_files,
        "authorsFiles": author_files,
        "copyrightFiles": copyright_files,
        "allAttributionFiles": scan["files"],
        "copyrightLines": scan["copyrightLines"],
        "copyrightNoticeLineCount": sum(1 for line in scan["copyrightLines"] if line.get("noticeLike")),
        "rootApacheEvidence": {
            "relationship": "root-only-not-package-authority",
            "rootLicensePath": "LICENSE",
            "vendorRootLicensePath": "licenses/HKUDS-CLI-Anything-Apache-2.0.txt",
            "packageRootContainsRootLicense": any(f["path"] == "LICENSE" for f in license_files),
            "readmeReferencesRootLicense": root_link_ambiguity,
        },
        "rootApacheRelation": relation,
        "contradictsRootApache": contradicts,
        "contradictionSemantics": "true/false describe consistency with a single root Apache statement only; null means undetermined. None is a legal conclusion or a grant.",
        "hasInternalDeclarationConflict": internal_conflict,
        "hasDeclarationAmbiguity": bool(substantive_unknown or empty_declarations) or root_link_ambiguity,
        "fullTextSpdxCandidates": full_text_spdx,
        "missingFullTextForSpdx": missing_text,
        "packageLevelLicenseFullTextMissing": package_full_text_missing,
        "licenseFullTextStatus": full_text_status,
        "rootApacheTextDoesNotFillPackageGap": True,
        "catalogLicenseStatus": catalog_statuses[0] if len(catalog_statuses) == 1 else "multiple:" + ",".join(catalog_statuses),
        "catalogEntryLicenseStatuses": {item["id"]: item.get("licenseStatus") for item in entries_by_package[vendor_rel]},
        "catalogLicenseMissingFlags": {item["id"]: item.get("licenseMissing") for item in entries_by_package[vendor_rel]},
        "catalogLicenseEvidence": {item["id"]: item.get("licenseEvidence") or [] for item in entries_by_package[vendor_rel]},
        "catalogLicenseTextPaths": {item["id"]: item.get("licenseTextPaths") or [] for item in entries_by_package[vendor_rel]},
        "catalogReleaseAllowedUnchanged": {item["id"]: item.get("releaseAllowed") for item in entries_by_package[vendor_rel]},
        "declaredLicensesAddedByIndependentScan": sorted(set(declared) - set(catalog_declared)),
        "declaredLicensesMissingFromIndependentScan": sorted(set(catalog_declared) - set(declared)),
        "catalogStatusReplayFromInventory": expected_status,
        "catalogStatusMatchesReplay": expected_status in catalog_statuses,
        "auditReplay": {
            "declaredLicenses": audit_declared,
            "licenseEvidence": audit_license_evidence,
            "licenseTextPaths": audit_texts,
            "matchesCatalogDeclaredLicenses": audit_declared == catalog_declared,
        },
        "requiredEvidenceCodes": codes,
        "suggestedUnblockEvidence": actions,
        "unresolved": [
            "Static evidence cannot establish copyright ownership, authorization by every contributor, or legal sufficiency.",
            "Host application terms, indirect/bundled dependencies, and commercial-service terms are not cleared by this package ledger.",
        ],
        "scan": {
            "scannedTextFileCount": scan["scannedTextFileCount"],
            "skippedFiles": scan["skippedFiles"],
            "symlinksNotFollowed": scan["symlinksNotFollowed"],
            "ignoredPathParts": scan["ignoredPathParts"],
        },
    }


def root_evidence(source_root: Path, vendor_root: Path) -> Dict[str, Any]:
    source_license = source_root / "LICENSE"
    vendor_license = vendor_root / "licenses" / "HKUDS-CLI-Anything-Apache-2.0.txt"
    result: Dict[str, Any] = {
        "scope": "repository-root-only",
        "cannotSubstituteForPackageLevelGrant": True,
        "sourcePath": "LICENSE" if source_license.is_file() else None,
        "sourceSHA256": file_sha256(source_license) if source_license.is_file() else None,
        "vendorPath": "licenses/HKUDS-CLI-Anything-Apache-2.0.txt" if vendor_license.is_file() else None,
        "vendorSHA256": file_sha256(vendor_license) if vendor_license.is_file() else None,
    }
    if source_license.is_file():
        text = source_license.read_text(encoding="utf-8", errors="replace")[:200000]
        result["detectedSpdx"] = detect_spdx(text)
        result["fullTextCandidate"] = bool(re.search(r"Apache License\s+Version\s+2\.0", text, re.I))
    else:
        result["detectedSpdx"] = []
        result["fullTextCandidate"] = False
    if result.get("sourceSHA256") and result.get("vendorSHA256"):
        result["vendorMirrorMatches"] = result["sourceSHA256"] == result["vendorSHA256"]
    return result


def external_entry_row(entry: Dict[str, Any]) -> Dict[str, Any]:
    return {
        "id": entry["id"],
        "scope": "external-not-inspected-by-local-ledger",
        "sourceKind": entry.get("sourceKind"),
        "upstreamPath": entry.get("upstreamPath"),
        "vendorPath": entry.get("vendorPath"),
        "manifest": entry.get("manifest"),
        "declaredLicenses": [],
        "catalogDeclaredLicenses": entry.get("declaredLicenses") or [],
        "declarations": [],
        "licenseFiles": [],
        "noticeFiles": [],
        "authorsFiles": [],
        "copyrightFiles": [],
        "copyrightLines": [],
        "contradictsRootApache": None,
        "rootApacheRelation": "not-applicable-external-source-not-audited",
        "packageLevelLicenseFullTextMissing": None,
        "licenseFullTextStatus": "not-determined-external-source-not-inspected",
        "catalogLicenseStatus": entry.get("licenseStatus"),
        "catalogLicenseMissing": entry.get("licenseMissing"),
        "catalogReleaseAllowedUnchanged": entry.get("releaseAllowed"),
        "catalogSourceURL": entry.get("sourceURL"),
        "catalogSourcePinned": entry.get("sourcePinned"),
        "suggestedUnblockEvidence": [
            "Use the separately collected external provenance report where available; this local pinned-source ledger makes no network request and draws no license conclusion for this entry.",
            "Pin and inspect the actual external source or immutable package artifact, then record its manifest declarations, full license/NOTICE text, copyright holders and dependency notices.",
        ],
    }


def entry_row(package: Dict[str, Any], entry: Dict[str, Any]) -> Dict[str, Any]:
    return {
        "id": entry["id"],
        "packageKey": package["packageKey"],
        "sharedPackageEvidenceEntryIds": package["entryIds"],
        "entryPoint": entry.get("entryPoint"),
        "sourceKind": entry.get("sourceKind"),
        "upstreamPath": package["upstreamPath"],
        "vendorPath": package["vendorPath"],
        "relativePath": package["relativePath"],
        "harnessPath": package["harnessPath"],
        "manifest": package["manifest"],
        "catalogManifest": package["catalogManifest"],
        "primaryManifestPath": package["primaryManifestPath"],
        "manifests": package["manifests"],
        "declaredLicenses": package["declaredLicenses"],
        "catalogDeclaredLicenses": package["catalogDeclaredLicenses"],
        "declarations": package["declarations"],
        "classifiers": package["classifiers"],
        "unknownOrUnversionedDeclarations": package["unknownOrUnversionedDeclarations"],
        "readmeDeclarations": package["readmeDeclarations"],
        "spdxHeaders": package["spdxHeaders"],
        "sourceLicenseNotices": package["sourceLicenseNotices"],
        "authorMetadata": package["authorMetadata"],
        "licenseFiles": package["licenseFiles"],
        "noticeFiles": package["noticeFiles"],
        "authorsFiles": package["authorsFiles"],
        "copyrightFiles": package["copyrightFiles"],
        "allAttributionFiles": package["allAttributionFiles"],
        "copyrightLines": package["copyrightLines"],
        "rootApacheEvidence": package["rootApacheEvidence"],
        "contradictsRootApache": package["contradictsRootApache"],
        "rootApacheRelation": package["rootApacheRelation"],
        "hasInternalDeclarationConflict": package["hasInternalDeclarationConflict"],
        "hasDeclarationAmbiguity": package["hasDeclarationAmbiguity"],
        "missingFullTextForSpdx": package["missingFullTextForSpdx"],
        "packageLevelLicenseFullTextMissing": package["packageLevelLicenseFullTextMissing"],
        "licenseFullTextStatus": package["licenseFullTextStatus"],
        "catalogLicenseEvidence": entry.get("licenseEvidence") or [],
        "catalogLicenseTextPaths": entry.get("licenseTextPaths") or [],
        "catalogLicenseStatus": entry.get("licenseStatus"),
        "catalogLicenseMissing": entry.get("licenseMissing"),
        "catalogReleaseAllowedUnchanged": entry.get("releaseAllowed"),
        "requiredEvidenceCodes": package["requiredEvidenceCodes"],
        "suggestedUnblockEvidence": package["suggestedUnblockEvidence"],
        "unresolved": package["unresolved"],
    }


def count_by(items: Sequence[Dict[str, Any]], key: str) -> Dict[str, int]:
    return dict(sorted(Counter(str(item.get(key)) for item in items).items()))


def build_summary(catalog: Dict[str, Any], local_entries: Sequence[Dict[str, Any]],
                  packages: Sequence[Dict[str, Any]]) -> Dict[str, Any]:
    harness_packages = [p for p in packages if p["sourceKind"] == "vendored-harness"]
    support_packages = [p for p in packages if p["sourceKind"] == "support-tool"]
    status_entries = Counter(e.get("licenseStatus") for e in local_entries)
    status_packages = Counter(p["catalogLicenseStatus"] for p in packages)
    relation_packages = Counter(p["rootApacheRelation"] for p in packages)
    declared_counts: Counter[str] = Counter()
    catalog_declared_counts: Counter[str] = Counter()
    missing_counts: Counter[str] = Counter()
    evidence_counts: Counter[str] = Counter()
    for package in packages:
        for spdx in package["declaredLicenses"]:
            declared_counts[spdx] += 1
        for spdx in package["catalogDeclaredLicenses"]:
            catalog_declared_counts[spdx] += 1
        for spdx in package["missingFullTextForSpdx"]:
            missing_counts[spdx] += 1
        for code in package["requiredEvidenceCodes"]:
            evidence_counts[code] += 1
    return {
        "catalogEntryCount": len(catalog.get("entries") or []),
        "catalogExternalOrNonLocalEntryCount": sum(
            1 for e in catalog.get("entries") or []
            if e.get("sourceKind") not in {"vendored-harness", "support-tool"}
        ),
        "localEntryCount": len(local_entries),
        "packageCount": len(packages),
        "harnessPackageCount": len(harness_packages),
        "supportPackageCount": len(support_packages),
        "multiEntryPackageCount": sum(p["entryCount"] > 1 for p in packages),
        "catalogLicenseStatusEntryCounts": dict(sorted(status_entries.items())),
        "catalogLicenseStatusPackageCounts": dict(sorted(status_packages.items())),
        "rootApacheRelationPackageCounts": dict(sorted(relation_packages.items())),
        "contradictsRootApacheTruePackageCount": sum(p["contradictsRootApache"] is True for p in packages),
        "contradictsRootApacheFalsePackageCount": sum(p["contradictsRootApache"] is False for p in packages),
        "contradictsRootApacheUndeterminedPackageCount": sum(p["contradictsRootApache"] is None for p in packages),
        "internalDeclarationConflictPackageCount": sum(p["hasInternalDeclarationConflict"] for p in packages),
        "declarationAmbiguityPackageCount": sum(p["hasDeclarationAmbiguity"] for p in packages),
        "packageWithAnyRecognizedDeclarationCount": sum(bool(p["declaredLicenses"]) for p in packages),
        "packageWithNoRecognizedDeclarationCount": sum(not p["declaredLicenses"] for p in packages),
        "inventoryDeclaredLicensePackageCounts": dict(sorted(declared_counts.items())),
        "catalogDeclaredLicensePackageCounts": dict(sorted(catalog_declared_counts.items())),
        "packageLevelLicenseFilePresentCount": sum(bool(p["licenseFiles"]) for p in packages),
        "packageLevelFullTextCandidatePresentCount": sum(any(f.get("fullTextCandidate") for f in p["licenseFiles"] + p["copyrightFiles"]) for p in packages),
        "packageLevelLicenseFullTextMissingCount": sum(p["packageLevelLicenseFullTextMissing"] for p in packages),
        "harnessPackageLevelLicenseFullTextMissingCount": sum(p["packageLevelLicenseFullTextMissing"] for p in harness_packages),
        "supportPackageLevelLicenseFullTextMissingCount": sum(p["packageLevelLicenseFullTextMissing"] for p in support_packages),
        "missingFullTextForDeclaredLicensePackageCounts": dict(sorted(missing_counts.items())),
        "noticeFilePackageCount": sum(bool(p["noticeFiles"]) for p in packages),
        "authorsFilePackageCount": sum(bool(p["authorsFiles"]) for p in packages),
        "copyrightFilePackageCount": sum(bool(p["copyrightFiles"]) for p in packages),
        "copyrightLinePackageCount": sum(bool(p["copyrightLines"]) for p in packages),
        "noticeLikeCopyrightLinePackageCount": sum(p["copyrightNoticeLineCount"] > 0 for p in packages),
        "readmeDeclarationPackageCount": sum(bool(p["readmeDeclarations"]) for p in packages),
        "spdxHeaderPackageCount": sum(bool(p["spdxHeaders"]) for p in packages),
        "unknownOrUnversionedDeclarationPackageCount": sum(bool(p["unknownOrUnversionedDeclarations"]) for p in packages),
        "catalogStatusReplayMismatchPackageCount": sum(not p["catalogStatusMatchesReplay"] for p in packages),
        "auditDeclaredLicenseMismatchPackageCount": sum(not p["auditReplay"]["matchesCatalogDeclaredLicenses"] for p in packages),
        "manifestVendorMirrorMismatchPackageCount": sum(p["manifestVendorMirrorMatches"] is False for p in packages),
        "packagesWithSkippedScanFiles": sum(bool(p["scan"]["skippedFiles"]) for p in packages),
        "requiredEvidencePackageCounts": dict(sorted(evidence_counts.items())),
        "keyPackageIds": {
            "internalDeclarationConflicts": [p["packageKey"] for p in packages if p["hasInternalDeclarationConflict"]],
            "agplOrGplOrLgplDeclared": [p["packageKey"] for p in packages if {"AGPL-3.0", "GPL-3.0", "LGPL-3.0"} & set(p["declaredLicenses"])],
            "readmeReferencesRootLicense": [p["packageKey"] for p in packages if p["rootApacheEvidence"]["readmeReferencesRootLicense"]],
            "emptyReadmeLicenseSections": [p["packageKey"] for p in packages if p["emptyReadmeLicenseSections"]],
            "noticeOrAttributionFiles": [p["packageKey"] for p in packages if p["noticeFiles"]],
            "noticeLikeCopyrightLines": [p["packageKey"] for p in packages if p["copyrightNoticeLineCount"] > 0],
            "noRecognizedPackageDeclaration": [p["packageKey"] for p in packages if not p["declaredLicenses"]],
        },
        "note": "Counts are evidence/coverage counts, not legal clearance. packageLevelLicenseFullTextMissingCount includes cli-hub; the catalog's 69-package metric covers only vendored harnesses and excludes cli-hub.",
    }


def run(args: argparse.Namespace) -> int:
    catalog_path = Path(args.catalog)
    vendor_root = Path(args.vendor)
    source_root = Path(args.source)
    output_path = Path(args.output)
    catalog = read_json(catalog_path)
    actual_commit = audit_lib.utc_commit(source_root)
    if actual_commit != PINNED_COMMIT:
        raise SystemExit(
            f"Refusing to inventory unexpected source commit: expected {PINNED_COMMIT}, got {actual_commit}"
        )
    catalog_entries = catalog.get("entries") or []
    local_entries = [
        entry for entry in catalog_entries
        if entry.get("sourceKind") in {"vendored-harness", "support-tool"}
        and entry.get("sourceCommit") == PINNED_COMMIT
        and entry.get("vendorPath") and entry.get("upstreamPath")
    ]
    ids = [entry["id"] for entry in local_entries]
    if len(ids) != len(set(ids)):
        raise SystemExit("Duplicate local entry IDs in catalog")
    local_id_set = set(ids)
    external_entries = [entry for entry in catalog_entries if entry.get("id") not in local_id_set]
    unexpected_local = [
        entry.get("id") for entry in catalog_entries
        if entry.get("sourceKind") in {"vendored-harness", "support-tool"}
        and entry not in local_entries
    ]
    if unexpected_local:
        raise SystemExit(f"Local entry failed pinned/path selection: {unexpected_local}")
    grouped: Dict[str, List[Dict[str, Any]]] = defaultdict(list)
    for entry in local_entries:
        grouped[entry["vendorPath"]].append(entry)

    packages = [build_package(group[0], grouped, source_root, vendor_root) for group in grouped.values()]
    packages.sort(key=lambda p: p["packageKey"].lower())
    by_key = {p["packageKey"]: p for p in packages}
    entry_rows = [entry_row(by_key[entry["vendorPath"]], entry) for entry in sorted(local_entries, key=lambda e: e["id"])]
    external_rows = [external_entry_row(entry) for entry in sorted(external_entries, key=lambda e: e["id"])]
    summary = build_summary(catalog, local_entries, packages)
    summary["externalEntryCount"] = len(external_rows)
    summary["catalogIdCoverageCount"] = len(entry_rows) + len(external_rows)
    summary["catalogIdCoverageComplete"] = summary["catalogIdCoverageCount"] == len(catalog_entries) == len({e["id"] for e in catalog_entries})
    summary["externalLicenseStatusEntryCounts"] = dict(sorted(Counter(e.get("licenseStatus") for e in external_entries).items()))
    summary["externalCommercialExcludedUnchangedCount"] = sum(bool(e.get("distributionExcluded")) for e in external_entries)
    if not summary["catalogIdCoverageComplete"]:
        raise SystemExit("Catalog ID coverage is incomplete or contains duplicate IDs")
    report = {
        "schemaVersion": SCHEMA_VERSION,
        "kind": "local-package-license-copyright-notice-evidence-ledger",
        "deterministic": {
            "generatedAtOmitted": True,
            "sorting": "packageKey and entry id",
            "absolutePathsOmitted": True,
        },
        "upstream": {
            "repository": audit_lib.UPSTREAM_URL,
            "expectedCommit": PINNED_COMMIT,
            "actualCommit": actual_commit,
            "commitVerified": True,
            "sourceScope": "69 in-repo harness directories plus cli-hub support package; external registry entries are not fetched or judged here",
        },
        "input": {
            "catalogSHA256": file_sha256(catalog_path),
            "catalogSchemaVersion": catalog.get("schemaVersion"),
            "catalogUpstreamCommit": (catalog.get("upstream") or {}).get("commit"),
            "catalogSummaryLicenseStatusCounts": (catalog.get("summary") or {}).get("licenseStatusCounts"),
        },
        "methodology": {
            "execution": "read-only source inspection; ast.parse via audit.py setup_metadata/pyproject_metadata/package_json_metadata; no setup.py or package code executed",
            "network": "none",
            "catalogMutation": "none; catalog licenseStatus, licenseMissing and releaseAllowed are only compared as input",
            "rootApache": "Root LICENSE is repository-level evidence only and is never counted as a package-specific license file or grant.",
            "contradiction": "A non-Apache candidate is marked inconsistent with a single root Apache statement. Absence of a declaration is undetermined, not contradiction and not clearance. This is not a legal conclusion.",
            "fullText": "Full-text candidates require recognizable license text markers. A bare NOTICE, link, classifier, README label or root Apache file is not entry-level full text.",
            "copyright": "All matching copyright/SPDX-FileCopyrightText lines in scanned text are listed; noticeLike distinguishes common notices from generic mentions, but neither completeness nor ownership is adjudicated.",
            "ignoredPaths": sorted(audit_lib.IGNORE_NAMES),
            "sizeLimitBytes": MAX_TEXT_BYTES,
        },
        "rootLicense": root_evidence(source_root, vendor_root),
        "summary": summary,
        "entries": entry_rows,
        "externalEntries": external_rows,
        "packages": packages,
    }
    json_dump(output_path, report)
    summary_path = output_path.with_suffix(".summary.json")
    json_dump(summary_path, {
        "schemaVersion": SCHEMA_VERSION,
        "kind": "local-license-inventory-summary",
        "commit": PINNED_COMMIT,
        "catalogSHA256": report["input"]["catalogSHA256"],
        "rootLicenseSHA256": report["rootLicense"].get("sourceSHA256"),
        "summary": summary,
    })
    print(json.dumps(summary, ensure_ascii=False, indent=2))
    print(f"Wrote {output_path}")
    print(f"Wrote {summary_path}")
    return 0


def main(argv: Optional[Sequence[str]] = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--catalog", default="Vendor/CLI-Anything/catalog.json")
    parser.add_argument("--vendor", default="Vendor/CLI-Anything")
    parser.add_argument("--source", default="build/cli-anything-audit")
    parser.add_argument("--output", default="build/verification/local-license-inventory.json")
    args = parser.parse_args(argv)
    return run(args)


if __name__ == "__main__":
    raise SystemExit(main())
