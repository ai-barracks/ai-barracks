#!/usr/bin/env bash
# aib 1.18: every aib command that rewrites a session's record takes the same lock
# (sessions/.live/.records.lock, held by the kernel), so what one of them has written and
# reported is not lost to another: `aib sessions log`, `aib check run` and the end of a
# session (Claude's hook, Codex's hook, the wrapper of `aib start`). A review of 1.18 found
# each of these by reading; the stubs below hold a command still at the moment that matters.
set -uo pipefail
AIB="$(cd "$(dirname "$0")/.." && pwd)/bin/aib"
fail() { echo "FAIL: $1"; FAILED=1; }
pass() { echo "PASS: $1"; }
FAILED=0
TMP="$(mktemp -d)"; trap 'kill "$P" 2>/dev/null; rm -rf "$TMP"' EXIT
export HOME="$TMP/home" AIB_NO_UPDATE_CHECK=1 AIB_CODEX_HOOKS=0 AIB
unset MAP_SESSION_ID CODEX_SESSION_ID CLAUDE_CODE_SESSION_ID CLAUDECODE CLAUDE_ENV_FILE AIB_WRAPPER_SESSION_ID AIB_WRAPPER_ROOT AIB_LIVE_CLIENT AIB_LIVE_LSTART AIB_CHECK_TIMEOUT
mkdir -p "$HOME" "$TMP/b" "$TMP/bin"; cd "$TMP/b" || exit 1
touch agent.yaml
sleep 600 & P=$!
export AIB_LIVE_PID="$P"
L=sessions/.live/.records.lock
n=0

payload() { printf '{"session_id":"%s","transcript_path":"","hook_event_name":"%s","source":"startup"}' "$1" "$2"; }
# start: a new Claude session with a Task and a Log line; sets U (its conversation), S and F.
start() {
    n=$((n + 1)); U="$(printf '%08d-1111-4111-8111-111111111111' "$n")"
    S="$(payload "$U" SessionStart | "$AIB" hook start claude 2>/dev/null | sed -n 's/^\[AIB SESSION\] Your session file: sessions\/\(.*\)\.md$/\1/p')"
    F="sessions/$S.md"; [ -f "$F" ] || { echo "FAIL: no session to begin with"; exit 1; }
    perl -0pi -e 's/^- \*\*Task\*\*: .*$/- **Task**: 시험/m; s/(## Log\n(?:<!--.*\n)*)/$1- [09:00] 처음 → 끝\n/' "$F"
}
end() { payload "$1" SessionEnd | "$AIB" hook end claude >/dev/null 2>&1; }
log() { "$AIB" sessions log --session "$S" "$1" > "$TMP/log.out" 2> "$TMP/log.err"; }
header() { sed -n "s/^- \*\*$1\*\*: //p" "$F"; }
sealed() { shasum -a 256 -c "sessions/.seals/$S.sha256" >/dev/null 2>&1; }
# stub <command> <words in its arguments> <before|after> <shell>: run <shell> once, around that call.
stub() {
    {   printf '#!/bin/bash\nhit=0; case "$*" in *%q*) [ ! -e "%s/armed" ] || { rm -f "%s/armed"; hit=1; } ;; esac\n' "$2" "$TMP" "$TMP"
        [ "$3" = after ] || printf '[ $hit = 0 ] || { %s\n}\n' "$4"
        printf '"$(PATH=/usr/bin:/bin command -v %s)" "$@"; rc=$?\n' "$1"
        [ "$3" = before ] || printf '[ $hit = 0 ] || { %s\n}\n' "$4"
        printf 'exit $rc\n'
    } > "$TMP/bin/$1"
    chmod +x "$TMP/bin/$1"; touch "$TMP/armed"
}
unstub() { rm -f "$TMP/bin"/* "$TMP/armed"; }
stubbed() { PATH="$TMP/bin:$PATH" "$@"; }
# hold <seconds>: another process has the lock for so long; its PID in $H.
hold() {
    mkdir -p sessions/.live
    perl -MFcntl=:flock -e 'open(my $f, ">>", shift) or die; flock($f, LOCK_EX) or die; open(my $o, ">", shift); close $o; select(undef, undef, undef, shift)' "$L" "$TMP/held" "$1" & H=$!
    while [ ! -e "$TMP/held" ]; do sleep 0.02; done; rm -f "$TMP/held"
}
since() { perl -MTime::HiRes=time -e 'printf "%d", (time - $ARGV[0]) * 1000' "$1"; }
now() { perl -MTime::HiRes=time -e 'printf "%.3f", time'; }

# --- 1. The lock ---------------------------------------------------------------------------
start; hold 1; at="$(now)"
log "기다림" && [ "$(since "$at")" -ge 700 ] && grep -q '\] 기다림$' "$F" && pass "a lock in use is waited for" || fail "lock in use: $(since "$at") ms, $(cat "$TMP/log.err")"
hold 60; kill -9 "$H"; wait "$H" 2>/dev/null; at="$(now)"
log "죽은 뒤" && [ "$(since "$at")" -lt 3000 ] && pass "a holder that was killed holds nothing" || fail "killed holder: $(since "$at") ms, $(cat "$TMP/log.err")"
[ -f "$L" ] && [ "$(find sessions/.live -mindepth 1 -maxdepth 1 -name '.*' ! -name .records.lock)" = "" ] \
    && pass "only the lock file is left" || fail "left: $(find sessions/.live -mindepth 1 -maxdepth 1 -name '.*')"
# Two commands at once after a killed one: the first is held still right after it got the
# lock, and the second has to wait for it.
start; hold 60; kill -9 "$H"; wait "$H" 2>/dev/null
stub mktemp ".records-tmp" before 'sleep 1.5'; stubbed "$AIB" sessions log --session "$S" "먼저 온 쪽" >/dev/null 2>&1 & first=$!
i=0; while [ -e "$TMP/armed" ] && [ "$i" -lt 200 ]; do sleep 0.02; i=$((i + 1)); done; at="$(now)"
"$AIB" check run --session "$S" -- true >/dev/null 2>&1; ms="$(since "$at")"; wait "$first" && ok=0 || ok=1
[ ! -e "$TMP/armed" ] && [ "$ms" -ge 1000 ] && [ "$ok" = 0 ] && grep -q '\] 먼저 온 쪽$' "$F" && [[ "$(header Check)" == *"aib check run"* ]] \
    && pass "after a killed command two do not both get in" || fail "two at once: held $([ -e "$TMP/armed" ] && echo no || echo yes), the second took $ms ms, the first ended with $ok, $(grep -c '먼저 온 쪽' "$F") line, Check $(header Check)"
unstub

# --- 2. The session ends while the check runs -----------------------------------------------
start; payload "$U" SessionEnd > "$TMP/end.json"
"$AIB" check run --session "$S" -- '"$AIB" hook end claude < '"$TMP/end.json" > "$TMP/run.out" 2>&1; rc=$?
[ "$rc" = 0 ] && [ "$(header Status)" = completed ] && [ "$(header Check)" = "(pending)" ] && sealed \
    && pass "ended while the check ran: the record stays as it was sealed" || fail "ended meanwhile: exit $rc, $(header Status), Check $(header Check), seal $(sealed && echo ok || echo broken)"
[ "$(jq -c '[.result, .check_line]' "sessions/.checks/runs/$S.json")" = '["pass",null]' ] && grep -q '끝난 세션' "$TMP/run.out" \
    && pass "the run is on record, and the text says why Check is not" || fail "record: $(cat "sessions/.checks/runs/$S.json" "$TMP/run.out")"

# --- 3. A line that was reported as written stays when the session ends -------------------------
# ends <what> <pid of the end>: the end has read the record and is about to replace it.
ends() {
    sleep 0.7; if log "마지막 줄"; then ok=yes; else ok=no; fi; wait "$2"
    if [ "$ok" = yes ] && ! grep -q '\] 마지막 줄$' "$F"; then fail "$1: aib said the line was written, and it is gone"
    elif [ "$(header Status)" != completed ]; then fail "$1: Status $(header Status)"
    elif ! sealed; then fail "$1: the seal does not fit the record"
    else pass "$1: a line beside it is written or refused, not lost ($ok)"; fi
    unstub
}
start; stub sed "$F" after 'sleep 1.5'; payload "$U" SessionEnd | stubbed "$AIB" hook end claude >/dev/null 2>&1 & ends "Claude's end" $!
codex() { jq -n --arg e "$1" '{hook_event_name: $e, session_id: "cdx-lock"}' | AIB_LIVE_PID=$$ "$AIB" hook native codex >/dev/null 2>&1; }
codex SessionStart; S="codex-native-$(printf %s cdx-lock | shasum -a 256 | cut -d' ' -f1)"; F="sessions/$S.md"
stub sed "$F" after 'sleep 1.5'; ( PATH="$TMP/bin:$PATH"; codex SessionEnd ) & ends "Codex's end" $!
mkdir -p "$TMP/client"; printf '#!/bin/bash\n[ "${1:-}" != --version ] || exit 0\nbasename "$(ls -t sessions/codex-2*.md | head -1)" .md > "%s/wrapped"\nwhile [ ! -e "%s/go" ]; do sleep 0.05; done\n' "$TMP" "$TMP" > "$TMP/client/codex"; chmod +x "$TMP/client/codex"
( export AIB_LIVE_PID="" PATH="$TMP/client:$TMP/bin:$PATH" AIB_CLIENT_DIRS="$TMP/client"; exec "$AIB" start codex "래퍼" ) >"$TMP/wrap.out" 2>&1 </dev/null & w=$!
i=0; while [ ! -s "$TMP/wrapped" ] && [ "$i" -lt 100 ]; do sleep 0.1; i=$((i + 1)); done
S="$(cat "$TMP/wrapped" 2>/dev/null)"; F="sessions/$S.md"
if [ -f "$F" ]; then stub sed "$F" after 'sleep 1.5'; touch "$TMP/go"; ends "the wrapper's end" "$w"; else touch "$TMP/go"; fail "aib start codex made no session: $(cat "$TMP/wrap.out")"; fi

# Two ends of one session: the second knew its session before the first one was through.
start; stub mktemp "SESSIONS.md." before 'sleep 2'; payload "$U" SessionEnd | stubbed "$AIB" hook end claude >/dev/null 2>&1 & late=$!
i=0; while [ -e "$TMP/armed" ] && [ "$i" -lt 200 ]; do sleep 0.02; i=$((i + 1)); done
end "$U"; [ "$(header Status)" = completed ] && sealed || fail "the first end: $(header Status)"
wait "$late"; rc=$?
[ ! -e "$TMP/armed" ] && [ "$rc" = 0 ] && sealed && [ "$(grep -c '^## Summary' "$F")" = 1 ] \
    && pass "a second end leaves the sealed record alone" || fail "second end: exit $rc, $(grep -c '^## Summary' "$F") summaries, seal $(sealed && echo ok || echo broken)"
unstub
# An agent that wrote completed itself: its session is not sealed yet, so the end still does its part.
start; perl -pi -e 's/^- \*\*Status\*\*: active/- **Status**: completed/' "$F"; end "$U"
sealed && [ "$(grep -c '^## Summary' "$F")" = 1 ] && pass "a session the agent marked completed is still closed and sealed" || fail "marked by the agent: $(grep -c '^## Summary' "$F") summaries, seal $(sealed && echo ok || echo none)"

# A hook may be cut off after a second: it waits a moment, then goes on without the lock.
start; hold 6; at="$(now)"; end "$U"; rc=$?; ms="$(since "$at")"; kill "$H"; wait "$H" 2>/dev/null
[ "$rc" = 0 ] && [ "$ms" -lt 3000 ] && [ "$(header Status)" = completed ] && sealed && pass "an end does not wait long for the lock ($ms ms)" || fail "end with the lock taken: exit $rc, $ms ms, $(header Status)"
start; mkdir -p sessions/.live; rm -f "$L"; mkdir "$L"
end "$U" && [ "$(header Status)" = completed ] && sealed && pass "no lock to be had: the session ends as usual" || fail "a folder instead of the lock file: $(header Status)"
start; log "x" && fail "aib sessions log went on without the lock" || pass "aib sessions log does not write without the lock"
"$AIB" check run --session "$S" -- true > "$TMP/run.out" 2>&1; rc=$?
[ "$rc" = 0 ] && [ "$(header Check)" = "(pending)" ] && [ "$(jq -c '[.result, .check_line]' "sessions/.checks/runs/$S.json")" = '["pass",null]' ] \
    && pass "aib check run keeps the result without it" || fail "check run without the lock: exit $rc, $(cat "$TMP/run.out")"
rmdir "$L"

# --- 4. Two checks at once: the Check line and the record are of the same run -----------------------
start; stub mktemp "checks/runs/" before 'sleep 1.5'
stubbed "$AIB" check run --session "$S" --json -- 'exit 3' > "$TMP/a.json" 2>/dev/null & a=$!
sleep 0.8; "$AIB" check run --session "$S" --json -- true > "$TMP/b.json" 2>/dev/null; wait "$a"; unstub
[ "$(jq -r .check_line "sessions/.checks/runs/$S.json")" = "$(header Check)" ] && pass "Check and record are of the same run" \
    || fail "Check: $(header Check) / record: $(jq -r .check_line "sessions/.checks/runs/$S.json")"
[ "$(jq -r .command "$TMP/a.json")/$(jq -r .command "$TMP/b.json")" = "exit 3/true" ] && pass "--json shows its own run" || fail "--json: $(jq -c .command "$TMP/a.json" "$TMP/b.json" | tr '\n' ' ')"

# --- 5. The agent edits the record while aib check run rewrites it ------------------------------------
start; stub perl "aib check run, exit 0" after "/usr/bin/sed 's/^- \*\*Task\*\*: .*/- **Task**: 방금 고침/' '$PWD/$F' > '$TMP/edited'; /bin/cat '$TMP/edited' > '$PWD/$F'"
stubbed "$AIB" check run --session "$S" -- true >/dev/null 2>&1
[ ! -e "$TMP/armed" ] && [ "$(header Task)" = "방금 고침" ] && [[ "$(header Check)" == *"aib check run, exit 0"* ]] \
    && pass "the edit stays, and so does the Check" || fail "edit during check run: Task $(header Task), Check $(header Check)"
unstub
exit "$FAILED"
