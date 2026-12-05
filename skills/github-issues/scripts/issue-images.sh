#!/usr/bin/env bash
# issue-images.sh — fetch the screenshots pasted into an issue (and, optionally, its comments).
#
# WHY. A pasted image is a `https://github.com/user-attachments/assets/<id>` link, and that link opens
# only with a browser session cookie; a token header does not help. The same image is readable another
# way: the REST API's rendered body (`Accept: application/vnd.github.full+json`, field `body_html`)
# carries each image as a SIGNED URL on `private-user-images.githubusercontent.com` that downloads with
# no auth for a few minutes. This script reads that field, downloads each image, and prints where it
# put them, so a groomer can look at the files and write what they show into the issue body.
#
# Usage:
#   issue-images.sh <owner/name> <issue> [--comments] [--out DIR]
#
#   --comments   also read every issue comment's body_html
#   --out DIR    where the files land (default ./tmp/issue-images/<issue>/). The images are the
#                user's content: point this at a git-ignored directory, never a tracked one.
#
# Output (stdout): one line per downloaded file, `<path><TAB>body` or `<path><TAB>comment <id>`.
# A body with no image prints one `no images` line to stderr and exits 0.
#
# THE URL IS A CREDENTIAL FOR ITS LIFETIME. Nothing here prints one: not on success, not in an error
# (a failure names the image by its index and source, never by URL), and the download reads its URL
# from stdin so it is not on a command line either. The token is never read or printed (gh holds it).
#
# EVERY URL IS UNTRUSTED. The HTML is user-authored. Only `https://private-user-images.githubusercontent.com/`
# is downloaded; any other `<img src>` is REFUSED (reported, never fetched), redirects are not followed
# (so a signed host cannot bounce the request elsewhere), curl reads no user config file (`-q`), and
# output file names are built here
# (`body-<i>.<ext>`, `comment-<id>-<i>.<ext>`), the extension taken from the file's magic bytes, never
# from the URL.
#
# NEVER SILENT. An image that is refused or fails to download is reported on stderr and makes the
# exit non-zero, after the remaining images are still attempted.
#
# Exit: 0 · 3 · 10 · 64 · anything else. What each means for the caller is defined once, in
#       skills/github-issues/SKILL.md ("Issue images"); it is not restated here.
# Needs: gh, curl, python3. Runs on bash 3.2.
set -euo pipefail

usage() {
  echo "usage: issue-images.sh <owner/name> <issue> [--comments] [--out DIR]" >&2
  exit 64
}

REPO=""
ISSUE=""
COMMENTS=0
OUT=""
POS=0
while [ "$#" -gt 0 ]; do
  case "$1" in
    --comments) COMMENTS=1 ;;
    --out)
      [ "$#" -ge 2 ] || usage
      OUT="$2"
      shift
      ;;
    -*) usage ;;
    *)
      case "$POS" in
        0) REPO="$1" ;;
        1) ISSUE="$1" ;;
        *) usage ;;
      esac
      POS=$((POS + 1))
      ;;
  esac
  shift
done
[ "$POS" -eq 2 ] || usage
case "$REPO" in */*/* | */ | /* | *[!A-Za-z0-9._/-]*) usage ;; esac
case "$REPO" in */*) ;; *) usage ;; esac
case "$ISSUE" in '' | *[!0-9]*) usage ;; esac
[ -n "$OUT" ] || OUT="./tmp/issue-images/$ISSUE"

ACCEPT="Accept: application/vnd.github.full+json"
WORK=$(mktemp -d) || { echo "issue-images: could not create a scratch directory" >&2; exit 10; }
trap 'rm -rf "$WORK"' EXIT

# One JSON array per line: ["body"|<comment id>, "<body_html>"].
: > "$WORK/records"
if ! gh api "repos/$REPO/issues/$ISSUE" -H "$ACCEPT" --jq '["body", (.body_html // "")] | @json' >> "$WORK/records" 2> "$WORK/err"; then
  echo "issue-images: could not read $REPO#$ISSUE: $(head -c 300 "$WORK/err")" >&2
  exit 10
fi
if [ "$COMMENTS" -eq 1 ]; then
  if ! gh api --paginate "repos/$REPO/issues/$ISSUE/comments" -H "$ACCEPT" --jq '.[] | [.id, (.body_html // "")] | @json' >> "$WORK/records" 2> "$WORK/err"; then
    echo "issue-images: could not read the comments of $REPO#$ISSUE: $(head -c 300 "$WORK/err")" >&2
    exit 10
  fi
fi

# Emit `<source>\t<index>\t<url>` per <img src>, de-duplicated within a source, &amp; unescaped.
python3 -I -c '
import sys, json, re, html
img = re.compile(r"<img\b[^>]*?\bsrc=\"([^\"]*)\"", re.I | re.S)
for line in sys.stdin:
    line = line.strip()
    if not line:
        continue
    src, body = json.loads(line)
    seen, i = set(), 0
    for m in img.finditer(body):
        url = html.unescape(m.group(1))
        if url in seen:
            continue
        seen.add(url)
        i += 1
        if "\t" in url or "\n" in url or "\r" in url:
            url = ""
        print("%s\t%d\t%s" % (src, i, url))
' < "$WORK/records" > "$WORK/images" || { echo "issue-images: could not parse the rendered body" >&2; exit 10; }

if [ ! -s "$WORK/images" ]; then
  echo "issue-images: no images in $REPO#$ISSUE" >&2
  exit 0
fi

mkdir -p "$OUT"
FAILED=0
while IFS="$(printf '\t')" read -r src idx url; do
  if [ "$src" = "body" ]; then
    label="body"
    base="body-$idx"
  else
    label="comment $src"
    base="comment-$src-$idx"
  fi
  case "$url" in
    https://private-user-images.githubusercontent.com/*) ;;
    *)
      echo "issue-images: image $idx of $label refused: not a signed GitHub image URL" >&2
      FAILED=1
      continue
      ;;
  esac
  case "$url" in
    *[!A-Za-z0-9._~%/?=\&+:@-]*)
      echo "issue-images: image $idx of $label refused: unexpected characters in its URL" >&2
      FAILED=1
      continue
      ;;
  esac
  tmpf="$WORK/dl"
  rm -f "$tmpf"
  # The URL goes in on stdin (curl -K -), never on a command line. No -L: a redirect is not followed.
  # -q is the FIRST argument (curl reads ~/.curlrc unless it is): a user config file cannot add
  # `location` or `write-out`, so neither a redirect nor a printed URL can come from outside this script.
  if ! printf 'url = "%s"\n' "$url" | curl -q -K - --proto '=https' --fail --silent --show-error --max-time 60 -o "$tmpf" 2> "$WORK/curlerr"; then
    echo "issue-images: image $idx of $label failed to download (expired, or the request failed)" >&2
    FAILED=1
    continue
  fi
  if [ ! -s "$tmpf" ]; then
    echo "issue-images: image $idx of $label downloaded empty" >&2
    FAILED=1
    continue
  fi
  magic=$(od -An -tx1 -N12 "$tmpf" | tr -d ' \n')
  case "$magic" in
    89504e47*) ext=png ;;
    ffd8ff*) ext=jpg ;;
    47494638*) ext=gif ;;
    52494646????????57454250) ext=webp ;;
    *) ext=bin ;;
  esac
  mv "$tmpf" "$OUT/$base.$ext"
  printf '%s\t%s\n' "$OUT/$base.$ext" "$label"
done < "$WORK/images"

[ "$FAILED" -eq 0 ] || exit 3
exit 0
