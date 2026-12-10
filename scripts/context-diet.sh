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

_AIB_TAB="$(printf '\t')"

# _md_bullets <file>: "<line>\t<bytes>\t<text>" for each top-level "- " bullet outside
# fenced code blocks and HTML comments (an example in a fence is not a rule).
_md_bullets() {
    [ -f "$1" ] || return 0
    LC_ALL=C awk '
        /^[ \t]*(```|~~~)/ { fence = !fence; next }
        fence { next }
        incomment { if (index($0, "-->")) incomment = 0; next }
        /^[ \t]*<!--/ { if (!index($0, "-->")) incomment = 1; next }
        /^- / { printf "%d\t%d\t%s\n", NR, length($0), $0 }' "$1"
}

# _first_n <n>: the first n lines of stdin, reading all of it (no SIGPIPE upstream,
# unlike head under pipefail).
_first_n() { awk -v n="$1" 'NR <= n'; }

# _budget_top_bullets <file> <n>: [{line, bytes}] of the longest top-level bullets (bytes, not characters).
_budget_top_bullets() {
    [ -f "$1" ] || { echo '[]'; return 0; }
    _md_bullets "$1" | cut -f1,2 | sort -t "$_AIB_TAB" -k2,2nr -k1,1n | _first_n "$2" \
        | jq -R -s -c 'split("\n") | map(select(length>0) | split("\t") | {line:(.[0]|tonumber), bytes:(.[1]|tonumber)})'
}

# _budget_over <file> <limit>: number of top-level bullets longer than limit bytes.
_budget_over() {
    [ -f "$1" ] || { echo 0; return 0; }
    _md_bullets "$1" | awk -F "$_AIB_TAB" -v lim="$2" '$2 + 0 > lim + 0 { n++ } END { print n + 0 }'
}

# _budget_top_rows <file> <n>: [{line, bytes, topic}] of the longest table rows (header and separator skipped).
_budget_top_rows() {
    [ -f "$1" ] || { echo '[]'; return 0; }
    LC_ALL=C awk '
        /^\|/ { rows++
                if (rows == 1 || $0 ~ /^\|[ :|-]+$/) next
                split($0, col, "|"); t = col[2]; gsub(/^ +| +$/, "", t)
                printf "%d\t%d\t%s\n", length($0), NR, t }' "$1" | sort -t "$_AIB_TAB" -k1,1nr -k2,2n | _first_n "$2" \
        | jq -R -s -c 'split("\n") | map(select(length>0) | split("\t") | {line:(.[1]|tonumber), bytes:(.[0]|tonumber), topic:.[2]})'
}

# --- RULES.md ceiling (1.8.0) ---------------------------------------------------
# Every session reads RULES.md before any work. Past this many bytes, budget, rules
# check and wiki lint say so (Osmani roadmap Q3, 2026-12-10). Nothing is removed
# automatically: a person retires rules into RULES.archive.md.
_AIB_RULES_MAX_BYTES_DEFAULT=32768

_rules_max_bytes() {
    local m="${AIB_RULES_MAX_BYTES:-$_AIB_RULES_MAX_BYTES_DEFAULT}"
    [[ "$m" =~ ^[0-9]+$ ]] || m="$_AIB_RULES_MAX_BYTES_DEFAULT"
    printf '%s\n' "$m"
}

# _rules_by_review <file> <n>: [{line, date, from, bytes}] of top-level bullets, the
# oldest review first. date = the latest "(검토 YYYY-MM-DD)" in the bullet (from
# "review"), else its leading "[YYYY-MM-DD" (from "written"); a bullet with neither
# comes first (date null, from "none"). Bytes, not characters.
_rules_by_review() {
    [ -f "$1" ] || { echo '[]'; return 0; }
    _md_bullets "$1" | LC_ALL=C awk -F "$_AIB_TAB" '
        {   text = substr($0, length($1) + length($2) + 3)
            d = ""; from = "none"; rest = text; tag = "(검토 "
            while (match(rest, /\(검토 [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]\)/)) {
                c = substr(rest, RSTART + length(tag), 10); if (c > d) d = c
                from = "review"; rest = substr(rest, RSTART + RLENGTH)
            }
            if (from == "none" && match(text, /^- \[[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]/)) { d = substr(text, 4, 10); from = "written" }
            printf "%s\t%d\t%s\t%d\n", (d == "" ? "0000-00-00" : d), $1, from, $2
        }' | sort -t "$_AIB_TAB" -k1,1 -k2,2n | _first_n "$2" \
        | jq -R -s -c 'split("\n") | map(select(length>0) | split("\t")
            | {line:(.[1]|tonumber), date:(if .[0] == "0000-00-00" then null else .[0] end), from:.[2], bytes:(.[3]|tonumber)})'
}

# _rules_budget_json [n]: {bytes, max, over, oldest[n]} for ./RULES.md.
_rules_budget_json() {
    local bytes=0 max
    max=$(_rules_max_bytes)
    [ -f RULES.md ] && bytes=$(wc -c < RULES.md | tr -d ' ')
    jq -c -n --argjson b "$bytes" --argjson m "$max" --argjson o "$(_rules_by_review RULES.md "${1:-5}")" \
        '{bytes: $b, max: $m, over: ($b > $m), oldest: $o}'
}

_budget_json() {
    local files
    files=$(_budget_files_json)
    jq -c -n --argjson files "$files" --argjson rb "$(_rules_budget_json 5)" \
        --argjson rt "$(_budget_top_bullets RULES.md 5)" --argjson ro "$(_budget_over RULES.md 600)" \
        --argjson it "$(_budget_top_rows wiki/Index.md 3)" '
        def total(c): [$files[] | select(.load == "protocol" or .load == ("auto:" + c)) | .bytes] | add // 0;
        def hasauto(c): any($files[]; .load == ("auto:" + c));
        {schema: 1, files: $files, total: ([$files[].bytes] | add // 0),
         clients: {claude: (if hasauto("claude") then total("claude") else 0 end),
                   codex: (if hasauto("codex") then total("codex") else 0 end)},
         hook: "unmeasured",
         rules_top: $rt, rules_over_600: $ro, index_top: $it, rules_budget: $rb}'
}

_budget_text() {
    jq -r '
        "Always-loaded context (bytes, before any work):",
        (.files[] | "  \(.bytes|tostring|.+"        "|.[0:8]) \(.path)  [\(.load)]"),
        "  claude total: \(.clients.claude)   codex total: \(.clients.codex)   (+ SessionStart hook output, not measured)",
        "RULES.md \(.rules_budget.bytes) / \(.rules_budget.max) bytes"
          + (if .rules_budget.over then " — over by \(.rules_budget.bytes - .rules_budget.max): retire a rule into RULES.archive.md when you add one" else "" end),
        "RULES bullets to review first (oldest review or written date):",
        (.rules_budget.oldest[] | "  RULES.md:\(.line)  \(.date // "날짜 없음")  [\(.from)]  \(.bytes) bytes"),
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

# --- aib rules check -----------------------------------------------------------
_RULES_CHECK_MIN=0.1    # similarity = score / best possible score; also >= half of the top match
# (2026-11-30 measured: paraphrases of a rule 0.12-0.36, unrelated text <= 0.02)
_RULES_CHECK_LIMIT_BYTES=600

_rules_check_json() {
    local text="$1" limit="$2" perl="${AIB_PERL:-perl}" script aliases="" ranked bytes
    script="$(dirname "$TEMPLATE_DIR")/scripts/handoff-rank.pl"
    bytes=$(printf '%s' "$text" | wc -c | tr -d ' ')
    if [ -f RULES.md ]; then
        [ -f wiki/Aliases.md ] && aliases="wiki/Aliases.md"
        ranked=$("$perl" "$script" --flat --limit "$(( limit > 20 ? limit : 20 ))" --query "$text" --aliases "$aliases" -- RULES.md) \
            || { log_err "rules check: search failed (perl: ${perl})"; return 3; }
    else
        ranked='{"items":[],"max_score":0}'
    fi
    jq -c --argjson b "$bytes" --argjson lim "$_RULES_CHECK_LIMIT_BYTES" --argjson min "$_RULES_CHECK_MIN" --argjson n "$limit" \
        --argjson rb "$(_rules_budget_json 1)" '
        .max_score as $m
        | {schema: 1, bytes: $b, over_limit: ($b > $lim),
           budget: {bytes: $rb.bytes, max: $rb.max, after: ($rb.bytes + $b + 1), over: ($rb.bytes + $b + 1 > $rb.max),
                    retire: ($rb.oldest[0] // null)},
           similar: ([.items[] | select($m > 0) | . + {similarity: ((.score / $m * 100 | round) / 100)}]
                     | (.[0].similarity // 0) as $top
                     | [.[] | select(.similarity >= $min and .similarity >= $top / 2) | {id, line, score, similarity, text}] | .[0:$n])}' <<<"$ranked"
}

cmd_rules_check() {
    local text="" have=0 json=false limit=3 out
    while [ $# -gt 0 ]; do
        case "$1" in
            -h|--help) echo "Usage: aib rules check \"<new rule>\"|- [--limit N] [--json]  Existing RULES bullets that look alike (advisory)"; return 0 ;;
            --json)  json=true ;;
            --limit) [[ "${2:-}" =~ ^[0-9]+$ ]] || { log_err "--limit needs a number"; return 1; }; limit="$2"; shift ;;
            -)       text="$(cat)"; have=1 ;;
            -*)      log_err "Unknown option: $1"; return 1 ;;
            *)       text="$1"; have=1 ;;
        esac
        shift
    done
    [ "$have" = 1 ] || { log_err "Usage: aib rules check \"<new rule>\"|- [--limit N] [--json]"; return 1; }
    _aib_is_barrack . || { log_err "Not a barrack (no agent.yaml here): run inside a barrack"; return 1; }
    out=$(_rules_check_json "$text" "$limit") || return $?
    if $json; then printf '%s\n' "$out"; return 0; fi
    jq -r --argjson lim "$_RULES_CHECK_LIMIT_BYTES" '
        (if .over_limit then "warn: \(.bytes) bytes > \($lim) — 줄이거나, 상세는 wiki 토픽으로 옮기고 포인터만 남기세요" else empty end),
        (if .budget.over then "warn: RULES.md가 상한을 넘습니다(지금 \(.budget.bytes) + 새 \(.bytes) + 줄바꿈 1 = \(.budget.after) > \(.budget.max) bytes) — 넣으려면 은퇴할 규칙 하나를 함께 검토하세요"
             + (if .budget.retire then ": RULES.md:\(.budget.retire.line) (\(.budget.retire.date // "날짜 없음"), \(.budget.retire.from))" else "" end)
         else empty end),
        (if (.similar|length) == 0 then "유사 항목 없음 — 새 항목으로 추가해도 됩니다"
         else "비슷한 기존 항목 (적용 조건과 의미가 같으면 새 bullet 대신 합치세요):",
              (.similar[] | "  RULES.md:\(.line)  similarity=\(.similarity)  \(.text[0:80])") end)' <<<"$out"
}
