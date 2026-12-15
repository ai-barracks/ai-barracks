#!/usr/bin/env bash
# aib context budget: bytes of the files every session reads before any work,
# per client, plus the longest RULES bullets and Index rows (the usual growth).
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
AIB_BIN="${SCRIPT_DIR}/../bin/aib"
fail() { echo "FAIL: $1"; exit 1; }
pass() { echo "PASS: $1"; }

TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
BR="$TMP/barrack"; mkdir -p "$BR/wiki"
cd "$BR" || fail "cd"
touch agent.yaml
printf 'claude protocol\n' > CLAUDE.md                 # 16 bytes
printf 'codex protocol!!\n' > AGENTS.md                # 17 bytes
printf -- '- short\n- %s\n- mid rule here\n' "$(printf 'x%.0s' $(seq 1 700))" > RULES.md
printf 'growth\n' > GROWTH.md                          # 7 bytes
printf 'soul\n' > SOUL.md                              # 5 bytes (read at start since 1.9.0)
printf '| Topic | File |\n|---|---|\n| Alpha | a.md |\n| Beta long row | b.md and more text |\n' > wiki/Index.md

out="$("$AIB_BIN" context budget --json 2>/dev/null)"; rc=$?
[ "$rc" = 0 ] || fail "exit $rc"
[ "$(printf '%s\n' "$out" | wc -l | tr -d ' ')" = 1 ] || fail "json must be one line"
echo "$out" | jq -e '.schema == 1' >/dev/null || fail "schema: $out"

rules=$(wc -c < RULES.md | tr -d ' '); growth=$(wc -c < GROWTH.md | tr -d ' '); idx=$(wc -c < wiki/Index.md | tr -d ' ')
want_claude=$((16 + 5 + rules + growth + idx)); want_codex=$((17 + 5 + rules + growth + idx))
echo "$out" | jq -e --argjson c "$want_claude" --argjson x "$want_codex" '.clients.claude == $c and .clients.codex == $x' >/dev/null \
    || fail "client totals: $(echo "$out" | jq -c .clients) want $want_claude/$want_codex"
echo "$out" | jq -e --argjson t "$((16 + 17 + 5 + rules + growth + idx))" '.total == $t and .hook == "unmeasured"' >/dev/null || fail "total/hook: $out"
echo "$out" | jq -e '.files | map(select(.path=="SOUL.md"))[0].load == "protocol"' >/dev/null || fail "SOUL.md is not counted as protocol"
pass "t_budget_totals: per-client totals = auto file + protocol files (SOUL.md included)"

echo "$out" | jq -e '.files | map(select(.path=="CLAUDE.md"))[0].load == "auto:claude"' >/dev/null || fail "load type CLAUDE.md"
echo "$out" | jq -e '.files | map(select(.path=="RULES.md"))[0].load == "protocol"' >/dev/null || fail "load type RULES.md"
pass "t_budget_load_types"

echo "$out" | jq -e '.rules_top[0].line == 2 and .rules_top[0].bytes == 702' >/dev/null || fail "rules_top: $(echo "$out" | jq -c .rules_top)"
echo "$out" | jq -e '.rules_over_600 == 1' >/dev/null || fail "rules_over_600"
pass "t_budget_rules_top: longest bullet first, byte length, count over 600"

echo "$out" | jq -e '.index_top[0].topic == "Beta long row" and .index_top[0].line == 4' >/dev/null || fail "index_top: $(echo "$out" | jq -c .index_top)"
echo "$out" | jq -e '[.index_top[].topic] | index("Topic") == null' >/dev/null || fail "header row counted"
pass "t_budget_index_top: header and separator rows skipped"

rm AGENTS.md wiki/Index.md
out="$("$AIB_BIN" context budget --json 2>/dev/null)"; rc=$?
[ "$rc" = 0 ] || fail "missing files exit $rc"
echo "$out" | jq -e '(.files | map(.path) | index("AGENTS.md")) == null and .clients.codex == 0 and .index_top == []' >/dev/null \
    || fail "missing files: $out"
pass "t_budget_missing_files: absent files are skipped, a client without its auto file is 0"

txt="$("$AIB_BIN" context budget 2>/dev/null)" || fail "text exit"
echo "$txt" | grep -q "claude" || fail "text output: $txt"
pass "t_budget_text"

cd "$TMP" && mkdir plain && cd plain
"$AIB_BIN" context budget >/dev/null 2>&1 && fail "outside a barrack must fail"
pass "t_budget_outside_barrack"
