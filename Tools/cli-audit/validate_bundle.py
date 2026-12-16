#!/usr/bin/env python3
"""Xcode build-time gate for sources actually staged in Resources/CLIAnything.

This validates the inclusion whitelist, not the full AC-7 release gate.
Blocked external/conflicting entries may remain in the full audit catalog but
must not appear as staged harness directories.
"""

from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

PINNED_COMMIT = "34f519533bc175d2fe287ab8316b0dd99bb9cc43"


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--resources", required=True)
    args = parser.parse_args()
    root = Path(args.resources).resolve()
    errors = []
    try:
        catalog = json.loads((root / "catalog.json").read_text(encoding="utf-8"))
        manifest = json.loads((root / "resource-manifest.json").read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as exc:
        print(f"error: Task 8 cannot read bundled CLI manifest: {exc}", file=sys.stderr)
        return 1

    entries = {entry["id"]: entry for entry in catalog.get("entries", [])}
    included_ids = manifest.get("includedEntryIds", [])
    expected_dirs = set()
    if catalog.get("upstream", {}).get("commit") != PINNED_COMMIT:
        errors.append("catalog upstream commit mismatch")
    if not (root / "HKUDS-CLI-Anything-Apache-2.0.txt").is_file():
        errors.append("root Apache-2.0 license text missing")

    for entry_id in included_ids:
        entry = entries.get(entry_id)
        if not entry:
            errors.append(f"included ID absent from catalog: {entry_id}")
            continue
        if entry.get("distributionExcluded") or entry.get("distributionExclusionReason"):
            errors.append(f"{entry_id}: commercially/legally excluded CLI cannot be staged")
        if not entry.get("sourceInclusionAllowed"):
            errors.append(f"{entry_id}: inclusion not allowed")
        if entry.get("sourceCommit") != PINNED_COMMIT or not entry.get("sourcePinned"):
            errors.append(f"{entry_id}: source is not pinned to {PINNED_COMMIT}")
        if not entry.get("sourceURL"):
            errors.append(f"{entry_id}: source URL unknown")
        if not entry.get("packageVersion") and not entry.get("version"):
            errors.append(f"{entry_id}: version missing")
        if not entry.get("entryPoint"):
            errors.append(f"{entry_id}: executable entry missing")
        if not entry.get("manifest"):
            errors.append(f"{entry_id}: package manifest missing")
        if not entry.get("hostApp"):
            errors.append(f"{entry_id}: host app missing")
        if entry.get("licenseMissing") or entry.get("licenseStatus") in {"unknown", "conflict", "unknown-external-not-audited"}:
            errors.append(f"{entry_id}: license not cleared ({entry.get('licenseStatus')})")
        relative = entry.get("appBundlePath")
        if not relative:
            errors.append(f"{entry_id}: appBundlePath missing")
            continue
        package_dir = root / Path(relative).relative_to("CLIAnything")
        if not package_dir.is_dir():
            errors.append(f"{entry_id}: staged source missing at {relative}")
        else:
            expected_dirs.add(package_dir.name)

    harness_root = root / "harnesses"
    actual_dirs = {p.name for p in harness_root.iterdir() if p.is_dir()} if harness_root.is_dir() else set()
    if actual_dirs != expected_dirs:
        errors.append(f"staged directory mismatch: extra={sorted(actual_dirs-expected_dirs)} missing={sorted(expected_dirs-actual_dirs)}")
    if len(included_ids) != manifest.get("includedPackageCount"):
        # Multiple entry-point rows may share a package in the future; today
        # inclusion IDs and package count are expected to be independently honest.
        unique_paths = {entries[x].get("appBundlePath") for x in included_ids if x in entries}
        if len(unique_paths) != manifest.get("includedPackageCount"):
            errors.append("includedPackageCount does not match unique bundle paths")

    if errors:
        for error in errors:
            print(f"error: {error}", file=sys.stderr)
        print(f"Task 8 bundle validation failed with {len(errors)} error(s).", file=sys.stderr)
        return 1

    print(f"Task 8 bundle manifest OK: {len(actual_dirs)} pinned packages match the provisional development-resource allowlist; this is not legal/source-release clearance and the full release gate remains blocked.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
