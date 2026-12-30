#!/usr/bin/env bash
# aib usage, second part (aib 1.21): a copy of the records in a folder of the user's choice
# and back, and how large a conversation is. Sourced by scripts/usage.sh.

_AIB_USAGE_TAIL=8388608   # how much of the end of a transcript is read for its last request

# _aib_usage_export <folder>: one file per machine, replaced as a whole. The machine is a
# random number: a computer's name is often a person's. What the copy has and this machine
# has not (deleted, or damaged since) stays in it.
_aib_usage_export() {
    local to="$1" id="" tmp old=/dev/null
    [ -d "$to" ] && [ -w "$to" ] || return 1
    if [ -f "$AIB_USAGE_DIR/.machine" ]; then read -r id < "$AIB_USAGE_DIR/.machine" || true; fi
    if ! [[ "$id" =~ ^[0-9a-f]{12}$ ]]; then
        id="$(od -An -N6 -tx1 /dev/urandom | tr -d ' \n')"; (umask 077; rm -f "$AIB_USAGE_DIR/.machine"; echo "$id" > "$AIB_USAGE_DIR/.machine") || return 1
    fi
    if [ -e "$to/aib-usage-$id.jsonl" ]; then old="$to/aib-usage-$id.jsonl"; cat "$old" >/dev/null 2>&1 || return 1; fi
    tmp="$(mktemp "$to/.aib-usage.XXXXXX" 2>/dev/null)" || return 1
    if { _aib_usage_records; echo; cat "$old"; } | jq -nRc 'reduce (inputs | fromjson? | select(type == "object" and .schema == 1)) as $r ({};
            "\($r.client)/\($r.key)" as $k | if .[$k] != null and (.[$k].size | numbers // 0) >= ($r.size | numbers // 0) then . else .[$k] = $r end) | .[]' > "$tmp" 2>/dev/null && mv -f "$tmp" "$to/aib-usage-$id.jsonl"; then
        printf '%s\n' "$to/aib-usage-$id.jsonl"
    else rm -f "$tmp"; return 1; fi
}

# The folder of the daily copy, or nothing.
_aib_usage_export_to() { local f="$AIB_USAGE_DIR/.export" to=""; if [ -f "$f" ] && [ ! -L "$f" ]; then IFS= read -r to < "$f" || true; fi; printf '%s' "$to"; }

# _aib_usage_import <file>: records that are not here yet, or longer than the one here (the
# same conversation went on), under the name they had, so nothing is counted twice. The file may be anybody's: only names,
# numbers and the folder are taken, and no name leads out of the records folder.
_aib_usage_import() {
    local n=0 had=0 key rec dest tmp list
    (umask 077; mkdir -p "$AIB_USAGE_DIR") && chmod 700 "$AIB_USAGE_DIR" || return 1
    list="$(mktemp "$AIB_USAGE_DIR/.import.XXXXXX")" || return 1
    _aib_usage_import_list "$1" > "$list" || { rm -f "$list"; return 1; }
    while IFS=$'\t' read -r key rec; do
        [ "$key" != - ] || { had=$((had + 1)); continue; }
        dest="$AIB_USAGE_DIR/$key.json"
        [ -d "${dest%/*}" ] || (umask 077; mkdir -p "${dest%/*}") || { rm -f "$list"; return 1; }
        tmp="$(mktemp "${dest%/*}/.in.XXXXXX")" || { rm -f "$list"; return 1; }
        printf '%s\n' "$rec" > "$tmp" && mv -f "$tmp" "$dest" || { rm -f "$tmp" "$list"; return 1; }
        n=$((n + 1))
    done < "$list"
    rm -f "$list"
    echo "가져온 기록 ${n}개, 이미 있던 기록 ${had}개"
}

# _aib_usage_import_list <file>: "<client>/<key>\t<record>" to write, "-" for one that is here.
_aib_usage_import_list() {
    jq -nRr -L "$_AIB_USAGE_SCRIPTS" --slurpfile have <(_aib_usage_records | jq -Rc 'fromjson? | select(type == "object" and .schema == 1) | {("\(.client)/\(.key)"): .size}' | jq -sc 'add // {}') 'include "usage-common";
        reduce (inputs | fromjson? | select(type == "object" and .schema == 1 and (.client == "claude" or .client == "codex") and (.rows | type) == "array")
        | select((.key | type) == "string" and (.key | test("[[:cntrl:]\\\\]") | not) and (.key | length) < 400
                 and all(.key | split("/")[]; . != "" and (startswith(".") | not)))) as $r ({};
            "\($r.client)/\($r.key)" as $k | if .[$k] != null and (.[$k].size | num) >= ($r.size | num) then . else .[$k] = $r end) | .[]
        | $have[0]["\(.client)/\(.key)"] as $size | if $size != null and ($size | num) >= (.size | num) then "-" else "\(.client)/\(.key)\t" + ({schema: 1, client, key, size: (.size | num), mtime: (.mtime | tostring | if test("^[0-9.]+$") then . else "0" end), cwd: (.cwd | text),
            rows: [.rows[] | select(type == "object") | with_entries(select((.key | test("^[a-z0-9_]{1,24}$")) and (.value | type) == "number" and .value >= 0)) + {day: (if (.day | text // "") | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}$") then .day else "unknown" end),
                who: (.who as $w | if any("sub", "verify", "council"; . == $w) then $w else "main" end), model: (.model | ident)}]} | tojson) end' < "$1" 2>/dev/null
}

# _aib_usage_conversation <session id>: {context, last_at, idle_seconds, lifetime_seconds,
# cache} of its Claude conversation, or null: not known, or compacted since.
_aib_usage_conversation() {
    local sid="$1" conv f="" src="" out
    conv="$(jq -r '.conversation // empty' "sessions/.live/$sid.status" 2>/dev/null)" || conv=""
    if [ -z "$conv" ] && [ -d "${AIB_ARCHIVE_DIR:-/nonexistent}/.state" ]; then
        f="$(grep -lwF -- "$sid" "$AIB_ARCHIVE_DIR/.state/"* 2>/dev/null </dev/null)" || f=""
        case "$f" in ""|*$'\n'*) ;; *) conv="${f##*/}" ;; esac
    fi
    [[ "$conv" =~ ^[0-9a-fA-F-]{36}$ ]] || { echo null; return 0; }
    for f in "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/projects/"*/"$conv.jsonl"; do [ -f "$f" ] && src="$f"; done
    [ -n "$src" ] || { echo null; return 0; }
    out="$(tail -c "$_AIB_USAGE_TAIL" "$src" 2>/dev/null | { LC_ALL=C grep -aF -e '"assistant"' -e compact_boundary || true; } \
        | jq -nRc -L "$_AIB_USAGE_SCRIPTS" 'include "usage-common";
            reduce (inputs | fromjson? | select(type == "object" and .isSidechain != true)) as $r (null;
                if $r.type == "system" and $r.subtype == "compact_boundary" then null
                elif $r.type == "assistant" and ($r.message | type) == "object" and $r.message.model != "<synthetic>" then
                    ($r.message.usage | obj) as $u | ($u.cache_creation | obj) as $c
                    | (($u.input_tokens | num) + ($u.cache_read_input_tokens | num) + ($u.cache_creation_input_tokens | num)) as $ctx
                    | if $ctx == 0 then . else {context: $ctx, t: ($r.timestamp | epoch), ttl: (if ($c.ephemeral_1h_input_tokens | num) > 0 and ($c.ephemeral_5m_input_tokens | num) > 0 then null   # both: which part is gone is not known
                        elif ($c.ephemeral_1h_input_tokens | num) > 0 then 3600
                        elif ($c.ephemeral_5m_input_tokens | num) > 0 then 300
                        elif ($u.cache_read_input_tokens | num) > 0 then .ttl else null end)} end
                else . end)
            | if . == null or .t == null then null else ([now - .t, 0] | max | floor) as $idle
                | {context, last_at: (.t | todate), idle_seconds: $idle, lifetime_seconds: .ttl,
                   cache: (if .ttl == null then "unknown" elif $idle > .ttl then "expired" else "warm" end)} end' 2>/dev/null)" && [ -n "$out" ] || out=null
    printf '%s\n' "$out"
}

_AIB_USAGE_CONVERSATION_TEXT='select(. != null)
    | (if .idle_seconds < 3600 then "\(.idle_seconds / 60 | floor)분" elif .idle_seconds < 172800 then "\(.idle_seconds / 3600 | floor)시간" else "\(.idle_seconds / 86400 | floor)일" end) as $ago
    | (if .context >= 1000000 then "\(.context / 10000 | round / 100)M" else "\(.context / 100 | round / 10)K" end) as $c
    | (if .lifetime_seconds == 3600 then "1시간" else "5분" end) as $l
    | "이전 대화: 문맥 \($c) · 마지막 요청 \($ago) 전" + (if .cache == "expired" then " · 캐시 수명(\($l))이 지남: 그 대화를 다시 열면 이만큼 다시 씀" elif .cache == "warm" then " · 캐시 수명(\($l)) 안" else "" end)'
