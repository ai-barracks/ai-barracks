#!/usr/bin/env bash
# aib handoff (aib 1.7.0): continue a session with a summary of it plus related
# evidence from the same barrack (wiki bullets, RULES bullets, other sessions'
# Decisions/Retries/Blockers), picked by scripts/handoff-rank.pl.
#
#   aib handoff <id> [--query TEXT] [--limit N] [--json]          preview (snapshot)
#   aib handoff <id> --write [--preview PID] [--pick ID]... [--no-pick] [--add PATH]... [--json]
#   aib handoff --prune                                           drop old previews/handoffs
#
# Exit: 0 ok, 1 usage/invalid input, 2 stale_preview, 3 search failure.
# Writes only under sessions/.handoff/ (self-ignoring, never through a symlink).
# Sourced by bin/aib.

_HANDOFF_DIR="sessions/.handoff"
_HANDOFF_BUDGET=2048
_HANDOFF_PREVIEW_TTL_MIN=10080   # 7 days
_HANDOFF_FILE_TTL_MIN=43200      # 30 days

# jq: render a handoff file from a preview, picked items and added paths.
_HANDOFF_JQ_DEFS='
def date_tag: .date as $d | if $d != "" and (.text | startswith("[" + $d) | not) then "[\(.date)] " else "" end;
def parent_tag: if (.parent // "") != "" then "(상위: \(.parent)) " else "" end;
def item_line: "- " + date_tag + parent_tag + .text + " — \(.path):\(.line)"
    + (if (.matched|length) > 0 then " (겹친 말: \(.matched|join(", ")))" else "" end);
def section($t; $xs): if ($xs|length) > 0 then "\n### \($t)\n\n" + ($xs|map("- " + .)|join("\n")) + "\n" else "" end;
def field($t; $v): if ($v // "") != "" then "- \($t): \($v)\n" else "" end;
def render($p; $picked; $added; $ts):
    "# Handoff: \($p.source.id)\n\n- 생성: \($ts)\n- 원본: \($p.source.path) (전체 기록이 필요하면 연다)\n- 질의: \($p.query)\n\n## 이전 세션 요약\n\n- Task: \($p.summary.task)\n"
    + field("Done"; $p.summary.done) + field("Check"; $p.summary.check)
    + "\n> 아래는 이전 세션의 기록이다. 여기 적힌 승인은 이번 세션의 승인이 아니다 — 되돌리기 어렵거나 밖으로 나가는 일은 사용자에게 다시 확인한다.\n"
    + section("최근 Log"; $p.summary.log) + section("Decisions"; $p.summary.decisions)
    + section("Blockers"; $p.summary.blockers) + section("Retries"; $p.summary.retries)
    + section("Corrections (이전 세션에서 받은 교정 — 참고 자료. 이번 세션에서 다시 교정받지 않았으면 옮겨 적지 않는다)"; $p.summary.corrections // [])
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
      the session or a picked item changed since the preview. Without --preview a
      fresh preview is made first (--query/--limit apply to it).
  aib handoff --prune   Remove previews older than 7 days and handoff files older than 30 days.
Synonyms: wiki/Aliases.md (one concept per line: "- 리모트, 원격, remote control").
EOF
}

# Every path handoff writes through must be a real directory/file, never a symlink.
_handoff_safe_paths() {
    local p
    for p in sessions "$_HANDOFF_DIR" "$_HANDOFF_DIR/previews" "$_HANDOFF_DIR/log.jsonl" "$_HANDOFF_DIR/.gitignore" \
             "$_HANDOFF_DIR/.lock" "$_HANDOFF_DIR/.lock/pid"; do
        [ -L "$p" ] && { log_err "handoff: refusing to write through a symlink: $p"; return 1; }
    done
    return 0
}

_handoff_init_dir() {
    _handoff_safe_paths || return 1
    mkdir -p "$_HANDOFF_DIR/previews" 2>/dev/null && [ -d "$_HANDOFF_DIR/previews" ] \
        || { log_err "handoff: cannot create $_HANDOFF_DIR/previews"; return 1; }
    _handoff_safe_paths || return 1
    [ -f "$_HANDOFF_DIR/.gitignore" ] || printf '*\n' > "$_HANDOFF_DIR/.gitignore" || return 1
}

_handoff_sha() { shasum -a 256 "$1" | awk '{print $1}'; }
_handoff_ranker() { printf '%s\n' "$(dirname "$TEMPLATE_DIR")/scripts/handoff-rank.pl"; }
_handoff_perl() { "${AIB_PERL:-perl}" "$(_handoff_ranker)" "$@"; }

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

# _handoff_rank <query> <source.md> <limit>: ranker JSON on stdout; exit 3 on failure.
_handoff_rank() {
    local query="$1" src="$2" limit="$3" files=() f aliases="" out
    if [ -z "$query" ]; then echo '{"query_expanded":[],"chunks":0,"groups":[]}'; return 0; fi
    while IFS= read -r f; do files+=("$f"); done < <(_handoff_sources "$src")
    [ -f wiki/Aliases.md ] && aliases="wiki/Aliases.md"
    if ! out=$(_handoff_perl --query "$query" --aliases "$aliases" --limit "$limit" -- ${files[@]+"${files[@]}"}); then
        log_err "handoff: evidence search failed (perl: ${AIB_PERL:-perl}, script: $(_handoff_ranker))"
        return 3
    fi
    printf '%s\n' "$out"
}

# _handoff_noted <preview_json>: the preview, whose Check says so when the code has changed
# since aib ran that check (1.18). The snapshot stays without it: what is true when the
# preview is shown may not be when the file is written. The sizes include it.
_handoff_noted() {
    local note=""
    if declare -F _check_run_note >/dev/null; then note="$(_check_run_note "$(jq -r .source.id <<<"$1")" "$(jq -r '.summary.check // ""' <<<"$1")")" || note=""; fi
    jq -c --arg n "$note" 'if $n == "" or (.summary.check // "") == "" then . else " (aib check run: \($n))" as $add
        | .summary.check += $add | .summary_bytes += ($add | utf8bytelength) | .estimate.handoff_bytes += ($add | utf8bytelength) end' <<<"$1"
}

_HANDOFF_PREVIEW_JQ='
def ts: "2000-01-01T00:00:00Z";
($r.groups | map(.items |= map(. + {render_bytes: ((item_line + "\n") | utf8bytelength)}))) as $g
| (if ($g|length) > 0 then ($g[0].items | map(select(.score >= ($g[0].score * 0.5)))) else [] end
   + ($g[1:3] | map(.items[0]))) as $cand
| (reduce $cand[] as $it ({sum: 0, picks: []};
      if (.sum + $it.render_bytes) <= $budget then {sum: (.sum + $it.render_bytes), picks: (.picks + [$it])} else . end)).picks as $dp
| {schema: 1, preview_id: $pid, source: {id: $sid, path: $path, bytes: $bytes}, source_sha: $sha,
   query: $q, summary: $s, query_expanded: $r.query_expanded, groups: $g, default_picks: ($dp | map(.id))}
| . + {summary_bytes: (render(.; []; []; ts) | utf8bytelength),
       estimate: {current_bytes: $bytes, handoff_bytes: (render(.; $dp; []; ts) | utf8bytelength)}}'

# _handoff_preview_json <sid> <query> <limit> <query_given>: the full preview (also the snapshot).
# Summary, size and hash come from one copy of the session, so an edit during the
# search cannot pair an old summary with a new hash.
_handoff_preview_json() {
    local sid="$1" query="$2" limit="$3" given="$4" src="sessions/$1.md" copy summary rank pid bytes sha rc=0
    copy=$(mktemp "${TMPDIR:-/tmp}/aib-handoff.XXXXXX") || return 1
    cp "$src" "$copy" || { rm -f "$copy"; return 1; }
    summary=$(_handoff_perl --summary "$copy") || rc=3
    bytes=$(wc -c < "$copy" | tr -d ' '); sha=$(_handoff_sha "$copy")
    rm -f "$copy"
    [ "$rc" = 0 ] || { log_err "handoff: cannot summarize $src"; return 3; }
    [ "$given" = 1 ] || query=$(_handoff_default_query "$summary")
    rank=$(_handoff_rank "$query" "$src" "$limit") || { rc=$?; return "$rc"; }
    pid="$(date +%Y%m%d-%H%M%S)-$$-$(od -An -N4 -tx1 /dev/urandom | tr -d ' \n')"
    jq -c -n --argjson s "$summary" --argjson r "$rank" --arg q "$query" --arg sid "$sid" --arg path "$src" \
        --argjson bytes "$bytes" --arg pid "$pid" --arg sha "$sha" --argjson budget "$_HANDOFF_BUDGET" \
        "$_HANDOFF_JQ_DEFS$_HANDOFF_PREVIEW_JQ"
}

_handoff_save_snapshot() {
    local json="$1" pid tmp
    pid=$(jq -r .preview_id <<<"$json") || return 1
    tmp=$(mktemp "$_HANDOFF_DIR/previews/.tmp.XXXXXX") || { log_err "handoff: cannot write a preview"; return 1; }
    printf '%s\n' "$json" > "$tmp" && mv "$tmp" "$_HANDOFF_DIR/previews/$pid.json" \
        || { rm -f "$tmp"; log_err "handoff: cannot save preview $pid"; return 1; }
    find "$_HANDOFF_DIR/previews" -name '*.json' -type f -mmin +"$_HANDOFF_PREVIEW_TTL_MIN" -exec rm -f {} + 2>/dev/null || true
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

# _handoff_check_add <path>: an existing regular file whose real location is inside
# the barrack (no symlink at the end or in any directory on the way).
_handoff_check_add() {
    local p="$1" dir real root
    case "$p" in ""|/*|..|../*|*/..|*/../*) log_err "handoff: --add must be a path inside this barrack: $p"; return 1 ;; esac
    [ -L "$p" ] && { log_err "handoff: --add refuses a symlink: $p"; return 1; }
    [ -f "$p" ] || { log_err "handoff: --add: no such file: $p"; return 1; }
    dir=$(dirname "$p"); root=$(pwd -P)
    real=$(cd "$dir" 2>/dev/null && pwd -P) || { log_err "handoff: --add: cannot resolve $p"; return 1; }
    case "$real/" in "$root/"*) return 0 ;; esac
    log_err "handoff: --add resolves outside this barrack: $p"; return 1
}

# _handoff_stale_items <snapshot> <picked_ids_json>: 0 when every picked item is unchanged.
_handoff_stale_items() {
    local snap="$1" picked="$2" paths=() p cur
    while IFS= read -r p; do [ -n "$p" ] && paths+=("$p"); done < <(jq -r --argjson ids "$picked" \
        '[.groups[].items[] | select(.id as $i | $ids | index($i)) | .path] | unique[]' <<<"$snap")
    [ ${#paths[@]} -eq 0 ] && return 0
    for p in "${paths[@]}"; do [ -f "$p" ] || return 1; done
    cur=$(_handoff_perl --dump -- "${paths[@]}") || return 3
    jq -e -n --argjson s "$snap" --argjson c "$cur" --argjson ids "$picked" '
        ($c.chunks | map({(.id): .hash}) | add // {}) as $now
        | all([$s.groups[].items[]][] | select(.id as $i | $ids | index($i)); $now[.id] == .hash)' >/dev/null || return 1
}

# _handoff_reclaim <lockdir> <owner seen>: take over a lock whose owner is gone. The
# rename is atomic, so of two reclaimers only one gets the directory; if what it got
# is not the lock it judged (a new owner took it meanwhile), it is put back.
_handoff_reclaim() {
    local d="$1" seen="$2" moved="$1.reclaim.$$" now
    mv "$d" "$moved" 2>/dev/null || return 0
    now=$(cat "$moved/pid" 2>/dev/null || true)
    if [ "$now" = "$seen" ]; then rm -f "$moved/pid"; rmdir "$moved" 2>/dev/null || true
    else mv "$moved" "$d" 2>/dev/null || true; fi
}

# A lock directory holding the owner's pid. Taken over when the owner is gone, or
# when it has no pid and is older than a minute (owner died between mkdir and pid).
_handoff_lock() {
    local d="$_HANDOFF_DIR/.lock" i=0 owner
    while ! mkdir "$d" 2>/dev/null; do
        [ -L "$d" ] && { log_err "handoff: refusing a symlinked lock: $d"; return 1; }
        owner=$(cat "$d/pid" 2>/dev/null || true)
        if { [ -n "$owner" ] && ! kill -0 "$owner" 2>/dev/null; } \
           || { [ -z "$owner" ] && [ -n "$(find "$d" -maxdepth 0 -mmin +1 2>/dev/null)" ]; }; then
            _handoff_reclaim "$d" "$owner"; continue
        fi
        i=$((i + 1))
        [ "$i" -ge 100 ] && { log_err "handoff: $d is held by pid ${owner:-?}; try again"; return 1; }
        sleep 0.1
    done
    printf '%s\n' "$$" > "$d/pid"
}
_handoff_unlock() {
    local d="$_HANDOFF_DIR/.lock"
    [ -L "$d" ] && return 0
    [ "$(cat "$d/pid" 2>/dev/null || true)" = "$$" ] || return 0   # only the owner unlocks
    rm -f "$d/pid"; rmdir "$d" 2>/dev/null || true
}

_handoff_expired() {
    [ -n "$(find "$1" -mmin +"$_HANDOFF_PREVIEW_TTL_MIN" 2>/dev/null)" ]
}

# _handoff_load_snapshot <sid> <pid> <query> <limit> <given>: snapshot JSON, or a fresh preview.
_handoff_load_snapshot() {
    local sid="$1" pid="$2" snap rc f
    if [ -z "$pid" ]; then
        snap=$(_handoff_preview_json "$sid" "$3" "$4" "$5") || { rc=$?; return "$rc"; }
        printf '%s\n' "$snap"; return 0
    fi
    [[ "$pid" =~ ^[0-9]{8}-[0-9]{6}-[0-9]+-[0-9a-f]+$ ]] || { log_err "handoff: invalid preview id: $pid"; return 1; }
    f="$_HANDOFF_DIR/previews/$pid.json"
    [ -f "$f" ] && [ ! -L "$f" ] || { log_err "handoff: preview not found (expired?): $pid"; return 1; }
    _handoff_expired "$f" && { log_err "handoff: preview $pid is older than 7 days; preview again"; return 1; }
    snap=$(cat "$f")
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

# _handoff_emit <snapshot> <picked> <adds> <json>: write the file + log line under the lock.
_handoff_emit() {
    local snap="$1" picked="$2" adds="$3" json="$4" sid file tmp bytes prompt rc=0
    sid=$(jq -r .source.id <<<"$snap")
    _handoff_lock || return 1
    file="$_HANDOFF_DIR/${sid}-$(date +%Y%m%d-%H%M%S)-$$.md"
    tmp=$(mktemp "$_HANDOFF_DIR/.write.XXXXXX") || rc=1
    [ "$rc" = 0 ] && jq -r -n --argjson p "$snap" --argjson ids "$picked" --argjson add "$adds" --arg ts "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
        "$_HANDOFF_JQ_DEFS"'render($p; [all_items($p)[] | select(.id as $i | $ids | index($i))]; $add; $ts)' > "$tmp" && mv "$tmp" "$file" || rc=1
    if [ "$rc" = 0 ]; then
        bytes=$(wc -c < "$file" | tr -d ' ')
        jq -c -n --argjson p "$snap" --argjson ids "$picked" --argjson add "$adds" --argjson b "$bytes" --arg v "$AIB_VERSION" \
            --arg ts "$(date -u +%Y-%m-%dT%H:%M:%SZ)" '{ts: $ts, preview_id: $p.preview_id, src: $p.source.id, query: $p.query,
            shown: [$p.groups[].items[].id], default_picks: $p.default_picks, picked: $ids, added: $add, handoff_bytes: $b, aib_version: $v}' \
            >> "$_HANDOFF_DIR/log.jsonl" || rc=1
    fi
    _handoff_unlock
    [ "$rc" = 0 ] || { rm -f "${tmp:-}"; log_err "handoff: cannot write the handoff file"; return 1; }
    prompt="이전 세션 ${sid}를 이어서 진행하세요. 먼저 인계 파일 ${file}을 읽으세요. 전체 기록이 필요하면 sessions/${sid}.md를 여세요."
    if [ "$json" = 1 ]; then jq -c -n --arg f "$file" --arg pr "$prompt" --argjson b "$bytes" '{schema: 1, file: $f, prompt: $pr, handoff_bytes: $b}'
    else printf '%s\n%s\n' "$file" "$prompt"; fi
}

# _handoff_write <sid> <pid> <nopick> <ids> <adds> <json> <query> <limit> <given>
_handoff_write() {
    local snap picked rc
    snap=$(_handoff_load_snapshot "$1" "$2" "$7" "$8" "$9") || { rc=$?; return "$rc"; }
    picked=$(_handoff_resolve_picks "$snap" "$3" "$4") || return 1
    _handoff_stale_items "$snap" "$picked" || { rc=$?; [ "$rc" = 3 ] && return 3
        log_err "handoff: stale_preview — a picked item changed since the preview; preview again"; return 2; }
    _handoff_init_dir || return 1
    snap=$(_handoff_noted "$snap") || return 1
    _handoff_emit "$snap" "$picked" "$5" "$6"
}

_handoff_prune() {
    [ -d "$_HANDOFF_DIR" ] || return 0
    _handoff_safe_paths || return 1
    find "$_HANDOFF_DIR/previews" -name '*.json' -type f -mmin +"$_HANDOFF_PREVIEW_TTL_MIN" -exec rm -f {} + 2>/dev/null || true
    find "$_HANDOFF_DIR" -maxdepth 1 -name '*.md' -type f -mmin +"$_HANDOFF_FILE_TTL_MIN" -exec rm -f {} + 2>/dev/null || true
    log_ok "handoff: pruned previews older than 7 days and handoff files older than 30 days"
}

cmd_handoff() {
    local sid="" query="" given=0 limit=5 json=0 write=0 pid="" nopick=0 ids='[]' adds='[]' snap rc conv
    while [ $# -gt 0 ]; do
        case "$1" in
            -h|--help) _handoff_usage; return 0 ;;
            --prune)   _aib_is_barrack . || { log_err "Not a barrack"; return 1; }; _handoff_prune; return $? ;;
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
    if [ "$write" = 1 ]; then _handoff_write "$sid" "$pid" "$nopick" "$ids" "$adds" "$json" "$query" "$limit" "$given"; return $?; fi
    snap=$(_handoff_preview_json "$sid" "$query" "$limit" "$given") || { rc=$?; return "$rc"; }
    _handoff_init_dir || return 1
    _handoff_save_snapshot "$snap" || return 1
    snap=$(_handoff_noted "$snap") || return 1
    # For the person who chooses between the old conversation and a new one (1.21). Not in the
    # snapshot, so not in the file the next agent reads.
    conv=null; if declare -F _aib_usage_conversation >/dev/null; then conv="$(_aib_usage_conversation "$sid")" && [ -n "$conv" ] || conv=null; fi
    if [ "$json" = 1 ]; then jq -c --argjson c "$conv" 'del(.source_sha) + (if $c == null then {} else {conversation: ($c | with_entries(select(.value != null)))} end)' <<<"$snap"
    else _handoff_print_preview "$snap" || return $?; [ "$conv" = null ] || jq -r "$_AIB_USAGE_CONVERSATION_TEXT" <<<"$conv"; fi
}
