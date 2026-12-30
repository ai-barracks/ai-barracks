# Shared by usage-claude.jq and usage-codex.jq: one transcript in, token sums per local day,
# main/sub and model out. Only numbers, model names and the folder leave this file.
# No `?` inside a reduce: where it swallows an error it yields nothing, and jq then drops
# everything counted so far. A field of another type is read as missing instead.
def obj: if type == "object" then . else {} end;
def text: if type == "string" then . else null end;
def num: if type == "number" and . >= 0 then . else 0 end;
def ident: if type == "string" and test("^[A-Za-z0-9._:/@\\[\\]-]{1,120}$") then . else "other" end;
def epoch: if type == "string" then (try (.[0:19] + "Z" | fromdateiso8601) catch null) else null end;
def day: if . == null then "unknown" else strflocaltime("%Y-%m-%d") end;
def bump($k; $add): .rows[$k] = reduce ($add | to_entries[]) as $e (.rows[$k] // {}; .[$e.key] = (.[$e.key] // 0) + $e.value);

# Why this request sent what it sent. $c: {ctx, fresh, read, t, model, ttl, compact}, where ctx
# is the whole input and fresh the part not read from the cache. Kept for every agent apart:
#   start, compact (or the context shrank by 20K), switch (another model has its own cache),
#   gap_5m / gap_60m: more than 5 / 60 minutes after the last answer, with the tokens at stake,
#   warm: within 5 minutes, so any lifetime still holds — warm_read / warm_tokens says whether
#         the cache works at all. Only from 4096 tokens: a shorter prefix may never be cached,
#   idle: the pause outlived the lifetime of this agent's last write (5m or 1h). Under 1024
#         tokens nothing was lost.
def track($agent; $k; $c):
    .st[$agent] as $p
    | (if $p == null then {start_n: 1, start_tokens: $c.ctx, start_fresh: $c.fresh}
       elif $c.compact then {compact_n: 1, compact_tokens: $c.fresh}
       elif $c.model != $p.model then {switch_n: 1, switch_tokens: $c.fresh}
       elif $c.ctx < $p.ctx - 20000 then {compact_n: 1, compact_tokens: $c.fresh}
       elif $c.t == null or $p.t == null or $c.t < $p.t then {}
       else ($c.t - $p.t) as $gap | ([$p.ctx, $c.ctx] | min) as $stake
         | ($c.fresh - ([$c.ctx - $p.ctx, 0] | max)) as $again
         | (if $gap > 3600 then {gap_60m_n: 1, gap_60m_tokens: $stake}
            elif $gap > 300 then {gap_5m_n: 1, gap_5m_tokens: $stake}
            elif $stake >= 4096 then {warm_n: 1, warm_tokens: $stake, warm_read: ([$c.read, $stake] | min)}
            else {} end)
           + (if $p.ttl != null and $gap > $p.ttl and $again >= 1024 then {idle_n: 1, idle_tokens: $again} else {} end)
       end) as $why
    | bump($k; $why)
    | .st[$agent] = {ctx: $c.ctx, t: $c.t, model: $c.model, ttl: ($c.ttl // (if $c.model == $p.model then $p.ttl else null end))};

def record($client): {schema: 1, client: $client, key: $key, size: $size, mtime: $mtime, cwd,
    rows: [.rows | to_entries[] | (.key | split("\t")) as $k | {day: $k[0], who: $k[1], model: $k[2]} + .value]};
