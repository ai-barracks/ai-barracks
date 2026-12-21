#!/usr/bin/env bash
# 1.14: council's adversarial round asks for a method, not an attitude — the raw data
# that would refute the leading conclusion, the check to run on it and what result
# drops the conclusion, and another hypothesis that explains the same evidence.
# Design: docs/rfcs/v1.14-outside-check.md §3 (Rieseberg: do what the person does,
# not a role-play).
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL: $1"; exit 1; }
pass() { echo "PASS: $1"; }

# The prompt builder alone (council.sh runs main when executed).
fn="$(awk '/^build_adversarial_prompt\(\) \{/,/^}/' "$ROOT/scripts/council.sh")"
[ -n "$fn" ] || fail "build_adversarial_prompt not found"
eval "$fn"
PROMPT="배포 파이프라인을 매일 돌릴까"
out="$(build_adversarial_prompt "codex" 2 "claude: 매일 돌리자")"
for want in "가장 강한 결론" "반증할 원자료" "어디서 구하는지" "그 자료로 할 검사" "결론을 버려야" "다른 가설" "가르는 관찰"; do
    printf '%s' "$out" | grep -q "$want" || fail "adversarial prompt lacks '$want'"
done
printf '%s' "$out" | grep -q "가장 큰 약점" && fail "the old attitude prompt is still there"
printf '%s' "$out" | grep -q "배포 파이프라인을 매일 돌릴까" || fail "the topic is missing"
printf '%s' "$out" | grep -q "claude: 매일 돌리자" || fail "the history is missing"
pass "adversarial round: raw data to refute, the check and its failing result, another hypothesis"

grep -q '반증할 원자료·검사·다른 가설' "$ROOT/templates/skills/council/SKILL.md" || fail "SKILL.md mode table not updated"
"$ROOT/scripts/council.sh" --help 2>&1 | grep -q 'adversarial .*반증할 원자료' || fail "council --help not updated"
pass "the council skill and --help say the same"
echo "ALL PASS"
