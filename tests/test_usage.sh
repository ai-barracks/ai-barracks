#!/usr/bin/env bash
# aib usage (v1.19): token totals from the transcripts Claude Code and Codex keep on this
# machine. One small record per transcript stays after the transcript itself is deleted.
# Only numbers, model names and the folder are kept; what cannot be known is never a 0.
set -uo pipefail
AIB="$(cd "$(dirname "$0")/.." && pwd)/bin/aib"
fail() { echo "FAIL: $1"; exit 1; }
pass() { echo "PASS: $1"; }
TMP="$(mktemp -d)" && [ -n "$TMP" ] && TMP="$(cd "$TMP" && pwd -P)" && [ -n "$TMP" ] || { echo "FAIL: mktemp"; exit 1; }
trap 'chmod -R u+rwX "$TMP" 2>/dev/null; rm -rf "$TMP"' EXIT
export HOME="$TMP/home" CLAUDE_CONFIG_DIR="$TMP/claude" CODEX_HOME="$TMP/codex" AIB_REGISTRY="$TMP/barracks.json"
export AIB_USAGE_DIR="$TMP/usage" AIB_DEFAULTS="$TMP/home/defaults.json" AIB_ARCHIVE_NO_WORKER=1 AIB_NO_PROMPT=1 AIB_REGISTER_FORCE=1 TZ=Asia/Seoul
unset AIB_USAGE
mkdir -p "$HOME" "$CLAUDE_CONFIG_DIR/projects/p" "$CODEX_HOME/sessions/2026/12/10"
"$AIB" init "$TMP/b" </dev/null >/dev/null 2>&1 || fail "init"
"$AIB" init "$TMP/b/inner" </dev/null >/dev/null 2>&1 || fail "init inner"
P="$CLAUDE_CONFIG_DIR/projects/p"
usage() { (cd "${B:-$TMP/b}" && "$AIB" usage --days 9999 --json "$@"); }
mode() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }

# claude <id> <time> <input> <write> <read> <output> [ttl: 1h|5m|none] [cwd] [model]
claude() {
    jq -nc --arg id "$1" --arg t "2026-12-${2}Z" --argjson i "$3" --argjson w "$4" --argjson r "$5" --argjson o "$6" \
        --arg ttl "${7:-1h}" --arg cwd "${8:-$TMP/b}" --arg m "${9:-claude-opus-5-6}" --argjson side "${SIDE:-false}" '
        {type:"assistant", timestamp:$t, cwd:$cwd, isSidechain:$side, requestId:("r"+$id), message:{id:$id, model:$m,
         content:[{type:"text",text:"SECRET-ANSWER"}],
         usage:({input_tokens:$i, cache_creation_input_tokens:$w, cache_read_input_tokens:$r, output_tokens:$o}
           + (if $ttl == "none" then {} else {cache_creation:{ephemeral_1h_input_tokens:(if $ttl=="1h" then $w else 0 end),
              ephemeral_5m_input_tokens:(if $ttl=="5m" then $w else 0 end)}} end))}}'
}
user() { jq -nc --arg cwd "$TMP/b" '{type:"user", cwd:$cwd, message:{content:"SECRET-PROMPT \"assistant\""}}'; }

# --- 1. Main conversation and subagent, with the reasons for writing the cache again ----------
A=11111111-1111-4111-8111-111111111111
mkdir -p "$P/$A/subagents/workflows/w1"
{ user
  claude m1 09T16:30:00 10 20000 0 100; claude m1 09T16:30:00 10 20000 0 100     # one message, two lines
  claude m2 09T16:32:00 5 1000 20000 50
  claude syn 09T16:33:00 0 0 0 0 1h "$TMP/b" '<synthetic>'
  claude m3 09T18:32:00 5 22000 0 10                                             # two hours later
  echo '{"type":"system","subtype":"compact_boundary"}'
  claude m4 09T18:33:00 5 5000 3000 10
  echo '{"type":"assistant","message":{"id":"cut'
} > "$P/$A.jsonl"
{ SIDE=true claude s1 09T16:31:00 3 8000 0 5 5m; SIDE=true claude s2 09T16:41:00 3 8500 0 7 5m; } > "$P/$A/subagents/workflows/w1/agent-x.jsonl"
J="$(usage)" || fail "aib usage --json"
jq -e '.schema == 1 and (.rows | length) == 2' <<<"$J" >/dev/null || fail "rows: $J"
jq -e '.rows[] | select(.who == "main") | .client == "claude" and .model == "claude-opus-5-6" and .requests == 4 and .input == 25
       and .write_1h == 48000 and .write_5m == 0 and .write_unknown == 0 and .read == 23000 and .output == 170 and .no_usage == 0' <<<"$J" >/dev/null || fail "main totals: $J"
jq -e '.rows[] | select(.who == "main") | .start_n == 1 and .start_tokens == 20010 and .start_fresh == 20010 and .idle_n == 1 and .idle_tokens == 21005
       and .gap_60m_n == 1 and .gap_60m_tokens == 21005 and .gap_5m_n == 0 and .compact_n == 1 and .compact_tokens == 5005
       and .warm_n == 1 and .warm_tokens == 20010 and .warm_read == 20000' <<<"$J" >/dev/null || fail "main reasons: $J"
jq -e '.rows[] | select(.who == "sub") | .requests == 2 and .write_5m == 16500 and .output == 12 and .gap_5m_n == 1 and .idle_n == 1 and .idle_tokens == 8003' <<<"$J" >/dev/null || fail "a five-minute cache is cold after ten minutes: $J"
pass "main and subagent totals, each message once, and why the cache was written again"

# --- 2. Local days -----------------------------------------------------------------------------
jq -e '[.by_day[].day] | unique == ["2026-12-10"]' <<<"$J" >/dev/null || fail "local day: $J"
(cd "$TMP/b" && "$AIB" usage --days 1 --json) | jq -e --arg d "$(date +%Y-%m-%d)" '.period.since == $d and .period.days == 1' >/dev/null || fail "--days 1 is today"
pass "days are local days"

# --- 3. Private, numbers only ------------------------------------------------------------------
grep -rq 'SECRET' "$AIB_USAGE_DIR" && fail "text of the conversation was kept"
REC="$(find "$AIB_USAGE_DIR" -name "$A.json")"
[ "$(mode "$REC")" = 600 ] && [ "$(mode "$AIB_USAGE_DIR")" = 700 ] || fail "modes"
[ -z "$(find "$AIB_USAGE_DIR" -name '*.tmp*')" ] || fail "temporary files left"
pass "records are private and hold no text"

# --- 4. Unchanged is not read again, grown is, deleted stays, unreadable keeps the old numbers --
touch -t 202001010000 "$REC"; usage >/dev/null; [ "$REC" -ot "$P/$A.jsonl" ] || fail "an unchanged transcript was read again"
claude m5 09T18:34:00 1 100 8000 1 >> "$P/$A.jsonl"
usage | jq -e '.rows[] | select(.who == "main") | .requests == 5' >/dev/null || fail "a grown transcript was not read again"
if [ "$(id -u)" != 0 ]; then
    claude m6 09T18:35:00 1 100 8100 1 >> "$P/$A.jsonl"; chmod 000 "$P/$A.jsonl"
    usage | jq -e '.unread.claude == 1 and (.rows[] | select(.who == "main") | .requests == 5)' >/dev/null || fail "an unreadable transcript: $(usage)"
fi
rm -rf "${P:?}/$A.jsonl" "${P:?}/$A"
usage | jq -e '.unread.claude == 0 and (.rows[] | select(.who == "main") | .requests == 5) and (.rows[] | select(.who == "sub") | .requests == 2)' >/dev/null || fail "numbers went with the transcript"
pass "numbers stay after the transcript is gone, and only what changed is read"

# --- 5. The cache does not work; a working one says nothing ------------------------------------
cache() { usage | jq -c --arg m "$1" '[(.cache[] | select(.model == $m) | .state), (.notices[] | select(.model == $m) | .id)]'; }
for n in $(seq 10 24); do claude "off$n" "10T01:$n:00" $((n * 3000)) 0 0 10 none "$TMP/b" claude-sonnet-5-6; done > "$P/22222222-1111-4111-8111-111111111111.jsonl"
[ "$(cache claude-sonnet-5-6)" = '["off","cache_off"]' ] || fail "cache off: $(cache claude-sonnet-5-6)"
for n in $(seq 10 24); do claude "ok$n" "10T02:$n:00" 5 1000 $((n * 1000)) 10 5m "$TMP/b" claude-haiku-5-5; done > "$P/33333333-1111-4111-8111-111111111111.jsonl"
[ "$(cache claude-haiku-5-5)" = '["ok"]' ] || fail "cache ok: $(cache claude-haiku-5-5)"
for n in $(seq 10 24); do claude "half$n" "10T03:$n:00" 20000 1000 20000 10 5m "$TMP/b" claude-fable-5-2; done > "$P/44444444-1111-4111-8111-111111111111.jsonl"
[ "$(cache claude-fable-5-2)" = '["partial","cache_partial"]' ] || fail "cache partial: $(cache claude-fable-5-2)"
for n in 10 11 12; do claude "few$n" "10T04:$n:00" 30000 0 0 10 none "$TMP/b" claude-few; done > "$P/55555555-1111-4111-8111-111111111111.jsonl"
[ "$(cache claude-few)" = '["unknown"]' ] || fail "three requests are not enough to tell: $(cache claude-few)"
# shorter than the smallest prefix a cache takes: nothing to judge
for n in $(seq 10 34); do claude "small$n" "10T04:$n:00" 900 0 0 10 none "$TMP/b" claude-small; done > "$P/55555555-2222-4111-8111-111111111111.jsonl"
[ "$(cache claude-small)" = '["unknown"]' ] || fail "short requests: $(cache claude-small)"
pass "a cache that does not work is named; a working or unproven one is not"

# --- 6. What the transcript does not say is not a zero ------------------------------------------
{ for n in 10 11 12 13 14 15; do claude "none$n" "10T05:$n:00" 0 0 0 0 none "$TMP/b" gateway-model | jq -c 'del(.message.usage)'; done
  claude ttl 10T05:20:00 5 9000 0 10 none "$TMP/b" gateway-model; } > "$P/66666666-1111-4111-8111-111111111111.jsonl"
J="$(usage)"
jq -e '.rows[] | select(.model == "gateway-model") | .requests == 7 and .no_usage == 6 and .write_unknown == 9000 and .write_5m == 0 and .write_1h == 0' <<<"$J" >/dev/null || fail "missing usage: $J"
jq -e '[.notices[] | select(.model == "gateway-model") | .id] | sort == ["ttl_unknown","usage_missing"]' <<<"$J" >/dev/null || fail "missing usage notice: $(jq -c .notices <<<"$J")"
pass "requests without usage and writes of unknown lifetime are said to be so"

# --- 6b. Records that are not as expected ---------------------------------------------------------
row() { usage | jq -c --arg m "$1" "[.rows[] | select(.model == \$m)] | $2"; }
{ claude odd1 10T07:00:00 5000 0 0 1 none "$TMP/b" odd; claude odd2 10T07:01:00 5000 0 0 1 none "$TMP/b" odd | jq -c '.message.usage.cache_creation = 0'
  claude odd3 10T07:02:00 5000 0 0 1 none "$TMP/b" odd | jq -c '.message.usage.cache_creation = "x" | .cwd = 5'; echo '["assistant"]'; echo '{"type":"assistant","message":"x"}'
  claude odd4 10T07:03:00 5000 0 0 1 none "$TMP/b" odd; } > "$P/66666666-2222-4111-8111-111111111111.jsonl"
[ "$(row odd '.[0] | [.requests, .input]')" = '[4,20000]' ] || fail "one odd record lost the others: $(row odd .)"
# a gateway may give the usage only with a later line of the message, or no message id
{ claude late1 10T07:10:00 0 0 0 0 none "$TMP/b" late; claude late1 10T07:10:01 7000 100 0 9 none "$TMP/b" late
  claude x 10T07:11:00 7000 0 0 1 none "$TMP/b" late | jq -c 'del(.message.id) | .requestId = "q1"'; claude x 10T07:11:00 7000 0 0 1 none "$TMP/b" late | jq -c 'del(.message.id) | .requestId = "q1"'
  claude x 10T07:12:00 7000 0 0 1 none "$TMP/b" late | jq -c 'del(.message.id, .requestId)'; claude x 10T07:13:00 7000 0 0 1 none "$TMP/b" late | jq -c 'del(.message.id, .requestId)'; } > "$P/66666666-3333-4111-8111-111111111111.jsonl"
[ "$(row late '.[0] | [.requests, .input, .write_unknown, .output, .no_usage]')" = '[4,28000,100,12,0]' ] || fail "usage in a later line: $(row late .)"
{ claude sw1 10T07:20:00 5 45000 0 1 1h "$TMP/b" big; claude sw2 10T07:21:00 5 20000 0 1 1h "$TMP/b" little; claude sw3 10T07:20:30 5 100 20000 1 1h "$TMP/b" little; } > "$P/66666666-4444-4111-8111-111111111111.jsonl"
[ "$(row little '.[0] | [.switch_n, .compact_n, .warm_n]')" = '[1,0,0]' ] || fail "another model with a smaller context, and a clock that went back: $(row little .)"
claude st1 10T07:30:00 5 500 24500 1 1h "$TMP/b" shared > "$P/66666666-5555-4111-8111-111111111111.jsonl"
[ "$(row shared '.[0] | [.start_tokens, .start_fresh]')" = '[25005,505]' ] || fail "a start that found its prefix in the cache: $(row shared .)"
{ claude un1 10T07:40:00 6000 0 0 1 none "$TMP/b" undated | jq -c 'del(.timestamp)'; claude un2 10T07:40:00 6000 0 0 1 none "$TMP/b" undated | jq -c '.timestamp = "2199-01-01T00:00:00Z"'; } > "$P/66666666-6666-4111-8111-111111111111.jsonl"
usage | jq -e '.undated == 2 and ([.rows[] | select(.model == "undated")] == []) and ([.notices[].id] | index("undated")) != null' >/dev/null || fail "requests without a usable date: $(usage | jq -c '[.undated, .notices]')"
{ claude half 10T07:50:00 7000 0 0 0 none "$TMP/b" half; claude half 10T07:50:01 0 0 0 9 none "$TMP/b" half; } > "$P/66666666-7777-4111-8111-111111111111.jsonl"
[ "$(row half '.[0] | [.requests, .input, .output, .no_usage]')" = '[1,7000,9,0]' ] || fail "input in one line, output in the next: $(row half .)"
{ claude tri 10T07:50:10 5 5000 0 0 none "$TMP/b" three; claude tri 10T07:50:11 0 0 0 9 none "$TMP/b" three; claude tri 10T07:50:12 5 5000 0 9 5m "$TMP/b" three; } > "$P/66666666-aaaa-4111-8111-111111111111.jsonl"
[ "$(row three '.[0] | [.requests, .write_5m, .write_unknown, .output]')" = '[1,5000,0,9]' ] || fail "the lifetime came with the last line: $(row three .)"
# the lifetime belongs to the model that wrote; a clock that was wrong once does not count for the rest
{ claude tt1 10T07:51:00 5 5000 0 1 5m "$TMP/b" writer; claude tt2 10T07:52:00 6000 0 0 1 none "$TMP/b" 'plain[1m]'; claude tt3 10T08:02:00 6000 0 0 1 none "$TMP/b" 'plain[1m]'; } > "$P/66666666-8888-4111-8111-111111111111.jsonl"
[ "$(row 'plain[1m]' '.[0] | [.switch_n, .gap_5m_n, .idle_n]')" = '[1,1,0]' ] || fail "lifetime of another model: $(row 'plain[1m]' .)"
{ claude ck1 10T07:53:00 5 5000 0 1 1h "$TMP/b" clock | jq -c '.timestamp = "2199-01-01T00:00:00Z"'; claude ck2 10T07:54:00 5 100 5000 1 1h "$TMP/b" clock; claude ck3 10T07:55:00 5 100 5100 1 1h "$TMP/b" clock; } > "$P/66666666-9999-4111-8111-111111111111.jsonl"
[ "$(row clock '.[0].warm_n')" = 1 ] || fail "one wrong time stopped the rest: $(row clock .)"
pass "odd records do not cost the others, and nothing is put into a wrong period"

# --- 6c. Files that are not as expected -------------------------------------------------------------
claude bs 10T08:00:00 50 0 0 1 none "$TMP/b" backslash > "$P/back\\slash.jsonl"
usage >/dev/null; [ "$(usage | jq .unread.claude)" = 0 ] && [ "$(row backslash '.[0].requests')" = 1 ] || fail "a name with a backslash is never done: $(usage | jq -c .unread)"
W="$P/99999999-1111-4111-8111-111111111111.jsonl"; at() { perl -MTime::HiRes=utime -e 'utime $ARGV[0], $ARGV[0], $ARGV[1]' "$1" "$W"; }
claude same 10T08:01:00 10 0 0 1 none "$TMP/b" same > "$W"; at 1765000000.25; usage >/dev/null
claude same 10T08:01:00 99 0 0 1 none "$TMP/b" same > "$W"; at 1765000000.75
[ "$(row same '.[0].input')" = 99 ] || fail "a change within the same second was missed"
if [ "$(id -u)" != 0 ]; then
    mkdir "$CLAUDE_CONFIG_DIR/projects/closed"; chmod 000 "$CLAUDE_CONFIG_DIR/projects/closed"
    [ "$(usage | jq .unread.claude)" = 1 ] || fail "a folder that cannot be opened looked empty"
    rmdir "$CLAUDE_CONFIG_DIR/projects/closed"
fi
[ "$(cd "$TMP/b" && "$AIB" usage --days 300 --json | jq -r .period.since)" = "$(perl -MPOSIX -e '@t = localtime; print strftime("%Y-%m-%d", 0, 0, 12, $t[3] - 299, $t[4], $t[5])')" ] || fail "--days counts calendar days"
pass "file names, changes within a second and closed folders"

# --- 7. Which barrack ---------------------------------------------------------------------------
claude in1 11T01:00:00 1 10 0 1 1h "$TMP/b/inner/src" > "$P/77777777-1111-4111-8111-111111111111.jsonl"
claude out1 11T01:00:00 1 10 0 1 1h "$TMP/b-other" > "$P/88888888-1111-4111-8111-111111111111.jsonl"
usage | jq -e '[.by_day[].day] | index("2026-12-11") == null' >/dev/null || fail "another barrack or folder counted here"
B="$TMP/b/inner" usage | jq -e '.barrack.path == $p and ([.rows[].requests] | add) == 1' --arg p "$TMP/b/inner" >/dev/null || fail "inner barrack"
all="$(B="$TMP" usage --all)" || fail "--all works outside a barrack"
jq -e --arg b "$TMP/b" --arg i "$TMP/b/inner" '.barrack == null and ([.barracks[].path] | unique | sort) == ([null, $b, $i] | sort)
    and ([.barracks[] | select(.path == null) | .requests] | add) == 1' <<<"$all" >/dev/null || fail "--all: $(jq -c .barracks <<<"$all")"
( cd "$TMP" && "$AIB" usage --json >/dev/null 2>&1 ) && fail "outside a barrack"
mkdir "$TMP/real"; ln -s "$TMP/real" "$TMP/link"; (cd "$TMP/link" && "$AIB" init . </dev/null >/dev/null 2>&1)
jq --arg l "$TMP/link" --arg r "$TMP/real" 'map(if .path == $r then .path = $l else . end)' "$AIB_REGISTRY" > "$TMP/reg" && mv "$TMP/reg" "$AIB_REGISTRY"
{ claude ln1 11T02:00:00 1 10 0 1 1h "$TMP/real"; } > "$P/77777777-2222-4111-8111-111111111111.jsonl"; claude ln2 11T02:00:00 1 10 0 1 1h "$TMP/link" > "$P/77777777-3333-4111-8111-111111111111.jsonl"
for d in link real; do [ "$(B="$TMP/$d" usage | jq '[.rows[].requests] | add')" = 2 ] || fail "a barrack registered through a link, from $d"; done
cp "$AIB_REGISTRY" "$TMP/reg1"; jq --arg r "$TMP/real" '. + [(.[0] | .name = "twice" | .path = $r)]' "$TMP/reg1" > "$AIB_REGISTRY"
for d in link real; do [ "$(B="$TMP/$d" usage | jq '[.rows[].requests] | add')" = 2 ] || fail "a barrack registered by its link and its real path, from $d"; done
cp "$TMP/reg1" "$AIB_REGISTRY"
pass "the nearest barrack counts a folder; --all shows each one and the rest"

# --- 8. Codex: per call, repeats once, cached input apart, compressed files said when unread -----
codex() { # <file> <source json>
    jq -nc --arg cwd "$TMP/b" --argjson s "$2" '{timestamp:"2026-12-10T01:00:00Z",type:"session_meta",payload:{cwd:$cwd,source:$s,base_instructions:"SECRET"}}'
    echo '{"timestamp":"2026-12-10T01:00:00Z","type":"turn_context","payload":{"model":"gpt-6.3-astra"}}'
    local tc='{"timestamp":"2026-12-10T01:0%s:00Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":%s},"last_token_usage":{"input_tokens":%s,"cached_input_tokens":%s,"output_tokens":%s}}}}\n'
    printf "$tc" 1 1010 1000 0 10; printf "$tc" 1 1010 1000 0 10; printf "$tc" 2 3030 2000 900 20
    echo '{"timestamp":"2026-12-10T01:03:00Z","type":"event_msg","payload":{"type":"token_count","info":null}}'
}
D="$CODEX_HOME/sessions/2026/12/10"
codex x '"cli"' > "$D/rollout-a.jsonl"; codex x '{"subagent":{"other":"review"}}' > "$D/rollout-b.jsonl"
usage | jq -e '[.rows[] | select(.client == "codex")] | length == 2 and all(.[]; .model == "gpt-6.3-astra" and .requests == 2 and .input == 2100 and .read == 900 and .output == 30) and ([.[].who] | sort) == ["main","sub"]' >/dev/null || fail "codex: $(usage | jq -c '[.rows[]|select(.client=="codex")]')"
grep -rq SECRET "$AIB_USAGE_DIR" && fail "codex text kept"
codex x '"cli"' > "$TMP/c.jsonl"
mkdir "$TMP/nozstd"; printf '#!/bin/sh\nexit 1\n' > "$TMP/nozstd/zstd"; chmod +x "$TMP/nozstd/zstd"
printf 'not zstd' > "$D/rollout-c.jsonl.zst"
PATH="$TMP/nozstd:$PATH" usage | jq -e '.unread.codex == 1 and ([.notices[].id] | index("unread")) != null' >/dev/null || fail "an unread compressed file was not said"
if command -v zstd >/dev/null 2>&1; then
    zstd -qf "$TMP/c.jsonl" -o "$D/rollout-c.jsonl.zst"
    usage | jq -e '.unread.codex == 0 and ([.rows[] | select(.client == "codex" and .who == "main") | .requests] | add) == 4' >/dev/null || fail "compressed codex"
fi
rm -f "$D/rollout-c.jsonl.zst"
# Codex compresses old files: the numbers read before stay, once
cx() { jq -c '[.rows[] | select(.client == "codex")]'; }
was="$(usage | cx)"; printf 'not zstd' > "$D/rollout-a.jsonl.zst"; rm "$D/rollout-a.jsonl"
now="$(PATH="$TMP/nozstd:$PATH" usage)"; [ "$(cx <<<"$now")" = "$was" ] && [ "$(jq .unread.codex <<<"$now")" = 1 ] || fail "numbers lost when codex compressed the file"
pass "Codex calls, its subagents, and what could not be read"

# --- 9. Once a day at session start, without a word to the agent --------------------------------
hook() { (cd "$TMP/b" && AIB_USAGE_SYNC=1 "${BIN:-$AIB}" hook start claude </dev/null 2>/dev/null); }
shape() { sed -E 's/claude-[0-9]{8}-[0-9]{6}-[0-9a-f]+/ID/g'; }
kept() { find "$AIB_USAGE_DIR" -name '*.json' 2>/dev/null | grep -c .; }
# both starts from the same barrack: an earlier session, closed or not by then, would tell them apart
cp -Rp "$TMP/b" "$TMP/b0"; again() { rm -rf "$TMP/b" && cp -Rp "$TMP/b0" "$TMP/b"; }
rm -rf "$AIB_USAGE_DIR"
off="$(AIB_USAGE=off hook)" && [ -n "$off" ] || fail "hook with AIB_USAGE=off"
[ ! -e "$AIB_USAGE_DIR" ] || fail "AIB_USAGE=off still collected"
again; on="$(hook)" || fail "hook"; [ "$(kept)" -gt 0 ] || fail "session start did not collect"
[ "$(shape <<<"$on")" = "$(shape <<<"$off")" ] || fail "the agent reads something else: $(diff <(shape <<<"$off") <(shape <<<"$on"))"
find "$AIB_USAGE_DIR" -name '*.json' -delete; hook >/dev/null || fail "second hook of the day"
[ "$(kept)" = 0 ] || fail "collected twice on one day"
# a day is a day, not a number of hours
date -v-1d +%F > "$AIB_USAGE_DIR/.last" 2>/dev/null || date -d yesterday +%F > "$AIB_USAGE_DIR/.last"; hook >/dev/null; [ "$(kept)" -gt 0 ] || fail "not collected on the next day"
find "$AIB_USAGE_DIR" -name '*.json' -delete; touch -t 202001010000 "$AIB_USAGE_DIR/.last"; hook >/dev/null; [ "$(kept)" = 0 ] || fail "collected twice on one day (old mark)"
# a settings file that cannot be read may say off
rm -rf "$AIB_USAGE_DIR"; echo '{"usage":"off",' > "$TMP/broken.json"; AIB_DEFAULTS="$TMP/broken.json" hook >/dev/null || fail "start with a broken defaults.json"
ln -s "$TMP/nowhere" "$TMP/dangling.json"; AIB_DEFAULTS="$TMP/dangling.json" hook >/dev/null || fail "start with a dangling defaults.json"
[ ! -e "$AIB_USAGE_DIR" ] || fail "collected although defaults.json cannot be read"; mkdir -p "$AIB_USAGE_DIR"
mkfifo "$TMP/pipe.json"; AIB_DEFAULTS="$TMP/pipe.json" perl -e 'alarm 20; exec @ARGV' /bin/bash -c "cd '$TMP/b' && AIB_USAGE_SYNC=1 '$AIB' hook start claude </dev/null >/dev/null 2>&1" || fail "a pipe in place of defaults.json stops the start"
# the mark of the last run is a file of ours, or it is not touched and nothing waits for it
echo precious > "$TMP/victim"; touch -t 202001010000 "$TMP/victim"; rm -f "$AIB_USAGE_DIR/.last"; ln -s "$TMP/victim" "$AIB_USAGE_DIR/.last"
hook >/dev/null || fail "hook with a linked mark"; [ "$(cat "$TMP/victim")" = precious ] || fail "wrote through a link"
rm -f "$AIB_USAGE_DIR/.last"; mkfifo "$AIB_USAGE_DIR/.last"; perl -e 'alarm 20; exec @ARGV' /bin/bash -c "cd '$TMP/b' && AIB_USAGE_SYNC=1 '$AIB' hook start claude </dev/null >/dev/null 2>&1" || fail "a pipe in place of the mark stops the start"
# the start does not wait for the run behind it
rm -rf "$AIB_USAGE_DIR"; mkdir "$TMP/slow"; printf '#!/bin/sh\necho $$ > "%s"\nexec sleep 30\n' "$TMP/slow.pid" > "$TMP/slow/nice"; chmod +x "$TMP/slow/nice"
t=$SECONDS; o="$(cd "$TMP/b" && PATH="$TMP/slow:$PATH" "$AIB" hook start claude </dev/null 2>/dev/null)"; t=$((SECONDS - t))
for n in 1 2 3 4 5 6 7 8 9 10; do [ -s "$TMP/slow.pid" ] && break; sleep 0.2; done; [ -s "$TMP/slow.pid" ] || fail "the background run did not start"; kill "$(cat "$TMP/slow.pid")" 2>/dev/null
[ -n "$o" ] && [ "$t" -lt 20 ] || fail "session start waited ${t}s for the background run"
# an update that brought only some of the files: no run without the switch or the reader, no broken start
mkdir "$TMP/part"; cp -R "$(dirname "$AIB")/../bin" "$(dirname "$AIB")/../scripts" "$(dirname "$AIB")/../templates" "$TMP/part/"; rm -rf "$AIB_USAGE_DIR"
for f in usage-scan.sh usage-common.jq usage-claude.jq usage-codex.jq; do
    mv "$TMP/part/scripts/$f" "$TMP/away"; BIN="$TMP/part/bin/aib" hook >/dev/null || fail "start without $f"
    [ ! -e "$AIB_USAGE_DIR/.last" ] || fail "a run that could not happen was marked as done (no $f)"; mv "$TMP/away" "$TMP/part/scripts/$f"
done
sed '/usage: (if .usage/d' "$TMP/part/scripts/barrack-setup.sh" > "$TMP/setup"; cp "$TMP/setup" "$TMP/part/scripts/barrack-setup.sh"
BIN="$TMP/part/bin/aib" hook >/dev/null || fail "start with an older barrack-setup.sh"; [ "$(kept)" = 0 ] || fail "collected although the switch cannot be read"
rm "$TMP/part/scripts/usage.sh"; BIN="$TMP/part/bin/aib" hook >/dev/null || fail "start without usage.sh"
rm -rf "$AIB_USAGE_DIR"
o="$(cd "$TMP/b" && echo '{"hook_event_name":"SessionStart","session_id":"n1"}' | AIB_USAGE_SYNC=1 "$AIB" hook native codex 2>/dev/null)"
[ -n "$(find "$AIB_USAGE_DIR" -name '*.json' 2>/dev/null)" ] || fail "a Codex start did not collect"
jq -e '.hookSpecificOutput.additionalContext | test("usage"; "i") | not' <<<"$o" >/dev/null || fail "the Codex hook's answer: $o"
[ "$("$AIB" defaults get usage)" = on ] || fail "on by default"
"$AIB" defaults set usage maybe >/dev/null 2>&1 && fail "usage=maybe"
"$AIB" defaults set usage off >/dev/null 2>&1 || fail "defaults set usage off"
rm -rf "$AIB_USAGE_DIR"; hook >/dev/null; [ ! -e "$AIB_USAGE_DIR" ] || fail "defaults usage off"
usage >/dev/null && [ -n "$(find "$AIB_USAGE_DIR" -name '*.json')" ] || fail "asking for it still collects when the daily run is off"
"$AIB" defaults set usage on >/dev/null 2>&1
pass "collected once a day in the background, switchable, never in the agent's context"

# --- 10. Text and options -----------------------------------------------------------------------
txt="$(cd "$TMP/b" && "$AIB" usage --days 9999 2>/dev/null)" || fail "text"
grep -q '캐시가 작동하지 않습니다' <<<"$txt" && grep -q '대부분이 새 입력' <<<"$txt" && grep -q '기록이 있는 최근 14일' <<<"$txt" && grep -q 'claude-sonnet-5-6' <<<"$txt" && grep -q '하위' <<<"$txt" && [ "$(grep -o '\[문제\]\|\[주의\]\|\[참고\]' <<<"$txt" | LC_ALL=C uniq | tr -d '\n')" = '[문제][주의][참고]' ] && ! grep -q "$(printf '\033')" <<<"$txt" || fail "text: $txt"
sed -n 1,3p <<<"$txt" | grep -q '캐시' || fail "the state of the cache comes first: $txt"
grep -q 'inner' <<<"$(cd "$TMP/b" && "$AIB" usage --all --days 9999 2>/dev/null)" || fail "--all text"
AIB_USAGE_DIR="$TMP/empty" CLAUDE_CONFIG_DIR="$TMP/nc" CODEX_HOME="$TMP/nx" usage | jq -e '.rows == [] and .notices == []' >/dev/null || fail "no transcripts at all"
(cd "$TMP/b" && AIB_USAGE_DIR="$TMP/empty" CLAUDE_CONFIG_DIR="$TMP/nc" CODEX_HOME="$TMP/nx" "$AIB" usage 2>/dev/null > "$TMP/none.txt"); grep -q '기록이 없습니다' "$TMP/none.txt" || fail "empty text"
# Codex has no cache_control and no such setting: its notice must not send people there
{ jq -nc --arg cwd "$TMP/b" '{type:"session_meta",payload:{cwd:$cwd,source:"cli"}}'; echo '{"type":"turn_context","payload":{"model":"gpt-cold"}}'
  for n in $(seq 10 24); do printf '{"timestamp":"2026-12-10T06:%s:00Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":%s},"last_token_usage":{"input_tokens":%s,"cached_input_tokens":0,"output_tokens":1}}}}\n' "$n" "$n" "${n}000"; done; } > "$D/rollout-d.jsonl"
cold="$(cd "$TMP/b" && "$AIB" usage --days 9999 2>/dev/null | grep '^  \[.*gpt-cold')"
grep -q '작동하지 않습니다' <<<"$cold" && ! grep -q 'cache_control\|DISABLE_PROMPT' <<<"$cold" || fail "codex notice: $cold"
usage --bogus >/dev/null 2>&1 && fail "unknown option"
(cd "$TMP/b" && "$AIB" usage --days x >/dev/null 2>&1) && fail "--days x"
grep -q 'Usage: aib usage' <<<"$("$AIB" usage --help)" || fail "--help"
grep -q '  usage ' <<<"$("$AIB" --help)" || fail "not in aib --help"
pass "text for people, options checked"
