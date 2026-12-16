# Finding and installing the agent CLIs aib starts (claude, codex). Sourced by aib.
#
# A GUI app (CommandCenter) runs aib through a login shell, which skips
# ~/.zshrc — where the official installers put their folder on PATH. So on a
# new Mac aib could not find claude, and on another the app ran a stale
# Homebrew Claude (2.1.118) while the terminal ran ~/.local/bin's (2.1.331)
# (2026-11-25). aib looks on PATH first, then in the folders installers use.

# Folders installers put claude/codex in, most specific first.
# AIB_CLIENT_DIRS (colon-separated) replaces the list (tests, unusual setups).
_aib_client_dirs() {
    if [ -n "${AIB_CLIENT_DIRS+x}" ]; then
        printf '%s\n' "$AIB_CLIENT_DIRS" | tr ':' '\n'
        return 0
    fi
    printf '%s\n' "$HOME/.local/bin" "$HOME/.claude/local" /opt/homebrew/bin /usr/local/bin \
        "$HOME/.npm-global/bin" "$HOME/.volta/bin" "$HOME/.bun/bin" \
        "$HOME/.local/share/mise/shims" "$HOME/.asdf/shims"
    # nvm keeps one folder per Node version: newest first.
    { ls -d "$HOME"/.nvm/versions/node/*/bin 2>/dev/null || true; } | sort -r -V
}

# Every install of <client>, one line each: PATH's first, then the folders
# above; two names for one file (a symlink) count once.
_aib_client_all() {
    local name="$1" dir
    {
        command -v "$name" 2>/dev/null || true
        _aib_client_dirs | while IFS= read -r dir; do
            if [ -n "$dir" ] && [ -x "$dir/$name" ] && [ ! -d "$dir/$name" ]; then echo "$dir/$name"; fi
        done
    } | while IFS= read -r path; do
        case "$path" in /*) ;; *) continue ;; esac   # an alias or function name
        printf '%s\t%s\n' "$path" "$(cd "$(dirname "$path")" && realpath "$(basename "$path")" 2>/dev/null || echo "$path")"
    done | awk -F '\t' '!seen[$2]++ { print $1 }'
}

# The install aib runs: PATH's, else the first one found. Fails when none.
_aib_find_client() {
    local first
    first="$(_aib_client_all "$1" | head -1)"
    [ -n "$first" ] || return 1
    echo "$first"
}

# A client that fails --version reports no version; it must not end aib doctor
# (set -e) before the lines after it. One that never answers (codex --version hung
# on a Mac, 2026-12-16) is cut at AIB_CLIENT_TIMEOUT seconds (10). The answer goes
# to a file, not a pipe: a child the client left behind could hold a pipe open.
_aib_client_version() {
    local out tout="${AIB_CLIENT_TIMEOUT:-10}"
    case "$tout" in ''|*[!0-9]*) tout=10 ;; esac
    out="$(mktemp "${TMPDIR:-/tmp}/aib-version.XXXXXX")" || return 0
    perl -e 'alarm shift; exec @ARGV' "$tout" "$1" --version >"$out" 2>/dev/null </dev/null || true
    head -1 "$out" 2>/dev/null || true
    rm -f "$out"
}

# The command that installs <client> the official way, or nothing.
# AIB_INSTALL_<CLIENT>_CMD replaces it (an organization's own installer; tests).
_aib_install_command() {
    case "$1" in
        claude)
            if [ -n "${AIB_INSTALL_CLAUDE_CMD:-}" ]; then echo "$AIB_INSTALL_CLAUDE_CMD"
            elif command -v curl >/dev/null 2>&1; then echo "curl -fsSL https://claude.ai/install.sh | bash"
            fi ;;
        codex)
            if [ -n "${AIB_INSTALL_CODEX_CMD:-}" ]; then echo "$AIB_INSTALL_CODEX_CMD"
            elif command -v brew >/dev/null 2>&1; then echo "brew install --cask codex"
            elif command -v npm >/dev/null 2>&1; then echo "npm install -g @openai/codex"
            fi ;;
    esac
}

# A person can answer: stdin and stderr are a terminal (AIB_ASSUME_TTY=1 in tests).
_aib_can_ask() {
    [ "${AIB_ASSUME_TTY:-}" = 1 ] || { [ -t 0 ] && [ -t 2 ]; }
}

# A missing client: in a terminal, ask and install; otherwise say how.
# Returns 0 only when the client is there afterwards.
_aib_offer_install() {
    local client="$1" name how answer
    name="$(client_name "$client")"
    how="$(_aib_install_command "$client")"
    log_warn "$name is not installed (not on PATH, nor in the usual install folders)"
    if [ -z "$how" ]; then
        log_err "No way to install $name here: install curl, Homebrew or npm first"
        return 1
    fi
    if ! _aib_can_ask; then
        log_info "Install it in a terminal with: $how   (or: aib install $client)"
        return 1
    fi
    printf 'Install %s now with `%s`? [y/N] ' "$name" "$how" >&2
    read -r answer || answer=""
    case "$answer" in
        y|Y|yes|YES|Yes) ;;
        *) log_info "Not installed. Later: aib install $client"; return 1 ;;
    esac
    bash -c "$how" || { log_err "Installing $name failed"; return 1; }
    local path
    path="$(_aib_find_client "$client")" || { log_err "$name installed, but aib cannot find it — open a new terminal and run: aib doctor"; return 1; }
    log_ok "$name installed: $path"
}

# aib install <claude|codex>
cmd_install() {
    local client="${1:-}" path
    case "$client" in claude|codex) ;; *) log_err "Usage: aib install <claude|codex>"; exit 1 ;; esac
    if path="$(_aib_find_client "$client")"; then
        log_ok "$(client_name "$client") is already installed: $path ($(_aib_client_version "$path"))"
        return 0
    fi
    _aib_offer_install "$client" || exit 1
}

# One client's report for aib doctor: each install, the one aib runs first.
_aib_doctor_client() {
    local client="$1" name all count versions path version
    name="$(client_name "$client")"
    all="$(_aib_client_all "$client")"
    if [ -z "$all" ]; then
        log_warn "$name: not installed — aib install $client"
        return 0
    fi
    count="$(printf '%s\n' "$all" | wc -l | tr -d ' ')"
    versions=""
    while IFS= read -r path; do
        version="$(_aib_client_version "$path")"
        versions="$versions$version"$'\n'
        [ -n "$version" ] || version="no answer to --version"
        if [ "$path" = "$(printf '%s\n' "$all" | head -1)" ]; then
            log_ok "$name: $path ($version) — aib runs this one"
        else
            log_info "  also: $path ($version)"
        fi
    done <<<"$all"
    if [ "$count" -gt 1 ] && [ "$(printf '%s' "$versions" | sort -u | grep -c .)" -gt 1 ]; then
        log_warn "$name: $count installs with different versions — a GUI app may run another one than your terminal. Remove the one you do not use."
    fi
}

# The model Codex starts with: the top-level `model` of config.toml (a profile's
# does not count). Echoes "<model><TAB><file>", or nothing when none is set.
_aib_codex_config_model() {
    local cfg="${CODEX_HOME:-$HOME/.codex}/config.toml"
    [ -f "$cfg" ] || return 0
    awk -v q="'" -v f="$cfg" '
        /^[[:space:]]*\[/ { exit }
        /^[[:space:]]*model[[:space:]]*=/ {
            v = $0; sub(/^[^=]*=[[:space:]]*/, "", v)
            c = substr(v, 1, 1)
            if (c == "\"" || c == q) { v = substr(v, 2); sub(c ".*$", "", v) } else sub(/[[:space:]#].*$/, "", v)
            if (v != "") print v "\t" f
            exit }' "$cfg"
}

# 1.12: is the configured Codex model one this account can use? On 2026-12-16 a
# model missing from the catalog made every `codex exec` fail with 400.
# Echoes "<model>\037<file>\037<true|false|null>" (\037, as tabs collapse; null: not set, or the
# catalog could not be read — never reported as wrong). 10 s at most.
_aib_codex_model_state() {
    local codex model="" cfg="" slugs
    IFS=$'\t' read -r model cfg <<<"$(_aib_codex_config_model)" || true
    [ -n "$model" ] || { printf '\037\037null\n'; return 0; }
    codex="$(_aib_find_client codex 2>/dev/null)" || { printf '%s\037%s\037null\n' "$model" "$cfg"; return 0; }
    slugs="$(perl -e 'alarm shift; exec @ARGV' 10 "$codex" debug models </dev/null 2>/dev/null \
             | jq -r '.models[] | .slug // empty' 2>/dev/null)" || slugs=""
    if [ -z "$slugs" ]; then printf '%s\037%s\037null\n' "$model" "$cfg"
    elif printf '%s\n' "$slugs" | grep -qxF -- "$model"; then printf '%s\037%s\037true\n' "$model" "$cfg"
    else printf '%s\037%s\037false\n' "$model" "$cfg"; fi
}

_aib_doctor_codex_model() {
    local model cfg known
    _aib_find_client codex >/dev/null 2>&1 || return 0
    IFS=$'\037' read -r model cfg known <<<"$(_aib_codex_model_state)" || true
    if [ -z "$model" ]; then log_info "Codex model: account default (no model in config.toml)"; return 0; fi
    case "$known" in
        true)  log_ok "Codex model: $model ($cfg)" ;;
        false) log_warn "Codex model: $model is not in this account's model list ($cfg) — codex fails with it. Pick one from \`codex debug models\` or remove the line" ;;
        *)     log_info "Codex model: $model — not checked (codex could not list its models)" ;;
    esac
}

# aib doctor: what aib and CommandCenter will run on this Mac.
cmd_doctor() {
    if [ "${1:-}" = --json ]; then
        declare -F _aib_doctor_json >/dev/null || { log_err "doctor --json unavailable (reinstall aib)"; return 1; }
        _aib_doctor_json; return $?
    fi
    if declare -F _aib_doctor_self >/dev/null; then _aib_doctor_self; else log_info "aib $AIB_VERSION ($SCRIPT_DIR/aib)"; fi
    if command -v jq >/dev/null 2>&1; then log_ok "jq: $(command -v jq)"; else log_err "jq: not installed (brew install jq)"; fi
    _aib_doctor_client claude
    _aib_doctor_client codex
    _aib_doctor_codex_model
    _aib_doctor_hooks
    # 1.9.0: memory features that keep learning outside RULES.md.
    if declare -F _aib_doctor_memory_text >/dev/null; then _aib_doctor_memory_text; fi
}

# Hook wiring for aib doctor (Claude: user settings; Codex: user hooks.json).
_aib_doctor_hooks() {
    local claude_settings="${AIB_CLAUDE_SETTINGS:-$HOME/.claude/settings.json}"
    if jq -e '[.hooks.SessionStart[]?.hooks[]?.command] | any(. == "aib hook start claude")' "$claude_settings" >/dev/null 2>&1; then
        log_ok "Claude hooks: $claude_settings"
    else
        log_warn "Claude hooks: not set — run aib init in a barrack"
    fi
    local codex_hooks
    codex_hooks="$(_aib_codex_user_hooks_file)"
    if _aib_codex_hooks_present "$codex_hooks"; then
        log_ok "Codex hooks: $codex_hooks — trust them once in Codex: /hooks"
    else
        log_warn "Codex hooks: not set — aib hooks codex install --user"
    fi
}
