#!/usr/bin/env bash
# aib handoff (aib 1.7.0): continue a session with a summary of it plus related
# evidence from the same barrack (wiki bullets, RULES bullets, other sessions'
# Decisions/Retries/Blockers), picked by scripts/handoff-rank.pl.
#
#   aib handoff <id> [--query TEXT] [--limit N] [--json]          preview (snapshot)
#   aib handoff <id> --write [--preview PID] [--pick ID]... [--no-pick] [--add PATH]... [--json]
#   aib handoff --prune                                           drop old previews/handoffs
#
# Exit: 0 ok, 1 usage/invalid input, 2 stale_preview, 3 ranker failure.
# Writes only under sessions/.handoff/ (self-ignoring). Sourced by bin/aib.

_HANDOFF_DIR="sessions/.handoff"
_HANDOFF_BUDGET=2048

# jq: render a handoff file from a preview, picked items and added paths.
_HANDOFF_JQ_DEFS='
def date_tag: .date as $d | if $d != "" and (.text | startswith("[" + $d) | not) then "[\(.date)] " else "" end;
def item_line: "- " + date_tag + .text + " — \(.path):\(.line)"
    + (if (.matched|length) > 0 then " (겹친 말: \(.matched|join(", ")))" else "" end);
def section($t; $xs): if ($xs|length) > 0 then "\n### \($t)\n\n" + ($xs|map("- " + .)|join("\n")) + "\n" else "" end;
def render($p; $picked; $added; $ts):
    "# Handoff: \($p.source.id)\n\n- 생성: \($ts)\n- 원본: \($p.source.path) (전체 기록이 필요하면 연다)\n- 질의: \($p.query)\n\n## 이전 세션 요약\n\n- Task: \($p.summary.task)\n"
    + section("최근 Log"; $p.summary.log) + section("Decisions"; $p.summary.decisions)
    + section("Blockers"; $p.summary.blockers) + section("Retries"; $p.summary.retries)
    + "\n## 관련 근거\n\n" + (if ($picked|length) > 0 then ($picked|map(item_line)|join("\n")) + "\n" else "- (없음)\n" end)
    + (if ($added|length) > 0 then "\n## 사용자가 추가한 근거\n\n" + ($added|map("- " + .)|join("\n")) + "\n" else "" end);
def all_items($p): [$p.groups[].items[]];
'

_handoff_usage() {
    cat <<'EOF'
Usage:
  aib handoff <session_id> [--query TEXT] [--limit N] [--json]
      Preview: a summary of the session and related evidence from this barrack.
      --query ''  skips the search (summary only). Default query: Task + Blockers.
  aib handoff <session_id> --write [--preview PREVIEW_ID] [--pick ID]... [--no-pick] [--add PATH]... [--json]
      Write sessions/.handoff/<id>-<time>.md and print the prompt for the next agent.
      Without --pick the preview's default picks are used. Exit 2 (stale_preview) if
      the session or a picked item changed since the preview.
  aib handoff --prune   Remove previews older than 7 days and handoff files older than 30 days.
Synonyms: wiki/Aliases.md (one concept per line: "- 리모트, 원격, remote control").
EOF
}

_handoff_init_dir() {
    mkdir -p "$_HANDOFF_DIR/previews" || return 1
    [ -f "$_HANDOFF_DIR/.gitignore" ] || printf '*\n' > "$_HANDOFF_DIR/.gitignore"
}

_handoff_sha() { shasum -a 256 "$1" | awk '{print $1}'; }

# _handoff_summary_json <session.md>: {task, log (last 5), decisions, blockers, retries}
_handoff_summary_json() {
    awk '
        /^[[:space:]]*<!--/ { next }
        /^- \*\*Task\*\*:/ { t = $0; sub(/^- \*\*Task\*\*:[[:space:]]*/, "", t); print "T\t" t; next }
        /^## / { sec = $0; sub(/^## +/, "", sec); next }
        /^- / { b = $0; sub(/^- +/, "", b)
                if (sec ~ /^Log/) print "L\t" b; else if (sec ~ /^Decisions/) print "D\t" b
                else if (sec ~ /^Blockers/) print "B\t" b; else if (sec ~ /^Retries/) print "R\t" b }' "$1" \
    | jq -R -s -c '
        [split("\n")[] | select(length > 0) | split("\t") | {k: .[0], v: (.[1:] | join("\t"))}] as $r
        | def of($k): [$r[] | select(.k == $k) | .v];
          {task: (of("T")[0] // ""), log: (of("L") | .[-5:]), decisions: of("D"), blockers: of("B"), retries: of("R")}'
}

# _handoff_default_query <summary_json>: Task (unless pending) + Blockers.
_handoff_default_query() {
    jq -r '[(if .task == "(pending)" then empty else .task end), .blockers[]] | map(select(length > 0)) | join(" ")' <<<"$1"
}

_handoff_sources() {
    local src="$1" f
    [ -d wiki/topics ] && find wiki/topics -type f -name '*.md' | LC_ALL=C sort
    [ -f RULES.md ] && echo RULES.md
    for f in sessions/*.md; do
        [ -f "$f" ] && [ "$f" != "$src" ] && echo "$f"
    done
    return 0
}

_handoff_ranker() { printf '%s\n' "$(dirname "$TEMPLATE_DIR")/scripts/handoff-rank.pl"; }

# _handoff_rank <query> <source.md> <limit>: ranker JSON on stdout; exit 3 on failure.
_handoff_rank() {
    local query="$1" src="$2" limit="$3" perl="${AIB_PERL:-perl}" files=() f aliases="" out
    if [ -z "$query" ]; then echo '{"query_expanded":[],"chunks":0,"groups":[]}'; return 0; fi
    while IFS= read -r f; do files+=("$f"); done < <(_handoff_sources "$src")
    [ -f wiki/Aliases.md ] && aliases="wiki/Aliases.md"
    if ! out=$("$perl" "$(_handoff_ranker)" --query "$query" --aliases "$aliases" --limit "$limit" -- ${files[@]+"${files[@]}"}); then
        log_err "handoff: evidence search failed (perl: ${perl}, script: $(_handoff_ranker))"
        return 3
    fi
    printf '%s\n' "$out"
}

# _handoff_preview_json <sid> <query> <limit> <query_given>: the full preview (also the snapshot).
_handoff_preview_json() {
    local sid="$1" query="$2" limit="$3" given="$4" src="sessions/$1.md" summary rank pid bytes rc
    summary=$(_handoff_summary_json "$src") || return 1
    [ "$given" = 1 ] || query=$(_handoff_default_query "$summary")
    rank=$(_handoff_rank "$query" "$src" "$limit") || { rc=$?; return "$rc"; }
    pid="$(date +%Y%m%d-%H%M%S)-$$-$(od -An -N4 -tx1 /dev/urandom | tr -d ' \n')"
    bytes=$(wc -c < "$src" | tr -d ' ')
    jq -c -n --argjson s "$summary" --argjson r "$rank" --arg q "$query" --arg sid "$sid" --arg path "$src" \
        --argjson bytes "$bytes" --arg pid "$pid" --arg sha "$(_handoff_sha "$src")" --argjson budget "$_HANDOFF_BUDGET" \
        "$_HANDOFF_JQ_DEFS"'
        def ts: "2000-01-01T00:00:00Z";
        ($r.groups | map(.items |= map(. + {render_bytes: ((item_line + "\n") | utf8bytelength)}))) as $g
        | (if ($g|length) > 0 then ($g[0].items | map(select(.score >= ($g[0].score * 0.5)))) else [] end
           + ($g[1:3] | map(.items[0]))) as $cand
        | (reduce $cand[] as $it ({sum: 0, picks: []};
              if (.picks|length) == 0 or (.sum + $it.render_bytes) <= $budget
              then {sum: (.sum + $it.render_bytes), picks: (.picks + [$it])} else . end)).picks as $dp
        | {schema: 1, preview_id: $pid, source: {id: $sid, path: $path, bytes: $bytes}, source_sha: $sha,
           query: $q, summary: $s, query_expanded: $r.query_expanded, groups: $g, default_picks: ($dp | map(.id))}
        | . + {summary_bytes: (render(.; []; []; ts) | utf8bytelength),
               estimate: {current_bytes: $bytes, handoff_bytes: (render(.; $dp; []; ts) | utf8bytelength)}}'
}

_handoff_save_snapshot() {
    local json="$1" pid tmp
    pid=$(jq -r .preview_id <<<"$json")
    tmp="$_HANDOFF_DIR/previews/.$pid.tmp"
    printf '%s\n' "$json" > "$tmp" && mv "$tmp" "$_HANDOFF_DIR/previews/$pid.json"
    find "$_HANDOFF_DIR/previews" -name '*.json' -type f -mtime +7 -exec rm -f {} + 2>/dev/null || true
}

_handoff_print_preview() {
    jq -r '
        "Handoff preview \(.preview_id) for \(.source.id)",
        "Query: \(.query)",
        "Size: current way \(.estimate.current_bytes) bytes → handoff ~\(.estimate.handoff_bytes) bytes (summary \(.summary_bytes))",
        "Evidence ([x] = default pick):",
        (.default_picks as $d | .groups[] | "  \(.path)", (.items[] | "    [\(if (.id as $i | $d | index($i)) != null then "x" else " " end)] \(.id)  \(.text[0:90])")),
        "Write: aib handoff \(.source.id) --write --preview \(.preview_id) [--pick ID]... [--no-pick] [--add PATH]..."' <<<"$1"
}

# _handoff_check_add <path>: a regular file inside the barrack, given relatively, not a symlink.
_handoff_check_add() {
    case "$1" in /*|..|../*|*/..|*/../*) log_err "handoff: --add must be a path inside this barrack: $1"; return 1 ;; esac
    [ -L "$1" ] && { log_err "handoff: --add refuses a symlink: $1"; return 1; }
    [ -f "$1" ] || { log_err "handoff: --add: no such file: $1"; return 1; }
    return 0
}

# _handoff_stale_items <snapshot> <picked_ids_json>: 0 when every picked item is unchanged.
_handoff_stale_items() {
    local snap="$1" picked="$2" paths=() p cur
    while IFS= read -r p; do [ -n "$p" ] && paths+=("$p"); done < <(jq -r --argjson ids "$picked" \
        '[.groups[].items[] | select(.id as $i | $ids | index($i)) | .path] | unique[]' <<<"$snap")
    [ ${#paths[@]} -eq 0 ] && return 0
    for p in "${paths[@]}"; do [ -f "$p" ] || return 1; done
    cur=$("${AIB_PERL:-perl}" "$(_handoff_ranker)" --dump -- "${paths[@]}") || return 3
    jq -e -n --argjson s "$snap" --argjson c "$cur" --argjson ids "$picked" '
        ($c.chunks | map({(.id): .hash}) | add // {}) as $now
        | all([$s.groups[].items[]][] | select(.id as $i | $ids | index($i)); $now[.id] == .hash)' >/dev/null || return 1
}

_handoff_lock() {
    local d="$_HANDOFF_DIR/.lock" i=0
    [ -d "$d" ] && [ -n "$(find "$d" -maxdepth 0 -mmin +1 2>/dev/null)" ] && rmdir "$d" 2>/dev/null
    while ! mkdir "$d" 2>/dev/null; do
        i=$((i + 1))
        [ "$i" -ge 50 ] && { log_warn "handoff: log lock busy, appending without it"; return 1; }
        sleep 0.1
    done
}
_handoff_unlock() { rmdir "$_HANDOFF_DIR/.lock" 2>/dev/null || true; }

# _handoff_load_snapshot <sid> <pid>: snapshot JSON, or a fresh preview when pid is empty.
_handoff_load_snapshot() {
    local sid="$1" pid="$2" snap rc
    if [ -z "$pid" ]; then
        snap=$(_handoff_preview_json "$sid" "" 5 0) || { rc=$?; return "$rc"; }
        printf '%s\n' "$snap"; return 0
    fi
    [[ "$pid" =~ ^[0-9]{8}-[0-9]{6}-[0-9]+-[0-9a-f]+$ ]] || { log_err "handoff: invalid preview id: $pid"; return 1; }
    [ -f "$_HANDOFF_DIR/previews/$pid.json" ] || { log_err "handoff: preview not found (expired?): $pid"; return 1; }
    snap=$(cat "$_HANDOFF_DIR/previews/$pid.json")
    jq -e --arg sid "$sid" '.source.id == $sid' >/dev/null <<<"$snap" || { log_err "handoff: preview $pid is for another session"; return 1; }
    if [ "$(_handoff_sha "sessions/$sid.md")" != "$(jq -r .source_sha <<<"$snap")" ]; then
        log_err "handoff: stale_preview — sessions/$sid.md changed since the preview; preview again"; return 2
    fi
    printf '%s\n' "$snap"
}

# _handoff_resolve_picks <snapshot> <nopick> <ids_json>: picked ids JSON (validated).
_handoff_resolve_picks() {
    local snap="$1" nopick="$2" ids="$3" unknown
    if [ "$nopick" = 1 ]; then echo '[]'; return 0; fi
    if [ "$ids" = '[]' ]; then jq -c .default_picks <<<"$snap"; return 0; fi
    unknown=$(jq -r --argjson ids "$ids" '[.groups[].items[].id] as $all | $ids[] | select(. as $i | $all | index($i) | not)' <<<"$snap")
    [ -z "$unknown" ] || { log_err "handoff: unknown pick (not in the preview): $(echo "$unknown" | head -1)"; return 1; }
    printf '%s\n' "$ids"
}

_handoff_write() {
    local sid="$1" pid="$2" nopick="$3" ids="$4" adds="$5" json="$6" snap picked rc file tmp bytes prompt locked=0
    snap=$(_handoff_load_snapshot "$sid" "$pid") || { rc=$?; return "$rc"; }
    picked=$(_handoff_resolve_picks "$snap" "$nopick" "$ids") || return 1
    _handoff_stale_items "$snap" "$picked" || { rc=$?; [ "$rc" = 3 ] && return 3
        log_err "handoff: stale_preview — a picked item changed since the preview; preview again"; return 2; }
    _handoff_init_dir || return 1
    file="$_HANDOFF_DIR/${sid}-$(date +%Y%m%d-%H%M%S)-$$.md"; tmp="$file.tmp"
    jq -r -n --argjson p "$snap" --argjson ids "$picked" --argjson add "$adds" --arg ts "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
        "$_HANDOFF_JQ_DEFS"'render($p; [all_items($p)[] | select(.id as $i | $ids | index($i))]; $add; $ts)' > "$tmp" || return 1
    mv "$tmp" "$file"
    bytes=$(wc -c < "$file" | tr -d ' ')
    prompt="이전 세션 ${sid}를 이어서 진행하세요. 먼저 인계 파일 ${file}을 읽으세요. 전체 기록이 필요하면 sessions/${sid}.md를 여세요."
    _handoff_lock && locked=1
    jq -c -n --argjson p "$snap" --argjson ids "$picked" --argjson add "$adds" --argjson b "$bytes" --arg v "$AIB_VERSION" \
        --arg ts "$(date -u +%Y-%m-%dT%H:%M:%SZ)" '{ts: $ts, preview_id: $p.preview_id, src: $p.source.id, query: $p.query,
        shown: [$p.groups[].items[].id], default_picks: $p.default_picks, picked: $ids, added: $add, handoff_bytes: $b, aib_version: $v}' \
        >> "$_HANDOFF_DIR/log.jsonl"
    [ "$locked" = 1 ] && _handoff_unlock
    if [ "$json" = 1 ]; then jq -c -n --arg f "$file" --arg pr "$prompt" --argjson b "$bytes" '{schema: 1, file: $f, prompt: $pr, handoff_bytes: $b}'
    else printf '%s\n%s\n' "$file" "$prompt"; fi
}

_handoff_prune() {
    [ -d "$_HANDOFF_DIR" ] || return 0
    find "$_HANDOFF_DIR/previews" -name '*.json' -type f -mtime +7 -exec rm -f {} + 2>/dev/null || true
    find "$_HANDOFF_DIR" -maxdepth 1 -name '*.md' -type f -mtime +30 -exec rm -f {} + 2>/dev/null || true
    log_ok "handoff: pruned previews older than 7 days and handoff files older than 30 days"
}

cmd_handoff() {
    local sid="" query="" given=0 limit=5 json=0 write=0 pid="" nopick=0 ids='[]' adds='[]' snap rc
    while [ $# -gt 0 ]; do
        case "$1" in
            -h|--help) _handoff_usage; return 0 ;;
            --prune)   _aib_is_barrack . || { log_err "Not a barrack"; return 1; }; _handoff_prune; return 0 ;;
            --query)   [ $# -ge 2 ] || { log_err "--query needs a value"; return 1; }; query="$2"; given=1; shift ;;
            --limit)   [[ "${2:-}" =~ ^[0-9]+$ ]] || { log_err "--limit needs a number"; return 1; }; limit="$2"; shift ;;
            --json)    json=1 ;;
            --write)   write=1 ;;
            --preview) pid="${2:-}"; shift ;;
            --pick)    [ -n "${2:-}" ] || { log_err "--pick needs an id"; return 1; }; ids=$(jq -c --arg i "$2" '. + [$i]' <<<"$ids"); shift ;;
            --no-pick) nopick=1 ;;
            --add)     _handoff_check_add "${2:-}" || return 1; adds=$(jq -c --arg a "$2" '. + [$a]' <<<"$adds"); shift ;;
            -*)        log_err "handoff: unknown option: $1"; return 1 ;;
            *)         [ -z "$sid" ] || { log_err "handoff: one session id only"; return 1; }; sid="$1" ;;
        esac
        shift
    done
    [ -n "$sid" ] || { _handoff_usage >&2; return 1; }
    _aib_valid_sid "$sid" || { log_err "handoff: invalid session id: $sid"; return 1; }
    _aib_is_barrack . || { log_err "Not a barrack (no agent.yaml here): run inside a barrack"; return 1; }
    [ -f "sessions/$sid.md" ] || { log_err "handoff: session not found: sessions/$sid.md"; return 1; }
    if [ "$write" = 1 ]; then _handoff_write "$sid" "$pid" "$nopick" "$ids" "$adds" "$json"; return $?; fi
    snap=$(_handoff_preview_json "$sid" "$query" "$limit" "$given") || { rc=$?; return "$rc"; }
    _handoff_init_dir && _handoff_save_snapshot "$snap"
    if [ "$json" = 1 ]; then jq -c 'del(.source_sha)' <<<"$snap"; else _handoff_print_preview "$snap"; fi
}
