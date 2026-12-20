#!/usr/bin/env bash
# 1.10 (experiment): `aib recall` and the UserPromptSubmit hooks give the agent at
# most 3 records / 1200 characters of this barrack that overlap a new request —
# only when recall is on (aib defaults set recall on, or AIB_RECALL=on), never for
# a short follow-up or a fixed prompt, never twice in one session, nothing when
# little overlaps. RFC: docs/rfcs/v1.9-working-style.md §5.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL: $1"; exit 1; }
pass() { echo "PASS: $1"; }
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
export HOME="$TMP/home" AIB_CODEX_HOOKS=0 AIB_NO_UPDATE_CHECK=1 AIB_NO_PROMPT=1 AIB_CLAUDE_SETTINGS="$TMP/home/claude-settings.json" \
       AIB_LIVE_PID=$$ AIB_LIVE_LSTART="test" CODEX_HOME="$TMP/codex-home" AIB_DEFAULTS="$TMP/home/defaults.json"
unset AIB_RECALL AIB_WRAPPER_SESSION_ID AIB_WRAPPER_ROOT AIB_START_TASK
mkdir -p "$HOME"
AIB="$ROOT/bin/aib"
BR="$TMP/br"
"$AIB" init "$BR" >/dev/null 2>&1 || fail "init"
cd "$BR" || fail "cd"

mkdir -p wiki/topics
cat > wiki/topics/data.md <<'EOF'
# 데이터 파이프라인

## Airflow
- [2026-09-03] daily_sales DAG가 타임존 때문에 하루 밀렸다 — UTC 기준 schedule로 고정
## Spark
- [2026-11-08] Spark job 메모리 부족은 shuffle partition 수를 200→800으로 올려 해결
EOF
cat > wiki/topics/deploy.md <<'EOF'
# 배포 절차

## 스테이징 배포
- [2026-11-02] 스테이징 배포 전에 마이그레이션을 dry-run으로 먼저 돌린다
## 롤백
- [2026-11-25] 롤백은 이전 이미지 태그로 helm rollback, DB는 되돌리지 않는다
EOF
cat > wiki/topics/ui.md <<'EOF'
# 화면

## 테이블 컴포넌트
- [2026-08-22] 페이지네이션은 서버 페이징만 지원한다
EOF
python3 - <<'PY'
p = "RULES.md"; t = open(p).read()
t = t.replace("## Must Always\n", "## Must Always\n- Spark job 메모리 설정은 항상 사용자에게 먼저 묻는다\n", 1)
open(p, "w").write(t)
PY
grep -q "Spark job 메모리 설정은 항상" RULES.md || fail "fixture: RULES Must Always"
sess() { local f="sessions/$1.md"; shift; { echo "# Session: x"; echo "- **Task**: t"; echo; echo "## Log"; echo "- [10:00] 로그"; printf '%s\n' "$@"; } > "$f"; }
sess codex-20261114-1000 "## Blockers" "- Spark 클러스터 노드 부족으로 job 대기"
sess claude-20261116-0900 "## Corrections" "- [09:30] 조건: 스테이징 배포할 때 / 행동: 마이그레이션 결과를 먼저 보여 준다"
sess claude-20261117-0900 "## Log" "- [10:00] Spark job 메모리 부족 shuffle partition 조사"

# --- 1. aib recall: what it gives and what it leaves out ----------------------------
out=$("$AIB" recall "Spark job이 메모리 부족으로 죽어" --json) || fail "recall exit"
echo "$out" | jq -e '.schema == 1 and .skipped == null and (.items | length) == 2
    and ([.items[].path] | sort) == ["sessions/codex-20261114-1000.md", "wiki/topics/data.md"]
    and (.text | startswith("[AIB RECALL] ")) and all(.items[]; .words >= 2 and .coverage >= 0.5)' >/dev/null \
    || fail "related request: $out"
echo "$out" | jq -e '.text | contains("항상 사용자에게") | not' >/dev/null || fail "RULES Must Always given by ranking: $out"
echo "$out" | jq -e '.text | contains("shuffle 조사") or contains("partition 조사") | not' >/dev/null || fail "a session's Log given: $out"
pass "related request: wiki + another session's Blockers; not Must Always, not Log"

out=$("$AIB" recall "스테이징에 배포하려는데 마이그레이션 먼저 확인해줘" --json)
echo "$out" | jq -e 'any(.items[]; .path == "sessions/claude-20261116-0900.md" and (.text | contains("조건: 스테이징")))' >/dev/null \
    || fail "Corrections are a source: $out"
out=$("$AIB" recall "스테이징에 배포하려는데 마이그레이션 먼저 확인해줘" --session claude-20261116-0900 --json)
echo "$out" | jq -e 'all(.items[]; .path != "sessions/claude-20261116-0900.md")' >/dev/null || fail "--session leaves its own file out: $out"
pass "other sessions' Corrections; --session leaves its own file out"

for q in "README 오타 고쳐줘" "로그 레벨을 debug로 바꿔줘" "운영 서버 디스크 용량 확인해줘" "파이썬 스크립트로 CSV 파일 합쳐줘"; do
    "$AIB" recall "$q" --json | jq -e '.skipped == "low" and .items == [] and .text == ""' >/dev/null || fail "unrelated gave records: $q"
done
pass "little overlap (one shared word, words split into bigrams): nothing"

check_skip() { "$AIB" recall "$1" --json | jq -e --arg w "$2" '.skipped == $w and .text == ""' >/dev/null || fail "skip $2: $1"; }
check_skip "ㅇㅇ" short; check_skip "계속 진행해" short; check_skip "ok go" short; check_skip "  " empty
check_skip "/compact" slash
check_skip "끝. 세션 종료 절차를 진행해 주세요 — 세션 파일의 Log·Decisions 마무리" fixed
check_skip "이전 세션 claude-20261116-0900의 작업을 이어서 진행해주세요. sessions/claude-20261116-0900.md 파일을 읽고 작업을 계속하세요." fixed
check_skip "이전 세션 codex-1를 이어서 진행하세요. 먼저 인계 파일 sessions/.handoff/x.md을 읽으세요." fixed
check_skip "Reply exactly OK. Do not use any tools." fixed
pass "short follow-ups, slash commands and CommandCenter/aib fixed prompts: no search"

out=$("$AIB" recall "Spark job이 메모리 부족으로 죽어" --max-chars 200 --json)
echo "$out" | jq -e '(.text | length) <= 200 and (.items | length) == 1' >/dev/null || fail "--max-chars: $out"
out=$("$AIB" recall "Spark job이 메모리 부족으로 죽어" --limit 1 --json)
echo "$out" | jq -e '(.items | length) == 1' >/dev/null || fail "--limit: $out"
out=$(perl "$ROOT/scripts/recall.pl" --query "Spark job이 메모리 부족으로 죽어" --deadline 0.000001 -- wiki/topics/data.md)
echo "$out" | jq -e '.skipped == "timeout" and .text == ""' >/dev/null || fail "deadline: $out"
# The alarm can come late (macOS coalesces timers): an answer finished past the deadline is
# still "timeout". SIGALRM blocked from the parent stands in for an alarm that never came.
out=$(perl -MPOSIX -e 'sigprocmask(SIG_BLOCK, POSIX::SigSet->new(SIGALRM)); exec @ARGV' -- \
    perl "$ROOT/scripts/recall.pl" --query "Spark job이 메모리 부족으로 죽어" --deadline 0.000001 -- wiki/topics/data.md)
echo "$out" | jq -e '.skipped == "timeout" and .text == ""' >/dev/null || fail "deadline, late alarm: $out"
"$AIB" recall "Spark job이 메모리 부족으로 죽어" | head -1 | grep -q '^\[AIB RECALL\]' || fail "text output"
"$AIB" recall "회의록 요약해줘" | grep -q '관련 기록 없음' || fail "text output when nothing"
pass "limits: characters, count, deadline; text output"

# --- 2. Claude's UserPromptSubmit hook ------------------------------------------------
"$AIB" hook start claude </dev/null >/dev/null 2>&1 || fail "hook start"
sid=$(cat sessions/.active)
[ -f "sessions/$sid.md" ] || fail "no session file"
prompt() { jq -cn --arg p "$1" '{hook_event_name:"UserPromptSubmit", prompt:$p}'; }
out=$(prompt "Spark job이 메모리 부족으로 죽어" | "$AIB" hook event claude UserPromptSubmit)
[ -z "$out" ] || fail "recall off by default, but the hook printed: $out"
jq -e '.state == "working"' "sessions/.live/$sid.status" >/dev/null || fail "liveness"
[ ! -e "sessions/.live/$sid.recall" ] && [ ! -e sessions/.recall ] || fail "off must write nothing"
pass "off by default: the hook prints and writes nothing new"

"$AIB" defaults set recall on >/dev/null 2>&1 || fail "defaults set recall on"
out=$(prompt "Spark job이 메모리 부족으로 죽어" | "$AIB" hook event claude UserPromptSubmit)
echo "$out" | jq -e '.hookSpecificOutput.hookEventName == "UserPromptSubmit"
    and (.hookSpecificOutput.additionalContext | startswith("[AIB RECALL] ") and contains("wiki/topics/data.md:"))' >/dev/null \
    || fail "Claude hook JSON: $out"
[ "$(printf '%s\n' "$out" | jq -s length)" = 1 ] || fail "one JSON value: $out"
[ "$(grep -c . "sessions/.live/$sid.recall")" = 2 ] || fail "seen file: $(cat "sessions/.live/$sid.recall")"
jq -e --arg s "$sid" 'select(.sid == $s) | .client == "claude" and (.items | length) == 2 and (tostring | contains("메모리") | not)' \
    sessions/.recall/log.jsonl >/dev/null || fail "log (no request text): $(cat sessions/.recall/log.jsonl)"
[ "$(cat sessions/.recall/.gitignore)" = '*' ] || fail "log folder ignores itself"
out=$(prompt "Spark job 메모리 부족 다시 났어" | "$AIB" hook event claude UserPromptSubmit)
[ -z "$out" ] || fail "the same records twice in one session: $out"
out=$(prompt "ㅇㅇ" | "$AIB" hook event claude UserPromptSubmit)
[ -z "$out" ] || fail "short follow-up: $out"
out=$(prompt "daily_sales DAG 날짜가 하루씩 밀리는 것 같아" | AIB_RECALL=off "$AIB" hook event claude UserPromptSubmit)
[ -z "$out" ] || fail "AIB_RECALL=off overrides defaults: $out"
pass "on: Claude gets one JSON block; not the same records twice; AIB_RECALL=off overrides"

# --- 3. Codex's native hook -------------------------------------------------------------
codex() { jq -cn --arg e "$1" --arg p "${2:-}" '{hook_event_name:$e, session_id:"native-1", prompt:$p}' | "$AIB" hook native codex; }
codex SessionStart >/dev/null
csid=$(ls sessions | sed -n 's/^\(codex-native-[0-9a-f]*\)\.md$/\1/p' | head -1)
[ -n "$csid" ] || fail "codex session"
out=$(codex UserPromptSubmit "daily_sales DAG 날짜가 하루씩 밀리는 것 같아 확인해줘")
echo "$out" | jq -e '.hookSpecificOutput.hookEventName == "UserPromptSubmit"
    and (.hookSpecificOutput.additionalContext | contains("daily_sales"))' >/dev/null || fail "Codex hook JSON: $out"
[ ! -d sessions/.live/native/index.lock ] || fail "Codex hook left the barrack lock"
jq -e '.state == "working"' "sessions/.live/$csid.status" >/dev/null || fail "Codex liveness"
[ -z "$(codex UserPromptSubmit "계속")" ] || fail "Codex short follow-up"
pass "Codex: JSON block, lock released, liveness kept"

# --- 4. stats, doctor --------------------------------------------------------------------
"$AIB" recall stats --json | jq -e '.schema == 1 and .enabled == true and .injections == 2 and .sessions == 2 and .items == 3 and .cited == 0' >/dev/null \
    || fail "stats before citing: $("$AIB" recall stats --json)"
line=$(jq -r --arg s "$sid" 'select(.sid == $s) | .items[] | select(.path | startswith("wiki/")) | .id' sessions/.recall/log.jsonl)
printf -- '- [11:00] shuffle partition 올림 (근거: %s)\n' "$line" >> "sessions/$sid.md"
echo "- [11:01] RULES.md 확인" >> "sessions/$csid.md"
"$AIB" recall stats --json | jq -e '.cited == 1 and .cited_rate == 0.333' >/dev/null || fail "stats after citing: $("$AIB" recall stats --json)"
"$AIB" recall stats | grep -q "1/3" || fail "stats text"
"$AIB" doctor --json | jq -e '.recall == {enabled: true, source: "defaults"}' >/dev/null || fail "doctor recall: $("$AIB" doctor --json | jq -c .recall)"
AIB_RECALL=off "$AIB" doctor --json | jq -e '.recall == {enabled: false, source: "env"}' >/dev/null || fail "doctor env"
pass "stats: cited = path:line or the source session in the file that got it; doctor --json recall"

# --- 5. handoff keeps its sections --------------------------------------------------------
out=$(perl "$ROOT/scripts/handoff-rank.pl" --query "스테이징 마이그레이션" --flat -- sessions/claude-20261116-0900.md)
echo "$out" | jq -e '.items == []' >/dev/null || fail "handoff now reads Corrections: $out"
pass "aib handoff still reads Decisions, Retries, Blockers only"
echo "ALL PASS"
