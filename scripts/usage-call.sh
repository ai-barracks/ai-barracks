#!/usr/bin/env bash
# A model call that leaves no transcript (aib verify, aib council) -> one usage record.
#   usage-call.sh <claude|codex> <verify|council> <model asked for, or ""> <raw output> [timeout]
# Numbers and names only. Says nothing, and never the reason that its caller fails.
set -uo pipefail
umask 077
[ $# -ge 4 ] && command -v jq >/dev/null 2>&1 || exit 0
client="$1" kind="$2" model="$3" raw="$4" ended="${5:-}" dir="${AIB_USAGE_DIR:-$HOME/.aib/usage}" set="${AIB_DEFAULTS:-$HOME/.aib/defaults.json}"
case "${AIB_USAGE:-}" in
    off|0|false) exit 0 ;;
    on|1|true) ;;
    *) if [ -e "$set" ] || [ -L "$set" ]; then [ -f "$set" ] && jq -e 'type == "object" and .usage != "off"' "$set" >/dev/null 2>&1 || exit 0; fi ;;
esac
here="$(cd "$(dirname "$0")" && pwd)"
{ mkdir -p "$dir/$client/calls" && chmod 700 "$dir"; } 2>/dev/null || exit 0
tmp="$(mktemp "$dir/$client/calls/.call.XXXXXX" 2>/dev/null)" || exit 0
trap 'rm -f "$tmp"' EXIT
key="calls/$(date +%Y%m%d-%H%M%S)-$$-$RANDOM"
# A client that was stopped by the clock used something nobody told us; one that failed
# without usage (not signed in, unknown option) is not counted.
jq -nRc -L "$here" --arg client "$client" --arg kind "$kind" --arg asked "$model" --arg key "$key" --arg cwd "$PWD" --arg ended "$ended" '
    include "usage-common";
    [inputs | fromjson? | select(type == "object")] as $all
    | (if $client == "claude" then
         ([$all[] | select(.type == "result")] | last | obj) as $r | ($r.usage | obj) as $u | ($u.cache_creation | obj) as $c
         | {model: ($r.modelUsage | obj | to_entries   # a helper may be there too: the one that did the most
              | max_by(.value | obj | (.inputTokens | num) + (.outputTokens | num) + (.cacheReadInputTokens | num) + (.cacheCreationInputTokens | num)) | .key?), in: ($u.input_tokens | num), w: ($u.cache_creation_input_tokens | num), read: ($u.cache_read_input_tokens | num),
            w5: ($c.ephemeral_5m_input_tokens | num), w1: ($c.ephemeral_1h_input_tokens | num), out: ($u.output_tokens | num)}
       else
         [$all[] | select(.type == "turn.completed") | .usage | obj] as $u | def s(f): [$u[] | f | num] | add // 0;
         s(.input_tokens) as $i | s(.cached_input_tokens) as $r | s(.cache_write_input_tokens) as $w
         | {in: ([$i - $r - $w, 0] | max), w: $w, read: $r, w5: 0, w1: 0, out: s(.output_tokens)}
       end) as $x
    | (if $x.in + $x.w + $x.read + $x.out > 0 then
         {requests: 1, input: $x.in, write_5m: $x.w5, write_1h: $x.w1, write_unknown: ([$x.w - $x.w5 - $x.w1, 0] | max), read: $x.read, output: $x.out}
       elif $ended == "timeout" then {requests: 1, no_usage: 1} else empty end) as $n
    | {schema: 1, client: $client, key: $key, size: 0, mtime: "0", cwd: $cwd,
       rows: [{day: (now | day), who: $kind, model: (if $asked != "" and $asked != "runtime-default" then $asked else $x.model // "default" end | ident)} + $n]}' \
    "$raw" > "$tmp" 2>/dev/null || exit 0
[ -s "$tmp" ] && mv -f "$tmp" "$dir/$client/$key.json" 2>/dev/null
exit 0
