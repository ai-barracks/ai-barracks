#!/usr/bin/env bash
# 1.9.0: a correction given in two sessions becomes a rule candidate
# (`aib rules candidates`), the user adopts it into RULES.md Learned
# (`aib rules adopt`) or dismisses it (`aib rules dismiss`), and the next
# SessionStart — Claude's or Codex's — says so in [AIB REPEAT].
# Cases from the RFC (docs/rfcs/v1.9-working-style.md §11): Claude + Codex →
# one candidate; the other direction → not merged; twice in one session → not a
# repeat; copied from the continued session → not a repeat; a rule already there
# → ineffective; another barrack → not merged; dismissed → gone after a restart;
# adopted → gone on every machine (the rule cites its sessions).
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL: $1"; exit 1; }
pass() { echo "PASS: $1"; }
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
export HOME="$TMP/home" AIB_CODEX_HOOKS=0 AIB_NO_UPDATE_CHECK=1 AIB_CLAUDE_SETTINGS="$TMP/home/claude-settings.json" \
       AIB_LIVE_PID=$$ AIB_LIVE_LSTART="test" CODEX_HOME="$TMP/codex-home" AIB_CATCHUP_SINCE=20200101
unset AIB_WRAPPER_SESSION_ID AIB_WRAPPER_ROOT AIB_START_TASK AIB_REPEAT_MIN
mkdir -p "$HOME"
AIB="$ROOT/bin/aib"
TPL="$ROOT/templates/session-context.md"

# mk <sid> <client> <started> [continues] -- <correction>...: an ended session file.
mk() {
    local sid="$1" client="$2" started="$3" cont="(없음)"; shift 3
    if [ "${1:-}" != "--" ]; then cont="$1"; shift; fi
    shift
    python3 - "$TPL" "sessions/$sid.md" "$sid" "$client" "$started" "$cont" "$@" <<'PY'
import sys
tpl, out, sid, client, started, cont, *corr = sys.argv[1:]
t = open(tpl).read()
t = (t.replace("{{SESSION_ID}}", sid).replace("{{CLIENT_NAME}}", client).replace("{{STARTED}}", started)
      .replace("{{TASK}}", "작업").replace("- **Ended**: (active)", "- **Ended**: " + started)
      .replace("- **Status**: active", "- **Status**: completed").replace("- **Continues**: (없음)", "- **Continues**: " + cont))
marker = "<!-- Format: - [HH:MM] 조건: <언제> / 행동: <무엇을 하라·하지 말라> (→ 이번 조치) -->\n"
assert marker in t
t = t.replace(marker, marker + "".join("- [10:00] %s\n" % c for c in corr), 1)
open(out, "w").write(t)
PY
}
cands() { "$AIB" rules candidates --json; }

"$AIB" init "$TMP/b" </dev/null >/dev/null 2>&1 || fail "init"
cd "$TMP/b" || fail cd
[ "$(cands | jq '.candidates | length')" = 0 ] || fail "a new barrack has candidates"

# --- 1. Claude + Codex → one candidate; Codex's dateless ID dated by Started -------
mk claude-20261203-1000 "Claude Code" "2026-12-03 10:00" -- "조건: 고객용 릴리스 노트 / 행동: 사용자에게 보이는 변경만 (→ 내부 변경 3건 삭제)"
mk codex-native-0123456789abcdef "Codex CLI" "2026-12-09 15:00" -- "조건: 릴리스 노트 작성 / 행동: 내부 리팩터링은 빼고 사용자에게 보이는 변경만 적기"
out=$(cands) || fail "candidates: $out"
[ "$(jq '.candidates | length' <<<"$out")" = 1 ] || fail "want 1 candidate: $(jq -c .candidates <<<"$out")"
jq -e '.candidates[0] | .kind == "repeat" and .sessions == 2 and ([.sources[].client] == ["Claude", "Codex"])
       and ([.sources[].date] == ["2026-12-03", "2026-12-09"]) and (.rule | startswith("릴리스 노트 작성: "))' <<<"$out" >/dev/null \
    || fail "candidate shape: $(jq -c '.candidates[0]' <<<"$out")"
jq -e '.candidates[0].sources[0].text | contains("→") | not' <<<"$out" >/dev/null || fail "the '(→ 조치)' part belongs to the session, not the rule"
ID1=$(jq -r '.candidates[0].id' <<<"$out")
"$AIB" rules candidates > "$TMP/c.txt" 2>&1 || fail "text output"
grep -q "$ID1" "$TMP/c.txt" && grep -q '근거: 2026-12-03 Claude' "$TMP/c.txt" || fail "text output: $(cat "$TMP/c.txt")"
"$AIB" handoff claude-20261203-1000 --query '' --json > "$TMP/h.json" 2>/dev/null || fail "handoff"
jq -e '.summary.corrections == ["[10:00] 조건: 고객용 릴리스 노트 / 행동: 사용자에게 보이는 변경만 (→ 내부 변경 3건 삭제)"]' "$TMP/h.json" >/dev/null \
    || fail "handoff summary has no corrections: $(jq -c .summary "$TMP/h.json")"
pass "Claude + Codex: one candidate with both sources, dated and attributed; handoff carries corrections"

# A file name with a line break is not a session, and is not taken apart into another file.
mk one "Claude Code" "2026-12-10 10:00" -- "조건: 이름이 갈라진 파일 / 행동: 읽지 않기"; mv sessions/one.md notes-private.md
cp notes-private.md "sessions/_"$'\n'"notes-private.md"
mk claude-20261211-1000 "Claude Code" "2026-12-11 10:00" -- "조건: 이름이 갈라진 파일 / 행동: 읽지 않기"
[ "$(cands | jq '[.candidates[] | select(.rule | test("갈라진"))] | length')" = 0 ] || fail "a file outside sessions/ was read for corrections"
rm -f notes-private.md sessions/_* sessions/claude-20261211-1000.md

# --- 2. Twice in one session, unrelated text, the other direction ------------------
mk claude-20261204-0900 "Claude Code" "2026-12-04 09:00" -- "조건: 커밋 메시지 / 행동: 한국어로 쓰기" "조건: 커밋 메시지 / 행동: 한국어로 쓰기"
mk claude-20261205-0900 "Claude Code" "2026-12-05 09:00" -- "조건: 답변할 때 / 행동: 표 대신 짧은 문단"
mk claude-20261206-0900 "Claude Code" "2026-12-06 09:00" -- "조건: 배포 노트 / 행동: 내부 변경은 빼기"
mk claude-20261207-0900 "Claude Code" "2026-12-07 09:00" -- "조건: 배포 노트 / 행동: 내부 변경도 넣기"
out=$(cands)
jq -e '[.candidates[] | select(.rule | test("한국어"))] | length == 0' <<<"$out" >/dev/null || fail "two entries of one session made a candidate"
jq -e '[.candidates[] | select(.rule | test("짧은 문단"))] | length == 0' <<<"$out" >/dev/null || fail "an unrelated correction made a candidate"
jq -e '[.candidates[] | select(.kind == "conflict")] | length == 1' <<<"$out" >/dev/null || fail "want one conflict: $(jq -c '[.candidates[] | {kind, rule}]' <<<"$out")"
jq -e '[.candidates[] | select(.kind == "conflict")][0] | (.rule == "배포 노트: 내부 변경도 넣기") and ([.sources[].date] == ["2026-12-06", "2026-12-07"])' <<<"$out" >/dev/null \
    || fail "conflict shape: $(jq -c '[.candidates[] | select(.kind == "conflict")][0]' <<<"$out")"
jq -e '[.candidates[] | select(.kind == "repeat" and (.rule | test("배포")))] | length == 0' <<<"$out" >/dev/null || fail "opposite directions merged into a repeat"
pass "one session twice: no; unrelated: no; the other way: a conflict, not merged"

# --- 3. Copied from the continued session is not a repeat --------------------------
mk claude-20261208-0900 "Claude Code" "2026-12-08 09:00" -- "조건: PR 설명 / 행동: 스크린샷 첨부"
mk claude-20261208-1400 "Claude Code" "2026-12-08 14:00" "claude-20261208-0900 (인계)" -- "조건: PR 설명 / 행동: 스크린샷 첨부"
jq -e '[.candidates[] | select(.rule | test("스크린샷"))] | length == 0' <<<"$(cands)" >/dev/null || fail "a correction copied from the handoff counted"
mk claude-20261210-0900 "Claude Code" "2026-12-10 09:00" -- "조건: PR 설명 / 행동: 스크린샷 첨부"
jq -e '[.candidates[] | select(.rule | test("스크린샷"))] | length == 1' <<<"$(cands)" >/dev/null || fail "an independent third session must count"
pass "handoff copy: not a repeat; an independent session is"

# --- 4. A rule already in RULES.md → ineffective -------------------------------------
"$ROOT/scripts/rules-review.pl" --append-learned RULES.md --line "[2026-11-01] PR 설명에는 스크린샷을 첨부한다 — source: 수동" || fail "seed rule"
out=$(cands)
jq -e '[.candidates[] | select(.rule | test("스크린샷"))][0] | .kind == "ineffective" and (.similar_rules | length) >= 1' <<<"$out" >/dev/null \
    || fail "rule exists but repeated: $(jq -c '[.candidates[] | select(.rule | test("스크린샷"))]' <<<"$out")"
pass "a rule that exists and was repeated anyway: ineffective, with the rule"

# --- 5. Another barrack is not merged ----------------------------------------------
"$AIB" init "$TMP/other" </dev/null >/dev/null 2>&1 || fail "init other"
( cd "$TMP/other" && mk claude-20261211-0900 "Claude Code" "2026-12-11 09:00" -- "조건: 고객용 릴리스 노트 / 행동: 사용자에게 보이는 변경만"
  [ "$("$AIB" rules candidates --json | jq '.candidates | length')" = 0 ] ) || fail "corrections of another barrack were merged"
pass "another barrack: not merged"

# --- 6. [AIB REPEAT] at SessionStart, Claude and Codex -----------------------------
"$AIB" hook start claude > "$TMP/start.out" 2>/dev/null || fail "hook start"
grep -c '^\[AIB REPEAT\]' "$TMP/start.out" | grep -qx 2 || fail "want two [AIB REPEAT] lines: $(grep REPEAT "$TMP/start.out")"
grep -q '^\[AIB REPEAT\] 규칙 후보 [0-9]*건: .*사용자에게 채택 여부를 묻는다' "$TMP/start.out" || fail "first line: $(grep REPEAT "$TMP/start.out")"
"$AIB" hook end claude >/dev/null 2>&1
jq -n '{hook_event_name:"SessionStart",session_id:"rep-1"}' | "$AIB" hook native codex > "$TMP/codex.out" || fail "Codex SessionStart"
[ "$(jq -s length "$TMP/codex.out")" = 1 ] || fail "Codex: more than one JSON value"
jq -r '.hookSpecificOutput.additionalContext' "$TMP/codex.out" | grep -q '^\[AIB REPEAT\] 규칙 후보' || fail "Codex context has no [AIB REPEAT]"
jq -n '{hook_event_name:"SessionEnd",session_id:"rep-1"}' | "$AIB" hook native codex >/dev/null 2>&1
pass "[AIB REPEAT]: two lines at most, in Claude's stdout and Codex's JSON"

# --- 7. Adopt: Learned only, sources cited, checks, gone everywhere ----------------
"$AIB" sessions seal claude-20261203-1000 >/dev/null 2>&1 || true
cp RULES.md "$TMP/rules.before"
"$AIB" rules adopt "$ID1" --text "고객용 릴리스 노트에는 사용자에게 보이는 변경만 적는다" > "$TMP/adopt.out" 2>&1 || fail "adopt: $(cat "$TMP/adopt.out")"
last=$(awk '/^## /{s=$0} s=="## Learned" && /^- /{l=$0} END{print l}' RULES.md)
[[ "$last" =~ ^-\ \[[0-9]{4}-[0-9]{2}-[0-9]{2}\]\ 고객용\ 릴리스\ 노트에는\ 사용자에게\ 보이는\ 변경만\ 적는다\ —\ source:\ claude-20261203-1000,\ codex-native-0123456789abcdef$ ]] \
    || fail "Learned line: $last"
diff <(sed -n '/^## Must Always/,/^## Learned/p' "$TMP/rules.before") <(sed -n '/^## Must Always/,/^## Learned/p' RULES.md) >/dev/null || fail "adopt touched Must Always/Never"
[ "$(cat sessions/.rules-review/.gitignore)" = '*' ] || fail "the review folder must ignore itself"
cands | jq -e --arg id "$ID1" '[.candidates[] | select(.id == $id)] | length == 0' >/dev/null || fail "adopted candidate still listed"
"$AIB" sessions verify --quiet >/dev/null 2>&1 || fail "adopt changed a sealed session file"
# Another machine: no local decisions, but the rule cites the sessions.
mv sessions/.rules-review "$TMP/review.saved"
cands | jq -e '[.candidates[] | select(.rule | test("보이는 변경만"))] | length == 0' >/dev/null || fail "without the local decision the adopted candidate came back"
mv "$TMP/review.saved" sessions/.rules-review
pass "adopt: one Learned bullet with its sources, Must untouched, gone here and on another machine"

# --- 8. Dismiss --once / --reject survive a restart ---------------------------------
CID=$(cands | jq -r '[.candidates[] | select(.kind == "conflict")][0].id')
"$AIB" rules dismiss "$CID" --once >/dev/null 2>&1 || fail "dismiss --once"
cands | jq -e --arg id "$CID" '[.candidates[] | select(.id == $id)] | length == 0' >/dev/null || fail "dismissed --once still listed"
mk claude-20261212-0900 "Claude Code" "2026-12-12 09:00" -- "조건: 커밋 메시지 / 행동: 한국어로 쓰기"
mk claude-20261213-0900 "Claude Code" "2026-12-13 09:00" -- "조건: 커밋 메시지 작성 / 행동: 한국어로"
KID=$(cands | jq -r '[.candidates[] | select(.rule | test("한국어"))][0].id')
[ -n "$KID" ] && [ "$KID" != null ] || fail "no Korean-commit candidate: $(cands | jq -c '[.candidates[].rule]')"
"$AIB" rules dismiss "$KID" --reject >/dev/null 2>&1 || fail "dismiss --reject"
mk claude-20261214-0900 "Claude Code" "2026-12-14 09:00" -- "조건: 커밋 메시지 / 행동: 한국어로 쓰기"
mk claude-20261214-1000 "Claude Code" "2026-12-14 10:00" -- "조건: 커밋 메시지 / 행동: 한국어로 쓰기"
cands | jq -e '[.candidates[] | select(.rule | test("한국어"))] | length == 0' >/dev/null || fail "a rejected rule came back"
pass "dismiss: --once closes these corrections, --reject keeps the rule from coming back"

# --- 9. Adopt refuses what rules check would warn about, unless --force -------------
SID=$(cands | jq -r '[.candidates[] | select(.rule | test("스크린샷"))][0].id')
long=$(printf '긴 규칙 %.0s' $(seq 1 80))
"$AIB" rules adopt "$SID" --text "$long" >/dev/null 2>"$TMP/long.err" && fail "a rule over 600 bytes was adopted"
grep -q '600' "$TMP/long.err" || fail "no reason given: $(cat "$TMP/long.err")"
AIB_RULES_MAX_BYTES=100 "$AIB" rules adopt "$SID" >/dev/null 2>"$TMP/budget.err" && fail "adopted past the RULES ceiling"
grep -q 'RULES.archive.md' "$TMP/budget.err" || fail "ceiling refusal does not say what to do: $(cat "$TMP/budget.err")"
AIB_RULES_MAX_BYTES=100 "$AIB" rules adopt "$SID" --force --json > "$TMP/force.json" 2>/dev/null || fail "--force"
jq -e '.action == "adopt" and (.similar | length) >= 1' "$TMP/force.json" >/dev/null || fail "adopt --json: $(cat "$TMP/force.json")"
"$AIB" rules adopt nope >/dev/null 2>&1 && fail "unknown id adopted"
pass "adopt: refuses >600 bytes and past the ceiling (--force overrides), reports similar rules"

echo "ALL PASS"
