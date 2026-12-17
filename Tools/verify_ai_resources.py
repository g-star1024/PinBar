#!/usr/bin/env python3
"""Verify AI resources in a built PinBar.app or the source tree.

Usage:
  python3 Tools/verify_ai_resources.py path/to/PinBar.app
  python3 Tools/verify_ai_resources.py --source
"""
from pathlib import Path
import plistlib
import sys


def fail(message: str) -> None:
    raise SystemExit(f"AI resource verification failed: {message}")


def verify(root: Path, source: bool) -> dict:
    if source:
        skills_root = root / "Resources" / "BundledSkills"
        extraction = root / "Resources" / "BrowserAIExtraction.js"
        cli_root = root / "Resources" / "CLIAnything"
        cli_strings = list((root / "Resources").glob("*.lproj/CLI.strings"))
    else:
        resources = root / "Contents" / "Resources"
        skills_root = resources / "BundledSkills"
        extraction = resources / "BrowserAIExtraction.js"
        cli_root = resources / "CLIAnything"
        cli_strings = list(resources.glob("*.lproj/CLI.strings"))

    skills = sorted(path for path in skills_root.iterdir()
                    if path.is_dir() and (path / "SKILL.md").is_file()) if skills_root.is_dir() else []
    if len(skills) < 50:
        fail(f"expected at least 50 skills, found {len(skills)}")
    if not extraction.is_file():
        fail("BrowserAIExtraction.js is missing")
    if cli_root.exists():
        fail("retired CLIAnything resources are still present")
    if cli_strings:
        fail("retired CLI.strings are still present")

    experimental = 0
    for skill in skills:
        text = (skill / "SKILL.md").read_text(encoding="utf-8")
        if not text.startswith("---\n") or text.count("---") < 2:
            fail(f"invalid frontmatter: {skill.name}")
        frontmatter = text.split("---", 2)[1]
        fields = {}
        for line in frontmatter.splitlines():
            if ":" in line and not line.startswith((" ", "\t")):
                key, value = line.split(":", 1)
                fields[key.strip()] = value.strip()
        if not fields.get("name") or not fields.get("description"):
            fail(f"missing name/description: {skill.name}")
        experimental += fields.get("maturity") == "experimental"

    info = root / "Contents" / "Info.plist"
    version = None
    build = None
    if info.is_file():
        with info.open("rb") as handle:
            plist = plistlib.load(handle)
        version = plist.get("CFBundleShortVersionString")
        build = plist.get("CFBundleVersion")
    return {"skills": len(skills), "experimental": experimental,
            "extraction": True, "cli_resources_absent": True,
            "version": version, "build": build}


def main() -> None:
    if len(sys.argv) != 2:
        fail("expected --source or path/to/PinBar.app")
    source = sys.argv[1] == "--source"
    root = Path.cwd() if source else Path(sys.argv[1]).resolve()
    if not source and not root.is_dir():
        fail(f"app not found: {root}")
    result = verify(root, source)
    print("AI resource verification passed: " +
          ", ".join(f"{key}={value}" for key, value in result.items()))


if __name__ == "__main__":
    main()
