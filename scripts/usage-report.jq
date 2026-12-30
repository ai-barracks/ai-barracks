# Usage records (lines as text) -> what `aib usage --json` prints. A folder belongs to the
# nearest barrack above it. $scope: the path of one barrack, or null for all.
def zero: {requests: 0, input: 0, write_5m: 0, write_1h: 0, write_unknown: 0, read: 0, output: 0, no_usage: 0, over_200k: 0,
    start_n: 0, start_tokens: 0, compact_n: 0, compact_tokens: 0, switch_n: 0, switch_tokens: 0, idle_n: 0, idle_tokens: 0,
    gap_5m_n: 0, gap_5m_tokens: 0, gap_60m_n: 0, gap_60m_tokens: 0, warm_n: 0, warm_tokens: 0, warm_read: 0};
def sum: reduce .[] as $r (zero; reduce (zero | keys_unsorted[]) as $k (.; .[$k] += ($r[$k] // 0)));
def by(f): group_by(f) | map((.[0] | f) + sum);
def barrack_of: . as $cwd | [$barracks[] | .path as $p | select($cwd != null and ($cwd == $p or ($cwd | startswith($p + "/"))))] | max_by(.path | length);
def writes: .write_5m + .write_1h + .write_unknown;
def ttl: if .write_5m > 0 and .write_1h > 0 then "mixed" elif .write_1h > 0 then "1h" elif .write_5m > 0 then "5m" elif .write_unknown > 0 then "unknown" else null end;

[inputs | fromjson? | select(.schema == 1) | (.cwd | barrack_of) as $b
    | select($scope == null or $b.path == $scope)
    | .client as $c | .rows[] | select(.day >= $since) | . + {client: $c, name: $b.name, path: $b.path}] as $all
| ($all | by({client, who, model}) | sort_by(.client, .who, -(.input + writes + .read))) as $rows
# The cache is judged on requests that followed within 5 minutes: whatever its lifetime,
# nearly all of the conversation before must come from it.
| ($all | by({client, model}) | map(. as $r
    | ([$rows[] | select(.client == $r.client and .model == $r.model)] | ((map(select(.who == "main" and writes > 0)) | .[0]) // .[0])) as $m
    | (if .warm_tokens > 0 then .warm_read / .warm_tokens else null end) as $x
    | {client, model, samples: .warm_n, reread: (if $x == null then null else ($x * 1000 | round / 1000) end), ttl: ($m | ttl),
       state: (if $x == null or .warm_n < 10 then "unknown" elif $x < 0.1 then "off" elif $x < 0.8 then "partial" else "ok" end)})) as $cache
| {schema: 1, as_of: $as_of, period: {days: $days, since: $since}, barrack: $barrack,
   rows: $rows, by_day: ($all | by({day, client, who})),
   barracks: (if $scope == null then ($all | by({name, path, client, who})) else null end),
   cache: $cache, unread: $unread,
   notices: ((
     [$cache[] | select(.state == "off" or .state == "partial") | {id: "cache_\(.state)", level: (if .state == "off" then "problem" else "warn" end), client, model, samples, reread}]
     + [$all | by({client, model})[] | select(.no_usage >= 0.05 * .requests and .no_usage > 0) | {id: "usage_missing", level: "problem", client, model, requests, no_usage}]
     + [$all | by({client, model})[] | select(.client == "claude" and .write_unknown > 0.1 * writes) | {id: "ttl_unknown", level: "info", client, model, write_unknown}]
     + (if $unread.claude + $unread.codex > 0 then [{id: "unread", level: "info", claude: $unread.claude, codex: $unread.codex}] else [] end)) | sort_by({problem: 0, warn: 1, info: 2}[.level]))}
