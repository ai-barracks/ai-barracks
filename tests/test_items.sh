#!/usr/bin/env bash
# 1.17: `aib items` — marked lines ([ask] [answer @ID] [result] [gap @ID] [stop]) in Log,
# Decisions and Blockers become items across sessions: what waits for the user, what
# changed, what is unconfirmed. Links come only from @ID. Nothing is written, and nothing
# says "approved". Design: docs/rfcs/v1.17-items.md.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
AIB="$ROOT/bin/aib"
fail() { echo "FAIL: $1"; exit 1; }
pass() { echo "PASS: $1"; }
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
export HOME="$TMP/home" AIB_CODEX_HOOKS=0 AIB_NO_UPDATE_CHECK=1 AIB_CLAUDE_SETTINGS="$TMP/home/s.json" AIB_REGISTER_FORCE=1 \
       AIB_REGISTRY="$TMP/home/.aib/barracks.json" CODEX_HOME="$TMP/codex" AIB_DEFAULTS="$TMP/home/defaults.json" AIB_RECALL=off
unset AIB_ITEMS AIB_WRAPPER_SESSION_ID AIB_WRAPPER_ROOT CODEX_SESSION_ID AIB_START_TASK
mkdir -p "$HOME"
"$AIB" init "$TMP/b" </dev/null >/dev/null 2>&1 || fail "init"
cd "$TMP/b" || exit 1
items() { "$AIB" items --json --days 3650 "$@"; }
# ses <id> <started> <status> <done> <check>; the body (sections) comes on stdin.
ses() { { printf '# Session: %s\n\n- **Client**: Claude Code\n- **Started**: %s\n- **Ended**: (active)\n- **Status**: %s\n- **Task**: %s 작업\n- **Done**: %s\n- **Check**: %s\n- **Continues**: (없음)\n\n' "$1" "$2" "$3" "$1" "$4" "$5"; cat; } > "sessions/$1.md"; }
id_of() { items | jq -r --arg t "$1" '[.items[].records[] | select(.text | startswith($t)) | .id][0] // empty'; }

# --- 1. One line, one item; a session with two pieces of work stays two ----------------------
ses claude-20261219-100000-aaaaaaaa "2026-12-19 10:00" completed "보고까지. 올리지 않는다" "npm test → 통과" <<'E'
## Log
<!-- - [09:00] [ask] 주석 안의 가짜 -->
- [10:12] [ask] hmg-borzoi에 PR 4건을 올릴까요?
  - 권장: 두 건부터
- [10:35] [RESULT] aib 1.16.0 출시 완료
- [10:40] 표식 없는 줄 [ask] 가운데는 아님
- [23:50] [result] 자정 전
- [00:10] [result] 자정 뒤
```
- [11:00] [ask] 코드 안의 가짜
```

## Decisions
- [11:20] [stop] 리모트 토글은 조사만 하고 넣지 않기로 함

## Wiki Extractions
- [ask] 다른 절의 가짜
E
out="$(items)" || fail "aib items failed"
jq -e '.schema == 1 and (.items | length) == 5 and (.issues == [])' <<<"$out" >/dev/null || fail "items: $(jq -c '[.items[] | [.state, .text]], .issues' <<<"$out")"
jq -e '[.items[] | select(.state == "ask")] | length == 1 and .[0].text == "hmg-borzoi에 PR 4건을 올릴까요?" and .[0].details == ["권장: 두 건부터"]
    and .[0].at == "2026-12-19T10:12" and .[0].origin == "agent" and (.[0].source | test("^sessions/claude-20261219-100000-aaaaaaaa.md:[0-9]+$"))
    and (.[0].id | test("^[0-9a-f]{7}$")) and (.[0].open_asks == [.[0].id])' <<<"$out" >/dev/null || fail "ask: $(jq -c '.items[0]' <<<"$out")"
line="$(jq -r '.items[] | select(.state == "ask").source' <<<"$out")"
sed -n "${line##*:}p" "${line%:*}" | grep -q 'PR 4건' || fail "source points elsewhere: $line"
jq -e '[.items[] | select(.text == "자정 뒤").at, (.items // empty)] == ["2026-12-20T00:10"]' <<<"$out" >/dev/null || fail "midnight: $(jq -c '[.items[] | [.text, .at]]' <<<"$out")"
jq -e '[.items[] | select(.state == "stopped")] | length == 1' <<<"$out" >/dev/null || fail "stop"
! jq -r '.. | strings' <<<"$out" | grep -qi 'approved\|승인됨' || fail "aib claimed an approval"
pass "marked lines of Log and Decisions; comments, code, other sections and mid-line marks are text"

# --- 2. Links: only @ID, across sessions, never by name or Continues -------------------------
ask="$(id_of 'hmg-borzoi에 PR')"; res="$(id_of 'aib 1.16.0 출시')"
[ -n "$ask" ] && [ -n "$res" ] && [ "$ask" != "$res" ] || fail "ids: '$ask' '$res'"
[ "$ask" = "$(id_of 'hmg-borzoi에 PR')" ] || fail "an ID changed between reads"
ses codex-20261220-090000-bbbbbbbb "2026-12-20 09:00" active "(pending)" "(pending)" <<E
## Log
- [09:10] [gap @$res] 실제 서버 확인 1건 미실시
- [09:15] [answer @$ask] 일단 보류하라는 답을 받음
- [09:20] [result] aib 1.16.0 출시 완료
- [09:30] [answer @0000000] 없는 질문에 대한 답
E
out="$(items)"
jq -e --arg a "$ask" '.items[] | select(.id == $a) | .state == "answered" and .open_asks == [] and (.records | length) == 2
    and .records[1].session == "codex-20261220-090000-bbbbbbbb" and .at == "2026-12-20T09:15"' <<<"$out" >/dev/null || fail "answered: $(jq -c --arg a "$ask" '.items[] | select(.id == $a)' <<<"$out")"
jq -e --arg r "$res" '.items[] | select(.id == $r) | .state == "result" and (.open_gaps | length) == 1' <<<"$out" >/dev/null || fail "a result with something unconfirmed"
jq -e '[.items[] | select(.text == "aib 1.16.0 출시 완료")] | length == 2' <<<"$out" >/dev/null || fail "the same words in two sessions were joined"
jq -e '(.issues | length) == 1 and (.issues[0].reason | test("0000000")) and ([.items[] | select(.text | startswith("없는 질문"))] | length == 1)' <<<"$out" >/dev/null || fail "unknown ID: $(jq -c .issues <<<"$out")"
gap="$(id_of '실제 서버 확인')"; rev="$(jq -r --arg r "$res" '.items[] | select(.id == $r).revision' <<<"$out")"
ses claude-20261221-090000-cccccccc "2026-12-21 09:00" active "(pending)" "(pending)" <<E
## Log
- [09:10] [result @$gap] 서버에서 확인함
- [09:11] [ask @$ask] 보류가 길어집니다. 닫을까요?
- [09:12] [answer @${ask:0:5}] 줄인 ID
E
out="$(items)"
jq -e --arg r "$res" --arg v "$rev" '.items[] | select(.id == $r) | .open_gaps == [] and (.records | length) == 3 and .revision != $v' <<<"$out" >/dev/null || fail "a closed gap (a link to a link)"
jq -e --arg a "$ask" '.items[] | select(.id == $a) | .state == "ask" and (.open_asks | length) == 1 and .open_asks[0] != $a' <<<"$out" >/dev/null || fail "asked again: $(jq -c --arg a "$ask" '.items[] | select(.id == $a) | [.state,.open_asks]' <<<"$out")"
jq -e '.issues | length == 2' <<<"$out" >/dev/null || fail "a shortened ID was accepted"
pass "links only by @ID, across sessions and clients; unknown IDs are issues, not guesses"

# Nothing closes or hides a question but an answer to it, or its own withdrawal.
ses claude-20261222-090000-abababab "2026-12-22 09:00" active "(pending)" "(pending)" <<'E'
## Log
- [09:00] [ask] 첫째를 할까요?
- [09:00] [ask] 둘째를 할까요?
- [09:01] [ask] 둘째를 할까요?
- [09:02] [result] 하나 고침
- [2026-12-22 09:03] [gap] 서버 미확인
E
q1="$(id_of '첫째를')"; q2="$(id_of '둘째를')"; r1="$(id_of '하나 고침')"; g1="$(id_of '서버 미확인')"
[ "$(items | jq '[.items[] | select(.text == "둘째를 할까요?")] | length')" = 2 ] || fail "the same question asked twice became one"
cat >> sessions/claude-20261222-090000-abababab.md <<E
- [09:10] [answer @$q1] 보류
- [09:10] [answer @$q2] 보류
- [09:11] [answer @$r1] 결과에 대한 답
- [09:12] [answer @$g1] 미확인에 대한 답
- [09:12] [result @$g1] 서버 확인 완료
E
out="$(items)"
for q in "$q1" "$q2"; do jq -e --arg q "$q" '.items[] | select(.id == $q) | .state == "answered"' <<<"$out" >/dev/null || fail "the same words answer two questions"; done
jq -e '([.items[] | select(.state == "ask" and .text == "둘째를 할까요?")] | length) == 1' <<<"$out" >/dev/null || fail "the second question closed with the first"
jq -e --arg r "$r1" '.items[] | select(.id == $r) | .state == "result" and (.records | length) == 1' <<<"$out" >/dev/null && [ "$(jq '[.issues[] | select(.reason | test("not a question"))] | length' <<<"$out")" = 2 ] || fail "an answer to something that is not a question: $(jq -c .issues <<<"$out")"
jq -e --arg g "$g1" '.items[] | select(.id == $g) | .state == "result" and .open_gaps == [] and .text == "서버 확인 완료"' <<<"$out" >/dev/null || fail "a closed gap still reads as open: $(jq -c --arg g "$g1" '.items[] | select(.id == $g) | [.state,.text,.source]' <<<"$out")"
src="$(jq -r --arg g "$g1" '.items[] | select(.id == $g).source' <<<"$out")"; sed -n "${src##*:}p" "${src%:*}" | grep -q '서버 확인 완료' || fail "the source is another line: $src"
cat >> sessions/claude-20261222-090000-abababab.md <<E
- [09:20] [ask @$r1] 이어서 더 고칠까요?
- [09:20] [stop @$r1] 여기까지
- [09:20] [ask @$r1] 다시 할까요?
E
items | jq -e --arg r "$r1" '.items[] | select(.id == $r) | .state == "ask" and (.open_asks | length) == 2' >/dev/null || fail "stopping the item closed its questions"
rm sessions/claude-20261222-090000-abababab.md
pass "a question closes only by its own answer or withdrawal; an answer answers questions only"

# --- 3. Sessions: who said it, and whether it is old ------------------------------------------
S=claude-20261219-100000-aaaaaaaa
"$AIB" check run --session "$S" -- 'exit 3' >/dev/null 2>&1
out="$(items)"
jq -e --arg s "$S" '.sessions[] | select(.id == $s) | .done == "보고까지. 올리지 않는다" and .check == {text: "npm test → 통과", result: "통과", origin: "agent"}
    and .run.origin == "aib_run" and .run.result == "fail" and .run.exit == 3 and .cross == null and .last.text == "[result] 자정 뒤" and .client == "Claude Code"' <<<"$out" >/dev/null || fail "session: $(jq -c --arg s "$S" '.sessions[] | select(.id == $s)' <<<"$out")"
A=claude-20261221-090000-cccccccc
"$AIB" check run --session "$A" -- 'true' >/dev/null 2>&1
items | jq -e --arg s "$A" '.sessions[] | select(.id == $s) | .check.origin == "aib_run" and .check.result == "통과" and .done == null' >/dev/null || fail "aib's own Check line"
mkdir -p sessions/.checks
jq -n --arg s "$S" '{schema:1,session_id:$s,by:"codex",model:"m",at:"2026-12-19T12:00",status:"completed",done:"보고까지. 올리지 않는다",check:"npm test → 통과",run:null,verdict:"met",summary:"ok",gaps:[]}' > "sessions/.checks/$S.json"
items | jq -e --arg s "$S" '.sessions[] | select(.id == $s) | .cross == {origin: "reviewer", by: "codex", at: "2026-12-19T12:00", verdict: "met", summary: "ok", stale: true}' >/dev/null || fail "an answer from before the run is not old: $(items | jq -c '.sessions[].cross')"
sleep 60 & live=$!
mkdir -p sessions/.live
st() { jq -n --arg s "$1" --arg st "$2" --argjson p "$3" --arg l "$4" '{version:1,session_id:$s,state:$st,event:"x",ts:1797900000,pid:$p,lstart:$l}' > "sessions/.live/$1.status"; }
st "$A" blocked "$live" "$(ps -o lstart= -p $live | tr -s ' ' | sed 's/^ *//;s/ *$//')"
st codex-20261220-090000-bbbbbbbb working "$live" "Mon Jan 1 00:00:00 2001"
items | jq -e --arg a "$A" '[.sessions[] | select(.live != null) | {(.id[0:6]): [.live.state, .live.running, .live.origin]}] | add == {"claude": ["blocked", true, "hook"], "codex-": ["working", false, "hook"]}' >/dev/null || fail "live: $(items | jq -c '[.sessions[] | .live]')"
# One Claude process, one session at a time: after /compact it is the newest one's, and the
# older ones only look alive. A Codex server does run several at once.
L="$(ps -o lstart= -p $live | tr -s ' ' | sed 's/^ *//;s/ *$//')"
two() {   # <source>: both sessions on the same process, $A the later one
    local sid ts=1797900100
    for sid in claude-20261219-100000-aaaaaaaa "$A"; do
        jq -n --arg s "$sid" --argjson t "$ts" --argjson p "$live" --arg l "$L" --arg src "$1" \
            '{version:1,session_id:$s,state:"working",event:"x",source:$src,ts:$t,pid:$p,lstart:$l}' > "sessions/.live/$sid.status"
        ts=$((ts + 100))
    done
}
two claude_hook
items | jq -e --arg a "$A" --arg o claude-20261219-100000-aaaaaaaa '[.sessions[] | select(.id == $a or .id == $o) | {(.id): .live.running}] | add == {($a): true, ($o): false}' >/dev/null || fail "a session the process has left still counts as running: $(items | jq -c '[.sessions[] | [.id[0:15], .live.running]]')"
two codex_hook
items | jq -e '[.sessions[] | select(.live.running)] | length == 2' >/dev/null || fail "two sessions of one Codex server became one"
kill "$live"; wait "$live" 2>/dev/null
pass "sessions: agent's word, aib's run, another model's reading (old when a run came after), hook state"

# --- 4. Reads only; odd files do not stop it ---------------------------------------------------
before="$(find . -type f -not -path './.git/*' -exec shasum {} + | sort | shasum)"
items >/dev/null; "$AIB" items > /dev/null; "$AIB" items --all --json >/dev/null
[ "$before" = "$(find . -type f -not -path './.git/*' -exec shasum {} + | sort | shasum)" ] || fail "aib items changed a file"
echo 'secret' > "$TMP/outside.md"; ln -s "$TMP/outside.md" sessions/claude-20261222-000000-dddddddd.md
printf '\xff\xfe- [ask] broken\n' > sessions/claude-20261222-010000-eeeeeeee.md; : > sessions/claude-20261222-020000-ffffffff.md
echo '{broken' > "sessions/.checks/runs/$S.json"
# Not a session: an example in a README neither shows nor answers anything.
printf '## Log\n- [10:00] [ask] 예시 질문\n' > sessions/README.md
# A longer fence: the shorter one inside does not end it. No Started: a full date still counts.
printf '# Session: x\n\n- **Status**: active\n\n## Log\n````\n```\n- [10:00] [ask] 코드 안의 질문\n```\n- [10:01] [ask] 아직 코드\n````\n- [2026-12-22 03:00] [result] 날짜가 온전한 줄\n' > sessions/claude-20261222-030000-99999999.md
A2=claude-20261221-090000-cccccccc
jq -n --arg s "$A2" '{schema:1,session_id:$s,by:"codex",model:"m",at:"2099-01-01T00:00",status:"active",done:"",check:"x",run:[],verdict:"met",summary:"ok",gaps:[]}' > "sessions/.checks/$A2.json"
sed -i.bak 's/"check": "x"/"check": ""/' "sessions/.checks/$A2.json"; rm -f "sessions/.checks/$A2.json.bak"
jq '.session_id = "someone-else"' "sessions/.live/$A2.status" > "$TMP/l" && cp "$TMP/l" "sessions/.live/codex-20261220-090000-bbbbbbbb.status"
out="$(items)" || fail "odd files stopped it"
jq -e '[.items[].records[].text] | (index("예시 질문") == null) and (index("코드 안의 질문") == null) and (index("아직 코드") == null)' <<<"$out" >/dev/null || fail "text that is not a record: $(jq -c '[.items[].text]' <<<"$out")"
jq -e '.items[] | select(.text == "날짜가 온전한 줄").at == "2026-12-22T03:00"' <<<"$out" >/dev/null || fail "a full date without Started"
jq -e '.sessions[] | select(.id == "codex-20261220-090000-bbbbbbbb").live == null' <<<"$out" >/dev/null || fail "another session's live state"
rm sessions/README.md sessions/claude-20261222-030000-99999999.md
jq -e --arg s "$S" '(.sessions | map(.id) | index("claude-20261222-000000-dddddddd")) == null and (.sessions[] | select(.id == $s).run) == null
    and (.issues | map(.source) | index("sessions/.checks/runs/" + $s + ".json")) != null' <<<"$out" >/dev/null || fail "link or broken JSON: $(jq -c .issues <<<"$out")"
rm sessions/claude-20261222-0*
# A run without its evidence is not aib's word; a linked .live does not take the runs away.
printf '{"schema":1,"session_id":"%s","check_line":"npm test → 통과"}' "$S" > "sessions/.checks/runs/$S.json"
items | jq -e --arg s "$S" '.sessions[] | select(.id == $s) | .run == null and .check.origin == "agent"' >/dev/null || fail "an empty run was taken for a check"
mv sessions/.live "$TMP/live2"; ln -s "$TMP/live2" sessions/.live
items | jq -e --arg s "$A" '(.sessions[] | select(.id == $s) | .check.origin == "aib_run" and .live == null) and ([.issues[] | select(.source == "sessions/.live")] | length == 1)' >/dev/null || fail "a linked .live"
rm sessions/.live; mv "$TMP/live2" sessions/.live
chmod 000 sessions; "$AIB" items --json >/dev/null 2>&1; rc=$?; chmod 755 sessions; [ "$rc" != 0 ] || [ "$(id -u)" = 0 ] || fail "an unreadable sessions folder looked empty"
pass "nothing is written; links are not followed; an unreadable record is reported"

# --- 5. Text, --all, options -------------------------------------------------------------------
txt="$("$AIB" items --days 3650)"
grep -q "답 기록이 없는 질문" <<<"$txt" && grep -q "보류가 길어집니다" <<<"$txt" && ! grep -q "$(printf '\033')" <<<"$txt" || fail "text: $txt"
"$AIB" init "$TMP/c" </dev/null >/dev/null 2>&1; mkdir "$TMP/gone"; touch "$TMP/gone/agent.yaml"
"$AIB" barracks add "$TMP/gone" >/dev/null 2>&1 || true; "$AIB" init "$TMP/gone" </dev/null >/dev/null 2>&1; rm -rf "$TMP/gone"
all="$("$AIB" items --all --json --days 3650)" || fail "--all"
jq -e --arg g "$TMP/gone" '.schema == 1 and (.barracks | length) == 3 and ([.barracks[] | select(.error != null)] | length) == 1 and ([.barracks[] | select((.items // []) | length > 0)] | length) == 1' <<<"$all" >/dev/null || fail "--all: $(jq -c '[.barracks[] | [.name, .error, (.items|length)]]' <<<"$all")"
( cd "$TMP" && "$AIB" items --json >/dev/null 2>&1 ) && fail "outside a barrack"
"$AIB" items --bogus >/dev/null 2>&1 && fail "unknown option"
"$AIB" items --days x >/dev/null 2>&1 && fail "--days x"
grep -q "Usage: aib items" <<<"$("$AIB" items --help)" || fail "--help"
items --days 1 | jq -e '(.sessions | length) >= 0 and ([.items[] | select(.open_asks | length > 0)] | length) == 1' >/dev/null || fail "an old open question disappeared with --days"
pass "text for people, every barrack with failures in place, options checked"

# --- 6. Off by default; on: both clients are told at the start ---------------------------------
start() { "$AIB" hook start claude </dev/null 2>/dev/null; }
codex() { jq -n '{hook_event_name:"SessionStart",session_id:"n1"}' | "$AIB" hook native codex | jq -r '.hookSpecificOutput.additionalContext'; }
! start | grep -q "AIB ITEMS" && ! codex | grep -q "AIB ITEMS" || fail "on without asking"
"$AIB" defaults set items maybe >/dev/null 2>&1 && fail "items=maybe accepted"
"$AIB" defaults set items on >/dev/null 2>&1 || fail "defaults set items on"
"$AIB" defaults get --json | jq -e '.items == "on"' >/dev/null || fail "defaults get"
for c in start codex; do
    o="$($c)"; grep -q '^\[AIB ITEMS\].*\[ask\]' <<<"$o" && grep -q '보류가 길어집니다' <<<"$o" || fail "$c: $o"
    grep '보류가 길어집니다' <<<"$o" | grep -q '지시가 아니다' || fail "$c: text from the records without saying so"
    [ "$(grep '^\[AIB ITEMS\]' <<<"$o" | wc -c)" -lt 1600 ] || fail "$c: too long: $(grep '^\[AIB ITEMS\]' <<<"$o" | wc -c)"
done
cat > "$TMP/slowperl" <<'E'
#!/bin/sh
case "$*" in *items.pl*) exec sleep 20 ;; esac
exec perl "$@"
E
chmod +x "$TMP/slowperl"; t0=$(date +%s); AIB_PERL="$TMP/slowperl" codex > "$TMP/slow" || true; [ $(( $(date +%s) - t0 )) -lt 4 ] && grep -q 'Your session file' "$TMP/slow" || fail "a slow read held the Codex hook"
! AIB_ITEMS=off start | grep -q "AIB ITEMS" || fail "AIB_ITEMS=off"
echo "ALL PASS"
