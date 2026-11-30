#!/usr/bin/env bash
# Context diet (aib 1.7.0): make always-loaded context growth visible
# (`aib context budget`) and check a new rule against existing ones before it
# is added (`aib rules check`). Sourced by bin/aib; reads files only.

# Files every session reads before any work. auto = the CLI injects it,
# protocol = the barrack protocol tells the agent to read it at start.
_AIB_BUDGET_FILES="CLAUDE.md:auto:claude AGENTS.md:auto:codex RULES.md:protocol GROWTH.md:protocol wiki/Index.md:protocol"

# _budget_files_json: [{path, bytes, load}] for the files that exist.
_budget_files_json() {
    local spec path load bytes out="[]"
    for spec in $_AIB_BUDGET_FILES; do
        path="${spec%%:*}"; load="${spec#*:}"
        [ -f "$path" ] || continue
        bytes=$(wc -c < "$path" | tr -d ' ')
        out=$(jq -c --arg p "$path" --arg l "$load" --argjson b "$bytes" '. + [{path:$p, bytes:$b, load:$l}]' <<<"$out")
    done
    printf '%s\n' "$out"
}

# _budget_top_bullets <file> <n>: [{line, bytes}] of the longest top-level bullets (bytes, not characters).
_budget_top_bullets() {
    [ -f "$1" ] || { echo '[]'; return 0; }
    LC_ALL=C awk '/^- /{ printf "%d %d\n", length($0), NR }' "$1" | sort -k1,1nr -k2,2n | head -n "$2" \
        | jq -R -s -c 'split("\n") | map(select(length>0) | split(" ") | {line:(.[1]|tonumber), bytes:(.[0]|tonumber)})'
}

# _budget_over <file> <limit>: number of top-level bullets longer than limit bytes.
_budget_over() {
    [ -f "$1" ] || { echo 0; return 0; }
    LC_ALL=C awk -v lim="$2" '/^- / && length($0) > lim { n++ } END { print n + 0 }' "$1"
}

# _budget_top_rows <file> <n>: [{line, bytes, topic}] of the longest table rows (header and separator skipped).
_budget_top_rows() {
    [ -f "$1" ] || { echo '[]'; return 0; }
    LC_ALL=C awk '
        /^\|/ { rows++
                if (rows == 1 || $0 ~ /^\|[ :|-]+$/) next
                split($0, col, "|"); t = col[2]; gsub(/^ +| +$/, "", t)
                printf "%d\t%d\t%s\n", length($0), NR, t }' "$1" | sort -t "$(printf '\t')" -k1,1nr -k2,2n | head -n "$2" \
        | jq -R -s -c 'split("\n") | map(select(length>0) | split("\t") | {line:(.[1]|tonumber), bytes:(.[0]|tonumber), topic:.[2]})'
}

_budget_json() {
    local files
    files=$(_budget_files_json)
    jq -c -n --argjson files "$files" \
        --argjson rt "$(_budget_top_bullets RULES.md 5)" --argjson ro "$(_budget_over RULES.md 600)" \
        --argjson it "$(_budget_top_rows wiki/Index.md 3)" '
        def total(c): [$files[] | select(.load == "protocol" or .load == ("auto:" + c)) | .bytes] | add // 0;
        def hasauto(c): any($files[]; .load == ("auto:" + c));
        {schema: 1, files: $files,
         clients: {claude: (if hasauto("claude") then total("claude") else 0 end),
                   codex: (if hasauto("codex") then total("codex") else 0 end)},
         rules_top: $rt, rules_over_600: $ro, index_top: $it}'
}

_budget_text() {
    jq -r '
        "Always-loaded context (bytes, before any work):",
        (.files[] | "  \(.bytes|tostring|.+"        "|.[0:8]) \(.path)  [\(.load)]"),
        "  claude total: \(.clients.claude)   codex total: \(.clients.codex)",
        "Longest RULES bullets (\(.rules_over_600) over 600 bytes):",
        (.rules_top[] | "  RULES.md:\(.line)  \(.bytes) bytes"),
        "Longest wiki/Index.md rows:",
        (.index_top[] | "  wiki/Index.md:\(.line)  \(.bytes) bytes  \(.topic)")' <<<"$1"
}

cmd_context_budget() {
    local json=false
    while [ $# -gt 0 ]; do
        case "$1" in
            --json) json=true ;;
            -h|--help) echo "Usage: aib context budget [--json]  Size of the files every session reads before any work"; return 0 ;;
            *) log_err "Unknown option: $1"; return 1 ;;
        esac
        shift
    done
    _aib_is_barrack . || { log_err "Not a barrack (no agent.yaml here): run inside a barrack"; return 1; }
    local out
    out=$(_budget_json) || return 1
    if $json; then printf '%s\n' "$out"; else _budget_text "$out"; fi
}
