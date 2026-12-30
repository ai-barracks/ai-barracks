#!/usr/bin/env bash
# aib git auto schedule (1.20): the one launchd job, for all barracks of this user, that runs
# `aib git auto tick` every 5 minutes. Setting an interval never installs it. Sourced by aib.

_GA_LABEL="com.aibarracks.git-auto"
_GA_TICK=300
_GA_LAUNCHCTL="${AIB_LAUNCHCTL:-launchctl}"

_ga_plist() { printf '%s/Library/LaunchAgents/%s.plist' "$HOME" "$_GA_LABEL"; }
_ga_loaded() { "$_GA_LAUNCHCTL" print "gui/$(id -u)/$_GA_LABEL" >/dev/null 2>&1; }

_ga_schedule_json() {
    local installed=false active=false last=null
    [ ! -f "$(_ga_plist)" ] || installed=true
    ! _ga_loaded || active=true
    last="$(cat "$_GA_HOME/last-tick" 2>/dev/null)" || last=null
    case "$last" in ''|*[!0-9]*) last=null ;; esac
    jq -nc --argjson i "$installed" --argjson a "$active" --argjson l "$last" '{installed:$i, active:$a, last_tick:$l}'
}

# The aib to run later: the name on PATH when it is this one (Homebrew keeps that link
# through updates), else this file.
_ga_self() {
    local here name
    here="$(perl -MCwd=realpath -e 'print realpath(shift)' "$0")"
    name="$(command -v aib 2>/dev/null)" || name=""
    if [ -n "$name" ] && [ "$(perl -MCwd=realpath -e 'print realpath(shift) // ""' "$name")" = "$here" ]; then printf '%s' "$name"; else printf '%s' "$here"; fi
}
_ga_xml() { sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g'; }
_ga_plist_text() {
    local path="" t d
    for t in git jq perl; do
        d="$(dirname "$(command -v "$t")")"
        case ":$path:" in *":$d:"*) ;; *) path="${path:+$path:}$d" ;; esac
    done
    cat <<EOT
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key><string>${_GA_LABEL}</string>
    <key>ProgramArguments</key>
    <array>
        <string>$(_ga_self | _ga_xml)</string><string>git</string><string>auto</string><string>tick</string>
    </array>
    <key>EnvironmentVariables</key>
    <dict><key>PATH</key><string>$(printf '%s:/usr/bin:/bin:/usr/sbin:/sbin' "$path" | _ga_xml)</string></dict>
    <key>StartInterval</key><integer>${_GA_TICK}</integer>
    <key>ProcessType</key><string>Background</string>
    <key>StandardOutPath</key><string>/dev/null</string>
    <key>StandardErrorPath</key><string>/dev/null</string>
</dict>
</plist>
EOT
}

# launchd ends a job in its own time: gone when it says so.
_ga_unload() {
    local n=0
    ! _ga_loaded || "$_GA_LAUNCHCTL" bootout "gui/$(id -u)/$_GA_LABEL" >/dev/null 2>&1 || true
    while _ga_loaded; do n=$((n + 1)); [ "$n" -le 20 ] || { log_err "launchd still has the job"; return 1; }; sleep 0.25; done
}
_ga_schedule_install() {
    local plist tmp dom; plist="$(_ga_plist)"; dom="gui/$(id -u)"
    _ga_not_agent || return 1
    mkdir -p "$(dirname "$plist")" && tmp="$(mktemp "$plist.XXXXXX")" || { log_err "Cannot write $(dirname "$plist")"; return 1; }
    _ga_plist_text > "$tmp" && chmod 644 "$tmp" || { rm -f "$tmp"; return 1; }
    "$_GA_LAUNCHCTL" enable "$dom/$_GA_LABEL" >&2 || { rm -f "$tmp"; log_err "launchd did not enable the job"; return 1; }
    if _ga_loaded && cmp -s "$tmp" "$plist"; then rm -f "$tmp"; log_ok "Already installed: every $((_GA_TICK / 60)) minutes"; return 0; fi
    mv -f "$tmp" "$plist" || { rm -f "$tmp"; log_err "Cannot write $plist"; return 1; }
    _ga_unload || return 1
    "$_GA_LAUNCHCTL" bootstrap "$dom" "$plist" >&2 && _ga_loaded || { log_err "launchd did not take $plist"; return 1; }
    log_ok "Installed: aib looks every $((_GA_TICK / 60)) minutes what is due ($plist)"
}
_ga_schedule_uninstall() {
    local plist; plist="$(_ga_plist)"
    _ga_unload || return 1
    rm -f "$plist" || { log_err "Cannot remove $plist"; return 1; }
    log_ok "Removed. The intervals of the barracks stay set, but nothing runs by itself"
}

_ga_cmd_schedule() {
    local sub="${1:-status}" json=false rc=0
    [ $# -eq 0 ] || shift
    case "${1:-}" in --json) json=true ;; '') ;; *) _ga_usage >&2; return 2 ;; esac
    case "$sub" in
        install) _ga_schedule_install || rc=1 ;;
        uninstall) _ga_schedule_uninstall || rc=1 ;;
        status) ;;
        *) _ga_usage >&2; return 2 ;;
    esac
    if [ "$json" = true ]; then jq -nc --argjson s "$(_ga_schedule_json)" --argjson ok "$([ "$rc" -eq 0 ] && echo true || echo false)" '{schema:1, ok:$ok, schedule:$s}'
    elif [ "$sub" = status ]; then _ga_schedule_json | jq -r 'if .active then "active" elif .installed then "installed, not active" else "not installed" end'; fi
    return "$rc"
}
