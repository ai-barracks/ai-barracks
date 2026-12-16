#!/usr/bin/env bash
# 1.12: the SESSIONS.md row of a running session follows its session file — Working On
# is the session's Task once the agent writes one, Last Update is the time of the last
# prompt or turn end. Other sessions read this table at start (the "Other active
# sessions" block), so a row stuck at "(starting)" tells them nothing.
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
AIB_BIN="${SCRIPT_DIR}/../bin/aib"
fail() { echo "FAIL: $1"; exit 1; }
pass() { echo "PASS: $1"; }
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
cd "$TMP"; mkdir -p sessions; touch agent.yaml

AIB_SOURCE_ONLY=1 source "$AIB_BIN"
set +e

header='| Session ID | Client | Started | Last Update | Working On |
|------------|--------|---------|-------------|------------|'
mk_session() { printf -- '- **Client**: Claude Code\n- **Task**: %s\n- **Status**: active\n\n## Log\n' "$2" > "sessions/$1.md"; }
row_of() { grep "^| $1 " SESSIONS.md; }
col() { row_of "$1" | awk -F'|' -v c="$2" '{ v=$c; sub(/^ +/, "", v); sub(/ +$/, "", v); print v }'; }

# A) Task written -> Working On follows, Last Update moves, other rows untouched
printf '%s\n| s1 | Claude Code | 12-16 09:00 | 12-16 09:00 | (starting) |\n| s2 | Codex CLI | 12-16 09:05 | 12-16 09:05 | other work |\n' "$header" > SESSIONS.md
mk_session s1 "배럭 표 갱신 버그 고치기"
AIB_NOW_SHORT="12-16 10:30" _aib_sessions_row_sync s1
[ "$(col s1 6)" = "배럭 표 갱신 버그 고치기" ] || fail "A: Working On should be the session Task (got '$(col s1 6)')"
[ "$(col s1 5)" = "12-16 10:30" ] || fail "A: Last Update should move (got '$(col s1 5)')"
[ "$(col s1 4)" = "12-16 09:00" ] || fail "A: Started must not change"
[ "$(row_of s2)" = "| s2 | Codex CLI | 12-16 09:05 | 12-16 09:05 | other work |" ] || fail "A: other rows must stay byte-identical"
head -2 SESSIONS.md | diff - <(printf '%s\n' "$header") >/dev/null || fail "A: header must stay"
pass "row follows Task, Last Update moves, other rows untouched"

# B) Task still (pending) -> keep what the row has (e.g. the aib start task), only Last Update moves
printf '%s\n| s3 | Claude Code | 12-16 09:00 | 12-16 09:00 | /learning-mode 스택 |\n' "$header" > SESSIONS.md
mk_session s3 "(pending)"
AIB_NOW_SHORT="12-16 11:00" _aib_sessions_row_sync s3
[ "$(col s3 6)" = "/learning-mode 스택" ] || fail "B: a pending Task must not erase the row's task"
[ "$(col s3 5)" = "12-16 11:00" ] || fail "B: Last Update should still move"
pass "pending Task keeps the row's task"

# C) a Task with table breakers is one cell: '|' becomes '/', long text is cut with …
long="$(printf 'x%.0s' $(seq 1 200))"
printf '%s\n| s4 | Claude Code | 12-16 09:00 | 12-16 09:00 | (starting) |\n' "$header" > SESSIONS.md
mk_session s4 "A | B ${long}"
AIB_NOW_SHORT="12-16 11:05" _aib_sessions_row_sync s4
[ "$(row_of s4 | awk -F'|' '{print NF}')" = "7" ] || fail "C: row must keep exactly five cells"
case "$(col s4 6)" in "A / B x"*"…") ;; *) fail "C: expected 'A / B x…' got '$(col s4 6)'" ;; esac
chars() { perl -CS -ne 'chomp; print length'; }
[ "$(col s4 6 | chars)" -le 80 ] || fail "C: Working On should be cut to 80 characters"
# Korean is cut on a character boundary (the cell stays valid UTF-8)
ko="$(printf '가나다라마바사아자차%.0s' $(seq 1 12))"
printf '%s\n| s4k | Claude Code | 12-16 09:00 | 12-16 09:00 | (starting) |\n' "$header" > SESSIONS.md
mk_session s4k "$ko"
AIB_NOW_SHORT="12-16 11:06" _aib_sessions_row_sync s4k
col s4k 6 | iconv -f UTF-8 -t UTF-8 >/dev/null 2>&1 || fail "C: cut Korean task must stay valid UTF-8"
[ "$(col s4k 6 | chars)" = 80 ] || fail "C: Korean task should be 80 characters (got $(col s4k 6 | chars))"
pass "pipes and long tasks stay in one cell"

# D) no row, no session file, no SESSIONS.md -> no-op, no stray files
printf '%s\n| s5 | Claude Code | 12-16 09:00 | 12-16 09:00 | (starting) |\n' "$header" > SESSIONS.md
before="$(cat SESSIONS.md)"
AIB_NOW_SHORT="12-16 12:00" _aib_sessions_row_sync nosuch
[ "$(cat SESSIONS.md)" = "$before" ] || fail "D: unknown session must not change the table"
AIB_NOW_SHORT="12-16 12:00" _aib_sessions_row_sync s5   # row but no session file
[ "$(col s5 6)" = "(starting)" ] || fail "D: missing session file keeps Working On"
rm -f SESSIONS.md
AIB_NOW_SHORT="12-16 12:00" _aib_sessions_row_sync s5; rc=$?
[ "$rc" = 0 ] || fail "D: missing SESSIONS.md must be a quiet no-op"
[ -z "$(ls -A . | grep -vE '^(sessions|agent\.yaml)$')" ] || fail "D: no stray temp files (found: $(ls -A))"
pass "unknown session / missing files are no-ops"

# E) hook wiring: a Claude Stop event syncs the row of the session the pid maps to
printf '%s\n| s6 | Claude Code | 12-16 09:00 | 12-16 09:00 | (starting) |\n' "$header" > SESSIONS.md
mk_session s6 "hook에서 갱신"
echo s6 > sessions/.active
AIB_LIVE_PID=$$ AIB_LIVE_LSTART=x cmd_hook_event claude Stop </dev/null
[ "$(col s6 6)" = "hook에서 갱신" ] || fail "E: Stop hook should sync the row (got '$(col s6 6)')"
printf '%s\n| s6 | Claude Code | 12-16 09:00 | 12-16 09:00 | (starting) |\n' "$header" > SESSIONS.md
AIB_LIVE_PID=$$ AIB_LIVE_LSTART=x cmd_hook_event claude PreToolUse </dev/null
[ "$(col s6 6)" = "(starting)" ] || fail "E: tool events must not rewrite the table (every tool call would)"
pass "Stop hook syncs the row; tool events do not"

# F) a row appended while the sync was rewriting (another session's SessionStart does
#    `echo >> SESSIONS.md` without a lock) must survive: the sync rewrites only the
#    file it read, and tries again on the new one
printf '%s\n| s7 | Claude Code | 12-16 09:00 | 12-16 09:00 | (starting) |\n' "$header" > SESSIONS.md
mk_session s7 "경쟁 중에도 행 유지"
eval "$(declare -f _aib_index_swap | sed '1s/_aib_index_swap/_orig_index_swap/')"
raced=0
_aib_index_swap() {   # the first swap finds a row appended after the read
    if [ "$raced" = 0 ]; then raced=1; echo "| newcomer | Codex CLI | 12-16 11:59 | 12-16 11:59 | (starting) |" >> SESSIONS.md; fi
    _orig_index_swap "$@"
}
AIB_NOW_SHORT="12-16 12:00" _aib_sessions_row_sync s7
grep -q '^| newcomer |' SESSIONS.md || fail "F: a row appended during the sync was lost"
[ "$(col s7 6)" = "경쟁 중에도 행 유지" ] || fail "F: the retry should still sync the row (got '$(col s7 6)')"
[ -z "$(ls -A . | grep -vE '^(sessions|agent\.yaml|SESSIONS\.md)$')" ] || fail "F: no stray temp files (found: $(ls -A))"
eval "$(declare -f _orig_index_swap | sed '1s/_orig_index_swap/_aib_index_swap/')"
pass "a row appended during the sync survives"

# G) a running session whose row is gone (lost to another writer's rewrite: the
#    other rewriters do not lock either) gets it back at its next prompt or turn end;
#    an ended session's row is never put back
printf '%s\n| s2 | Codex CLI | 12-16 09:05 | 12-16 09:05 | other work |\n' "$header" > SESSIONS.md
printf -- '- **Client**: Codex CLI\n- **Started**: 2026-12-16 09:10\n- **Status**: active\n- **Task**: 잃은 행 복구\n\n## Log\n' > sessions/s8.md
AIB_NOW_SHORT="12-16 12:30" _aib_sessions_row_sync s8
[ "$(row_of s8)" = "| s8 | Codex CLI | 12-16 09:10 | 12-16 12:30 | 잃은 행 복구 |" ] || fail "G: a running session's lost row should come back (got '$(row_of s8)')"
[ "$(row_of s2)" = "| s2 | Codex CLI | 12-16 09:05 | 12-16 09:05 | other work |" ] || fail "G: other rows must stay"
printf -- '- **Client**: Claude Code\n- **Started**: 2026-12-16 09:20\n- **Status**: active\n- **Task**: (pending)\n\n## Log\n' > sessions/s10.md
AIB_NOW_SHORT="12-16 12:31" _aib_sessions_row_sync s10
[ "$(row_of s10)" = "| s10 | Claude Code | 12-16 09:20 | 12-16 12:31 | (starting) |" ] || fail "G: pending Task comes back as (starting) (got '$(row_of s10)')"
printf -- '- **Client**: Claude Code\n- **Started**: 2026-12-16 09:30\n- **Status**: completed\n- **Task**: 끝난 일\n\n## Log\n' > sessions/s9.md
AIB_NOW_SHORT="12-16 12:32" _aib_sessions_row_sync s9
row_of s9 >/dev/null && fail "G: an ended session's row must not come back"
pass "a running session's lost row comes back; an ended one's does not"

echo "ALL PASS (test_sessions_row_sync.sh)"
