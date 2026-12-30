#!/usr/bin/env bash
# One transcript -> one record, for `aib usage` (several run side by side).
#   usage-scan.sh <records folder> <claude|codex> <key> <size> <mtime> <transcript>
# The record replaces the old one only when the whole transcript could be read.
set -uo pipefail
umask 077
[ $# -eq 6 ] || exit 2
dir="$1" client="$2" key="$3" size="$4" mtime="$5" src="$6"
here="$(cd "$(dirname "$0")" && pwd)"
dest="$dir/$client/$key.json"
[ -f "$src" ] && [ -r "$src" ] || exit 1
place=main; case "/$key" in */subagents/*) place=sub ;; esac

# Only lines that can matter reach jq: a transcript may be hundreds of megabytes.
lines() { LC_ALL=C grep -aF "$@" || [ $? -eq 1 ]; }
text() { case "$src" in *.zst) zstd -dcq -- "$src" 2>/dev/null ;; *) cat -- "$src" ;; esac; }
pick() {
    if [ "$client" = claude ]; then lines -e '"assistant"' -e compact_boundary
    else lines -e '"token_count"' -e '"session_meta"' -e '"turn_context"'; fi
}

mkdir -p "$(dirname "$dest")" || exit 1
tmp="$(mktemp "$dest.tmp.XXXXXX")" || exit 1
trap 'rm -f "$tmp"' EXIT
text | pick | jq -nRc -L "$here" --arg key "$key" --argjson size "$size" --argjson mtime "$mtime" --arg place "$place" \
    -f "$here/usage-$client.jq" > "$tmp" 2>/dev/null || exit 1
[ -s "$tmp" ] && mv -f "$tmp" "$dest"
