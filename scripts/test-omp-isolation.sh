#!/usr/bin/env bash
# test-omp-isolation.sh — proves skills/setup-config/scripts/omp-isolation.sh plans,
# applies and verifies the project-local omp parallel-isolation settings in
# `<repo>/.omp/config.yml` without ever touching the operator's profile (issue #763),
# and that the one-home harness table and the plan wording that call it stay in place.
#
# WHY THE FILE RULES LIVE IN A SCRIPT AND THIS GATE. The offer writes into a file the
# operator may already own, with no YAML library available (stdlib only, bash 3.2 on
# macOS). A prose recipe for "merge three keys, keep comments" is what a model gets
# subtly wrong in a way nothing reports: a swallowed comment, an overwritten
# `enabled: false` the operator chose, a half-written block. The script edits only a
# shape it can prove and refuses the rest; this gate runs the shapes it names (the refused
# shapes by case, the safe shapes byte-compared, and the three insert branches).
#
# WHAT IT RUNS. Scratch `git init` repos under mktemp -d, a temporary HOME, and a fake
# `omp` on PATH-free seam (OMP_ISOLATION_OMP_BIN) that implements only `config get`
# against the repo's own `.omp/config.yml` and records any other invocation. No
# network, no gh, no model, nothing written under the checkout or a real home.
#
# CASES (each its own labelled assertions): the recorded decline (`offer`: decline-then-refresh
# reads the same answer twice and writes nothing, decline-then-opt-in applies despite the record and
# then reports it stale; the one-home rule (take-it.md wins, a symlinked take-it.md still owns the
# home, dispatch-ready.md only when take-it.md is absent); records nothing for an unclosed
# frontmatter, no frontmatter, a BOM, an indented key, a body line, an odd value and a symlink;
# CRLF still records; a non-UTF-8 or chmod 000 home is `unreadable` and fails closed; the default No
# records no decline (`record_decline`); a conflict; exit 64 and exit 2); fresh opt-in (plan writes nothing; apply
# creates exactly the three keys; a second plan is `aligned`; the file is
# byte-identical after a repeated apply attempt, which exits 5); decline (a plan with no
# apply leaves no `.omp`); refresh into an existing file (comments, blank lines,
# unrelated keys, 4-space indentation and a `task:` block with other children survive
# byte for byte, only missing keys are inserted); explicit overrides (each of the three
# keys set to a different value is a `conflict`, apply exits 4, the file is byte-identical,
# and a PARTIAL conflict inserts nothing); the effective reads (fake omp present and
# agreeing, disagreeing, failing, and absent: `runtime` is `unconfirmed` in every one,
# and verify never reports it otherwise); malformed input (CRLF, tab indentation, flow
# mapping, dotted `task.*` key, duplicate `task`, duplicate key, bad and quoted value,
# top-level sequence, document marker, merge key, byte-order mark, invalid UTF-8,
# nested content under a key (refused by the line classifier), `isolation:` carrying a value, and the
# round-4 additions: an unclosed quote inside a flow value, a `#` or quote glued to a key or
# flow token, a NUL, odd keys and nested or dedented content under `task:` / `isolation:`): each is `unsupported`
# and apply exits 4; a symlinked file and a symlinked `.omp`; other layers
# (`.omp/settings.json` or `.claude/settings.json` disagreeing, equal, unreadable);
# tracking (local adds one exclude line exactly once, committed over an ignore rule is
# `blocked`, a tracked file with target local is noted and untouched); a stale plan-id
# (the file changed between plan and apply, exit 3); apply without a plan-id and
# unknown arguments (exit 64); an empty `task:` block and an empty `isolation:` block receiving
# their keys, byte-compared; not a git repo (exit 2); a write failure (read-only
# `.omp`, exit 6, skipped as root); and the profile guard (HOME stays empty, the fake
# omp is never called with anything but `config get`, and no `config set` sentinel
# exists, in every scenario above).
#
# WHAT IT MISSES, named so the header claims no more than the cases prove: validity of the file
# as YAML and agreement between a real parser and the script's single-line classifier outside
# the refused shapes (the classifier is default-refuse, so the gap is a shape it ACCEPTS that a
# parser reads across lines: the committed safe shapes, a nested plain list, `- name: x`
# items, a value on its own line, `"a \" b"` and a multi-line plain scalar, are byte-compared
# after apply, and a one-off differential run against a real YAML parser was done outside CI,
# not committed); a real omp (precedence of a project file over a profile value was read in
# omp's source and never run, docs/HARNESS-PORTABILITY.md #453); and a file edited
# concurrently between the plan-id check and the write (the plan-id narrows the window, it
# is not a lock).
# For `offer`, also uncovered: the frontmatter reader is a line scan and not a YAML parser, so a
# duplicated `parallel_isolation:` line (the first wins), a quoted or flow-style key, a `---` line
# inside a block scalar (it closes the frontmatter early) and a home that is a directory have no
# case; and the carry of the line across a refresh is an instruction the agent follows
# (update-mode.md), which no executable case here can prove, so only the reader of it is gated.
#
# Mutants are one per refusal STATEMENT, not one per condition inside it: the leading-space
# clause of the `#` test in the classifier's key-line scan and the `-` rule of `plain_first`
# have no mutant of their own.
#
# MUTATION PROOF. The suite runs once, unfiltered, against the script, then each mutant runs
# ONLY the case(s) it names (the fourth argument of `mutant`; a mutant that names none FAILS)
# against a mutated COPY; the case must FAIL, or the check it breaks was vacuous. Running one
# case per mutant keeps the gate to well under a minute (every mutant used to rerun the whole
# suite, and the `ci` job nearly hit its 30-minute timeout). M1 a conflict is overwritten, M2
# the CRLF refusal is dropped, M3 a disagreeing other layer no longer blocks, M4 a stale
# plan-id is accepted, M5 a second apply is not a no-op, M6 the script runs `omp config
# set`, M7 the exclude line is appended on every apply, M8 the effective read is reported as
# runtime-confirmed, M9 a local-then-committed switch passes as aligned, M10 a refused line
# shape is edited through, M11 a duplicate isolation is accepted, M12 a missing Python 3 is not
# exit 64, M13 and M14 a failed git probe is not exit 2, M15 info/exclude is written through a
# symlink, M16 verify passes an unconfigured repo, M17 a zero-byte file is refused, M18 the
# line default arm accepts, M19 the value default arm accepts, M20 an unclosed quote is
# accepted, M21 `- ` items are refused, M22 text after a closed quote is accepted, M23 text
# after a closed flow collection is accepted, M24 a `#` inside flow is ignored, M25 a mid-token
# quote in flow is accepted, M26 a plain value holding `: ` is accepted, M27 the whitespace
# check is dropped, M28 an indented root is accepted, M29 only lines under `task:` are
# classified, M30 the '' escape is not honoured, M31 the backslash escape is not honoured,
# M32 an unclosed quote inside a flow value is accepted, M33 a flow value that does not close
# on its line is accepted, M34 a non-key child of `task:` is skipped, M35 content nested under
# `enabled`/`apply`/`merge` is ignored, M36 a non-key child of `isolation:` is skipped, M37 a
# quote straight after a colon inside flow starts a token, M38 a `#` with no blank before it
# ends a key line, M39 a recorded decline is ignored, M40 the closing fence is never found, so every file reads as unclosed (caught by the plain decline reads), M41 a
# record the file contradicts is not reported stale, M42 a symlinked config file is read, M43 an
# unclosed frontmatter is read, M44 an unreadable home records nothing, M45 the fallback file is read
# beside take-it.md, M46 an unreadable home fails open, M47 every No is recorded, M48 a first line that
# is not a fence is accepted (caught by the `nofront` and `bom` shapes).
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT_REAL="$REPO_ROOT/skills/setup-config/scripts/omp-isolation.sh"
SCRATCH="$(mktemp -d)"
trap 'chmod -R u+w "$SCRATCH" 2>/dev/null || true; rm -rf "$SCRATCH"' EXIT

PASS=0
FAIL=0
ok()  { PASS=$((PASS + 1)); printf '  ok   %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf '  FAIL %s\n' "$1"; }
check() { # label, then a command that must succeed
  local label="$1"; shift
  if "$@" >/dev/null 2>&1; then ok "$label"; else bad "$label"; fi
}

# j: evaluate one test-authored expression (never input-derived text) against the JSON on stdin.
# A mutant can break the JSON or a key, so it never fails the pipeline: the check then sees "".
j() { python3 -I -c 'import json,sys; d=json.load(sys.stdin); print(eval(sys.argv[1]))' "$1" 2>/dev/null || true; }

# A fake omp: `config get <key>` answers from the cwd's .omp/config.yml (flat grep of the
# leaf key), `FAKE_OMP_MODE=fail` exits 1, anything else is recorded in $FAKE_OMP_LOG.
make_fake_omp() {
  local f="$SCRATCH/fake-omp"
  cat >"$f" <<'FAKE'
#!/usr/bin/env bash
if [ "${1:-}" = config ] && [ "${2:-}" = get ]; then
  printf 'get %s\n' "${3:-}" >>"$FAKE_OMP_LOG"
  [ "${FAKE_OMP_MODE:-}" = fail ] && exit 1
  leaf="${3##*.}"
  v="$(sed -n "s/^[[:space:]]*$leaf:[[:space:]]*\([a-z]*\).*/\1/p" .omp/config.yml 2>/dev/null | head -1)"
  if [ -z "$v" ]; then case "$leaf" in enabled) v=false ;; apply) v=true ;; merge) v=patch ;; esac; fi
  [ "${FAKE_OMP_MODE:-}" = lie ] && v=true
  printf '%s\n' "$v"
  exit 0
fi
printf 'OTHER %s\n' "$*" >>"$FAKE_OMP_LOG"
: >"$FAKE_OMP_SENTINEL"
exit 0
FAKE
  chmod +x "$f"
}
make_fake_omp

new_repo() { # name -> prints path
  local d="$SCRATCH/repos/$1"
  mkdir -p "$d"
  git -C "$d" init -q
  printf '%s' "$d"
}

run() { # repo, args...  (stdout JSON in $OUT, exit in $RC)
  local repo="$1"; shift
  set +e
  OUT="$(cd "$repo" && PATH="${RUN_PATH:-$PATH}" HOME="$SCRATCH/home" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null \
    OMP_ISOLATION_OMP_BIN="${OMP_BIN:-$SCRATCH/fake-omp}" FAKE_OMP_LOG="$SCRATCH/omp.log" \
    FAKE_OMP_SENTINEL="$SCRATCH/set-called" FAKE_OMP_MODE="${FAKE_OMP_MODE:-}" \
    "${RUN_BASH:-bash}" "$S" "$@" 2>/dev/null)"
  RC=$?
  set -e
}

# want NAME: true when the run is unfiltered, or NAME is one of the names in $ONLY.
want() { [ -z "${ONLY:-}" ] && return 0; case " $ONLY " in *" $1 "*) return 0 ;; esac; return 1; }

plan_id() { printf '%s' "$OUT" | j 'd["plan_id"]'; }

BLOCK=$'task:\n  isolation:\n    enabled: true\n    apply: false\n    merge: patch\n'

suite() {
  S="$1"
  PASS=0; FAIL=0
  rm -rf "${SCRATCH:?}/home" "${SCRATCH:?}/set-called" "${SCRATCH:?}/omp.log" "${SCRATCH:?}/repos" "${SCRATCH:?}/side"
  mkdir -p "$SCRATCH/repos" "$SCRATCH/side"
  mkdir -p "$SCRATCH/home"
  : >"$SCRATCH/omp.log"
  unset OMP_BIN FAKE_OMP_MODE || true
  local r id before after

  if want fresh; then
  echo "--- fresh opt-in, decline, repeat"
  r="$(new_repo fresh)"
  run "$r" plan --repo "$r"
  check "plan on an empty repo exits 0 with state absent" test "$RC" = 0 -a "$(printf '%s' "$OUT" | j 'd["state"]')" = absent
  check "plan wrote nothing (decline leaves no .omp)" test ! -e "$r/.omp"
  id="$(plan_id)"
  check "the plan itself says runtime unconfirmed" test "$(printf '%s' "$OUT" | j 'd["runtime"]')" = unconfirmed
  check "plan prints the diff it would write" test "$(printf '%s' "$OUT" | j '"+    merge: patch" in d["diff"]')" = True
  run "$r" apply --repo "$r" --plan-id "$id"
  check "apply creates the file" test "$RC" = 0 -a -f "$r/.omp/config.yml"
  check "the file is exactly the three-key block" test "$(cat "$r/.omp/config.yml"; printf x)" = "${BLOCK}x"
  run "$r" plan --repo "$r"
  check "a repeated plan is aligned and writes nothing" test "$(printf '%s' "$OUT" | j 'd["state"]+d["action"]')" = alignednone
  before="$(cat "$r/.omp/config.yml")"
  run "$r" apply --repo "$r" --plan-id "$id"
  check "a repeated apply exits 5 (nothing to do)" test "$RC" = 5
  after="$(cat "$r/.omp/config.yml")"
  check "a repeated apply leaves the file byte-identical" test "$before" = "$after"
  run "$r" verify --repo "$r"
  check "verify passes on the written file" test "$RC" = 0
  check "verify reports runtime unconfirmed, never confirmed" test "$(printf '%s' "$OUT" | j 'd["runtime"]')" = unconfirmed

  fi
  if want refresh; then
  echo "--- refresh into an existing file"
  r="$(new_repo refresh)"
  mkdir -p "$r/.omp"
  printf '# keep me\nui: dark\n\ntask:\n    other: 1\n    # why\n    isolation:\n        apply: false # chosen\nz: 1\n' >"$r/.omp/config.yml"
  run "$r" plan --repo "$r"
  check "partial file is needs-keys" test "$(printf '%s' "$OUT" | j 'd["state"]')" = needs-keys
  id="$(plan_id)"
  run "$r" apply --repo "$r" --plan-id "$id"
  want=$'# keep me\nui: dark\n\ntask:\n    other: 1\n    # why\n    isolation:\n        apply: false # chosen\n        enabled: true\n        merge: patch\nz: 1\n'
  check "only missing keys inserted, comments and indentation kept" test "$(cat "$r/.omp/config.yml"; printf x)" = "${want}x"
  r="$(new_repo refresh2)"
  mkdir -p "$r/.omp"
  printf 'ui: dark\ntask:\n  other: 1\n' >"$r/.omp/config.yml"
  run "$r" plan --repo "$r"; id="$(plan_id)"
  run "$r" apply --repo "$r" --plan-id "$id"
  check "isolation block is appended under an existing task block" test "$(cat "$r/.omp/config.yml"; printf x)" = "$(printf 'ui: dark\ntask:\n  other: 1\n  isolation:\n    enabled: true\n    apply: false\n    merge: patch\nx')"
  r="$(new_repo refresh3)"
  mkdir -p "$r/.omp"
  printf 'ui: dark' >"$r/.omp/config.yml"
  run "$r" plan --repo "$r"; id="$(plan_id)"
  run "$r" apply --repo "$r" --plan-id "$id"
  check "no trailing newline on the old file: block appended after it" test "$(cat "$r/.omp/config.yml"; printf x)" = "$(printf 'ui: dark\ntask:\n  isolation:\n    enabled: true\n    apply: false\n    merge: patch\nx')"

  fi
  if want overrides; then
  r="$(new_repo refresh4)"
  mkdir -p "$r/.omp"
  printf 'ui: dark\ntask:\n  # none yet\nz: 1\n' >"$r/.omp/config.yml"
  run "$r" plan --repo "$r"; id="$(plan_id)"
  run "$r" apply --repo "$r" --plan-id "$id"
  check "an empty task block receives the isolation block as its first child" test "$(cat "$r/.omp/config.yml"; printf x)" = "$(printf 'ui: dark\ntask:\n  isolation:\n    enabled: true\n    apply: false\n    merge: patch\n  # none yet\nz: 1\nx')"
  r="$(new_repo refresh5)"
  mkdir -p "$r/.omp"
  printf 'task:\n    isolation:\nz: 1\n' >"$r/.omp/config.yml"
  run "$r" plan --repo "$r"; id="$(plan_id)"
  run "$r" apply --repo "$r" --plan-id "$id"
  check "an empty isolation block receives the three keys at twice its indent" test "$(cat "$r/.omp/config.yml"; printf x)" = "$(printf 'task:\n    isolation:\n        enabled: true\n        apply: false\n        merge: patch\nz: 1\nx')"
  echo "--- explicit overrides are never overwritten"
  for kv in 'enabled: false' 'apply: true' 'merge: branch'; do
    r="$(new_repo "ov-${kv%%:*}")"
    mkdir -p "$r/.omp"
    printf 'task:\n  isolation:\n    %s\n' "$kv" >"$r/.omp/config.yml"
    before="$(cat "$r/.omp/config.yml")"
    run "$r" plan --repo "$r"
    check "$kv is a conflict" test "$(printf '%s' "$OUT" | j 'd["state"]')" = conflict
    check "$kv names the key" test "$(printf '%s' "$OUT" | j 'd["conflicts"][0]["key"]')" = "${kv%%:*}"
    run "$r" apply --repo "$r" --plan-id anything
    check "$kv: apply refuses with exit 4" test "$RC" = 4
    check "$kv: file untouched, no partial insert" test "$(cat "$r/.omp/config.yml")" = "$before"
  done

  fi
  if want reads; then
  echo "--- effective reads: configured is not runtime-confirmed"
  r="$(new_repo reads)"
  run "$r" plan --repo "$r"; id="$(plan_id)"
  run "$r" apply --repo "$r" --plan-id "$id"
  : >"$SCRATCH/omp.log"
  run "$r" verify --repo "$r"
  check "verify made exactly three omp config get reads" test "$(grep -c '^get task.isolation.' "$SCRATCH/omp.log")" = 3
  check "fake omp agrees: effective matches" test "$(printf '%s' "$OUT" | j 'd["effective"]')" = matches
  check "agreeing reads still say runtime unconfirmed" test "$(printf '%s' "$OUT" | j 'd["runtime"]')" = unconfirmed
  FAKE_OMP_MODE=lie run "$r" verify --repo "$r"
  check "reads that contradict the file (apply and merge differ): verify exits 1" test "$RC" = 1
  check "contradicting reads are effective=differs" test "$(printf '%s' "$OUT" | j 'd["effective"]')" = differs
  check "contradicting reads: runtime stays unconfirmed" test "$(printf '%s' "$OUT" | j 'd["runtime"]')" = unconfirmed
  FAKE_OMP_MODE=fail run "$r" verify --repo "$r"
  check "a failing omp read is unread, not matches" test "$(printf '%s' "$OUT" | j 'd["effective"]')" = unread
  check "a failing omp read: runtime stays unconfirmed" test "$(printf '%s' "$OUT" | j 'd["runtime"]')" = unconfirmed
  r2="$(new_repo reads2)"
  mkdir -p "$r2/.omp"; printf 'task:\n  isolation:\n    enabled: true\n    apply: false\n    merge: patch\n' >"$r2/.omp/config.yml"
  cat >"$SCRATCH/disagree-omp" <<'D'
#!/usr/bin/env bash
printf 'garbage\n'
D
  chmod +x "$SCRATCH/disagree-omp"
  OMP_BIN="$SCRATCH/disagree-omp" run "$r2" verify --repo "$r2"
  check "effective values that disagree make verify exit 1" test "$RC" = 1 -a "$(printf '%s' "$OUT" | j 'd["effective"]')" = differs
  check "disagreeing reads: runtime stays unconfirmed" test "$(printf '%s' "$OUT" | j 'd["runtime"]')" = unconfirmed
  OMP_BIN="$SCRATCH/no-such-omp" run "$r2" verify --repo "$r2"
  check "missing omp: file verified, effective unread, exit 0" test "$RC" = 0 -a "$(printf '%s' "$OUT" | j 'd["effective"]')" = unread
  check "missing omp: runtime stays unconfirmed" test "$(printf '%s' "$OUT" | j 'd["runtime"]')" = unconfirmed
  OMP_BIN="$SCRATCH/no-such-omp" run "$r2" plan --repo "$r2"
  check "missing omp reported in the plan" test "$(printf '%s' "$OUT" | j 'd["omp"]["present"]')" = False

  fi
  echo "--- malformed or unsupported input is reported and never rewritten"
  i=0
  while IFS= read -r case_name; do
    want "$case_name" || continue
    i=$((i + 1))
    r="$(new_repo "bad$i")"
    mkdir -p "$r/.omp"
    case "$case_name" in
      crlf)        printf 'ui: dark\r\n' ;;
      tab)         printf 'task:\n\tisolation:\n' ;;
      flow)        printf 'task: {isolation: {enabled: true}}\n' ;;
      dotted)      printf 'task.isolation.enabled: true\n' ;;
      duptask)     printf 'task:\n  a: 1\ntask:\n  b: 2\n' ;;
      dupiso)      printf 'task:\n  isolation:\n    enabled: true\n  isolation:\n    apply: false\n' ;;
      scalar)      printf 'task:\n  note: |\n    text\n    # lit\n' ;;
      scalar2)     printf 'task:\n  isolation:\n    enabled: true\n  doc: >-\n    folded\n' ;;
      tagscalar)   printf 'task:\n  note: !!str |\n    text\n    # lit\n' ;;
      anchscalar)  printf 'task:\n  note: &a >-\n    text\n    # lit\n' ;;
      listscalar)  printf 'task:\n  notes:\n    - |\n      text\n      # lit\n' ;;
      dquote)      printf 'task:\n  note: "first\n    # second"\n' ;;
      squote)      printf "task:\n  note: 'first\n    # second'\n" ;;
      flowopen)    printf 'task:\n  note: [a,\n    b]\n' ;;
      dupkey)      printf 'task:\n  isolation:\n    enabled: true\n    enabled: true\n' ;;
      badvalue)    printf 'task:\n  isolation:\n    enabled: yes\n' ;;
      quoted)      printf 'task:\n  isolation:\n    enabled: "true"\n' ;;
      novalue)     printf 'task:\n  isolation:\n    enabled:\n' ;;
      seq)         printf -- '- a\n- b\n' ;;
      docmark)     printf -- '---\nui: dark\n' ;;
      mergekey)    printf 'ui: dark\n<<: {x: 1}\n' ;;
      bom)         printf '\xef\xbb\xbfui: dark\n' ;;
      badutf8)     printf 'ui: \xff\xfe\n' ;;
      nested)      printf 'task:\n  isolation:\n    enabled:\n      deep: 1\n' ;;
      isovalue)    printf 'task:\n  isolation: false\n' ;;
      isoflow)     printf 'task:\n  isolation: {enabled: true}\n' ;;
      taskvalue)   printf 'task: null\n' ;;
      taskseq)     printf 'task:\n  - a\n' ;;
      isodotted)   printf 'task:\n  isolation.enabled: true\n' ;;
      oddtop)      printf 'my key: 1\n' ;;
      dedent)      printf 'task:\n    isolation:\n        enabled: true\n  stray: 1\n' ;;
      anchkey)     printf 'task:\n  other:\n    &k key: |\n      text\n      # lit\n' ;;
      tagkey)      printf 'task:\n  other:\n    !!str key: |\n      text\n      # lit\n' ;;
      colonkey)    printf 'task:\n  other:\n    a:b: |\n      text\n      # lit\n' ;;
      dashkey)     printf 'task:\n  other:\n    -foo: |\n      text\n      # lit\n' ;;
      qmarkkey)    printf 'task:\n  other:\n    ?foo: |\n      text\n      # lit\n' ;;
      explicitkey) printf 'task:\n  other:\n    ? key\n    : |\n      text\n      # lit\n' ;;
      barecomplex) printf 'task:\n  other:\n    ? |\n      text\n      # lit\n' ;;
      pctkey)      printf 'task:\n  other:\n    %%k: |\n      text\n      # lit\n' ;;
      dqkeyesc)    printf 'task:\n  other:\n    "a\\"b": |\n      text\n      # lit\n' ;;
      sqkeydbl)    printf "task:\n  other:\n    'it''s': |\n      text\n      # lit\n" ;;
      qkeyspace)   printf 'task:\n  other:\n    "k" : |\n      text\n      # lit\n' ;;
      flowkey)     printf 'task:\n  other:\n    [a]: |\n      text\n      # lit\n' ;;
      tabsep)      printf 'task:\n  other:\n    note:\t|\n      text\n      # lit\n' ;;
      listanch)    printf 'task:\n  other:\n    - &a key: |\n        text\n        # lit\n' ;;
      aliaskey)    printf 'task:\n  base: &a k\n  other:\n    *a : |\n      text\n      # lit\n' ;;
      isonest)     printf 'task:\n  isolation:\n    enabled: true\n    extra:\n      &k key: |\n        text\n        # lit\n' ;;
      anchkeydq)   printf 'task:\n  other:\n    &k key: "first\n      # second"\n' ;;
      colonkeydq)  printf 'task:\n  other:\n    a:b: "first\n      # second"\n' ;;
      tabsepdq)    printf 'task:\n  other:\n    note:\t"first\n      # second"\n' ;;
      dqescopen)   printf 'task:\n  note: "a \\"\n    # b"\n' ;;
      sqescopen)   printf "task:\n  note: 'it''s\n    # b'\n" ;;
      ownblock)    printf 'task:\n  note:\n    |\n    text\n    # lit\n' ;;
      flowhash)    printf 'task:\n  note: [a,# ]\n    b]\n' ;;
      flowquote)   printf 'task:\n  note: [a",["]\n    # x"]]\n' ;;
      plaincolon)  printf 'task:\n  other:\n    a: b: |\n      text\n' ;;
      topdq)       printf 'note: "first\ntask:\n  other: 1\n# end"\n' ;;
      otherdq)     printf 'other:\n  note: "first\ntask:\n  x: 1\n# end"\n' ;;
      topblock)    printf 'note: |\n  text' ;;
      nbsp)        printf 'task:\n  other:\n    \302\240#k: |\n      text\n      # lit\n' ;;
      nel)         printf 'task:\n  other:\n    k: |\302\205      text\n      # lit\n' ;;
      linesep)     printf 'task:\n  other:\n    k: x\342\200\250    # lit\n' ;;
      tabcomment)  printf 'task:\n  note:\n    just text\n    \t# c\n' ;;
      indentroot)  printf '  ui: dark\n  task:\n    other: 1\n' ;;
      flowdqopen)  printf 'task:\n  note: [a, "b]\n  # x\n  # y"]\n' ;;
      flowsqopen)  printf "task:\n  note: [a, 'b]\n  # x\n  # y']\n" ;;
      nul)         printf 'ui: dark\000\ntask:\n  other: 1\n' ;;
      taskoddkey)  printf 'task:\n  isolation :\n    enabled: false\n' ;;
      isooddkey)   printf 'task:\n  isolation:\n    enabled : false\n' ;;
      isocont)     printf 'task:\n  isolation:\n    enabled: true\n      more\n    apply: false\n    merge: patch\n' ;;
      isoseq)      printf 'task:\n  isolation:\n    - a\n' ;;
      isodedent)   printf 'task:\n  isolation:\n      enabled: true\n    stray: 1\n' ;;
      flowcolonq)  printf 'task:\n  note: [a:"b, "c]\n  # x\n  # y"]\n' ;;
      hashkey)     printf 'task:\n  other:\n    a#b: |\n      text\n      # lit\n' ;;
      hiddeniso)   printf 'task:\n  other:\n    a:b: "x\n  isolation:\n    enabled: true\n    apply: false\n    merge: patch\n  # y"\n' ;;
    esac >"$r/.omp/config.yml"
    before="$(cksum <"$r/.omp/config.yml")"
    run "$r" plan --repo "$r"
    check "$case_name: state unsupported with a reason" test "$(printf '%s' "$OUT" | j 'd["state"]')" = unsupported -a -n "$(printf '%s' "$OUT" | j 'd["reason"]')"
    run "$r" apply --repo "$r" --plan-id anything
    check "$case_name: apply refuses (exit 4)" test "$RC" = 4
    check "$case_name: file byte-identical" test "$(cksum <"$r/.omp/config.yml")" = "$before"
    OMP_BIN="$SCRATCH/no-such-omp" run "$r" verify --repo "$r"
    check "$case_name: verify does not pass, configured=false" test "$RC" = 1 -a "$(printf '%s' "$OUT" | j 'd["configured"]')" = False
  done <<'CASES'
crlf
tab
flow
dotted
duptask
dupiso
scalar
scalar2
tagscalar
anchscalar
listscalar
dquote
squote
flowopen
dupkey
badvalue
quoted
novalue
seq
docmark
mergekey
bom
badutf8
nested
isovalue
isoflow
taskvalue
taskseq
isodotted
oddtop
dedent
anchkey
tagkey
colonkey
dashkey
qmarkkey
explicitkey
barecomplex
pctkey
dqkeyesc
sqkeydbl
qkeyspace
flowkey
tabsep
listanch
aliaskey
isonest
anchkeydq
colonkeydq
tabsepdq
dqescopen
sqescopen
ownblock
flowhash
flowquote
plaincolon
topdq
otherdq
topblock
nbsp
nel
linesep
tabcomment
indentroot
hiddeniso
flowdqopen
flowsqopen
nul
taskoddkey
isooddkey
isocont
isoseq
isodedent
flowcolonq
hashkey
CASES

  echo "--- shapes that look risky but are safe to edit"
  ISO2=$'  isolation:\n    enabled: true\n    apply: false\n    merge: patch\n'
  i=0
  while IFS= read -r case_name; do
    want "$case_name" || continue
    i=$((i + 1))
    r="$(new_repo "safe$i")"
    mkdir -p "$r/.omp"
    tailc=""
    case "$case_name" in
      commentonly) printf 'task:\n  # note: |\n  other: 1\n' ;;
      closeddq)    printf 'task:\n  note: "a # b: |"\n' ;;
      closedsq)    printf "task:\n  note: 'it''s |'\n" ;;
      dqesc)       printf 'task:\n  note: "a \\" b" # c\n' ;;
      flowclosed)  printf 'task:\n  tags: [a, "b]"]\n  m: {x: 1}\n' ;;
      plainmulti)  printf 'task:\n  note: first\n    second\n' ;;
      plainlist)   printf 'task:\n  agents:\n    - explore\n    - "plan"\n    -\n      name: x/y:z\n' ;;
      seqmap)      printf 'task:\n  agents:\n    - name: a\n      tags: [1, 2] # c\n' ;;
      ownline)     printf 'task:\n  note:\n    just text # c\n' ;;
      trailing)    printf 'task:\n  note: first\n    second\n'; tailc=$'  # tail\n\n' ;;
    esac >"$r/.omp/config.yml"
    before="$(cat "$r/.omp/config.yml"; printf x)"; before="${before%x}"
    printf '%s' "$tailc" >>"$r/.omp/config.yml"
    run "$r" plan --repo "$r"
    check "$case_name: still editable (needs-keys)" test "$(printf '%s' "$OUT" | j 'd["state"]')" = needs-keys
    id="$(plan_id)"
    run "$r" apply --repo "$r" --plan-id "$id"
    check "$case_name: every original line intact, the keys after the last content line" test "$(cat "$r/.omp/config.yml"; printf x)" = "${before}${ISO2}${tailc}x"
  done <<'SAFE'
commentonly
closeddq
closedsq
dqesc
flowclosed
plainmulti
plainlist
seqmap
ownline
trailing
SAFE

  if want sym; then
  r="$(new_repo symfile)"
  mkdir -p "$r/.omp"; printf 'task:\n' >"$SCRATCH/side/elsewhere.yml"; ln -s "$SCRATCH/side/elsewhere.yml" "$r/.omp/config.yml"
  run "$r" plan --repo "$r"
  check "a symlinked config.yml is unsupported" test "$(printf '%s' "$OUT" | j 'd["state"]')" = unsupported
  r="$(new_repo symdir)"
  mkdir -p "$SCRATCH/side/elsedir"; ln -s "$SCRATCH/side/elsedir" "$r/.omp"
  run "$r" plan --repo "$r"
  check "a symlinked .omp is unsupported" test "$(printf '%s' "$OUT" | j 'd["state"]')" = unsupported
  run "$r" apply --repo "$r" --plan-id anything
  check "a symlinked .omp: apply refuses and writes nothing outside" test "$RC" = 4 -a -z "$(ls -A "$SCRATCH/side/elsedir")"

  fi
  if want layers; then
  echo "--- other layers omp reads"
  r="$(new_repo layer)"
  mkdir -p "$r/.omp" "$r/.claude"
  printf '{"task":{"isolation":{"enabled":false}}}\n' >"$r/.claude/settings.json"
  run "$r" plan --repo "$r"
  check "a disagreeing .claude/settings.json is a layer-conflict" test "$(printf '%s' "$OUT" | j 'd["state"]')" = layer-conflict
  run "$r" apply --repo "$r" --plan-id anything
  check "layer-conflict: apply refuses and writes no file" test "$RC" = 4 -a ! -e "$r/.omp/config.yml"
  printf '{"task.isolation.merge":"branch"}\n' >"$r/.omp/settings.json"
  printf '{}\n' >"$r/.claude/settings.json"
  run "$r" plan --repo "$r"
  check "a flat dotted JSON key that disagrees is a layer-conflict" test "$(printf '%s' "$OUT" | j 'd["state"]')" = layer-conflict
  printf '{"task":{"isolation":{"enabled":true,"apply":false,"merge":"patch"}}}\n' >"$r/.omp/settings.json"
  run "$r" plan --repo "$r"
  check "an agreeing layer does not block" test "$(printf '%s' "$OUT" | j 'd["state"]')" = absent
  check "an agreeing layer is reported" test "$(printf '%s' "$OUT" | j 'len(d["layers"]["same"])')" = 3
  printf '{ not json\n' >"$r/.claude/settings.json"
  run "$r" plan --repo "$r"
  check "an unreadable layer is layer-unreadable" test "$(printf '%s' "$OUT" | j 'd["state"]')" = layer-unreadable
  run "$r" apply --repo "$r" --plan-id anything
  check "layer-unreadable: apply refuses (exit 4)" test "$RC" = 4

  fi
  if want tracking; then
  echo "--- tracking choice"
  r="$(new_repo trk-local)"
  run "$r" plan --repo "$r" --tracking local
  id="$(plan_id)"
  check "local plan carries an exclude action" test "$(printf '%s' "$OUT" | j 'd["tracking"]["action"]')" = exclude
  run "$r" apply --repo "$r" --plan-id "$id" --tracking local
  check "local apply exits 0" test "$RC" = 0
  check "the file is ignored locally" git -C "$r" check-ignore -q .omp/config.yml
  check "git status shows no untracked file" test -z "$(git -C "$r" status --porcelain)"
  check "exactly one exclude line" test "$(grep -c '^/.omp/config.yml$' "$r/.git/info/exclude")" = 1
  run "$r" plan --repo "$r" --tracking local
  check "a repeated local plan is aligned and does nothing" test "$(printf '%s' "$OUT" | j 'd["state"]+d["action"]')" = alignednone
  run "$r" apply --repo "$r" --plan-id "$id" --tracking local
  check "a repeated local apply is a no-op" test "$RC" = 5 -a "$(grep -c '^/.omp/config.yml$' "$r/.git/info/exclude")" = 1
  r="$(new_repo trk-ign)"
  printf '.omp/\n' >"$r/.gitignore"
  run "$r" plan --repo "$r" --tracking committed
  check "committed target over an ignore rule is blocked, naming the rule" test "$(printf '%s' "$OUT" | j 'd["state"]')" = blocked -a "$(printf '%s' "$OUT" | j '".gitignore" in d["reason"]')" = True
  run "$r" apply --repo "$r" --plan-id anything --tracking committed
  check "blocked: apply refuses and the ignore file is untouched" test "$RC" = 4 -a "$(cat "$r/.gitignore")" = ".omp/"
  r="$(new_repo trk-tracked)"
  mkdir -p "$r/.omp"; printf '%s' "$BLOCK" >"$r/.omp/config.yml"
  git -C "$r" add .omp/config.yml
  run "$r" plan --repo "$r" --tracking local
  check "tracked file with target local: noted, no exclude action" test "$(printf '%s' "$OUT" | j 'd["tracking"]["action"]')" = none -a -n "$(printf '%s' "$OUT" | j 'd["tracking"]["note"]')"

  fi
  if want stale; then
  echo "--- stale plan, usage, probes, write failure"
  r="$(new_repo stale)"
  run "$r" plan --repo "$r"; id="$(plan_id)"
  mkdir -p "$r/.omp"; printf 'task:\n  other: 1\n' >"$r/.omp/config.yml"
  run "$r" apply --repo "$r" --plan-id "$id"
  check "the repo changed after the plan: stale plan-id exits 3" test "$RC" = 3
  check "stale plan wrote nothing" test "$(cat "$r/.omp/config.yml")" = "$(printf 'task:\n  other: 1')"
  run "$r" apply --repo "$r"
  check "apply without --plan-id exits 64" test "$RC" = 64
  run "$r" plan --repo "$r" --bogus x
  check "an unknown argument exits 64" test "$RC" = 64
  run "$r" plan --repo "$r" --tracking sideways
  check "a bad tracking target exits 64" test "$RC" = 64
  run "$SCRATCH" plan --repo "$SCRATCH/home"
  check "not a git repo exits 2" test "$RC" = 2
  if [ "$(id -u)" != 0 ]; then
    r="$(new_repo rofail)"
    mkdir -p "$r/.omp"; chmod 555 "$r/.omp"
    run "$r" plan --repo "$r"; id="$(plan_id)"
    run "$r" apply --repo "$r" --plan-id "$id"
    chmod 755 "$r/.omp"
    check "an unwritable .omp exits 6 and leaves no temp file" test "$RC" = 6 -a -z "$(ls -A "$r/.omp")"
  else
    ok "write-failure case skipped as root"
  fi

  fi
  if want emptyfile; then
  echo "--- empty file, verify on an unconfigured repo, tracking switch, tool failures"
  r="$(new_repo emptyfile)"
  mkdir -p "$r/.omp"; : >"$r/.omp/config.yml"
  run "$r" plan --repo "$r"; id="$(plan_id)"
  check "a zero-byte config.yml is planned as absent" test "$(printf '%s' "$OUT" | j 'd["state"]')" = absent
  run "$r" apply --repo "$r" --plan-id "$id"
  check "a zero-byte file receives exactly the block" test "$RC" = 0 -a "$(cat "$r/.omp/config.yml"; printf x)" = "${BLOCK}x"
  fi
  if want unconf; then
  r="$(new_repo unconf)"
  run "$r" verify --repo "$r"
  check "verify on an unconfigured repo exits 1" test "$RC" = 1
  check "verify reports configured=false" test "$(printf '%s' "$OUT" | j 'd["configured"]')" = False

  fi
  if want switch; then
  r="$(new_repo switch)"
  run "$r" plan --repo "$r" --tracking local; id="$(plan_id)"
  run "$r" apply --repo "$r" --plan-id "$id" --tracking local
  run "$r" plan --repo "$r" --tracking committed
  check "local then committed: plan is blocked, not aligned" test "$(printf '%s' "$OUT" | j 'd["state"]')" = blocked
  check "the block names the script's own exclude rule" test "$(printf '%s' "$OUT" | j '"info/exclude" in d["reason"]')" = True
  run "$r" verify --repo "$r" --tracking committed
  check "local then committed: verify does not pass" test "$RC" = 1
  run "$r" apply --repo "$r" --plan-id anything --tracking committed
  check "local then committed: apply refuses (exit 4)" test "$RC" = 4
  run "$r" plan --repo "$r" --tracking local
  check "the same file is still aligned for target local" test "$(printf '%s' "$OUT" | j 'd["state"]')" = aligned

  fi
  if want nopython; then
  # Python 3 missing: a PATH with no python3, bash by absolute path
  mkdir -p "$SCRATCH/nopy"
  r="$(new_repo nopython)"
  RUN_PATH="$SCRATCH/nopy" RUN_BASH="$(command -v bash)" run "$r" plan --repo "$r"
  check "no python3 on PATH exits 64" test "$RC" = 64
  check "no python3: the reason says Python 3 is required" test "$(printf '%s' "$OUT" | j '"Python 3" in d["reason"]')" = True

  fi
  if want gitfail; then
  # git probe failures: a wrapper that fails one subcommand and runs the real git otherwise
  REAL_GIT="$(command -v git)"
  for fail in check-ignore --git-path; do
    mkdir -p "$SCRATCH/fakegit-$fail"
    cat >"$SCRATCH/fakegit-$fail/git" <<FG
#!/usr/bin/env bash
for a in "\$@"; do [ "\$a" = "$fail" ] && { echo "fake failure" >&2; exit 128; }; done
exec "$REAL_GIT" "\$@"
FG
    chmod +x "$SCRATCH/fakegit-$fail/git"
    r="$(new_repo "gitfail$fail")"
    if [ "$fail" = check-ignore ]; then
      RUN_PATH="$SCRATCH/fakegit-$fail:$PATH" run "$r" plan --repo "$r" --tracking local
      check "git $fail failing exits 2" test "$RC" = 2
      check "git $fail failing wrote nothing" test ! -e "$r/.omp"
    else
      # rev-parse --git-path is only reached by apply's exclude step: plan with the real git first
      run "$r" plan --repo "$r" --tracking local; id="$(plan_id)"
      RUN_PATH="$SCRATCH/fakegit-$fail:$PATH" run "$r" apply --repo "$r" --plan-id "$id" --tracking local
      check "git $fail failing exits 2" test "$RC" = 2
      check "git $fail failing wrote no exclude line" test ! -s "$r/.git/info/exclude" -o -z "$(grep -c '^/.omp' "$r/.git/info/exclude" | grep -v '^0$')"
    fi
  done

  fi
  if want exclude; then
  # info/exclude write failures (config.yml already written, then the exclude step fails)
  r="$(new_repo exsym)"
  run "$r" plan --repo "$r" --tracking local; id="$(plan_id)"
  mkdir -p "$r/.git/info"; rm -f "$r/.git/info/exclude"; : >"$SCRATCH/side/real-exclude"; ln -s "$SCRATCH/side/real-exclude" "$r/.git/info/exclude"
  run "$r" apply --repo "$r" --plan-id "$id" --tracking local
  check "a symlinked info/exclude: apply exits 6" test "$RC" = 6
  check "a symlinked info/exclude: nothing written through the link" test ! -s "$SCRATCH/side/real-exclude"
  if [ "$(id -u)" != 0 ]; then
    r="$(new_repo exro)"
    run "$r" plan --repo "$r" --tracking local; id="$(plan_id)"
    chmod 444 "$r/.git/info/exclude"
    run "$r" apply --repo "$r" --plan-id "$id" --tracking local
    chmod 644 "$r/.git/info/exclude"
    check "a read-only info/exclude: apply exits 6" test "$RC" = 6
  else
    ok "read-only exclude case skipped as root"
  fi
  r="$(new_repo exdir)"
  run "$r" plan --repo "$r" --tracking local; id="$(plan_id)"
  rm -f "$r/.git/info/exclude"; mkdir "$r/.git/info/exclude"
  run "$r" apply --repo "$r" --plan-id "$id" --tracking local
  check "an info/exclude directory is git's own refusal: exit 2, never a write" test "$RC" = 2

  fi
  if want offer; then
  echo "--- a recorded decline: decline-then-refresh, decline-then-opt-in"
  DEC=$'---\nmax_in_flight: 2\nparallel_isolation: declined\n---\n\n## extra-sequencing\n'
  r="$(new_repo offer0)"
  run "$r" offer --repo "$r"
  check "no record, omp present: recorded none, recommend yes" test "$RC" = 0 -a "$(printf '%s' "$OUT" | j 'd["recorded"]+d["recommend"]')" = noneyes
  OMP_BIN="$SCRATCH/no-such-omp" run "$r" offer --repo "$r"
  check "no record, no omp, no .omp: recommend no (the operator may still opt in)" test "$(printf '%s' "$OUT" | j 'd["recommend"]')" = no
  r="$(new_repo offer1)"
  mkdir -p "$r/.claude/sassy-dog"; printf '%s' "$DEC" >"$r/.claude/sassy-dog/take-it.md"
  before="$(cksum <"$r/.claude/sassy-dog/take-it.md")"
  run "$r" offer --repo "$r"
  check "recorded decline is read from take-it.md" test "$(printf '%s' "$OUT" | j 'd["recorded"]+"|"+",".join(d["sources"])')" = "declined|.claude/sassy-dog/take-it.md"
  check "a recorded decline recommends no even with omp present" test "$(printf '%s' "$OUT" | j 'd["recommend"]')" = no
  check "a recorded decline asks for no new record" test "$(printf '%s' "$OUT" | j 'str(d["record_decline"])')" = False
  check "a recorded decline is not configured: state stays absent, nothing written" test "$(printf '%s' "$OUT" | j 'd["state"]')" = absent -a ! -e "$r/.omp"
  check "offer never rewrites the config file" test "$(cksum <"$r/.claude/sassy-dog/take-it.md")" = "$before"
  run "$r" offer --repo "$r"
  check "decline-then-refresh: a second read gives the same answer" test "$(printf '%s' "$OUT" | j 'd["recorded"]+d["recommend"]')" = declinedno
  run "$r" verify --repo "$r"
  check "a recorded decline never passes verify" test "$RC" = 1 -a "$(printf '%s' "$OUT" | j 'd["configured"]')" = False
  run "$r" plan --repo "$r"; id="$(plan_id)"
  check "the plan still offers the write beside a record" test "$(printf '%s' "$OUT" | j 'd["state"]+d["action"]')" = absentwrite
  run "$r" apply --repo "$r" --plan-id "$id"
  check "decline-then-opt-in: apply writes the three keys despite the record" test "$RC" = 0 -a "$(cat "$r/.omp/config.yml"; printf x)" = "${BLOCK}x"
  run "$r" offer --repo "$r"
  check "after opting in the record is stale and the file wins" test "$(printf '%s' "$OUT" | j 'str(d["stale_record"])+d["state"]+d["recommend"]')" = Truealignednone
  check "the stale record is still reported as the sources that carry it" test "$(printf '%s' "$OUT" | j 'len(d["sources"])')" = 1
  r="$(new_repo offer2)"
  mkdir -p "$r/.claude/sassy-dog"; printf '%s' "$DEC" >"$r/.claude/sassy-dog/dispatch-ready.md"
  run "$r" offer --repo "$r"
  check "a record in dispatch-ready.md counts too" test "$(printf '%s' "$OUT" | j 'd["recorded"]+d["recommend"]')" = declinedno
  r="$(new_repo offer3)"
  mkdir -p "$r/.claude/sassy-dog"
  printf -- '---\nmax_in_flight: 2\n---\n\nparallel_isolation: declined\n' >"$r/.claude/sassy-dog/take-it.md"
  run "$r" offer --repo "$r"
  check "a body line that spells the key is not a record" test "$(printf '%s' "$OUT" | j 'd["recorded"]+d["recommend"]')" = noneyes
  for v in maybe true '"declined"' ''; do
    r="$(new_repo "offer-odd-$v")"
    mkdir -p "$r/.claude/sassy-dog"; printf -- '---\nparallel_isolation: %s\n---\n' "$v" >"$r/.claude/sassy-dog/take-it.md"
    run "$r" offer --repo "$r"
    check "value [$v] is unrecognized and records no decline" test "$(printf '%s' "$OUT" | j 'd["recorded"]+d["recommend"]')" = unrecognizedyes
  done
  r="$(new_repo offer4)"
  mkdir -p "$r/.claude/sassy-dog"; printf -- '---\nparallel_isolation: declined # operator said no\n---\n' >"$r/.claude/sassy-dog/take-it.md"
  run "$r" offer --repo "$r"
  check "a trailing comment after declined still records it" test "$(printf '%s' "$OUT" | j 'd["recorded"]')" = declined
  r="$(new_repo offer5)"
  mkdir -p "$r/.claude/sassy-dog" "$r/.omp"; printf '%s' "$DEC" >"$r/.claude/sassy-dog/take-it.md"
  printf 'task:\n  isolation:\n    enabled: false\n' >"$r/.omp/config.yml"
  run "$r" offer --repo "$r"
  check "an explicit enabled: false is a conflict: nothing offered, record or not" test "$(printf '%s' "$OUT" | j 'd["state"]+d["recommend"]')" = conflictnone
  r="$(new_repo offer6)"
  mkdir -p "$r/.claude/sassy-dog"; printf '%s' "$DEC" >"$SCRATCH/side/real-take-it.md"; ln -s "$SCRATCH/side/real-take-it.md" "$r/.claude/sassy-dog/take-it.md"
  run "$r" offer --repo "$r"
  check "a symlinked config file records nothing" test "$(printf '%s' "$OUT" | j 'd["recorded"]')" = none
  r="$(new_repo offer7)"
  mkdir -p "$r/.claude/sassy-dog"
  printf -- '---\nparallel_isolation: maybe\n---\n' >"$r/.claude/sassy-dog/take-it.md"; printf '%s' "$DEC" >"$r/.claude/sassy-dog/dispatch-ready.md"
  run "$r" offer --repo "$r"
  check "take-it.md is the one home: dispatch-ready.md is not read beside it (deleting the line re-offers)" test "$(printf '%s' "$OUT" | j 'd["recorded"]+d["recommend"]+str(len(d["sources"]))')" = unrecognizedyes1
  r="$(new_repo offer8)"
  mkdir -p "$r/.claude/sassy-dog"; ln -s "$SCRATCH/side/real-take-it.md" "$r/.claude/sassy-dog/take-it.md"; printf '%s' "$DEC" >"$r/.claude/sassy-dog/dispatch-ready.md"
  run "$r" offer --repo "$r"
  check "a symlinked take-it.md still owns the home: dispatch-ready.md is not a fallback for it" test "$(printf '%s' "$OUT" | j 'd["recorded"]')" = none
  for shape in unclosed nofront bom indent body; do
    r="$(new_repo "offer-$shape")"
    mkdir -p "$r/.claude/sassy-dog"
    case "$shape" in
      unclosed) printf -- '---\nmax_in_flight: 2\nparallel_isolation: declined\n' ;;
      nofront)  printf 'max_in_flight: 2\nparallel_isolation: declined\n---\n' ;;
      bom)      printf '\357\273\277---\nparallel_isolation: declined\n---\n' ;;
      indent)   printf -- '---\nnested:\n  parallel_isolation: declined\n---\n' ;;
      body)     printf -- '---\nmax_in_flight: 2\n---\nparallel_isolation: declined\n' ;;
    esac >"$r/.claude/sassy-dog/take-it.md"
    run "$r" offer --repo "$r"
    check "$shape: records nothing, no phantom decline" test "$(printf '%s' "$OUT" | j 'd["recorded"]+d["recommend"]')" = noneyes
  done
  r="$(new_repo offer-crlf)"
  mkdir -p "$r/.claude/sassy-dog"; printf -- '---\r\nmax_in_flight: 2\r\nparallel_isolation: declined\r\n---\r\n' >"$r/.claude/sassy-dog/take-it.md"
  run "$r" offer --repo "$r"
  check "CRLF line endings still record the decline" test "$(printf '%s' "$OUT" | j 'd["recorded"]')" = declined
  r="$(new_repo offer-badutf8)"
  mkdir -p "$r/.claude/sassy-dog"; printf -- '---\nparallel_isolation: declined\n---\n\377\376\n' >"$r/.claude/sassy-dog/take-it.md"
  run "$r" offer --repo "$r"
  check "a non-UTF-8 home is unreadable and fails closed (recommend no)" test "$(printf '%s' "$OUT" | j 'd["recorded"]+d["recommend"]+str(d["record_decline"])')" = unreadablenoFalse
  if [ "$(id -u)" != 0 ]; then
    r="$(new_repo offer-chmod)"
    mkdir -p "$r/.claude/sassy-dog"; printf '%s' "$DEC" >"$r/.claude/sassy-dog/take-it.md"; chmod 000 "$r/.claude/sassy-dog/take-it.md"
    run "$r" offer --repo "$r"
    chmod 644 "$r/.claude/sassy-dog/take-it.md"
    check "an unreadable home fails closed: unreadable, recommend no" test "$(printf '%s' "$OUT" | j 'd["recorded"]+d["recommend"]')" = unreadableno
  else
    ok "unreadable-home case skipped as root"
  fi
  r="$(new_repo offer-rd)"
  run "$r" offer --repo "$r"
  check "a Yes recommendation says a No is to be recorded" test "$(printf '%s' "$OUT" | j 'str(d["record_decline"])')" = True
  OMP_BIN="$SCRATCH/no-such-omp" run "$r" offer --repo "$r"
  check "the default No (omp absent) records no decline" test "$(printf '%s' "$OUT" | j 'd["recommend"]+str(d["record_decline"])')" = noFalse
  run "$r" offer --repo "$r" --tracking sideways
  check "offer with a bad tracking target exits 64" test "$RC" = 64
  run "$SCRATCH" offer --repo "$SCRATCH/home"
  check "offer outside a git repo exits 2" test "$RC" = 2

  fi
  if want profile; then
  echo "--- the operator's profile is never touched"
  check "HOME is still empty" test -z "$(ls -A "$SCRATCH/home")"
  check "omp was only ever asked to config get" test "$(grep -vc '^get task\.isolation\.' "$SCRATCH/omp.log")" = 0
  check "no omp config set sentinel exists" test ! -e "$SCRATCH/set-called"
  fi
  ok "suite finished"
}

echo "== omp-isolation.sh"
ONLY=""
suite "$SCRIPT_REAL"
real_fail=$FAIL
real_pass=$PASS
echo "-- real script: $real_pass ok, $real_fail failed"

# --- the one-home wording gate (prose) ---------------------------------------
echo "--- wording and one-home table"
PASS=0; FAIL=0
REF="$REPO_ROOT/skills/setup-config/references/isolation-settings.md"
check "the reference exists" test -f "$REF"
for h in "Claude Code" "omp" "Codex" "Antigravity CLI" "Pi" "OpenClaw" "Hermes Agent"; do
  check "the table has a row for $h" grep -q "^| \*\*$h" "$REF"
done
check "the reference points at the isolation reference instead of restating its rules" grep -q 'take-it/references/isolation-confirmation.md' "$REF"
check "the reference says nothing is written for a profile-scope harness" grep -q 'operator step' "$REF"
check "setup-config SKILL.md points at the reference" grep -q 'references/isolation-settings.md' "$REPO_ROOT/skills/setup-config/SKILL.md"
check "setup-repo relays the isolation line and does not own it" grep -q 'isolation-settings.md' "$REPO_ROOT/skills/setup-repo/SKILL.md"
check "no SKILL.md or reference runs omp config set in a fenced command" \
  python3 -I - "$REPO_ROOT" <<'PY'
import re, subprocess, sys
root = sys.argv[1]
files = subprocess.run(["git", "-C", root, "ls-files", "skills/setup-config", "skills/setup-repo"],
                       capture_output=True, text=True, check=True).stdout.split()
for f in files:
    if not f.endswith(".md"):
        continue
    txt = open(root + "/" + f, encoding="utf-8").read()
    for blk in re.findall(r"```[a-z]*\n(.*?)```", txt, re.S):
        if re.search(r"\bomp\s+config\s+set\b", blk):
            sys.exit(1)
PY

word_fail=$FAIL

# --- mutation proof -----------------------------------------------------------
echo "--- mutation proof"
PASS=0; FAIL=0
mutant() { # name, python-literal old, python-literal new, the case(s) that must catch it
  local name="$1" old="$2" new="$3" only="${4:-}" m="$SCRATCH/mutant-${1%% *}.sh"
  python3 -I - "$SCRIPT_REAL" "$m" "$old" "$new" <<'PY'
import sys
src, dst, old, new = sys.argv[1:5]
s = open(src, encoding="utf-8").read()
if s.count(old) < 1:
    sys.exit(3)
open(dst, "w", encoding="utf-8").write(s.replace(old, new))
PY
  if [ $? -ne 0 ]; then bad "$name: mutation did not apply"; return; fi
  if [ -z "$only" ]; then bad "$name: names no case to catch it"; return; fi
  chmod +x "$m"
  local f
  f="$( (set +e; ONLY="$only"; suite "$m" >"$SCRATCH/mut.out" 2>&1; echo "$FAIL") | tail -1)" || true
  if [ -n "${MUT_SHOW:-}" ]; then grep FAIL "$SCRATCH/mut.out" | head -4 >&2; fi
  if [ "${f:-0}" -gt 0 ]; then ok "$name: caught by [$only] ($f failures)"; else bad "$name: [$only] passed against the mutant"; fi
}
mutant "M1 conflict overwritten" '    if conflicts:
        return "conflict", found, None, []' '    if False:
        return "conflict", found, None, []' 'overrides'
mutant "M2 CRLF accepted" '    if "\r" in text:' '    if False:' 'crlf'
mutant "M3 layer conflict ignored" 'elif state in ("absent", "needs-keys", "aligned") and c:' 'elif False:' 'layers'
mutant "M4 stale plan-id accepted" 'if plan["plan_id"] != opts["plan-id"]:' 'if False:' 'stale'
mutant "M5 aligned treated as needing keys" '    if not missing:
        return "aligned", found, None, []' '    if not missing:
        return "needs-keys", found, text, []' 'fresh'
mutant "M6 runs omp config set" 'reads["values"][k] = p.stdout.strip()' 'reads["values"][k] = p.stdout.strip(); subprocess.run([exe, "config", "set", "task.isolation." + k, "x"], cwd=repo)' 'reads profile'
mutant "M7 exclude line appended every apply" 'elif not trk["ignored"]:' 'else:' 'tracking'
mutant "M9 committed target ignores an aligned file's ignore rule" 'if state in ("absent", "needs-keys", "aligned") and target == "committed" and trk["ignored"]' 'if state in ("absent", "needs-keys") and target == "committed" and trk["ignored"]' 'switch'
mutant "M10 open value accepted" '        if why:' '        if False:' 'dquote'
mutant "M11 duplicate isolation accepted" '    if len(iso) > 1:' '    if False:' 'dupiso'
mutant "M12 python check dropped" 'if ! command -v python3 >/dev/null 2>&1; then' 'if false; then' 'nopython'
mutant "M13 check-ignore failure read as not ignored" '    elif p.returncode != 1:' '    elif False:' 'gitfail'
mutant "M14 git-path failure ignored" '    if p.returncode != 0:
        out({"result": "error", "reason": "git rev-parse failed: "' '    if False:
        out({"result": "error", "reason": "git rev-parse failed: "' 'gitfail'
mutant "M15 symlinked exclude written through" '            if os.path.islink(ex):' '            if False:' 'exclude'
mutant "M16 verify ignores configured" 'ok = configured and eff != "differs"' 'ok = eff != "differs"' 'badvalue'
mutant "M17 empty file refused" '    if text == "":
        lines = []' '    if text == "":
        raise Unsupported("empty")' 'emptyfile'
mutant "M18 a line the classifier cannot name is accepted" '    if not plain_first(t):
        return "a line that starts with' '    if False:
        return "a line that starts with' 'ownblock'
mutant "M19 a value the classifier cannot name is accepted" '    if not plain_first(v):
        return "a value that starts with' '    if False:
        return "a value that starts with' 'scalar'
mutant "M20 unclosed quote accepted" '            return "a quoted value that does not close on its line"' '            return None' 'dquote'
mutant "M21 a list item is refused" '    while t == "-" or t.startswith("- "):' '    while False:' 'plainlist'
mutant "M22 text after a closed quoted scalar accepted" '        return None if tail_ok(v[j + 1:]) else "text after a closed quoted scalar' '        return None if True else "text after a closed quoted scalar' 'qkeyspace'
mutant "M23 text after a closed flow collection accepted" '        return None if tail_ok(v[j + 1:]) else "text after a closed flow collection"' '        return None if True else "text after a closed flow collection"' 'flowkey'
mutant "M24 a # inside a flow collection is ignored" '        elif ch == "#":
            return -1' '        elif False:
            return -1' 'flowhash'
mutant "M25 a quote that does not start a flow token is accepted" '            if before[-1:] not in ("[", "{", ",") and not (before[-1:] == ":" and s[i - 1] == " "):' '            if False:' 'flowquote'
mutant "M26 a plain value holding a mapping separator is accepted" '            return "a plain value that holds `: `"' '            return None' 'plaincolon'
mutant "M27 the whitespace check is dropped" '    if odd:' '    if False:' 'nbsp'
mutant "M28 an indented root mapping is accepted" '        if indent_of(ln) > 0 and not tops:' '        if False:' 'indentroot'
mutant "M29 only lines under task are classified" '        why = line_shape(ln)' '        why = line_shape(ln) if tops and tops[-1][1] == "task" else None' 'topblock'
mutant "M30 a single-quote escape is not honoured" '            if q == "'"'"'" and s[i + 1:i + 2] == "'"'"'":' '            if False:' 'closedsq'
mutant "M31 a double-quote escape is not honoured" '        if q == '"'"'"'"'"' and s[i] == "\\":' '        if False:' 'dqescopen'
mutant "M32 an unclosed quote inside a flow collection is accepted" '            if j < 0:
                return -1' '            if j < 0:
                j = 0' 'flowdqopen'
mutant "M33 a flow collection that does not close on its line is accepted" '        i += 1
    return -1


def tail_ok' '        i += 1
    return len(s) - 1


def tail_ok' 'flowopen'
mutant "M34 a child of task that is not a plain key line is skipped" '            if not m:
                raise Unsupported("line %d under `task:` is not a plain `key:` line" % (k + 1))' '            if not m:
                continue' 'taskoddkey'
mutant "M35 content nested under one of the three keys is ignored" '            if cur in ALLOWED:
                raise Unsupported("`%s` has nested content" % cur)' '            if False:
                raise Unsupported("`%s` has nested content" % cur)' 'isocont'
mutant "M36 a child of isolation that is not a plain key line is skipped" '        if not m:
            raise Unsupported("line %d under `isolation:` is not a plain `key:` line" % (k + 1))' '        if not m:
            continue' 'isooddkey'
mutant "M37 a quote straight after a colon inside a flow collection starts a token" 'and not (before[-1:] == ":" and s[i - 1] == " "):' 'and not (before[-1:] == ":"):' 'flowcolonq'
mutant "M38 a # with no blank before it ends a key line" '        if t[i] == "#" and t[i - 1] == " ":' '        if t[i] == "#":' 'hashkey'
mutant "M39 a recorded decline is ignored" '            return ("declined" if val == "declined" else "unrecognized"), [rel]' '            return "none", []' 'offer'
mutant "M40 the closing fence is never found" '        if ln.rstrip() == "---":
            break
        body.append(ln)' '        if False:
            break
        body.append(ln)' 'offer'
mutant "M41 a record the file contradicts is not reported stale" '"stale_record": recorded == "declined" and state == "aligned"' '"stale_record": False' 'offer'
mutant "M42 a symlinked config file is read" '    if os.path.islink(path) or not os.path.isfile(path):
        return "none", []' '    if not os.path.isfile(path):
        return "none", []' 'offer'
mutant "M43 an unclosed frontmatter is read" '    else:
        return "none", []
    for ln in body:' '    else:
        pass
    for ln in body:' 'offer'
mutant "M44 an unreadable home records nothing" '        return "unreadable", [rel]' '        return "none", []' 'offer'
mutant "M45 the fallback file is read beside take-it.md" 'rel = RECORD_HOME if os.path.lexists(os.path.join(repo, RECORD_HOME)) else RECORD_FALLBACK' 'rel = RECORD_FALLBACK if os.path.lexists(os.path.join(repo, RECORD_FALLBACK)) else RECORD_HOME' 'offer'
mutant "M46 an unreadable home fails open" '    elif recorded == "unreadable":' '    elif False:' 'offer'
mutant "M47 every No is recorded, even the default" '"record_decline": rec == "yes"' '"record_decline": True' 'offer'
mutant "M48 a first line that is not a fence is accepted" '    if not lines or lines[0].rstrip() != "---":' '    if not lines:' 'offer'
mutant "M8 runtime reported confirmed" '"runtime": "unconfirmed"' '"runtime": "confirmed"' 'fresh'

mut_fail=$FAIL
echo "== real script: $real_fail failed; wording: $word_fail failed; mutants: $mut_fail not caught"
if [ $((real_fail + word_fail + mut_fail)) -ne 0 ]; then echo "FAILED"; exit 1; fi
echo "all omp-isolation checks passed"
