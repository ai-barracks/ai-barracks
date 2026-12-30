#!/usr/bin/env bash
# 1.9.0: the working style a barrack is created with reaches every agent.
#  - templates: the common "새 작업을 받을 때" block, SOUL Purpose / Done Criteria,
#    session ## Corrections, agent.yaml `approval: risky`
#  - hook start: [AIB POLICY] from agent.yaml `approval`; [AIB GROWTH] worded for
#    the barrack's own GROWTH.md policy; no [AIB FILES] (it told the agent to edit
#    SOUL.md, which the agent only reads) — `aib init` tells the person instead
#  - Codex SessionStart JSON carries the same policy line
#  - existing barracks: sync adds the new SOUL headings and the approval key but
#    leaves the user's GROWTH.md (and its correction policy) alone
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL: $1"; exit 1; }
pass() { echo "PASS: $1"; }
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
export HOME="$TMP/home" AIB_CODEX_HOOKS=0 AIB_NO_UPDATE_CHECK=1 AIB_CLAUDE_SETTINGS="$TMP/home/claude-settings.json" \
       AIB_LIVE_PID=$$ AIB_LIVE_LSTART="test" CODEX_HOME="$TMP/codex-home"
unset AIB_WRAPPER_SESSION_ID AIB_WRAPPER_ROOT AIB_START_TASK
mkdir -p "$HOME"
AIB="$ROOT/bin/aib"
# Edit a file in place without GNU/BSD sed differences.
edit() { python3 - "$@"; }

# --- 1. A new barrack has the 1.9.0 templates ------------------------------------
"$AIB" init "$TMP/new" </dev/null >/dev/null 2>"$TMP/init.err" || fail "aib init: $(tail -3 "$TMP/init.err")"
B="$TMP/new"
order=$(grep -n '^## \|AIB:SOUL:END' "$B/SOUL.md" | cut -d: -f2- | tr '\n' '|')
[ "$order" = "## Name|## Purpose|## Expertise|## Personality|## Core Values|## Constraints|## Done Criteria|<!-- AIB:SOUL:END -->|" ] \
    || fail "SOUL.md sections: $order"
grep -q '^approval: risky' "$B/agent.yaml" || fail "agent.yaml has no approval: risky"
for f in CLAUDE.md AGENTS.md; do
    grep -qx '## 새 작업을 받을 때' "$B/$f" || fail "$f has no '새 작업을 받을 때' block"
    grep -q '`SOUL.md` 읽기' "$B/$f" || fail "$f does not have the agent read SOUL.md at start"
    grep -q '그 SKILL.md를 먼저 읽고 따른다' "$B/$f" && grep -q 'learning-mode를 쓰고' "$B/$f" \
        || fail "$f has no skill line in '새 작업을 받을 때' (1.11)"
done
[ ! -e "$B/GEMINI.md" ] || fail "init created GEMINI.md (Gemini support was removed)"
grep -q 'Make it yours' "$TMP/init.err" && grep -q 'SOUL.md' "$TMP/init.err" || fail "init does not tell the person what to customize"
pass "new barrack: protocol block, SOUL Purpose/Done Criteria, approval: risky, init guidance"

# --- 2. Claude hook start: policy and growth lines, no [AIB FILES] ----------------
cd "$B" || fail cd
"$AIB" hook start claude > "$TMP/start.out" 2>/dev/null || fail "hook start"
SID=$(cat sessions/.active)
grep -qx '## Corrections' "sessions/$SID.md" || fail "session file has no ## Corrections"
grep -q '\[AIB FILES\]' "$TMP/start.out" && fail "[AIB FILES] still goes to the agent"
grep -q 'Edit Expertise' "$TMP/start.out" && fail "hook start still tells the agent to edit SOUL.md"
grep -q '^\[AIB POLICY\] 실행 전 승인: 위험한 작업만' "$TMP/start.out" || fail "no risky policy line: $(cat "$TMP/start.out")"
grep -q '## Corrections as a gist' "$TMP/start.out" || fail "growth line does not point corrections at ## Corrections"
grep -q 'only rules the user adopts' "$TMP/start.out" || fail "growth line does not say only adopted rules go to RULES.md"
grep -q 'User correction or repeated instruction → RULES.md' "$TMP/start.out" && fail "old correction wording for a 1.9.0 GROWTH.md"
pass "hook start: [AIB POLICY] risky, corrections growth line, no [AIB FILES]"

# A session whose only record is a correction is not deleted as empty.
edit "sessions/$SID.md" <<'PY'
import sys
p = sys.argv[1]; t = open(p).read()
marker = "<!-- Format: - [HH:MM] 조건: <언제> / 행동: <무엇을 하라·하지 말라> (→ 이번 조치) -->\n"
assert marker in t
open(p, "w").write(t.replace(marker, marker + "조건: 릴리스 노트 / 행동: 사용자에게 보이는 변경만\n", 1))
PY
"$AIB" hook end claude >/dev/null 2>&1
[ -f "sessions/$SID.md" ] || fail "a session holding only a correction was deleted as empty"
pass "hook end: Corrections count as a record"

# --- 3. approval: all, quoted values, unknown values ------------------------------
edit agent.yaml <<'PY'
import re, sys
p = sys.argv[1]; t = open(p).read()
open(p, "w").write(re.sub(r"^approval:.*$", "approval: all", t, count=1, flags=re.M))
PY
"$AIB" hook start claude > "$TMP/start2.out" 2>/dev/null || fail "hook start (all)"
grep -q '^\[AIB POLICY\] 실행 전 승인: 모든 실행 요청' "$TMP/start2.out" || fail "no 'all' policy line: $(grep POLICY "$TMP/start2.out")"
"$AIB" hook end claude >/dev/null 2>&1
(
    AIB_SOURCE_ONLY=1 source "$AIB"; set +e
    d="$TMP/policy"; mkdir -p "$d"
    for v in 'all' '"all"' "'all'" 'all  # comment'; do
        printf 'name: x\napproval: %s\n' "$v" > "$d/agent.yaml"
        [ "$(_aib_approval_policy "$d")" = all ] || fail "approval: $v read as $(_aib_approval_policy "$d")"
    done
    for v in 'risky' 'yolo' '' 'none'; do
        printf 'name: x\napproval: %s\n' "$v" > "$d/agent.yaml"
        [ "$(_aib_approval_policy "$d")" = risky ] || fail "approval: '$v' must read as risky"
    done
    printf 'name: x\n' > "$d/agent.yaml"
    [ "$(_aib_approval_policy "$d")" = risky ] || fail "no approval key must read as risky"
    rm -f "$d/agent.yaml"
    [ "$(_aib_approval_policy "$d")" = risky ] || fail "no agent.yaml must read as risky"
) || exit 1
pass "approval: all → plan-and-approve line; quotes and comments read; anything else is risky"

# --- 4. Codex SessionStart JSON carries the policy line --------------------------
jq -n '{hook_event_name:"SessionStart",session_id:"style-1"}' | "$AIB" hook native codex > "$TMP/codex.out" || fail "Codex SessionStart"
[ "$(jq -s length "$TMP/codex.out")" = 1 ] || fail "Codex SessionStart printed more than one JSON value"
jq -r '.hookSpecificOutput.additionalContext' "$TMP/codex.out" | grep -q '^\[AIB POLICY\] 실행 전 승인: 모든 실행 요청' \
    || fail "Codex context has no policy line: $(cat "$TMP/codex.out")"
jq -n '{hook_event_name:"SessionEnd",session_id:"style-1"}' | "$AIB" hook native codex >/dev/null 2>&1
pass "Codex SessionStart: same [AIB POLICY] line, still one JSON value"

# --- 5. An existing barrack (pre-1.9.0 files) after sync --------------------------
"$AIB" init "$TMP/old" </dev/null >/dev/null 2>&1 || fail "init old"
O="$TMP/old"
(
    AIB_SOURCE_ONLY=1 source "$AIB"; set +e
    # Make it look like a 1.8 barrack: no Purpose/Done Criteria, no approval key, old GROWTH rows.
    edit "$O/SOUL.md" "$O/agent.yaml" "$O/GROWTH.md" "$_AIB_GROWTH_OLD_CORRECTION_ROW" "$_AIB_GROWTH_OLD_REPEAT_ROW" <<'PY'
import re, sys
soul, yaml, growth, old1, old2 = sys.argv[1:6]
t = open(soul).read()
t = re.sub(r"## Purpose\n.*?\n\n", "", t, count=1, flags=re.S)
t = re.sub(r"## Done Criteria\n.*?\n\n(?=<!-- AIB:SOUL:END -->)", "", t, count=1, flags=re.S)
open(soul, "w").write(t)
t = open(yaml).read()
open(yaml, "w").write(re.sub(r"^approval:.*\n", "", t, count=1, flags=re.M))
lines = open(growth).read().split("\n")
lines = [old1 if l.startswith("| 사용자의 교정") else old2 if l.startswith("| 같은 취지의 독립된 교정") else l for l in lines]
open(growth, "w").write("\n".join(lines))
PY
) || fail "could not build the 1.8 fixture"
grep -q '## Purpose' "$O/SOUL.md" && fail "fixture still has Purpose"
grep -qF '`RULES.md` Must Always/Never' "$O/GROWTH.md" || fail "fixture has no old GROWTH row"
cp "$O/GROWTH.md" "$TMP/growth.before"
"$AIB" sync "$O" </dev/null >/dev/null 2>&1 || fail "sync old"
grep -n '^## Purpose\|^## Done Criteria\|AIB:SOUL:END' "$O/SOUL.md" | tail -1 | grep -q 'AIB:SOUL:END' || fail "new SOUL headings not inserted before SOUL:END"
grep -qx '## Purpose' "$O/SOUL.md" && grep -qx '## Done Criteria' "$O/SOUL.md" || fail "sync did not add the SOUL headings"
grep -q '^approval: risky' "$O/agent.yaml" || fail "sync did not add approval: risky"
cmp -s "$O/GROWTH.md" "$TMP/growth.before" || fail "sync changed the user's GROWTH.md"
grep -qx '## 새 작업을 받을 때' "$O/CLAUDE.md" || fail "sync did not update the protocol block"
grep -q 'council 실행을 제안한다' "$O/CLAUDE.md" && grep -q 'council 실행을 제안한다' "$O/AGENTS.md" || fail "sync did not bring the 1.11 skill line"
cd "$O" || fail cd
"$AIB" hook start claude > "$TMP/start3.out" 2>/dev/null || fail "hook start (old)"
grep -q 'User correction or repeated instruction → RULES.md' "$TMP/start3.out" || fail "a barrack that kept the old GROWTH rows must keep the old wording"
grep -q '## Corrections as a gist' "$TMP/start3.out" && fail "new correction wording injected into a barrack that kept the old policy"
grep -q '^\[AIB POLICY\] 실행 전 승인: 위험한 작업만' "$TMP/start3.out" || fail "old barrack: no risky policy line"
"$AIB" hook end claude >/dev/null 2>&1
pass "existing barrack: sync adds SOUL headings and approval, keeps GROWTH.md and its policy"

# A GROWTH.md the user rewrote gets a neutral line.
edit GROWTH.md <<'PY'
import sys
p = sys.argv[1]; lines = open(p).read().split("\n")
open(p, "w").write("\n".join(l for l in lines if not l.startswith("| 사용자가 행동 교정")))
PY
"$AIB" hook start claude > "$TMP/start4.out" 2>/dev/null || fail "hook start (custom)"
grep -q "as this barrack's GROWTH.md Decision Table says" "$TMP/start4.out" || fail "custom GROWTH.md: no neutral line"
"$AIB" hook end claude >/dev/null 2>&1
pass "custom GROWTH.md: neutral correction line"

echo "ALL PASS"
