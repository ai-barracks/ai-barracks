#!/usr/bin/env bash
# aib usage (aib 1.19): tokens per barrack, day, model and main/sub, from the transcripts that
# Claude Code and Codex keep on this machine. No model call, nothing leaves the machine.
#
#   aib usage [--days N] [--all] [--json]
#   aib usage --export <folder> [--daily] | --export off | --import <file>
#
# Claude Code deletes transcripts after about 30 days. So every transcript gets one small record
# in ~/.aib/usage (numbers, model names, the folder; no text), written when `aib usage` runs and
# once a day from a session start, in the background (off: aib defaults set usage off, or
# AIB_USAGE=off). A record stays when its transcript is gone. Sourced by bin/aib.

AIB_USAGE_DIR="${AIB_USAGE_DIR:-$HOME/.aib/usage}"
_AIB_USAGE_DAYS=14
_AIB_USAGE_SCRIPTS="$(dirname "$TEMPLATE_DIR")/scripts"

[ ! -r "$_AIB_USAGE_SCRIPTS/usage-more.sh" ] || source "$_AIB_USAGE_SCRIPTS/usage-more.sh"

# Transcripts on disk: client, key, size, mtime (with fractions), path. A name with a tab or a
# line break does not come out as five fields and is dropped. What find could not open is one
# line more, which no record will ever match: it stays unread. GNU stat is asked first: `-f`
# means something else there and prints to stdout.
_aib_usage_sources() {
    local claude="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/projects" codex="${CODEX_HOME:-$HOME/.codex}/sessions" fmt=(-f '%z%t%Fm%t%N')
    stat -c %s / >/dev/null 2>&1 && fmt=(-c $'%s\t%.9Y\t%n')
    [ ! -d "$claude" ] || { find "$claude/" -mindepth 2 -type f -name '*.jsonl' -exec stat "${fmt[@]}" {} + 2>/dev/null || echo '!'; } | _aib_usage_keys claude "$claude"
    [ ! -d "$codex" ] || { find "$codex/" -type f -name '*.jsonl' -exec stat "${fmt[@]}" {} + 2>/dev/null || echo '!'
        find "$codex/" -type f -name '*.jsonl.zst' -exec stat "${fmt[@]}" {} + 2>/dev/null || echo '!'; } | _aib_usage_keys codex "$codex"
    return 0
}
_aib_usage_keys() {   # <client> <root>; a rollout that is there both plain and compressed counts once, plain
    ROOT="$2/" LC_ALL=C awk -F'\t' -v OFS='\t' -v c="$1" -v now="$(date +%s)" 'BEGIN { root = ENVIRON["ROOT"] }
        $0 == "!" { if (!seen["?"]++) print c, "?", 0, now, "?"; next }
        NF == 3 && $1 ~ /^[0-9]+$/ && $2 ~ /^[0-9]+(\.[0-9]+)?$/ {
            i = index($3, root); if (i != 1) next
            key = substr($3, length(root) + 1); sub(/^\/+/, "", key); sub(/\.jsonl(\.zst)?$/, "", key)
            if (c == "claude" && split(key, part, "/") != 2 && key !~ /\/subagents\//) next
            if (!seen[key]++) print c, key, $1, $2, $3
        }'
}

_aib_usage_records() { [ ! -d "$AIB_USAGE_DIR" ] || find "$AIB_USAGE_DIR/" -type f -name '*.json' -exec cat {} + 2>/dev/null; }

# _aib_usage_pending < sources: those without a record of their present size and time.
_aib_usage_pending() {
    awk -F'\t' 'NR == FNR { have[$1 FS $2] = $3 FS $4; next } have[$1 FS $2] != $3 FS $4' \
        <(_aib_usage_records | jq -Rr 'fromjson? | select(.schema == 1) | "\(.client)\t\(.key)\t\(.size)\t\(.mtime)"'; echo) -
}

# _aib_usage_collect <how many at once> <file>: read what changed; <file> gets what could not be.
_aib_usage_collect() {
    local all pending n
    (umask 077; mkdir -p "$AIB_USAGE_DIR") && chmod 700 "$AIB_USAGE_DIR" || { log_err "Cannot write $AIB_USAGE_DIR"; return 1; }
    all="$(_aib_usage_sources)"
    pending="$([ -z "$all" ] || _aib_usage_pending <<<"$all")"
    if [ -n "$pending" ]; then
        n="$(wc -l <<<"$pending" | tr -d ' ')"
        [ "$n" -lt 100 ] || echo "대화 기록 ${n}개를 읽는 중입니다. 다음부터는 바뀐 것만 읽습니다." >&2
        tr '\t\n' '\0\0' <<<"$pending" | xargs -0 -n 5 -P "$1" /bin/bash "$_AIB_USAGE_SCRIPTS/usage-scan.sh" "$AIB_USAGE_DIR" 2>/dev/null || true
        pending="$(_aib_usage_pending <<<"$pending")"
    fi
    printf '%s' "$pending" > "$2"
}

# The daily run itself: collect, then the copy outside this machine if there is one.
_aib_usage_background() {
    local to
    _aib_usage_collect 2 /dev/null || return 1
    declare -F _aib_usage_export_to >/dev/null || return 0
    to="$(_aib_usage_export_to)"; [ -z "$to" ] || _aib_usage_export "$to" >/dev/null
}

# _aib_usage_daily: from the SessionStart hook. Says nothing and never fails the start.
_aib_usage_daily() {
    local last="$AIB_USAGE_DIR/.last" today at="" tmp f detach=(nohup)
    case "${AIB_USAGE:-}" in
        off|0|false) return 0 ;;
        on|1|true) ;;
        *) f="$(_aib_defaults_file 2>/dev/null)" && { [ ! -e "$f" ] && [ ! -L "$f" ] || { [ -f "$f" ] && jq -e 'type == "object"' "$f" >/dev/null 2>&1; }; } || return 0
           [ "$(_aib_default usage 2>/dev/null)" = on ] || return 0 ;;   # a switch that cannot be read may say off
    esac
    command -v jq >/dev/null 2>&1 || return 0
    for f in usage-scan.sh usage-common.jq usage-claude.jq usage-codex.jq; do [ -r "$_AIB_USAGE_SCRIPTS/$f" ] || return 0; done
    today="$(date +%Y-%m-%d)"
    if [ -f "$last" ] && [ ! -L "$last" ]; then read -r at 2>/dev/null < "$last" || true; fi
    [ "$at" != "$today" ] || return 0
    # Marked before the run, so sessions starting together do it once. By rename: whatever has
    # the name (a link, a pipe) is replaced, never written to.
    [ ! -d "$last" ] || return 0
    tmp="$(umask 077; mkdir -p "$AIB_USAGE_DIR" 2>/dev/null && mktemp "$last.XXXXXX" 2>/dev/null)" || return 0
    echo "$today" 2>/dev/null > "$tmp" || true
    mv -f "$tmp" "$last" 2>/dev/null || { rm -f "$tmp"; return 0; }
    if [ "${AIB_USAGE_SYNC:-}" = 1 ]; then _aib_usage_background >/dev/null 2>&1 || true; return 0; fi
    # In a session of its own, as the transcript archive does: a closed pane must not kill it.
    # The whole subshell lets go of stdout: bash 3.2 keeps one waiting for the run, and the hook's
    # reader would wait with it.
    [ -x /usr/bin/perl ] && detach=(/usr/bin/perl -MPOSIX -e 'POSIX::setsid(); $SIG{HUP} = "IGNORE"; exec @ARGV or exit 127')
    (cd / && "${detach[@]}" nice -n 10 "$SCRIPT_DIR/aib" usage --collect &) </dev/null >/dev/null 2>&1 || true
}

_AIB_USAGE_TEXT_JQ='
    def h: if . >= 1e9 then "\(. / 1e7 | round / 100)B" elif . >= 1e6 then "\(. / 1e4 | round / 100)M" elif . >= 1e3 then "\(. / 100 | round / 10)K" else "\(.)" end;
    def pad($n): tostring | (" " * ([$n - length, 0] | max) // "") + .;
    def pct: . * 1000 | round / 10 | "\(.)%";
    def writes: .write_5m + .write_1h + .write_unknown;
    def who: (if .client == "claude" then "Claude" else "Codex" end) + ({sub: " 하위", verify: " 교차 확인", council: " council"}[.who] // " 메인");
    def cells: (.requests | pad(8)) + (.input | h | pad(10)) + (writes | h | pad(11)) + (.read | h | pad(11)) + (.output | h | pad(10));
    def head: "    요청   새 입력  캐시 쓰기  캐시 읽기      출력";
    {"1h": "수명 1시간", "5m": "수명 5분", mixed: "수명 5분과 1시간 섞임", unknown: "수명이 기록에 없음"} as $ttl
    | {ok: "정상", partial: "일부만 작동", off: "작동하지 않음", unknown: "판단하기에 기록이 적음"} as $state
    | "토큰 사용량 · \(.barrack.name // "이 기기 전체") · \(.period.since)부터 \(.period.days)일",
      (if (.rows | length) == 0 then "", "이 기간의 기록이 없습니다." else
        "", "캐시",
        (.cache[] | "  \(.model): \($state[.state])" + (if .reread != null then " · 5분 안에 이어진 요청 \(.samples)회에서 앞 대화의 \(.reread | pct)를 캐시로 읽음" else "" end)
            + (if .client == "claude" and .ttl != null then " · \($ttl[.ttl])" else "" end)) end),
      (if (.notices | length) > 0 then "", "알림" else empty end),
      (.notices[] | "  " + (if .id == "cache_off" then "[문제] \(.model): 캐시가 작동하지 않습니다. 요청마다 대화 대부분이 새 입력으로 들어갑니다." + (if .client == "claude" then " API 중계 서버를 쓰면 cache_control을 그대로 넘기는지, DISABLE_PROMPT_CACHING이 켜져 있는지 확인하세요." else "" end)
          elif .id == "cache_partial" then "[주의] \(.model): 앞 대화의 \(.reread | pct)만 캐시로 읽었습니다." + (if .client == "claude" then " API 중계 서버가 cache_control 일부를 지우거나, 대화 도중 앞부분(도구 목록·지침)이 자주 바뀔 수 있습니다." else "" end)
          elif .id == "usage_missing" then "[문제] \(.model): 요청 \(.requests)회 중 \(.no_usage)회는 사용량이 기록되지 않아 합계에 없습니다."
          elif .id == "ttl_unknown" then "[참고] \(.model): 캐시 수명(5분·1시간)이 기록에 없어, 쉰 뒤 다시 쓴 양을 다 가려내지 못합니다."
          elif .id == "undated" then "[참고] 요청 \(.requests)회는 날짜가 없거나 오늘보다 뒤라서 합계에 없습니다."
          else "[참고] 읽지 못한 기록: Claude \(.claude)개, Codex \(.codex)개. 합계에 없거나 예전 값입니다. Codex의 압축 기록(.zst)은 zstd가 있어야 읽습니다." end)),
      (if (.rows | length) > 0 then "", head, (.rows[] | cells + "  \(who) · \(.model)") else empty end),
      ([.rows[] | select(.client == "claude")] | (map(writes) | add // 0) as $w
        | if $w == 0 then empty else
            "", "앞부분을 캐시에서 읽지 못하고 다시 보낸 이유 (Claude, 토큰)",
            ([["idle", "캐시 수명보다 오래 쉰 뒤 다시"], ["compact", "대화를 압축한 뒤"], ["start", "대화 시작(시스템·도구·규칙)"], ["switch", "모델을 바꾼 뒤"]][] as [$k, $label]
              | (map(.[$k + "_n"]) | add) as $n | (map(.[$k + (if $k == "start" then "_fresh" else "_tokens" end)]) | add) as $t
              | select($n > 0) | ($t | h | pad(8)) + "  \($label) · \($n)회") end),
      (if .barracks != null and (.barracks | length) > 0 then "", "배럭별", head, (.barracks | sort_by(-(.input + writes + .read))[] | cells + "  \(.name // "배럭 밖") · \(who)") else empty end),
      (if (.by_day | length) > 0 then "", "날짜별 (기록이 있는 최근 14일)", head,
          (.by_day | group_by(.day) | .[-14:][] | . as $d | (reduce $d[] as $r ({}; reduce ("requests", "input", "write_5m", "write_1h", "write_unknown", "read", "output") as $k (.; .[$k] = (.[$k] // 0) + $r[$k]))) | cells + "  \($d[0].day)") else empty end)'

_aib_usage_json() {   # <days> <path of one barrack or ""> <file with what could not be read>
    local days="$1" here="$2" since barracks unread from name path
    # Calendar days, not 24 hours: a day may have 23 or 25.
    since="$(date -v-"$((days - 1))"d +%Y-%m-%d 2>/dev/null || date -d "$((days - 1)) days ago" +%Y-%m-%d)" || return 1
    from=$(( $(date +%s) - days * 86400 ))
    barracks="$(jq -r '.[] | "\(.name // (.path | split("/") | last))\t\(.path)"' "$AIB_REGISTRY" 2>/dev/null \
        | while IFS=$'\t' read -r name path; do
            jq -nc --arg n "$name" --arg p "$path" --arg r "$(cd "$path" 2>/dev/null && pwd -P || printf '%s' "$path")" '{name: $n, path: $p, real: $r}'
        done | jq -sc .)" || barracks='[]'
    # A file last written before the period has nothing in it that belongs there.
    unread="$(awk -F'\t' -v from="$((from - 86400))" '$4 >= from { n[$1]++ } END { printf "{\"claude\":%d,\"codex\":%d}", n["claude"], n["codex"] }' "$3")"
    _aib_usage_records | jq -nRc --argjson days "$days" --arg since "$since" --arg until "$(date +%Y-%m-%d)" --arg as_of "$(date '+%Y-%m-%dT%H:%M')" --argjson unread "$unread" \
        --argjson registered "$barracks" --arg here "$here" \
        '(if $here == "" then null else (first($registered[] | select(.real == $here)) // {name: ($here | split("/") | last), path: $here, real: $here}) end) as $one
         | ($registered + (if $one == null then [] else [$one] end) | unique) as $barracks
         | ($one.real) as $scope | (if $one == null then null else {name: $one.name, path: $one.path} end) as $barrack
         | '"$(cat "$_AIB_USAGE_SCRIPTS/usage-report.jq")"
}

# _aib_usage_copy <folder|off|""> <file|""> <daily>: --export and --import.
_aib_usage_copy() {
    local to="$1" from="$2" file
    declare -F _aib_usage_export >/dev/null || { log_err "aib usage: usage-more.sh is missing (reinstall aib)"; return 1; }
    if [ -n "$from" ]; then
        [ -f "$from" ] && [ -r "$from" ] || { log_err "No such file: $from"; return 1; }
        _aib_usage_import "$from" || { log_err "aib usage: could not write the records"; return 1; }
    fi
    [ -n "$to" ] || return 0
    if [ "$to" = off ]; then rm -f "$AIB_USAGE_DIR/.export" || return 1; echo "자동 내보내기를 껐습니다. 이미 내보낸 파일은 그대로 있습니다."; return 0; fi
    to="$(CDPATH='' cd -- "$to" 2>/dev/null && pwd)" || { log_err "No such folder: $1"; return 1; }
    _aib_usage_collect 4 /dev/null && file="$(_aib_usage_export "$to")" || { log_err "aib usage: could not write into $to"; return 1; }
    echo "내보냄: $file"
    echo "숫자와 모델 이름, 작업 폴더 경로가 들어 있습니다. 대화 내용은 없습니다."
    if $3; then (umask 077; rm -f "$AIB_USAGE_DIR/.export"; printf '%s\n' "$to" > "$AIB_USAGE_DIR/.export") || return 1; echo "하루 한 번, 세션을 시작할 때 다시 내보냅니다."; fi
}

cmd_usage() {
    local days="$_AIB_USAGE_DAYS" json=false all=false scope="" left out out_to rc=0 export="" import="" daily=false
    while [ $# -gt 0 ]; do
        case "$1" in
            -h|--help)
                echo "Usage: aib usage [--days N] [--all] [--json]"
                echo "  이 배럭에서 Claude Code와 Codex가 쓴 토큰: 캐시가 작동하는지, 모델·메인/하위·날짜별 합계, 캐시를 다시 쓴 이유"
                echo "  --days N  오늘까지 N일 (기본 $_AIB_USAGE_DAYS)"
                echo "  --all     이 기기의 모든 배럭과 배럭 밖 폴더"
                echo "  이 기기에 남은 대화 기록에서 숫자만 모아 $AIB_USAGE_DIR 에 둡니다. 원본이 지워져도 남습니다."
                echo "  --export <폴더> [--daily]  모은 기록을 그 폴더에 파일 하나로 (--daily: 하루 한 번 자동, 끄기: --export off)"
                echo "  --import <파일>  내보낸 기록 가져오기. 이미 있는 것은 건너뜁니다"
                echo "  세션을 시작할 때 하루 한 번 뒤에서 모읍니다. 끄기: aib defaults set usage off"
                return 0 ;;
            --days) [[ "${2:-}" =~ ^[1-9][0-9]{0,3}$ ]] || { log_err "--days needs a number of days (1-9999)"; return 1; }; days="$2"; shift ;;
            --json) json=true ;;
            --all)  all=true ;;
            --export) [ -n "${2:-}" ] || { log_err "--export needs a folder, or off"; return 1; }; export="$2"; shift ;;
            --import) [ -n "${2:-}" ] || { log_err "--import needs a file"; return 1; }; import="$2"; shift ;;
            --daily) daily=true ;;
            --collect) _aib_usage_background; return ;;   # the daily run
            *)      log_err "Unknown option: $1 (aib usage --help)"; return 1 ;;
        esac
        shift
    done
    if $daily && [ -z "$export" ]; then log_err "--daily goes with --export <folder>"; return 1; fi
    if [ -n "$export$import" ]; then _aib_usage_copy "$export" "$import" "$daily"; return; fi
    if ! $all; then
        _aib_is_barrack . || { log_err "Not a barrack (no agent.yaml here): run inside a barrack, or: aib usage --all"; return 1; }
        scope="$(pwd -P)"
    fi
    left="$(mktemp)" || return 1
    _aib_usage_collect 4 "$left" && out="$(_aib_usage_json "$days" "$scope" "$left")" && [ -n "$out" ] || rc=1
    rm -f "$left"
    [ "$rc" = 0 ] || { log_err "aib usage: could not read the records"; return 1; }
    if declare -F _aib_usage_export_to >/dev/null && out_to="$(_aib_usage_export_to)" && [ -n "$out_to" ] && [ ! -d "$out_to" ]; then
        log_warn "내보낼 폴더가 없습니다: $out_to (끄기: aib usage --export off)" >&2; fi
    if $json; then printf '%s\n' "$out"; else jq -r "$_AIB_USAGE_TEXT_JQ" <<<"$out"; fi
}
