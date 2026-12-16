#!/usr/bin/env python3
"""Link, unlink, export, and verify the shared Sassy Dog skill catalog."""

import argparse
from contextlib import contextmanager
from concurrent.futures import ThreadPoolExecutor
import io
import json
import os
from pathlib import Path
import queue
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


def warn_duplicate_plugin(destination):
    # Antigravity discovers ~/.agents/skills and ~/.gemini/config/skills as well as a copied
    # `agy plugin install`, and the copy resolves to different files, so each skill appears twice
    # (observed with agy 1.5.32, #770). Warn only: the operator may be moving off one of the two.
    home = Path(os.environ.get("HOME") or Path.home())
    copy = home / ".gemini/config/plugins/sassy-dog"
    discovered = [home / ".agents/skills", home / ".gemini/config/skills"]
    if copy.is_dir() and os.path.realpath(destination) in {os.path.realpath(d) for d in discovered}:
        print(f"warning: {destination} is discovered by Antigravity, and a copied plugin exists at "
              f"{copy}: every skill will appear twice. Remove the copy "
              f"(see `agy plugin list`) and register this checkout in ~/.gemini/config/plugins.json instead "
              f"(see README, Antigravity app and CLI).", file=sys.stderr)


def unlink(catalog_root, destination, dry_run):
    # Remove only symlinks that resolve into the catalog's skills/ directory. A real directory, a
    # regular file and a symlink that points anywhere else are reported and left alone.
    if not destination.is_dir():
        print(f"nothing to unlink: {destination} does not exist")
        return 0
    root = os.path.realpath(catalog_root)
    for entry in sorted(destination.iterdir()):
        target = os.path.realpath(entry)
        if entry.is_symlink() and os.path.commonpath([root, target]) == root and target != root:
            if not dry_run:
                entry.unlink()
            print(f"{'would remove' if dry_run else 'removed'} {entry}")
        else:
            print(f"left {entry}")
    return 0


@contextmanager
def rpc_process(command, cwd):
    replies = queue.Queue()
    with subprocess.Popen(
        command, cwd=cwd, stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True,
    ) as process:
        def read_replies():
            try:
                for line in process.stdout:
                    replies.put(line)
            except (OSError, ValueError):
                # Stdout can close during shutdown. Signal EOF to the caller below.
                pass
            finally:
                replies.put(None)

        reader = threading.Thread(target=read_replies, daemon=True)
        reader.start()
        try:
            yield process, replies
        finally:
            if process.poll() is None:
                process.kill()
            reader.join(timeout=1)


def receive(replies):
    line = replies.get(timeout=30)
    if line is None:
        raise RuntimeError("skill discovery server exited before responding")
    return json.loads(line)


def request(process, replies, request_id, method, params, *, acp_updates=None):
    message = {"id": request_id, "method": method, "params": params}
    if acp_updates is not None:
        message["jsonrpc"] = "2.0"
    process.stdin.write(json.dumps(message) + "\n")
    process.stdin.flush()
    while True:
        reply = receive(replies)
        if reply.get("id") == request_id:
            if "error" in reply:
                raise RuntimeError(reply["error"]["message"])
            return reply["result"]
        if acp_updates is not None:
            acp_updates.append(reply)


def discover(codex, cwd):
    with rpc_process([codex, "app-server", "--listen", "stdio://"], cwd) as (process, replies):
        request(process, replies, 1, "initialize", {
            "clientInfo": {"name": "codex-skill-catalog", "version": "1"},
        })
        process.stdin.write('{"method":"initialized"}\n')
        return request(process, replies, 2, "skills/list", {
            "cwds": [str(cwd)], "forceReload": True,
        })["data"][0]


def antigravity_commands(agy, cwd):
    with rpc_process([agy, "acp"], cwd) as (process, replies):
        updates = []
        request(process, replies, 1, "initialize", {
            "protocolVersion": 1, "clientCapabilities": {},
        }, acp_updates=updates)
        session = request(process, replies, 2, "session/new", {
            "cwd": str(cwd), "mcpServers": [],
        }, acp_updates=updates)
        while True:
            message = updates.pop(0) if updates else receive(replies)
            if message.get("method") != "session/update":
                continue
            params = message["params"]
            update = params["update"]
            if params["sessionId"] == session["sessionId"] and update.get("sessionUpdate") in (
                "available_commands_update", "availableCommandsUpdate",
            ):
                return {command["name"] for command in update["availableCommands"]}


def pi_commands(pi, cwd):
    # Pi's RPC frames are {"id", "type"} requests and {"id", "type": "response"} replies,
    # not JSON-RPC. get_commands needs no auth and makes no model call.
    with rpc_process([pi, "--mode", "rpc", "--no-session", "--no-extensions"], cwd) as (
        process, replies,
    ):
        process.stdin.write(json.dumps({"id": "1", "type": "get_commands"}) + "\n")
        process.stdin.flush()
        while True:
            reply = receive(replies)
            if reply.get("id") == "1" and reply.get("type") == "response":
                if not reply.get("success"):
                    raise RuntimeError(reply.get("error", "get_commands failed"))
                return reply["data"]["commands"]


def openclaw_rows(openclaw, cwd, source):
    # `skills list --json` carries no file path, so each catalog skill the listing reports ready
    # is resolved through `skills info`, which names the winning SKILL.md. Neither makes a model
    # call, and an unknown skill name makes `info` exit 1, which run_cli raises as a failure.
    listing = json.loads(run_cli([openclaw, "skills", "list", "--json"], cwd))
    ours = {path.parent.name for path in (source / "skills").glob("*/SKILL.md")}
    names = sorted(skill["name"] for skill in listing["skills"]
                   if skill["name"] in ours and skill["eligible"] and not skill["disabled"])

    def resolve(name):
        info = json.loads(run_cli([openclaw, "skills", "info", name, "--json"], cwd))
        return name, info["filePath"]

    with ThreadPoolExecutor(max_workers=6) as pool:
        return list(pool.map(resolve, names))


def hermes_rows(hermes, cwd, source):
    # `skills list` has no --json and prints no path: it is a Rich table of Name, Category, Source,
    # Trust, Status. A narrow terminal truncates cells with an ellipsis, so the table is requested at
    # 400 columns and a surviving ellipsis is a failure, never a guess. The listing is also the only
    # evidence: Source says local, external, project or create_dir (a builtin or hub entry is a different skill
    # of the same name), but a stale copy under the same name cannot be told from the linked
    # checkout, so each accepted row is paired with the catalog's own path, not an observed one.
    # Side effect: `hermes skills list` is not read-only. It runs Hermes's home maintenance against
    # the profile in HERMES_HOME (the operator's real one unless it is overridden) and can fetch
    # Hermes's plugin catalog over HTTPS. What it rewrites on an initialised profile was not measured.
    table = run_cli([hermes, "skills", "list"], cwd, timeout=60,
                    env=dict(os.environ, COLUMNS="400", NO_COLOR="1"))
    lines = [line.strip() for line in table.splitlines()]
    if not any(line.startswith("\u2503") and "Name" in line and "Status" in line for line in lines):
        raise RuntimeError("hermes skills list printed no skills table")
    rows = []
    for line in lines:
        if not line.startswith("\u2502"):
            continue
        if "\u2026" in line:
            raise RuntimeError("hermes skills list output is truncated")
        cells = [cell.strip() for cell in line.strip("\u2502").split("\u2502")]
        if len(cells) == 5 and cells[4].startswith("enabled") and cells[2] in (
            "local", "external", "project", "create_dir",
        ):
            rows.append((cells[0], source / "skills" / cells[0] / "SKILL.md"))
    return rows


HARNESSES = {
    "codex": "Codex", "omp": "OMP", "copilot": "Copilot CLI",
    "opencode": "OpenCode", "agy": "Antigravity CLI", "pi": "Pi", "openclaw": "OpenClaw",
    "hermes": "Hermes Agent", "claude": "Claude Code",
}


def run_cli(command, cwd, timeout=30, decode=True, env=None):
    # Some CLI builds exit before flushing large listings to a stdout pipe.
    with tempfile.TemporaryFile() as output:
        result = subprocess.run(
            command, cwd=cwd, stdout=output, stderr=subprocess.PIPE, timeout=timeout, env=env,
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
    if harness == "pi":
        rows = [(command["name"].removeprefix("skill:"), command["sourceInfo"]["path"])
                for command in pi_commands(executable, cwd) if command["source"] == "skill"]
        return rows, []
    if harness == "openclaw":
        return openclaw_rows(executable, cwd, source), []
    if harness == "hermes":
        return hermes_rows(executable, cwd, source), []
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
        if harness == "agy":
            commands = antigravity_commands(executable, cwd)
            missing = [skill.name for skill in catalog if skill.name not in commands]
            enabled, diagnostics = (), ()
        else:
            rows, diagnostics = read_catalog(harness, executable, cwd, source)
            enabled = {(name, Path(path).resolve()) for name, path in rows}
            missing = [skill.name for skill in catalog
                       if (skill.name, skill / "SKILL.md") not in enabled]
    except (queue.Empty, subprocess.TimeoutExpired):
        print(f"FAIL {label} discovery timed out", file=sys.stderr)
        return 1
    except (OSError, RuntimeError, ValueError, KeyError, IndexError, TypeError) as exc:
        print(f"FAIL {label} discovery: {exc}", file=sys.stderr)
        return 1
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
    elif harness == "agy":
        print(f"PASS {label} exposed all {len(catalog)} catalog commands from {cwd}")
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
    remove = subcommands.add_parser("unlink")
    remove.add_argument("--destination", type=Path, default=Path.home() / ".agents/skills")
    remove.add_argument("--dry-run", action="store_true")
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
            destination = args.destination.expanduser()
            warn_duplicate_plugin(destination)
            return sync(catalog, destination, args.dry_run)
        if args.command == "unlink":
            return unlink(source / "skills", args.destination.expanduser(), args.dry_run)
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
