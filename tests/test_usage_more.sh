#!/usr/bin/env bash
# aib usage, second part: calls without a transcript (verify, council), what a conversation
# costs to open again (handoff preview), and a copy of the records outside this machine.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"; AIB="$ROOT/bin/aib"
fail() { echo "FAIL: $1"; exit 1; }; pass() { echo "PASS: $1"; }
TMP="$(mktemp -d)" && [ -n "$TMP" ] && TMP="$(cd "$TMP" && pwd -P)" && [ -n "$TMP" ] || { echo "FAIL: mktemp"; exit 1; }
trap 'rm -rf "$TMP"' EXIT
export HOME="$TMP/home" AIB_REGISTRY="$TMP/reg.json" AIB_USAGE_DIR="$TMP/u" CLAUDE_CONFIG_DIR="$TMP/c" CODEX_HOME="$TMP/x" AIB_REGISTER_FORCE=1 \
       AIB_ARCHIVE_NO_WORKER=1 AIB_NO_UPDATE_CHECK=1 AIB_CLAUDE_SETTINGS="$TMP/s.json" AIB_CLIENT_DIRS="$TMP/bin" AIB_USAGE=on TZ=Asia/Seoul
unset MAP_SESSION_ID CLAUDE_ENV_FILE CLAUDECODE AIB_DEFAULTS
mkdir -p "$HOME" "$TMP/bin" "$CLAUDE_CONFIG_DIR/projects/p" "$CODEX_HOME"
"$AIB" init "$TMP/b" </dev/null >/dev/null 2>&1 || fail init
cd "$TMP/b" || fail cd
cat > "$TMP/bin/claude" <<'SH'
#!/bin/bash
[ -z "${FAKE_FAIL:-}" ] || { echo boom >&2; exit 2; }
text="Claude stub provides a thorough valid response with sufficient words exceeding the twenty word minimum threshold so council response validation succeeds in this test run."
case "$*" in *"합의 정도를"*) text='{"score": 90, "summary": "ok"}' ;; *"<record>"*) text='{"verdict":"met","summary":"SECRET","gaps":[]}' ;; esac
jq -cn --arg r "$text" '{type:"result",subtype:"success",is_error:false,result:$r,modelUsage:{"claude-a":{inputTokens:3,outputTokens:1},"claude-t":{inputTokens:5,outputTokens:7,cacheReadInputTokens:11}},
  usage:{input_tokens:5,output_tokens:7,cache_read_input_tokens:11,cache_creation_input_tokens:30,cache_creation:{ephemeral_5m_input_tokens:10,ephemeral_1h_input_tokens:20}}}'
SH
cat > "$TMP/bin/codex" <<'SH'
#!/bin/bash
[ -z "${FAKE_FAIL:-}" ] || { echo boom >&2; exit 2; }
text="Codex stub provides a thorough valid response with sufficient words exceeding the twenty word minimum threshold so council response validation succeeds in this test run."
case "$*" in *"<record>"*) text='{"verdict":"met","summary":"SECRET","gaps":[]}' ;; esac
jq -cn --arg t "$text" '{type:"item.completed",item:{type:"agent_message",text:$t}}'
echo '{"type":"turn.completed","usage":{"input_tokens":50,"cached_input_tokens":20,"output_tokens":7}}'
SH
printf '#!/bin/sh\nexit 1\n' > "$TMP/bin/security"; chmod +x "$TMP"/bin/*; export PATH="$TMP/bin:$PATH"
SID=claude-20261216-090000-aaaa
printf '# Session: %s\n\n- **Client**: Claude Code\n- **Started**: 2026-12-16 09:00\n- **Ended**: 2026-12-16 10:00\n- **Status**: completed\n- **Task**: t\n- **Done**: d\n- **Check**: c\n\n## Log\n- [09:30] x\n' "$SID" > "sessions/$SID.md"
rows() { "$AIB" usage --days 9999 --json 2>/dev/null | jq -c "[.rows[] | select($1)] | $2"; }

# --- 1. verify and council --------------------------------------------------------------------
"$AIB" verify "$SID" --by claude >/dev/null 2>&1 || fail "verify by claude"
[ "$(rows '.who == "verify"' '.[0] | [.client, .model, .requests, .input, .write_5m, .write_1h, .write_unknown, .read, .output]')" = '["claude","claude-t",1,5,10,20,0,11,7]' ] || fail "verify is not counted: $(rows true .)"
"$AIB" verify "$SID" --by codex --model gpt-t >/dev/null 2>&1 || fail "verify by codex"
[ "$(rows '.who == "verify" and .client == "codex"' '.[0] | [.model, .requests, .input, .read, .output]')" = '["gpt-t",1,30,20,7]' ] || fail "codex counts its cached input apart: $(rows true .)"
! grep -rq SECRET "$AIB_USAGE_DIR" || fail "text was kept"
[ -z "$(find "$AIB_USAGE_DIR" -type f ! -perm 600)" ] || fail "file mode"
FAKE_FAIL=1 "$AIB" verify "$SID" --by claude >/dev/null 2>&1
AIB_USAGE=off "$AIB" verify "$SID" --by claude >/dev/null 2>&1
mkdir -p "$HOME/.aib"; echo '{"usage":"off"}' > "$HOME/.aib/defaults.json"; (unset AIB_USAGE; "$AIB" verify "$SID" --by claude >/dev/null 2>&1); rm "$HOME/.aib/defaults.json"
[ "$(rows '.who == "verify" and .client == "claude"' '.[0].requests')" = 1 ] || fail "a client that never ran, or usage off, was counted"
AIB_USAGE_DIR=/dev/null/x "$AIB" verify "$SID" --by claude >/dev/null 2>&1 || fail "verify fails when the count cannot be kept"
AIB_COUNCIL_MAX_RETRIES=0 AIB_COUNCIL_RETRY_DELAY=0 "$ROOT/scripts/council.sh" -r 1 --grace 0 topic > "$TMP/out" 2>&1 </dev/null || fail "council: $(tail -3 "$TMP/out")"
d="$(grep -ohE '/tmp/council/[0-9_]+' "$TMP/out" | head -1)"; [ -z "$d" ] || rm -rf "$d"
[ "$(rows '.who == "council" and .client == "claude"' '(.[0].requests >= 2) and (.[0].output == 7 * .[0].requests)')" = true ] && [ "$(rows '.who == "council" and .client == "codex"' '.[0].requests >= 1')" = true ] || fail "council is not counted: $(rows true .)"
"$AIB" usage --days 9999 2>/dev/null > "$TMP/txt"; grep -q 'Claude 교차 확인' "$TMP/txt" && grep -q 'Codex council' "$TMP/txt" || fail "text: $(cat "$TMP/txt")"
pass "calls without a transcript are counted, and never in the way"

# --- 2. What a conversation costs to open again ------------------------------------------------
C=11111111-1111-4111-8111-111111111111; T="$CLAUDE_CONFIG_DIR/projects/p/$C.jsonl"
req() { jq -cn --arg i "$1" --argjson ago "$2" --argjson r "$3" --argjson h "$4" --argjson s "${5:-false}" '{type:"assistant",timestamp:((now - $ago) | todate),isSidechain:$s,requestId:$i,message:{id:$i,model:"claude-t",usage:{input_tokens:5,cache_read_input_tokens:$r,cache_creation_input_tokens:100,output_tokens:9,cache_creation:{ephemeral_1h_input_tokens:$h,ephemeral_5m_input_tokens:(100-$h)}}}}'; }
{ req a 20000 1000 100; req b 10800 200000 100; req c 10 50 0 true; } > "$T"
mkdir -p sessions/.live; jq -n --arg s "$SID" --arg c "$C" '{version:1,session_id:$s,conversation:$c,event:"SessionEnd",state:"ended"}' > "sessions/.live/$SID.status"
"$AIB" handoff "$SID" --query '' --json > "$TMP/h" 2>/dev/null || fail handoff
jq -e '.conversation | .context == 200105 and .idle_seconds >= 10800 and .idle_seconds < 11000 and .cache == "expired" and .lifetime_seconds == 3600' "$TMP/h" >/dev/null || fail "conversation: $(jq -c .conversation "$TMP/h")"
grep -q '이전 대화: 문맥 200.1K · 마지막 요청 3시간 전 · 캐시 수명(1시간)이 지남' <<<"$("$AIB" handoff "$SID" --query '' 2>/dev/null)" || fail "preview text: $("$AIB" handoff "$SID" --query '')"
"$AIB" handoff "$SID" --query '' --write > "$TMP/w" 2>/dev/null || fail write; ! grep -q '이전 대화\|200105\|200.1K' "$(head -1 "$TMP/w")" "$TMP/w" || fail "the next agent is told about it"
chmod 000 "$T"; "$AIB" handoff "$SID" --query '' --json 2>/dev/null | jq -e '.schema == 1' >/dev/null || fail "a transcript that cannot be read breaks the preview"; chmod 600 "$T"
req n 30 0 0 | jq -c '.message.usage.cache_creation_input_tokens = 0 | .message.usage.cache_creation = null' > "$TMP/n"; cp "$T" "$TMP/t"; cat "$TMP/n" >> "$T"
[ "$("$AIB" handoff "$SID" --query '' --json 2>/dev/null | jq -r .conversation.cache)" = unknown ] || fail "a request without a cache takes over the lifetime of an older one"; cp "$TMP/t" "$T"
req d 60 200000 0 >> "$T"; [ "$("$AIB" handoff "$SID" --query '' --json 2>/dev/null | jq -r .conversation.cache)" = warm ] || fail "warm"
cp "$T" "$TMP/t"; req m 60 200000 50 >> "$T"; [ "$("$AIB" handoff "$SID" --query '' --json 2>/dev/null | jq -r .conversation.cache)" = unknown ] || fail "two lifetimes in one request"; cp "$TMP/t" "$T"
jq -cn '{type:"system",subtype:"compact_boundary"}' >> "$T"; [ "$("$AIB" handoff "$SID" --query '' --json 2>/dev/null | jq -c .conversation)" = null ] || fail "the size from before a compaction"
rm "$T"; "$AIB" handoff "$SID" --query '' --json 2>/dev/null | jq -e '.conversation == null and .schema == 1' >/dev/null || fail "no transcript"
pass "the handoff preview says how large and how old the conversation is; the next agent is not told"

# --- 3. A copy outside this machine ------------------------------------------------------------
{ req e 60 1000 100; } | jq -c --arg d "$TMP/b" '.cwd = $d' > "$T"; mkdir "$TMP/out dir"
total() { AIB_USAGE_DIR="${1:-$AIB_USAGE_DIR}" "$AIB" usage --all --days 9999 --json 2>/dev/null | jq -c '[.rows, .by_day]'; }
"$AIB" usage --export "$TMP/out dir" >/dev/null 2>&1 || fail export
E="$(ls "$TMP/out dir")"; [ "$(wc -l <<<"$E" | tr -d ' ')" = 1 ] && [[ "$E" =~ ^aib-usage-[0-9a-f]+\.jsonl$ ]] || fail "one file, no machine name: $E"
E="$TMP/out dir/$E"; [ "$(stat -c %a "$E" 2>/dev/null || stat -f %Lp "$E")" = 600 ] || fail "mode of the copy"
"$AIB" usage --export "$TMP/out dir" >/dev/null 2>&1; [ "$(ls -A "$TMP/out dir" | wc -l | tr -d ' ')" = 1 ] || fail "a second export adds a file"
was="$(total)"; mv "$T" "$TMP/gone"
AIB_USAGE_DIR="$TMP/u2" "$AIB" usage --import "$E" >/dev/null 2>&1 || fail import
[ "$(total "$TMP/u2")" = "$was" ] || fail "other numbers after the import: $(total "$TMP/u2") / $was"
AIB_USAGE_DIR="$TMP/u2" "$AIB" usage --import "$E" >/dev/null 2>&1; [ "$(total "$TMP/u2")" = "$was" ] || fail "imported twice, counted twice"
"$AIB" usage --import "$E" >/dev/null 2>&1; [ "$(total)" = "$was" ] || fail "own copy counted twice"
# The same conversation, longer: the newer record takes the place of the older; never back.
jq -c 'if .key | startswith("calls/") then . else .size += 100 | .rows[0].requests = 30 end' "$E" > "$TMP/longer.jsonl"
AIB_USAGE_DIR="$TMP/u2" "$AIB" usage --import "$TMP/longer.jsonl" >/dev/null 2>&1; AIB_USAGE_DIR="$TMP/u2" "$AIB" usage --import "$E" >/dev/null 2>&1
[ "$(total "$TMP/u2" | jq '[.[0][] | select(.who == "main") | .requests] | add')" = 30 ] || fail "a longer record is not taken: $(total "$TMP/u2")"
cat "$TMP/longer.jsonl" "$E" > "$TMP/both.jsonl"; AIB_USAGE_DIR="$TMP/u5" "$AIB" usage --import "$TMP/both.jsonl" >/dev/null 2>&1
[ "$(total "$TMP/u5")" = "$(total "$TMP/u2")" ] || fail "of two records in one file the shorter won"
# The copy never loses: not to a shorter record here, not when it cannot be read.
cp "$E" "$TMP/keep"; cp "$TMP/longer.jsonl" "$E"; "$AIB" usage --export "$TMP/out dir" >/dev/null 2>&1; jq -se 'any(.[]; .rows[0].requests == 30)' "$E" >/dev/null || fail "a longer record in the copy is replaced"
cp "$TMP/keep" "$E.new"; jq -c '.size = "9" | .rows = []' "$E.new" > "$E"; rm "$E.new"; "$AIB" usage --export "$TMP/out dir" >/dev/null 2>&1; [ "$(jq -s 'map(.rows | length) | add' "$E")" -gt 0 ] || fail "a record whose size is no number wins"; cp "$TMP/longer.jsonl" "$E"
chmod 000 "$E"; "$AIB" usage --export "$TMP/out dir" >/dev/null 2>&1 && fail "a copy that cannot be read is replaced"; chmod 600 "$E"; cmp -s "$E" "$TMP/longer.jsonl" || [ "$(jq -s length "$E")" = "$(jq -s length "$TMP/longer.jsonl")" ] || fail "the unreadable copy changed"; cp "$TMP/keep" "$E"
[ "$(ls -A "$TMP/out dir" | wc -l | tr -d ' ')" = 1 ] || fail "left a temporary file"
(cd "$TMP" && CDPATH="$TMP" "$AIB" usage --export "out dir" >/dev/null 2>&1) || fail "CDPATH"
# A record that is damaged or gone here stays in the copy.
n="$(wc -l < "$E")"; r="$(find "$AIB_USAGE_DIR/claude" -name '*.json' | grep calls | head -1)"; cp "$r" "$TMP/r"; printf '{"schema":1,"cli' > "$r"
"$AIB" usage --export "$TMP/out dir" >/dev/null 2>&1; [ "$(wc -l < "$E")" = "$n" ] || fail "a damaged record is lost from the copy"
"$AIB" usage --import "$E" >/dev/null 2>&1; [ "$(total)" = "$was" ] || fail "a damaged record is not repaired"
(cd "$TMP/out dir" && cp "$E" ./-x.jsonl && AIB_USAGE_DIR="$TMP/u4" "$AIB" usage --import -x.jsonl >/dev/null 2>&1; rm ./-x.jsonl); [ "$(total "$TMP/u4")" = "$was" ] || fail "a file whose name starts with a dash"
{ jq -c '.key = "../../../evil"' "$E" | head -1; jq -c '.key = "/abs"' "$E" | head -1; echo '{"schema":1,"client":"claude","key":"k","rows":"x"}'; echo garbage
  jq -c '.key = "odd" | .text = "SECRET" | .rows[0].model = "\u001b[31m" | .rows[0].input = "9" | .rows[0].who = 1' "$E" | head -1; } > "$TMP/bad.jsonl"
AIB_USAGE_DIR="$TMP/u3/in" "$AIB" usage --import "$TMP/bad.jsonl" >/dev/null 2>&1; [ -z "$(find "$TMP" -name 'evil*' -o -name 'abs*')" ] || fail "wrote outside"
! grep -rq SECRET "$TMP/u3" && AIB_USAGE_DIR="$TMP/u3/in" "$AIB" usage --all --days 9999 --json 2>/dev/null | jq -e '[.rows[] | [.model, .who]] == [["other","main"]] and .rows[0].input == 0' >/dev/null || fail "odd import"
"$AIB" usage --import "$TMP/none" >/dev/null 2>&1 && fail "a missing file is an error"; "$AIB" usage --export "$TMP/none" >/dev/null 2>&1 && fail "a missing folder is an error"
[ ! -e "$TMP/none" ] || fail "made the folder"
"$AIB" usage --export "$TMP/out dir" --daily >/dev/null 2>&1 || fail daily; rm "$E" "$AIB_USAGE_DIR/.last" 2>/dev/null
AIB_USAGE_SYNC=1 "$AIB" hook start claude </dev/null >/dev/null 2>&1 || fail hook; [ -s "$E" ] || fail "not copied by the daily run"
mv "$TMP/out dir" "$TMP/away"; grep -q '내보낼 폴더가 없습니다' <<<"$("$AIB" usage 2>&1)" || fail "a folder that is gone is not said"
rm "$AIB_USAGE_DIR/.last"; AIB_USAGE_SYNC=1 "$AIB" hook start claude </dev/null >/dev/null 2>&1 && [ ! -e "$TMP/out dir" ] || fail "start with the folder gone"
"$AIB" usage --export off >/dev/null 2>&1; grep -q '내보낼 폴더' <<<"$("$AIB" usage 2>&1)" && fail "still on"
pass "a copy in a folder of the user's choice, and back, without counting twice"
