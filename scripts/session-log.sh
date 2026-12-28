#!/usr/bin/env bash
# aib sessions log (aib 1.18.0): append one line to a section of this session's record.
# Sourced by aib. aib stamps the time, so nobody guesses it, and writes the line without
# an ad-hoc script that could damage the record. No other byte of the file changes. When
# it is not certain which session or which place is meant, nothing is written.

_AIB_SESSION_LOG_TRIES=20      # the file changed between reading and replacing it
_AIB_SESSION_LOCK_WAIT=90      # seconds; longer than an abandoned lock lives (a minute)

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
# _aib_session_locked <sid> <command>...: run it while no other aib command rewrites this
# session's file. The lock is a folder, $_AIB_SESSION_LOCK_DIR for the command, which keeps
# its temporary files there. One older than a minute was left by a command that was killed.
# The agent's own edits know no lock: compare before you replace (_session_log_put).
_aib_session_locked() (
    lock="sessions/.live/.log-${1}"; me="$$-${RANDOM}${RANDOM}"; end=$(( $(date +%s) + _AIB_SESSION_LOCK_WAIT ))
    shift
    if [ -L sessions ] || [ -L sessions/.live ] || ! mkdir -p sessions/.live 2>/dev/null || [ ! -w sessions/.live ]; then
        log_err "cannot write in sessions/.live"; exit 1
    fi
    until mkdir "$lock" 2>/dev/null; do
        # Moved away first: of two that find it old only one gets it.
        if [ -n "$(find "$lock" -maxdepth 0 -mmin +1 2>/dev/null)" ] && mv "$lock" "$lock.$me" 2>/dev/null; then
            rm -rf "$lock.$me"; continue
        fi
        [ "$(date +%s)" -lt "$end" ] || { log_err "$lock is held by another command; try again"; exit 1; }
        sleep 0.05
    done
    trap '[ "$(cat "$lock/owner" 2>/dev/null)" != "$me" ] || rm -rf "$lock"' EXIT
    echo "$me" > "$lock/owner" || { rm -rf "$lock"; exit 1; }
    _AIB_SESSION_LOCK_DIR="$lock"
    "$@"
)

# --- Which session ------------------------------------------------------------------
# _session_log_client: the client whose agent called this, the nearest one among the
# parents (none for a person's terminal). A Codex sandbox hides the parents, but then its
# own environment says so; "?" when Claude's is there too.
_session_log_client() {
    local p="$PPID" hops=0 comm
    if [ -n "${AIB_LIVE_PID:-}" ]; then echo "${AIB_LIVE_CLIENT:-claude}"; return 0; fi
    while [ "${p:-0}" -gt 1 ] && [ "$hops" -lt 8 ]; do
        comm="$(ps -o comm= -p "$p" 2>/dev/null)" || comm=""
        case "${comm##*/}" in claude|codex|gemini) echo "${comm##*/}"; return 0 ;; esac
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
    [ -n "$sid" ] || { log_err "Cannot tell which session this is: give --session <ID> (the [AIB SESSION] line at the start names it)"; return 1; }
    echo "$sid"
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

# _session_log_put <as read> <file> <new> <line number> <line>: write the copy with the line
# after that line number, and put it in place only if the file is still as it was read.
# Exit 3: somebody changed it meanwhile. Compare and rename are one process: microseconds.
_session_log_put() {
    perl -C0 -e '
        my ($snap, $file, $new, $at, $line) = @ARGV;
        sub slurp { open(my $h, "<:raw", $_[0]) or return undef; local $/; my $t = <$h>; return $t // "" }
        my $was = slurp($snap) // exit 1;
        my @l = $was =~ /[^\n]*\n|[^\n]+\z/g;
        my $nl = $l[0] =~ /\r\n\z/ ? "\r\n" : "\n";
        splice(@l, $at, 0, $l[$at - 1] =~ /\n\z/ ? "$line$nl" : "$nl$line");
        open(my $o, ">:raw", $new) or exit 1;
        print $o @l or exit 1; close($o) or exit 1;
        my @st = stat $file or exit 3;
        chmod $st[2] & 07777, $new or exit 1;
        my $now = slurp($file) // exit 3;
        exit 3 if $now ne $was;
        rename($new, $file) or exit 1;' -- "$@"
}

# _session_log_open <sid> <copy>: 0 when the session is still going, by its own header.
_session_log_open() {
    local status
    status="$(_aib_header_field "$2" Status 2>/dev/null)" || status=""
    [ -n "$status" ] || { log_err "sessions/${1}.md has no single Status in its header: not written"; return 1; }
    [ "$status" = active ] || { log_err "Session $1 is ${status}: its record is closed"; return 1; }
    [ "$(_aib_seal_state "$1")" = none ] || { log_err "Session $1 has a seal: its record is closed"; return 1; }
}

# _session_log_append <sid> <section> <text>: under the lock. A copy is checked and
# extended; a change by somebody else meanwhile means starting again from the new file.
_session_log_append() {
    local sid="$1" section="$2" text="$3" file="sessions/${1}.md" d="$_AIB_SESSION_LOCK_DIR" try=0 at line rc
    while [ "$try" -lt "$_AIB_SESSION_LOG_TRIES" ]; do
        try=$((try + 1))
        cp "$file" "$d/snap" 2>/dev/null || { log_err "Cannot read $file"; return 1; }
        if ! at="$(_session_log_open "$sid" "$d/snap" 2>"$d/why" && _session_log_place "$d/snap" "$section" 2>"$d/why")"; then
            cmp -s "$d/snap" "$file" || continue      # read in the middle of a write
            cat "$d/why" >&2; return 1
        fi
        case "$section" in
            Log|Retries) line="- [$(date +%H:%M)] $text" ;;
            *)           line="- $text" ;;
        esac
        rc=0; _session_log_put "$d/snap" "$file" "$d/new" "$at" "$line" || rc=$?
        case "$rc" in
            0) echo "${section}에 적음: $file"; printf '%s\n' "$line"; return 0 ;;
            3) sleep 0.05 ;;
            *) log_err "Could not write $file; it is as it was"; return 1 ;;
        esac
    done
    log_err "$file keeps changing; not written, try again"
    return 1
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
    ! _session_log_opens "- $text" || { log_err "The text opens a code block or a comment (<!-- goes in backticks): not written"; return 1; }
    _aib_is_barrack . || { log_err "Not a barrack (no agent.yaml here): run inside a barrack"; return 1; }
    [ -n "$sid" ] || sid="$(_session_log_own)" || return 1
    _aib_valid_sid "$sid" || { log_err "Not a session ID: $sid"; return 1; }
    file="sessions/${sid}.md"
    [ -f "$file" ] && [ ! -L "$file" ] || { log_err "There is no session file here: $file"; return 1; }
    [ -w "$file" ] || { log_err "$file is read-only: not written"; return 1; }
    _aib_session_locked "$sid" _session_log_append "$sid" "$section" "$text"
}
