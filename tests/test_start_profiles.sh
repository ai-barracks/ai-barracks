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
