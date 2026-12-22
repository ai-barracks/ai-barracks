#!/usr/bin/env bash
# 1.16.1: a council that did not agree said "최종 합의안" all the same, and its report put
# the threshold (85) under "Consensus" — of ten real reports, seven had ended below it.
# The heading and the report now say what the last score was and whether it was enough.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL: $1"; exit 1; }
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/bin" "$TMP/home"; export HOME="$TMP/home"
printf '#!/bin/sh\nexit 1\n' > "$TMP/bin/security"
cat > "$TMP/bin/claude" <<'SH'
#!/usr/bin/env bash
text="Claude stub provides a thorough valid response with sufficient words exceeding the twenty word minimum threshold so council response validation succeeds in this test run."
case "$*" in *"합의 정도를"*) text="$COUNCIL_SCORE" ;; esac
jq -cn --arg r "$text" '{type:"result",subtype:"success",is_error:false,result:$r,usage:{input_tokens:1,output_tokens:1}}'
SH
cat > "$TMP/bin/codex" <<'SH'
#!/usr/bin/env bash
jq -cn '{type:"item.completed",item:{type:"agent_message",text:"Codex stub provides a thorough valid response with sufficient words exceeding the twenty word minimum threshold so council response validation succeeds in this test run."}}'
echo '{"type":"turn.completed","usage":{"input_tokens":1,"output_tokens":1}}'
SH
chmod +x "$TMP"/bin/*
# council <score JSON> [args]: runs it, prints the output without colours; the report in $TMP/report.md.
council() {
    local score="$1" dir; shift
    COUNCIL_SCORE="$score" PATH="$TMP/bin:$PATH" AIB_COUNCIL_MAX_RETRIES=0 AIB_COUNCIL_RETRY_DELAY=0 \
        "$ROOT/scripts/council.sh" -r 1 --grace 0 "$@" "topic" > "$TMP/raw" 2> "$TMP/err" </dev/null || fail "council failed: $(tail -3 "$TMP/err")"
    sed $'s/\x1b\\[[0-9;]*m//g' "$TMP/raw" > "$TMP/out"
    dir="$(grep -ohE '/tmp/council/[0-9_]+' "$TMP/err" "$TMP/raw" | head -1)"; [ -n "$dir" ] || fail "no session folder"
    cp "$dir/report.md" "$TMP/report.md"; rm -rf "$dir"
}

council '{"score": 78, "reason": "핵심 쟁점 남음"}'
! grep -q "최종 합의안" "$TMP/out" || fail "78 of 85 was headed 최종 합의안"
grep -q "합의 미달.*78.*85" "$TMP/out" || fail "the heading does not say the score: $(grep -n '═\|║\|합의' "$TMP/out")"
grep -qx '| Consensus threshold | 85 |' "$TMP/report.md" && grep -q '^| Outcome | 합의 미달.*78' "$TMP/report.md" || fail "report table: $(grep '^|' "$TMP/report.md")"

council '{"score": 91, "reason": "실질적 합의"}'
grep -q "합의 기준 충족.*91.*85" "$TMP/out" && grep -q '^| Outcome | 합의 기준 충족.*91' "$TMP/report.md" || fail "91 of 85: $(grep '합의' "$TMP/out")"

council '점수를 매길 수 없습니다'
grep -q "합의도 확인 불가" "$TMP/out" || fail "an unreadable score passed for one: $(grep '합의' "$TMP/out")"

council '{"score": 10, "reason": "x"}' --consensus 0
grep -q "합의도 평가 안 함" "$TMP/out" || fail "--consensus 0: $(grep '합의' "$TMP/out")"
echo "PASS: council says whether it agreed, with the score and the threshold"
