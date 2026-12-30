#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/bin" "$TMP/project"; cd "$TMP/project"
export PROFILE_ARGS="$TMP/args"
cat > "$TMP/bin/claude" <<'SH'
#!/bin/bash
printf '%s\n' "$@" > "$PROFILE_ARGS"
SH
chmod +x "$TMP/bin/claude"
PATH="$TMP/bin:$PATH" "$ROOT/bin/aib" start claude --model "custom';touch nope" --effort high 'task | & back\slash' >/dev/null 2>&1
grep -qx 'high' "$PROFILE_ARGS"; grep -qx "custom';touch nope" "$PROFILE_ARGS"; grep -qxF 'task | & back\slash' "$PROFILE_ARGS"
[ ! -e nope ]
if PATH="$TMP/bin:$PATH" "$ROOT/bin/aib" start claude --effort 'high";bad' >/dev/null 2>&1; then exit 1; fi
if "$ROOT/bin/aib" start codex --model >/dev/null 2>&1; then exit 1; fi
AIB_SOURCE_ONLY=1 source "$ROOT/bin/aib"
render_session_context test Codex now 'task | & back\slash' > context
grep -qF 'task | & back\slash' context
echo 'PASS: model/effort/task forwarding and literal context rendering'

# 1.9.0: agent.yaml `approval: all` starts Claude in plan mode and refuses --skip-permissions.
mkdir -p "$TMP/strict" && cd "$TMP/strict"
printf 'name: strict\napproval: all\n' > agent.yaml
rm -f "$PROFILE_ARGS"
PATH="$TMP/bin:$PATH" "$ROOT/bin/aib" start claude 'plan task' >/dev/null 2>&1
[ "$(head -2 "$PROFILE_ARGS" | tr '\n' ' ')" = "--permission-mode plan " ]
grep -qx 'plan task' "$PROFILE_ARGS"
rm -f "$PROFILE_ARGS"
if PATH="$TMP/bin:$PATH" "$ROOT/bin/aib" start claude --skip-permissions >/dev/null 2>&1; then exit 1; fi
[ ! -e "$PROFILE_ARGS" ]
printf 'name: strict\napproval: risky\n' > agent.yaml
PATH="$TMP/bin:$PATH" "$ROOT/bin/aib" start claude >/dev/null 2>&1
! grep -q 'permission-mode' "$PROFILE_ARGS"
echo 'PASS: approval: all → claude --permission-mode plan; --skip-permissions refused; risky unchanged'

# 1.16.0: --parallel tells this one session to split work across subagents. It goes
# in as the client's own launch option, not through a hook: a shared Codex daemon
# runs hooks with the environment of whichever session started it.
mkdir -p "$TMP/par" "$TMP/codex-home" && cd "$TMP/par"
printf 'name: par\n' > agent.yaml
export CODEX_HOME="$TMP/codex-home"
cp "$TMP/bin/claude" "$TMP/bin/codex"; cp "$TMP/bin/claude" "$TMP/bin/gemini"
# Every start here must reach the client: a missing argument file is a failure, not "no such text".
start() { rm -f "$PROFILE_ARGS"; PATH="$TMP/bin:$PATH" "$ROOT/bin/aib" start "$@" </dev/null >"$TMP/out" 2>&1 && [ -f "$PROFILE_ARGS" ]; }
fail() { echo "FAIL: $1"; cat "$TMP/out"; cat "$PROFILE_ARGS" 2>/dev/null; exit 1; }

start claude --parallel 'split it' || fail "start claude --parallel"
[ "$(head -1 "$PROFILE_ARGS")" = "--append-system-prompt" ] || fail "claude: no --append-system-prompt"
sed -n 2p "$PROFILE_ARGS" | grep -q '^\[AIB PARALLEL\] .*서브에이전트' || fail "claude: no [AIB PARALLEL] text"
[ "$(tail -1 "$PROFILE_ARGS")" = "split it" ] || fail "claude: the task is not the last argument"

start codex --parallel --effort high 'split it' || fail "start codex --parallel"
[ "$(sed -E 's/^(developer_instructions="\[AIB PARALLEL\]) [^"\\]*"$/\1…"/' "$PROFILE_ARGS")" = '-c
model_reasoning_effort="high"
-c
developer_instructions="[AIB PARALLEL]…"
split it' ] || fail "codex: arguments"

for c in claude codex; do
    start "$c" 'plain' || fail "start $c"
    ! grep -q 'AIB PARALLEL' "$PROFILE_ARGS" || fail "$c: [AIB PARALLEL] without --parallel"
done
echo 'PASS: --parallel → Claude --append-system-prompt, Codex developer_instructions; nothing without it'

# CommandCenter sends the literal skill call as the first request. Check the
# opt-in separately: the launch instruction must not be part of the task.
for c in claude codex; do
    if [ "$c" = claude ]; then task='/deepen API 검토'; else task='$deepen API 검토'; fi
    start "$c" --parallel "$task" || fail "$c: deepen with --parallel"
    [ "$(tail -1 "$PROFILE_ARGS")" = "$task" ] || fail "$c: changed the deepen request"
    grep -q '\[AIB PARALLEL\].*deepen.*선택 전.*위임하지 않고.*선택 후.*고른 범위' "$PROFILE_ARGS" || fail "$c: no deepen selection boundary"
    start "$c" "$task" || fail "$c: deepen without --parallel"
    [ "$(cat "$PROFILE_ARGS")" = "$task" ] || fail "$c: deepen alone changed the launch"
done
echo 'PASS: --parallel carries the deepen choice boundary separately from the literal first request'

# With the other options: plan mode stays, permission skipping stays.
start claude --parallel --skip-permissions || fail "start claude --parallel --skip-permissions"
grep -qx -- '--dangerously-skip-permissions' "$PROFILE_ARGS" && grep -q 'AIB PARALLEL' "$PROFILE_ARGS" || fail "claude: --parallel with --skip-permissions"
printf 'name: par\napproval: all\n' > agent.yaml
start claude --parallel || fail "start claude --parallel in an approval: all barrack"
[ "$(head -2 "$PROFILE_ARGS" | tr '\n' ' ')" = "--permission-mode plan " ] && grep -q 'AIB PARALLEL' "$PROFILE_ARGS" || fail "approval: all with --parallel"
printf 'name: par\n' > agent.yaml
echo 'PASS: --parallel keeps plan mode and --skip-permissions as they are'

# The user's own developer_instructions are not replaced; the start says so.
kept() { # <config file> <its line>
    mkdir -p "$(dirname "$1")"; printf 'model = "x"\n%s\n' "$2" > "$1"
    start codex --parallel || fail "start codex --parallel with $1: $2"
    ! grep -q 'developer_instructions' "$PROFILE_ARGS" || fail "$1: the user's own was replaced: $2"
    grep -q 'WARN.*developer_instructions' "$TMP/out" || fail "$1: no warning that --parallel was not applied: $2"
    rm -f "$1"
}
for line in 'developer_instructions = "mine"' '"developer_instructions" = "mine"' "'developer_instructions'='mine'" \
            'profiles.work.developer_instructions = "mine"' 'profiles.work = { model = "y", developer_instructions = "mine" }'; do
    kept "$CODEX_HOME/config.toml" "$line"
done
kept .codex/config.toml 'developer_instructions = "mine"'
# Codex reads project config from the repository root down to the folder it starts in.
mkdir -p "$TMP/repo/.git" "$TMP/repo/packages/api"; cp agent.yaml "$TMP/repo/packages/api/"; cd "$TMP/repo/packages/api"
kept "$TMP/repo/.codex/config.toml" 'developer_instructions = "mine"'
cd "$TMP/par"
# A comment is not a setting.
printf '# developer_instructions = "old"\n' > "$CODEX_HOME/config.toml"
start codex --parallel && grep -q 'AIB PARALLEL' "$PROFILE_ARGS" || fail "a commented-out key turned --parallel off"
rm -f "$CODEX_HOME/config.toml"
echo 'PASS: --parallel never replaces the user'"'"'s developer_instructions'

# Gemini support was removed: even with a gemini binary on PATH, start refuses it
# before anything runs (no launch, no session file).
for args in 'gemini' 'gemini --parallel'; do
    rm -f "$PROFILE_ARGS"
    # shellcheck disable=SC2086
    if PATH="$TMP/bin:$PATH" "$ROOT/bin/aib" start $args </dev/null >"$TMP/out" 2>&1; then fail "start $args succeeded"; fi
    [ ! -e "$PROFILE_ARGS" ] || fail "start $args reached the gemini binary"
    grep -q 'gemini' "$TMP/out" || fail "start $args: the refusal does not name the client"
done
[ -z "$(ls sessions/gemini-* 2>/dev/null)" ] || fail "a refused gemini start left a session file"
echo 'PASS: aib start gemini is refused before launch'
