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
json="$(AIB_RULES_MAX_BYTES=100 "$AIB_BIN" rules check "새 규칙 하나" --json 2>/dev/null)" || fail "rules check json exit"
echo "$json" | jq -e '.budget.over == true and .budget.retire.line == 5 and .budget.after > .budget.bytes' >/dev/null || fail "rules check json: $json"
chk="$(AIB_RULES_MAX_BYTES=100000 "$AIB_BIN" rules check "새 규칙 하나" 2>/dev/null)" || fail "rules check exit (under)"
echo "$chk" | grep -q "상한" && fail "under the ceiling rules check stays quiet: $chk"
pass "rules check: past the ceiling, retire one when adding one"

lint="$(AIB_RULES_MAX_BYTES=100 "$AIB_BIN" wiki lint 2>&1 >/dev/null)" || fail "wiki lint exit (over): $lint"
echo "$lint" | grep -q "\[RULES OVER\]" || fail "wiki lint reports the ceiling: $lint"
lint="$(AIB_RULES_MAX_BYTES=100000 "$AIB_BIN" wiki lint 2>&1 >/dev/null)" || fail "wiki lint exit (under): $lint"
echo "$lint" | grep -q "\[RULES OVER\]" && fail "wiki lint quiet under the ceiling"
pass "wiki lint: [RULES OVER] past the ceiling"

# --- review fixes (Codex gpt-6-astra, 2026-12-10) ----------------------------------
# "after" is exact (bytes + new rule + newline), equal is not over, crossing from
# under to over warns, and the warning shows the sum it compares.
NEW="새 규칙 하나"; NB=$(printf '%s' "$NEW" | wc -c | tr -d ' ')
json="$(AIB_RULES_MAX_BYTES=$((BYTES + NB + 1)) "$AIB_BIN" rules check "$NEW" --json 2>/dev/null)" || fail "rules check exit (equal)"
echo "$json" | jq -e --argjson a $((BYTES + NB + 1)) '.budget.after == $a and .budget.over == false' >/dev/null \
    || fail "after = bytes + rule + newline, equal is not over: $json"
json="$(AIB_RULES_MAX_BYTES=$((BYTES + NB)) "$AIB_BIN" rules check "$NEW" --json 2>/dev/null)" || fail "rules check exit (cross)"
echo "$json" | jq -e '.budget.over == true and .budget.bytes <= .budget.max' >/dev/null || fail "under before, over after: $json"
chk="$(AIB_RULES_MAX_BYTES=$((BYTES + NB)) "$AIB_BIN" rules check "$NEW" 2>/dev/null)" || fail "rules check text exit"
echo "$chk" | grep -qF "$BYTES + 새 $NB + 줄바꿈 1 = $((BYTES + NB + 1)) > $((BYTES + NB))" || fail "the warning shows the sum it compares: $chk"
pass "rules check: exact after with the newline, equal is not over, crossing warns"

# wiki lint finishes (exit 0, summary line) on an Index with no topic links.
AIB_RULES_MAX_BYTES=100 "$AIB_BIN" wiki lint >/dev/null 2>"$TMP/lint.err" || fail "wiki lint exit: $(cat "$TMP/lint.err")"
grep -q "Wiki lint:" "$TMP/lint.err" || fail "wiki lint reaches its summary: $(cat "$TMP/lint.err")"
pass "wiki lint: runs to the end on an Index without topic links"

# Bullets in fenced code and HTML comments are not rules.
BR2="$TMP/b2"; mkdir -p "$BR2/wiki/topics"; cd "$BR2" || fail "cd b2"
touch agent.yaml; printf '| Topic | File |\n|---|---|\n' > wiki/Index.md
cat > RULES.md <<'EOF2'
# Rules
- [2026-05-04] real rule
```
- example only in a fence
```
<!--
- hidden example in a comment
-->
- [2026-06-01] second real rule
EOF2
out="$("$AIB_BIN" context budget --json 2>/dev/null)" || fail "budget exit (b2)"
got=$(echo "$out" | jq -c '[.rules_budget.oldest[] | .line]')
[ "$got" = "[2,9]" ] || fail "only real bullets are retire candidates: $got"
got=$(echo "$out" | jq -c '[.rules_top[] | .line] | sort')
[ "$got" = "[2,9]" ] || fail "only real bullets are the longest: $got"
pass "context budget: bullets in code fences and HTML comments are not rules"

# A large RULES.md: the helper succeeds (no SIGPIPE status from sort | head).
LC_ALL=C awk 'BEGIN { for (i = 0; i < 100000; i++) printf "- [2026-01-01] rule %d\n", i }' > RULES.md
( AIB_SOURCE_ONLY=1 source "$AIB_BIN"; set -o pipefail; _rules_by_review RULES.md 5 > "$TMP/large.json" ) || fail "large RULES.md: helper exit status $?"
[ "$(jq -c '[.[] | .line]' "$TMP/large.json")" = "[1,2,3,4,5]" ] || fail "large RULES.md: the first five rules: $(head -c 200 "$TMP/large.json")"
( AIB_SOURCE_ONLY=1 source "$AIB_BIN"; set -o pipefail; _budget_top_bullets RULES.md 5 >/dev/null ) || fail "large RULES.md: top bullets exit status $?"
pass "large RULES.md: helpers exit 0"


# --- re-review fixes (Codex gpt-6-astra, 2026-12-10) -------------------------------
# Fences and comments in combination: a comment line ending in "~~~ -->", a fence
# opened by a list item and closed indented, a longer fence holding a shorter one,
# a tilde fence holding backticks, a comment opened by "- <!--" or after content.
cat > RULES.md <<'EOF2'
# Rules
<!--
- hidden 1
~~~ -->
- [2026-01-01] real A
- ```sh
- code 1
  ```
- [2026-01-02] real B
````
```
- code 2
````
- [2026-01-03] real C
~~~
```
- code 3
~~~
- [2026-01-04] real D
- <!--
```
- hidden 2
-->
- [2026-01-05] real E
<div><!--
- hidden 3
-->
- [2026-01-06] real F
EOF2
out="$("$AIB_BIN" context budget --json 2>/dev/null)" || fail "budget exit (composite)"
got=$(echo "$out" | jq -c '[.rules_budget.oldest[] | .date]')
[ "$got" = '["2026-01-01","2026-01-02","2026-01-03","2026-01-04","2026-01-05"]' ] || fail "composite fences and comments: $got"
n=$(AIB_SOURCE_ONLY=1 bash -c 'source "$1"; _md_bullets RULES.md | wc -l' _ "$AIB_BIN" | tr -d ' ')
[ "$n" = 6 ] || fail "composite: exactly the 6 real rules: $n"
pass "context budget: fences and comments in combination"

# wiki lint reports an unreadable Index instead of passing it.
chmod 000 wiki/Index.md
"$AIB_BIN" wiki lint >/dev/null 2>"$TMP/lint.err"
chmod 644 wiki/Index.md
grep -q "UNREADABLE" "$TMP/lint.err" || fail "unreadable Index is reported: $(cat "$TMP/lint.err")"
grep -q "no issues found" "$TMP/lint.err" && fail "unreadable Index is not 'no issues'"
pass "wiki lint: an unreadable Index is an issue"


# --- second re-review (Codex gpt-6-astra, 2026-12-10, cut short by the usage limit) ---
cat > RULES.md <<'EOF2'
# Rules
-   ```md
- hidden 1
    ```
- [2026-02-01] real A
- `<!--` 문법은 유지한다
- ```code``` 문법
text <!-- first --> <!-- second
- hidden 2
--> <!-- third
- hidden 3
-->
- [2026-02-02] real B
EOF2
got=$(AIB_SOURCE_ONLY=1 bash -c 'source "$1"; _md_bullets RULES.md | cut -f3' _ "$AIB_BIN" | tr '\n' '|')
[ "$got" = '- [2026-02-01] real A|- `<!--` 문법은 유지한다|- ```code``` 문법|- [2026-02-02] real B|' ] || fail "second-round fences and comments: $got"
pass "context budget: wide list fences, code spans and several comments on a line"

# wiki lint counts every missing topic in its summary (the loop ran in a subshell).
mkdir -p wiki/topics
printf '# Index\n' > wiki/Index.md
base=$("$AIB_BIN" wiki lint 2>&1 >/dev/null | sed -n 's/.*Wiki lint: \([0-9]*\) issue.*/\1/p')
printf '# Index\n- [a](topics/missing-one.md)\n- [b](topics/missing-two.md)\n' > wiki/Index.md
now=$("$AIB_BIN" wiki lint 2>&1 >/dev/null | sed -n 's/.*Wiki lint: \([0-9]*\) issue.*/\1/p')
[ "$now" = "$(( ${base:-0} + 2 ))" ] || fail "two missing topics are two issues: ${base:-0} -> ${now:-0}"
pass "wiki lint: missing topics are counted in the summary"
