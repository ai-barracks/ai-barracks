#!/usr/bin/env bash
# aib git auto (1.20): commit and push a barrack at intervals its user chose. Both off until
# set. Sourced by aib. Contract and reasons: docs/rfcs/v1.20-git-auto.md. This file: settings
# and commands. git-auto-run.sh: a commit, a push, the tick. git-auto-schedule.sh: launchd.

_GA_HOME="${AIB_GIT_AUTO_HOME:-$HOME/.aib/git-auto}"      # what happened, locks, journals
_GA_CONF="${AIB_GIT_AUTO:-$HOME/.aib/git-auto.json}"      # what the user chose
_GA_TOOLS="$(dirname "$TEMPLATE_DIR")/scripts/git-auto-tools.pl"
_GA_EVERY="15m 30m 1h 3h 6h 12h 1d"

_ga_usage() {
    cat <<'EOT'
Usage: aib git auto <status|set|run|ack|schedule> [args]
  status [dir] [--json]
  set [dir] [--commit <every|off>] [--push <every|off>] [--remote NAME] [--whole-branch] [--json]
      every: 15m 30m 1h 3h 6h 12h 1d. Both are off until set; what is not named stays.
      --push needs a remote that already has the branch: the first push is yours.
      --whole-branch: the repository holds more than this barrack, and a push sends all of it.
      --expect-url URL, --expect-branch NAME: refuse when it is no longer what was shown to you.
  run [dir] --commit|--push [--json]   now instead of when it is due; every safety check stays
  ack [dir] [--json]                   you looked at what WatchTower's tasks left: push may go on
  schedule <install|uninstall|status>  the one launchd job that looks every 5 minutes what is due
Settings are in ~/.aib/git-auto.json, never in the repository.
EOT
}

_ga_tool() { perl "$_GA_TOOLS" "$@"; }
_ga_sha() { printf '%s' "$1" | _aib_sha256 | cut -c1-24; }
_ga_seconds() {
    case "$1" in
        15m) echo 900 ;; 30m) echo 1800 ;; 1h) echo 3600 ;; 3h) echo 10800 ;;
        6h) echo 21600 ;; 12h) echo 43200 ;; 1d) echo 86400 ;; *) return 1 ;;
    esac
}

# Once per command: nothing inherited may aim git at another repository or index.
_ga_env() {
    local v
    for v in $(env | sed -n 's/^\(GIT_[A-Z_0-9]*\)=.*/\1/p'); do
        case "$v" in
            GIT_DIR|GIT_WORK_TREE|GIT_INDEX_FILE|GIT_OBJECT_DIRECTORY|GIT_ALTERNATE_OBJECT_DIRECTORIES|GIT_COMMON_DIR|GIT_NAMESPACE|GIT_PREFIX|GIT_CONFIG|GIT_CONFIG_PARAMETERS|GIT_CONFIG_COUNT|GIT_CONFIG_KEY_*|GIT_CONFIG_VALUE_*|GIT_*_PATHSPECS|GIT_EXTERNAL_DIFF|GIT_TRACE*) unset "$v" ;;
        esac
    done
    export GIT_LITERAL_PATHSPECS=1 GIT_OPTIONAL_LOCKS=0 GIT_NO_LAZY_FETCH=1 GIT_TERMINAL_PROMPT=0 LC_ALL=C
}

# git in the repository. No hook or fsmonitor runs: where a hook would matter,
# the automatic step is refused before (_ga_hooks).
_ga_git() { git -C "$GA_TOP" -c core.fsmonitor=false -c core.hooksPath=/dev/null -c core.quotePath=false "$@"; }

# _ga_repo <dir>: GA_DIR GA_TOP GA_PREFIX GA_SPEC GA_GITDIR GA_COMMON GA_INODE GA_BRANCH.
# 1: GA_PROBLEM says why there is no repository to work in.
_ga_repo() {
    GA_DIR="$1" GA_TOP="" GA_PREFIX="" GA_SPEC="." GA_GITDIR="" GA_COMMON="" GA_INODE="" GA_BRANCH="" GA_PROBLEM=""
    GA_TOP="$(git -C "$1" rev-parse --show-toplevel 2>/dev/null)" && [ -n "$GA_TOP" ] || { GA_PROBLEM=not_repo; return 1; }
    GA_PREFIX="$(git -C "$1" rev-parse --show-prefix 2>/dev/null)" || { GA_PROBLEM=not_repo; return 1; }
    GA_PREFIX="${GA_PREFIX%/}"; [ -z "$GA_PREFIX" ] || GA_SPEC="$GA_PREFIX"
    GA_GITDIR="$(git -C "$GA_TOP" rev-parse --absolute-git-dir 2>/dev/null)" || { GA_PROBLEM=not_repo; return 1; }
    GA_COMMON="$(cd "$GA_TOP" && cd "$(git rev-parse --git-common-dir)" 2>/dev/null && pwd -P)" || { GA_PROBLEM=not_repo; return 1; }
    # A folder cloned again at the same path is another repository. Not the device: that number may change at a restart.
    GA_INODE="$(perl -e 'print +(stat shift)[1]' "$GA_COMMON")"
    GA_BRANCH="$(git -C "$GA_TOP" symbolic-ref -q HEAD 2>/dev/null)" || GA_BRANCH=""
    case "$GA_BRANCH" in refs/heads/?*) ;; *) GA_BRANCH=""; GA_PROBLEM=detached ;; esac
}

# _ga_remote <name>: GA_URL, where a push to it would go. 1: GA_PROBLEM.
_ga_remote() {
    local urls
    GA_URL=""
    urls="$(git -C "$GA_TOP" remote get-url --push --all -- "$1" 2>/dev/null)" && [ -n "$urls" ] || { GA_PROBLEM=no_remote; return 1; }
    case "$urls" in *$'\n'*) GA_PROBLEM=push_urls; return 1 ;; esac
    [ "$(git -C "$GA_TOP" config --bool --get "remote.$1.mirror" 2>/dev/null || true)" != true ] || { GA_PROBLEM=push_urls; return 1; }
    [[ ! "$urls" =~ ^[A-Za-z0-9+.-]+://[^/@]*:[^/@]*@ ]] || { GA_PROBLEM=url_credentials; return 1; }
    [[ ! "$urls" =~ ^[A-Za-z0-9-]+:: ]] || { GA_PROBLEM=push_urls; return 1; }      # ext::… runs a command
    GA_URL="$urls"
}

# --- settings -------------------------------------------------------------------------
_ga_conf_check() {
    [ -e "$_GA_CONF" ] || [ -L "$_GA_CONF" ] || return 0
    [ -f "$_GA_CONF" ] && [ ! -L "$_GA_CONF" ] && [ -O "$_GA_CONF" ] \
        && perl -e 'exit((stat shift)[2] & 022 ? 1 : 0)' "$_GA_CONF" \
        && jq -e '.schema == 1 and (.barracks | type == "object")' "$_GA_CONF" >/dev/null 2>&1
}
_ga_conf() { if [ "${GA_CONF_BAD:-}" != true ] && [ -e "$_GA_CONF" ]; then cat "$_GA_CONF"; else echo '{"schema":1,"barracks":{}}'; fi; }
# _ga_get <dir> <commit|push>: that setting, or null
_ga_get() { _ga_conf | jq -c --arg d "$1" --arg k "$2" '.barracks[$d][$k] // null'; }

# _ga_conf_edit <jq args>…: one writer at a time, replaced in one step.
_ga_conf_edit() (
    umask 077
    mkdir -p "$_GA_HOME/locks" "$(dirname "$_GA_CONF")" || exit 1
    exec 7>>"$_GA_HOME/locks/config.lock" || exit 1
    _ga_tool flock 7 20 && _ga_conf_check || exit 1
    tmp="$(mktemp "$_GA_CONF.XXXXXX")" || exit 1
    if _ga_conf | jq "$@" > "$tmp" && [ -s "$tmp" ]; then mv -f "$tmp" "$_GA_CONF"; else rm -f "$tmp"; exit 1; fi
)

# A barrack that is no longer registered keeps no permission.
_ga_forget() {
    [ -e "$_GA_CONF" ] || return 0
    local real; real="$(cd "$1" 2>/dev/null && pwd -P || printf '%s' "$1")"
    _ga_conf_edit --arg a "$1" --arg b "$real" 'del(.barracks[$a], .barracks[$b])' || { log_err "Could not remove the git auto setting of $1 from $_GA_CONF"; return 1; }
    ( _ga_env; _ga_repo "$real" || true; _ga_settled_off; rm -f "$(_ga_state_file "$real")" ) || true
}

_ga_pin() {      # what the user agreed to, as it is now
    jq -nc --arg top "$GA_TOP" --arg common "$GA_COMMON" --arg inode "$GA_INODE" --arg gitdir "$GA_GITDIR" --arg branch "$GA_BRANCH" \
        '{top:$top, common:$common, inode:$inode, gitdir:$gitdir, branch:$branch}'
}
# _ga_moved <setting json>: what is no longer as it was agreed to; nothing: all of it is.
_ga_moved() {
    local why remote
    why="$(jq -r --argjson now "$(_ga_pin)" '.pin as $p | if ($p | del(.branch, .remote, .url)) != ($now | del(.branch)) then "repo_changed"
        elif $p.branch != $now.branch then "branch_changed" else "" end' <<<"$1")" || why=repo_changed
    if [ -z "$why" ]; then
        remote="$(jq -r '.pin.remote // ""' <<<"$1")"
        if [ -n "$remote" ]; then
            _ga_remote "$remote" && [ "$GA_URL" = "$(jq -r .pin.url <<<"$1")" ] || why=remote_changed
        fi
    fi
    printf '%s' "$why"
}

# Other registered barracks in the same repository, one path per line.
_ga_shared() {
    local p real top
    [ -f "$AIB_REGISTRY" ] || return 0
    jq -r '.[].path' "$AIB_REGISTRY" 2>/dev/null | while IFS= read -r p; do
        real="$(cd "$p" 2>/dev/null && pwd -P)" || continue
        [ "$real" != "$GA_DIR" ] || continue
        case "$real/" in "$GA_TOP"/*) ;; *) continue ;; esac
        top="$(git -C "$real" rev-parse --show-toplevel 2>/dev/null)" || continue
        [ "$top" != "$GA_TOP" ] || printf '%s\n' "$real"
    done
}
_ga_overlaps() {
    local p
    while IFS= read -r p; do
        [ -n "$p" ] || continue
        case "$p/" in "$GA_DIR"/*) return 0 ;; esac
        case "$GA_DIR/" in "$p"/*) return 0 ;; esac
    done <<<"$1"
    return 1
}

# --- state ------------------------------------------------------------------------------
_ga_state_file() { printf '%s/state/%s.json' "$_GA_HOME" "$(_ga_sha "$1")"; }
_ga_state() { local f; f="$(_ga_state_file "$1")"; jq -ce . "$f" 2>/dev/null || echo '{}'; }
# _ga_state_edit <dir> <jq args>…
_ga_state_edit() (
    umask 077
    f="$(_ga_state_file "$1")"; dir="$1"; shift
    mkdir -p "$_GA_HOME/state" "$_GA_HOME/locks" || exit 1
    exec 7>>"$_GA_HOME/locks/state.lock" || exit 1
    _ga_tool flock 7 20 || exit 1
    tmp="$(mktemp "$f.XXXXXX")" || exit 1
    if _ga_state "$dir" | jq -c --arg path "$dir" "$@" > "$tmp" && [ -s "$tmp" ]; then mv -f "$tmp" "$f"; else rm -f "$tmp"; exit 1; fi
)

# --- answers ----------------------------------------------------------------------------
_ga_remotes_json() {
    local n ok
    [ -n "$GA_TOP" ] || { echo '[]'; return 0; }
    git -C "$GA_TOP" remote 2>/dev/null | while IFS= read -r n; do
        ok=true; _ga_remote "$n" || ok=false
        jq -nc --arg n "$n" --arg u "$GA_URL" --argjson ok "$ok" --arg p "$([ "$ok" = true ] || echo "$GA_PROBLEM")" \
            '{name:$n, url:$u, ok:$ok, problem:(if $p == "" then null else $p end)}'
    done | jq -sc .
}
_ga_kind_json() {      # <dir> <commit|push> <state json>
    local set moved="" state=off
    set="$(_ga_get "$1" "$2")"
    if [ "$set" != null ]; then
        state=on; moved="$(_ga_moved "$set")"; [ -z "$moved" ] || state=reconfirm
    fi
    # What happened under an earlier setting says nothing about this one.
    jq -nc --argjson set "$set" --argjson was "$3" --arg k "$2" --arg state "$state" --arg moved "$moved" '($was[$k] // {} | if $set != null and .id == $set.id then . else {} end) as $w
        | {every: $set.every, state: $state, result: $w.result, reason: (if $moved != "" then $moved else $w.reason end),
           files: ($w.files // []), at: $w.at, since: $w.since}
        + (if $k == "push" then {remote: $set.pin.remote, url: $set.pin.url} else {} end)'
}
# _ga_answer <dir> <json: true|false> [error]: the one answer of status, set, run and ack. 1 with an error.
_ga_answer() {
    local dir="$1" json="$2" error="${3:-}" problem shared was out
    _ga_repo "$dir" || true; problem="$GA_PROBLEM"
    shared=""; [ -z "$GA_TOP" ] || shared="$(_ga_shared)"
    was="$(_ga_state "$dir")"
    out="$(jq -nc --arg path "$dir" --arg error "$error" --arg problem "$problem" --arg top "$GA_TOP" --arg prefix "$GA_PREFIX" \
        --arg branch "${GA_BRANCH#refs/heads/}" --arg shared "$shared" --argjson remotes "$(_ga_remotes_json)" \
        --argjson commit "$(_ga_kind_json "$dir" commit "$was")" --argjson push "$(_ga_kind_json "$dir" push "$was")" \
        --argjson schedule "$(_ga_schedule_json)" 'def n: if . == "" then null else . end;
        {schema:1, path:$path, error:($error|n),
         repo:{ok:($problem == ""), problem:($problem|n), top:($top|n), prefix:$prefix, branch:($branch|n),
               shared_with:($shared | split("\n") | map(select(. != ""))), remotes:$remotes},
         commit:$commit, push:$push, schedule:$schedule}')" || { log_err "Could not put the answer together"; return 1; }
    if [ "$json" = true ]; then printf '%s\n' "$out"; else _ga_show "$out"; fi
    [ -z "$error" ] || { log_err "Not done: $error"; return 1; }
}
_ga_show() {
    jq -r 'def kind($n; $k): "  \($n): " + ($k.every // "off") + (if $k.state == "reconfirm" then " — stopped, set it again (\($k.reason))"
             elif $k.result then " — last: \($k.result)" + (if $k.reason then " (\($k.reason))" else "" end) + " at " + ($k.at | strflocaltime("%m-%d %H:%M")) else "" end)
             + ($k.files | map("\n      " + .) | join(""));
        "\(.path)", "  repository: " + (if .repo.ok then "\(.repo.top) on \(.repo.branch)" else .repo.problem end)
          + (if (.repo.shared_with | length) > 0 then " (shared with \(.repo.shared_with | length) more)" else "" end),
        kind("commit"; .commit), kind("push"; .push) + (if .push.remote then " → \(.push.remote)" else "" end),
        "  schedule: " + (if .schedule.active then "active" elif .schedule.installed then "installed, not active" else "not installed: nothing runs by itself (aib git auto schedule install)" end)' <<<"$1"
}

# --- commands ---------------------------------------------------------------------------
_ga_args() {      # GA_ARG_DIR _COMMIT _PUSH _REMOTE _WHOLE _JSON; a bare --commit/--push for run
    local bare="$1"; shift
    GA_ARG_DIR="" GA_ARG_COMMIT="" GA_ARG_PUSH="" GA_ARG_REMOTE="" GA_ARG_WHOLE=false GA_ARG_JSON=false GA_ARG_URL="" GA_ARG_BRANCH=""
    while [ $# -gt 0 ]; do
        case "$1" in
            --json) GA_ARG_JSON=true ;;
            --whole-branch) GA_ARG_WHOLE=true ;;
            --commit|--push|--remote|--expect-url|--expect-branch)
                local name="$1" v=now
                if [ "$bare" != true ]; then [ $# -ge 2 ] || return 2; v="$2"; shift; fi
                case "$name" in
                    --commit) GA_ARG_COMMIT="$v" ;; --push) GA_ARG_PUSH="$v" ;; --remote) GA_ARG_REMOTE="$v" ;;
                    --expect-url) GA_ARG_URL="$v" ;; *) GA_ARG_BRANCH="$v" ;;
                esac ;;
            -*) return 2 ;;
            *) [ -z "$GA_ARG_DIR" ] || return 2; GA_ARG_DIR="$1" ;;
        esac
        shift
    done
    GA_ARG_DIR="$(cd "${GA_ARG_DIR:-.}" 2>/dev/null && pwd -P)" || { log_err "No such folder"; return 1; }
    _aib_is_barrack "$GA_ARG_DIR" || { log_err "Not a barrack: $GA_ARG_DIR"; return 1; }
    _ga_conf_check && return 0
    log_err "Not used: $_GA_CONF must be your own plain file that nobody else can write, with schema 1"
    [ "$GA_ARG_JSON" != true ] || GA_CONF_BAD=true _ga_answer "$GA_ARG_DIR" true settings 2>/dev/null || true
    return 1
}

# What an agent that WatchTower started may not widen. Against accidents: a variable is no wall.
_ga_not_agent() { [ -z "${AIBWT_TASK_ID:-}" ] || { log_err "Only you can do this, not a WatchTower task"; return 1; }; }

_ga_set_commit() {     # on success GA_SET_COMMIT is the new setting
    local shared
    [ -n "$GA_BRANCH" ] || { GA_ERR=detached; return 1; }
    shared="$(_ga_shared)"
    ! _ga_overlaps "$shared" || { GA_ERR=overlap; return 1; }
    GA_SET_COMMIT="$(jq -nc --arg e "$1" --argjson pin "$(_ga_pin)" '{every:$e, pin:$pin}')"
}
_ga_set_push() {
    local remote="$2" n
    [ -n "$GA_BRANCH" ] || { GA_ERR=detached; return 1; }
    if [ -z "$remote" ]; then remote="$(jq -r '.pin.remote // ""' <<<"$(_ga_get "$GA_DIR" push)")"; fi
    if [ -z "$remote" ]; then
        remote="$(git -C "$GA_TOP" remote)"
        case "$remote" in ''|*$'\n'*) GA_ERR=no_remote; return 1 ;; esac
    fi
    _ga_remote "$remote" || { GA_ERR="$GA_PROBLEM"; return 1; }
    # What the user said yes to is what was on their screen.
    [ -z "$GA_ARG_URL" ] || [ "$GA_ARG_URL" = "$GA_URL" ] || { GA_ERR=remote_changed; return 1; }
    [ -z "$GA_ARG_BRANCH" ] || [ "refs/heads/$GA_ARG_BRANCH" = "$GA_BRANCH" ] || { GA_ERR=branch_changed; return 1; }
    if [ "$GA_ARG_WHOLE" != true ] && { [ -n "$GA_PREFIX" ] || [ -n "$(_ga_shared)" ]; }; then GA_ERR=whole_branch; return 1; fi
    n=0; _ga_remote_head || n=$?
    [ "$n" -eq 0 ] || { GA_ERR="$GA_REASON"; return 1; }
    GA_SET_PUSH="$(jq -nc --arg e "$1" --arg r "$remote" --arg u "$GA_URL" --argjson pin "$(_ga_pin)" '{every:$e, pin:($pin + {remote:$r, url:$u})}')"
}

_ga_cmd_set() {
    local rc=0 c p now
    _ga_args false "$@" || { rc=$?; [ "$rc" -ne 2 ] || _ga_usage >&2; return "$rc"; }
    c="$GA_ARG_COMMIT" p="$GA_ARG_PUSH" GA_ERR="" GA_SET_COMMIT=null GA_SET_PUSH=null
    [ -n "$c$p" ] || { _ga_usage >&2; return 2; }
    for now in "$c" "$p"; do case "$now" in ''|off) ;; *) _ga_seconds "$now" >/dev/null || { log_err "Every: $_GA_EVERY or off"; return 2; } ;; esac; done
    _ga_repo "$GA_ARG_DIR" || true
    case "$c" in ''|off) ;; *) _ga_not_agent || GA_ERR=agent; [ -n "$GA_ERR" ] || [ -n "$GA_TOP" ] || GA_ERR=not_repo; [ -n "$GA_ERR" ] || _ga_set_commit "$c" || true ;; esac
    case "$p" in ''|off) ;; *) [ -n "$GA_ERR" ] || _ga_not_agent || GA_ERR=agent; [ -n "$GA_ERR" ] || [ -n "$GA_TOP" ] || GA_ERR=not_repo; [ -n "$GA_ERR" ] || _ga_set_push "$p" "$GA_ARG_REMOTE" || true ;; esac
    if [ -z "$GA_ERR" ]; then
        # Counted from the first time it is on; another interval keeps the count. The new id ends an
        # old stop, and what a run still under way finds is kept under the old one.
        _ga_conf_edit --arg d "$GA_ARG_DIR" --arg c "$c" --arg p "$p" --argjson sc "$GA_SET_COMMIT" --argjson sp "$GA_SET_PUSH" \
            --argjson now "$(date +%s)" --arg id "$$-$RANDOM$RANDOM" '
            def put($k; $asked; $v): if $asked == "" then . elif $asked == "off" then del(.barracks[$d][$k])
                else .barracks[$d][$k] = $v + {from: (.barracks[$d][$k].from // $now), id: "\($now)-\($id)"} end;
            put("commit"; $c; $sc) | put("push"; $p; $sp) | if .barracks[$d] == {} then del(.barracks[$d]) else . end' || GA_ERR=settings
    fi
    if [ -z "$GA_ERR" ]; then
        case " $c $p " in *" off "*) _ga_settled_off ;; esac
    fi
    _ga_answer "$GA_ARG_DIR" "$GA_ARG_JSON" "$GA_ERR"
}
# Off is off for every run that starts now. One that was already under way may still finish,
# and one that was killed is finished here: no run comes that would.
_ga_settled_off() {
    [ -n "$GA_COMMON" ] || return 0
    ( mkdir -p "$_GA_HOME/locks" && exec 8>>"$(_ga_repo_lock)" && _ga_tool flock 8 3 || exit 1; _ga_recover || exit 3 ) 2>/dev/null || {
        if [ $? -eq 3 ]; then log_warn "A commit was cut off here and could not be finished: $(_ga_journal)"
        else log_warn "An automatic run is under way in this repository; it may still finish"; fi
    }
}

_ga_cmd_status() {
    _ga_args false "$@" || { local rc=$?; [ "$rc" -ne 2 ] || _ga_usage >&2; return "$rc"; }
    _ga_answer "$GA_ARG_DIR" "$GA_ARG_JSON"
}
_ga_cmd_run() {
    local rc=0 kind err=""
    _ga_args true "$@" || { rc=$?; [ "$rc" -ne 2 ] || _ga_usage >&2; return "$rc"; }
    if [ -n "$GA_ARG_COMMIT" ] && [ -z "$GA_ARG_PUSH" ]; then kind=commit
    elif [ -n "$GA_ARG_PUSH" ] && [ -z "$GA_ARG_COMMIT" ]; then kind=push
    else _ga_usage >&2; return 2; fi
    _ga_not_agent || err=agent
    [ -n "$err" ] || [ "$(_ga_get "$GA_ARG_DIR" "$kind")" != null ] || err=off
    [ -n "$err" ] || _ga_do "$GA_ARG_DIR" "$kind" || { [ $? -eq 1 ] && err=busy || err=settings; }
    _ga_answer "$GA_ARG_DIR" "$GA_ARG_JSON" "$err"
}
_ga_cmd_ack() {
    local rc=0 err=""
    _ga_args false "$@" || { rc=$?; [ "$rc" -ne 2 ] || _ga_usage >&2; return "$rc"; }
    _ga_not_agent || err=agent
    _ga_repo "$GA_ARG_DIR" || true
    [ -n "$err" ] || [ -n "$GA_COMMON" ] || err=not_repo
    [ -n "$err" ] || { mkdir -p "$_GA_HOME" && date +%s > "$(_ga_ack_file)"; } || err=settings
    [ -n "$err" ] || _ga_state_edit "$GA_ARG_DIR" '.path = $path | if .push.reason == "wt_unreviewed" then .push |= del(.reason, .result, .since) else . end' || err=settings
    _ga_answer "$GA_ARG_DIR" "$GA_ARG_JSON" "$err"
}

cmd_git_auto() {
    local sub="${1:-}"; [ $# -eq 0 ] || shift
    command -v git >/dev/null 2>&1 || { log_err "git not found"; return 1; }
    _ga_env
    case "$sub" in
        status)   _ga_cmd_status "$@" ;;
        set)      _ga_cmd_set "$@" ;;
        run)      _ga_cmd_run "$@" ;;
        ack)      _ga_cmd_ack "$@" ;;
        tick)     _ga_tick ;;
        schedule) _ga_cmd_schedule "$@" ;;
        -h|--help|help) _ga_usage ;;
        *) _ga_usage >&2; return 2 ;;
    esac
}
