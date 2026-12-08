#!/usr/bin/env python3
"""Link the Sassy Dog catalog and verify discovery in Codex or Oh My Pi."""

import argparse
import json
from pathlib import Path
import queue
import shutil
import subprocess
import sys
import threading


def sync(catalog, destination, dry_run):
    conflicts = []
    pending = []
    for skill in catalog:
        link = destination / skill.name
        if link.is_symlink() and link.resolve() == skill:
            print(f"current {link}")
        elif link.exists() or link.is_symlink():
            conflicts.append(link)
        else:
            pending.append((skill, link))
    if conflicts:
        for link in conflicts:
            print(f"conflict {link}", file=sys.stderr)
        return 1
    if pending and not dry_run:
        destination.mkdir(parents=True, exist_ok=True)
    for skill, link in pending:
        if not dry_run:
            link.symlink_to(skill, target_is_directory=True)
        print(f"{'would link' if dry_run else 'linked'} {link} -> {skill}")
    return 0


def request(process, replies, request_id, method, params):
    message = {"id": request_id, "method": method, "params": params}
    process.stdin.write(json.dumps(message) + "\n")
    process.stdin.flush()
    while True:
        line = replies.get(timeout=30)
        if line is None:
            raise RuntimeError("Codex app-server exited before responding")
        reply = json.loads(line)
        if reply.get("id") == request_id:
            if "error" in reply:
                raise RuntimeError(reply["error"]["message"])
            return reply["result"]


def discover(codex, cwd):
    replies = queue.Queue()
    with subprocess.Popen(
        [codex, "app-server", "--listen", "stdio://"],
        stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True,
    ) as process:
        def read_replies():
            for line in process.stdout:
                replies.put(line)
            replies.put(None)

        threading.Thread(target=read_replies, daemon=True).start()
        try:
            request(process, replies, 1, "initialize", {
                "clientInfo": {"name": "codex-skill-catalog", "version": "1"},
            })
            process.stdin.write('{"method":"initialized"}\n')
            return request(process, replies, 2, "skills/list", {
                "cwds": [str(cwd)], "forceReload": True,
            })["data"][0]
        finally:
            if process.poll() is None:
                process.kill()


def discover_omp(omp, cwd):
    result = subprocess.run(
        [omp, "skill", "list", "--json"], cwd=cwd, capture_output=True,
        text=True, timeout=30,
    )
    if result.returncode:
        raise RuntimeError(result.stderr.strip() or f"OMP exited {result.returncode}")
    return json.loads(result.stdout)


def verify(catalog, cwd, harness):
    label = {"codex": "Codex", "omp": "OMP"}[harness]
    executable = shutil.which(harness)
    if executable is None:
        print(f"SKIP {label} discovery ({harness} is absent from PATH)")
        return 0
    if harness == "codex":
        entry = discover(executable, cwd)
        enabled = {
            (skill["name"].removeprefix("sassy-dog:"), Path(skill["path"]).resolve())
            for skill in entry["skills"] if skill["enabled"]
        }
        diagnostics = entry["errors"]
    else:
        entry = discover_omp(executable, cwd)
        enabled = {
            (skill["name"], Path(skill["filePath"]).resolve())
            for skill in entry["skills"] if not skill["hide"]
        }
        diagnostics = entry["warnings"]
    missing = [
        skill.name for skill in catalog
        if (skill.name, skill / "SKILL.md") not in enabled
    ]
    if missing:
        for diagnostic in diagnostics:
            print(diagnostic, file=sys.stderr)
        print(f"FAIL {label} discovery: " + ", ".join(missing), file=sys.stderr)
        if harness == "omp":
            for name, path in sorted(enabled):
                if name in missing:
                    print(f"OMP selected {name} from {path}", file=sys.stderr)
        return 1
    print(f"PASS {label} discovered all {len(catalog)} catalog skills from {cwd}")
    return 0


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    subcommands = parser.add_subparsers(dest="command", required=True)
    link = subcommands.add_parser("link")
    link.add_argument("--destination", type=Path, default=Path.home() / ".agents/skills")
    link.add_argument("--dry-run", action="store_true")
    check = subcommands.add_parser("verify")
    check.add_argument("--cwd", type=Path, default=Path.cwd())
    check.add_argument("--harness", choices=("codex", "omp"), default="codex")
    args = parser.parse_args()
    source = Path(__file__).resolve().parents[1] / "skills"
    catalog = sorted(path.parent for path in source.glob("*/SKILL.md") if path.is_file())
    if not catalog:
        parser.error(f"no skills found in {source}")
    try:
        if args.command == "link":
            return sync(catalog, args.destination.expanduser(), args.dry_run)
        return verify(catalog, args.cwd.resolve(strict=True), args.harness)
    except queue.Empty:
        print("FAIL Codex app-server timed out", file=sys.stderr)
    except subprocess.TimeoutExpired:
        print("FAIL OMP skill list timed out", file=sys.stderr)
    except (OSError, RuntimeError, ValueError, KeyError, IndexError) as exc:
        print(f"FAIL {exc}", file=sys.stderr)
    return 1


if __name__ == "__main__":
    sys.exit(main())
