#!/usr/bin/env bash
# test-issue-images.sh — pins skills/github-issues/scripts/issue-images.sh (issue #705).
#
# The script turns a rendered issue body into downloaded screenshots, and its wrong answers are quiet
# in two directions: an image that is skipped looks like an issue with fewer images, and a signed URL
# that reaches a log is a credential in a place anyone can read. So this gate asserts, offline, with
# `gh` and `curl` stubbed on a scratch PATH inside its own mktemp -d (no network, no write in the
# checkout, safe beside every other gate):
#   - every image of the body AND of each comment is fetched, named by index/source with an extension
#     taken from the file's magic bytes (a JPEG served from a `.png` URL is saved as `.jpg`; a mutant that
#     takes the extension from the URL is caught), and `&amp;` is unescaped before the request;
#   - a failed download exits 3, names the image by index and source, and still attempts the rest;
#   - an <img> on any other host is refused and never fetched (curl is not called for it);
#   - every guard kept around the signed URL has a fixture AND a mutant that deletes it: a signed-host URL
#     with a quote or a space (exit 3, never requested), one holding a newline (exit 3, never requested),
#     an empty download (exit 3), the allow-list's trailing `/` (a lookalike host is refused), and a body
#     whose records are not JSON (exit 10, not "no images");
#   - the curl invocation: the stub fails on `-L`, on a missing `--proto =https`, and on a URL that
#     appears on argv instead of in the config read from stdin, and it fails a download with exit 22 only
#     when `--fail` is on argv (otherwise it writes an error body and exits 0, as real curl does on a 403),
#     each with its own mutant, including one that deletes `--fail`. It also fails unless `-q` is the
#     very first argument (curl reads ~/.curlrc otherwise) and unless the stdin config is exactly one
#     `url = "..."` line, with a mutant that deletes `-q`, one that moves it off first place, and one
#     that adds a second config line. The stub matches only the exact words
#     `-L` and `--location`; a bundled short flag (`-SL`) or `--location-trusted` is not caught;
#   - an unreadable issue exits 10; a body with no image exits 0, as does a body whose only attachment is
#     a non-image `user-attachments` link (no fetch; the caller must treat that link as unread); bad usage exits 64;
#   - no `jwt=` and no `private-user-images` string reaches stdout or stderr, on success or failure: the
#     leak check runs after the success run and after EACH guard case (run() truncates the captured
#     output on every call, so one check at the end would see only the last), and mutants that put the
#     URL into the failed-download, character-guard and empty-download messages are each caught by it.
# Each assertion that could pass vacuously is checked against a real mutant of the script.
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="$REPO_ROOT/skills/github-issues/scripts/issue-images.sh"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
FAIL=0
ok() { echo "ok   - $1"; }
bad() { echo "FAIL - $1"; FAIL=1; }

mkdir -p "$T/bin" "$T/fx"
H='https://private-user-images.githubusercontent.com'
# Fixtures (what gh returns, one JSON array per line).
python3 -I - "$T/fx" "$H" <<'PY'
import json, sys
d, h = sys.argv[1:3]
body = '<p><a href="https://github.com/user-attachments/assets/aaa"><img src="%s/1/a.png?jwt=AAA.BBB&amp;x=1" alt="s"></a> <img src="%s/1/b.jpg?jwt=CCC.DDD"></p>' % (h, h)
open(d + "/body.jsonl", "w").write(json.dumps(["body", body]) + "\n")
open(d + "/comments.jsonl", "w").write(json.dumps([501, '<img src="%s/2/c.webp?jwt=EEE.FFF">' % h]) + "\n")
evil = '<img src="https://evil.example/x.png?jwt=ZZZ"> <img src="%s/1/a.png?jwt=AAA.BBB">' % h
open(d + "/evil.jsonl", "w").write(json.dumps(["body", evil]) + "\n")
file_body = '<p><a href="https://github.com/user-attachments/files/9/report.pdf">report.pdf</a></p>'
open(d + "/file.jsonl", "w").write(json.dumps(["body", file_body]) + "\n")
def rec(name, html):
    open(d + "/" + name, "w").write(json.dumps(["body", html]) + "\n")
rec("quote.jsonl", '<img src="%s/1/a.png?jwt=A&quot;B"> <img src="%s/1/b.png?jwt=A&#32;B">' % (h, h))
rec("ctl.jsonl", '<img src="%s/1/a.png?jwt=A&#10;B">' % h)
rec("lookalike.jsonl", '<img src="https://private-user-images.githubusercontent.com.evil.example/1/a.png?jwt=Q">')
open(d + "/notjson.jsonl", "w").write("this is not json\n")
open(d + "/none.jsonl", "w").write(json.dumps(["body", "<p>plain</p>"]) + "\n")
PY

# gh stub: serves fixture $FX_BODY for the issue and $FX_COMMENTS for comments; GH_FAIL=1 fails.
cat > "$T/bin/gh" <<'EOF'
#!/usr/bin/env bash
[ "${GH_FAIL:-0}" = 1 ] && { echo "HTTP 404: Not Found" >&2; exit 1; }
case "$*" in
  *"/comments"*) cat "$FX_COMMENTS" ;;
  *) cat "$FX_BODY" ;;
esac
EOF
# curl stub: reads `url = "..."` from stdin, records it, writes magic bytes by path suffix
# (CURL_BYTES=jpg serves JPEG bytes whatever the suffix).
# CURL_FAIL_ON=<substring> makes that URL fail.
cat > "$T/bin/curl" <<'EOF'
#!/usr/bin/env bash
out=""; proto=0; fail=0; prev=""
[ "${1:-}" = -q ] || { echo "stub: -q must be the first argument" >&2; exit 2; }
for a in "$@"; do
  [ "$prev" = -o ] && out="$a"
  case "$a" in
    -L | --location) echo "stub: -L must not be passed" >&2; exit 2 ;;
    http*) echo "stub: a URL on argv" >&2; exit 2 ;;
    =https) [ "$prev" = --proto ] && proto=1 ;;
    --fail) fail=1 ;;
  esac
  prev="$a"
done
[ "$proto" = 1 ] || { echo "stub: --proto =https missing" >&2; exit 2; }
cfg=$(cat)
case "$cfg" in
  *$'\n'*) echo "stub: the config must be exactly one line" >&2; exit 2 ;;
  'url = "'*'"') ;;
  *) echo "stub: the config must be one url line" >&2; exit 2 ;;
esac
url=${cfg#url = \"}; url=${url%\"}
echo "$url" >> "$CURL_LOG"
if [ -n "${CURL_FAIL_ON:-}" ] && [[ "$url" == *"$CURL_FAIL_ON"* ]]; then
  if [ "$fail" = 1 ]; then
    echo "curl: (22) The requested URL returned error: 403" >&2
    exit 22
  fi
  printf '403 Forbidden' > "$out"
  exit 0
fi
if [ "${CURL_EMPTY:-0}" = 1 ]; then : > "$out"; exit 0; fi
if [ "${CURL_BYTES:-}" = jpg ]; then printf '\xff\xd8\xffxxxxxxxx' > "$out"; exit 0; fi
case "$url" in
  *.png*) printf '\x89PNG\r\n\x1a\nxxxx' > "$out" ;;
  *.jpg*) printf '\xff\xd8\xffxxxxxxxx' > "$out" ;;
  *.webp*) printf 'RIFF\x01\x02\x03\x04WEBPxxxx' > "$out" ;;
  *) printf 'whatever' > "$out" ;;
esac
EOF
chmod +x "$T/bin/gh" "$T/bin/curl"

run() { # run <label> <script> [env assignments via exported vars] -- args...
  local s="$1"; shift
  : > "$T/curl.log"
  ( cd "$T" && PATH="$T/bin:$PATH" CURL_LOG="$T/curl.log" bash "$s" "$@" ) > "$T/out" 2> "$T/err"
  echo $?
}
export FX_BODY="$T/fx/body.jsonl" FX_COMMENTS="$T/fx/comments.jsonl"

leaks() { grep -qE 'jwt=|private-user-images' "$T/out" "$T/err"; }

# --- 1. body + comments fetched -----------------------------------------------------------
rm -rf "$T/o1"
rc=$(run "$SCRIPT" o/r 7 --comments --out "$T/o1")
if [ "$rc" = 0 ] && [ "$(wc -l < "$T/out" | tr -d ' ')" = 3 ] \
   && [ -s "$T/o1/body-1.png" ] && [ -s "$T/o1/body-2.jpg" ] && [ -s "$T/o1/comment-501-1.webp" ] \
   && grep -q "comment 501" "$T/out" && grep -q "^$T/o1/body-1.png"$'\t'"body$" "$T/out"; then
  ok "body and comment images fetched, named by index/source, extension from magic bytes"
else bad "fetch (rc=$rc): $(cat "$T/out" "$T/err")"; fi
if grep -q 'jwt=AAA.BBB&x=1' "$T/curl.log"; then ok "&amp; unescaped before the request"; else bad "&amp; not unescaped: $(cat "$T/curl.log")"; fi
if leaks; then bad "success output leaked a signed URL"; else ok "no signed URL on stdout/stderr (success)"; fi

# --- 2. without --comments, comments are not read ----------------------------------------
rm -rf "$T/o2"
rc=$(run "$SCRIPT" o/r 7 --out "$T/o2")
if [ "$rc" = 0 ] && [ ! -e "$T/o2/comment-501-1.webp" ] && [ -s "$T/o2/body-1.png" ]; then ok "comments only with --comments"; else bad "comments read without the flag (rc=$rc)"; fi

# --- 3. default --out is ./tmp/issue-images/<n>/ -----------------------------------------
rc=$(run "$SCRIPT" o/r 9)
if [ "$rc" = 0 ] && [ -s "$T/tmp/issue-images/9/body-1.png" ]; then ok "default out dir is ./tmp/issue-images/<n>/"; else bad "default out dir (rc=$rc): $(cat "$T/err")"; fi

# --- 4. a failed download: exit 3, named by index/source, the rest still attempted -------
rm -rf "$T/o4"
export CURL_FAIL_ON="a.png"
rc=$(run "$SCRIPT" o/r 7 --comments --out "$T/o4")
unset CURL_FAIL_ON
if [ "$rc" = 3 ] && grep -q "image 1 of body failed" "$T/err" && [ -s "$T/o4/body-2.jpg" ] && [ -s "$T/o4/comment-501-1.webp" ]; then
  ok "failed download exits 3, names index and source, still fetches the rest"
else bad "failed download (rc=$rc): $(cat "$T/out" "$T/err")"; fi
if leaks; then bad "failure output leaked a signed URL or host"; else ok "no signed URL on stdout/stderr (failure)"; fi

# --- 5. another host is refused and never fetched ---------------------------------------
rm -rf "$T/o5"
rc=$(FX_BODY="$T/fx/evil.jsonl" run "$SCRIPT" o/r 7 --out "$T/o5")
if [ "$rc" = 3 ] && grep -q "image 1 of body refused" "$T/err" && ! grep -q evil "$T/curl.log" && [ -s "$T/o5/body-2.png" ]; then
  ok "image on another host refused, never requested, exit 3"
else bad "foreign host (rc=$rc): $(cat "$T/err") / $(cat "$T/curl.log")"; fi
if grep -qE 'evil|jwt=' "$T/out" "$T/err"; then bad "refusal printed the URL"; else ok "refusal does not print the URL"; fi

# --- 6. unreadable issue -> 10; no images -> 0; usage -> 64 -----------------------------
rc=$(GH_FAIL=1 run "$SCRIPT" o/r 7 --out "$T/o6")
if [ "$rc" = 10 ]; then ok "unreadable issue exits 10"; else bad "unreadable issue rc=$rc"; fi
rc=$(FX_BODY="$T/fx/none.jsonl" run "$SCRIPT" o/r 7 --out "$T/o7")
if [ "$rc" = 0 ] && grep -q "no images" "$T/err" && [ ! -s "$T/out" ]; then ok "no images exits 0 and says so"; else bad "no images rc=$rc"; fi
rc=$(FX_BODY="$T/fx/file.jsonl" run "$SCRIPT" o/r 7 --out "$T/o8")
if [ "$rc" = 0 ] && grep -q "no images" "$T/err" && [ ! -s "$T/out" ] && [ ! -s "$T/curl.log" ]; then ok "a body whose only attachment is a non-image user-attachments link: exit 0, no images, no fetch (unread by the caller)"; else bad "file-only body rc=$rc: $(cat "$T/out" "$T/err")"; fi
rc=$(run "$SCRIPT" o/r)
if [ "$rc" = 64 ]; then ok "missing issue number exits 64"; else bad "usage rc=$rc"; fi
rc=$(run "$SCRIPT" o/r 12x)
if [ "$rc" = 64 ]; then ok "non-numeric issue exits 64"; else bad "non-numeric rc=$rc"; fi
rc=$(run "$SCRIPT" 'o/r;x' 7)
if [ "$rc" = 64 ]; then ok "hostile repo spelling exits 64"; else bad "repo validation rc=$rc"; fi

# --- 6b. each guard around the signed URL ----------------------------------------------
rm -rf "$T/o9"
rc=$(FX_BODY="$T/fx/quote.jsonl" run "$SCRIPT" o/r 7 --out "$T/o9")
if [ "$rc" = 3 ] && grep -q "image 1 of body refused" "$T/err" && grep -q "image 2 of body refused" "$T/err" && [ ! -s "$T/curl.log" ]; then ok "signed-host URL with a quote or a space: exit 3, never requested"; else bad "unexpected characters (rc=$rc): $(cat "$T/err")"; fi
if leaks; then bad "quote/space case leaked a URL"; fi
rc=$(FX_BODY="$T/fx/ctl.jsonl" run "$SCRIPT" o/r 7 --out "$T/o9")
if [ "$rc" = 3 ] && [ ! -s "$T/curl.log" ]; then ok "URL holding a newline: exit 3, never requested"; else bad "newline URL (rc=$rc): $(cat "$T/err") / $(cat "$T/curl.log")"; fi
if leaks; then bad "newline case leaked a URL"; fi
rc=$(CURL_EMPTY=1 run "$SCRIPT" o/r 7 --out "$T/o9")
if [ "$rc" = 3 ] && grep -q "downloaded empty" "$T/err"; then ok "empty download: exit 3"; else bad "empty download (rc=$rc): $(cat "$T/err")"; fi
if leaks; then bad "empty-download case leaked a URL"; fi
rc=$(FX_BODY="$T/fx/notjson.jsonl" run "$SCRIPT" o/r 7 --out "$T/o9")
if [ "$rc" = 10 ]; then ok "records that are not JSON: exit 10"; else bad "unparseable records (rc=$rc)"; fi
if leaks; then bad "unparseable-records case leaked a URL"; fi
rc=$(FX_BODY="$T/fx/lookalike.jsonl" run "$SCRIPT" o/r 7 --out "$T/o9")
if [ "$rc" = 3 ] && [ ! -s "$T/curl.log" ]; then ok "lookalike host refused, never requested"; else bad "lookalike host (rc=$rc)"; fi
if leaks; then bad "lookalike case leaked a URL"; else ok "no signed URL in the output of any guard case"; fi

# --- 6c. the extension comes from the bytes, not the URL -------------------------------
rm -rf "$T/o10"
rc=$(CURL_BYTES=jpg run "$SCRIPT" o/r 7 --out "$T/o10")
if [ "$rc" = 0 ] && [ -s "$T/o10/body-1.jpg" ] && [ ! -e "$T/o10/body-1.png" ]; then ok "JPEG bytes behind a .png URL are saved as .jpg"; else bad "extension from bytes (rc=$rc): $(ls "$T/o10" 2>/dev/null | tr '\n' ' ')"; fi

# --- 7. mutants: each assertion above is live ------------------------------------------
mut() { # mut <name> <sed expr>
  sed "$2" "$SCRIPT" > "$T/mut.sh"
  if cmp -s "$SCRIPT" "$T/mut.sh"; then bad "mutant '$1' did not change the script"; return 1; fi
}
mutp() { # mutp <name> <old> <new>: replace one literal occurrence
  python3 -I - "$SCRIPT" "$T/mut.sh" "$2" "$3" <<'PYM'
import sys
src, dst, old, new = sys.argv[1:5]
t = open(src).read()
if t.count(old) != 1:
    sys.exit(1)
open(dst, "w").write(t.replace(old, new))
PYM
  [ $? = 0 ] || { bad "mutant '$1': pattern not found exactly once"; return 1; }
}
if mut host 's#https://private-user-images.githubusercontent.com/\*) ;;#*) ;;#'; then
  rm -rf "$T/m1"; rc=$(FX_BODY="$T/fx/evil.jsonl" run "$T/mut.sh" o/r 7 --out "$T/m1")
  if grep -q evil "$T/curl.log"; then ok "mutant (host allow-list dropped) is caught: evil host fetched"; else bad "host mutant not caught"; fi
fi
if mut silent 's#FAILED=1#:#'; then
  rm -rf "$T/m2"; export CURL_FAIL_ON="a.png"; rc=$(run "$T/mut.sh" o/r 7 --out "$T/m2"); unset CURL_FAIL_ON
  if [ "$rc" = 0 ]; then ok "mutant (failure not recorded) is caught: exit 0 on a failed download"; else bad "silent mutant not caught"; fi
fi
if mut leak 's#failed to download (expired, or the request failed)#failed to download $url#'; then
  rm -rf "$T/m3"; export CURL_FAIL_ON="a.png"; rc=$(run "$T/mut.sh" o/r 7 --out "$T/m3"); unset CURL_FAIL_ON
  if leaks; then ok "mutant (URL in the error) is caught by the leak check"; else bad "leak mutant not caught"; fi
fi
if mut unescape 's#url = html.unescape(m.group(1))#url = m.group(1)#'; then
  rm -rf "$T/m4"; rc=$(run "$T/mut.sh" o/r 7 --out "$T/m4")
  if grep -q 'jwt=AAA.BBB&x=1' "$T/curl.log"; then bad "unescape mutant not caught"; else ok "mutant (no unescape) is caught"; fi
fi

if mut anchor 's#<img\\b\[^>\]\*?\\bsrc=#<(?:img|a)\\b[^>]*?\\b(?:src|href)=#'; then
  rm -rf "$T/m5"; rc=$(FX_BODY="$T/fx/file.jsonl" run "$T/mut.sh" o/r 7 --out "$T/m5")
  if [ "$rc" = 3 ]; then ok "mutant (links matched as images) is caught: file-only body no longer exits 0"; else bad "anchor mutant not caught (rc=$rc)"; fi
fi

if mutp leakchars 'refused: unexpected characters in its URL"' 'refused: unexpected characters in its URL $url"'; then
  rc=$(FX_BODY="$T/fx/quote.jsonl" run "$T/mut.sh" o/r 7 --out "$T/m14")
  if leaks; then ok "mutant (URL in the character-guard message) is caught by the leak check"; else bad "leakchars mutant not caught"; fi
fi
if mutp leakempty 'downloaded empty"' 'downloaded empty $url"'; then
  rc=$(CURL_EMPTY=1 run "$T/mut.sh" o/r 7 --out "$T/m15")
  if leaks; then ok "mutant (URL in the empty-download message) is caught by the leak check"; else bad "leakempty mutant not caught"; fi
fi
if mutp exturl '  mv "$tmpf" "$OUT/$base.$ext"' '  ext=${url%%\?*}; ext=${ext##*.}
  mv "$tmpf" "$OUT/$base.$ext"'; then
  rm -rf "$T/m16"; rc=$(CURL_BYTES=jpg run "$T/mut.sh" o/r 7 --out "$T/m16")
  if [ -e "$T/m16/body-1.png" ]; then ok "mutant (extension from the URL) is caught"; else bad "exturl mutant not caught"; fi
fi
if mutp nofail '--fail ' ''; then
  rm -rf "$T/m17"; export CURL_FAIL_ON="a.png"; rc=$(run "$T/mut.sh" o/r 7 --out "$T/m17"); unset CURL_FAIL_ON
  if [ "$rc" = 0 ]; then ok "mutant (--fail deleted) is caught: a 403 body is no longer a failed download"; else bad "nofail mutant not caught (rc=$rc)"; fi
fi
if mutp slash 'https://private-user-images.githubusercontent.com/*) ;;' 'https://private-user-images.githubusercontent.com*) ;;'; then
  rc=$(FX_BODY="$T/fx/lookalike.jsonl" run "$T/mut.sh" o/r 7 --out "$T/m6")
  if [ -s "$T/curl.log" ]; then ok "mutant (no trailing / in the allow-list) is caught"; else bad "slash mutant not caught"; fi
fi
if mutp chars '*[!A-Za-z0-9._~%/?=\&+:@-]*)' '__never__)'; then
  rc=$(FX_BODY="$T/fx/quote.jsonl" run "$T/mut.sh" o/r 7 --out "$T/m7")
  if [ -s "$T/curl.log" ]; then ok "mutant (character guard dropped) is caught"; else bad "chars mutant not caught"; fi
fi
if mutp ctl 'if "\t" in url or "\n" in url or "\r" in url:' 'if False:'; then
  rc=$(FX_BODY="$T/fx/ctl.jsonl" run "$T/mut.sh" o/r 7 --out "$T/m8")
  if [ -s "$T/curl.log" ]; then ok "mutant (control-character guard dropped) is caught"; else bad "ctl mutant not caught"; fi
fi
if mutp empty '[ ! -s "$tmpf" ]' 'false'; then
  rc=$(CURL_EMPTY=1 run "$T/mut.sh" o/r 7 --out "$T/m9")
  if [ "$rc" = 0 ]; then ok "mutant (empty download accepted) is caught"; else bad "empty mutant not caught (rc=$rc)"; fi
fi
if mutp parse '|| { echo "issue-images: could not parse the rendered body" >&2; exit 10; }' '|| true'; then
  rc=$(FX_BODY="$T/fx/notjson.jsonl" run "$T/mut.sh" o/r 7 --out "$T/m10")
  if [ "$rc" = 0 ]; then ok "mutant (parse failure ignored) is caught"; else bad "parse mutant not caught (rc=$rc)"; fi
fi
if mutp noq 'curl -q -K - ' 'curl -K - '; then
  rc=$(run "$T/mut.sh" o/r 7 --out "$T/m18")
  if [ "$rc" = 3 ]; then ok "mutant (-q deleted) is caught by the curl stub"; else bad "noq mutant not caught (rc=$rc)"; fi
fi
if mutp qlate 'curl -q -K - --proto' 'curl -K - -q --proto'; then
  rc=$(run "$T/mut.sh" o/r 7 --out "$T/m19")
  if [ "$rc" = 3 ]; then ok "mutant (-q not first) is caught by the curl stub"; else bad "qlate mutant not caught (rc=$rc)"; fi
fi
if mutp cfg2 "printf 'url = \"%s\"\\n' \"\$url\"" "printf 'url = \"%s\"\\nlocation\\n' \"\$url\""; then
  rc=$(run "$T/mut.sh" o/r 7 --out "$T/m20")
  if [ "$rc" = 3 ]; then ok "mutant (extra config line) is caught by the curl stub"; else bad "cfg2 mutant not caught (rc=$rc)"; fi
fi
if mutp follow '--max-time 60' '-L --max-time 60'; then
  rc=$(run "$T/mut.sh" o/r 7 --out "$T/m11")
  if [ "$rc" = 3 ]; then ok "mutant (redirects followed) is caught by the curl stub"; else bad "-L mutant not caught (rc=$rc)"; fi
fi
if mutp proto "--proto '=https' " ''; then
  rc=$(run "$T/mut.sh" o/r 7 --out "$T/m12")
  if [ "$rc" = 3 ]; then ok "mutant (--proto dropped) is caught by the curl stub"; else bad "proto mutant not caught (rc=$rc)"; fi
fi
if mutp argv 'curl -q -K - ' 'curl -q -K - "$url" '; then
  rc=$(run "$T/mut.sh" o/r 7 --out "$T/m13")
  if [ "$rc" = 3 ]; then ok "mutant (URL on argv) is caught by the curl stub"; else bad "argv mutant not caught (rc=$rc)"; fi
fi

[ "$FAIL" = 0 ] && echo "test-issue-images: all passed" && exit 0
echo "test-issue-images: FAILURES"; exit 1
