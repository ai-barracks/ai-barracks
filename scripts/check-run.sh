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

# _check_put_line <as read> <new> <value>: "- **Check**: <value>" in place of the header's one
# Check line (the lines before the first "## "); an edit for _aib_record_edit. Read back with
# aib's own reader: a header with no Check, or two, is left alone.
_check_put_line() {
    perl -C0 -e '
        my ($snap, $new, $v) = @ARGV;
        open(my $i, "<:raw", $snap) or exit 1; open(my $o, ">:raw", $new) or exit 1;
        my ($h, $done) = (1, 0);
        while (my $l = <$i>) {
            $h = 0 if $l =~ /^## /;
            if ($h && !$done && $l =~ /^\s*- \*\*Check(?:\*\*:|:\*\*).*?(\r?\n?)\z/) { $l = "- **Check**: $v$1"; $done = 1 }
            print $o $l or exit 1;
        }
        close($o) or exit 1;' -- "$1" "$2" "$3" || { log_err "could not write a copy of the record"; return 1; }
    [ "$(_aib_header_field "$2" Check 2>/dev/null)" = "$3" ] || { log_err "no single Check line in its header"; return 1; }
}

# _check_publish <sid> <line> <record>: under _aib_records_locked, so that the Check line and
# the record are always of the same run. The check may have taken minutes: only now is it
# known whether the session is still going. An ended one is left as it is. The record gets
# check_line, null when nothing was written there. Exit: 0 written, 4 the session is over,
# 5 not written (said on stderr), 2 no record either.
_check_publish() {
    local rc=0 why="$_AIB_RECORDS_TMP/why-not" room
    # The record goes into its folder first: a Check whose run is not on record would stand
    # beside the record of an earlier run.
    room="$(_check_record_room "$1")" || return 2
    jq --arg l "$2" '.check_line = $l' "$3" > "$3.new" && cat "$3.new" > "$room" || { rm -f "$room"; return 2; }
    _aib_record_edit "$1" _check_put_line "$2" 2>"$why" || rc=$?
    if [ "$rc" = 0 ]; then
        mv "$3.new" "$3" || { rm -f "$room"; return 2; }
    elif [ "$rc" != 4 ]; then
        log_warn "sessions/${1}.md: Check is not written ($(tail -1 "$why" | sed 's/^[^ ]* //')) — the result is in ${_AIB_CHECK_RUNS_DIR}/${1}.json only"; rc=5
    fi
    _check_keep_record "$1" "$3" "$room" || return 2
    return "$rc"
}

# _check_record_room <sid>: a new file beside the place of the run's record; prints its name.
# None when a link or a folder is in that place: the record would go somewhere else.
_check_record_room() {
    local rec="$_AIB_CHECK_RUNS_DIR/${1}.json"
    [ ! -L "$rec" ] && { [ ! -e "$rec" ] || [ -f "$rec" ]; } || return 1
    mktemp "$_AIB_CHECK_RUNS_DIR/.${1}.XXXXXX"
}

# _check_keep_record <sid> <record> [room]: the run's record in its place, whole.
_check_keep_record() {
    local tmp="${3:-}"
    [ -n "$tmp" ] || tmp="$(_check_record_room "$1")" || return 1
    cat "$2" > "$tmp" && mv "$tmp" "$_AIB_CHECK_RUNS_DIR/${1}.json" || { rm -f "$tmp"; return 1; }
}

# --- Which code (1.18) --------------------------------------------------------------
# What aib and the agent write in every session; no check is about these.
_AIB_CHECK_NOT_CODE=(':(exclude)sessions' ':(exclude)SESSIONS.md')

# _check_git_look <git argument>...: git that only looks. It starts nothing that the
# repository's own settings name (a monitor, a hook), fetches nothing and writes nothing.
_check_git_look() { _check_git_heard "$@" 2>/dev/null; }

# _check_git_heard <git argument>...: the same, with what git says about it.
_check_git_heard() {
    GIT_NO_LAZY_FETCH=1 GIT_LITERAL_PATHSPECS=0 git --no-optional-locks -c core.fsmonitor=false -c core.hooksPath=/dev/null "$@"
}

# _check_open_changes: what is not committed in this barrack's folder, new files included.
_check_open_changes() {
    _check_git_look status --porcelain --untracked-files=normal --ignore-submodules=dirty -- . "${_AIB_CHECK_NOT_CODE[@]}"
}

# How much of the folder is read for the id below: beyond it a check and a handoff would wait.
_AIB_CHECK_CONTENT_MAX_BYTES=209715200
_AIB_CHECK_CONTENT_MAX_FILES=20000

# _check_content: one id (SHA-256) for what this barrack's folder holds now: names, bytes, links
# and the right to run, of every file that git knows or would add, committed or not. git only
# lists the files; they are read as they are, so no filter or hook runs, nothing is copied and
# a flag in the index hides nothing. Prints nothing when that cannot be told: a file or folder
# that cannot be read, a submodule or another repository inside, or too much to read.
_check_content() {
    local id
    # Else the names would be those of a folder elsewhere (GIT_WORK_TREE).
    [ "$(_check_git_look rev-parse --is-inside-work-tree)" = true ] || return 0
    # An empty name ends the list, only when git is done and had nothing to say: a folder that it
    # cannot open is a warning to git, and no error.
    id="$({ said="$(_check_git_heard ls-files -z -c -o --exclude-standard -- . "${_AIB_CHECK_NOT_CODE[@]}" 2>&1 >&3)" \
            && [ -z "$said" ] && printf '\0'; } 3>&1 | perl -C0 -MDigest::SHA=sha256 -e '
        use strict; use warnings; use Errno; use Fcntl;
        my ($max_bytes, $max_files) = @ARGV;
        my ($bytes, $whole, @files, %seen, %linked) = (0, 0);
        # A file git still lists behind a folder that is a link now is gone, as for git.
        sub linked { my $d = shift; $d =~ s{/[^/]*\z}{} or return 0; $linked{$d} //= (-l $d || linked($d)) ? 1 : 0 }
        binmode STDIN; $/ = "\0";
        while (my $f = <STDIN>) {
            chomp $f;
            if ($f eq "") { $whole = 1; last }
            next if $seen{$f}++ || linked($f);
            my @s = lstat $f or ($!{ENOENT} || $!{ENOTDIR} ? next : exit 1);
            my $kind = -l _ ? "link" : -f _ ? ($s[2] & 0100 ? "run" : "file") : exit 1;
            push @files, [$f, $kind, "@s[0, 1, 2, 7]"];
            exit 1 if ($bytes += $s[7]) > $max_bytes || @files > $max_files;
        }
        exit 1 unless $whole;
        my $all = Digest::SHA->new(256);
        for (sort { $a->[0] cmp $b->[0] } @files) {
            my ($f, $kind, $was) = @$_; my ($in, $sum);
            if ($kind eq "link") { $sum = sha256(readlink($f) // exit 1) }
            else {
                # Still the file that was looked at, and no wait when it is a pipe by now.
                sysopen($in, $f, O_RDONLY | O_NOFOLLOW | O_NONBLOCK) && join(" ", (stat $in)[0, 1, 2, 7]) eq $was or exit 1;
                binmode $in;
                $sum = Digest::SHA->new(256)->addfile($in)->digest;
            }
            $all->add("$kind $f\0", $sum);
        }
        print $all->hexdigest' "$_AIB_CHECK_CONTENT_MAX_BYTES" "$_AIB_CHECK_CONTENT_MAX_FILES" 2>/dev/null)" || return 0
    printf '%s' "$id"
}

# _check_git: {head, dirty, content} of this barrack's folder; null outside a repository, before the
# first commit, or when git cannot say. Changes elsewhere in the repository do not count.
_check_git() {
    local head open dirty=false content
    head="$(_check_git_look rev-parse -q --verify HEAD)" && open="$(_check_open_changes)" || { echo null; return 0; }
    [ -z "$open" ] || dirty=true
    content="$(_check_content)"
    printf '{"head":"%s","dirty":%s,"content":%s}\n' "$head" "$dirty" "$([ -n "$content" ] && printf '"%s"' "$content" || echo null)"
}

# _check_code_changed <commit> [commit]: 0 when the barrack's files differ between the two, or
# between the commit and the folder as it is now. Not when git cannot compare them: the
# commit may be gone after a rebase, and that is no change of the code.
_check_code_changed() {
    local rc=0
    _check_git_look diff --quiet --no-ext-diff --no-textconv --ignore-submodules=dirty "$@" -- . "${_AIB_CHECK_NOT_CODE[@]}" || rc=$?
    [ "$rc" = 1 ]
}

# _check_own_filter: 0 when the repository's own settings bring a content filter (or that
# cannot be told). Comparing files would run it, and a handoff only looks; without it the
# comparison would be wrong. A filter in the user's own settings (Git LFS) is the user's.
_check_own_filter() {
    local names rc=0
    names="$(_check_git_look config --includes --show-scope --name-only --get-regexp '^filter\..*\.(clean|process)$')" || rc=$?
    [ "$rc" -le 1 ] || return 0
    grep -qE '^(local|worktree)[[:space:]]' <<<"$names"
}

# _check_run_note <sid> <check>: what a handoff adds to the Check it hands over when the code has
# changed since aib ran it. Nothing when it has not, when that is not known (a record of aib
# 1.17 or older), or when the record is not of that Check: the session may have another one by
# now. Without the content's id (1.18.0, or too much to read) a check on uncommitted changes may
# be followed by the commit of just those, so then only the new commit is said, not that the code
# is another one.
_check_run_note() {
    local rec="$_AIB_CHECK_RUNS_DIR/${1}.json" head="" dirty="" content="" now="" line="" check
    [ -f "$rec" ] && [ ! -L "$rec" ] || return 0
    { read -r head; read -r dirty; read -r content; IFS= read -r line; } \
        <<<"$(jq -r 'select(.check_line != null and .git != null) | .git.head, .git.dirty, (.git.content // "-"), .check_line' "$rec" 2>/dev/null)" || return 0
    check="$(_aib_header_field "sessions/${1}.md" Check 2>/dev/null)" || return 0
    [ -n "$line" ] && [[ "$check" == *"$line"* ]] && [[ "$2" == *"$line"* ]] && [[ "$head" =~ ^[0-9a-f]{40,64}$ ]] || return 0
    ! _check_own_filter || return 0
    # The content itself, when both sides have it (1.18.1).
    if [[ "$content" =~ ^[0-9a-f]{64}$ ]] && now="$(_check_content)" && [ -n "$now" ]; then
        [ "$content" = "$now" ] || echo "확인한 뒤 코드가 바뀜"
        return 0
    fi
    if [ "$dirty" = false ]; then
        # Clean then, so a file that git does not know yet is new since.
        if _check_code_changed "$head" || { _check_git_look rev-parse -q --verify "$head^{commit}" >/dev/null \
            && grep -q '^[?][?] ' <<<"$(_check_open_changes)"; }; then echo "확인한 뒤 코드가 바뀜"; fi
    elif _check_code_changed "$head" HEAD; then
        echo "확인한 뒤 새 커밋이 있음, 확인할 때는 커밋하지 않은 변경이 있었음"
    fi
}

# _check_record <sid> <command> <source> <result> <exit> <seconds> <timeout> <tail> <git>: the
# run as JSON; without a session it has no time of its own.
_check_record() {
    jq -n --arg sid "$1" --arg cmd "$2" --arg src "$3" --arg res "$4" --argjson exit "$5" --argjson secs "$6" \
        --argjson tout "$7" --arg tail "$8" --argjson git "$9" --arg at "$(date '+%Y-%m-%dT%H:%M')" \
        '{schema: 1, session_id: (if $sid == "" then null else $sid end), command: $cmd, source: $src, result: $res,
          exit: (if $res == "timeout" then null else $exit end), seconds: $secs, timeout: $tout}
         + (if $sid == "" then {} else {at: $at} end) + {tail: $tail, check_line: null, git: $git}'
}

cmd_check_run() {
    local git_state sid="${AIB_WRAPPER_SESSION_ID:-}" tout="${AIB_CHECK_TIMEOUT:-600}" json=false cmd="" source="agent.yaml"
    local file="" scratch out mark rc=0 t0 t1 secs result tail line="" put=0 label q a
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

    # The Check line: what ran, how, and the result after the last "→" (1.8's reader).
    label="$(printf '%s' "$cmd" | tr '\n\t' '  ' | perl -CSD -Mutf8 -pe 's/\s+/ /g; s/^ | $//g; $_ = substr($_, 0, 197) . "…" if length > 200')"
    case "$result" in
        pass)    line="\`${label}\` — aib check run, exit 0, $(printf '%.0f' "$secs")초 → 통과" ;;
        fail)    line="\`${label}\` — aib check run, exit ${rc}, $(printf '%.0f' "$secs")초 → 실패" ;;
        timeout) line="\`${label}\` — aib check run, ${tout}초 시간 초과 → 실패" ;;
    esac
    _check_record "$sid" "$cmd" "$source" "$result" "$rc" "$secs" "$tout" "$tail" "$git_state" > "$scratch/record" || put=2
    if [ -n "$sid" ] && [ "$put" = 0 ]; then
        mkdir -p "$_AIB_CHECK_RUNS_DIR" || put=2
        [ "$put" != 0 ] || _aib_records_locked _check_publish "$sid" "$line" "$scratch/record" || put=$?
        # No turn: the result is kept all the same, without a Check line it would belong to.
        if [ "$put" = 1 ]; then _check_keep_record "$sid" "$scratch/record" || put=2; fi
    fi
    [ "$put" != 2 ] || { rm -rf "$scratch"; log_err "could not write the record of this run"; return 2; }

    if $json; then jq -c . "$scratch/record"      # of this run, whatever ran beside it
    else
        [ -z "$tail" ] || { echo "--- 출력 끝 ---"; printf '%s\n' "$tail"; echo "---"; }
        echo "결과: ${line#*— }"
        case "$sid:$put" in
            :*)  ;;
            *:0) echo "Check에 적음: $file" ;;
            *:4) echo "끝난 세션이라 세션 파일은 그대로 두었습니다. 기록: $_AIB_CHECK_RUNS_DIR/${sid}.json" ;;
            *)   echo "기록: $_AIB_CHECK_RUNS_DIR/${sid}.json" ;;
        esac
    fi
    rm -rf "$scratch"
    [ "$result" = pass ]
}
