#!/usr/bin/env bash
# aib sessions log (aib 1.18.0): append one line to a section of this session's record.
# Sourced by aib. aib stamps the time, so nobody guesses it, and writes the line without
# an ad-hoc script that could damage the record. No other byte of the file changes. When
# it is not certain which session or which place is meant, nothing is written.

_AIB_RECORDS_LOCK="sessions/.live/.records.lock"
_AIB_RECORDS_WAIT=30           # seconds a command waits for its turn
_AIB_HOOK_WAIT=0.2             # the end of a session: Claude may cut its hook off after a second
_AIB_RECORD_TRIES=20           # the file changed between reading and replacing it

_session_log_usage() {
    cat <<'EOT'
Usage: aib sessions log [--session ID] [--section Log|Decisions|Blockers|Retries] "<text>"
  Appends one line to that section (default Log) of an active session's file:
  "- [HH:MM] <text>" in Log and Retries, "- <text>" in Decisions and Blockers.
  Session: --session, else MAP_SESSION_ID, else the one of this Claude or Codex process.
  Nothing is written when that is not certain, or when the session has ended.
  A text that starts with - goes after --.
EOT
}

# --- One writer at a time ---------------------------------------------------------
# aib's own writers of session records take turns: this command, `aib check run` and the end
# of a session. The lock is the kernel's (flock) on one file per barrack that is never
# removed. bash opens it as FD 9, a short perl locks it there, and it is held as long as
# somebody has that open file: until the subshell ends, also when it is killed. So nothing
# that lives on may be started under it. (`9>&-` before a function does not help: bash 3.2
# keeps a copy that its children inherit.) The agent's own edits know no lock: compare before
# you replace (_aib_record_edit).

# _aib_records_lock <seconds>: take the lock in this subshell. 1: not in that time, 2: not here.
_aib_records_lock() {
    [ ! -L sessions ] && [ ! -L sessions/.live ] && mkdir -p sessions/.live 2>/dev/null || return 2
    # An existing link, pipe or folder is not opened: that could wait forever.
    [ ! -L "$_AIB_RECORDS_LOCK" ] && { [ -f "$_AIB_RECORDS_LOCK" ] || [ ! -e "$_AIB_RECORDS_LOCK" ]; } || return 2
    { exec 9>>"$_AIB_RECORDS_LOCK"; } 2>/dev/null || return 2
    perl -MFcntl=:flock -MErrno=EWOULDBLOCK,EINTR -MTime::HiRes=time,sleep -e '
        open(my $f, ">&=", 9) or exit 2;
        my $end = time + shift;
        until (flock($f, LOCK_EX | LOCK_NB)) {
            exit 2 unless $! == EWOULDBLOCK || $! == EINTR;
            exit 1 if time >= $end;
            sleep 0.02;
        }' "$1" 2>/dev/null
}

# _aib_records_locked <command>...: run it in its turn, with a folder of its own for copies
# in $_AIB_RECORDS_TMP that nobody else can read. Exit 1 without running it: no turn.
_aib_records_locked() (
    rc=0; _aib_records_lock "$_AIB_RECORDS_WAIT" || rc=$?
    case "$rc" in
        0) ;;
        1) log_err "Another aib command is still writing in this barrack; try again"; exit 1 ;;
        *) log_err "Cannot lock ${_AIB_RECORDS_LOCK}: not written"; exit 1 ;;
    esac
    umask 077
    rm -rf sessions/.live/.records-tmp.*      # of a command that was killed: it had the lock
    _AIB_RECORDS_TMP="$(mktemp -d sessions/.live/.records-tmp.XXXXXX)" || { log_err "Cannot write in sessions/.live"; exit 1; }
    trap 'rm -rf "$_AIB_RECORDS_TMP"' EXIT
    "$@"
)

# _aib_records_turn <command>...: for a hook. It waits a moment only, and goes on without the
# lock rather than leave a session open.
_aib_records_turn() (
    _aib_records_lock "$_AIB_HOOK_WAIT" || true
    "$@"
)

# _aib_record_swap <as read> <file> <new>: put the new copy in place, with the file's mode,
# only if the file is still as it was read. Exit 3: somebody changed it meanwhile. Compare
# and rename are one process: microseconds.
_aib_record_swap() {
    perl -C0 -e '
        my ($snap, $file, $new) = @ARGV;
        sub slurp { open(my $h, "<:raw", $_[0]) or return undef; local $/; my $t = <$h>; return $t // "" }
        my $was = slurp($snap) // exit 1;
        my @st = stat $file or exit 3;
        my $now = slurp($file) // exit 3;
        exit 3 if $now ne $was;
        chmod $st[2] & 07777, $new or exit 1;
        rename($new, $file) or exit 1;' -- "$@"
}

# _aib_record_open <sid> <copy>: 0 when the session is still going, by its own header.
_aib_record_open() {
    local status
    status="$(_aib_header_field "$2" Status 2>/dev/null)" || status=""
    [ -n "$status" ] || { log_err "sessions/${1}.md has no single Status in its header: not written"; return 1; }
    [ "$status" = active ] || { log_err "Session $1 is ${status}: its record is closed"; return 1; }
    [ "$(_aib_seal_state "$1")" = none ] || { log_err "Session $1 has a seal: its record is closed"; return 1; }
}

# _aib_record_edit <sid> <edit> <argument>...: under _aib_records_locked, change the record of
# a session that is still going. `<edit> <as read> <new> <argument>...` makes the new copy, or
# says why not and fails. Somebody else's change meanwhile means starting again from the new
# file. Exit 4: the session is over (or its file gone), 5: <edit> would not, 1: not written.
_aib_record_edit() {
    local sid="$1" edit="$2" file="sessions/${1}.md" d="$_AIB_RECORDS_TMP" try=0 rc; shift 2
    while [ "$try" -lt "$_AIB_RECORD_TRIES" ]; do
        [ "$try" = 0 ] || sleep 0.05
        try=$((try + 1)); rc=0
        if [ -L "$file" ] || ! cp "$file" "$d/snap" 2>/dev/null; then log_err "Cannot read $file"; return 4; fi
        if ! _aib_record_open "$sid" "$d/snap" 2>"$d/why"; then rc=4
        elif ! "$edit" "$d/snap" "$d/new" "$@" 2>"$d/why"; then rc=5; fi
        if [ "$rc" != 0 ]; then
            cmp -s "$d/snap" "$file" || continue      # read in the middle of a write
            cat "$d/why" >&2; return "$rc"
        fi
        _aib_record_swap "$d/snap" "$file" "$d/new" || rc=$?
        case "$rc" in
            0) return 0 ;;
            3) ;;
            *) log_err "Could not write $file; it is as it was"; return 1 ;;
        esac
    done
    log_err "$file keeps changing; not written, try again"
    return 1
}

# --- Which session ------------------------------------------------------------------
# _session_log_client: the client whose agent called this, the nearest one among the
# parents (none for a person's terminal). A Codex sandbox hides the parents, but then its
# own environment says so; "?" when Claude's is there too. A Gemini agent (no longer
# supported) is "?" as well, so a Claude further up does not lend it its MAP_SESSION_ID.
_session_log_client() {
    local p="$PPID" hops=0 comm
    if [ -n "${AIB_LIVE_PID:-}" ]; then echo "${AIB_LIVE_CLIENT:-claude}"; return 0; fi
    while [ "${p:-0}" -gt 1 ] && [ "$hops" -lt 8 ]; do
        comm="$(ps -o comm= -p "$p" 2>/dev/null)" || comm=""
        case "${comm##*/}" in
            claude|codex) echo "${comm##*/}"; return 0 ;;
            gemini) echo "?"; return 0 ;;
        esac
        p="$(ps -o ppid= -p "$p" 2>/dev/null | tr -d ' ')" || p=""
        hops=$((hops + 1))
    done
    [ -n "${CODEX_SESSION_ID:-}" ] || return 0
    if [ -n "${CLAUDECODE:-}" ]; then echo "?"; else echo codex; fi
}

# _session_log_own: the calling agent's session. Never .active: with several sessions it
# names only the last one that started.
_session_log_own() {
    local client map="${MAP_SESSION_ID:-}" conv="${CLAUDE_CODE_SESSION_ID:-}" sid=""
    client="$(_session_log_client)"
    # Codex's shared server hands every session the MAP_SESSION_ID of the one it started for.
    [ "$client" != codex ] || [ -z "${CODEX_SESSION_ID:-}" ] || map=""
    if [ -n "$map" ]; then
        if [ -z "$client" ] || [ "${map%%-*}" = "$client" ]; then echo "$map"; return 0; fi
        log_err "MAP_SESSION_ID=$map does not belong to the client that runs this ($client): give --session <ID>"
        return 1
    fi
    [[ "$conv" =~ ^[0-9A-Za-z-]{8,64}$ ]] || conv=""
    case "$client" in
        claude) sid="$(_aib_hook_session claude "$conv")" || sid="" ;;
        codex)  [ -z "${CODEX_SESSION_ID:-}" ] || sid="$(_aib_codex_shell_sid)" || sid="" ;;
    esac
    if [ -z "$sid" ] || { [ "$client" = claude ] && ! _session_log_certain "$sid" "$conv"; }; then
        log_err "Cannot tell which session this is: give --session <ID> (the [AIB SESSION] line at the start names it)"; return 1
    fi
    echo "$sid"
}

# _session_log_certain <sid> <conversation>: 0 when no other session of this Claude process
# may be the one that asks. Without a conversation any other one that has not ended may be;
# with one, only a session that has none on record (aib 1.17.0 or older started it), unless
# the conversation names this one.
_session_log_certain() {
    local own pid f
    [ -z "$2" ] || [ "$(_aib_sidecar_field "$1" conversation)" != "$2" ] || return 0
    read -r pid _ <<<"$(_aib_anchor_pid claude)"
    own="${pid}|$(_aib_lstart "$pid")"
    # One file at a time: a damaged one must not hide the rest.
    for f in sessions/.live/*.status; do
        [ "$f" != "sessions/.live/${1}.status" ] || continue
        ! jq -e --arg o "$own" --arg c "$2" '"\(.pid // "")|\(.lstart // "")" == $o and .event != "SessionEnd"
            and (.superseded_by // "") == "" and ($c == "" or (.conversation // "") == "")' "$f" >/dev/null 2>&1 || return 1
    done
    return 0
}

# --- What and where -------------------------------------------------------------------
# _session_log_fold <text>: one line. Exit 4 when it is not UTF-8. Everything here works on
# bytes (-C0 also against PERL_UNICODE), so nothing is encoded twice.
_session_log_fold() {
    perl -C0 -e '
        my $t = shift; my $c = $t; utf8::decode($c) or exit 4;
        print join " ", grep { length } map { s/\A[ \t]+|[ \t]+\z//g; $_ } split /[\r\n]+/, $t;' -- "$1"
}

# _session_log_opens <line>: 0 when it would open a code block or a comment, which hides
# the lines after it from every reader of the record.
_session_log_opens() {
    printf '%s\n' "$1" | LC_ALL=C awk "$_AIB_MD_AWK"'{ md_skip() } END { exit (md_fence != "" || md_comment) ? 0 : 1 }'
}

# _session_log_place <file> <section>: the number of the line after which a new entry goes:
# the last one with text before the next "## ". A heading inside a code block or a comment
# is no heading.
_session_log_place() {
    local rc=0
    LC_ALL=C awk -v want="## $2" "$_AIB_MD_AWK"'
        { hidden = md_skip() }
        !hidden && /^## / { h = $0; sub(/[ \t\r]+$/, "", h); inside = (h == want); if (inside) { n++; at = NR }; next }
        inside && $0 !~ /^[ \t\r]*$/ { at = NR }
        END { if (n != 1) exit (n ? 5 : 4); if (inside && (md_fence != "" || md_comment)) exit 6; print at }' "$1" || rc=$?
    case "$rc" in
        0) return 0 ;;
        5) log_err "\"## $2\" is there more than once: not written" ;;
        6) log_err "\"## $2\" ends in an open code block or comment: not written" ;;
        *) log_err "No \"## $2\" section (or an open code block or comment hides it): not written" ;;
    esac
    return 1
}

# _session_log_line <section> <text>: the line as it is written.
_session_log_line() {
    case "$1" in
        Log|Retries) printf -- '- [%s] %s\n' "$(date +%H:%M)" "$2" ;;
        *)           printf -- '- %s\n' "$2" ;;
    esac
}

# _session_log_insert <as read> <new> <section> <line>: an edit for _aib_record_edit.
_session_log_insert() {
    local at
    at="$(_session_log_place "$1" "$3")" || return 1
    perl -C0 -e '
        my ($snap, $new, $at, $line) = @ARGV;
        open(my $i, "<:raw", $snap) or exit 1;
        my @l = <$i>;
        my $nl = $l[0] =~ /\r\n\z/ ? "\r\n" : "\n";
        splice(@l, $at, 0, $l[$at - 1] =~ /\n\z/ ? "$line$nl" : "$nl$line");
        open(my $o, ">:raw", $new) or exit 1;
        print $o @l or exit 1; close($o) or exit 1;' -- "$1" "$2" "$at" "$4" || { log_err "Could not write a copy of the record"; return 1; }
}

_session_log_append() {
    local line
    line="$(_session_log_line "$2" "$3")"
    _aib_record_edit "$1" _session_log_insert "$2" "$line" || return 1
    echo "${2}에 적음: sessions/${1}.md"; printf '%s\n' "$line"
}

cmd_sessions_log() {
    local sid="" section=Log text="" n=0 rc=0 file
    while [ $# -gt 0 ]; do
        case "$1" in
            -h|--help) _session_log_usage; return 0 ;;
            --session) [ -n "${2:-}" ] || { log_err "--session needs a session ID"; return 1; }; sid="$2"; shift ;;
            --section) section="${2:-}"; shift "$(( $# > 1 ? 1 : 0 ))" ;;
            --)        shift; n=$((n + $#)); text="${1:-}"; break ;;
            -*)        log_err "Unknown option: $1 (a text that starts with - goes after --)"; return 1 ;;
            *)         n=$((n + 1)); text="$1" ;;
        esac
        shift
    done
    case "$section" in Log|Decisions|Blockers|Retries) ;; *) log_err "--section is Log, Decisions, Blockers or Retries: '${section}'"; return 1 ;; esac
    [ "$n" -le 1 ] || { log_err "One text only: put it in quotes"; return 1; }
    text="$(_session_log_fold "$text")" || rc=$?
    [ "$rc" = 0 ] || { log_err "The text is not UTF-8: not written"; return 1; }
    [ -n "$text" ] || { log_err "No text to write"; _session_log_usage >&2; return 1; }
    ! _session_log_opens "$(_session_log_line "$section" "$text")" || { log_err "The text opens a code block or a comment (<!-- goes in backticks): not written"; return 1; }
    _aib_is_barrack . || { log_err "Not a barrack (no agent.yaml here): run inside a barrack"; return 1; }
    [ -n "$sid" ] || sid="$(_session_log_own)" || return 1
    _aib_valid_sid "$sid" || { log_err "Not a session ID: $sid"; return 1; }
    file="sessions/${sid}.md"
    [ -f "$file" ] && [ ! -L "$file" ] || { log_err "There is no session file here: $file"; return 1; }
    [ -w "$file" ] || { log_err "$file is read-only: not written"; return 1; }
    _aib_records_locked _session_log_append "$sid" "$section" "$text"
}
