# A Codex rollout (lines as text) -> one usage record. token_count repeats the running total when
# nothing was called; input_tokens includes the cached part. Codex does not say how long its
# cache lives, so there is no idle_* here, only the pauses.
include "usage-common";
reduce (inputs | fromjson? | select(type == "object")) as $r ({cwd: null, model: "other", who: "main", total: null, st: {}, rows: {}};
    if $r.type == "session_meta" then
        .cwd = (.cwd // $r.payload.cwd)
        | (if ($r.payload.source | type) == "object" and ($r.payload.source | has("subagent")) then .who = "sub" else . end)
    elif $r.type == "turn_context" then .model = ($r.payload.model | ident)
    elif $r.type == "event_msg" and $r.payload.type? == "token_count" and ($r.payload.info | type) == "object"
         and $r.payload.info.total_token_usage.total_tokens? != .total then
        .total = $r.payload.info.total_token_usage.total_tokens
        | ($r.payload.info.last_token_usage | if type == "object" then . else {} end) as $u
        | ($u.input_tokens | num) as $all | ($u.cached_input_tokens | num) as $read | ($r.timestamp | epoch) as $t
        | ($u.cache_write_input_tokens | num) as $w | ([$all - $read - $w, 0] | max) as $in
        | "\($t | day)\t\(.who)\t\(.model)" as $k
        | if $all == 0 then bump($k; {requests: 1, no_usage: 1, output: ($u.output_tokens | num)})
          else
            bump($k; {requests: 1, input: $in, write_unknown: $w, read: $read, output: ($u.output_tokens | num), over_200k: ([$read - 200000, 0] | max)})
            | .model as $model | track("main"; $k; {ctx: $all, fresh: ($all - $read), read: $read, t: $t, model: $model, ttl: null, compact: false})
          end
    else . end)
| record("codex")
