#!/usr/bin/env python3
"""Link, export, and verify the shared Sassy Dog skill catalog."""

import argparse
import io
import json
from pathlib import Path
import queue
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile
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


HARNESSES = {
    "codex": "Codex", "omp": "OMP", "copilot": "Copilot CLI",
    "opencode": "OpenCode", "gemini": "Gemini CLI", "claude": "Claude Code",
}


def run_cli(command, cwd, timeout=30, decode=True):
    # Some CLI builds exit before flushing large listings to a stdout pipe.
    with tempfile.TemporaryFile() as output:
        result = subprocess.run(
            command, cwd=cwd, stdout=output, stderr=subprocess.PIPE, timeout=timeout,
        )
        if result.returncode:
            detail = result.stderr.decode(errors="replace").strip()
            raise RuntimeError(f"{Path(command[0]).name}: {detail or result.returncode}")
        output.seek(0)
        data = output.read()
    return data.decode() if decode else data


def read_catalog(harness, executable, cwd, source):
    if harness == "codex":
        entry = discover(executable, cwd)
        rows = [(skill["name"].removeprefix("sassy-dog:"), skill["path"])
                for skill in entry["skills"] if skill["enabled"]]
        return rows, entry["errors"]
    if harness == "omp":
        entry = json.loads(run_cli([executable, "skill", "list", "--json"], cwd))
        rows = [(skill["name"], skill["filePath"])
                for skill in entry["skills"] if not skill["hide"]]
        return rows, entry.get("warnings", [])
    if harness == "copilot":
        entry = json.loads(run_cli([executable, "skill", "list", "--json"], cwd))
        rows = []
        for skill in entry:
            if skill["enabled"]:
                path = Path(skill["path"])
                rows.append((skill["name"], path if path.is_file() else path / "SKILL.md"))
        return rows, []
    if harness == "opencode":
        entry = json.loads(run_cli([executable, "debug", "skill"], cwd))
        return [(skill["name"], skill["location"]) for skill in entry], []
    if harness == "gemini":
        output = run_cli([executable, "skills", "list"], cwd)
        headings = list(re.finditer(r"^([\w-]+) \[([A-Za-z]+)\]\s*$", output, re.MULTILINE))
        rows = []
        for index, heading in enumerate(headings):
            end = headings[index + 1].start() if index + 1 < len(headings) else len(output)
            location = re.search(r"^ +Location: +(.+)$", output[heading.end():end], re.MULTILINE)
            if heading[2] == "Enabled" and location:
                rows.append((heading[1], location[1].strip()))
        return rows, []
    report = json.loads(run_cli([executable, "plugin", "validate", "--json", str(source)], cwd))
    return [(name.removeprefix("sassy-dog:"), source / "skills" /
             name.removeprefix("sassy-dog:") / "SKILL.md")
            for name in report["provides"]["skills"] if name.startswith("sassy-dog:")], []


def verify(catalog, cwd, harness, source):
    label = HARNESSES[harness]
    executable = shutil.which(harness)
    if executable is None:
        print(f"SKIP {label} discovery ({harness} is absent from PATH)")
        return 0
    try:
        rows, diagnostics = read_catalog(harness, executable, cwd, source)
        enabled = {(name, Path(path).resolve()) for name, path in rows}
    except (queue.Empty, subprocess.TimeoutExpired):
        print(f"FAIL {label} discovery timed out", file=sys.stderr)
        return 1
    except (OSError, RuntimeError, ValueError, KeyError, IndexError, TypeError) as exc:
        print(f"FAIL {label} discovery: {exc}", file=sys.stderr)
        return 1
    missing = [skill.name for skill in catalog if (skill.name, skill / "SKILL.md") not in enabled]
    if missing:
        for diagnostic in diagnostics:
            print(diagnostic, file=sys.stderr)
        print(f"FAIL {label} discovery: " + ", ".join(missing), file=sys.stderr)
        for name, path in sorted(enabled):
            if name in missing:
                print(f"{label} selected {name} from {path}", file=sys.stderr)
        return 1
    if harness == "claude":
        print(f"PASS Claude Code validated all {len(catalog)} catalog skills in {source}")
    else:
        print(f"PASS {label} discovered all {len(catalog)} catalog skills from {cwd}")
    return 0


def export_catalog(source, revision, destination):
    if destination.exists() or destination.is_symlink():
        raise RuntimeError(f"export destination already exists: {destination}")
    commit = run_cli(["git", "rev-parse", "--verify", "--end-of-options",
                      f"{revision}^{{commit}}"], source).strip()
    payload = run_cli(
        ["git", "archive", "--format=tar", commit, "--",
         "skills", "agents", "scripts/align-labels.sh", "LICENSE"],
        source, decode=False,
    )
    with tempfile.TemporaryDirectory(dir=destination.parent) as temporary:
        export = Path(temporary) / "catalog"
        export.mkdir()
        with tarfile.open(fileobj=io.BytesIO(payload)) as archive:
            for member in archive:
                relative = Path(member.name)
                if relative.is_absolute() or ".." in relative.parts:
                    raise RuntimeError(f"unsafe archive path: {member.name}")
                target = export / relative
                if member.isdir():
                    target.mkdir(parents=True, exist_ok=True)
                elif member.isfile():
                    target.parent.mkdir(parents=True, exist_ok=True)
                    with archive.extractfile(member) as asset, target.open("xb") as output:
                        shutil.copyfileobj(asset, output)
                    target.chmod(member.mode & 0o777)
                else:
                    raise RuntimeError(f"unsupported archive entry: {member.name}")
        (export / "source-revision.txt").write_text(f"{commit}\n", encoding="ascii")
        # mkdir reserves the output name before publishing the staged content.
        destination.mkdir()
        export.rename(destination)
    print(f"Exported {commit} to {destination}")
    return 0


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    subcommands = parser.add_subparsers(dest="command", required=True)
    link = subcommands.add_parser("link")
    link.add_argument("--destination", type=Path, default=Path.home() / ".agents/skills")
    link.add_argument("--dry-run", action="store_true")
    check = subcommands.add_parser("verify")
    check.add_argument("--cwd", type=Path, default=Path.cwd())
    check.add_argument("--harness", choices=(*HARNESSES, "all"), default="codex")
    export = subcommands.add_parser("export")
    export.add_argument("--revision", required=True)
    export.add_argument("--destination", type=Path, required=True)
    args = parser.parse_args()
    source = Path(__file__).resolve().parents[1]
    catalog = sorted(path.parent for path in (source / "skills").glob("*/SKILL.md") if path.is_file())
    if not catalog:
        parser.error(f"no skills found in {source}")
    try:
        if args.command == "link":
            return sync(catalog, args.destination.expanduser(), args.dry_run)
        if args.command == "export":
            return export_catalog(source, args.revision, args.destination.expanduser())
        cwd = args.cwd.resolve(strict=True)
        harnesses = HARNESSES if args.harness == "all" else (args.harness,)
        return max(verify(catalog, cwd, harness, source) for harness in harnesses)
    except (OSError, RuntimeError, tarfile.TarError, subprocess.TimeoutExpired) as exc:
        print(f"FAIL {exc}", file=sys.stderr)
    return 1


if __name__ == "__main__":
    sys.exit(main())
