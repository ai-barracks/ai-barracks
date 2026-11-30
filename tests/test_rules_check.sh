#!/usr/bin/env bash
# aib rules check: before adding a rule, show existing RULES bullets that look alike
# (normalized similarity, threshold) and warn past 600 bytes. Advisory: exit 0.
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
AIB_BIN="${SCRIPT_DIR}/../bin/aib"
fail() { echo "FAIL: $1"; exit 1; }
pass() { echo "PASS: $1"; }

TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
export AIB_REGISTRY="$TMP/reg.json" AIB_NO_UPDATE_CHECK=1 AIB_CLAUDE_SETTINGS="$TMP/cs.json" AIB_GEMINI_SETTINGS="$TMP/gs.json" AIB_CODEX_HOOKS=0
BR="$TMP/barrack"; mkdir -p "$BR/wiki"; cd "$BR" || fail cd; touch agent.yaml
cat > RULES.md <<'R'
# Rules
## Learned
- [2026-10-30] **커밋 게이트는 테스트 명령의 exit code로 건다 — 파이프 끝 grep의 성공이 아니다.**
- [2026-11-13] **장시간 유지할 Claude Remote Control은 도구 임시 PTY에만 의존하지 않는다.** tmux 같은 독립 터미널에서 실행한다.
- [2026-10-15] **이 Mac의 Bash 도구 셸은 zsh다 — bash 문법을 가정하지 말 것**
R
rc() { "$AIB_BIN" rules check "$@"; }

out="$(rc "Remote Control 세션은 임시 PTY 말고 tmux에서 띄운다" --json 2>/dev/null)"; r=$?
[ "$r" = 0 ] || fail "exit $r"
echo "$out" | jq -e '.schema==1 and .similar[0].line==4 and (.similar[0].similarity|type)=="number"' >/dev/null || fail "similar: $out"
echo "$out" | jq -e 'all(.similar[]; .line != 3)' >/dev/null || fail "distractor (commit gate) must be filtered: $out"
pass "t_similar_found"
pass "t_distractor_filtered"
out="$(rc "테스트가 실패해도 커밋되지 않게 exit code 확인" --json 2>/dev/null)"
echo "$out" | jq -e '.similar[0].line==3' >/dev/null || fail "paraphrase of the commit-gate rule: $out"
pass "t_paraphrase_found"

out="$(rc "고양이 사료 브랜드 비교" --json 2>/dev/null)"
echo "$out" | jq -e '.similar == []' >/dev/null || fail "unrelated: $out"
rc "고양이 사료 브랜드 비교" 2>/dev/null | grep -q "유사 항목 없음" || fail "text: no-match message"
pass "t_no_match"

long="$(printf 'a%.0s' $(seq 1 601))"
rc "$long" --json 2>/dev/null | jq -e '.over_limit == true and .bytes == 601' >/dev/null || fail "601 bytes"
rc "${long:1}" --json 2>/dev/null | jq -e '.over_limit == false' >/dev/null || fail "600 bytes"
rc "$long" 2>&1 | grep -q "600" || fail "text warning"
pass "t_over_limit"

a="$(rc "Remote Control tmux" --json 2>/dev/null)"; b="$(printf 'Remote Control tmux' | rc - --json 2>/dev/null)"
[ "$a" = "$b" ] || fail "stdin differs: $a / $b"
pass "t_stdin"

{ echo "# Rules"; for i in $(seq 1 25); do echo "- [2026-11-0$((i % 9 + 1))] Remote Control 규칙 변형 $i tmux PTY"; done; } > "$TMP/many.md"
cp RULES.md "$TMP/rules.bak"; cp "$TMP/many.md" RULES.md
n="$(rc "Remote Control tmux PTY" --limit 25 --json 2>/dev/null | jq '.similar|length')"
[ "$n" = 25 ] || fail "--limit 25 returned $n"
cp "$TMP/rules.bak" RULES.md
pass "t_limit_passthrough"

rm RULES.md
out="$(rc "아무 규칙" --json 2>/dev/null)"; r=$?
[ "$r" = 0 ] && echo "$out" | jq -e '.similar == []' >/dev/null || fail "no RULES.md: rc=$r $out"
pass "t_no_rules_file"

rc >/dev/null 2>&1 && fail "no argument must fail"
pass "t_usage"

"$AIB_BIN" init "$TMP/fresh" >/dev/null 2>&1; "$AIB_BIN" sync "$TMP/fresh" >/dev/null 2>&1
grep -q "aib rules check" "$TMP/fresh/docs/session-protocol.md" || fail "session-protocol line"
grep -q "aib rules check" "$TMP/fresh/docs/growth-protocol.md" || fail "growth-protocol line"
pass "t_protocol_line"
