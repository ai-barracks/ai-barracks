#!/usr/bin/env bash
# Done·Check (aib 1.8.0): a session states how it ends (Done) and how it is
# verified (Check), and records the Check result after "→" when it ends.
# `hook end` warns (CHECK_MISSING, never blocks) when a session the protocol
# applies to ends without a result. It applies to sessions whose ID date is on
# or after AIB_CHECK_SINCE (default: the day after 1.8.0), with a Task and at
# least one Log entry. A result is any text after "→": 통과, 실패, 생략: 사유,
# 미실시 — "not done" honestly recorded is not a warning.
set -uo pipefail
export AIB_USAGE=off   # also when run alone: nothing into the real ~/.aib/usage
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
AIB_BIN="${SCRIPT_DIR}/../bin/aib"
fail() { echo "FAIL: $1"; exit 1; }
pass() { echo "PASS: $1"; }

TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
AIB_SOURCE_ONLY=1 source "$AIB_BIN"
set +e

[ "$_AIB_CHECK_SINCE_DEFAULT" = "20261211" ] || fail "default start date is the day after 1.8.0 (20261211): $_AIB_CHECK_SINCE_DEFAULT"

mkdir -p "$TMP/b/sessions"
cp "$TEMPLATE_DIR/SESSIONS.md" "$TMP/b/SESSIONS.md"
touch "$TMP/b/agent.yaml"
cd "$TMP/b" || fail "cd"
HOLDER_PID=$$

# --- the template has the two lines, right under Task --------------------------
AIB_LIVE_PID=$HOLDER_PID "$AIB_BIN" hook start claude > "$TMP/start.out" 2>/dev/null || fail "hook start failed"
SID="$(cat sessions/.active)"
HEAD="$(grep -A3 '^- \*\*Task\*\*:' "sessions/${SID}.md")"
[ "$HEAD" = $'- **Task**: (pending)\n- **Done**: (pending)\n- **Check**: (pending)\n- **Continues**: (없음)' ] || fail "template: Task, Done, Check, Continues: $HEAD"
grep -q 'Done' "$TMP/start.out" && grep -q 'Check' "$TMP/start.out" || fail "hook start tells the agent about Done/Check"
AIB_LIVE_PID=$HOLDER_PID "$AIB_BIN" hook end claude >/dev/null 2>&1
pass "template: Done and Check under Task; hook start mentions them"

# end_with <task> <check line or "none"> <log lines>: run one session, print its ID.
end_with() {
    local task="$1" check="$2" logs="$3" sid file
    AIB_LIVE_PID=$HOLDER_PID "$AIB_BIN" hook start claude >/dev/null 2>&1 || return 1
    sid="$(cat sessions/.active)" || return 1
    file="sessions/${sid}.md"
    python3 - "$file" "$task" "$check" "$logs" <<'PY' || return 1
import sys
path, task, check, logs = sys.argv[1:]
t = open(path).read()
t = t.replace("- **Task**: (pending)", "- **Task**: " + task, 1)
if check == "none":
    t = t.replace("- **Check**: (pending)\n", "", 1)
else:
    t = t.replace("- **Check**: (pending)", "- **Check**: " + check, 1)
if logs:
    t = t.replace("<!-- Format: - [HH:MM] <사용자 요청 요약> → <수행 결과/상태> -->\n",
                  "<!-- Format: - [HH:MM] <사용자 요청 요약> → <수행 결과/상태> -->\n" + logs + "\n", 1)
t = t.replace("<!-- 예: (없음 — wiki: 단순 오타 수정 / RULES: 교정·실패 없음 / SOUL: 해당 없음) -->\n",
              "<!-- 예: (없음 — wiki: 단순 오타 수정 / RULES: 교정·실패 없음 / SOUL: 해당 없음) -->\n(없음 — fixture)\n", 1)
open(path, "w").write(t)
PY
    AIB_LIVE_PID=$HOLDER_PID "$AIB_BIN" hook end claude >/dev/null 2>&1 || return 1
    grep -q '^## Summary (auto-generated)' "$file" || return 1
    echo "$sid"
}
missing() { grep -q CHECK_MISSING "sessions/$1.violations" 2>/dev/null; }
ONE='- [09:01] 작업 → 완료'

export AIB_CHECK_SINCE=20000101
# --- warns ----------------------------------------------------------------------
for check in none '(pending)' 'tests/run.sh 실행' 'tests/run.sh 실행 →' 'tests/run.sh →   ' 'tests/run.sh → (pending)' 'A → B 비교 →  (pending)'; do
    SID=$(end_with '기능 추가' "$check" "$ONE") || fail "hook end did not finish ($check)"
    missing "$SID" || fail "no result must warn: Check=[$check]"
done
grep -q "CHECK_MISSING: .*→" "sessions/${SID}.violations" || fail "the warning says how to write it: $(cat "sessions/${SID}.violations")"
pass "hook end: CHECK_MISSING without a result after →"

# --- does not warn --------------------------------------------------------------
for check in 'A → B 비교 → 통과 (같음)' 'tests/run.sh → 통과 (ALL PASS)' '조사만 → 생략: 코드 변경 없음' '화면 확인 → 미실시 (원격이라 승인 카드에 답할 수 없음)' 'CI → 실패 (macos job, 원인 분석 중)'; do
    SID=$(end_with '기능 추가' "$check" "$ONE") || fail "hook end did not finish ($check)"
    missing "$SID" && fail "a recorded result must not warn: Check=[$check]"
done
SID=$(end_with '(pending)' none "$ONE") || fail "hook end did not finish (pending task)"
missing "$SID" && fail "a pending Task is TASK_PENDING, not CHECK_MISSING"
grep -q TASK_PENDING "sessions/${SID}.violations" || fail "pending Task still reported"
SID=$(end_with '질문에 답함' none '') || fail "hook end did not finish (no log)"
missing "$SID" && fail "a session with no Log entry does not warn"
export AIB_CHECK_SINCE=29991231
SID=$(end_with '기능 추가' none "$ONE") || fail "hook end did not finish (old session)"
missing "$SID" && fail "a session started before AIB_CHECK_SINCE does not warn"
pass "hook end: no warning for a recorded result, pending Task, no Log, or an older session"

# --- review fixes (Codex gpt-6-astra, 2026-12-10) ----------------------------------
# end_py <python using task/check/add>: start a session, edit its file, end it, print its ID.
end_py() {
    local sid file
    AIB_LIVE_PID=$HOLDER_PID "$AIB_BIN" hook start claude >/dev/null 2>&1 || return 1
    sid="$(cat sessions/.active)" || return 1
    file="sessions/${sid}.md"
    python3 - "$file" "$1" <<'PY' || return 1
import sys
path, code = sys.argv[1:]
box = {"t": open(path).read()}
def sub(a, b):
    assert a in box["t"], a
    box["t"] = box["t"].replace(a, b, 1)
def task(s): sub("- **Task**: (pending)", "- **Task**: " + s)
def check(line): sub("- **Check**: (pending)\n", line + "\n" if line else "")
def add(section, lines):
    hdr = "## " + section + "\n"
    i = box["t"].index(hdr) + len(hdr)
    while box["t"].startswith("<!--", i):
        i = box["t"].index("\n", i) + 1
    box["t"] = box["t"][:i] + lines + "\n" + box["t"][i:]
c = "<!-- 예: (없음 — wiki: 단순 오타 수정 / RULES: 교정·실패 없음 / SOUL: 해당 없음) -->\n"
sub(c, c + "(없음 — fixture)\n")
def norecords(): sub("(없음 — fixture)\n", "")
exec(code)
open(path, "w").write(box["t"])
PY
    AIB_LIVE_PID=$HOLDER_PID "$AIB_BIN" hook end claude >/dev/null 2>"$TMP/end.err" || return 1
    echo "$sid"
}
export AIB_CHECK_SINCE=20000101
SID=$(end_py 'task("기능 추가"); check(""); add("Log", "- [09:01] 작업 → 완료\n```\n- **Check**: 예시 → 통과\n```")') || fail "end_py (example in Log)"
missing "$SID" || fail "a Check example in the Log is not the session's Check"
SID=$(end_py 'task("기능 추가"); check("- **Check:** tests/run.sh → 통과 (ALL PASS)"); add("Log", "- [09:01] 작업 → 완료")') || fail "end_py (colon inside bold)"
missing "$SID" && fail "'- **Check:** … → 통과' is a result"
SID=$(end_py 'task("기능 추가"); add("Retries", "- [09:01] 실패 → 원인: x → 수정: y → 결과: 성공")') || fail "end_py (retries only)"
missing "$SID" && fail "Retries are not Log entries: no Log, no warning"
SID=$(end_py 'task("버그 수정: (pending)"); add("Log", "- [09:01] 작업 → 완료")') || fail "end_py (colon in Task)"
missing "$SID" || fail "a Task with a colon is still a Task (its Check has no result)"
grep -q TASK_PENDING "sessions/${SID}.violations" && fail "'버그 수정: (pending)' is not a pending Task"
pass "hook end: Check and Task are read from the header; Log entries from ## Log"

TODAY=$(date +%Y%m%d)
for bad in 2026-12-11 abc -1 99999999999999999999 20261340 20260230 20260431 20250229 00000101; do
    export AIB_CHECK_SINCE="$bad"
    SID=$(end_py 'task("기능 추가"); add("Log", "- [09:01] 작업 → 완료")') || fail "end_py (AIB_CHECK_SINCE=$bad)"
    grep -q "AIB_CHECK_SINCE" "$TMP/end.err" || fail "an invalid AIB_CHECK_SINCE=$bad is reported: $(cat "$TMP/end.err")"
    if [ "$TODAY" -ge 20261211 ]; then
        missing "$SID" || fail "invalid AIB_CHECK_SINCE=$bad falls back to the default (applies today)"
    else
        missing "$SID" && fail "invalid AIB_CHECK_SINCE=$bad falls back to the default (not yet today)"
    fi
done
unset AIB_CHECK_SINCE
pass "hook end: an invalid AIB_CHECK_SINCE warns and falls back to the default"


# --- re-review fixes (Codex gpt-6-astra, 2026-12-10) -------------------------------
# A valid date far ahead is a date (no warning, nothing checked yet); a leap day is valid.
for good in 29991231 20240229; do
    export AIB_CHECK_SINCE="$good"
    SID=$(end_py 'task("기능 추가"); add("Log", "- [09:01] 작업 → 완료")') || fail "end_py (AIB_CHECK_SINCE=$good)"
    grep -q "AIB_CHECK_SINCE" "$TMP/end.err" && fail "a valid AIB_CHECK_SINCE=$good is not reported: $(cat "$TMP/end.err")"
done
missing "$SID" || fail "AIB_CHECK_SINCE=20240229 applies to today's session"
export AIB_CHECK_SINCE=29991231
SID=$(end_py 'task("기능 추가"); add("Log", "- [09:01] 작업 → 완료")') || fail "end_py (29991231)"
missing "$SID" && fail "AIB_CHECK_SINCE=29991231: today's session is not checked yet"
export AIB_CHECK_SINCE=20000101
pass "hook end: AIB_CHECK_SINCE is any real calendar date (leap days, far ahead)"

# The Log count ignores code blocks: an H2 inside one does not end ## Log, an example
# bullet inside one is not an entry, and ## Logbook is not ## Log.
SID=$(end_py 'task("기능 추가"); add("Log", "```\n## Example\n```\n- [09:01] 실제 작업 → 완료")') || fail "end_py (H2 in a fence)"
missing "$SID" || fail "an H2 inside a code block does not end ## Log"
SID=$(end_py 'task("기능 추가"); add("Log", "```\n- [09:01] 예시\n```")') || fail "end_py (example bullet in a fence)"
missing "$SID" && fail "a bullet inside a code block is not a Log entry"
SID=$(end_py 'task("기능 추가"); sub("## Decisions\n", "## Logbook\n- [09:01] 다른 기록\n\n## Decisions\n")') || fail "end_py (Logbook)"
missing "$SID" && fail "## Logbook is not ## Log"
pass "hook end: Log entries are bullets of ## Log outside code blocks"

# A commented-out Task in the header is not the Task: the real one is read, and the
# session (no Log, no records) is not deleted as empty.
# Control: with no Task, no Log and no records, hook end does delete — so the cases
# below test the parsing, not the records guard.
SID=$(end_py 'norecords()') || fail "end_py (empty control)"
[ -f "sessions/${SID}.md" ] && fail "control: an empty session (no records) should be deleted"
SID=$(end_py 'norecords(); sub("- **Task**: (pending)\n", "<!--\n- **Task**: (pending)\n-->\n- **Task**: 조사 완료\n")') || fail "end_py (commented Task)"
[ -f "sessions/${SID}.md" ] || fail "a session whose real Task is set was deleted (commented Task above it)"
grep -q TASK_PENDING "sessions/${SID}.violations" 2>/dev/null && fail "the commented Task was read as the Task"
SID=$(end_py 'task("조사 완료"); sub("- **Check**: (pending)\n", "- **Check**: (pending)\n<!-- - **Check**: 예시 → 통과 -->\n"); add("Log", "- [09:01] 작업 → 완료")') || fail "end_py (commented Check)"
missing "$SID" || fail "a commented-out Check result is not the result"
SID=$(end_py 'norecords(); sub("- **Task**: (pending)\n", "- **Task**: (pending)\n- **Task**: 조사 완료\n")') || fail "end_py (two Task lines)"
[ -f "sessions/${SID}.md" ] || fail "a session with two Task lines (ambiguous) was deleted as empty"
pass "hook end: comments in the header are not fields; a repeated field is ambiguous, never pending"

# sessions clean never deletes a session that has records, whatever the Task looks like.
for form in '- **Task**: (pending)' '- **Task:** (pending)'; do
    f="sessions/claude-20000101-000000-clean$RANDOM.md"
    printf '# Session\n\n- **Status**: completed\n%s\n\n## Log\n\n## Decisions\n- API는 v2를 사용\n' "$form" > "$f"
    "$AIB_BIN" sessions clean >/dev/null 2>&1 || fail "sessions clean exit ($form)"
    [ -f "$f" ] || fail "sessions clean deleted a session with Decisions ($form)"
done
f="sessions/claude-20000101-000000-empty$RANDOM.md"
printf '# Session\n\n- **Status**: completed\n- **Task:** (pending)\n\n## Log\n\n## Decisions\n' > "$f"
"$AIB_BIN" sessions clean >/dev/null 2>&1 || fail "sessions clean exit (empty)"
[ -f "$f" ] && fail "sessions clean still removes a truly empty session"
pass "sessions clean: a session with records is kept; a truly empty one is removed"


# --- second re-review (Codex gpt-6-astra, 2026-12-10, cut short by the usage limit) ---
# A list item may open a fence with more than one space; "<!--" inside inline code
# opens nothing; inline triple backticks are not a fence.
hdr() { ( AIB_SOURCE_ONLY=1 source "$AIB_BIN"; _aib_header_field "$1" "$2" ); }
printf -- '- **Status**: completed\n-   ```md\n    - **Task**: (pending)\n    ```\n- **Task**: 조사 완료\n## Log\n' > "$TMP/wide.md"
[ "$(hdr "$TMP/wide.md" Task)" = "조사 완료" ] || fail "a pending Task inside a wide list fence: $(hdr "$TMP/wide.md" Task)"
printf -- '- **Task**: 조사\n- **Done**: `<!--` 구문 설명\n- **Check**: 테스트 → 통과\n## Log\n' > "$TMP/span.md"
[ "$(hdr "$TMP/span.md" Check)" = "테스트 → 통과" ] || fail "<!-- in inline code hid the Check"
printf -- '- **Task**: 조사\n## Log\n- ```code``` 예시\n- [09:01] 실제 작업\n' > "$TMP/ticks.md"
n=$( AIB_SOURCE_ONLY=1 source "$AIB_BIN"; _aib_log_entries "$TMP/ticks.md" )
[ "$n" = 1 ] || fail "inline triple backticks opened a fence in the Log: $n"
pass "header and Log: wide list fences, <!-- in inline code, inline triple backticks"
