# A Codex rollout (lines as text) -> one usage record. token_count repeats the running total when
# nothing was called; input_tokens includes the cached part. Codex does not say how long its
# cache lives, so there is no idle_* here, only the pauses.
include "usage-common";
reduce (inputs | fromjson? | select(type == "object")) as $r ({cwd: null, model: "other", who: "main", total: null, st: {}, rows: {}};
    ($r.payload | obj) as $p | ($p.info | obj) as $info | ($info.total_token_usage | obj | .total_tokens) as $total
    | if $r.type == "session_meta" then
        .cwd = (.cwd // ($p.cwd | text))
        | (if ($p.source | obj | has("subagent")) then .who = "sub" else . end)
      elif $r.type == "turn_context" then .model = ($p.model | ident)
      elif $r.type == "event_msg" and $p.type == "token_count" and $total != null and $total != .total then
        .total = $total
        | ($info.last_token_usage | obj) as $u
        | ($u.input_tokens | num) as $all | ($u.cached_input_tokens | num) as $read | ($r.timestamp | epoch) as $t
        | ($u.cache_write_input_tokens | num) as $w | ([$all - $read - $w, 0] | max) as $in
        | .model as $model | "\($t | day)\t\(.who)\t\($model)" as $k
        | if $all == 0 then bump($k; {requests: 1, no_usage: 1, output: ($u.output_tokens | num)})
          else
            bump($k; {requests: 1, input: $in, write_unknown: $w, read: $read, output: ($u.output_tokens | num), over_200k: ([$read - 200000, 0] | max)})
            | track("main"; $k; {ctx: $all, fresh: ($all - $read), read: $read, t: $t, model: $model, ttl: null, compact: false})
          end
      else . end)
| record("codex")
