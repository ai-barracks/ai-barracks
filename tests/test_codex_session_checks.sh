#!/usr/bin/env bash
# 1.8.1: Codex sessions get the end-of-session checks. Before, only Claude's
# `hook end` ran them: Codex's native SessionEnd and the `aib start` wrapper
# closed and sealed the file without a verdict, and Codex's SessionStart
# injected no violations or blockers. Now every path records one read-only
# verdict per session, the next SessionStart (Claude or Codex) catches up on
# ended sessions nobody checked, and Codex's SessionStart carries the same
# remediation as Claude's.
set -uo pipefail
export AIB_USAGE=off   # also when run alone: nothing into the real ~/.aib/usage
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL: $1"; exit 1; }
pass() { echo "PASS: $1"; }
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
export AIB_LIVE_PID=$$ AIB_LIVE_LSTART="test" CODEX_HOME="$TMP/codex-home" AIB_CATCHUP_SINCE=20200101 AIB_CHECK_SINCE=20200101
unset AIB_WRAPPER_SESSION_ID AIB_WRAPPER_ROOT
mkdir -p "$TMP/b"; cd "$TMP/b" || fail cd
touch AGENTS.md agent.yaml
hook() { jq -n --arg event "$1" --arg sid "$2" '{hook_event_name:$event,session_id:$sid}' | "$ROOT/bin/aib" hook native codex; }
ctx_of() { jq -r '.hookSpecificOutput.additionalContext' "$1"; }
sid_of() { ctx_of "$1" | sed -n 's/.*session file: .*sessions\/\(.*\)\.md$/\1/p'; }

# fill <file>: a session with a Task, Log entries, a decision, a blocker and no Check result.
fill() {
    python3 - "$1" <<'PY'
import sys
p = sys.argv[1]; t = open(p).read()
t = t.replace("- **Task**: (pending)", "- **Task**: 릴리스 노트 초안", 1)
t = t.replace("<!-- Format: - [HH:MM] <사용자 요청 요약> → <수행 결과/상태> -->\n",
              "<!-- Format: - [HH:MM] <사용자 요청 요약> → <수행 결과/상태> -->\n- [10:00] 초안 → 완료\n- [10:30] 검토 → 완료\n", 1)
t = t.replace("<!-- 해소되지 않은 블로커 -->\n", "<!-- 해소되지 않은 블로커 -->\n- 배포 대상 버전 미정\n", 1)
open(p, "w").write(t)
PY
}

# --- 1. Codex native SessionEnd records the verdict -----------------------------
hook SessionStart one > s1 || fail "SessionStart one"
SID1=$(sid_of s1); [ -n "$SID1" ] || fail "no Codex session id: $(cat s1)"
fill "sessions/$SID1.md"
hook SessionEnd one || fail "SessionEnd one"
grep -q '^- \*\*Status\*\*: completed' "sessions/$SID1.md" || fail "Codex session not completed"
[ -f "sessions/$SID1.violations" ] || fail "Codex SessionEnd recorded no verdict"
grep -q '^CHECK_MISSING' "sessions/$SID1.violations" || fail "CHECK_MISSING missing for a dateless Codex id: $(cat "sessions/$SID1.violations")"
grep -q '^GROWTH_MISSING' "sessions/$SID1.violations" || fail "GROWTH_MISSING missing"
grep -q '^UNRESOLVED_BLOCKERS' "sessions/$SID1.violations" || fail "UNRESOLVED_BLOCKERS missing"
[ -f "sessions/.seals/$SID1.sha256" ] || fail "Codex session not sealed"
[ "$("$ROOT/bin/aib" sessions verify --quiet >/dev/null 2>&1; echo $?)" = 0 ] || fail "the verdict changed a sealed file"
[ "$(cat sessions/.checks/.gitignore)" = '*' ] || fail "check markers must ignore themselves"
pass "Codex SessionEnd: verdict recorded (dateless ID uses Started), file sealed and unchanged"

# --- 2. The next Codex SessionStart delivers it, with the blockers --------------
hook SessionStart two > s2 || fail "SessionStart two"
jq -e '.hookSpecificOutput.hookEventName == "SessionStart"' s2 >/dev/null || fail "SessionStart is not Codex JSON: $(cat s2)"
[ "$(jq -s length s2)" = 1 ] || fail "more than one JSON value on stdout"
ctx_of s2 | grep -q "\[AIB VIOLATION\] Previous session $SID1" || fail "Codex SessionStart did not deliver violations: $(ctx_of s2)"
ctx_of s2 | grep -q '\[AIB BLOCKER\]' || fail "Codex SessionStart did not carry blockers over"
ctx_of s2 | grep -q '배포 대상 버전 미정' || fail "blocker text missing"
[ -f "sessions/$SID1.violations.delivered" ] && [ ! -f "sessions/$SID1.violations" ] || fail "violations not marked delivered"
SID2=$(sid_of s2)
pass "Codex SessionStart: violations delivered once, blockers carried over"

# 1.18: very long blockers (`aib sessions log` makes them easy) do not fit in one argument
# of a command; the start must neither fail nor lose the session it names.
awk 'BEGIN { print "# Session: codex-long\n\n- **Status**: completed\n- **Task**: x\n\n## Blockers"; for (i = 0; i < 24000; i++) printf "- 막힘 %d: 아주 긴 기록의 한 줄이다. 계속 이어진다.\n", i }' > sessions/codex-long.md
[ "$(wc -c < sessions/codex-long.md)" -gt 1100000 ] || fail "the fixture is too short"
hook SessionStart long > s-long 2> e-long || fail "SessionStart with long blockers: $(cut -c1-200 e-long)"
ctx_of s-long | grep -q '막힘 23999' && [ -f "sessions/$(sid_of s-long).md" ] || fail "long blockers: the context is not whole ($(wc -c < s-long) bytes)"
hook SessionEnd long; rm -f sessions/codex-long.md "sessions/$(sid_of s-long).md"
pass "Codex SessionStart: blockers of over a megabyte"

# --- 3. A session whose SessionEnd never ran is caught up at the next start -----
hook SessionStart three > s3 || fail "SessionStart three"
SID3=$(sid_of s3)
fill "sessions/$SID3.md"
# Simulate a cut-short end: closed (e.g. by `aib sessions gc`) but never checked.
python3 - "sessions/$SID3.md" <<'PY'
import sys
p = sys.argv[1]; t = open(p).read()
open(p, "w").write(t.replace("- **Status**: active", "- **Status**: interrupted", 1))
PY
[ ! -e "sessions/.checks/$SID3" ] || fail "fixture already checked"
hook SessionStart four > s4 || fail "SessionStart four"
ctx_of s4 | grep -q "\[AIB VIOLATION\] Previous session $SID3" || fail "unchecked session not caught up: $(ctx_of s4)"
[ -e "sessions/.checks/$SID3" ] || fail "catch-up left no marker"
hook SessionStart five > s5 || fail "SessionStart five"
ctx_of s5 | grep -q "\[AIB VIOLATION\] Previous session $SID3" && fail "caught-up violations delivered twice"
pass "catch-up: an ended session nobody checked is checked once at the next start"

# --- 4. Catch-up skips sessions before AIB_CATCHUP_SINCE and active ones ---------
hook SessionStart six > s6 || fail "SessionStart six"
SID6=$(sid_of s6)
fill "sessions/$SID6.md"
python3 - "sessions/$SID6.md" <<'PY'
import sys
p = sys.argv[1]; t = open(p).read()
t = t.replace("- **Status**: active", "- **Status**: completed", 1)
import re
t = re.sub(r"- \*\*Started\*\*: \d{4}-\d{2}-\d{2}", "- **Started**: 2026-01-02", t, count=1)
open(p, "w").write(t)
PY
AIB_CATCHUP_SINCE=20261215 hook SessionStart seven > s7 || fail "SessionStart seven"
[ -e "sessions/.checks/$SID6" ] && fail "a session before AIB_CATCHUP_SINCE was caught up"
[ -e "sessions/.checks/$SID2" ] && fail "an active session was checked"
pass "catch-up: older than AIB_CATCHUP_SINCE and active sessions are left alone"

# --- 5. Claude's hook start catches up on a Codex session too -------------------
hook SessionStart eight > s8 || fail "SessionStart eight"
SID8=$(sid_of s8)
fill "sessions/$SID8.md"
python3 - "sessions/$SID8.md" <<'PY'
import sys
p = sys.argv[1]; t = open(p).read()
open(p, "w").write(t.replace("- **Status**: active", "- **Status**: interrupted", 1))
PY
cp "$ROOT/templates/SESSIONS.md" SESSIONS.md.claude 2>/dev/null || true
"$ROOT/bin/aib" hook start claude > claude.out 2>/dev/null || fail "claude hook start"
grep -q "\[AIB VIOLATION\] Previous session $SID8" claude.out || fail "Claude hook start did not catch up a Codex session: $(cat claude.out)"
CSID=$(cat sessions/.active)
"$ROOT/bin/aib" hook end claude >/dev/null 2>&1
pass "Claude hook start: catches up on Codex sessions"

# --- 6. Claude hook end still records its own verdict (force) -------------------
"$ROOT/bin/aib" hook start claude >/dev/null 2>&1 || fail "claude hook start 2"
CSID2=$(cat sessions/.active)
fill "sessions/$CSID2.md"
"$ROOT/bin/aib" hook end claude >/dev/null 2>"$TMP/end.err"
grep -q '^GROWTH_MISSING' "sessions/$CSID2.violations" || fail "Claude hook end verdict missing"
grep -q 'NO growth updates' "$TMP/end.err" || fail "Claude hook end no longer warns about growth"
grep -q '^## Summary (auto-generated)' "sessions/$CSID2.md" || fail "Claude summary missing"
[ -e "sessions/.checks/$CSID2" ] || fail "Claude hook end left no marker"
# An empty Claude session is still deleted, marker included.
"$ROOT/bin/aib" hook start claude >/dev/null 2>&1
CSID3=$(cat sessions/.active)
"$ROOT/bin/aib" hook end claude >/dev/null 2>&1
[ ! -f "sessions/$CSID3.md" ] && [ ! -e "sessions/.checks/$CSID3" ] || fail "empty Claude session not deleted with its marker"
pass "Claude hook end: verdict, warning, summary, empty-session deletion unchanged"

# --- 7. The aib start wrapper records a verdict at exit -------------------------
mkdir -p "$TMP/stub"
printf '#!/bin/sh\nexit 0\n' > "$TMP/stub/codex"; chmod +x "$TMP/stub/codex"
# script(1) differs between BSD and util-linux: a stub that runs the command.
cat > "$TMP/stub/script" <<'SH'
#!/bin/sh
shift; raw="$1"; shift; : > "$raw"; exec "$@"
SH
chmod +x "$TMP/stub/script"
before=$(ls sessions/*.md | wc -l)
PATH="$TMP/stub:$PATH" AIB_NO_UPDATE_CHECK=1 "$ROOT/bin/aib" start codex "wrapper task" </dev/null >/dev/null 2>&1 || fail "aib start codex failed"
WSID=$(ls -t sessions/codex-2*.md 2>/dev/null | head -1 | xargs -n1 basename 2>/dev/null | sed 's/\.md$//')
[ -n "$WSID" ] || fail "wrapper session file missing"
[ -e "sessions/.checks/$WSID" ] || fail "wrapper exit recorded no verdict"
pass "aib start wrapper: verdict recorded at exit"

# --- 8. Catch-up looks only at the newest files, and reads their headers right ---
# It runs inside SessionStart (Codex gives the hook 3 s); scanning every file cost
# 32 s for 2,500 ended sessions on macOS CI.
mkdir -p "$TMP/c/sessions"; cd "$TMP/c" || fail cd
touch AGENTS.md agent.yaml
ended() {   # ended <sid> <extra header line> [body]
    printf -- '# Session: %s\n- **Status**: completed\n- **Started**: 2026-12-15 09:00\n%b- **Task**: t\n\n## Log\n- [09:00] a\n- [09:10] b\n%b' \
        "$1" "$2" "${3:-}" > "sessions/$1.md"
}
# Explicit mtimes (oldest first) so `ls -t` order never depends on timing:
# old-oldest falls past the newest 20; the hook's own new file is newer than all.
ended old-oldest ""; touch -t 202601010800.00 sessions/old-oldest.md
for i in $(seq 1 17); do
    ended "newer-$i" ""; touch -t "202601010900.$(printf '%02d' "$i")" "sessions/newer-$i.md"
done
ended twice-status "- **Status**: active\n"; touch -t 202601010901.00 sessions/twice-status.md
ended summarized "" "\n## Summary (auto-generated)\n- done\n"; touch -t 202601010901.01 sessions/summarized.md
ended fenced ""
python3 - sessions/fenced.md <<'PY'
import sys
p = sys.argv[1]; t = open(p).read()
t = t.replace("- **Status**: completed", "```\n- **Status**: active\n```\n- **Status**: completed", 1)
open(p, "w").write(t)
PY
touch -t 202601010902.00 sessions/fenced.md
# Most of the window is already checked: fewer than 5 to do inside it, so only the
# window (not the 5-per-start cap) keeps old-oldest out.
mkdir -p sessions/.checks; for i in $(seq 1 15); do : > "sessions/.checks/newer-$i"; done
hook SessionStart nine > s9 || fail "SessionStart nine"
[ -e sessions/.checks/old-oldest ] && fail "a session past the newest 20 files was caught up"
[ -e sessions/.checks/twice-status ] && fail "a Status written twice was read as ended"
[ -e sessions/.checks/summarized ] && fail "a session with the old Summary marker was checked again"
[ -e sessions/.checks/fenced ] || fail "a Status in a code block hid the real one"
[ -e sessions/.checks/newer-16 ] && [ -e sessions/.checks/newer-17 ] || fail "unchecked sessions in the window were not caught up"
pass "catch-up: only the newest 20 files; headers read as aib reads them"

echo "PASS: Codex and wrapper sessions get the end-of-session checks"
