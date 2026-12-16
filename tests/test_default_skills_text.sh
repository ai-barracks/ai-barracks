#!/usr/bin/env bash
# 1.11.0: the default skills say what really runs.
#  - council: the skill told agents to run `council.sh`, which is not on PATH
#    (the entry point is `aib council`), so following it failed first try.
#  - council: background in Claude Code, Codex sandbox approval, exit 2/3 = no consensus.
#  - learning-mode: trigger phrases and the non-trigger case in the description.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL: $1"; exit 1; }
pass() { echo "PASS: $1"; }
C="$ROOT/templates/skills/council/SKILL.md"
L="$ROOT/templates/skills/learning-mode/SKILL.md"
fm() { awk 'NR==1 && /^---$/ {f=1; next} f && /^---$/ {exit} f' "$1"; }

grep -q 'council\.sh' "$C" && fail "council skill still names council.sh: $(grep -n 'council\.sh' "$C" | head -3)"
cmds=$(awk '/^```bash$/ {b=1; next} b && /^```$/ {exit} b && NF && !/^#/' "$C")
[ -n "$cmds" ] || fail "council skill has no bash example"
echo "$cmds" | grep -v '^aib council' >/dev/null && fail "council example runs something other than aib council: $cmds"
help_text=$(AIB_NO_UPDATE_CHECK=1 "$ROOT/bin/aib" help 2>&1)
grep -q '^  council ' <<<"$help_text" || fail "aib help has no council command"
pass "council run command exists"

fm "$C" | grep -qx 'allowed-tools: Bash(aib council \*), Read, Write' || fail "council allowed-tools: $(fm "$C" | grep allowed-tools)"
desc=$(fm "$C" | sed -n 's/^description: //p')
echo "$desc" | grep -q '제안' && echo "$desc" | grep -q 'council 돌려줘' || fail "council description: $desc"
pass "council frontmatter"

grep -q 'exit 2' "$C" && grep -q '합의 불가' "$C" && grep -Eq 'exit 2[·, ]+3|exit 2.{0,6}3' "$C" || fail "council skill does not explain exit 2/3"
pass "council exit codes"

grep -q '백그라운드' "$C" || fail "council skill does not say to run in the background in Claude Code"
grep -q 'Codex' "$C" && grep -q '샌드박스' "$C" && grep -q 'Not logged in' "$C" || fail "council skill has no Codex sandbox guidance"
pass "council background"

for f in "$C" "$L"; do
    grep -Eq 'Opus|Sonnet|Haiku|GPT-[0-9]|gpt-[0-9]' "$f" && fail "model name in $(basename "$(dirname "$f")"): $(grep -En 'Opus|Sonnet|Haiku|GPT-[0-9]|gpt-[0-9]' "$f" | head -2)"
done
pass "no model names"

ldesc=$(fm "$L" | sed -n 's/^description: //p')
for t in '가르쳐줘' '퀴즈 내줘' '학습 모드' 'teach me' 'X가 뭐야'; do
    echo "$ldesc" | grep -q "$t" || fail "learning-mode description lacks '$t'"
done
pass "learning-mode triggers"
