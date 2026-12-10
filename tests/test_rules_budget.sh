#!/usr/bin/env bash
# RULES.md budget (aib 1.8.0): every session reads RULES.md before any work, so
# it has a byte ceiling (default 32768, AIB_RULES_MAX_BYTES). Past it,
# `aib context budget`, `aib rules check` and `aib wiki lint` say so, and name
# the rules to look at first: oldest review first — an explicit
# "(검토 YYYY-MM-DD)" wins over the date the rule was written ("- [YYYY-MM-DD"),
# and a rule with neither date comes first. Nothing is removed automatically.
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
AIB_BIN="${SCRIPT_DIR}/../bin/aib"
fail() { echo "FAIL: $1"; exit 1; }
pass() { echo "PASS: $1"; }

TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
BR="$TMP/barrack"; mkdir -p "$BR/wiki/topics"
cd "$BR" || fail "cd"
touch agent.yaml
printf '| Topic | File |\n|---|---|\n' > wiki/Index.md
cat > RULES.md <<'EOF'
# Rules
## Must Always
- [2026-05-04] may rule
- [2026-03-01, 보강 2026-06-01] march rule, reviewed later (검토 2026-11-20)
- a rule with no date at all
- [2026-04-10] april rule (검토 2026-04-30) (검토 2026-04-20)
## Never
- [2026-02-01] february rule
EOF
BYTES=$(wc -c < RULES.md | tr -d ' ')

out="$(AIB_RULES_MAX_BYTES=100 "$AIB_BIN" context budget --json 2>/dev/null)" || fail "budget exit"
echo "$out" | jq -e --argjson b "$BYTES" '.rules_budget.bytes == $b and .rules_budget.max == 100 and .rules_budget.over == true' >/dev/null \
    || fail "rules_budget: $(echo "$out" | jq -c .rules_budget)"
got=$(echo "$out" | jq -c '[.rules_budget.oldest[] | [.line, .date, .from]]')
want='[[5,null,"none"],[8,"2026-02-01","written"],[6,"2026-04-30","review"],[3,"2026-05-04","written"],[4,"2026-11-20","review"]]'
[ "$got" = "$want" ] || fail "oldest review first: $got"
text="$(AIB_RULES_MAX_BYTES=100 "$AIB_BIN" context budget 2>/dev/null)"
echo "$text" | grep -q "RULES.md ${BYTES} / 100 bytes — over by $((BYTES - 100))" || fail "text says over: $text"
echo "$text" | grep -q "RULES.md:5  날짜 없음" || fail "text lists the undated rule first: $text"
pass "context budget: RULES.md ceiling and the rules to review first"

out="$("$AIB_BIN" context budget --json 2>/dev/null)"
echo "$out" | jq -e '.rules_budget.max == 32768 and .rules_budget.over == false' >/dev/null || fail "default ceiling 32768: $(echo "$out" | jq -c .rules_budget)"
"$AIB_BIN" context budget 2>/dev/null | grep -q "over by" && fail "under the ceiling: no 'over'"
pass "context budget: default ceiling 32768, quiet under it"

chk="$(AIB_RULES_MAX_BYTES=100 "$AIB_BIN" rules check "새 규칙 하나" 2>/dev/null)" || fail "rules check exit"
echo "$chk" | grep -q "상한" && echo "$chk" | grep -q "RULES.md:5" || fail "rules check names a rule to retire: $chk"
json="$(AIB_RULES_MAX_BYTES=100 "$AIB_BIN" rules check "새 규칙 하나" --json 2>/dev/null)"
echo "$json" | jq -e '.budget.over == true and .budget.retire.line == 5 and .budget.after > .budget.bytes' >/dev/null || fail "rules check json: $json"
chk="$(AIB_RULES_MAX_BYTES=100000 "$AIB_BIN" rules check "새 규칙 하나" 2>/dev/null)"
echo "$chk" | grep -q "상한" && fail "under the ceiling rules check stays quiet: $chk"
pass "rules check: past the ceiling, retire one when adding one"

lint="$(AIB_RULES_MAX_BYTES=100 "$AIB_BIN" wiki lint 2>&1 >/dev/null)"
echo "$lint" | grep -q "\[RULES OVER\]" || fail "wiki lint reports the ceiling: $lint"
lint="$(AIB_RULES_MAX_BYTES=100000 "$AIB_BIN" wiki lint 2>&1 >/dev/null)"
echo "$lint" | grep -q "\[RULES OVER\]" && fail "wiki lint quiet under the ceiling"
pass "wiki lint: [RULES OVER] past the ceiling"
