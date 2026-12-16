#!/usr/bin/env bash
# omp-isolation.sh — plan, apply and verify the project-local omp parallel-isolation
# settings in `<repo>/.omp/config.yml` (issue #763). AUTHORITATIVE for the file rules;
# setup-config's references/isolation-settings.md owns the offer, the per-harness table
# and the wording, and calls this script. Bash 3.2 compatible wrapper around stdlib-only
# Python 3 (no PyYAML: the file is edited as text, and only a shape this script can prove).
#
# Run from anywhere; --repo names the target checkout (its work-tree root is used).
#
#   plan   --repo DIR [--tracking local|committed]
#       Writes NOTHING. Prints one JSON object: the file's state, the effective values
#       `omp config get` reports (when omp is on PATH), every conflict, the exact diff,
#       the tracking action and a `plan_id`. Exit 0 whatever the state; a refusal is a
#       state, not an error. Exit 2: a git probe failed. Exit 64: usage / no Python 3.
#   apply  --repo DIR --plan-id ID [--tracking local|committed]
#       Re-plans and performs exactly the previewed plan: refuses (exit 3) when the repo
#       no longer plans that id, (exit 4) when the plan's state is a refusal
#       (conflict, unsupported, layer-conflict, layer-unreadable, blocked), (exit 5)
#       when the plan is `nothing to do`, (exit 6) when a write failed.
#   offer  --repo DIR [--tracking local|committed]
#       Writes NOTHING. Prints the decision the plan's offer block needs: the recorded
#       decline (`parallel_isolation: declined` in the frontmatter of the ONE home file,
#       `.claude/sassy-dog/take-it.md`, or `dispatch-ready.md` only when `take-it.md` does
#       not exist; the other file is never read; see setup-config's
#       references/isolation-settings.md "The recorded decline"), the file's state, and the
#       recommendation. A recorded decline recommends `no` and is never read as
#       "configured"; a record the file contradicts (all three keys already hold the values)
#       is reported `stale_record: true`, and the file always wins. Any value other than
#       `declined` is `unrecognized` and counts as no record. A frontmatter with no closing
#       `---`, no frontmatter, a BOM, an indented key and a home that is a symlink or not a
#       regular file record nothing, and so does a `.claude/sassy-dog/` that cannot be
#       traversed (the probes swallow that EACCES), which recommends `yes`. Only a home that
#       exists as a regular file but whose `open()` or UTF-8 decode fails is `unreadable`: that
#       alone fails CLOSED (recommend `no`), because a decline may be in it.
#       `record_decline` says whether a No should be recorded: only when the recommendation
#       was `yes`, so accepting a default No records no decline nobody made. It runs the same
#       read-only probes `plan` does (`omp config get`, the other settings layers) and no
#       `omp` write. Exit 0; 2 outside a git work tree (or a failed git probe); 64 on a
#       usage error such as a bad `--tracking`.
#   verify --repo DIR [--tracking local|committed]
#       Reads the file and, when omp is on PATH, the three `omp config get` values.
#       Exit 0 iff the file carries the three keys and no read contradicts them;
#       otherwise exit 1. It NEVER claims runtime isolation: `runtime` is always
#       `unconfirmed` (take-it's probe is what confirms, not a setting).
#
# WHAT IT TOUCHES. Only `<repo>/.omp/config.yml` and, for tracking `local`, one line in
# the repo's own `info/exclude`. It never runs `omp config set`, never writes under a
# home directory, and never calls a model (`omp config get` is read-only and calls none,
# docs/HARNESS-PORTABILITY.md "Isolation settings sources (#453)"). The one environment
# variable is a test seam: OMP_ISOLATION_OMP_BIN names the executable to read with
# (default `omp`, looked up on PATH).
#
# THE FILE SHAPE IT WILL EDIT, and everything else it refuses rather than guesses (state
# `unsupported`, nothing written). The proof it relies on: EVERY content line of the WHOLE file
# (not only `task:`) must be one of a short list of single-line shapes, and a line nobody named
# is refused, never accepted by default. After any `- ` item markers a line is blank, a
# comment, `key:` or `key: VALUE` with a PLAIN key (first `:` followed by a space or the line
# end), or a VALUE alone (which is also what a continuation of a multi-line plain scalar looks
# like). A `#` starts a comment only at the start of a line or after a space. A PLAIN token
# does not start with one of `? : , [ ] { } # & * ! | > ' " % @` or a backtick, and starts
# with `-` only when a non-blank follows; a plain value that holds `: ` or ends in `:` is
# refused. A QUOTED value ("..." with backslash escapes, '...' with the '' escape) must close
# on its line, followed by nothing or blanks and a comment. A FLOW value ([...] or {...}) must
# balance on its line, hold no `#` outside quotes, no quote except at a token start (after
# `[`, `{`, `,` or `: `) and no quote left open, followed likewise by nothing or a comment.
# Nothing else INSIDE a flow value that closes on its line is inspected: a tag, anchor, alias,
# quoted key or `? ` key there is accepted, because the value still ends on its line.
# Hence refused ON PURPOSE: any block scalar (`|`, `>`); any quoted or flow value that does
# not close on its line; a tag, anchor or alias at the start of a line, of a list item or of
# a value; a quoted, flow or `? ` key in those same positions; a tab anywhere; any whitespace
# character other than space and LF (NBSP, NEL, U+2028 and the rest: a YAML parser reads some
# as content or as a line break where this script reads blank); CR; NUL; a leading byte-order
# mark; an indented first content line; a document marker; a top-level sequence; a top-level
# content line that is not a plain `name:` key (a letter or `_`, then letters, digits, `_`,
# `.`, `-`), which is also what refuses a top-level `<<` merge key; a dotted `task.*` key. What it does NOT prove: that the
# file is valid YAML, or that a parser agrees with this line reading outside those shapes (an
# exotic multi-line plain scalar passes line by line, and insertion lands after its last
# line). The structural rules then apply: `task:` and `isolation:` as bare block mappings (no
# flow `{}`, no value or comment on the key line, no sequence); each direct child of either is
# a plain `name:` key, none indented less than its siblings (so a `<<` there is refused; a
# `<<` nested deeper, or under another top-level key, is not looked at); no `isolation.*` key
# under `task:`; no duplicate of `task`, `isolation`, `enabled`, `apply` or `merge`; and the
# three values spelled `true` / `false` / `patch|branch` (a trailing ` # comment` is fine)
# with nothing nested under them. Unrelated keys, comments
# and blank lines are kept byte for byte; only missing keys are inserted. A key that is
# present with a DIFFERENT value is a `conflict`: the explicit choice is the operator's,
# nothing is written, and a partial file is never produced. A second run on a written
# file is `aligned` and a no-op.
#
# OTHER LAYERS. omp also reads `.omp/settings.json` and `.claude/settings.json`
# (HARNESS-PORTABILITY, "Isolation settings sources (#453)"). A readable one carrying a
# `task.isolation.*` value that disagrees is `layer-conflict`; an unreadable one is
# `layer-unreadable`; both refuse, because which layer wins was read in omp's source
# and never run. Profile, PI_CONFIG_FILES and a `--config` overlay are outside the
# repo: they are reported through the `omp config get` reads and never edited.
#
# Exit codes: 0 ok · 1 verify mismatch · 2 git probe failed · 3 stale plan-id ·
# 4 refused state · 5 nothing to apply · 6 write failed · 64 usage / Python 3 missing.
set -euo pipefail
if ! command -v python3 >/dev/null 2>&1; then
  printf '%s\n' '{"result":"refused","reason":"Python 3 is required","exit_code":64}'
  exit 64
fi
exec python3 -I - "$@" <<'PY'
import hashlib
import json
import os
import re
import subprocess
import sys
import difflib

DESIRED = (("enabled", "true"), ("apply", "false"), ("merge", "patch"))
ALLOWED = {"enabled": ("true", "false"), "apply": ("true", "false"), "merge": ("patch", "branch")}
REL = ".omp/config.yml"
PLAIN_BAD_FIRST = "?:,[]{}#&*!|>'\"%@`"


def plain_first(s):
    """True when s starts a plain scalar: not a YAML indicator, and a `-` only when a
    non-blank follows it (`-1`, never the `- ` sequence marker)."""
    if not s or s[0] in " \t" or s[0] in PLAIN_BAD_FIRST:
        return False
    return s[0] != "-" or (len(s) > 1 and s[1] not in " \t")


def quote_end(s):
    """Index of the quote closing the quoted scalar that opens at s[0], or -1."""
    q, i = s[0], 1
    while i < len(s):
        if q == '"' and s[i] == "\\":
            i += 2
            continue
        if s[i] == q:
            if q == "'" and s[i + 1:i + 2] == "'":
                i += 2
                continue
            return i
        i += 1
    return -1


def flow_end(s):
    """Index of the bracket closing the flow collection that opens at s[0], or -1 when it
    does not close on this line, holds a `#` outside quotes (a parser may read it as a comment
    that hides the closer), holds a quote that is not a token start or leaves a quote open."""
    depth, i = 0, 0
    while i < len(s):
        ch = s[i]
        if ch in "[{":
            depth += 1
        elif ch in "]}":
            depth -= 1
            if depth == 0:
                return i
        elif ch in "\"'":
            before = s[:i].rstrip(" ")
            if before[-1:] not in ("[", "{", ",") and not (before[-1:] == ":" and s[i - 1] == " "):
                return -1
            j = quote_end(s[i:])
            if j < 0:
                return -1
            i += j
        elif ch == "#":
            return -1
        i += 1
    return -1


def tail_ok(rest):
    """What may follow a closed value on its line: nothing, or blanks and then a comment."""
    r = rest.lstrip(" ")
    return r == "" or (r.startswith("#") and rest.startswith(" "))


def value_shape(v):
    """None when v provably ends on this line (empty, comment, plain, closed quoted scalar,
    closed flow collection); otherwise the reason. Everything unnamed is refused."""
    if v == "" or v.startswith("#"):
        return None
    c = v[0]
    if c in "\"'":
        j = quote_end(v)
        if j < 0:
            return "a quoted value that does not close on its line"
        return None if tail_ok(v[j + 1:]) else "text after a closed quoted scalar (a quoted key, or trailing text)"
    if c in "[{":
        j = flow_end(v)
        if j < 0:
            return "a flow collection that this script cannot prove closes on its line"
        return None if tail_ok(v[j + 1:]) else "text after a closed flow collection"
    if not plain_first(v):
        return "a value that starts with `%s`" % c
    i = 1
    while i < len(v):
        if v[i] == "#" and v[i - 1] == " ":
            return None
        if v[i] == ":" and v[i + 1:i + 2] in ("", " "):
            return "a plain value that holds `: `"
        i += 1
    return None


def line_shape(line):
    """None when this content line is one of the single-line shapes the script can prove:
    after any `- ` markers, `key:` / `key: VALUE` with a plain key, or a VALUE alone (which is
    also what a continuation line of a multi-line plain scalar looks like). Otherwise the reason.
    The default arm refuses: a shape nobody named is unsupported, never edited."""
    t = line.strip(" ")
    while t == "-" or t.startswith("- "):
        t = t[1:].lstrip(" ")
    if t == "" or t.startswith("#"):
        return None
    if t[0] in "\"'[{":
        return value_shape(t)
    if not plain_first(t):
        return "a line that starts with `%s`" % t[0]
    i = 1
    while i < len(t):
        if t[i] == "#" and t[i - 1] == " ":
            return None
        if t[i] == ":" and t[i + 1:i + 2] in ("", " "):
            return value_shape(t[i + 1:].lstrip(" "))
        i += 1
    return None


KEY_RE = re.compile(r"^([A-Za-z_][A-Za-z0-9_.-]*):(?:[ ]+(.*))?$")


class Unsupported(Exception):
    pass


def out(obj, code=0):
    sys.stdout.write(json.dumps(obj, indent=2, sort_keys=True) + "\n")
    sys.exit(code)


def usage(msg):
    out({"result": "refused", "reason": msg, "exit_code": 64}, 64)


def git(repo, *args):
    try:
        p = subprocess.run(["git", "-C", repo] + list(args), capture_output=True, text=True, timeout=30)
    except (OSError, subprocess.SubprocessError) as e:
        out({"result": "error", "reason": "git probe failed: %s" % e, "exit_code": 2}, 2)
    return p


def strip_comment(v):
    i = v.find(" #")
    return (v[:i] if i >= 0 else v).strip()


def content(line):
    s = line.strip()
    return bool(s) and not s.startswith("#")


def indent_of(line):
    return len(line) - len(line.lstrip(" "))


def parse_value(raw, key):
    v = strip_comment(raw or "")
    if v == "":
        raise Unsupported("`%s` has no value" % key)
    if v not in ALLOWED[key]:
        raise Unsupported("`%s: %s` is not a value this script can reason about (expected %s)"
                          % (key, v, " or ".join(ALLOWED[key])))
    return v


def block_end(lines, start, floor, upto):
    """Index after the last line of the block that starts at `start` (its key line): the
    block runs until the next content line whose indent is <= floor, or `upto`."""
    j = start + 1
    while j < upto:
        if content(lines[j]) and indent_of(lines[j]) <= floor:
            return j
        j += 1
    return upto


def last_content(lines, a, b):
    last = None
    for k in range(a, b):
        if content(lines[k]):
            last = k
    return last


def analyze(text):
    """Return (state, found, new_text). state: aligned | needs-keys | absent | conflict.
    Raises Unsupported for any shape it cannot edit with certainty."""
    if text.startswith("﻿"):
        raise Unsupported("the file starts with a byte-order mark")
    if "\r" in text:
        raise Unsupported("the file has CR characters (CRLF line endings)")
    if "\x00" in text:
        raise Unsupported("the file contains a NUL byte")
    odd = [ch for ch in text if ch.isspace() and ch not in " \n\r"]
    if odd:
        raise Unsupported("the file contains U+%04X, which a YAML parser reads as content or as a line "
                          "break and this script would read as blank" % ord(odd[0]))
    final_nl = text.endswith("\n")
    lines = text.split("\n")
    if final_nl:
        lines.pop()
    if text == "":
        lines = []
    tops = []
    for i, ln in enumerate(lines):
        if not content(ln):
            continue
        if indent_of(ln) > 0 and not tops:
            raise Unsupported("line %d is indented before any top-level key" % (i + 1))
        why = line_shape(ln)
        if why:
            raise Unsupported("line %d holds %s; this script edits only a file whose every line it "
                              "can prove ends on that line" % (i + 1, why))
        if indent_of(ln) == 0:
            if ln.startswith("---") or ln.startswith("..."):
                raise Unsupported("line %d is a YAML document marker" % (i + 1))
            if ln.startswith("- ") or ln == "-":
                raise Unsupported("line %d starts a top-level sequence" % (i + 1))
            m = KEY_RE.match(ln.rstrip())
            if not m:
                raise Unsupported("line %d is not a plain `key:` line this script can read" % (i + 1))
            key = m.group(1)
            if key.startswith("task."):
                raise Unsupported("line %d is a dotted `task.*` key" % (i + 1))
            tops.append((i, key, m.group(2) or ""))

    task = [t for t in tops if t[1] == "task"]
    if len(task) > 1:
        raise Unsupported("`task:` appears more than once at the top level")
    block = ["task:", "  isolation:"] + ["    %s: %s" % kv for kv in DESIRED]
    if not task:
        new = list(lines) + block
        return "absent", {}, "\n".join(new) + "\n", block
    ti, _, tval = task[0]
    if strip_comment(tval) != "":
        raise Unsupported("`task:` carries a value on its own line")
    tend = block_end(lines, ti, 0, len(lines))
    tcont = [k for k in range(ti + 1, tend) if content(lines[k])]
    if not tcont:
        new = lines[: ti + 1] + ["  isolation:"] + ["    %s: %s" % kv for kv in DESIRED] + lines[ti + 1 :]
        ins = ["  isolation:"] + ["    %s: %s" % kv for kv in DESIRED]
        return "needs-keys", {}, "\n".join(new) + "\n", ins
    ci = indent_of(lines[tcont[0]])
    kids = []
    for k in tcont:
        ind = indent_of(lines[k])
        if ind < ci:
            raise Unsupported("line %d is indented less than its siblings under `task:`" % (k + 1))
        if ind == ci:
            ln = lines[k].strip()
            if ln.startswith("- ") or ln == "-":
                raise Unsupported("`task:` holds a sequence")
            m = KEY_RE.match(ln)
            if not m:
                raise Unsupported("line %d under `task:` is not a plain `key:` line" % (k + 1))
            kids.append((k, m.group(1), m.group(2) or ""))
    iso = [c for c in kids if c[1] == "isolation"]
    if any(c[1].startswith("isolation.") for c in kids):
        raise Unsupported("a dotted `isolation.*` key sits under `task:`")
    if len(iso) > 1:
        raise Unsupported("`isolation:` appears more than once under `task:`")
    if not iso:
        last = last_content(lines, ti + 1, tend)
        ins = [" " * ci + "isolation:"] + [" " * (2 * ci) + "%s: %s" % kv for kv in DESIRED]
        new = lines[: last + 1] + ins + lines[last + 1 :]
        return "needs-keys", {}, "\n".join(new) + "\n", ins
    ii0, _, ival = iso[0]
    if strip_comment(ival) != "":
        raise Unsupported("`isolation:` carries a value on its own line")
    iend = block_end(lines, ii0, ci, tend)
    icont = [k for k in range(ii0 + 1, iend) if content(lines[k])]
    if not icont:
        ins = [" " * (2 * ci) + "%s: %s" % kv for kv in DESIRED]
        new = lines[: ii0 + 1] + ins + lines[ii0 + 1 :]
        return "needs-keys", {}, "\n".join(new) + "\n", ins
    ki = indent_of(lines[icont[0]])
    found = {}
    cur = None
    for k in icont:
        ind = indent_of(lines[k])
        if ind < ki:
            raise Unsupported("line %d is indented less than its siblings under `isolation:`" % (k + 1))
        if ind > ki:
            if cur in ALLOWED:
                raise Unsupported("`%s` has nested content" % cur)
            continue
        ln = lines[k].strip()
        if ln.startswith("- ") or ln == "-":
            raise Unsupported("`isolation:` holds a sequence")
        m = KEY_RE.match(ln)
        if not m:
            raise Unsupported("line %d under `isolation:` is not a plain `key:` line" % (k + 1))
        cur = m.group(1)
        if cur in ALLOWED:
            if cur in found:
                raise Unsupported("`%s` appears more than once under `isolation:`" % cur)
            found[cur] = parse_value(m.group(2), cur)
    missing = [(k, v) for k, v in DESIRED if k not in found]
    conflicts = [k for k, v in DESIRED if k in found and found[k] != v]
    if conflicts:
        return "conflict", found, None, []
    if not missing:
        return "aligned", found, None, []
    last = last_content(lines, ii0 + 1, iend)
    ins = [" " * ki + "%s: %s" % kv for kv in missing]
    new = lines[: last + 1] + ins + lines[last + 1 :]
    return "needs-keys", found, "\n".join(new) + "\n", ins


def layer_findings(repo):
    """Other project layers omp reads. Returns (conflicts, unreadable, same)."""
    conflicts, unreadable, same = [], [], []
    for rel in (".omp/settings.json", ".claude/settings.json"):
        p = os.path.join(repo, rel)
        if not os.path.lexists(p):
            continue
        try:
            if os.path.islink(p) or not os.path.isfile(p):
                raise ValueError("not a regular file")
            with open(p, encoding="utf-8") as fh:
                data = json.load(fh)
            if not isinstance(data, dict):
                raise ValueError("not a JSON object")
        except (OSError, ValueError, UnicodeDecodeError) as e:
            unreadable.append({"file": rel, "reason": str(e)})
            continue
        vals = {}
        for k, _ in DESIRED:
            flat = data.get("task.isolation." + k)
            node = data.get("task")
            nested = None
            if isinstance(node, dict):
                if "isolation." + k in node:
                    nested = node["isolation." + k]
                iso = node.get("isolation")
                if isinstance(iso, dict) and k in iso:
                    nested = iso[k]
            v = nested if nested is not None else flat
            if v is not None:
                vals[k] = json.dumps(v) if isinstance(v, bool) else str(v)
        for k, d in DESIRED:
            if k in vals:
                (same if vals[k] == d else conflicts).append({"file": rel, "key": k, "value": vals[k]})
    return conflicts, unreadable, same


def omp_reads(repo):
    exe = os.environ.get("OMP_ISOLATION_OMP_BIN", "omp")
    reads = {"present": False, "values": {}, "status": "omp not found: effective values unread"}
    from shutil import which
    if which(exe) is None:
        return reads
    reads["present"] = True
    for k, _ in DESIRED:
        try:
            p = subprocess.run([exe, "config", "get", "task.isolation." + k], cwd=repo,
                               capture_output=True, text=True, timeout=30)
        except (OSError, subprocess.SubprocessError) as e:
            reads["status"] = "omp config get failed: %s" % e
            return reads
        if p.returncode != 0:
            reads["status"] = "omp config get task.isolation.%s exited %d" % (k, p.returncode)
            return reads
        reads["values"][k] = p.stdout.strip()
    reads["status"] = "read"
    return reads


def tracking_state(repo, target):
    t = {"target": target, "tracked": False, "ignored": False, "rule": "", "action": "none", "note": ""}
    p = git(repo, "ls-files", "--error-unmatch", "--", REL)
    t["tracked"] = p.returncode == 0
    p = git(repo, "check-ignore", "-v", "--no-index", "--", REL)
    if p.returncode == 0:
        t["ignored"] = True
        t["rule"] = p.stdout.strip()
    elif p.returncode != 1:
        out({"result": "error", "reason": "git check-ignore failed: " + p.stderr.strip(), "exit_code": 2}, 2)
    return t


def exclude_path(repo):
    p = git(repo, "rev-parse", "--git-path", "info/exclude")
    if p.returncode != 0:
        out({"result": "error", "reason": "git rev-parse failed: " + p.stderr.strip(), "exit_code": 2}, 2)
    path = p.stdout.strip()
    return path if os.path.isabs(path) else os.path.join(repo, path)


def build_plan(repo, target):
    plan = {"file": REL, "tracking": None, "omp": None, "state": None, "action": "none",
            "conflicts": [], "layers": {"conflicts": [], "unreadable": [], "same": []},
            "diff": "", "reason": "", "plan_id": "", "runtime": "unconfirmed"}
    path = os.path.join(repo, REL)
    plan["omp"] = omp_reads(repo)
    c, u, s = layer_findings(repo)
    plan["layers"] = {"conflicts": c, "unreadable": u, "same": s}
    odir = os.path.join(repo, ".omp")
    if os.path.islink(odir):
        # git refuses to probe a path beyond a symlink, and the state is refused anyway
        trk = {"target": target, "tracked": False, "ignored": False, "rule": "", "action": "none",
               "note": "not probed: `.omp` is a symlink"}
    else:
        trk = tracking_state(repo, target)
    plan["tracking"] = trk
    old, new = "", None
    state = None
    try:
        if os.path.islink(odir) or (os.path.lexists(odir) and not os.path.isdir(odir)):
            raise Unsupported("`.omp` is a symlink or not a directory")
        if os.path.islink(path) or (os.path.lexists(path) and not os.path.isfile(path)):
            raise Unsupported("`.omp/config.yml` is a symlink or not a regular file")
        if os.path.exists(path):
            with open(path, "rb") as fh:
                raw = fh.read()
            try:
                old = raw.decode("utf-8")
            except UnicodeDecodeError:
                raise Unsupported("the file is not valid UTF-8")
        state, found, new, _ins = analyze(old)
        if state == "conflict":
            plan["conflicts"] = [{"key": k, "found": found[k], "wanted": d}
                                 for k, d in DESIRED if k in found and found[k] != d]
    except Unsupported as e:
        state, plan["reason"] = "unsupported", str(e)
    except OSError as e:
        state, plan["reason"] = "unsupported", "cannot read the file: %s" % e
    if state in ("absent", "needs-keys", "aligned") and u:
        state, plan["reason"] = "layer-unreadable", "; ".join("%s: %s" % (x["file"], x["reason"]) for x in u)
    elif state in ("absent", "needs-keys", "aligned") and c:
        state = "layer-conflict"
        plan["reason"] = "; ".join("%s sets task.isolation.%s to %s" % (x["file"], x["key"], x["value"]) for x in c)
    if state in ("absent", "needs-keys", "aligned") and target == "committed" and trk["ignored"] and not trk["tracked"]:
        state, plan["reason"] = "blocked", "target committed, but the file is ignored by %s; remove or edit that rule (this script never does), or choose local" % trk["rule"]
    plan["state"] = state
    edits = []
    if state in ("absent", "needs-keys"):
        plan["action"] = "write"
        plan["diff"] = "".join(difflib.unified_diff(
            old.splitlines(True), new.splitlines(True), fromfile="a/" + REL, tofile="b/" + REL))
        edits.append(("file", new))
    if state in ("absent", "needs-keys", "aligned") and target == "local":
        if trk["tracked"]:
            trk["note"] = "already tracked: an exclude line does not untrack it, and this script untracks nothing"
        elif not trk["ignored"]:
            trk["action"] = "exclude"
            plan["action"] = "write"
            edits.append(("exclude", "/" + REL))
    if state in ("absent", "needs-keys", "aligned") and target == "committed" and trk["ignored"] and trk["tracked"]:
        trk["note"] = "tracked, though an ignore rule matches it"
    if plan["action"] == "write":
        h = hashlib.sha256()
        h.update(old.encode("utf-8"))
        for kind, val in edits:
            h.update(b"\0" + kind.encode() + b"\0" + val.encode("utf-8"))
        plan["plan_id"] = h.hexdigest()[:16]
    plan["_new"] = new
    plan["_old"] = old
    return plan


def parse_args(argv):
    if not argv:
        usage("usage: omp-isolation.sh plan|apply|verify|offer --repo DIR [--tracking local|committed] [--plan-id ID]")
    sub, rest = argv[0], argv[1:]
    opts = {"repo": None, "tracking": "committed", "plan-id": None}
    i = 0
    while i < len(rest):
        a = rest[i]
        if a in ("--repo", "--tracking", "--plan-id") and i + 1 < len(rest):
            opts[a[2:]] = rest[i + 1]
            i += 2
        else:
            usage("unknown or incomplete argument: %s" % a)
    if sub not in ("plan", "apply", "verify", "offer") or not opts["repo"]:
        usage("usage: omp-isolation.sh plan|apply|verify|offer --repo DIR [--tracking local|committed] [--plan-id ID]")
    if opts["tracking"] not in ("local", "committed"):
        usage("--tracking must be local or committed")
    if sub == "apply" and not opts["plan-id"]:
        usage("apply requires --plan-id from a previewed plan")
    return sub, opts


RECORD_KEY = "parallel_isolation"
RECORD_HOME = ".claude/sassy-dog/take-it.md"
RECORD_FALLBACK = ".claude/sassy-dog/dispatch-ready.md"


def read_record(repo):
    """The recorded decline: a top-level `parallel_isolation:` line inside the YAML frontmatter
    (first line exactly `---`, up to a closing `---`) of the ONE home file: take-it.md, or
    dispatch-ready.md only when take-it.md does not exist at all. Only the exact value
    `declined` (optionally followed by ` # comment`) is a record; any other value is
    `unrecognized` and records nothing. A missing file, a symlink, a non-regular file, no
    frontmatter, a frontmatter that never closes (a body line must not read as the record) and
    an indented key record nothing. A file that cannot be read or is not UTF-8 is `unreadable`."""
    rel = RECORD_HOME if os.path.lexists(os.path.join(repo, RECORD_HOME)) else RECORD_FALLBACK
    path = os.path.join(repo, rel)
    if os.path.islink(path) or not os.path.isfile(path):
        return "none", []
    try:
        with open(path, encoding="utf-8") as fh:
            lines = fh.read().split("\n")
    except (OSError, UnicodeError):
        return "unreadable", [rel]
    if not lines or lines[0].rstrip() != "---":
        return "none", []
    body = []
    for ln in lines[1:]:
        if ln.rstrip() == "---":
            break
        body.append(ln)
    else:
        return "none", []
    for ln in body:
        m = re.match(RECORD_KEY + r":[ ]*(.*)$", ln)
        if m:
            val = re.sub(r"[ ]+#.*$", "", m.group(1)).strip()
            return ("declined" if val == "declined" else "unrecognized"), [rel]
    return "none", []


def offer(plan, repo):
    recorded, sources = read_record(repo)
    state = plan["state"]
    present = bool(plan["omp"]["present"]) or os.path.isdir(os.path.join(repo, ".omp"))
    if state == "aligned":
        rec, why = "none", "the file already carries the three keys"
    elif state not in ("absent", "needs-keys"):
        rec, why = "none", "state %s refuses a write, so nothing is offered; the plan reports why" % state
    elif recorded == "unreadable":
        rec, why = "no", "the config file that may hold a decline cannot be read; fix it, then the offer can be made"
    elif recorded == "declined":
        rec, why = "no", "the operator declined this offer earlier; opt in only when they ask"
    elif present:
        rec, why = "yes", "omp or a .omp directory is present"
    else:
        rec, why = "no", "omp was not found; the operator may still opt in"
    return {"result": "offer", "recorded": recorded, "sources": sources, "state": state,
            "stale_record": recorded == "declined" and state == "aligned",
            "recommend": rec, "record_decline": rec == "yes", "reason": why, "runtime": "unconfirmed"}


def public(plan):
    return {k: v for k, v in plan.items() if not k.startswith("_")}


def main():
    sub, opts = parse_args(sys.argv[1:])
    p = git(opts["repo"], "rev-parse", "--show-toplevel")
    if p.returncode != 0:
        out({"result": "error", "reason": "not a git work tree: " + p.stderr.strip(), "exit_code": 2}, 2)
    repo = os.path.realpath(p.stdout.strip())
    plan = build_plan(repo, opts["tracking"])
    if sub == "plan":
        out(dict(public(plan), result="plan"))
    if sub == "offer":
        out(offer(plan, repo))
    if sub == "verify":
        configured = plan["state"] == "aligned"
        vals = plan["omp"]["values"]
        eff = "unread"
        if plan["omp"]["status"] == "read":
            eff = "matches" if all(vals.get(k) == d for k, d in DESIRED) else "differs"
        ok = configured and eff != "differs"
        out({"result": "verified" if ok else "mismatch", "configured": configured, "effective": eff,
             "state": plan["state"], "reason": plan["reason"], "omp": plan["omp"], "runtime": "unconfirmed",
             "exit_code": 0 if ok else 1}, 0 if ok else 1)
    # apply
    if plan["state"] not in ("absent", "needs-keys", "aligned"):
        out(dict(public(plan), result="refused", exit_code=4), 4)
    if plan["action"] != "write":
        out(dict(public(plan), result="nothing-to-do", exit_code=5), 5)
    if plan["plan_id"] != opts["plan-id"]:
        out(dict(public(plan), result="stale-plan", exit_code=3,
                 reason="the repo no longer plans that id; re-run plan"), 3)
    path = os.path.join(repo, REL)
    try:
        if plan["state"] in ("absent", "needs-keys"):
            os.makedirs(os.path.dirname(path), exist_ok=True)
            tmp = path + ".tmp-%d" % os.getpid()
            fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o644)
            try:
                with os.fdopen(fd, "w", encoding="utf-8", newline="\n") as fh:
                    fh.write(plan["_new"])
                os.replace(tmp, path)
            except BaseException:
                if os.path.lexists(tmp):
                    os.unlink(tmp)
                raise
        if plan["tracking"]["action"] == "exclude":
            ex = exclude_path(repo)
            if os.path.islink(ex):
                raise OSError("info/exclude is a symlink")
            os.makedirs(os.path.dirname(ex), exist_ok=True)
            cur = ""
            if os.path.exists(ex):
                with open(ex, encoding="utf-8") as fh:
                    cur = fh.read()
            if cur and not cur.endswith("\n"):
                cur += "\n"
            with open(ex, "w", encoding="utf-8", newline="\n") as fh:
                fh.write(cur + "/" + REL + "\n")
    except (OSError, UnicodeError) as e:
        out({"result": "write-failed", "reason": str(e), "exit_code": 6}, 6)
    after = build_plan(repo, opts["tracking"])
    out(dict(public(after), result="applied", exit_code=0,
             wrote=plan["state"] in ("absent", "needs-keys"), excluded=plan["tracking"]["action"] == "exclude"))


main()
PY
