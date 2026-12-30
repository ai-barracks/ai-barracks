#!/usr/bin/env bash
# Gemini support was removed. What an older install left behind must keep working
# without Gemini ever running, and nothing new is made for it:
#  1. init/sync create no GEMINI.md, leave an existing one byte for byte, and never
#     touch the user's global Gemini settings (old aib wrote hooks into them).
#  2. Hooks an older `aib init` left in ~/.gemini/settings.json still call
#     `aib hook start|end gemini`: they succeed with no output, drain stdin, and
#     change no state (an old gemini session row and .active stay as they are).
#  3. `aib start gemini` is refused before anything runs.
#  4. Council refuses --gemini without calling any agent. (Its manifest having no
#     gemini key is checked in test_council_defaults.sh.)
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
AIB="$ROOT/bin/aib"
fail() { echo "FAIL: $1"; exit 1; }
pass() { echo "PASS: $1"; }
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT

export HOME="$TMP/home" AIB_REGISTRY="$TMP/registry.json" AIB_CLAUDE_SETTINGS="$TMP/home/claude-settings.json" \
       AIB_CODEX_HOOKS=0 CODEX_HOME="$TMP/codex-home" AIB_CLIENT_DIRS="$TMP/bin" \
       AIB_NO_UPDATE_CHECK=1 AIB_LATEST_URL="http://127.0.0.1:9/offline" AIB_USAGE=off \
       AIB_LIVE_PID=$$ AIB_LIVE_LSTART=test
unset AIB_GEMINI_SETTINGS AIB_WRAPPER_SESSION_ID AIB_WRAPPER_ROOT AIB_START_TASK MAP_SESSION_ID
mkdir -p "$HOME/.gemini" "$CODEX_HOME" "$TMP/bin"

# Client stubs record every call. claude/codex are there so init sees installed
# clients (the old code configured Gemini whenever `gemini` was on PATH).
for c in claude codex gemini; do
    printf '#!/bin/sh\necho "%s $*" >> "%s/calls"\nexit 0\n' "$c" "$TMP" > "$TMP/bin/$c"
    chmod +x "$TMP/bin/$c"
done
export PATH="$TMP/bin:$PATH"
no_gemini_call() { ! grep -q '^gemini' "$TMP/calls" 2>/dev/null || fail "$1: gemini was run: $(grep '^gemini' "$TMP/calls")"; }

# snapshot <dir>: every path and every file's content under <dir>, plus the registry.
snapshot() {
    ( cd "$1" && find . -print | LC_ALL=C sort && find . -type f -exec shasum -a 256 {} + | LC_ALL=C sort )
    [ ! -f "$AIB_REGISTRY" ] || shasum -a 256 "$AIB_REGISTRY"
}

# Global Gemini settings without aib hooks: the old init added them here.
GLOBAL="$HOME/.gemini/settings.json"
printf '{"theme":"Default","selectedAuthType":"oauth-personal"}\n' > "$GLOBAL"
cp "$GLOBAL" "$TMP/global.before"
# The old override variable, pointing at a second file: also never touched.
printf '{"theme":"Other"}\n' > "$TMP/override-gemini.json"
cp "$TMP/override-gemini.json" "$TMP/override.before"

# --- 1. init/sync: no GEMINI.md, an existing one kept, global settings untouched ----
B="$TMP/barrack"
"$AIB" init "$B" --no-git </dev/null >/dev/null 2>"$TMP/init.err" || fail "aib init: $(tail -3 "$TMP/init.err")"
[ -f "$B/CLAUDE.md" ] && [ -f "$B/AGENTS.md" ] || fail "init did not create CLAUDE.md and AGENTS.md"
[ ! -e "$B/GEMINI.md" ] || fail "init created GEMINI.md"
"$AIB" sync "$B" </dev/null >/dev/null 2>&1 || fail "sync of a fresh barrack"
[ ! -e "$B/GEMINI.md" ] || fail "sync created GEMINI.md"

# A barrack from an older aib: GEMINI.md with the old managed blocks, out of date.
cat > "$B/GEMINI.md" <<'EOF'
# My Gemini notes

<!-- AIB:SESSION-MEMORY-PROTOCOL -->
old protocol text an older aib wrote
<!-- AIB:SESSION-MEMORY-PROTOCOL:END -->

<!-- AIB:SKILLS:START -->
| Name | Description | Source |
|------|-------------|--------|
| `stale` | an old row | `skills/stale/SKILL.md` |
<!-- AIB:SKILLS:END -->

user text after the blocks
EOF
cp "$B/GEMINI.md" "$TMP/gemini-md.before"
AIB_GEMINI_SETTINGS="$TMP/override-gemini.json" "$AIB" sync "$B" </dev/null >/dev/null 2>&1 || fail "sync with an existing GEMINI.md"
cmp -s "$B/GEMINI.md" "$TMP/gemini-md.before" || fail "sync changed an existing GEMINI.md: $(diff "$TMP/gemini-md.before" "$B/GEMINI.md")"
grep -q '<!-- AIB:SKILLS:START -->' "$B/CLAUDE.md" && grep -q '<!-- AIB:SKILLS:START -->' "$B/AGENTS.md" \
    || fail "sync no longer maintains CLAUDE.md/AGENTS.md"
dry="$("$AIB" sync "$B" --dry-run </dev/null 2>&1)" || fail "sync --dry-run: $dry"
grep -Eq 'Would .*GEMINI' <<<"$dry" && fail "sync --dry-run still plans to update GEMINI.md: $(grep GEMINI <<<"$dry")"
cmp -s "$B/GEMINI.md" "$TMP/gemini-md.before" || fail "sync --dry-run changed GEMINI.md"

cmp -s "$GLOBAL" "$TMP/global.before" || fail "init/sync changed ~/.gemini/settings.json: $(cat "$GLOBAL")"
cmp -s "$TMP/override-gemini.json" "$TMP/override.before" || fail "sync changed the AIB_GEMINI_SETTINGS file"
[ "$(ls -A "$HOME/.gemini")" = "settings.json" ] || fail "init/sync added files to ~/.gemini: $(ls -A "$HOME/.gemini")"
no_gemini_call "init/sync"
pass "init/sync: no GEMINI.md, an existing one kept byte for byte, global Gemini settings untouched"

# --- 2. Leftover Gemini hooks: silent success, stdin drained, no state change ------
cd "$B" || fail "cd barrack"
# What an older install leaves: a running gemini session, its row, and .active.
GSID="gemini-20261201-090000-abcdef12"
printf '# Session: %s\n\n- **Client**: Gemini CLI\n- **Started**: 2026-12-01 09:00\n- **Status**: active\n- **Task**: old gemini task\n\n## Log\n- [09:00] 기록 → 보존\n' "$GSID" > "sessions/$GSID.md"
echo "| ${GSID} | Gemini CLI | 12-01 09:00 | 12-01 09:00 | old gemini task |" >> SESSIONS.md
echo "$GSID" > sessions/.active
before="$(snapshot "$B")"

payload='{"session_id":"gem-1","hook_event_name":"SessionStart","source":"startup","cwd":"'"$B"'"}'
for args in "start gemini" "end gemini" "event gemini PreToolUse" "event gemini Stop"; do
    # shellcheck disable=SC2086
    out="$(printf '%s' "$payload" | "$AIB" hook $args 2>"$TMP/hook.err")"; rc=$?
    [ "$rc" = 0 ] || fail "hook $args exited $rc"
    [ -z "$out" ] || fail "hook $args printed to stdout: $out"
    [ ! -s "$TMP/hook.err" ] || fail "hook $args printed to stderr: $(cat "$TMP/hook.err")"
    # shellcheck disable=SC2086
    "$AIB" hook $args </dev/null >"$TMP/hook.out" 2>&1 || fail "hook $args with empty stdin failed"
    [ ! -s "$TMP/hook.out" ] || fail "hook $args with empty stdin printed: $(cat "$TMP/hook.out")"
done
# A payload far larger than a pipe buffer: drained, so the writer never gets SIGPIPE.
head -c 300000 /dev/zero | tr '\0' 'a' | "$AIB" hook start gemini >/dev/null 2>&1
rcs="${PIPESTATUS[*]}"
[ "$rcs" = "0 0 0" ] || fail "large payload to hook start gemini: exit codes $rcs (writer must not see a broken pipe)"
head -c 300000 /dev/zero | tr '\0' 'a' | "$AIB" hook end gemini >/dev/null 2>&1
rcs="${PIPESTATUS[*]}"
[ "$rcs" = "0 0 0" ] || fail "large payload to hook end gemini: exit codes $rcs"

after="$(snapshot "$B")"
[ "$before" = "$after" ] || fail "a gemini hook changed barrack state: $(diff <(echo "$before") <(echo "$after"))"
grep -q '^- \*\*Status\*\*: active' "sessions/$GSID.md" || fail "the old gemini session was ended"
grep -q "^| ${GSID} |" SESSIONS.md || fail "the old gemini session row was removed"

# Outside a barrack too: silent, and nothing is created there.
mkdir -p "$TMP/plain"; cd "$TMP/plain" || fail "cd plain"
out="$(printf '%s' "$payload" | "$AIB" hook start gemini 2>&1)" && [ -z "$out" ] || fail "hook start gemini outside a barrack: $out"
out="$(printf '%s' "$payload" | "$AIB" hook end gemini 2>&1)" && [ -z "$out" ] || fail "hook end gemini outside a barrack: $out"
[ -z "$(ls -A "$TMP/plain")" ] || fail "a gemini hook created files outside a barrack: $(ls -A "$TMP/plain")"
no_gemini_call "hooks"
pass "leftover hook start/end gemini: exit 0, no output, stdin drained, state unchanged"

# --- 3. aib start gemini is refused before anything runs ---------------------------
cd "$B" || fail "cd barrack"
before="$(snapshot "$B")"
for args in "gemini" "gemini task" "gemini --parallel" "gemini --skip-permissions"; do
    # shellcheck disable=SC2086
    if "$AIB" start $args </dev/null >"$TMP/start.out" 2>&1; then fail "aib start $args succeeded"; fi
    grep -qi 'gemini' "$TMP/start.out" || fail "aib start $args: the refusal does not name the client: $(cat "$TMP/start.out")"
done
[ "$before" = "$(snapshot "$B")" ] || fail "a refused gemini start changed barrack state"
[ -z "$(ls sessions/gemini-2* 2>/dev/null | grep -v "$GSID")" ] || fail "a refused gemini start left a session file"
no_gemini_call "aib start gemini"
pass "aib start gemini: refused, gemini never runs, no session"

# --- 4. Council refuses --gemini without calling any agent ------------------------
mkdir -p "$TMP/council"; cd "$TMP/council" || fail "cd council"
: > "$TMP/calls"
if "$ROOT/scripts/council.sh" --gemini "topic" </dev/null >"$TMP/council.out" 2>&1; then fail "council.sh --gemini succeeded"; fi
grep -q -- '--gemini' "$TMP/council.out" || fail "council.sh --gemini: the refusal does not name the option: $(cat "$TMP/council.out")"
if "$AIB" council --gemini "topic" </dev/null >"$TMP/council.out" 2>&1; then fail "aib council --gemini succeeded"; fi
[ ! -s "$TMP/calls" ] || fail "council --gemini called an agent: $(cat "$TMP/calls")"
"$AIB" council </dev/null 2>&1 | grep -qi 'gemini' && fail "aib council usage still offers Gemini"
pass "council: --gemini refused before any agent call; usage has no Gemini"

echo "All Gemini retirement tests passed."
