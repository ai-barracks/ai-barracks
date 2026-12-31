#!/usr/bin/env bash
# Isolate config/registry and prevent unmocked provider or credential invocations.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/home" "$TMP/stubs"
# gemini: support was removed; the refusing stub makes any leftover call fail loudly.
for name in claude codex gemini security; do
    printf '#!/bin/sh\necho "Unmocked provider/credential invocation refused" >&2\nexit 99\n' > "$TMP/stubs/$name"
    chmod +x "$TMP/stubs/$name"
done
export HOME="$TMP/home" PATH="$TMP/stubs:$PATH"
unset AIB_REGISTRY
# A developer's own model choice for council and verify is not the default the tests check.
unset AIB_COUNCIL_CLAUDE_MODEL AIB_COUNCIL_CLAUDE_EFFORT AIB_COUNCIL_CODEX_MODEL AIB_COUNCIL_CODEX_EFFORT
export AIB_CLAUDE_SETTINGS="$TMP/home/claude-settings.json"
# No test reaches GitHub: aib update/doctor see "offline". The daily update
# notice stays off (test_aib_update_notice.sh turns it on for itself).
export AIB_LATEST_URL="http://127.0.0.1:9/offline" AIB_NO_UPDATE_CHECK=1
# Usage records are not turned off here: a test file must do that itself (AIB_USAGE=off, or a HOME or
# AIB_USAGE_DIR of its own), because run alone it has nothing between it and the real ~/.aib/usage.
# One that leaves records in this HOME fails below.
unset AIB_USAGE AIB_USAGE_DIR AIB_DEFAULTS
for test in "$ROOT"/tests/*.sh; do
    [ "$(basename "$test")" = run.sh ] && continue
    echo "=== $(basename "$test") ==="
    /bin/bash "$test"
    [ ! -e "$HOME/.aib/usage" ] || { echo "FAIL: $(basename "$test") writes usage records into its caller's HOME; put 'export AIB_USAGE=off' at its top" >&2; exit 1; }
done
