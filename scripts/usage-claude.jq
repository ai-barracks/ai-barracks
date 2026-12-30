# A Claude Code transcript (lines as text) -> one usage record. A message is written once per
# content block with the same usage, so it counts once by message id and request id.
include "usage-common";
reduce (inputs | fromjson? | select(type == "object")) as $r ({cwd: null, seen: {}, st: {}, compact: {}, rows: {}};
    ($r.isSidechain == true or $place == "sub") as $side
    | ($r.agentId // (if $side then "sub" else "main" end)) as $agent
    | if $r.type == "system" and $r.subtype == "compact_boundary" then .compact[$agent] = true
      elif $r.type == "assistant" and ($r.message | type) == "object" and $r.message.model != "<synthetic>" then
        .cwd = (.cwd // $r.cwd)
        | "\($r.message.id // $r.uuid)|\($r.requestId)" as $id
        | if .seen[$id] then . else
            .seen[$id] = true
            | ($r.message.usage | if type == "object" then . else {} end) as $u
            | ($u.input_tokens | num) as $in | ($u.cache_read_input_tokens | num) as $read
            | ($u.cache_creation_input_tokens | num) as $w
            | ($u.cache_creation.ephemeral_5m_input_tokens? | num) as $w5
            | ($u.cache_creation.ephemeral_1h_input_tokens? | num) as $w1
            | ($r.timestamp | epoch) as $t | ($r.message.model | ident) as $model
            | "\($t | day)\t\(if $side then "sub" else "main" end)\t\($model)" as $k
            | if $in + $w + $read == 0 then bump($k; {requests: 1, no_usage: 1, output: ($u.output_tokens | num)})
              else
                bump($k; {requests: 1, input: $in, write_5m: $w5, write_1h: $w1, write_unknown: ([$w - $w5 - $w1, 0] | max),
                          read: $read, output: ($u.output_tokens | num), over_200k: ([$read - 200000, 0] | max)})
                | track($agent; $k; {ctx: ($in + $w + $read), fresh: ($in + $w), read: $read, t: $t, model: $model,
                                     ttl: (if $w1 > 0 then 3600 elif $w5 > 0 then 300 else null end), compact: (.compact[$agent] // false)})
                | .compact[$agent] = false
              end
          end
      else . end)
| record("claude")
