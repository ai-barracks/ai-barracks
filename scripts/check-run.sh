# aib check run (1.14): aib runs the barrack's check command and writes the result
# into the session's Check. Sourced by aib. Design: docs/rfcs/v1.14-outside-check.md.
#
# Why: since 1.8 a session writes its Check result itself, and the end checks only
# see that a result is there. The judge of "통과" was the model. Here the exit code
# judges: aib runs the command (agent.yaml `check:` or the one after --), keeps the
# exit code, the time and the end of the output in sessions/.checks/runs/<id>.json,
# and, for an active session, rewrites the header's Check line. An ended (sealed)
# session file is never touched; only the record is written.

_AIB_CHECK_RUNS_DIR="sessions/.checks/runs"
_AIB_CHECK_TAIL_LINES=40
_AIB_CHECK_TAIL_CHARS=4000

# _check_runner <timeout> <out> <timedout-marker> <cmd>: bash -c <cmd> in its own
# process group, stdin from /dev/null, stdout+stderr to <out>. Past the timeout the
# whole group gets TERM, then KILL, and <marker> is created. Exit: the command's.
_check_runner() {
    perl -e '
        my ($t, $out, $mark, $cmd) = @ARGV;
        my $pid = fork; defined $pid or exit 127;
        if (!$pid) {
            setpgrp(0, 0);
            open(STDIN, "<", "/dev/null"); open(STDOUT, ">", $out) or exit 127; open(STDERR, ">&", \*STDOUT);
            exec("bash", "-c", $cmd) or exit 127;
        }
        local $SIG{ALRM} = sub {
            open(my $m, ">", $mark); close $m;
            kill("TERM", -$pid); sleep 2; kill("KILL", -$pid);
        };
        alarm $t;
        waitpid($pid, 0); my $st = $?;
        alarm 0;
        exit($st & 127 ? 128 + ($st & 127) : $st >> 8);
    ' "$@"
}

# _check_tail <file>: the last lines of the output, without ANSI codes or carriage-
# return overwrites, at most N lines and M characters (cut on a character).
_check_tail() {
    L="$_AIB_CHECK_TAIL_LINES" C="$_AIB_CHECK_TAIL_CHARS" perl -CSD -Mutf8 -0777 -ne '
        s/\e\[[0-9;?]*[ -\/]*[@-~]//g; s/\e\][^\a\e]*(?:\a|\e\\)//g;
        s/\r\n/\n/g; s/[^\n]*\r//g;
        my @l = split /\n/, $_, -1; pop @l if @l && $l[-1] eq "";
        @l = @l[-$ENV{L} .. -1] if @l > $ENV{L};
        my $t = join("\n", @l);
        $t = "…" . substr($t, -$ENV{C}) if length($t) > $ENV{C};
        print $t;
    ' "$1" 2>/dev/null || true
}

# _check_set_header <file> <value>: "- **Check**: <value>" in place of the header's
# one Check line (the lines before the first "## "). The file keeps its mode.
_check_set_header() {
    local file="$1" tmp
    tmp="$(mktemp "${file}.XXXXXX")" || return 1
    # -CSDA: the value comes in as an argument, decoded like the file (an environment
    # variable would stay bytes and come out encoded twice).
    perl -CSDA -Mutf8 -ne '
        BEGIN { $v = shift; $h = 1; $done = 0 }
        $h = 0 if /^## /;
        if ($h && !$done && /^\s*- \*\*Check(?:\*\*:|:\*\*)/) { print "- **Check**: $v\n"; $done = 1; next }
        print;
    ' "$2" "$file" > "$tmp" && chmod "$(perl -e 'printf "%o", (stat shift)[2] & 07777' "$file")" "$tmp" && mv "$tmp" "$file" \
        || { rm -f "$tmp"; return 1; }
}

# --- Which code (1.18) --------------------------------------------------------------
# What aib and the agent write in every session; no check is about these.
_AIB_CHECK_NOT_CODE=(':(exclude)sessions' ':(exclude)SESSIONS.md')

# _check_git: {head, dirty} of this barrack's folder; null outside a repository, before the
# first commit, or when git cannot say. Changes elsewhere in the repository do not count.
_check_git() {
    local head open dirty=false
    head="$(git rev-parse -q --verify HEAD 2>/dev/null)" \
        && open="$(git --no-optional-locks status --porcelain --untracked-files=normal -- . "${_AIB_CHECK_NOT_CODE[@]}" 2>/dev/null)" \
        || { echo null; return 0; }
    [ -z "$open" ] || dirty=true
    printf '{"head":"%s","dirty":%s}\n' "$head" "$dirty"
}

# _check_same_code <commit> [commit]: 0 when the barrack's files are the same in both, or in
# the commit and the folder as it is now.
_check_same_code() {
    git --no-optional-locks diff --quiet --no-ext-diff --no-textconv "$@" -- . "${_AIB_CHECK_NOT_CODE[@]}" 2>/dev/null
}

# _check_run_note <sid> <Check text>: what to add when the code has changed since aib ran the
# check that the text reports; nothing when it has not, or when that is not known (a record
# of aib 1.17 or older). A check on uncommitted changes may be followed by the commit of
# just those, so then only the new commit is said, not that the code is another one.
_check_run_note() {
    local rec="$_AIB_CHECK_RUNS_DIR/${1}.json" head="" dirty=""
    [[ "$2" == *"aib check run"* ]] && [ -f "$rec" ] && [ ! -L "$rec" ] || return 0
    read -r head dirty <<<"$(jq -r 'select(.check_line != null and .git != null) | "\(.git.head) \(.git.dirty)"' "$rec" 2>/dev/null)" || return 0
    [[ "$head" =~ ^[0-9a-f]{40,64}$ ]] && git rev-parse -q --verify HEAD >/dev/null 2>&1 || return 0
    if [ "$dirty" = false ]; then
        _check_same_code "$head" || echo "확인한 뒤 코드가 바뀜"
    else
        _check_same_code "$head" HEAD || echo "확인한 뒤 새 커밋이 있음, 확인할 때는 커밋하지 않은 변경이 있었음"
    fi
}

cmd_check_run() {
    local git_state sid="${AIB_WRAPPER_SESSION_ID:-}" tout="${AIB_CHECK_TIMEOUT:-600}" json=false cmd="" source="agent.yaml"
    local file="" status="" scratch out mark rc=0 t0 t1 secs result tail line="" written=null rec tmp label q a
    # Under a shared Codex server the variable may name another session (1.16.0): ask by the
    # Codex session. Only then: other clients inherit CODEX_SESSION_ID from a Codex shell.
    if [[ "$sid" == codex-* ]] && [ -n "${CODEX_SESSION_ID:-}" ]; then sid="$(_aib_codex_shell_sid)" || sid=""; fi
    while [ $# -gt 0 ]; do
        case "$1" in
            -h|--help)
                echo "Usage: aib check run [--session ID] [--timeout SEC] [--json] [-- <command>]"
                echo "  Runs agent.yaml check (or the command after --) in the barrack and, with a session,"
                echo "  writes the result to its Check (active sessions) and sessions/.checks/runs/<ID>.json."
                echo "  Exit: 0 pass, 1 fail or timeout, 2 could not run."
                return 0 ;;
            --session) [ -n "${2:-}" ] || { log_err "--session needs a session ID"; return 2; }; sid="$2"; shift ;;
            --timeout) [[ "${2:-}" =~ ^[1-9][0-9]*$ ]] || { log_err "--timeout needs whole seconds"; return 2; }; tout="$2"; shift ;;
            --json)    json=true ;;
            --)        shift
                       if [ $# -eq 1 ]; then cmd="$1"
                       elif [ $# -gt 1 ]; then for a in "$@"; do printf -v q '%q' "$a"; cmd="${cmd:+$cmd }$q"; done
                       fi
                       source="argument"; break ;;
            *)         log_err "Unknown option: $1 (the command goes after --)"; return 2 ;;
        esac
        shift
    done
    [[ "$tout" =~ ^[1-9][0-9]*$ ]] || { log_err "AIB_CHECK_TIMEOUT='${tout}' is not whole seconds"; return 2; }
    _aib_is_barrack . || { log_err "Not a barrack (no agent.yaml here): run inside a barrack"; return 2; }
    if [ "$source" = agent.yaml ]; then cmd="$(_aib_check_value .)"; fi
    [ -n "${cmd//[[:space:]]/}" ] || { log_err "No check command: set agent.yaml check, or give one after --"; return 2; }
    if [ -n "$sid" ]; then
        [[ "$sid" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || { log_err "Not a session ID: $sid"; return 2; }
        file="sessions/${sid}.md"
        [ -f "$file" ] && [ ! -L "$file" ] || { log_err "No session file: $file"; return 2; }
        # Never write through a link out of the barrack (verify refuses the same).
        [ ! -L sessions ] && [ ! -L sessions/.checks ] && [ ! -L "$_AIB_CHECK_RUNS_DIR" ] \
            || { log_err "Refusing a symlinked ${_AIB_CHECK_RUNS_DIR}"; return 2; }
        status="$(_aib_header_field "$file" Status 2>/dev/null)" || status=""
    fi

    scratch="$(mktemp -d)" || return 2
    out="$scratch/out"; mark="$scratch/timedout"
    [ "$json" = true ] || log_info "확인 명령 (${source}): ${cmd}"
    git_state="$(_check_git)"   # before the command: what it makes is not what it checked
    t0="$(perl -MTime::HiRes=time -e 'printf "%.3f", time')"
    _check_runner "$tout" "$out" "$mark" "$cmd" || rc=$?
    t1="$(perl -MTime::HiRes=time -e 'printf "%.3f", time')"
    secs="$(perl -e 'printf "%.1f", $ARGV[1] - $ARGV[0]' "$t0" "$t1")"
    if [ -e "$mark" ]; then result=timeout
    elif [ "$rc" -eq 0 ]; then result=pass
    else result=fail; fi
    tail="$(_check_tail "$out")"
    rm -rf "$scratch"

    # The Check line: what ran, how, and the result after the last "→" (1.8's reader).
    label="$(printf '%s' "$cmd" | tr '\n\t' '  ' | perl -CSD -Mutf8 -pe 's/\s+/ /g; s/^ | $//g; $_ = substr($_, 0, 197) . "…" if length > 200')"
    case "$result" in
        pass)    line="\`${label}\` — aib check run, exit 0, $(printf '%.0f' "$secs")초 → 통과" ;;
        fail)    line="\`${label}\` — aib check run, exit ${rc}, $(printf '%.0f' "$secs")초 → 실패" ;;
        timeout) line="\`${label}\` — aib check run, ${tout}초 시간 초과 → 실패" ;;
    esac
    if [ -n "$sid" ]; then
        if [ "$status" = active ]; then
            if _aib_header_field "$file" Check >/dev/null 2>&1; then
                # Under the lock of `aib sessions log`, which may write the same file now.
                _aib_session_locked "$sid" _check_set_header "$file" "$line" && written="$(jq -n --arg l "$line" '$l')" \
                    || log_warn "could not write the Check line of $file"
            else
                log_warn "$file has no single Check line in its header — the result is in ${_AIB_CHECK_RUNS_DIR}/${sid}.json only"
            fi
        fi
        mkdir -p "$_AIB_CHECK_RUNS_DIR" || return 2
        rec="$_AIB_CHECK_RUNS_DIR/${sid}.json"
        tmp="$(mktemp "$_AIB_CHECK_RUNS_DIR/.${sid}.XXXXXX")" || return 2
        jq -n --arg sid "$sid" --arg cmd "$cmd" --arg src "$source" --arg res "$result" --argjson exit "$rc" \
            --argjson secs "$secs" --argjson tout "$tout" --arg at "$(date '+%Y-%m-%dT%H:%M')" --arg tail "$tail" \
            --argjson line "$written" --argjson git "$git_state" \
            '{schema: 1, session_id: $sid, command: $cmd, source: $src, result: $res,
              exit: (if $res == "timeout" then null else $exit end), seconds: $secs, timeout: $tout, at: $at,
              tail: $tail, check_line: $line, git: $git}' > "$tmp" && mv "$tmp" "$rec" || { rm -f "$tmp"; return 2; }
    fi

    if $json; then
        if [ -n "$sid" ]; then jq -c . "$rec"
        else jq -cn --arg cmd "$cmd" --arg src "$source" --arg res "$result" --argjson exit "$rc" --argjson secs "$secs" \
                --argjson tout "$tout" --arg tail "$tail" --argjson git "$git_state" \
                '{schema: 1, session_id: null, command: $cmd, source: $src, result: $res,
                  exit: (if $res == "timeout" then null else $exit end), seconds: $secs, timeout: $tout, tail: $tail, check_line: null, git: $git}'
        fi
    else
        [ -z "$tail" ] || { echo "--- 출력 끝 ---"; printf '%s\n' "$tail"; echo "---"; }
        echo "결과: ${line#*— }"
        if [ -n "$sid" ]; then
            if [ "$written" != null ]; then echo "Check에 적음: $file"
            elif [ "$status" != active ]; then echo "끝난 세션이라 세션 파일은 그대로 두었습니다. 기록: $rec"
            else echo "기록: $rec"; fi
        fi
    fi
    [ "$result" = pass ]
}
