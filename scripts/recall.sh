#!/usr/bin/env bash
# aib recall (aib 1.10, experiment): records of this barrack that overlap a new
# request, picked by scripts/recall.pl (handoff-rank.pl's grams and aliases).
#
#   aib recall "<request>" [--json] [--limit N] [--max-chars N] [--session SID]
#   aib recall stats [--json]
#
# At a new request the UserPromptSubmit hooks — Claude's `aib hook event claude
# UserPromptSubmit`, Codex's `aib hook native codex`, both already registered, so
# nothing is trusted again — give the agent at most 3 bullets / 1200 characters
# when recall is on: `aib defaults set recall on` (this Mac, every barrack) or
# AIB_RECALL=on|off for one process. Off by default.
#
# Writes only sessions/.live/<sid>.recall (what this session was already given)
# and sessions/.recall/log.jsonl (time, session, client, item ids and hashes —
# never the request), for `aib recall stats`. Sourced by bin/aib.

_AIB_RECALL_DIR="sessions/.recall"
_AIB_RECALL_LIMIT=3
_AIB_RECALL_MAX_CHARS=1200

_aib_recall_script() { printf '%s\n' "$(dirname "$TEMPLATE_DIR")/scripts/recall.pl"; }

# on: AIB_RECALL=on|1|true, else `aib defaults` recall=on. Prints its source with -v.
_aib_recall_state() {
    case "${AIB_RECALL:-}" in
        on|1|true)   echo "true env"; return ;;
        off|0|false) echo "false env"; return ;;
    esac
    if declare -F _aib_default >/dev/null && [ "$(_aib_default recall 2>/dev/null)" = on ]; then echo "true defaults"
    else echo "false defaults"; fi
}
_aib_recall_enabled() { [ "$(_aib_recall_state | cut -d' ' -f1)" = true ]; }

_aib_recall_sources() {  # [session file to leave out]
    local f
    [ -d wiki/topics ] && find wiki/topics -type f -name '*.md' | LC_ALL=C sort
    [ -f RULES.md ] && echo RULES.md
    for f in sessions/*.md; do
        [ -f "$f" ] && [ "$f" != "${1:-}" ] && echo "$f"
    done
    return 0
}

# _aib_recall_json <request> <sid|""> <limit> <max_chars> [deadline sec]: recall.pl's JSON line.
_aib_recall_json() {
    local query="$1" sid="$2" limit="$3" max="$4" deadline="${5:-0}" files=() f aliases="" seen=""
    while IFS= read -r f; do files+=("$f"); done < <(_aib_recall_sources "${sid:+sessions/$sid.md}")
    [ -f wiki/Aliases.md ] && aliases=wiki/Aliases.md
    [ -n "$sid" ] && seen="sessions/.live/$sid.recall"
    "${AIB_PERL:-perl}" "$(_aib_recall_script)" --query "$query" --aliases "$aliases" --seen "$seen" \
        --limit "$limit" --max-chars "$max" --deadline "$deadline" -- ${files[@]+"${files[@]}"}
}

# _aib_recall_hook <client> <sid> <request>: the block for the agent on stdout, or
# nothing. Remembers what it gave and logs ids; any failure only means no block.
_aib_recall_hook() {
    local client="$1" sid="$2" prompt="$3" out text p
    _aib_recall_enabled || return 0
    [[ "$sid" =~ ^[A-Za-z0-9._-]+$ ]] || return 0
    command -v jq >/dev/null || return 0
    for p in sessions sessions/.live "sessions/.live/$sid.recall" "$_AIB_RECALL_DIR" \
             "$_AIB_RECALL_DIR/log.jsonl" "$_AIB_RECALL_DIR/.gitignore"; do
        [ -L "$p" ] && return 0
    done
    # 2.5 s: a prompt never waits long for this (Codex gives the whole hook 3 s).
    out=$(_aib_recall_json "$prompt" "$sid" "$_AIB_RECALL_LIMIT" "$_AIB_RECALL_MAX_CHARS" 2.5 2>/dev/null) || return 0
    text=$(jq -r '.text // ""' <<<"$out" 2>/dev/null) || return 0
    [ -n "$text" ] || return 0
    mkdir -p sessions/.live "$_AIB_RECALL_DIR" 2>/dev/null || return 0
    jq -r '.items[] | "\(.hash) \(.id)"' <<<"$out" >> "sessions/.live/$sid.recall" 2>/dev/null || true
    [ -f "$_AIB_RECALL_DIR/.gitignore" ] || printf '*\n' > "$_AIB_RECALL_DIR/.gitignore" 2>/dev/null || true
    jq -c --arg ts "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --arg sid "$sid" --arg client "$client" --arg v "${AIB_VERSION:-}" \
        '{ts: $ts, sid: $sid, client: $client, aib: $v, chars: (.text | length), items: [.items[] | {id, path, hash}]}' \
        <<<"$out" >> "$_AIB_RECALL_DIR/log.jsonl" 2>/dev/null || true
    printf '%s\n' "$text"
}

# _aib_recall_hook_json <client> <sid> <hook payload>: the hook's JSON answer, or nothing.
_aib_recall_hook_json() {
    local prompt context
    prompt=$(jq -r '.prompt // empty | select(type == "string")' <<<"$3" 2>/dev/null) || return 0
    [ -n "$prompt" ] || return 0
    context=$(_aib_recall_hook "$1" "$2" "$prompt") || return 0
    [ -n "$context" ] || return 0
    jq -cn --arg c "$context" '{hookSpecificOutput: {hookEventName: "UserPromptSubmit", additionalContext: $c}}'
}

_aib_recall_usage() {
    cat <<'EOF'
Usage:
  aib recall "<request>" [--json] [--limit N] [--max-chars N] [--session SID]
      Records of this barrack that overlap the request: wiki bullets, RULES bullets
      (not Must Always / Must Never) and other sessions' Decisions, Retries,
      Blockers and Corrections. Nothing when the request is a short follow-up, a
      fixed prompt, or nothing overlaps enough. --session leaves that session's
      file out and what it was already given (read only).
  aib recall stats [--json]
      How often a given record was cited in the session that got it (the path, or
      the source session's id, appears in that session's file).
On for every new request (experiment, off by default):
  aib defaults set recall on    (this Mac, every barrack; AIB_RECALL=on|off overrides)
EOF
}

cmd_recall() {
    local query="" have=false json=false limit="$_AIB_RECALL_LIMIT" max="$_AIB_RECALL_MAX_CHARS" sid="" out
    case "${1:-}" in
        stats) shift; _aib_recall_stats "$@"; return ;;
        ""|-h|--help) _aib_recall_usage; return 0 ;;
    esac
    while [ $# -gt 0 ]; do
        case "$1" in
            --json) json=true ;;
            --limit)     [[ "${2:-}" =~ ^[1-9][0-9]?$ ]] || { log_err "--limit 1-99"; return 1; }; limit="$2"; shift ;;
            --max-chars) [[ "${2:-}" =~ ^[1-9][0-9]{1,4}$ ]] || { log_err "--max-chars 10-99999"; return 1; }; max="$2"; shift ;;
            --session)   [[ "${2:-}" =~ ^[A-Za-z0-9._-]+$ ]] || { log_err "--session <id>"; return 1; }; sid="$2"; shift ;;
            -*) log_err "Unknown option: $1 (aib recall --help)"; return 1 ;;
            *)  $have && { log_err "One request text (quote it)"; return 1; }; query="$1"; have=true ;;
        esac
        shift
    done
    _aib_is_barrack || { log_err "Not a barrack (no agent.yaml / SOUL.md here)"; return 1; }
    command -v jq >/dev/null || { log_err "jq is required"; return 1; }
    out=$(_aib_recall_json "$query" "$sid" "$limit" "$max") || { log_err "recall: search failed (perl: ${AIB_PERL:-perl})"; return 3; }
    if $json; then printf '%s\n' "$out"; return 0; fi
    jq -r 'if .text != "" then .text else
             "(관련 기록 없음: " + ({empty: "빈 요청", slash: "명령", fixed: "고정 프롬프트", short: "짧은 후속 지시",
                                   low: "겹치는 기록이 충분하지 않음", seen: "이 세션에 이미 준 기록", timeout: "시간 초과"}[.skipped] // .skipped) + ")"
           end' <<<"$out"
}

_aib_recall_stats() {
    local json=false log="$_AIB_RECALL_DIR/log.jsonl" pairs sid path id src cited=0 total=0 sessions=0 runs=0 since="" st
    [ "${1:-}" = --json ] && json=true
    _aib_is_barrack || { log_err "Not a barrack (no agent.yaml / SOUL.md here)"; return 1; }
    read -r st _ <<<"$(_aib_recall_state)"
    if [ -f "$log" ] && [ ! -L "$log" ]; then
        runs=$(grep -c . "$log" 2>/dev/null) || runs=0
        since=$(head -n 1 "$log" | jq -r '.ts // ""' 2>/dev/null || true)
        sessions=$(jq -r '.sid' "$log" 2>/dev/null | sort -u | grep -c .) || sessions=0
        pairs=$(jq -r '.sid as $s | .items[]? | [$s, .id, .path] | @tsv' "$log" 2>/dev/null | sort -u)
        # Cited: the session's file has the record's path:line as given, or — for a
        # record from another session — that session's id. A bare "RULES.md" is not.
        while IFS=$'\t' read -r sid id path; do
            [ -n "$sid" ] || continue
            total=$((total + 1))
            [ -f "sessions/$sid.md" ] || continue
            src="$id"; case "$path" in sessions/*.md) src="$(basename "$path" .md)" ;; esac
            grep -qF -e "$id" -e "$src" "sessions/$sid.md" 2>/dev/null && cited=$((cited + 1))
        done <<<"$pairs"
    fi
    if $json; then
        jq -cn --argjson on "$st" --argjson runs "$runs" --argjson sessions "${sessions:-0}" --argjson items "$total" \
            --argjson cited "$cited" --arg since "$since" \
            '{schema: 1, enabled: $on, since: (if $since == "" then null else $since end), injections: $runs,
              sessions: $sessions, items: $items, cited: $cited,
              cited_rate: (if $items > 0 then ($cited / $items * 1000 | round / 1000) else null end)}'
    else
        echo "recall: $([ "$st" = true ] && echo on || echo off) · ${runs} injections in ${sessions:-0} sessions since ${since:-—}"
        if [ "$total" -gt 0 ]; then echo "cited in the session that got it: ${cited}/${total} records"
        else echo "nothing given yet"; fi
    fi
}
