#!/usr/bin/env bash
# 1.12: `aib rules check` and `aib rules candidates` flag a rule that never says when
# it applies. A rule without a condition is the kind people end up settling by
# authority when two rules disagree (scaling-agents report, 2026-12-15: 68% of rule
# disputes ended that way). Advisory only: nothing is refused.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
AIB="$ROOT/bin/aib"
fail() { echo "FAIL: $1"; exit 1; }
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
export HOME="$TMP/home" AIB_CODEX_HOOKS=0 AIB_NO_UPDATE_CHECK=1 AIB_CLAUDE_SETTINGS="$TMP/home/claude-settings.json" \
       AIB_LIVE_PID=$$ AIB_LIVE_LSTART="test" CODEX_HOME="$TMP/codex-home" AIB_CATCHUP_SINCE=20200101
unset AIB_WRAPPER_SESSION_ID AIB_WRAPPER_ROOT AIB_START_TASK AIB_REPEAT_MIN
mkdir -p "$HOME"
"$AIB" init "$TMP/b" </dev/null >/dev/null 2>&1 || fail "init"
cd "$TMP/b" || fail cd

nocond() { "$AIB" rules check "$1" --json | jq -r '.no_condition'; }
expect() {  # <true|false> <rule>
    local got; got="$(nocond "$2")"
    [ "$got" = "$1" ] || fail "no_condition for '$2': want $1, got $got"
}
# no condition
expect true  "커밋 메시지는 짧게 쓴다"
expect true  "Always write the test first"
expect true  "조건: (없음) / 행동: 테스트를 먼저 쓴다"
expect true  "조건: 항상 / 행동: 테스트를 먼저 쓴다"
# a condition, in the forms rules use
expect false "릴리즈할 때 태그를 다시 확인한다"
expect false "aib에서 한국어를 자르면 perl을 쓴다"
expect false "출시 전에 자산 shasum을 확인한다"
expect false "사용자가 장시간 자리를 비운 경우 화면을 먼저 본다"
expect false "Before a release, run the whole suite"
expect false "When a hook fails, read its stderr first"
expect false "조건: 출시 노트 / 행동: 내부 변경은 빼기"

out="$("$AIB" rules check "커밋 메시지는 짧게 쓴다" 2>&1)"
echo "$out" | grep -q '적용 조건' || fail "text output should warn about the missing condition: $out"
out="$("$AIB" rules check "릴리즈할 때 태그를 다시 확인한다" 2>&1)"
echo "$out" | grep -q '적용 조건' && fail "text output must not warn when a condition is there: $out"

# candidates carry the flag: one pair with a condition, one without
TPL="$ROOT/templates/session-context.md"
mk() {  # <sid> <started> <correction>
    python3 - "$TPL" "sessions/$1.md" "$1" "$2" "$3" <<'PY'
import sys
tpl, out, sid, started, corr = sys.argv[1:]
t = open(tpl).read()
t = (t.replace("{{SESSION_ID}}", sid).replace("{{CLIENT_NAME}}", "Claude Code").replace("{{STARTED}}", started)
      .replace("{{TASK}}", "작업").replace("- **Ended**: (active)", "- **Ended**: " + started)
      .replace("- **Status**: active", "- **Status**: completed"))
marker = "<!-- Format: - [HH:MM] 조건: <언제> / 행동: <무엇을 하라·하지 말라> (→ 이번 조치) -->\n"
assert marker in t
open(out, "w").write(t.replace(marker, marker + "- [10:00] %s\n" % corr, 1))
PY
}
mk claude-20261203-1000 "2026-12-03 10:00" "조건: 릴리스 노트 작성 / 행동: 사용자에게 보이는 변경만 적기"
mk claude-20261209-1500 "2026-12-09 15:00" "조건: 릴리스 노트 작성 / 행동: 내부 리팩터링은 빼고 사용자에게 보이는 변경만 적기"
mk claude-20261204-0900 "2026-12-04 09:00" "표 대신 짧은 문단으로 답하기"
mk claude-20261210-0900 "2026-12-10 09:00" "표를 쓰지 말고 짧은 문단으로 답하기"
cands="$("$AIB" rules candidates --json)"
jq -e '[.candidates[] | select(.rule | test("릴리스 노트"))][0].no_condition == false' <<<"$cands" >/dev/null \
    || fail "a candidate with a condition: $(jq -c '[.candidates[] | {rule, no_condition}]' <<<"$cands")"
jq -e '[.candidates[] | select(.rule | test("짧은 문단"))][0].no_condition == true' <<<"$cands" >/dev/null \
    || fail "a candidate without one: $(jq -c '[.candidates[] | {rule, no_condition}]' <<<"$cands")"
"$AIB" rules candidates > "$TMP/c.txt" 2>&1 || fail "candidates text"
grep -q '적용 조건' "$TMP/c.txt" || fail "candidates text should mark the one without a condition: $(cat "$TMP/c.txt")"

echo "PASS: rules check and candidates flag a rule with no condition"
