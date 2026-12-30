#!/usr/bin/env bash
# Making and adding barracks (aib 1.9.0). Sourced by bin/aib.
#
#   aib defaults get [key] [--json] | set <key> <value>   personal defaults for NEW barracks
#   aib init <path> --purpose T --done T... --approval risky|all --claude-memory off|keep
#            [--check CMD] [--no-git]       (--check and its candidates in the preview: 1.13)
#   aib init <path> --dry-run [--json]    what init would create or change (nothing written)
#   aib sync [path] --dry-run --json      the same for sync, plus the GROWTH.md correction policy
#   aib sync [path] --growth-policy       switch GROWTH.md's correction rows to the 1.9.0 policy
#   aib barracks add <path> [--json]      register an existing barrack; no project file changes
#   aib doctor --json                     clients, hooks, Claude auto memory, Codex memories, recall
#
# The previews run the real init/sync file steps on a scratch copy of the files
# they may touch, then compare: CommandCenter shows exactly what the CLI does.

# --- Personal defaults: ~/.aib/defaults.json -------------------------------------
# approval and claude_memory: only the first value for a barrack made on this
# machine; never written into shared files by themselves, never applied to
# existing barracks. recall (1.10): a switch for this machine — every barrack, at
# the next request (a personal experiment, not a barrack setting).
_aib_defaults_file() { echo "${AIB_DEFAULTS:-$HOME/.aib/defaults.json}"; }

_AIB_DEFAULT_KEYS="approval recall items usage claude_memory"
_aib_default_allowed() {  # <key> <value>
    case "$1:$2" in
        approval:risky|approval:all|recall:on|recall:off|items:on|items:off|usage:on|usage:off|claude_memory:off|claude_memory:keep) return 0 ;;
        *) return 1 ;;
    esac
}

_aib_defaults_json() {
    local f raw='{}'
    f="$(_aib_defaults_file)"
    [ -f "$f" ] && raw=$(jq -c 'if type == "object" then . else {} end' "$f" 2>/dev/null) || raw='{}'
    [ -n "$raw" ] || raw='{}'
    jq -c '{approval: (if .approval == "all" then "all" else "risky" end),
            recall: (if .recall == "on" then "on" else "off" end),
            items: (if .items == "on" then "on" else "off" end),
            usage: (if .usage == "off" then "off" else "on" end),
            claude_memory: (if .claude_memory == "off" then "off" else "keep" end)}' <<<"$raw"
}

_aib_default() { _aib_defaults_json | jq -r --arg k "$1" '.[$k] // empty'; }

cmd_defaults() {
    local sub="${1:-get}"; [ $# -gt 0 ] && shift
    local f; f="$(_aib_defaults_file)"
    case "$sub" in
        get)
            local key="" json=false
            while [ $# -gt 0 ]; do
                case "$1" in --json) json=true ;; -*) log_err "Unknown option: $1"; return 1 ;; *) key="$1" ;; esac
                shift
            done
            if [ -n "$key" ]; then
                [[ " $_AIB_DEFAULT_KEYS " == *" $key "* ]] || { log_err "Unknown key: $key ($_AIB_DEFAULT_KEYS)"; return 1; }
                _aib_default "$key"
            elif $json; then
                _aib_defaults_json | jq -c --arg f "$f" --argjson saved "$([ -f "$f" ] && echo true || echo false)" '{schema: 1} + . + {file: $f, saved: $saved}'
            else
                _aib_defaults_json | jq -r 'to_entries[] | "\(.key)=\(.value)"'
                [ -f "$f" ] || echo "(not saved yet: $f)" >&2
            fi ;;
        set)
            [ $# -eq 2 ] || { log_err "Usage: aib defaults set <key> <value>"; return 1; }
            _aib_default_allowed "$1" "$2" || { log_err "Invalid: $1=$2 (approval risky|all, recall on|off, items on|off, usage on|off, claude_memory off|keep)"; return 1; }
            mkdir -p "$(dirname "$f")" || return 1
            local cur tmp
            cur=$(jq -c 'if type == "object" then . else {} end' "$f" 2>/dev/null) || cur='{}'
            [ -n "$cur" ] || cur='{}'
            tmp="$(mktemp "$f.XXXXXX")" || return 1
            jq --arg k "$1" --arg v "$2" '.[$k] = $v' <<<"$cur" > "$tmp" && mv "$tmp" "$f" || { rm -f "$tmp"; return 1; }
            if [ "$1" = recall ]; then log_ok "recall=$2 (every barrack on this machine, from the next request)"
            elif [ "$1" = items ]; then log_ok "items=$2 (every barrack on this machine, from the next session)"
            elif [ "$1" = usage ]; then log_ok "usage=$2 (daily collection on this machine, from the next session; aib usage itself always reads)"
            else log_ok "$1=$2 (new barracks on this machine; existing ones keep theirs)"; fi ;;
        -h|--help|*)
            echo "Usage: aib defaults get [key] [--json] | set <key> <value>"
            echo "  approval risky|all      실행 전 승인 (새 배럭의 agent.yaml approval)"
            echo "  claude_memory off|keep  새 배럭에서 Claude 자동 메모리 끄기/유지"
            echo "  recall on|off           새 요청마다 관련 기록 찾기 — 이 Mac의 모든 배럭, 바로 적용 (aib 1.10 실험, aib recall --help)"
            echo "  items on|off            에이전트에게 결정·결과 표식을 쓰게 하기 — 이 Mac의 모든 배럭, 다음 세션부터 (aib 1.17 실험, aib items --help)"
            echo "  usage on|off            세션을 시작할 때 하루 한 번 토큰 합계 모으기 — 이 Mac 전체, 기본 켬 (aib 1.19, aib usage --help)"
            [ "$sub" = -h ] || [ "$sub" = --help ] ;;
    esac
}

# First interactive `aib init` on a machine with no defaults: ask twice, save.
# Never in a pipe, CommandCenter (no tty), Homebrew or with AIB_NO_PROMPT=1.
_aib_defaults_first_run() {
    local f a m
    f="$(_aib_defaults_file)"
    [ -f "$f" ] && return 0
    [ "${AIB_NO_PROMPT:-0}" = 1 ] && return 0
    [ -t 0 ] && [ -t 2 ] || return 0
    echo "" >&2
    echo "새 배럭의 개인 기본값 (이 기기의 새 배럭에만 적용 · 기존 설정 유지, 나중에: aib defaults set)" >&2
    printf '  실행 전 승인 — 1) 위험한 작업만 (기본)  2) 모든 실행 요청 (Claude는 plan mode): ' >&2
    read -r a || a=""
    printf '  Claude 자동 메모리 — 1) 유지 (기본)  2) 새 배럭에서 끄기 (교정이 RULES.md 대신 기기 로컬에 쌓이지 않게): ' >&2
    read -r m || m=""
    cmd_defaults set approval "$([ "$a" = 2 ] && echo all || echo risky)" >/dev/null 2>&1 || true
    cmd_defaults set claude_memory "$([ "$m" = 2 ] && echo off || echo keep)" >/dev/null 2>&1 || true
    log_ok "Saved $(_aib_defaults_file)"
}

# --- Applying init options ----------------------------------------------------------
# _aib_md_section_set <file> <heading>: replace the body of "## <heading>" with stdin,
# but only while it is empty or still the template's text. Exit 5 when the user wrote
# their own (kept), 4 when there is no such heading.
_aib_md_section_set() {
    "${AIB_PERL:-perl}" -CSDA -e '
        my ($file, $heading, $tpl) = @ARGV;
        local $/;
        my $body = <STDIN>; $body =~ s/\s+\z//;
        my $section = sub {
            my ($t) = @_;
            return $t =~ /^## \Q$heading\E[ \t\r]*\n(.*?)(?=^## |^<!-- AIB:SOUL:END -->|\z)/ms ? ($1, $-[1], $+[1]) : ();
        };
        my $norm = sub { my $s = shift // ""; $s =~ s/<!--.*?-->//gs; $s =~ s/\s+/ /g; $s =~ s/^ | $//g; $s };
        open(my $in, "<", $file) or exit 3; my $t = <$in>; close $in;
        open(my $tin, "<", $tpl) or exit 3; my $tt = <$tin>; close $tin;
        my ($cur, $s, $e) = $section->($t) or exit 4;
        my ($def) = $section->($tt);
        exit 5 unless $norm->($cur) eq "" || $norm->($cur) eq $norm->($def);
        my $new = "$body\n\n"; $new =~ s/\n/\r\n/g if substr($t, 0, $s) =~ /\r\n\z/;   # as the file does it
        substr($t, $s, $e - $s) = $new;
        my $mode = (stat $file)[2];
        my $tmp = "$file.tmp.$$";
        open(my $out, ">", $tmp) or exit 3; print $out $t; close($out) or exit 3;
        chmod($mode & 07777, $tmp) if defined $mode;
        rename($tmp, $file) or do { unlink $tmp; exit 3 };
    ' "$1" "$2" "$TEMPLATE_DIR/SOUL.md"
}

# _aib_yaml_set_line <file> <key> <line>: replace the top-level "<key>:" line (or append).
_aib_yaml_set_line() {
    "${AIB_PERL:-perl}" -CSDA -e '
        my ($file, $key, $line) = @ARGV;
        local $/;
        open(my $in, "<", $file) or exit 3; my $t = <$in>; close $in;
        $t .= "\n" if length $t && $t !~ /\n\z/;
        $t =~ s/^\Q$key\E:.*$/$line/m or $t .= "$line\n";
        my $mode = (stat $file)[2];
        my $tmp = "$file.tmp.$$";
        open(my $out, ">", $tmp) or exit 3; print $out $t; close($out) or exit 3;
        chmod($mode & 07777, $tmp) if defined $mode;
        rename($tmp, $file) or do { unlink $tmp; exit 3 };
    ' "$@"
}

_aib_yaml_quote() { local s="${1//\\/\\\\}"; s="${s//\"/\\\"}"; printf '"%s"' "$(printf '%s' "$s" | tr '\n\r' '  ')"; }

# _aib_claude_settings_merge <target> <jq filter>: the barrack's .claude/settings.json.
_aib_claude_settings_merge() {
    local f="$1/.claude/settings.json" cur tmp
    if [ -L "$1/.claude" ] || [ -L "$f" ]; then log_warn "$f is a symlink — not changed"; return 1; fi
    mkdir -p "$1/.claude" || return 1
    if [ -f "$f" ]; then
        cur=$(jq -c 'if type == "object" then . else error("not an object") end' "$f" 2>/dev/null) \
            || { log_warn "$f is not a JSON object — not changed"; return 1; }
    else
        cur='{}'
    fi
    tmp="$(mktemp "$f.XXXXXX")" || return 1
    if jq "$2" <<<"$cur" > "$tmp" 2>/dev/null && jq empty "$tmp" 2>/dev/null; then
        [ -f "$f" ] && chmod "$(_aib_file_mode "$f")" "$tmp" 2>/dev/null
        [ -f "$f" ] || chmod 644 "$tmp"
        mv "$tmp" "$f"
    else
        rm -f "$tmp"; return 1
    fi
}

_aib_file_mode() { "${AIB_PERL:-perl}" -e 'printf "%o\n", (stat $ARGV[0])[2] & 07777' "$1"; }

_AIB_APPROVAL_COMMENT="  # 실행 전 승인 — risky: 위험한 작업만 확인 | all: 모든 실행 요청 전 계획·승인 (Claude는 plan mode)"

_AIB_CHECK_COMMENT="  # 확인 명령 — 이 배럭의 작업이 맞는지 보는 명령 (예: tests/run.sh). 세션 시작 때 알리고, 끝낼 때 Check에 그 결과를 적는다"

# _aib_init_options <target> <purpose set?> <purpose> <approval|""> <memory|""> <check|""> [done...]
# (bin/aib runs with set -e: every step that may fail is in an || or && list.)
_aib_init_options() {
    local target="$1" have_purpose="$2" purpose="$3" approval="$4" memory="$5" check="$6" rc
    shift 6
    if [ "$have_purpose" = true ] && [ -n "$purpose" ]; then
        rc=0; printf '%s\n' "$(printf '%s' "$purpose" | tr '\n\r' '  ')" | _aib_md_section_set "$target/SOUL.md" Purpose || rc=$?
        case $rc in 0) log_ok "SOUL.md Purpose" ;; 5) log_warn "SOUL.md Purpose already written — kept" ;; *) log_warn "SOUL.md Purpose not set ($rc)" ;; esac
        if grep -qx 'description: "AI workspace powered by AI Barracks"' "$target/agent.yaml" 2>/dev/null; then
            _aib_yaml_set_line "$target/agent.yaml" description "description: $(_aib_yaml_quote "$purpose")" && log_ok "agent.yaml description (routing)"
        fi
    fi
    if [ $# -gt 0 ]; then
        local item
        rc=0
        for item in "$@"; do printf -- '- %s\n' "$(printf '%s' "$item" | tr '\n\r' '  ')"; done | _aib_md_section_set "$target/SOUL.md" "Done Criteria" || rc=$?
        case $rc in 0) log_ok "SOUL.md Done Criteria" ;; 5) log_warn "SOUL.md Done Criteria already written — kept" ;; *) log_warn "SOUL.md Done Criteria not set ($rc)" ;; esac
    fi
    if [ -n "$approval" ]; then
        _aib_yaml_set_line "$target/agent.yaml" approval "approval: ${approval}${_AIB_APPROVAL_COMMENT}" && log_ok "agent.yaml approval: $approval"
        if [ "$approval" = all ]; then
            # Stricter than the default, so a shared file may say it (Claude reads it as
            # the start mode; a person can still leave plan mode per session).
            _aib_claude_settings_merge "$target" '.permissions = ((.permissions // {}) + {defaultMode: "plan"})' \
                && log_ok ".claude/settings.json permissions.defaultMode: plan (Claude starts in plan mode)"
        fi
    fi
    if [ -n "$check" ]; then
        _aib_yaml_set_line "$target/agent.yaml" check "check: $(_aib_yaml_quote "$check")${_AIB_CHECK_COMMENT}" && log_ok "agent.yaml check: $check"
    fi
    if [ "$memory" = off ]; then
        _aib_claude_settings_merge "$target" '.autoMemoryEnabled = false' \
            && log_ok ".claude/settings.json autoMemoryEnabled: false (corrections go to RULES.md, not a machine-local memory)"
    fi
    return 0
}

# --- Check command candidates (1.13) -------------------------------------------------
# _aib_check_candidates <dir>: [{command, source}] from the folder's files alone — nothing
# is run. Fixed order; a folder that does not exist has none.
_aib_check_candidates() {
    local d="$1"
    {
        [ -f "$d/tests/run.sh" ] && [ -x "$d/tests/run.sh" ] && printf '%s\t%s\n' "tests/run.sh" "tests/run.sh"
        if [ -f "$d/package.json" ] && jq -e '(.scripts.test // "") as $t | ($t | type) == "string" and $t != ""
                and ($t | test("no test specified") | not)' "$d/package.json" >/dev/null 2>&1; then
            printf '%s\t%s\n' "npm test" "package.json"
        fi
        [ -f "$d/Makefile" ] && grep -q '^test[[:space:]]*:' "$d/Makefile" 2>/dev/null && printf '%s\t%s\n' "make test" "Makefile"
        if [ -f "$d/pytest.ini" ]; then printf '%s\t%s\n' "pytest" "pytest.ini"
        elif [ -f "$d/pyproject.toml" ] && grep -qF '[tool.pytest' "$d/pyproject.toml" 2>/dev/null; then printf '%s\t%s\n' "pytest" "pyproject.toml"
        elif [ -f "$d/setup.cfg" ] && grep -qF '[tool:pytest]' "$d/setup.cfg" 2>/dev/null; then printf '%s\t%s\n' "pytest" "setup.cfg"
        fi
        [ -f "$d/Package.swift" ] && printf '%s\t%s\n' "swift test" "Package.swift"
        [ -f "$d/Cargo.toml" ] && printf '%s\t%s\n' "cargo test" "Cargo.toml"
        [ -f "$d/go.mod" ] && printf '%s\t%s\n' "go test ./..." "go.mod"
    } | jq -R -s -c '[split("\n")[] | select(length > 0) | split("\t") | {command: .[0], source: .[1]}]'
}

# --- Previews: run the real steps on a scratch copy, then compare -------------------
_aib_preview_paths() {
    printf '%s\n' SESSIONS.md .gitignore agent.yaml SOUL.md RULES.md GROWTH.md CLAUDE.md AGENTS.md GEMINI.md .claude/settings.json
    (cd "$TEMPLATE_DIR" && find . -type f -not -name .sync-manifest -not -name .managed-hashes -not -name .DS_Store -not -name '._*' | sed 's|^\./||')
}

# _aib_preview_copy <src> <dst>: the files init/sync may touch (dst is <tmp>/<same basename>,
# since both use the folder name).
_aib_preview_copy() {
    local src="$1" dst="$2" rel d
    mkdir -p "$dst" || return 1
    [ -d "$src" ] || return 0
    while IFS= read -r rel; do
        [ -n "$rel" ] || continue
        if [ -e "$src/$rel" ] || [ -L "$src/$rel" ]; then
            [ -d "$src/$rel" ] && ! [ -L "$src/$rel" ] && continue
            mkdir -p "$dst/$(dirname "$rel")" && cp -P "$src/$rel" "$dst/$rel" 2>/dev/null || true
        fi
    done < <(_aib_preview_paths | sort -u)
    for d in wiki wiki/topics sessions docs; do [ -d "$src/$d" ] && mkdir -p "$dst/$d"; done
    for d in skills .claude/skills .agents/skills; do
        [ -d "$src/$d" ] && ! [ -L "$src/$d" ] && { mkdir -p "$dst/$d"; cp -RP "$src/$d/." "$dst/$d/" 2>/dev/null || true; }
    done
    return 0
}

# _aib_preview_diff <before> <after>: [{path, action: create|update|keep}]
_aib_preview_diff() {
    local before="$1" after="$2" rel action
    (cd "$after" && find . \( -type f -o -type l \) | sed 's|^\./||' | LC_ALL=C sort) | while IFS= read -r rel; do
        if ! [ -e "$before/$rel" ] && ! [ -L "$before/$rel" ]; then action=create
        elif [ -L "$after/$rel" ] || [ -L "$before/$rel" ]; then
            [ "$(readlink "$after/$rel")" = "$(readlink "$before/$rel")" ] && action=keep || action=update
        elif cmp -s "$before/$rel" "$after/$rel"; then action=keep
        else action=update; fi
        printf '%s\t%s\n' "$action" "$rel"
    done | jq -R -s -c '[split("\n")[] | select(length > 0) | split("\t") | {action: .[0], path: .[1]}]'
}

# 1.11.0: [{path, status}] for every managed template, as the barrack is now
# (missing|current|outdated|modified — see _aib_managed_status in bin/aib).
_aib_managed_json() {
    local target="$1" rel strategy
    while IFS=: read -r rel strategy; do
        [ "$strategy" = managed ] || continue
        printf '%s\t%s\n' "$rel" "$(_aib_managed_status "$target" "$rel")"
    done < <(grep -v '^#' "$TEMPLATE_DIR/.sync-manifest") \
        | jq -R -s -c '[split("\n")[] | select(length > 0) | split("\t") | {path: .[0], status: .[1]}]'
}

# The Purpose line and Done Criteria bullets as the agent will read them.
_aib_soul_json() {
    local f="$1/SOUL.md"
    [ -f "$f" ] || { echo '{"purpose":null,"done_criteria":[]}'; return 0; }
    # (use utf8: the "(미정" literal below must be characters, like the file it is
    # matched against — without it a placeholder Purpose read as written, 1.9–1.12.)
    "${AIB_PERL:-perl}" -CSDA -MJSON::PP -e '
        use utf8;
        local $/; open(my $in, "<", $ARGV[0]) or exit 3; my $t = <$in>;
        my $sec = sub { my $h = shift; $t =~ /^## \Q$h\E[ \t\r]*\n(.*?)(?=^## |^<!-- AIB:SOUL:END -->|\z)/ms ? $1 : "" };
        (my $p = $sec->("Purpose")) =~ s/<!--.*?-->//gs;
        my ($line) = grep { /\S/ } split /\n/, $p;
        $line = undef if defined $line && $line =~ /^\s*\(미정/;
        $line =~ s/^\s+|\s+$//g if defined $line;
        (my $d = $sec->("Done Criteria")) =~ s/<!--.*?-->//gs;
        my @d = map { s/^\s*[-*]\s+//r } grep { /^\s*[-*]\s+\S/ } split /\r?\n/, $d;
        print JSON::PP->new->canonical->encode({ purpose => $line, done_criteria => \@d });
    ' "$f"
}

_aib_yaml_value() {  # <file> <key>: the top-level scalar, unquoted, comment removed
    sed -n "s/^$2:[[:space:]]*//p" "$1" 2>/dev/null | head -1 | sed 's/[[:space:]]#.*$//; s/^"\(.*\)"$/\1/; s/[[:space:]]*$//'
}

# _aib_preview <kind: init|sync> <target> <json?> <git: on|off for init, - for sync> <step args...>
_aib_preview() {
    local kind="$1" target="$2" json="$3" git_mode="$4" scratch name before after files exists=false git_plan='null'; shift 4
    [ -f "$target/agent.yaml" ] && exists=true
    name="$(basename "$(cd "$target" 2>/dev/null && pwd || echo "$target")")"
    scratch="$(mktemp -d "${TMPDIR:-/tmp}/aib-preview.XXXXXX")" || return 1
    before="$scratch/before/$name"; after="$scratch/after/$name"
    _aib_preview_copy "$target" "$before" && _aib_preview_copy "$target" "$after" || { rm -rf "$scratch"; return 1; }
    # (set -e in bin/aib: a step that fails here shows up in the comparison, not as an exit.)
    if [ "$kind" = init ]; then
        ( _aib_init_files "$after" && _aib_init_options "$after" "$@" ) >/dev/null 2>&1 || true
    else
        ( _aib_sync_files "$after" false
          if [ "${1:-}" = growth ]; then _aib_growth_policy_apply "$after"; fi ) >/dev/null 2>&1 || true
    fi
    files="$(_aib_preview_diff "$before" "$after")"
    if [ "$kind" = init ]; then
        local plan; plan="$(_aib_git_plan "$target" "$git_mode")"
        git_plan=$(jq -cn --arg s "${plan%%$'\t'*}" --arg d "${plan#*$'\t'}" \
            '{state: $s, toplevel: (if $s == "existing" then $d else null end), message: (if $s == "unknown" then $d else null end)}')
    fi
    local out
    out=$(jq -cn --arg kind "$kind" --arg target "$target" --argjson exists "$exists" --argjson files "$files" \
        --argjson soul "$(_aib_soul_json "$after")" \
        --argjson managed "$(_aib_managed_json "$before")" \
        --arg description "$(_aib_yaml_value "$after/agent.yaml" description)" \
        --arg approval "$(_aib_approval_policy "$after")" \
        --arg check "$(_aib_check_value "$after")" \
        --argjson candidates "$(_aib_check_candidates "$target")" \
        --arg policy "$(_aib_policy_line "$after")" \
        --arg growth "$(_aib_growth_policy "$before")" \
        --arg growth_after "$(_aib_growth_policy "$after")" \
        --arg protocol "$(cat "$TEMPLATE_DIR/session-memory-protocol.md")" \
        --arg settings "$(cat "$after/.claude/settings.json" 2>/dev/null)" \
        --arg settings_before "$(cat "$before/.claude/settings.json" 2>/dev/null)" --argjson git "$git_plan" '
        {schema: 1, kind: $kind, target: $target, barrack_exists: $exists,
         files: $files,
         managed_skills: $managed,
         summary: {create: [$files[] | select(.action == "create")] | length,
                   update: [$files[] | select(.action == "update")] | length,
                   keep:   [$files[] | select(.action == "keep")] | length},
         soul: $soul, agent: {description: $description, approval: $approval, check: $check},
         detected: {check_candidates: $candidates},
         claude_settings: (if $settings == "" then null else ($settings | fromjson? // null) end),
         claude_settings_changed: ($settings != $settings_before),
         growth_policy: {current: $growth, after: $growth_after, update_available: ($growth == "legacy")},
         git: $git,
         prompt_preview: {policy_line: $policy, protocol: $protocol}}')
    rm -rf "$scratch"
    if [ "$json" = true ]; then printf '%s\n' "$out"; return 0; fi
    jq -r '
        "\(.kind) preview — \(.target)\(if .barrack_exists then " (existing barrack)" else "" end): \(.summary.create) create, \(.summary.update) update, \(.summary.keep) keep",
        (.files[] | select(.action != "keep") | "  \(.action)  \(.path)"),
        (if .git == null then empty
         elif .git.state == "init" then "  git     init — a new repository, no commit"
         elif .git.state == "existing" then "  git     inside the repository at \(.git.toplevel)"
         elif .git.state == "off" then "  git     skipped (--no-git)"
         elif .git.state == "no_git" then "  git     not installed — the barrack will not be a repository"
         else "  git     could not tell (\(.git.message)) — left as it is" end),
        (if .growth_policy.update_available then "  GROWTH.md: 교정 정책이 옛 문구입니다 — 바꾸려면 aib sync --growth-policy (선택)" else empty end)' <<<"$out" >&2
}

# --- GROWTH.md correction policy: the user's choice to switch ------------------------
_aib_growth_policy_apply() {
    local f="$1/GROWTH.md" new1 new2
    [ "$(_aib_growth_policy "$1")" = legacy ] || return 2
    new1="$(grep -F '| 사용자의 교정 (' "$TEMPLATE_DIR/GROWTH.md")"
    new2="$(grep -F '| 같은 취지의 독립된 교정 2회' "$TEMPLATE_DIR/GROWTH.md")"
    [ -n "$new1" ] && [ -n "$new2" ] || return 1
    "${AIB_PERL:-perl}" -CSDA -e '
        my ($file, $o1, $n1, $o2, $n2) = @ARGV;
        local $/; open(my $in, "<", $file) or exit 3; my $t = <$in>; close $in;
        $t =~ s/^\Q$o1\E[ \t]*$/$n1/m or exit 4;
        $t =~ s/^\Q$o2\E[ \t]*$/$n2/m;
        my $mode = (stat $file)[2]; my $tmp = "$file.tmp.$$";
        open(my $out, ">", $tmp) or exit 3; print $out $t; close($out) or exit 3;
        chmod($mode & 07777, $tmp) if defined $mode;
        rename($tmp, $file) or do { unlink $tmp; exit 3 };
    ' "$f" "$_AIB_GROWTH_OLD_CORRECTION_ROW" "$new1" "$_AIB_GROWTH_OLD_REPEAT_ROW" "$new2"
}

# --- aib barracks add: register only ------------------------------------------------
cmd_barracks_add() {
    local path="" json=false
    while [ $# -gt 0 ]; do
        case "$1" in --json) json=true ;; -*) log_err "Unknown option: $1"; return 1 ;; *) path="$1" ;; esac
        shift
    done
    [ -n "$path" ] || { log_err "Usage: aib barracks add <path> [--json]"; return 1; }
    [ -d "$path" ] || { log_err "Not a folder: $path"; return 1; }
    path="$(cd "$path" && pwd)"
    [ -f "$path/agent.yaml" ] || { log_err "Not a barrack (no agent.yaml): $path — make one with aib init"; return 1; }
    local registered=true
    if [ "${AIB_REGISTER_FORCE:-0}" != "1" ] && _is_ephemeral_path "$path"; then
        registered=false; log_warn "Temporary folder: not registered (AIB_REGISTER_FORCE=1 to register)"
    else
        register_barrack "$path" >/dev/null 2>&1 || registered=false
    fi
    local approval_src=default
    grep -q '^approval:' "$path/agent.yaml" && approval_src=agent.yaml
    local out
    out=$(jq -cn --arg path "$path" --arg name "$(basename "$path")" --argjson registered "$registered" \
        --argjson soul "$(_aib_soul_json "$path")" --arg approval "$(_aib_approval_policy "$path")" --arg asrc "$approval_src" \
        --arg description "$(_aib_yaml_value "$path/agent.yaml" description)" \
        --arg version "$(_aib_yaml_value "$path/agent.yaml" aib_version)" \
        --arg growth "$(_aib_growth_policy "$path")" '
        {schema: 1, path: $path, name: $name, registered: $registered, files_changed: 0,
         purpose: {value: $soul.purpose, source: (if $soul.purpose then "SOUL.md" else null end)},
         done_criteria: $soul.done_criteria,
         approval: {value: $approval, source: $asrc},
         description: $description, aib_version: $version, growth_policy: $growth}')
    if $json; then printf '%s\n' "$out"; return 0; fi
    $registered && log_ok "Registered $path (project files unchanged)"
    jq -r '"  목적: \(.purpose.value // "(SOUL.md에 없음)")\(if .purpose.source then " — " + .purpose.source else "" end)",
           "  실행 전 승인: \(.approval.value) — \(.approval.source)",
           (if .growth_policy == "legacy" then "  GROWTH.md 교정 정책이 옛 문구입니다 — aib sync --dry-run 으로 차이를 보세요" else empty end)' <<<"$out" >&2
}

# --- Claude auto memory and Codex memories -------------------------------------------
_aib_claude_dir() { echo "${CLAUDE_CONFIG_DIR:-$HOME/.claude}"; }

# Claude Code keeps a project's memory under projects/<cwd, every other character '-'>.
_aib_claude_memory_file() {
    local dir="${1:-.}" base enc p
    base="$(_aib_claude_dir)/projects"
    for p in "$(cd "$dir" && pwd)" "$(cd "$dir" && pwd -P)"; do
        enc="$(printf '%s' "$p" | sed 's/[^A-Za-z0-9]/-/g')"
        [ -f "$base/$enc/memory/MEMORY.md" ] && { echo "$base/$enc/memory/MEMORY.md"; return 0; }
    done
    enc="$(printf '%s' "$(cd "$dir" && pwd)" | sed 's/[^A-Za-z0-9]/-/g')"
    echo "$base/$enc/memory/MEMORY.md"
    return 1
}

# Effective autoMemoryEnabled for <dir>: env, then local > project > user settings.
# Prints "<true|false> <source>".
_aib_claude_memory_state() {
    local dir="${1:-.}" f v
    if [ "${CLAUDE_CODE_DISABLE_AUTO_MEMORY:-}" = 1 ]; then echo "false env:CLAUDE_CODE_DISABLE_AUTO_MEMORY"; return 0; fi
    for f in "$dir/.claude/settings.local.json" "$dir/.claude/settings.json" "${AIB_CLAUDE_SETTINGS:-$(_aib_claude_dir)/settings.json}"; do
        v=$(jq -r 'if type == "object" and has("autoMemoryEnabled") then (.autoMemoryEnabled | tostring) else empty end' "$f" 2>/dev/null) || continue
        [ -n "$v" ] && { echo "$v $f"; return 0; }
    done
    echo "true default"
}

# The part of MEMORY.md Claude loads at start: the first 200 lines, at most 25KB.
_aib_claude_memory_loaded_bytes() {
    [ -f "$1" ] || { echo 0; return 0; }
    head -n 200 "$1" | head -c 25600 | wc -c | tr -d ' '
}

_aib_codex_memories_state() {
    local cfg="${CODEX_HOME:-$HOME/.codex}/config.toml"
    [ -f "$cfg" ] || { echo "false default"; return 0; }
    awk '
        /^\[/ { sec = $0; gsub(/[[:space:]]/, "", sec) }
        { line = $0; gsub(/[[:space:]]/, "", line) }
        (sec == "[features]" && line ~ /^memories=/) || line ~ /^features\.memories=/ {
            v = line; sub(/^.*=/, "", v); sub(/#.*/, "", v); print v; exit }
    ' "$cfg" | { read -r v || true; case "$v" in true) echo "true $cfg" ;; false) echo "false $cfg" ;; *) echo "false default" ;; esac; }
}

_aib_doctor_json() {
    local claude codex cmem cmem_src mfile mbytes=0 xmem xmem_src hooks_claude=false hooks_codex=false rec=false rec_src=none
    claude="$(_aib_find_client claude 2>/dev/null || true)"
    codex="$(_aib_find_client codex 2>/dev/null || true)"
    read -r cmem cmem_src <<<"$(_aib_claude_memory_state .)"
    mfile="$(_aib_claude_memory_file . 2>/dev/null)" && mbytes=$(_aib_claude_memory_loaded_bytes "$mfile")
    read -r xmem xmem_src <<<"$(_aib_codex_memories_state)"
    declare -F _aib_recall_state >/dev/null && read -r rec rec_src <<<"$(_aib_recall_state)"
    jq -e '[.hooks.SessionStart[]?.hooks[]?.command] | any(. == "aib hook start claude")' "${AIB_CLAUDE_SETTINGS:-$HOME/.claude/settings.json}" >/dev/null 2>&1 && hooks_claude=true
    declare -F _aib_codex_user_hooks_file >/dev/null && _aib_codex_hooks_present "$(_aib_codex_user_hooks_file)" && hooks_codex=true
    local xm_model="" xm_cfg="" xm_known=null
    declare -F _aib_codex_model_state >/dev/null && IFS=$'\037' read -r xm_model xm_cfg xm_known <<<"$(_aib_codex_model_state)"
    jq -cn --arg aib "$AIB_VERSION" --arg aib_path "${SCRIPT_DIR:-}/aib" --arg jq "$(command -v jq)" \
        --arg claude "$claude" --arg claude_v "$([ -n "$claude" ] && _aib_client_version "$claude")" \
        --arg codex "$codex" --arg codex_v "$([ -n "$codex" ] && _aib_client_version "$codex")" \
        --argjson hc "$hooks_claude" --argjson hx "$hooks_codex" \
        --argjson cmem "$cmem" --arg cmem_src "$cmem_src" --arg mfile "$mfile" --argjson mbytes "$mbytes" \
        --argjson barrack "$([ -f agent.yaml ] && echo true || echo false)" \
        --argjson xmem "$xmem" --arg xmem_src "$xmem_src" --argjson rec "$rec" --arg rec_src "$rec_src" \
        --arg xm_model "$xm_model" --arg xm_cfg "$xm_cfg" --argjson xm_known "${xm_known:-null}" '
        {schema: 1, aib: {version: $aib, path: $aib_path}, jq: $jq,
         clients: {claude: (if $claude == "" then null else {path: $claude, version: $claude_v} end),
                   codex: (if $codex == "" then null else {path: $codex, version: $codex_v} end)},
         hooks: {claude: $hc, codex: $hx, codex_trust: "unknown — trust once in Codex: /hooks"},
         claude_auto_memory: {enabled: $cmem, source: $cmem_src, barrack: $barrack,
                              memory_md: $mfile, loaded_bytes: $mbytes},
         codex_memories: {enabled: $xmem, source: $xmem_src},
         recall: {enabled: $rec, source: $rec_src},
         models: {codex: {configured: (if $xm_model == "" then null else $xm_model end), known: $xm_known,
                          source: (if $xm_cfg == "" then null else $xm_cfg end)}}}'
}

_aib_doctor_memory_text() {
    local cmem src mfile mbytes xmem xsrc
    read -r cmem src <<<"$(_aib_claude_memory_state .)"
    if [ "$cmem" = true ]; then
        mfile="$(_aib_claude_memory_file . 2>/dev/null)" && mbytes=$(_aib_claude_memory_loaded_bytes "$mfile") || mbytes=0
        if [ -f agent.yaml ]; then
            log_warn "Claude auto memory: on ($src)$([ "${mbytes:-0}" -gt 0 ] && echo ", ${mbytes}B read at start from $mfile") — corrections can land there instead of RULES.md; Codex never sees them. Off for this barrack: \"autoMemoryEnabled\": false in .claude/settings.json"
        else
            log_info "Claude auto memory: on ($src)"
        fi
    else
        log_ok "Claude auto memory: off ($src)"
    fi
    read -r xmem xsrc <<<"$(_aib_codex_memories_state)"
    if [ "$xmem" = true ]; then log_warn "Codex memories: on ($xsrc) — shared by every barrack on this machine"
    else log_ok "Codex memories: off ($xsrc)"; fi
    if declare -F _aib_recall_state >/dev/null; then
        read -r xmem xsrc <<<"$(_aib_recall_state)"
        if [ "$xmem" = true ]; then log_info "Recall at a new request: on ($xsrc; experiment — aib recall stats)"
        else log_info "Recall at a new request: off ($xsrc; experiment — aib defaults set recall on)"; fi
    fi
}
