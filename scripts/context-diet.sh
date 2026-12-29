#!/usr/bin/env bash
# Context diet (aib 1.7.0): make always-loaded context growth visible
# (`aib context budget`) and check a new rule against existing ones before it
# is added (`aib rules check`). Sourced by bin/aib; reads files only.

# Files every session reads before any work. auto = the CLI injects it,
# protocol = the barrack protocol tells the agent to read it at start.
# SOUL.md joined in 1.9.0, when the protocol started reading it at start.
_AIB_BUDGET_FILES="CLAUDE.md:auto:claude AGENTS.md:auto:codex SOUL.md:protocol RULES.md:protocol GROWTH.md:protocol wiki/Index.md:protocol"

# _budget_files_json: [{path, bytes, load}] for the files that exist.
_budget_files_json() {
    local spec path load bytes out="[]"
    for spec in $_AIB_BUDGET_FILES; do
        path="${spec%%:*}"; load="${spec#*:}"
        [ -f "$path" ] || continue
        bytes=$(wc -c < "$path" | tr -d ' ')
        out=$(jq -c --arg p "$path" --arg l "$load" --argjson b "$bytes" '. + [{path:$p, bytes:$b, load:$l}]' <<<"$out")
    done
    # 1.9.0: Claude auto memory loads the first 200 lines (at most 25KB) of this
    # project's MEMORY.md at every start, outside the barrack and unseen by Codex.
    local mem state
    if declare -F _aib_claude_memory_file >/dev/null && mem="$(_aib_claude_memory_file . 2>/dev/null)"; then
        read -r state _ <<<"$(_aib_claude_memory_state .)"
        if [ "$state" = true ]; then
            bytes=$(_aib_claude_memory_loaded_bytes "$mem")
            case "$mem" in "$HOME"/*) path="~${mem#"$HOME"}" ;; *) path="$mem" ;; esac
            out=$(jq -c --arg p "$path" --argjson b "$bytes" '. + [{path:$p, bytes:$b, load:"auto:claude", outside:true}]' <<<"$out")
        fi
    fi
    printf '%s\n' "$out"
}

# --- What the SessionStart hook adds (1.18) ---------------------------------------
# _aib_hook_measured: the hook's text goes through unchanged (stdin → stdout), and its size
# is kept for `aib context budget`. Several starts may do so at once: each one replaces the
# number whole. Nothing here fails a start: when the copy is not whole (a full disk) or the
# reader stops early, the text goes on as far as it is wanted and only the number is missing.
# A compaction and Codex's own hook do not come through here.
_AIB_HOOK_BYTES_FILE="sessions/.live/hook-start.bytes"
_aib_hook_measured() {
    local copy n="" tmp
    # Whoever writes the text may finish its work, also when nobody reads it to the end.
    copy="$(mktemp 2>/dev/null)" || { cat 2>/dev/null || cat > /dev/null 2>&1 || true; return 0; }
    if tee "$copy" 2>/dev/null; then n="$(wc -c 2>/dev/null < "$copy" | tr -d ' ')" || n=""
    else cat > /dev/null 2>&1 || true; fi
    rm -f "$copy" 2>/dev/null || true
    [[ "$n" =~ ^[1-9][0-9]*$ ]] && [ -d sessions/.live ] && [ ! -d "$_AIB_HOOK_BYTES_FILE" ] || return 0
    tmp="$(mktemp sessions/.live/.hook-start.XXXXXX 2>/dev/null)" || return 0
    { printf '%s\n' "$n" > "$tmp" && mv -f "$tmp" "$_AIB_HOOK_BYTES_FILE"; } 2>/dev/null || rm -f "$tmp" 2>/dev/null || true
    return 0
}

# _budget_hook_bytes: the size of the last start's text, null when there is no record.
_budget_hook_bytes() {
    local n=""
    [ ! -f "$_AIB_HOOK_BYTES_FILE" ] || read -r n < "$_AIB_HOOK_BYTES_FILE" 2>/dev/null || true
    if [[ "$n" =~ ^[1-9][0-9]*$ ]]; then echo "$n"; else echo null; fi
}

_AIB_TAB="$(printf '\t')"

# _md_bullets <file>: "<line>\t<bytes>\t<text>" for each top-level "- " bullet outside
# fenced code blocks and HTML comments (an example in a fence is not a rule). The
# Markdown state is bin/aib's md_skip (_AIB_MD_AWK).
_md_bullets() {
    [ -f "$1" ] || return 0
    LC_ALL=C awk "${_AIB_MD_AWK:?}"'
        { if (md_skip()) next }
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

# _md_rows <file>: "<bytes>\t<line>\t<first cell>" for each table row (header and separator skipped).
_md_rows() {
    LC_ALL=C awk '
        /^\|/ { rows++
                if (rows == 1 || $0 ~ /^\|[ :|-]+$/) next
                split($0, col, "|"); t = col[2]; gsub(/^ +| +$/, "", t)
                printf "%d\t%d\t%s\n", length($0), NR, t }' "$1"
}

# _budget_top_rows <file> <n>: [{line, bytes, topic}] of the longest table rows.
_budget_top_rows() {
    [ -f "$1" ] || { echo '[]'; return 0; }
    _md_rows "$1" | sort -t "$_AIB_TAB" -k1,1nr -k2,2n | _first_n "$2" \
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

# --- wiki/Index.md ceiling (1.18) -------------------------------------------------
# Every session reads the Index too, and it grows by the history kept in its rows. Half
# the RULES.md ceiling. `aib context budget` says so and that is all: nothing is stopped,
# and `aib wiki lint` does not count it (some barracks use lint as their check command).
_AIB_INDEX_MAX_BYTES_DEFAULT=16384
_AIB_INDEX_ROW_BYTES=600

# _index_budget_json: {bytes, max, over, rows_over_600} for ./wiki/Index.md.
_index_budget_json() {
    local f=wiki/Index.md bytes=0 rows=0 max="${AIB_INDEX_MAX_BYTES:-$_AIB_INDEX_MAX_BYTES_DEFAULT}"
    [[ "$max" =~ ^[0-9]+$ ]] || max="$_AIB_INDEX_MAX_BYTES_DEFAULT"
    if [ -f "$f" ]; then
        bytes=$(wc -c < "$f" | tr -d ' ')
        rows=$(_md_rows "$f" | awk -v lim="$_AIB_INDEX_ROW_BYTES" '$1 + 0 > lim + 0 { n++ } END { print n + 0 }')
    fi
    jq -c -n --argjson b "$bytes" --arg m "$max" --argjson r "$rows" \
        '{bytes: $b, max: ($m | tonumber), over: ($b > ($m | tonumber)), rows_over_600: $r}'
}

_budget_json() {
    local files
    files=$(_budget_files_json)
    jq -c -n --argjson files "$files" --argjson rb "$(_rules_budget_json 5)" \
        --argjson rt "$(_budget_top_bullets RULES.md 5)" --argjson ro "$(_budget_over RULES.md 600)" \
        --argjson it "$(_budget_top_rows wiki/Index.md 3)" --argjson hb "$(_budget_hook_bytes)" \
        --argjson ib "$(_index_budget_json)" '
        def total(c): [$files[] | select(.load == "protocol" or .load == ("auto:" + c)) | .bytes] | add // 0;
        def hasauto(c): any($files[]; .load == ("auto:" + c));
        {schema: 1, files: $files, total: ([$files[].bytes] | add // 0),
         clients: {claude: (if hasauto("claude") then total("claude") else 0 end),
                   codex: (if hasauto("codex") then total("codex") else 0 end)},
         hook: "unmeasured", hook_bytes: $hb,
         rules_top: $rt, rules_over_600: $ro, index_top: $it, rules_budget: $rb, index_budget: $ib}'
}

_budget_text() {
    jq -r '
        "Always-loaded context (bytes, before any work):",
        (.files[] | "  \(.bytes|tostring|.+"        "|.[0:8]) \(.path)  [\(.load)]"),
        "  claude total: \(.clients.claude)   codex total: \(.clients.codex)   (+ SessionStart hook output"
          + (if .hook_bytes then ": \(.hook_bytes) at the last start)" else ", not measured)" end),
        "RULES.md \(.rules_budget.bytes) / \(.rules_budget.max) bytes"
          + (if .rules_budget.over then " — over by \(.rules_budget.bytes - .rules_budget.max): retire a rule into RULES.archive.md when you add one" else "" end),
        "RULES bullets to review first (oldest review or written date):",
        (.rules_budget.oldest[] | "  RULES.md:\(.line)  \(.date // "날짜 없음")  [\(.from)]  \(.bytes) bytes"),
        "Longest RULES bullets (\(.rules_over_600) over 600 bytes):",
        (.rules_top[] | "  RULES.md:\(.line)  \(.bytes) bytes"),
        "wiki/Index.md \(.index_budget.bytes) / \(.index_budget.max) bytes"
          + (if .index_budget.over then " — over by \(.index_budget.bytes - .index_budget.max): 긴 이력은 토픽으로 옮기고 행은 600바이트 안으로" else "" end),
        "Longest wiki/Index.md rows (\(.index_budget.rows_over_600) over 600 bytes):",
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
# 1.12: does a rule say when it applies? A rule with no condition is the kind people
# settle by authority when two rules disagree (scaling-agents report, 2026-12-15).
# Advisory: a "조건: … / 행동: …" text answers by its 조건 part; other text by a
# condition word (…할 때, …면, 경우, 전에·후에, …에서, when, if, before…).
_RULES_COND_JQ='
def aib_cond_none: test("^[(（]?(없음|없다|해당 ?없음|항상|언제나|always|none|n/?a|-)?[)）]?$"; "i");
def aib_has_condition:
  if test("^\\s*(조건|condition|when)\\s*:"; "i")
  then (capture("^\\s*(?:조건|condition|when)\\s*:\\s*(?<c>[^/]*)"; "i").c | gsub("^\\s+|\\s+$"; "") | aib_cond_none | not)
  else test("때|경우|전에|전엔|후에|뒤에|다음에|마다|동안|중에|에서|면[ ,.]|면$|시에|\\s시[ ,]|(?i:\\b(when|whenever|if|unless|before|after|while|during|once|until)\\b)")
  end;
def aib_candidate_has_condition:
  if (.condition // "") != "" then (.condition | gsub("^\\s+|\\s+$"; "") | aib_cond_none | not)
  else (.rule | aib_has_condition) end;'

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
        --argjson rb "$(_rules_budget_json 1)" --arg text "$text" "$_RULES_COND_JQ"'
        .max_score as $m
        | {schema: 1, bytes: $b, over_limit: ($b > $lim), no_condition: ($text | aib_has_condition | not),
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
        (if .no_condition then "warn: 적용 조건이 안 보입니다 — \"…할 때\"·\"…에서\"처럼 언제 따르는지 붙이면 다른 규칙과 부딪힐 때 가리기 쉽습니다" else empty end),
        (if .budget.over then "warn: RULES.md가 상한을 넘습니다(지금 \(.budget.bytes) + 새 \(.bytes) + 줄바꿈 1 = \(.budget.after) > \(.budget.max) bytes) — 넣으려면 은퇴할 규칙 하나를 함께 검토하세요"
             + (if .budget.retire then ": RULES.md:\(.budget.retire.line) (\(.budget.retire.date // "날짜 없음"), \(.budget.retire.from))" else "" end)
         else empty end),
        (if (.similar|length) == 0 then "유사 항목 없음 — 새 항목으로 추가해도 됩니다"
         else "비슷한 기존 항목 (적용 조건과 의미가 같으면 새 bullet 대신 합치세요):",
              (.similar[] | "  RULES.md:\(.line)  similarity=\(.similarity)  \(.text[0:80])") end)' <<<"$out"
}

# --- aib rules candidates | adopt | dismiss (1.9.0) ------------------------------
# A correction recorded in two sessions (## Corrections, a gist) becomes a rule
# candidate; the user adopts it into RULES.md Learned or dismisses it. Pairing is
# in scripts/rules-review.pl. Decisions stay on this machine (the folder ignores
# itself); an adopted rule cites its sessions, which closes its candidate anywhere.
_AIB_REVIEW_DIR="sessions/.rules-review"

_rules_review_script() { echo "$(dirname "$TEMPLATE_DIR")/scripts/rules-review.pl"; }

_rules_candidates_json() {
    local perl="${AIB_PERL:-perl}" aliases="" rules="" dec="" out f min=()
    local files=()
    [ -f wiki/Aliases.md ] && aliases="wiki/Aliases.md"
    [ -f RULES.md ] && rules="RULES.md"
    [ -f "$_AIB_REVIEW_DIR/decisions.jsonl" ] && dec="$_AIB_REVIEW_DIR/decisions.jsonl"
    [[ "${AIB_REPEAT_MIN:-}" =~ ^(0(\.[0-9]+)?|1(\.0+)?)$ ]] && min=(--min "$AIB_REPEAT_MIN")
    # Only files with a bullet under ## Corrections (one awk over all files; the
    # Perl side parses those properly). Keeps SessionStart fast in old barracks.
    while IFS= read -r f; do [ -f "$f" ] && [ ! -L "$f" ] && files+=("$f"); done < <(
        _rules_files_with_corrections)
    out=$("$perl" "$(_rules_review_script)" --rules "$rules" --aliases "$aliases" --decisions "$dec" \
              ${min[@]+"${min[@]}"} -- ${files[@]+"${files[@]}"}) || return 3
    jq -c --argjson rb "$(_rules_budget_json 1)" --argjson lim "$_RULES_CHECK_LIMIT_BYTES" "$_RULES_COND_JQ"'
        . + {rules_budget: $rb}
        | .candidates |= map(. + {bytes: (.rule | utf8bytelength), over_limit: ((.rule | utf8bytelength) > $lim),
                                  no_condition: (aib_candidate_has_condition | not)})' <<<"$out"
}

_rules_files_with_corrections() {
    local f sid files=()
    # Before awk opens them: behind a link there may be something that never ends, and a name
    # with a line break would come back as two.
    for f in sessions/*.md; do
        sid="${f##*/}"
        [ -f "$f" ] && [ ! -L "$f" ] && _aib_valid_sid "${sid%.md}" && files+=("$f")
    done
    [ "${#files[@]}" -gt 0 ] || return 0
    awk 'FNR == 1 { s = 0 }
         /^## / { s = ($0 ~ /^## Corrections[[:space:]]*$/) }
         s && /^[[:space:]]*[-*][[:space:]]/ { print FILENAME; nextfile }' "${files[@]}" 2>/dev/null || true
}

_rules_candidate() {  # <json> <id> → the candidate, or nothing
    jq -c --arg id "$2" '.candidates[] | select(.id == $id)' <<<"$1"
}

_rules_review_record() {  # <action> <candidate json> <text>
    mkdir -p "$_AIB_REVIEW_DIR" || return 1
    [ -f "$_AIB_REVIEW_DIR/.gitignore" ] || printf '*\n' > "$_AIB_REVIEW_DIR/.gitignore"
    jq -cn --arg at "$(date '+%Y-%m-%dT%H:%M')" --arg action "$1" --argjson c "$2" --arg text "$3" \
        '{at: $at, action: $action, id: $c.id, kind: $c.kind, text: $text, corrections: [$c.sources[].key]}' \
        >> "$_AIB_REVIEW_DIR/decisions.jsonl"
}

_rules_candidates_text() {
    jq -r '
        def kind: if .kind == "ineffective" then "규칙이 있는데도 반복"
                  elif .kind == "conflict" then "반대 방향 — 바뀐 것인지 예외인지 확인" else "반복" end;
        "규칙 후보 \(.candidates | length)건 (세션 \(.scanned.with_corrections)개의 교정 \(.scanned.corrections)건 중 미결 \(.scanned.open)건)",
        (.candidates[] |
            "",
            "  \(.id)  [\(kind)]  \(.rule)",
            (.sources[] | "      근거: \(.date) \(.client)  \(.sid):\(.line)  \(.text)"),
            (.similar_rules[] | "      비슷한 규칙: RULES.md:\(.line) (\(.similarity))  \(.text[0:80])"),
            (if .over_limit then "      warn: \(.bytes) bytes > 600 — 채택할 때 --text로 줄이세요" else empty end),
            (if .no_condition then "      warn: 적용 조건이 안 보입니다 — 채택할 때 --text로 언제 따르는지 붙이세요" else empty end)),
        (if (.candidates | length) > 0 then
            "", "채택: aib rules adopt <id> [--text \"…\"]   기각: aib rules dismiss <id> --once|--reject",
            "(adopt는 RULES.md Learned에만 씁니다. Must Always/Never로 옮기는 것은 사용자가 정합니다.)"
         else empty end),
        (if .rules_budget.over then "warn: RULES.md \(.rules_budget.bytes) > \(.rules_budget.max) bytes — 채택하려면 은퇴할 규칙을 먼저 정리하세요" else empty end)' <<<"$1"
}

cmd_rules_candidates() {
    local json=false out
    while [ $# -gt 0 ]; do
        case "$1" in
            -h|--help) echo "Usage: aib rules candidates [--json]  Corrections given in two sessions, to adopt as a rule or dismiss"; return 0 ;;
            --json) json=true ;;
            *) log_err "Unknown option: $1"; return 1 ;;
        esac
        shift
    done
    _aib_is_barrack . || { log_err "Not a barrack (no agent.yaml here): run inside a barrack"; return 1; }
    out=$(_rules_candidates_json) || { log_err "rules candidates: search failed (perl: ${AIB_PERL:-perl})"; return 3; }
    if $json; then printf '%s\n' "$out"; else _rules_candidates_text "$out"; fi
}

cmd_rules_adopt() {
    local id="" text="" have_text=false force=false json=false out cand sources line check rb lock
    while [ $# -gt 0 ]; do
        case "$1" in
            -h|--help) echo "Usage: aib rules adopt <id> [--text \"<rule>\"] [--force] [--json]  Add a candidate to RULES.md Learned"; return 0 ;;
            --text)  [ $# -ge 2 ] || { log_err "--text needs a value"; return 1; }; text="$2"; have_text=true; shift ;;
            --force) force=true ;;
            --json)  json=true ;;
            -*)      log_err "Unknown option: $1"; return 1 ;;
            *)       [ -z "$id" ] || { log_err "one candidate id at a time"; return 1; }; id="$1" ;;
        esac
        shift
    done
    [ -n "$id" ] || { log_err "Usage: aib rules adopt <id> [--text \"<rule>\"] [--force] [--json]"; return 1; }
    _aib_is_barrack . || { log_err "Not a barrack (no agent.yaml here): run inside a barrack"; return 1; }
    out=$(_rules_candidates_json) || { log_err "rules adopt: search failed (perl: ${AIB_PERL:-perl})"; return 3; }
    cand=$(_rules_candidate "$out" "$id")
    [ -n "$cand" ] || { log_err "No candidate $id (aib rules candidates)"; return 1; }
    $have_text || text=$(jq -r .rule <<<"$cand")
    text=$(printf '%s' "$text" | tr '\n\r' '  ' | sed 's/^ *//; s/ *$//')
    [ -n "$text" ] || { log_err "The rule text is empty"; return 1; }
    sources=$(jq -r '[.sources[].sid] | reduce .[] as $s ([]; if index([$s]) then . else . + [$s] end) | join(", ")' <<<"$cand")
    line="[$(date +%F)] ${text} — source: ${sources}"
    check=$(_rules_check_json "$text" 3) || return $?
    rb=$(_rules_budget_json 1)
    local bytes after over_limit over_budget
    bytes=$(printf '%s' "$text" | wc -c | tr -d ' ')
    after=$(( $(jq .bytes <<<"$rb") + $(printf -- '- %s\n' "$line" | wc -c | tr -d ' ') ))
    over_limit=$([ "$bytes" -gt "$_RULES_CHECK_LIMIT_BYTES" ] && echo true || echo false)
    over_budget=$([ "$after" -gt "$(jq .max <<<"$rb")" ] && echo true || echo false)
    if ! $force; then
        if $over_limit; then log_err "${bytes} bytes > ${_RULES_CHECK_LIMIT_BYTES}: shorten it with --text (details go to a wiki topic), or --force"; return 1; fi
        if $over_budget; then
            log_err "RULES.md would be ${after} > $(jq .max <<<"$rb") bytes: retire a rule into RULES.archive.md first$(jq -r '.oldest[0] | if . then " (oldest: RULES.md:\(.line))" else "" end' <<<"$rb"), or --force"
            return 1
        fi
    fi
    lock="$_AIB_REVIEW_DIR/.lock"
    mkdir -p "$_AIB_REVIEW_DIR" || return 1
    [ -f "$_AIB_REVIEW_DIR/.gitignore" ] || printf '*\n' > "$_AIB_REVIEW_DIR/.gitignore"
    mkdir "$lock" 2>/dev/null || { log_err "Another rules adopt is running ($lock)"; return 1; }
    if ! "${AIB_PERL:-perl}" "$(_rules_review_script)" --append-learned RULES.md --line "$line"; then
        rmdir "$lock" 2>/dev/null; log_err "Could not write RULES.md"; return 1
    fi
    _rules_review_record adopt "$cand" "$text" || log_warn "RULES.md updated, but the decision was not recorded"
    rmdir "$lock" 2>/dev/null || true
    if $json; then
        jq -cn --arg id "$id" --arg line "- $line" --argjson check "$check" --argjson after "$after" \
            '{schema: 1, action: "adopt", id: $id, line: $line, similar: $check.similar, rules_bytes: $after}'
        return 0
    fi
    log_ok "RULES.md Learned: - $line"
    jq -r '.similar[] | "  비슷한 기존 규칙: RULES.md:\(.line) (\(.similarity))  \(.text[0:80]) — 합치거나 하나를 은퇴시킬지 검토하세요"' <<<"$check" >&2
}

cmd_rules_dismiss() {
    local id="" mode="" json=false out cand
    while [ $# -gt 0 ]; do
        case "$1" in
            -h|--help) echo "Usage: aib rules dismiss <id> --once|--reject [--json]  --once: not this time; --reject: never this rule"; return 0 ;;
            --once)   mode=once ;;
            --reject) mode=reject ;;
            --json)   json=true ;;
            -*)       log_err "Unknown option: $1"; return 1 ;;
            *)        [ -z "$id" ] || { log_err "one candidate id at a time"; return 1; }; id="$1" ;;
        esac
        shift
    done
    [ -n "$id" ] && [ -n "$mode" ] || { log_err "Usage: aib rules dismiss <id> --once|--reject [--json]"; return 1; }
    _aib_is_barrack . || { log_err "Not a barrack (no agent.yaml here): run inside a barrack"; return 1; }
    out=$(_rules_candidates_json) || { log_err "rules dismiss: search failed (perl: ${AIB_PERL:-perl})"; return 3; }
    cand=$(_rules_candidate "$out" "$id")
    [ -n "$cand" ] || { log_err "No candidate $id (aib rules candidates)"; return 1; }
    _rules_review_record "$mode" "$cand" "$(jq -r .rule <<<"$cand")" || { log_err "Could not record the decision"; return 1; }
    if $json; then jq -cn --arg id "$id" --arg m "$mode" '{schema: 1, action: $m, id: $id}'; return 0; fi
    if [ "$mode" = once ]; then log_ok "Dismissed $id this time: these corrections no longer count (new ones can raise it again)"
    else log_ok "Rejected $id: a candidate like it will not be raised again on this machine"; fi
}

# [AIB REPEAT] at SessionStart (Claude stdout, Codex JSON): at most two lines.
# Silent when there is nothing, or when the search cannot run.
_aib_repeat_report() {
    local out
    [ -f "$(_rules_review_script)" ] || return 0
    out=$(_rules_candidates_json 2>/dev/null) || return 0
    jq -r '
        .candidates as $c | ($c | length) as $n | select($n > 0)
        | def who: [.sources[] | "\(.date[5:]) \(.client)"] | .[0:3] | join(", ");
          def why: if .kind == "ineffective" then " — 규칙이 있는데도 반복(RULES.md:\(.similar_rules[0].line))"
                   elif .kind == "conflict" then " — 반대 방향: 바뀐 것인지 예외인지 확인" else "" end;
        "[AIB REPEAT] 규칙 후보 \($n)건: \($c[0].rule[0:80]) (\($c[0] | who))\($c[0] | why) — 사용자에게 채택 여부를 묻는다 (aib rules candidates)",
        (if $n > 1 then "[AIB REPEAT] 그 밖에: \([$c[1:4][] | .rule[0:40]] | join(" · "))\(if $n > 4 then " 외 \($n - 4)건" else "" end)" else empty end)' <<<"$out" 2>/dev/null || true
}
