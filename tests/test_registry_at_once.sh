#!/usr/bin/env bash
# aib 1.18: every `aib hook start` in a registered barrack refreshes its entry in
# ~/.aib/barracks.json. All of them used the same two temporary files, so of two sessions
# that started at the same moment one could fail there: no session file, and the agent was
# told nothing. The registry is a convenience; it must never cost a session.
set -uo pipefail
AIB="$(cd "$(dirname "$0")/.." && pwd)/bin/aib"
fail() { echo "FAIL: $1"; FAILED=1; }
pass() { echo "PASS: $1"; }
FAILED=0
TMP="$(mktemp -d)"; trap 'chmod -R u+w "$TMP" 2>/dev/null; rm -rf "$TMP"' EXIT
export HOME="$TMP/home" AIB_NO_UPDATE_CHECK=1 AIB_CODEX_HOOKS=0 AIB_REGISTER_FORCE=1 AIB_LIVE_PID=$$
unset AIB_REGISTRY MAP_SESSION_ID CLAUDE_CODE_SESSION_ID CLAUDE_ENV_FILE AIB_START_TASK
REG="$HOME/.aib/barracks.json"
mkdir -p "$HOME/.aib" "$TMP/b" "$TMP/bin"; cd "$TMP/b" || exit 1
echo 'description: "시험"' > agent.yaml
other='{"path":"/somewhere/else","name":"else","description":"","expertise":"","topics":""}'
printf '[%s,{"path":"%s","name":"b","description":"","expertise":"","topics":""}]\n' "$other" "$PWD" > "$REG"
n=0
start() { printf '{"session_id":"%08d-1111-4111-8111-111111111111","hook_event_name":"SessionStart","source":"startup"}' "$1" | "$AIB" hook start claude > "$TMP/$1.out" 2> "$TMP/$1.err"; }
# together <how many>: so many starts at the same moment; the number that failed or told nothing in $bad.
together() {
    local pids="" i first=$((n + 1)); bad=0
    for i in $(seq 1 "$1"); do n=$((n + 1)); start "$n" & pids="$pids $!"; done
    for i in $pids; do wait "$i" || bad=$((bad + 1)); done
    for i in $(seq "$first" "$n"); do grep -q '^\[AIB SESSION\] Your session file' "$TMP/$i.out" || bad=$((bad + 1)); done
}
whole() { [ "$(jq -r --arg p "$PWD" '[length, ([.[] | select(.path == $p and .description == "시험")] | length), ([.[] | select(.path == "/somewhere/else")] | length)] | join(" ")' "$REG" 2>/dev/null)" = "2 1 1" ]; }

total=0; for round in $(seq 1 12); do together 4; total=$((total + bad)); done
[ "$total" = 0 ] && pass "12 times four starts at once: none failed" || fail "of 48 starts $total failed or told nothing: $(cat "$TMP"/*.err | grep -i 'mv\|registry\|barracks' | sort | uniq -c | head -3)"
whole && pass "the registry has every barrack once" || fail "registry: $(cat "$REG")"
# The same, with the moment stretched.
printf '#!/bin/sh\ncase "$*" in *barracks.json*) sleep 0.4 ;; esac\nexec /bin/mv "$@"\n' > "$TMP/bin/mv"; chmod +x "$TMP/bin/mv"
old="$PATH"; PATH="$TMP/bin:$PATH"; together 3; PATH="$old"
[ "$bad" = 0 ] && whole && pass "three that replace the registry at the same moment" || fail "slow mv: $bad failed; $(cat "$REG")"
[ "$(ls -A "$HOME/.aib" | grep barracks)" = barracks.json ] && pass "no temporary file is left" || fail "left: $(ls -A "$HOME/.aib")"
perl -e 'exit(((stat shift)[2] & 0777) == 0644 ? 0 : 1)' "$REG" && pass "the registry keeps its mode" || fail "mode: $(ls -l "$REG")"

chmod 500 "$HOME/.aib"; before="$(cat "$REG")"; together 1; chmod 700 "$HOME/.aib"
[ "$bad" = 0 ] && [ "$(cat "$REG")" = "$before" ] && pass "a registry that cannot be written: the session starts" || fail "read-only folder: $(cat "$TMP/$n.err")"
# A registry that cannot be read is left for the user, not replaced by one with a single barrack.
printf '[%s, {"path": ' "$other" > "$REG"; before="$(cat "$REG")"
"$AIB" sync "$PWD" </dev/null >/dev/null 2>"$TMP/reg.err" || fail "sync: $(cat "$TMP/reg.err")"
[ "$(cat "$REG")" = "$before" ] && grep -q 'original preserved' "$TMP/reg.err" && pass "a damaged registry stays as it is, and aib says so" || fail "damaged registry: $(cat "$REG") / $(cat "$TMP/reg.err")"
# An empty one holds nothing to keep (the old race left such files).
: > "$REG"; "$AIB" sync "$PWD" </dev/null >/dev/null 2>&1; [ "$(jq -r '.[].path' "$REG")" = "$PWD" ] && pass "an empty registry is filled again" || fail "empty registry: $(cat "$REG")"
exit "$FAILED"
