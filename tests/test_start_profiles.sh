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
start() { rm -f "$PROFILE_ARGS"; PATH="$TMP/bin:$PATH" "$ROOT/bin/aib" start "$@" </dev/null >"$TMP/out" 2>&1; }
fail() { echo "FAIL: $1"; cat "$TMP/out"; cat "$PROFILE_ARGS" 2>/dev/null; exit 1; }

start claude --parallel 'split it' || fail "start claude --parallel"
[ "$(head -1 "$PROFILE_ARGS")" = "--append-system-prompt" ] || fail "claude: no --append-system-prompt"
sed -n 2p "$PROFILE_ARGS" | grep -q '^\[AIB PARALLEL\] .*서브에이전트' || fail "claude: no [AIB PARALLEL] text"
[ "$(tail -1 "$PROFILE_ARGS")" = "split it" ] || fail "claude: the task is not the last argument"

start codex --parallel --effort high 'split it' || fail "start codex --parallel"
grep -q '^developer_instructions="\[AIB PARALLEL\] [^"\\]*"$' "$PROFILE_ARGS" || fail "codex: no developer_instructions as one TOML string"
grep -qx 'model_reasoning_effort="high"' "$PROFILE_ARGS" || fail "codex: effort lost next to --parallel"
[ "$(tail -1 "$PROFILE_ARGS")" = "split it" ] || fail "codex: the task is not the last argument"

for c in claude codex; do
    start "$c" 'plain' || fail "start $c"
    ! grep -q 'AIB PARALLEL' "$PROFILE_ARGS" || fail "$c: [AIB PARALLEL] without --parallel"
done
echo 'PASS: --parallel → Claude --append-system-prompt, Codex developer_instructions; nothing without it'

# With the other options: plan mode stays, permission skipping stays.
start claude --parallel --skip-permissions || fail "start claude --parallel --skip-permissions"
grep -qx -- '--dangerously-skip-permissions' "$PROFILE_ARGS" && grep -q 'AIB PARALLEL' "$PROFILE_ARGS" || fail "claude: --parallel with --skip-permissions"
printf 'name: par\napproval: all\n' > agent.yaml
start claude --parallel || fail "start claude --parallel in an approval: all barrack"
[ "$(head -2 "$PROFILE_ARGS" | tr '\n' ' ')" = "--permission-mode plan " ] && grep -q 'AIB PARALLEL' "$PROFILE_ARGS" || fail "approval: all with --parallel"
printf 'name: par\n' > agent.yaml
echo 'PASS: --parallel keeps plan mode and --skip-permissions as they are'

# The user's own developer_instructions are not replaced; the start says so.
for cfg in "$CODEX_HOME/config.toml" .codex/config.toml; do
    mkdir -p "$(dirname "$cfg")"; printf 'model = "x"\ndeveloper_instructions = "mine"\n' > "$cfg"
    start codex --parallel || fail "start codex --parallel with $cfg"
    ! grep -q 'developer_instructions' "$PROFILE_ARGS" || fail "$cfg: the user's developer_instructions were replaced"
    grep -q 'WARN.*developer_instructions' "$TMP/out" || fail "$cfg: no warning that --parallel was not applied"
    rm -f "$cfg"
done
# Gemini has no such option: a warning, and it still starts.
start gemini --parallel || fail "start gemini --parallel"
grep -q 'WARN.*--parallel' "$TMP/out" && ! grep -q 'AIB PARALLEL' "$PROFILE_ARGS" || fail "gemini: --parallel must warn and be left out"
echo 'PASS: --parallel never replaces the user'"'"'s developer_instructions; Gemini warns'
