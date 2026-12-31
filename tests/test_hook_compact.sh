#!/usr/bin/env bash
# Bug K: Claude runs SessionStart again when a conversation is compacted, also for a
# subagent's own compaction, with the same conversation id. The session file, its row
# and the PID map must stay with the running session.
set -uo pipefail
export AIB_USAGE=off   # also when run alone: nothing into the real ~/.aib/usage
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
AIB_BIN="${SCRIPT_DIR}/../bin/aib"
fail() { echo "FAIL: $1"; FAILED=1; }
pass() { echo "PASS: $1"; }
FAILED=0
TMP="$(mktemp -d)"; trap 'kill "$P" 2>/dev/null; rm -rf "$TMP"' EXIT
AIB_SOURCE_ONLY=1 source "$AIB_BIN"
set +e

U1=11111111-1111-4111-8111-111111111111
U2=22222222-2222-4222-8222-222222222222
sleep 600 & P=$!
export AIB_LIVE_PID="$P"

start() {  # <conversation> <source>
    printf '{"session_id":"%s","transcript_path":"","hook_event_name":"SessionStart","source":"%s"}' "$1" "$2" \
        | "$AIB_BIN" hook start claude 2>/dev/null
}
barrack() {
    mkdir -p "$TMP/$1/sessions"; cd "$TMP/$1" || exit 1
    cp "$TEMPLATE_DIR/SESSIONS.md" SESSIONS.md; touch agent.yaml
}
files() { find sessions -maxdepth 1 -name 'claude-*.md' | wc -l | tr -d ' '; }
mapped() { jq -r .session_id "sessions/.live/by-pid/${P}.json"; }

# 1. A compaction goes on in the same file, twice in a row.
barrack same
start "$U1" startup >/dev/null; sid="$(mapped)"
_sed_inplace "sessions/$sid.md" -e 's/^- \*\*Task\*\*:.*/- **Task**: 진짜 작업/' -e 's/^- \*\*Done\*\*:.*/- **Done**: 끝의 정의/'
before="$(cat "sessions/$sid.md")"
"$AIB_BIN" hook event claude Stop <<<'{}' >/dev/null 2>&1; rest="$(jq -r .state "sessions/.live/$sid.status")"
out="$(start "$U1" compact)"; start "$U1" compact >/dev/null
[ "$(files)" = 1 ] && pass "compaction makes no new session file" || fail "compaction made a new session file ($(files))"
[ "$(mapped)" = "$sid" ] && pass "the PID map stays with the running session" || fail "the PID map moved to $(mapped)"
[ "$(grep -c "^| $sid " SESSIONS.md)" = 1 ] && pass "its row stays, once" || fail "row count $(grep -c "^| $sid " SESSIONS.md)"
[ "$(jq -r .state "sessions/.live/$sid.status")" = "$rest" ] && pass "the live state ($rest) is not changed" || fail "the live state changed from $rest"
[ "$(cat "sessions/$sid.md")" = "$before" ] && pass "Task and Done are untouched" || fail "the session file changed"
case "$out" in *"sessions/$sid.md"*) pass "the file is named again after the compaction" ;; *) fail "no session file in the context" ;; esac
case "$out" in *서브에이전트*) pass "a subagent is told to leave the file alone" ;; *) fail "no word for subagents" ;; esac
"$AIB_BIN" hook end claude </dev/null >/dev/null 2>&1
grep -q '^- \*\*Status\*\*: completed' "sessions/$sid.md" && pass "the real record is completed at the end" || fail "the real record stayed $(grep Status "sessions/$sid.md")"

# 2. Another conversation on the same process (claude rc, /clear) is another session.
barrack other
start "$U1" startup >/dev/null; sid="$(mapped)"
start "$U2" compact >/dev/null
[ "$(files)" = 2 ] && [ "$(mapped)" != "$sid" ] && pass "another conversation gets its own file" || fail "another conversation joined $sid"
barrack clear
start "$U1" startup >/dev/null; start "$U2" clear >/dev/null
[ "$(files)" = 2 ] && pass "/clear starts a new session" || fail "/clear kept the old one"

# 3. A record that already ended is not reopened.
barrack ended
start "$U1" startup >/dev/null; sid="$(mapped)"
_sed_inplace "sessions/$sid.md" -e 's/^- \*\*Status\*\*: active/- **Status**: completed/'
start "$U1" compact >/dev/null
[ "$(files)" = 2 ] && pass "an ended record is left alone" || fail "an ended record was reopened"

# 4. A session an older aib started has no recorded conversation: a new file, as before.
barrack old
start "$U1" startup >/dev/null; sid="$(mapped)"
jq 'del(.conversation)' "sessions/.live/$sid.status" > m && mv m "sessions/.live/$sid.status"
start "$U1" compact >/dev/null
[ "$(files)" = 2 ] && [ "$(mapped)" != "$sid" ] && pass "without a recorded conversation nothing is guessed" || fail "guessed the conversation"
sid="$(mapped)"; start "$U1" compact >/dev/null
[ "$(files)" = 2 ] && [ "$(mapped)" = "$sid" ] && pass "from then on it stays in that file" || fail "the next compaction made another file ($(files))"

# 5. What the compaction dropped is said again; what belongs to other sessions is not.
barrack items
start "$U1" startup >/dev/null; sid="$(mapped)"
_sed_inplace "sessions/$sid.md" -e 's/^- \*\*Task\*\*:.*/- **Task**: 진짜 작업/' -e "s/^## Decisions.*/&\\
- [$(date +%H:%M)] [ask] 옛 질문/"
out="$(AIB_ITEMS=on start "$U1" compact)"
case "$out" in *"[AIB ITEMS]"*) pass "how to mark lines is said again" ;; *) fail "no word on marking lines" ;; esac
case "$out" in *"옛 질문"*) fail "old questions came back with the compaction" ;; *) pass "old questions are not" ;; esac
[[ "$(AIB_ITEMS=on start "$U2" startup)" == *"옛 질문"* ]] && pass "a new session does hear them" || fail "the question was not there to begin with"

exit "$FAILED"
