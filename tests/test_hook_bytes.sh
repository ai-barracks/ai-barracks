#!/usr/bin/env bash
# aib 1.18: `aib hook start` notes how much text it gave the agent
# (sessions/.live/hook-start.bytes), and `aib context budget` shows it as hook_bytes. The
# measuring must never change that text or stop a session from starting.
set -uo pipefail
export AIB_USAGE=off   # also when run alone: nothing into the real ~/.aib/usage
AIB="$(cd "$(dirname "$0")/.." && pwd)/bin/aib"
fail() { echo "FAIL: $1"; FAILED=1; }
pass() { echo "PASS: $1"; }
FAILED=0
TMP="$(mktemp -d)"; trap 'kill "$P" 2>/dev/null; rm -rf "$TMP"' EXIT
mkdir -p "$TMP/b" "$TMP/bin"; cd "$TMP/b" || exit 1
touch agent.yaml
sleep 600 & P=$!
export AIB_LIVE_PID="$P"
U1=11111111-1111-4111-8111-111111111111
F=sessions/.live/hook-start.bytes
start() {  # <conversation> <source>
    printf '{"session_id":"%s","transcript_path":"","hook_event_name":"SessionStart","source":"%s"}' "$1" "$2" \
        | "$AIB" hook start claude 2>/dev/null
}
budget() { "$AIB" context budget --json 2>/dev/null | jq -c "$1"; }

[ "$(budget '[has("hook_bytes"), .hook_bytes, .hook]')" = '[true,null,"unmeasured"]' ] \
    && pass "no start on record: null, and the old hook key stays" || fail "without a record: $(budget '[.hook_bytes, .hook]')"
"$AIB" context budget 2>/dev/null | grep -q 'SessionStart hook output, not measured' && pass "the text says not measured" || fail "text without a record"

start "$U1" startup > "$TMP/out"; n="$(wc -c < "$TMP/out" | tr -d ' ')"
[ "$n" -gt 500 ] && grep -q '^\[AIB SESSION\] Your session file: sessions/claude-' "$TMP/out" && grep -q '^\[AIB POLICY\]' "$TMP/out" \
    && pass "the agent still gets the whole text" || fail "hook start output ($n bytes): $(head -3 "$TMP/out")"
[ "$(budget .hook_bytes)" = "$n" ] && pass "hook_bytes is the size of that text ($n)" || fail "hook_bytes $(budget .hook_bytes), the text had $n"
"$AIB" context budget 2>/dev/null | grep -q "SessionStart hook output: $n at the last start" && pass "the text shows it" || fail "text: $("$AIB" context budget 2>/dev/null | grep SessionStart)"

start "$U1" compact > "$TMP/compact"
[ -s "$TMP/compact" ] && [ "$(cat "$F" 2>/dev/null)" = "$n" ] && pass "a compaction is not a start" || fail "after a compaction: $(cat "$F" 2>&1), was $n"

# Several at once: everyone gets the text, and the file holds one whole number.
for i in 1 2 3 4 5 6; do start "2222222$i-2222-4222-8222-222222222222" startup > "$TMP/many.$i" & pids="${pids:-} $!"; done
# shellcheck disable=SC2086
wait $pids
short=0; for i in 1 2 3 4 5 6; do grep -q '^\[AIB POLICY\]' "$TMP/many.$i" || short=$((short + 1)); done
sizes=" $(for i in 1 2 3 4 5 6; do wc -c < "$TMP/many.$i"; done | tr -s ' \n' ' ') "
[ "$short" = 0 ] && [ -s "$F" ] && [[ "$sizes" == *" $(cat "$F") "* ]] \
    && pass "six starts at once: six texts, one of their sizes" || fail "six at once: $short short, file '$(cat "$F" 2>&1)', sizes$sizes"
[ -z "$(find sessions/.live -name '.hook-start*')" ] && pass "no temporary file is left" || fail "left: $(find sessions/.live -name '.hook-start*')"

# Measuring that cannot work costs only the number.
echo 'not a number' > "$F"
[ "$(budget .hook_bytes)" = null ] && pass "a damaged record is null" || fail "damaged record: $(budget .hook_bytes)"
# The one mktemp call without an argument is the measuring's.
printf '#!/bin/sh\n[ $# -gt 0 ] || exit 1\nexec /usr/bin/mktemp "$@"\n' > "$TMP/bin/mktemp"; chmod +x "$TMP/bin/mktemp"
rc=0; PATH="$TMP/bin:$PATH" start "$U1" startup > "$TMP/nocopy" || rc=$?
[ "$rc" = 0 ] && grep -q '^\[AIB POLICY\]' "$TMP/nocopy" && [ "$(cat "$F")" = 'not a number' ] \
    && pass "no room for the copy: the session starts as usual" || fail "no room for the copy: exit $rc, $(wc -c < "$TMP/nocopy") bytes, file '$(cat "$F")'"
# The disk is full halfway: the copy is short, so its size is not the text's. The text is whole.
rm -f "$F"; start "$U1" startup > /dev/null; n="$(cat "$F")"
ROOT="${AIB%/bin/aib}" /bin/bash -c '_AIB_MD_AWK=x; . "$ROOT/scripts/context-diet.sh"; trap "" XFSZ; ulimit -f 8
    set -eo pipefail; head -c 300000 /dev/zero | tr "\\0" x | _aib_hook_measured' 2>/dev/null | wc -c | tr -d ' ' > "$TMP/full"
[ "$(cat "$TMP/full")" = 300000 ] && [ "$(cat "$F")" = "$n" ] && pass "a copy cut short is no size, and the text is whole" || fail "cut copy: $(cat "$TMP/full") of 300000 bytes went on, file '$(cat "$F")' (was $n)"
# Whoever reads the text stops early: the session is made all the same.
# (A long text, so that it does not fit into the pipe: Blockers of 300 KB.)
old=sessions/claude-20000101-000000-aaaaaaaa.md
{ printf '# Session: x\n\n- **Status**: completed\n- **Task**: t\n\n## Blockers\n'; awk 'BEGIN { for (i = 0; i < 6000; i++) printf "- blocker number %d, a line of some fifty bytes ....\n", i }'; } > "$old"
touch -t 203001010000 "$old"
[ "$(start "$U1" startup | wc -c)" -gt 200000 ] || fail "the fixture's text is not long"
i=0
for how in "the copy" "no copy"; do
    i=$((i + 1)); before="$(ls sessions/*.md | wc -l)"; echo old > "$F"; p="$PATH"; [ "$how" = "the copy" ] || p="$TMP/bin:$PATH"
    PATH="$p" start "3333333$i-3333-4333-8333-333333333333" startup | head -c 10 > /dev/null; rcs="${PIPESTATUS[*]}"
    [ "$rcs" = "0 0" ] && [ "$(ls sessions/*.md | wc -l)" -gt "$before" ] && [ "$(cat "$F")" = old ] && pass "a reader that stops early ($how): the start ends well, no size" \
        || fail "reader stopped early ($how): exits $rcs, $(ls sessions/*.md | wc -l) files (before $before), file '$(cat "$F")'"
done
rm "$old"
rm -f "$F"; mkdir "$F" "$F/x"
rc=0; start "$U1" startup > "$TMP/dir" || rc=$?
[ "$rc" = 0 ] && grep -q '^\[AIB POLICY\]' "$TMP/dir" && pass "a folder in the way: the session starts as usual" || fail "a folder in the way: exit $rc"
exit "$FAILED"
