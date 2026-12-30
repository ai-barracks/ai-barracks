#!/usr/bin/env bash
# aib git auto (1.20): one commit, one push, and the tick that does what is due. Sourced by
# aib. A step ends with _ga_stop <result> <reason> [files json], which says why in GA_RESULT,
# GA_REASON and GA_FILES. Nothing here pulls, merges, forces or changes the work tree.

_GA_NET=120            # seconds for one call to a remote
_GA_SETTLE=120         # seconds a change must stay the same before it is committed
_GA_RETRY=900          # after a network failure
_GA_MAX_COMMITS=200    # more than this in one push is looked at by a person

_ga_stop() { GA_RESULT="$1" GA_REASON="$2" GA_FILES="${3:-[]}"; return 1; }
_ga_found() { _ga_stop blocked "$(jq -r .reason <<<"$1")" "$(jq -c .files <<<"$1")"; }
_ga_journal() { printf '%s/journal-%s.json' "$_GA_HOME" "$(_ga_sha "$GA_COMMON")"; }
_ga_repo_lock() { printf '%s/locks/repo-%s.lock' "$_GA_HOME" "$(_ga_sha "$GA_COMMON")"; }
_ga_ack_file() { printf '%s/ack-%s' "$_GA_HOME" "$(_ga_sha "$GA_COMMON")"; }

# --- what holds both back -----------------------------------------------------------------
_ga_wt() {      # <folder> <commit|push>
    local why ack=0
    [ "$2" = commit ] || ack="$(cat "$(_ga_ack_file)" 2>/dev/null)" || ack=0
    case "$ack" in ''|*[!0-9]*) ack=0 ;; esac
    why="$(_ga_tool wt "${AIBWT_HOME:-$HOME/Library/Application Support/aibwt}" "$1" "$2" "$ack")" || why=wt_unknown
    [ -z "$why" ] || _ga_stop deferred "$why"
}
_ga_hooks() {   # <name>…: a hook of the user is neither skipped behind their back nor run unseen
    local dir name
    dir="$(git -C "$GA_TOP" rev-parse --git-path hooks 2>/dev/null)" || { _ga_stop blocked git_failed; return 1; }
    case "$dir" in /*) ;; *) dir="$GA_TOP/$dir" ;; esac
    for name in "$@" reference-transaction; do
        [ ! -f "$dir/$name" ] || [ ! -x "$dir/$name" ] || { _ga_stop blocked hooks; return 1; }
    done
    [ -z "$(git -C "$GA_TOP" config --name-only --get-regexp '^hook\..*\.command$' 2>/dev/null || true)" ] || _ga_stop blocked hooks
}
_ga_partial() {
    [ -z "$(git -C "$GA_TOP" config --name-only --get-regexp '^(extensions\.partialclone|remote\..*\.promisor)$' 2>/dev/null || true)" ] || _ga_stop blocked partial_clone
}

# A commit that was cut off. Only while git's lock is still ours nobody else can have
# touched the index, and it can be finished; else the index must already be right.
# What cannot be read is no answer: then the journal and the lock stay for the next time.
_ga_ours() { [ "$(head -1 "$GA_GITDIR/index.lock" 2>/dev/null | tr -d '\0')" = "$1" ]; }
_ga_recover() {
    local file j token ref old new now spec tmp in=1
    file="$(_ga_journal)"; [ -f "$file" ] || return 0
    j="$(jq -c . "$file" 2>/dev/null)" && [ "$(jq -r .gitdir <<<"$j")" = "$GA_GITDIR" ] || { _ga_stop recovery_required journal; return 1; }
    token="$(jq -r .token <<<"$j")" ref="$(jq -r .ref <<<"$j")" old="$(jq -r .old <<<"$j")" new="$(jq -r .new <<<"$j")" spec="$(jq -r .spec <<<"$j")"
    now="$(_ga_git rev-parse -q --verify "$ref")" || now=""
    if _ga_ours "$token"; then
        [ -n "$now" ] || { _ga_stop recovery_required journal; return 1; }
        # Moved on by somebody else: with our commit in it the index is still owed, else it never went in.
        [ "$now" = "$old" ] || { in=0; _ga_git merge-base --is-ancestor "$new" "$now" 2>/dev/null || in=$?; }
        [ "$in" -le 1 ] || { _ga_stop recovery_required journal; return 1; }
        if [ "$in" -eq 0 ]; then
            tmp="$(mktemp -d "$_GA_HOME/tmp.XXXXXX")" || { _ga_stop recovery_required journal; return 1; }
            _ga_put_index "$tmp" "$new" "$spec" || { rm -rf "$tmp"; _ga_stop recovery_required journal; return 1; }
            rm -rf "$tmp"
        fi
        rm -f "$GA_GITDIR/index.lock" || { _ga_stop recovery_required journal; return 1; }
    elif [ "$now" != "$old" ] && ! _ga_git diff --cached --quiet --no-ext-diff HEAD -- "$spec"; then
        _ga_stop recovery_required journal; return 1
    fi
    rm -f "$file" || _ga_stop recovery_required journal
}
# Every commit that was cut off, also where it is switched off by now.
_ga_recover_all() {
    local file top
    for file in "$_GA_HOME"/journal-*.json; do
        [ -f "$file" ] && top="$(jq -r '.top // ""' "$file" 2>/dev/null)" && [ -d "$top" ] || continue
        ( _ga_repo "$top" || true; [ -n "$GA_COMMON" ] && exec 8>>"$(_ga_repo_lock)" && _ga_tool flock 8 0 && _ga_recover ) || true
    done
}
# The real index with this barrack as it is in <commit>; everything else as it was.
_ga_put_index() {
    cp "$GA_GITDIR/index" "$1/new" && GIT_INDEX_FILE="$1/new" _ga_git reset -q "$2" -- "$3" >/dev/null 2>&1 \
        && _ga_tool put-index "$1/new" "$GA_GITDIR/index"
}

# --- commit ---------------------------------------------------------------------------------
_ga_in_progress() {
    local f
    for f in MERGE_HEAD CHERRY_PICK_HEAD REVERT_HEAD BISECT_LOG rebase-merge rebase-apply sequencer; do
        [ ! -e "$GA_GITDIR/$f" ] || { _ga_stop blocked operation; return 1; }
    done
    [ -z "$(_ga_git ls-files -u | sed -n 1p)" ] || _ga_stop blocked conflict
}
_ga_staged() {
    local rc=0
    _ga_git diff --cached --quiet --no-ext-diff HEAD -- "$GA_SPEC" || rc=$?
    case "$rc" in 0) return 0 ;; 1) _ga_stop blocked staged ;; *) _ga_stop blocked git_failed ;; esac
}
_ga_filters() {     # adding a file must not run a program the repository names
    local v
    for v in $( (_ga_git ls-files -z -c -o --exclude-standard -- "$GA_SPEC" | _ga_git check-attr --stdin -z filter) 2>/dev/null \
            | perl -0 -ne 'chomp; push @a, $_; END { for (my $i = 2; $i < @a; $i += 3) { $s{$a[$i]} = 1 } print "$_\n" for grep { !/^(?:unspecified|unset)$/ } keys %s }'); do
        [ -z "$(git -C "$GA_TOP" config --get "filter.$v.clean" 2>/dev/null || true)$(git -C "$GA_TOP" config --get "filter.$v.process" 2>/dev/null || true)" ] || { _ga_stop blocked filter; return 1; }
    done
}
_ga_commit_allowed() {
    _ga_hooks pre-commit prepare-commit-msg commit-msg post-commit post-index-change || return 1
    [ "$(git -C "$GA_TOP" config --bool --get commit.gpgsign 2>/dev/null || true)" != true ] || { _ga_stop blocked signing; return 1; }
    _ga_partial || return 1
    [ "$(git -C "$GA_TOP" config --bool --get core.sparseCheckout 2>/dev/null || true)" != true ] && [ -f "$GA_GITDIR/index" ] \
        && [ -z "$(_ga_git rev-parse --shared-index-path 2>/dev/null || true)" ] || { _ga_stop blocked index_state; return 1; }
    [ -z "$(_ga_git ls-files -v -- "$GA_SPEC" | sed -n '/^[a-zS] /p' | sed -n 1p)" ] || { _ga_stop blocked index_state; return 1; }
    [ -n "$(git -C "$GA_TOP" config user.email 2>/dev/null || true)" ] && [ -n "$(git -C "$GA_TOP" config user.name 2>/dev/null || true)" ] || { _ga_stop blocked identity; return 1; }
    _ga_filters && _ga_in_progress && _ga_staged || return 1
    # `git add -N`: a new file the user has in mind for a commit of their own.
    [ -z "$(_ga_git diff --no-ext-diff --name-only --diff-filter=A -- "$GA_SPEC" | sed -n 1p)" ] || { _ga_stop blocked staged; return 1; }
}

# _ga_candidate <tmp>: GA_OLD and GA_TREE, looked through and settled.
_ga_candidate() {
    local found rc=0 fp was
    GA_OLD="$(_ga_git rev-parse -q --verify "$GA_BRANCH^{commit}")" || { _ga_stop blocked no_commits; return 1; }
    # By name first: what is refused here does not even become an object.
    found="$(set -o pipefail; cd "$GA_TOP" && _ga_git ls-files -z -m -o --exclude-standard -- "$GA_SPEC" | _ga_tool names)" || rc=$?
    case "$rc" in 0) ;; 3) _ga_found "$found"; return 1 ;; *) _ga_stop blocked git_failed; return 1 ;; esac
    GIT_INDEX_FILE="$1/index" _ga_git read-tree "$GA_OLD" && GIT_INDEX_FILE="$1/index" _ga_git add -A -- "$GA_SPEC" >/dev/null 2>&1 \
        && GA_TREE="$(GIT_INDEX_FILE="$1/index" _ga_git write-tree)" || { _ga_stop blocked git_failed; return 1; }
    [ "$GA_TREE" != "$(_ga_git rev-parse "$GA_OLD^{tree}")" ] || { _ga_stop no_changes ""; return 1; }
    found="$(cd "$GA_TOP" && _ga_tool scan-tree "$GA_OLD" "$GA_TREE")" || rc=$?
    case "$rc" in 0) ;; 3) _ga_found "$found"; return 1 ;; *) _ga_stop blocked git_failed; return 1 ;; esac
    fp="$(cd "$GA_TOP" && _ga_tool settle "$GA_OLD" "$GA_TREE" "$GA_PREFIX")" || { _ga_stop blocked git_failed; return 1; }
    [ "$fp" != - ] || return 0
    was="$(_ga_state "$GA_DIR" | jq -r --arg fp "$fp" --argjson t "$(($(date +%s) - ${AIB_GIT_AUTO_SETTLE:-$_GA_SETTLE}))" 'if .seen.fp != $fp then "new" elif .seen.at <= $t then "ok" else "young" end')"
    [ "$was" != ok ] || return 0
    [ "$was" != new ] || _ga_state_edit "$GA_DIR" --arg fp "$fp" --argjson now "$(date +%s)" '.path = $path | .seen = {fp:$fp, at:$now}' || true
    _ga_stop deferred settling
}

_ga_wt_turn() {     # WatchTower's lock on the folder, for the instant of the change
    local base="${AIBWT_HOME:-$HOME/Library/Application Support/aibwt}" file
    [ -d "$base" ] || return 0
    file="$base/locks/$(_ga_sha "$GA_DIR").lock"
    mkdir -p -m 700 "$base/locks" && [ ! -L "$file" ] && { exec 6>>"$file"; } 2>/dev/null && _ga_tool flock 6 0 || _ga_stop deferred wt_busy
}

# _ga_publish <tmp> <new>: the branch and the index move together, or neither.
_ga_publish() {
    local token head now journal; journal="$(_ga_journal)"
    token="aib-git-auto $$ $(date +%s) $RANDOM$RANDOM"
    _ga_wt_turn && _ga_wt "$GA_DIR" commit || return 1
    jq -nc --arg token "$token" --arg top "$GA_TOP" --arg gitdir "$GA_GITDIR" --arg ref "$GA_BRANCH" --arg old "$GA_OLD" --arg new "$2" --arg spec "$GA_SPEC" \
        '{token:$token, top:$top, gitdir:$gitdir, ref:$ref, old:$old, new:$new, spec:$spec}' > "$journal.new" && mv -f "$journal.new" "$journal" || { _ga_stop blocked git_failed; return 1; }
    _ga_tool lock-index "$GA_GITDIR/index.lock" "$token" || { rm -f "$journal"; _ga_stop deferred index_locked; return 1; }
    # From here nobody stages or switches branches. What was looked at before must still be so.
    head="$(_ga_git symbolic-ref -q HEAD)" || head=""
    now="$(_ga_git rev-parse -q --verify "$GA_BRANCH")" || now=""
    [ "$head" = "$GA_BRANCH" ] && [ "$now" = "$GA_OLD" ] || { _ga_stop deferred branch_changed; return 1; }
    _ga_in_progress && _ga_staged || return 1
    [ "$(_ga_get "$GA_DIR" commit)" != null ] || { _ga_stop no_changes ""; return 1; }
    [ "${AIB_GIT_AUTO_TEST_KILL:-}" != before ] || kill -9 "$(perl -e 'print getppid')"
    _ga_git update-ref -m "commit: aib git auto" "$GA_BRANCH" "$2" "$GA_OLD" 2>/dev/null || { _ga_stop deferred branch_changed; return 1; }
    [ "${AIB_GIT_AUTO_TEST_KILL:-}" != after ] || kill -9 "$(perl -e 'print getppid')"
    _ga_recover || return 1
    GA_RESULT=committed GA_REASON=""
}

_ga_commit() {
    local tmp="$1" new n
    _ga_wt "$GA_DIR" commit && _ga_commit_allowed || return 1
    [ ! -e "$GA_GITDIR/index.lock" ] || { _ga_stop deferred index_locked; return 1; }
    _ga_candidate "$tmp" || return 1
    n="$(_ga_git diff-tree -r --name-only --no-renames -z "$GA_OLD" "$GA_TREE" | tr -cd '\0' | wc -c | tr -d ' ')"
    printf 'chore: auto commit %s (%s files)\n\nMade by aib git auto at the interval set for this barrack.\n' "$(basename "$GA_DIR")" "$n" > "$tmp/message"
    new="$(_ga_git commit-tree "$GA_TREE" -p "$GA_OLD" -F "$tmp/message" </dev/null)" || { _ga_stop blocked git_failed; return 1; }
    _ga_publish "$tmp" "$new"
}

# --- push -----------------------------------------------------------------------------------
# _ga_net <out> <git args>…: git that talks to a remote. It never asks, and has a time limit.
_ga_net() {
    local out="$1" ssh; shift
    ssh="$(git -C "$GA_TOP" config --get core.sshCommand 2>/dev/null)" || ssh=ssh
    GIT_ASKPASS=/usr/bin/false SSH_ASKPASS=/usr/bin/false SSH_ASKPASS_REQUIRE=never GCM_INTERACTIVE=never GIT_SSH_COMMAND="${GIT_SSH_COMMAND:-$ssh} -o BatchMode=yes" \
        _ga_tool run "${AIB_GIT_AUTO_NET:-$_GA_NET}" "$out" -- git -C "$GA_TOP" -c core.fsmonitor=false -c core.hooksPath=/dev/null -c credential.interactive=false "$@"
}
_ga_net_stop() {    # <exit code> <output>: which failure it was. The text itself is not kept: it may hold a URL.
    [ "$1" -ne 124 ] || { _ga_stop retry timeout; return 1; }
    if grep -qiE 'authentication failed|permission denied|could not read (username|password)|host key verification|access denied|error: 40[13]|repository .*not found|does not appear to be a git repository' "$2"; then _ga_stop needs_attention auth
    elif grep -qE 'stale info|fetch first|non-fast-forward' "$2"; then _ga_stop blocked remote_ahead
    elif grep -qE '\[remote rejected\]|pre-receive|protected branch|GH0[0-9]+' "$2"; then _ga_stop needs_attention rejected
    else _ga_stop retry network; fi
}
# _ga_remote_head: GA_REMOTE_HEAD, the branch at GA_URL now.
_ga_remote_head() {
    local out rc=0
    mkdir -p "$_GA_HOME" && out="$(umask 077; mktemp "${GA_TMP:-$_GA_HOME}/net.XXXXXX")" || { _ga_stop retry git_failed; return 1; }
    _ga_net "$out" ls-remote --exit-code -- "$GA_URL" "$GA_BRANCH" || rc=$?
    GA_REMOTE_HEAD="$(awk -F '\t' -v b="$GA_BRANCH" '$2 == b && $1 ~ /^[0-9a-f]+$/ && !n++ { print $1 }' "$out")"
    if [ "$rc" -eq 2 ] || { [ "$rc" -eq 0 ] && [ -z "$GA_REMOTE_HEAD" ]; }; then rm -f "$out"; _ga_stop blocked remote_branch_missing; return 1; fi
    [ "$rc" -eq 0 ] || { _ga_net_stop "$rc" "$out" || true; rm -f "$out"; return 1; }
    rm -f "$out"
}

_ga_push() {
    local tmp="$1" set s r found rc=0
    set="$(_ga_get "$GA_DIR" push)"
    _ga_remote "$(jq -r .pin.remote <<<"$set")" || { _ga_stop blocked remote_changed; return 1; }
    _ga_hooks pre-push && _ga_partial && _ga_wt "$GA_TOP" push || return 1
    s="$(_ga_git rev-parse -q --verify "$GA_BRANCH^{commit}")" || { _ga_stop blocked no_commits; return 1; }
    _ga_remote_head || return 1
    r="$GA_REMOTE_HEAD"
    [ "$r" != "$s" ] || { _ga_stop no_changes ""; return 1; }
    _ga_git cat-file -e "$r^{commit}" 2>/dev/null || { _ga_stop blocked remote_ahead; return 1; }
    if ! _ga_git merge-base --is-ancestor "$r" "$s"; then
        if _ga_git merge-base --is-ancestor "$s" "$r"; then _ga_stop blocked remote_ahead; else _ga_stop blocked diverged; fi
        return 1
    fi
    found="$(cd "$GA_TOP" && _ga_tool scan-range "$r" "$s" "$_GA_MAX_COMMITS")" || rc=$?
    case "$rc" in 0) ;; 3) _ga_found "$found"; return 1 ;; *) _ga_stop blocked git_failed; return 1 ;; esac
    # Looked at again: switched off, moved elsewhere, or a WatchTower task begun meanwhile.
    set="$(_ga_get "$GA_DIR" push)"
    [ "$set" != null ] || { _ga_stop no_changes ""; return 1; }
    rc="$(_ga_moved "$set")"; [ -z "$rc" ] || { _ga_stop blocked "$rc"; return 1; }
    _ga_wt "$GA_TOP" push || return 1
    # The lease names the commit that was looked at, and that is an ancestor of <s>: never more than a fast-forward.
    rc=0; _ga_net "$tmp/push" -c push.followTags=false -c push.recurseSubmodules=no push --porcelain \
        --force-with-lease="$GA_BRANCH:$r" -- "$(jq -r .pin.remote <<<"$set")" "$s:$GA_BRANCH" || rc=$?
    [ "$rc" -eq 0 ] || { _ga_net_stop "$rc" "$tmp/push"; return 1; }
    GA_RESULT=pushed GA_REASON=""
}

# --- one step, and the tick -------------------------------------------------------------------
_ga_record() {      # <dir> <commit|push>
    _ga_state_edit "$1" --arg k "$2" --arg id "$GA_ID" --arg result "$GA_RESULT" --arg reason "$GA_REASON" --argjson files "$GA_FILES" --argjson now "$(date +%s)" '
        .path = $path | (.[$k] // {}) as $w | ($reason | if . == "" then null else . end) as $why
        | .[$k] = {id: $id, at: $now, result: $result, reason: $why, files: $files,
            since: (if $why == null then null elif $w.reason == $why then $w.since else $now end),
            done_at: (if $why == null then $now else $w.done_at end)}
        # The next change is a new one, also when it looks like the last.
        | if $k == "commit" and $why == null then del(.seen) else . end'
}
_ga_end() {     # however this subshell ends: nothing of ours stays in the repository
    local rc=$?
    trap - EXIT TERM INT HUP
    _ga_recover >/dev/null 2>&1 || true
    [ -z "${GA_TMP:-}" ] || rm -rf "$GA_TMP"
    exit "$rc"
}
# _ga_do <dir> <commit|push>: 1 when somebody else is at work in the repository, 2 when
# what happened could not be written down.
_ga_do() (
    set +e
    dir="$1" kind="$2" GA_RESULT="" GA_REASON="" GA_FILES="[]" GA_TMP="" GA_COMMON=""
    set_now="$(_ga_get "$dir" "$kind")"; GA_ID="$(jq -r '.id // ""' <<<"$set_now")"
    umask 077; mkdir -p "$_GA_HOME/locks" || exit 2
    [ ! -d "$dir" ] || _ga_repo "$dir"
    if [ -z "$GA_COMMON" ]; then _ga_stop blocked repo_changed; _ga_record "$dir" "$kind" || exit 2; exit 0; fi
    exec 8>>"$(_ga_repo_lock)" || exit 2
    _ga_tool flock 8 0 || exit $?
    moved="$(_ga_moved "$set_now")"
    if [ -n "$moved" ]; then _ga_stop blocked "$moved"
    elif _ga_recover; then
        trap _ga_end EXIT; trap 'exit 143' TERM INT HUP
        GA_TMP="$(mktemp -d "$_GA_HOME/tmp.XXXXXX")" || exit 2
        "_ga_$kind" "$GA_TMP"
    fi
    _ga_record "$dir" "$kind" || exit 2
    exit 0
)

_ga_due() {     # <dir> <commit|push> <now>
    local set every
    set="$(_ga_get "$1" "$2")"; [ "$set" != null ] || return 1
    every="$(_ga_seconds "$(jq -r .every <<<"$set")")" || return 1
    # What was tried and held back is tried again soon, also when a person started it before its time.
    _ga_state "$1" | jq -e --arg k "$2" --argjson set "$set" --argjson every "$every" --argjson now "$3" --argjson retry "$_GA_RETRY" '(.[$k] // {}) as $w
        | (if $w.id == $set.id then $w.result else null end) as $last
        | if $last == "needs_attention" then false
          elif $last == "retry" then $now >= $w.at + ([$every, $retry] | min)
          elif $last == "deferred" or $last == "blocked" or $last == "recovery_required" then true
          else $now >= ([$set.from // $now, $w.done_at // 0] | max) + $every end' >/dev/null
}
_ga_tick() (
    umask 077; mkdir -p "$_GA_HOME/locks" || exit 1
    exec 9>>"$_GA_HOME/locks/tick.lock" || exit 1
    _ga_tool flock 9 0 || exit 0         # the one before is still at it
    date +%s > "$_GA_HOME/last-tick"
    _ga_conf_check || { log_err "Not used: $_GA_CONF"; exit 1; }
    # Of runs that were killed. No run lasts a day; what is younger may be in use.
    find "$_GA_HOME" -maxdepth 1 \( -name 'net.??????' -o -name 'tmp.??????' \) -mmin +1440 -exec rm -rf {} + 2>/dev/null || true
    _ga_recover_all
    _ga_conf | jq -r '.barracks | keys[]' | while IFS= read -r dir; do
        for kind in commit push; do
            ! _ga_due "$dir" "$kind" "${AIB_GIT_AUTO_NOW:-$(date +%s)}" || _ga_do "$dir" "$kind" </dev/null || true
        done
    done
)
