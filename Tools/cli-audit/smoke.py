#!/usr/bin/env python3
"""Run bounded, non-interactive --help probes for vendored harnesses.

This is deliberately not an installer and not a runtime manager. Every probe
gets a scrubbed environment, temporary HOME, a new process group and a timeout.
Only observed exit code 0 plus help-like output is recorded as passed-help.
"""

from __future__ import annotations

import argparse
import json
import os
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple

from audit import PINNED_COMMIT, render_swift, sha256, source_hashes, json_dump


def terminate_group(process: subprocess.Popen, timed_out: bool) -> None:
    if process.poll() is not None:
        return
    try:
        os.killpg(process.pid, signal.SIGTERM)
    except ProcessLookupError:
        return
    try:
        process.wait(timeout=1)
    except subprocess.TimeoutExpired:
        try:
            os.killpg(process.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        try:
            process.wait(timeout=1)
        except subprocess.TimeoutExpired:
            pass


def run_probe(command: List[str], cwd: Path, home: Path, timeout: float, pythonpath: str = "") -> Dict[str, Any]:
    env = {
        "PATH": str(Path(command[0]).parent) + ":/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin",
        "HOME": str(home),
        "TMPDIR": str(home / "tmp"),
        "PYTHONPATH": pythonpath,
        "PYTHONDONTWRITEBYTECODE": "1",
        "PYTHONNOUSERSITE": "1",
        "CLI_HUB_NO_ANALYTICS": "1",
        "CLI_HUB_ANALYTICS_PROVIDER": "disabled",
        "DO_NOT_TRACK": "1",
        "NO_COLOR": "1",
        "HTTP_PROXY": "http://127.0.0.1:9",
        "HTTPS_PROXY": "http://127.0.0.1:9",
        "ALL_PROXY": "http://127.0.0.1:9",
        "http_proxy": "http://127.0.0.1:9",
        "https_proxy": "http://127.0.0.1:9",
        "all_proxy": "http://127.0.0.1:9",
    }
    (home / "tmp").mkdir(parents=True, exist_ok=True)
    started = time.monotonic()
    timed_out = False
    process = subprocess.Popen(
        command,
        cwd=str(cwd),
        env=env,
        stdin=subprocess.DEVNULL,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        start_new_session=True,
    )
    try:
        stdout, stderr = process.communicate(timeout=timeout)
    except subprocess.TimeoutExpired:
        timed_out = True
        terminate_group(process, True)
        stdout, stderr = process.communicate(timeout=2)
    duration = round(time.monotonic() - started, 3)
    return {
        "command": command,
        "exitCode": process.returncode,
        "timedOut": timed_out,
        "durationSeconds": duration,
        "stdout": (stdout or "")[-12000:],
        "stderr": (stderr or "")[-12000:],
    }


def missing_module(output: str) -> Optional[str]:
    match = re.search(r"ModuleNotFoundError: No module named ['\"]([^'\"]+)", output)
    if match:
        return match.group(1)
    match = re.search(r"Cannot find module ['\"]([^'\"]+)", output)
    return match.group(1) if match else None


def classify(result: Dict[str, Any]) -> Tuple[str, str]:
    output = result["stdout"] + "\n" + result["stderr"]
    if result["timedOut"]:
        return "blocked-timeout", f"--help exceeded {result['durationSeconds']}s; process group terminated."
    if result["exitCode"] == 0 and re.search(r"(?i)usage:|options:|commands:|--help", output):
        return "passed-help", "Observed --help exit 0 and help-like output; host operations were not exercised."
    module = missing_module(output)
    if module:
        return "blocked-dependency-missing", f"Missing Python/Node module: {module}."
    custom_missing = re.search(r"([A-Za-z0-9_.-]+) library not found|command not found:\s*([^\s]+)|([A-Za-z0-9_.-]+) is required", output, re.I)
    if custom_missing:
        dependency = next(x for x in custom_missing.groups() if x)
        return "blocked-dependency-missing", f"Entry reports missing dependency/runtime: {dependency}."
    if "can't open file" in output.lower() or "no such file or directory" in output.lower():
        return "blocked-entry-target", "Entry target or interpreter file was not found."
    if re.search(r"(?i)requires python|python_version|unsupported python|syntaxerror", output):
        return "blocked-runtime-incompatible", "Interpreter/runtime incompatibility or import syntax error."
    if result["exitCode"] == 0:
        return "failed-help-verification", "Exit 0 but no usage/options/commands evidence; not counted as smoke pass."
    return "failed-help", f"--help exited {result['exitCode']}; inspect sanitized log."


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--vendor", default="Vendor/CLI-Anything")
    parser.add_argument("--python", default="build/cli-audit-venv/bin/python")
    parser.add_argument("--output", default="build/verification/task8-smoke.json")
    parser.add_argument("--log-dir", default="build/verification/cli-help")
    parser.add_argument("--timeout", type=float, default=8.0)
    parser.add_argument("--limit", type=int, default=0, help="0 means all vendored entries")
    args = parser.parse_args()

    vendor = Path(args.vendor).resolve()
    catalog_path = vendor / "catalog.json"
    catalog = json.loads(catalog_path.read_text(encoding="utf-8"))
    entries = catalog["entries"]
    python = Path(args.python).absolute()
    node = shutil.which("node")
    log_dir = Path(args.log_dir).resolve()
    log_dir.mkdir(parents=True, exist_ok=True)
    output_path = Path(args.output).resolve()
    home = Path("build/cli-audit-home").resolve()
    home.mkdir(parents=True, exist_ok=True)
    report: Dict[str, Any] = {
        "commit": PINNED_COMMIT,
        "method": "isolated python import wrapper or node entry; scrubbed env; temp HOME; process group; no package installation",
        "python": str(python),
        "pythonVersion": subprocess.check_output([str(python), "--version"], text=True, stderr=subprocess.STDOUT).strip(),
        "results": [],
    }

    attempted = 0
    for entry in entries:
        if entry["sourceKind"] not in {"vendored-harness", "support-tool"}:
            continue
        if args.limit and attempted >= args.limit:
            break
        attempted += 1
        rel = entry.get("vendorPath")
        assert rel
        tool_dir = vendor / rel
        harness = tool_dir / "agent-harness" if entry["sourceKind"] == "vendored-harness" else tool_dir
        target = entry.get("entryTarget")
        command: List[str]
        env_pythonpath = str(harness)
        if entry["language"] == "Python" and target and ":" in target:
            module, callable_name = target.split(":", 1)
            wrapper = (
                "import importlib,sys;"
                f"m=importlib.import_module({module!r});"
                f"c=m;"
                f"parts={callable_name!r}.split('.');"
                "\nfor p in parts: c=getattr(c,p)\n"
                f"sys.argv[0]={entry.get('entryPoint')!r};"
                "sys.argv=['' if not sys.argv[0] else sys.argv[0], '--help'];"
                "c()"
            )
            command = [str(python), "-c", wrapper]
        elif entry["language"] == "JavaScript/Node.js":
            entry_file = entry.get("entryTarget")
            if not entry_file:
                entry_file = "src/cli.js"
            command = [node or "node", str(harness / entry_file), "--help"]
            env_pythonpath = ""
        else:
            entry["executableStatus"] = "blocked-no-safe-launch-adapter"
            entry["executableReason"] = "No Python import target or Node entry available for static help probe."
            continue

        try:
            result = run_probe(command, harness if harness.exists() else tool_dir, home, args.timeout, env_pythonpath)
        except OSError as exc:
            result = {"command": command, "exitCode": 127, "timedOut": False, "durationSeconds": 0, "stdout": "", "stderr": f"launch failed: {exc}"}
        status, reason = classify(result)
        safe_id = re.sub(r"[^A-Za-z0-9_.-]+", "_", entry["id"])
        log_path = log_dir / f"{safe_id}.log"
        log_path.write_text(
            f"id: {entry['id']}\nstatus: {status}\nreason: {reason}\nexit: {result['exitCode']}\ntimedOut: {result['timedOut']}\n\n"
            f"$ {' '.join(command[:2])} ... --help\n\n--- stdout ---\n{result['stdout']}\n--- stderr ---\n{result['stderr']}\n",
            encoding="utf-8",
        )
        entry["executableStatus"] = status
        entry["executableReason"] = reason
        entry["smokeCommand"] = "bounded isolated --help import wrapper; see build/verification/task8-smoke.json"
        entry["smokeExitCode"] = result["exitCode"]
        entry["smokeVersion"] = None
        # Recompute release blockers with the same rule as audit.py.
        blockers = set(entry.get("releaseBlockers") or [])
        blockers.discard("version-help-smoke-not-passed")
        if status != "passed-help":
            blockers.add("version-help-smoke-not-passed")
        entry["releaseBlockers"] = sorted(blockers)
        entry["releaseAllowed"] = not blockers
        report["results"].append({
            "id": entry["id"],
            "status": status,
            "reason": reason,
            "exitCode": result["exitCode"],
            "timedOut": result["timedOut"],
            "durationSeconds": result["durationSeconds"],
            "log": str(log_path),
            "stdoutTail": result["stdout"][-2000:],
            "stderrTail": result["stderr"][-2000:],
        })
        print(f"{status:32} {entry['id']}")

    counts: Dict[str, int] = {}
    for item in report["results"]:
        counts[item["status"]] = counts.get(item["status"], 0) + 1
    report["summary"] = {"attempted": len(report["results"]), "statusCounts": counts}
    json_dump(output_path, report)

    summary = catalog["summary"]
    summary["smokePassedCount"] = sum(e["executableStatus"] == "passed-help" for e in entries)
    summary["executableBlockedOrNotRunCount"] = sum(e["executableStatus"] != "passed-help" for e in entries)
    summary["releaseAllowedCount"] = sum(e["releaseAllowed"] for e in entries)
    summary["smokeStatusCounts"] = counts
    catalog["summary"] = summary
    json_dump(catalog_path, catalog)
    resources_catalog = Path("Resources/CLIAnything/catalog.json")
    if resources_catalog.parent.exists():
        json_dump(resources_catalog, catalog)
    json_dump(vendor / "summary.json", summary)
    swift_path = Path("Sources/CLI/CLIAnythingCatalog.swift")
    swift_path.write_text(render_swift(catalog), encoding="utf-8")
    hashes = source_hashes(vendor)
    (vendor / "vendor-files.sha256").write_text("".join(f"{row['sha256']}  {row['path']}\n" for row in hashes), encoding="utf-8")
    print(json.dumps(report["summary"], ensure_ascii=False, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
