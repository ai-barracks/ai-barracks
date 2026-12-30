# A Claude Code transcript (lines as text) -> one usage record. A message is written once per
# content block, so it counts once by message id and request id. Behind a gateway the usage may
# come only with a later line: the fullest input is taken, and the largest output.
include "usage-common";
def usage: (.message.usage | obj) as $u | ($u.cache_creation | obj) as $c
    | {in: ($u.input_tokens | num), read: ($u.cache_read_input_tokens | num), w: ($u.cache_creation_input_tokens | num),
       w5: ($c.ephemeral_5m_input_tokens | num), w1: ($c.ephemeral_1h_input_tokens | num), out: ($u.output_tokens | num)};
def full: [.in + .w + .read, .out];

reduce (inputs | fromjson? | select(type == "object")) as $r ({cwd: null, n: 0, msg: {}, compact: {}};
    ($r.isSidechain == true or $place == "sub") as $side
    | (($r.agentId | text) // (if $side then "sub" else "main" end)) as $agent
    | if $r.type == "system" and $r.subtype == "compact_boundary" then .compact[$agent] = true
      elif $r.type == "assistant" and ($r.message | type) == "object" and $r.message.model != "<synthetic>" then
        .cwd = (.cwd // ($r.cwd | text))
        | (if $r.message.id != null then "\($r.message.id)|\($r.requestId)"
           elif $r.requestId != null then "|\($r.requestId)" else ($r.uuid // .n | tostring) end) as $id
        | ($r | usage) as $u
        | if .msg[$id] == null then
            .n += 1
            | .msg[$id] = {n: .n, agent: $agent, who: (if $side then "sub" else "main" end), model: ($r.message.model | ident),
                           t: ($r.timestamp | epoch), compact: (.compact[$agent] // false), u: $u, out: $u.out}
            | .compact[$agent] = false
          else .msg[$id].out = ([$u.out, .msg[$id].out] | max)
            | if ($u | full) > (.msg[$id].u | full) then .msg[$id].u = $u else . end end
      else . end)
| reduce (.msg | to_entries | map(.value) | sort_by(.n)[]) as $m ({cwd, st: {}, compact: {}, rows: {}};
    ($m.u + {out: $m.out}) as $u | ($u.in + $u.w + $u.read) as $ctx | "\($m.t | day)\t\($m.who)\t\($m.model)" as $k
    | .compact[$m.agent] = (.compact[$m.agent] or $m.compact)
    | if $ctx == 0 then bump($k; {requests: 1, no_usage: 1, output: $u.out})
      else
        bump($k; {requests: 1, input: $u.in, write_5m: $u.w5, write_1h: $u.w1, write_unknown: ([$u.w - $u.w5 - $u.w1, 0] | max),
                  read: $u.read, output: $u.out, over_200k: ([$u.read - 200000, 0] | max)})
        | .compact[$m.agent] as $compact
        | track($m.agent; $k; {ctx: $ctx, fresh: ($u.in + $u.w), read: $u.read, t: $m.t, model: $m.model, compact: $compact,
                               ttl: (if $u.w1 > 0 then 3600 elif $u.w5 > 0 then 300 else null end)})
        | .compact[$m.agent] = false
      end)
| record("claude")
