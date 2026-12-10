"""agy-secret-guard.py — Antigravity PreToolUse(run_command) adapter for bash-secret-guard.py.

Reads Antigravity's camelCase PreToolUse JSON payload on stdin, delegates classification to
bash-secret-guard.py's analyze() so there is one source of truth for every rule, and writes
Antigravity's protojson PreToolUse response on stdout:
  - {"decision": "allow"} when permitted or not a run_command call
  - {"decision": "deny", "reason": "..."} when blocked (exit 0 per Antigravity's contract)
  - {} with a stderr diagnostic and exit 1 when the event cannot be classified (fail open)

Python 3.9+ stdlib only (docs/HARNESS-PORTABILITY.md, "Shell portability").
"""

import importlib.util
import json
import pathlib
import sys


def notice(msg):
    sys.stderr.write(f"bash-secret-guard: {msg}; command NOT checked (fail open)\n")
    sys.stdout.write("{}\n")
    return 1


def load_guard():
    path = pathlib.Path(__file__).resolve().with_name("bash-secret-guard.py")
    spec = importlib.util.spec_from_file_location("sassydog_bash_secret_guard", str(path))
    if spec is None or spec.loader is None:
        raise ImportError(f"cannot load {path}")
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def main():
    try:
        raw = sys.stdin.read()
    except (OSError, UnicodeDecodeError) as exc:
        return notice(f"cannot read the hook event ({exc.__class__.__name__})")
    if not raw.strip():
        return notice("empty hook event on stdin")
    try:
        event = json.loads(raw)
    except (ValueError, RecursionError):
        return notice("hook event is not valid JSON")
    if not isinstance(event, dict):
        return notice("hook event is not a JSON object")
    tool_call = event.get("toolCall")
    if not isinstance(tool_call, dict):
        return notice("PreToolUse event carries no toolCall object")
    if tool_call.get("name") != "run_command":
        sys.stdout.write(json.dumps({"decision": "allow"}) + "\n")
        return 0
    args = tool_call.get("args")
    command = args.get("CommandLine") if isinstance(args, dict) else None
    if not isinstance(command, str):
        return notice("run_command event carries no CommandLine string")
    try:
        guard = load_guard()
        problems = guard.analyze(command, event.get("cwd"))
    except Exception as exc:  # noqa: BLE001 - any classifier fault must be reported, not swallowed
        return notice(f"internal error while classifying ({exc.__class__.__name__})")
    if problems:
        lines = ["bash-secret-guard: BLOCKED."]
        for p in dict.fromkeys(problems):
            lines.append(f"- {p}")
        lines.append(guard.ASK_USER)
        sys.stdout.write(json.dumps({"decision": "deny", "reason": "\n".join(lines)}) + "\n")
        return 0
    sys.stdout.write(json.dumps({"decision": "allow"}) + "\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
