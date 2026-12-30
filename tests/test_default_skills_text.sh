#!/usr/bin/env bash
# 1.11.0: the default skills say what really runs.
#  - council: the skill told agents to run `council.sh`, which is not on PATH
#    (the entry point is `aib council`), so following it failed first try.
#  - council: background in Claude Code, Codex sandbox approval, exit 2/3 = no consensus.
#  - learning-mode: trigger phrases and the non-trigger case in the description.
# 1.15.0: deepen (RFC v1.15) — explicit triggers only, the four questions, nothing
# changes before the user picks, and the E5 log lines.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL: $1"; exit 1; }
pass() { echo "PASS: $1"; }
C="$ROOT/templates/skills/council/SKILL.md"
L="$ROOT/templates/skills/learning-mode/SKILL.md"
D="$ROOT/templates/skills/deepen/SKILL.md"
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

[ -f "$D" ] || fail "no deepen skill template"
for f in "$C" "$L" "$D"; do
    grep -Eq 'Opus|Sonnet|Haiku|GPT-[0-9]|gpt-[0-9]' "$f" && fail "model name in $(basename "$(dirname "$f")"): $(grep -En 'Opus|Sonnet|Haiku|GPT-[0-9]|gpt-[0-9]' "$f" | head -2)"
done
pass "no model names"

ldesc=$(fm "$L" | sed -n 's/^description: //p')
for t in '가르쳐줘' '퀴즈 내줘' '학습 모드' 'teach me' 'X가 뭐야'; do
    echo "$ldesc" | grep -q "$t" || fail "learning-mode description lacks '$t'"
done
pass "learning-mode triggers"

grep -qx 'skills/deepen/SKILL.md:managed' "$ROOT/templates/.sync-manifest" || fail "deepen is not a managed template (sync would never update it)"
fm "$D" | grep -qx 'name: deepen' || fail "deepen name: $(fm "$D" | grep '^name:')"
ddesc=$(fm "$D" | sed -n 's/^description: //p')
for t in '깊게 해줘' '더 깊은 버전' '전문가처럼 끝까지' 'deepen' 'go deeper'; do
    echo "$ddesc" | grep -q "$t" || fail "deepen description lacks trigger '$t'"
done
for t in '명시적으로 요청할 때만' '깊은 복사' 'deep learning' 'learning-mode' 'council'; do
    echo "$ddesc" | grep -q "$t" || fail "deepen description lacks the non-trigger '$t'"
done
pass "deepen triggers and non-triggers"

for t in '전문가라면 더 할 일' '원자료' '방법과 도구' '바깥 판정' 'aib check run'; do
    grep -q "$t" "$D" || fail "deepen body lacks the question '$t'"
done
grep -q '고를 때까지 파일을 바꾸거나 명령을 돌리지 않는다' "$D" || fail "deepen does not wait for the user's pick"
grep -q '채택 / 일부만 / 원래대로' "$D" || fail "deepen has no choice list"
grep -q '스스로 켜지 않는다' "$D" || fail "deepen may turn itself on"
grep -q '역할극' "$D" && grep -q '미실시' "$D" || fail "deepen lacks the no-role-play or honest not-run line"
grep -qF -- '- [HH:MM] deepen: <원래 요청 요지> → <다시 쓴 요청 요지> (채택|일부|원래대로)' "$D" || fail "deepen E5 log line"
grep -qF -- '- [HH:MM] deepen 효과: <무엇이 달라졌나>' "$D" || fail "deepen E5 effect line"
pass "deepen body"

# Both rules must be inside the opt-in list, not unconditional skill steps.
parallel=$(grep -A2 '^- 세션 시작 지시.*\[AIB PARALLEL\].*경우에만.*인용문.*제외' "$D" | grep '^  - ')
grep -q '선택 전.*위임하지 않는다' <<<"$parallel" || fail "deepen: missing opt-in wait before the pick"
grep -q '선택 직후.*고른 범위.*서브에이전트.*동시에.*다시 묻지 않는다' <<<"$parallel" || fail "deepen: missing opt-in delegation after the pick"
pass "deepen distinguishes the session's parallel request from the skill itself"
