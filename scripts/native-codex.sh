# Native Codex hooks. Sourced by aib; never infer identity from a shared PID.

# Codex reads user hooks from $CODEX_HOME/hooks.json (default ~/.codex), for
# every project: one install, and one trust in Codex /hooks, cover every
# barrack — Claude-like (2026-11-25; the handler acts only in a barrack).
_aib_codex_user_hooks_file() { echo "${CODEX_HOME:-$HOME/.codex}/hooks.json"; }

_aib_codex_hooks_present() {
    jq -e '[.hooks[]?[]?.hooks[]?.command] | any(. == "aib hook native codex")' "$1" >/dev/null 2>&1
}

# Add aib's handler to every event in <file>, keeping everything else. The
# definition never changes, so Codex keeps the trust it gave it. Prints
# "unchanged" when it was already complete. Never writes through a symlink.
_aib_codex_hooks_write() (
    # tmp is not `local`: after an explicit `exit` the EXIT trap runs once the
    # function's locals are gone, and the temp file stayed behind.
    local file="$1" dir
    tmp=""
    dir="$(dirname "$file")"
    command -v jq >/dev/null || { log_err "jq is required"; exit 1; }
    [ ! -L "$file" ] || { log_err "Refusing symlinked hook configuration: $file"; exit 1; }
    mkdir -p "$dir"
    [ -f "$file" ] || printf '{"hooks":{}}\n' > "$file"
    jq -e 'type == "object" and ((.hooks // {}) | type == "object")' "$file" >/dev/null || { log_err "Invalid $file; preserved"; exit 1; }
    tmp=$(mktemp "$dir/.hooks.XXXXXX")
    trap 'rm -f "$tmp"' EXIT
    jq 'def ensure(ev):
          .hooks[ev] = ((.hooks[ev] // []) | if any(.[]?; .hooks[]?.command == "aib hook native codex") then . else
            . + [{hooks:[{type:"command",command:"aib hook native codex",timeout:3}]}] end);
        .hooks = (.hooks // {})
        | ensure("SessionStart") | ensure("SessionEnd") | ensure("UserPromptSubmit")
        | ensure("PreToolUse") | ensure("PostToolUse") | ensure("PermissionRequest") | ensure("Stop") | ensure("Interrupt")' "$file" > "$tmp"
    if [ "$(jq -S . "$file")" = "$(jq -S . "$tmp")" ]; then echo unchanged; exit 0; fi
    mv "$tmp" "$file"
    echo written
)

# aib hooks codex install [--user | path]
cmd_hooks_codex_install() {
    if [ "${1:-}" = --user ]; then
        _aib_codex_install_user_hooks
        return
    fi
    (
        local root="${1:-.}" result user
        cd "$root"
        [ ! -L .codex ] || { log_err "Refusing symlinked hook configuration"; exit 1; }
        # Codex runs user and project hooks both (issue #30: every event twice).
        user="$(_aib_codex_user_hooks_file)"
        if _aib_codex_hooks_present "$user"; then
            log_ok "Codex hooks already set for every barrack: $user — not adding project hooks (Codex would run them twice)."
            exit 0
        fi
        result="$(_aib_codex_hooks_write .codex/hooks.json)" || exit 1
        log_ok "Project Codex hooks $result. Trust this project and approve the exact definitions in Codex /hooks. No trust settings were changed."
        log_info "One install for every barrack instead: aib hooks codex install --user"
    )
}

_aib_codex_install_user_hooks() {
    local file result
    file="$(_aib_codex_user_hooks_file)"
    result="$(_aib_codex_hooks_write "$file")" || return 1
    if [ -f .codex/hooks.json ] && [ ! -L .codex/hooks.json ] && _aib_codex_hooks_present .codex/hooks.json; then
        log_warn "$(pwd -P)/.codex/hooks.json also registers 'aib hook native codex' — Codex runs both, so every event runs twice. Remove aib's entries there."
    fi
    if [ "$result" = unchanged ]; then
        log_ok "Codex hooks already set: $file"
    else
        log_ok "Codex hooks installed: $file (every barrack)"
        log_info "Codex runs them once you trust them: start Codex, type /hooks, trust 'aib hook native codex' (one time). No trust settings were changed."
    fi
}

# --- Which `aib start codex` a Codex session belongs to (1.16.0) ---
# Codex's shared background server runs every session's hooks and commands with the
# environment of the session that started the server, so AIB_WRAPPER_SESSION_ID may name
# another session, or one that has ended. Each start leaves a launch note instead,
# sessions/.live/native/<session>.wrapper: "<start, ms> <wrapper pid> <owners>". Owners:
# "-" none yet, "?" cannot be told any more, else the hashed Codex sessions it has had.
_AIB_CODEX_LAUNCH_WINDOW_MS=10000   # from the start to the Codex session it made (1-5 s on the Mac)

_aib_codex_hash() { printf '%s' "$1" | shasum -a 256 | cut -d ' ' -f1; }

# _aib_codex_note_put <session> <line>: whole or not at all; hooks read it meanwhile.
_aib_codex_note_put() {
    local f="sessions/.live/native/${1}.wrapper" tmp
    [ ! -L sessions/.live ] && [ ! -L sessions/.live/native ] && mkdir -p sessions/.live/native || return 1
    tmp="$(mktemp "sessions/.live/native/.note.XXXXXX" 2>/dev/null)" || return 1
    { printf '%s\n' "$2" > "$tmp" && mv -f "$tmp" "$f"; } 2>/dev/null || { rm -f "$tmp"; return 1; }
}

_aib_codex_launch_note() { _aib_codex_note_put "$1" "$(perl -MTime::HiRes=time -e 'printf "%d", time * 1000') $$ -"; }
_aib_codex_launch_forget() { rm -f "sessions/.live/native/${1}.wrapper" 2>/dev/null || true; }

# _aib_codex_notes: "<session> <start> <pid> <owners>" for each note.
_aib_codex_notes() {
    local f sid line
    for f in sessions/.live/native/*.wrapper; do
        [ -f "$f" ] && [ ! -L "$f" ] || continue
        sid="${f##*/}"; sid="${sid%.wrapper}"
        read -r line < "$f" && [[ "$line" =~ ^[0-9]+\ [0-9]+\ .+$ ]] && [ -f "sessions/${sid}.md" ] && echo "$sid $line"
    done
    return 0
}

_aib_codex_file_active() { grep -q '^- \*\*Status\*\*: active' "sessions/${1}.md" 2>/dev/null; }

# _aib_codex_claimed <hash> [running]: the start that already has this Codex session.
# A sandboxed command cannot see whether it still runs, so only the hook asks for that.
_aib_codex_claimed() {
    local sid at pid owners
    while read -r sid at pid owners; do
        case " $owners " in *" $1 "*) ;; *) continue ;; esac
        [ "${2:-}" != running ] || kill -0 "$pid" 2>/dev/null || continue
        echo "$sid"; return 0
    done <<<"$(_aib_codex_notes)"
    return 1
}

# _aib_codex_wrapper_env: AIB_WRAPPER_SESSION_ID when it names a session file here.
_aib_codex_wrapper_env() {
    [ "${AIB_WRAPPER_ROOT:-}" = "$(pwd -P)" ] && [[ "${AIB_WRAPPER_SESSION_ID:-}" =~ ^codex-[a-zA-Z0-9-]+$ ]] \
        && [ -f "sessions/${AIB_WRAPPER_SESSION_ID}.md" ] && echo "$AIB_WRAPPER_SESSION_ID"
}

# _aib_codex_older_start: a start by aib 1.15 or older left no note. As before, its
# environment counts, but only until its session ends.
_aib_codex_older_start() {
    local sid
    sid="$(_aib_codex_wrapper_env)" || return 1
    [ ! -e "sessions/.live/native/${sid}.wrapper" ] && [ ! -e "${AIB_SEAL_DIR}/${sid}.sha256" ] \
        && _aib_codex_file_active "$sid" && echo "$sid"
}

_aib_is_ancestor() {
    local p="$PPID" hops=0
    while [ "${p:-0}" -gt 1 ] && [ "$hops" -lt 12 ]; do
        [ "$p" != "$1" ] || return 0
        p="$(ps -o ppid= -p "$p" 2>/dev/null | tr -d ' ')"; hops=$((hops + 1))
    done
    return 1
}

# _aib_codex_direct: no shared server, so this process runs under the start its
# environment names (/new included).
_aib_codex_direct() {
    local env_sid sid at pid owners
    env_sid="$(_aib_codex_wrapper_env)" || return 1
    while read -r sid at pid owners; do
        if [ "$sid" = "$env_sid" ]; then _aib_is_ancestor "$pid" && echo "$sid"; return; fi
    done <<<"$(_aib_codex_notes)"
    return 1
}

# _aib_codex_match <Codex session>: print each start that may have made it, one per line.
_aib_codex_match() {
    local sid at pid owners born=0 near=""
    # A UUIDv7: its first 48 bits are when Codex made the session (ms).
    if [[ "$1" =~ ^([0-9a-f]{8})-([0-9a-f]{4})-7 ]]; then born=$(( 16#${BASH_REMATCH[1]}${BASH_REMATCH[2]} )); fi
    while read -r sid at pid owners; do
        [ -n "$sid" ] || continue
        if ! kill -0 "$pid" 2>/dev/null; then
            # Killed: the note stays while the file says active, so that the file is not
            # taken for an older start's.
            _aib_codex_file_active "$sid" || _aib_codex_launch_forget "$sid"
            continue
        fi
        case "$owners" in -|\?) ;; *) continue ;; esac
        [ "$born" -ge "$at" ] && [ $((born - at)) -le "$_AIB_CODEX_LAUNCH_WINDOW_MS" ] && _aib_codex_file_active "$sid" || continue
        near="${near}${sid}"$'\n'
        [ "$owners" = - ] || near="${near}?"$'\n'   # possible, but never the one answer
    done <<<"$(_aib_codex_notes)"
    printf '%s' "$near"
}

# _aib_codex_wrapper_of <Codex session>: the start it belongs to, noted for next time.
# Returns 1 when that is not certain; the caller then uses a file of its own.
_aib_codex_wrapper_of() {
    local hash found sid at pid owners
    hash="$(_aib_codex_hash "$1")"
    _aib_codex_claimed "$hash" running && return 0
    [ ! -f "sessions/codex-native-${hash}.md" ] || return 1   # it already has a file of its own
    found="$(_aib_codex_direct)" || found="$(_aib_codex_match "$1")"
    [ -n "$found" ] || { _aib_codex_older_start; return; }
    while read -r sid at pid owners; do
        case $'\n'"$found"$'\n' in *$'\n'"$sid"$'\n'*) ;; *) continue ;; esac
        if [ "$found" = "$sid" ]; then
            case "$owners" in -|\?) owners="" ;; esac
            _aib_codex_note_put "$sid" "$at $pid ${owners:+$owners }$hash" || return 1
            echo "$sid"; return 0
        fi
        # One of several: which one is left can never be told from the others again.
        _aib_codex_note_put "$sid" "$at $pid ?" || true
    done <<<"$(_aib_codex_notes)"
    return 1
}

# _aib_codex_shell_sid: the session of a command Codex runs (CODEX_SESSION_ID), or 1.
_aib_codex_shell_sid() {
    local hash
    hash="$(_aib_codex_hash "$CODEX_SESSION_ID")"
    _aib_codex_claimed "$hash" && return 0
    if [ -f "sessions/codex-native-${hash}.md" ]; then echo "codex-native-${hash}"; return 0; fi
    _aib_codex_direct || _aib_codex_older_start
}

cmd_hook_native_codex() (
    # All output except SessionStart JSON context, Stop JSON and (recall on) the
    # UserPromptSubmit JSON context is intentionally empty.
    local payload event native sid wrapped=false i tmp state
    payload=$(head -c 65536)
    event=$(printf '%s' "$payload" | jq -er '.hook_event_name | select(type=="string")' 2>/dev/null) || exit 0
    [ "$event" != Stop ] || printf '{}\n'
    native=$(printf '%s' "$payload" | jq -er '.session_id | select(type=="string" and length>0 and length<512)' 2>/dev/null) || exit 0
    # Project hooks run in the project cwd. Refuse writes through user-controlled symlinks.
    _aib_is_barrack || exit 0
    for i in sessions sessions/.live sessions/.live/native SESSIONS.md; do [ ! -L "$i" ] || exit 0; done
    mkdir -p sessions/.live/native
    # Bounded project-wide serialization; hooks in one event run concurrently.
    # Not `local`: the EXIT trap must still see it after an early `exit`
    # (a lock left behind silenced every later hook in the barrack).
    lock=sessions/.live/native/index.lock; acquired=false
    for i in {1..20}; do
        if mkdir "$lock" 2>/dev/null; then acquired=true; break; fi
        sleep 0.05
    done
    $acquired || exit 0
    trap 'rmdir "$lock" 2>/dev/null || true' EXIT
    if sid="$(_aib_codex_wrapper_of "$native")"; then wrapped=true
    else sid="codex-native-$(_aib_codex_hash "$native")"; fi
    local ctx="sessions/${sid}.md"
    [ ! -L "$ctx" ] || exit 0
    case "$event" in
        SessionStart)
            ensure_sessions_md
            if [ ! -f "$ctx" ]; then
                # No substitution of arbitrary task text into sed expressions.
                sed -e "s/{{SESSION_ID}}/$sid/g" -e 's/{{CLIENT_NAME}}/Codex CLI/g' \
                    -e "s/{{STARTED}}/$(date '+%Y-%m-%d %H:%M')/g" -e 's/{{TASK}}/(pending)/g' \
                    "$TEMPLATE_DIR/session-context.md" > "$ctx"
            elif ! $wrapped; then
                # Resume reopens an ended file: release its seal only if unchanged.
                _aib_seal_release "$sid" || true
                _sed_inplace "$ctx" -e 's/^- \*\*Status\*\*: completed/- **Status**: active/' -e 's/^- \*\*Ended\*\*:.*/- **Ended**: (active)/'
            fi
            if ! grep -qF "| $sid |" SESSIONS.md; then
                printf '| %s | Codex CLI | %s | %s | (starting) |\n' "$sid" "$(date '+%m-%d %H:%M')" "$(date '+%m-%d %H:%M')" >> SESSIONS.md
            fi
            # Codex's JSON form (issue #30: plain text starting with "[" was
            # parsed as JSON and the hook marked failed).
            local context
            # 1.8.1: the same remediation as Claude's hook start — verdicts for ended
            # sessions nobody checked, then their violations and the last blockers.
            # 1.9.0: plus the approval policy line (agent.yaml `approval`).
            context="$(printf '[AIB SESSION] Your session file: %s/%s\nUpdate Task, Log, Decisions and Blockers during meaningful work. Do not use shared sessions/.active for identity.\n' "$(pwd -P)" "$ctx"
                       _aib_policy_line . "$sid" 2>/dev/null || true
                       _aib_items_lines 2>/dev/null || true
                       _aib_catchup_checks "$sid" 2>/dev/null || true
                       _aib_remediation_report "$sid" 2>/dev/null || true
                       _aib_repeat_report 2>/dev/null || true
                       _aib_seal_report || true)"
            jq -cn --arg c "$context" '{hookSpecificOutput:{hookEventName:"SessionStart",additionalContext:$c}}'
            state=working ;;
        SessionEnd)
            [ -f "$ctx" ] || exit 0
            if ! $wrapped; then
                tmp=$(mktemp sessions/.live/native/.index.XXXXXX)
                grep -vF "| $sid |" SESSIONS.md > "$tmp" || true
                mv "$tmp" SESSIONS.md
                _sed_inplace "$ctx" -e 's/^- \*\*Status\*\*: active/- **Status**: completed/' \
                    -e "s/^- \*\*Ended\*\*: (active)/- **Ended**: $(date '+%Y-%m-%d %H:%M')/"
                # 1.8.1: Codex sessions get the end-of-session checks too (read-only;
                # the next SessionStart catches up if this hook is cut short).
                _aib_record_verdict "$sid" force 2>/dev/null || true
                _aib_seal_write "$sid" || true
            fi
            state=done ;;
        PermissionRequest) state=blocked ;;
        Stop) state=done ;;
        Interrupt) state=done ;;
        UserPromptSubmit|PreToolUse|PostToolUse) state=working ;;
        *) exit 0 ;;
    esac
    [ -f "$ctx" ] || exit 0
    AIB_LIVE_CLIENT=codex aib_live_write "$sid" "$state" "$event" native_hook || true
    # 1.12: the SESSIONS.md row follows the session file at each request and turn end.
    case "$event" in UserPromptSubmit|Stop) _aib_sessions_row_sync "$sid" 2>/dev/null || true ;; esac
    # 1.10 recall at a new request: outside the barrack lock (it only reads, and may
    # take a moment in a large barrack), as JSON (issue #30: Codex reads stdout as JSON).
    if [ "$event" = UserPromptSubmit ] && _aib_recall_enabled; then
        rmdir "$lock" 2>/dev/null || true
        trap - EXIT
        _aib_recall_hook_json codex "$sid" "$payload" 2>/dev/null || true
    fi
)
