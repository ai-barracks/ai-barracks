#!/usr/bin/env bash
# Bug I: one process can host several conversations (`claude rc` shares its daemon's pid)
# and one conversation can be open in two processes (--resume). Claude's hook payload names
# the conversation: events, the end, a compaction and the row cleanup must stay with its
# own session, in any order, and never guess when the record is missing or unclear.
set -uo pipefail
export AIB_USAGE=off   # also when run alone: nothing into the real ~/.aib/usage
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
AIB_BIN="${SCRIPT_DIR}/../bin/aib"
fail() { echo "FAIL: $1"; FAILED=1; }
pass() { echo "PASS: $1"; }
check() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (want '$3', got '$2')"; fi; }
FAILED=0
TMP="$(mktemp -d)"; trap 'kill "$P" "$Q" 2>/dev/null; wait 2>/dev/null; rm -rf "$TMP"' EXIT
AIB_SOURCE_ONLY=1 source "$AIB_BIN"
set +e

A=aaaaaaaa-1111-4111-8111-111111111111
B=bbbbbbbb-2222-4222-8222-222222222222
sleep 600 & P=$!
sleep 600 & Q=$!
export AIB_LIVE_PID="$P"

payload() { printf '{"session_id":"%s","transcript_path":"","hook_event_name":"%s","source":"%s"}' "$1" "$2" "$3"; }
newest() { ls sessions/claude-*.md | sort | tail -1 | xargs basename | sed 's/\.md$//'; }
start() {  # <conversation> <source> → SID, the session it has now
    local before; before="$(ls sessions | wc -l)"
    payload "$1" SessionStart "$2" | "$AIB_BIN" hook start claude >"$TMP/out" 2>/dev/null
    SID="$(sed -n 's/.*sessions\/\(claude-[0-9a-z-]*\)\.md.*/\1/p' "$TMP/out" | head -1)"
    [ -z "$SID" ] || _sed_inplace "sessions/$SID.md" -e "s/^- \*\*Task\*\*: (pending)/- **Task**: work of ${1%%-*}/"
}
event() { payload "$1" "$2" "" | "$AIB_BIN" hook event claude "$2" >/dev/null 2>&1; }
finish() { payload "$1" SessionEnd "" | "$AIB_BIN" hook end claude >/dev/null 2>&1; }
status() { sed -n 's/^- \*\*Status\*\*: //p' "sessions/$1.md"; }
last() { jq -r .event "sessions/.live/$1.status"; }
sealed() { [ -f "sessions/.seals/$1.sha256" ] && echo yes || echo no; }
row() { grep -c "^| $1 " SESSIONS.md; }
files() { find sessions -maxdepth 1 -name 'claude-*.md' | wc -l | tr -d ' '; }
barrack() {
    mkdir -p "$TMP/$1/sessions"; cd "$TMP/$1" || exit 1
    cp "$TEMPLATE_DIR/SESSIONS.md" SESSIONS.md; touch agent.yaml
}
edit_status() { jq "$2" "sessions/.live/$1.status" > m && mv m "sessions/.live/$1.status"; }

# 1. A starts, B's first hook here is a compaction, A ends.
barrack end-first
start "$A" startup; a="$SID"; start "$B" compact; b="$SID"
finish "$A"
check "A's end completes A" "$(status "$a") $(sealed "$a")" "completed yes"
check "B goes on, with its row" "$(status "$b") $(sealed "$b") $(row "$b")" "active no 1"
finish "$B"
check "then B's end completes B" "$(status "$b") $(sealed "$b")" "completed yes"

# 2. A and B start, A is compacted: A's own file, no third one.
barrack compact-older
start "$A" startup; a="$SID"; start "$B" startup; b="$SID"
start "$A" compact
check "a compaction of the older conversation keeps its file" "$SID $(files)" "$a 2"
start "$B" compact
check "and of the newer one" "$SID $(files)" "$b 2"

# 3. Events reach their own session only.
event "$A" PostToolUse
check "an event of A is A's" "$(last "$a") $(last "$b")" "PostToolUse SessionStart"
event "$B" Stop
check "an event of B is B's" "$(last "$a") $(last "$b")" "PostToolUse Stop"
finish "$B"; event "$A" Stop
check "A goes on after B ended" "$(last "$a") $(status "$a") $(status "$b")" "Stop active completed"
event "$B" PostToolUse
check "a late event of B wakes nobody" "$(last "$a") $(last "$b")" "Stop SessionEnd"
finish "$B"
check "a second end of B ends nobody" "$(status "$a") $(row "$a")" "active 1"

# 4. The cleanup at B's start leaves A's row; a conversation quiet for 2h loses its row, not
#    its file, and gets the row back at its next turn end.
barrack rows
start "$A" startup; a="$SID"; start "$B" startup; b="$SID"
check "both rows stay side by side" "$(row "$a") $(row "$b")" "1 1"
edit_status "$a" '.ts -= 7300'; (cleanup_stale) >/dev/null 2>&1
check "quiet for 2h: the row goes, the file stays" "$(row "$a") $(status "$a") $(row "$b")" "0 active 1"
event "$A" Stop
check "its next turn end brings the row back" "$(row "$a")" "1"

# 5. /clear ends the old conversation and starts another; /resume comes back to the first.
barrack clear
start "$A" startup; a="$SID"; finish "$A"; start "$B" clear; b="$SID"
check "/clear: the old session is completed, the new one runs" "$(status "$a") $(status "$b")" "completed active"
finish "$B"; start "$A" resume; again="$SID"; event "$A" Stop
check "/resume: a new session, which gets the events" "$([ "$again" != "$a" ] && last "$again") $(last "$a")" "Stop SessionEnd"
finish "$A"
check "and the end" "$(status "$again") $(sealed "$again")" "completed yes"

# 6. A lost end: the same conversation starts again. Both starts are in the same second and
#    the first ID sorts last, so neither the time nor the name tells which one is newer.
mkdir -p "$TMP/mock"
printf '#!/bin/bash\nif [ "$1" = "+%%Y%%m%%d-%%H%%M%%S" ]; then echo 20261228-190000; else exec /bin/date "$@"; fi\n' > "$TMP/mock/date"
printf '#!/bin/bash\necho "${PART}-0000-4000-8000-000000000000"\n' > "$TMP/mock/uuidgen"
chmod +x "$TMP/mock/date" "$TMP/mock/uuidgen"
same_second() { PATH="$TMP/mock:$PATH" PART="$1" start "$2" "$3"; }
barrack lost-end
same_second ffffffff "$A" startup; a="$SID"; same_second 11111111 "$A" resume; again="$SID"
check "the setup: same second, the older ID sorts last" "$a $again" "claude-20261228-190000-ffffffff claude-20261228-190000-11111111"
event "$A" Stop
check "the newer session of a conversation gets the events" "$(last "$a") $(last "$again")" "SessionStart Stop"
check "the older one leaves the index at once" "$(row "$a") $(row "$again")" "0 1"
start "$A" compact
check "a compaction goes on in the newer one" "$SID $(files)" "$again 2"
same_second 88888888 "$B" startup; b="$SID"; event "$A" PostToolUse; finish "$A"
check "also with another conversation started since" "$(status "$a") $(status "$again") $(sealed "$again") $(status "$b")" "active completed yes active"
check "the older one was not written" "$(last "$a") $(sealed "$a")" "SessionStart no"
finish "$A"
check "and a second end writes nothing" "$(status "$a") $(sealed "$a") $(status "$b")" "active no active"
# Two running sessions without the mark (it could not be written): nobody is guessed.
barrack unclear
same_second ffffffff "$A" startup; a="$SID"; same_second 11111111 "$A" resume; again="$SID"
edit_status "$a" 'del(.superseded_by)'
event "$A" Stop; finish "$A"
check "not certain which one: neither is written" "$(last "$a") $(status "$a") $(last "$again") $(status "$again")" "SessionStart active SessionStart active"
start "$A" compact
check "nor joined by a compaction" "$([ "$SID" != "$a" ] && [ "$SID" != "$again" ] && files)" "3"
# The first process died without an end and the conversation is resumed in another one.
barrack crashed
sleep 600 & R=$!
AIB_LIVE_PID="$R" start "$A" startup; a="$SID"; kill "$R"; wait "$R" 2>/dev/null
start "$A" resume; again="$SID"
orphan() { ( _aib_anchor_pid() { echo "1 low"; }; _ARCH_END_DONE=""; payload "$1" SessionEnd "" | cmd_hook_end claude ) >/dev/null 2>&1; }
orphan "$A"
check "resumed after a crash: the late end of the dead process does not end the running one" "$(status "$again") $(sealed "$again") $(row "$again")" "active no 1"

# 7. One conversation open in two processes.
barrack two-processes
start "$A" startup; a="$SID"; AIB_LIVE_PID="$Q" start "$A" resume; b="$SID"
event "$A" Stop
check "each process has its own session" "$(last "$a") $(last "$b")" "Stop SessionStart"
AIB_LIVE_PID="$Q" finish "$A"
check "ending one leaves the other" "$(status "$a") $(status "$b")" "active completed"
AIB_LIVE_PID="$Q" finish "$A"
check "also when that end runs twice" "$(status "$a") $(sealed "$a") $(row "$a")" "active no 1"

# The end hook runs twice: by the second time the last row is somebody else's.
barrack end-twice
start "$A" startup; a="$SID"; AIB_LIVE_PID="$Q" start "$B" startup; b="$SID"
AIB_LIVE_PID="$Q" finish "$B"; AIB_LIVE_PID="$Q" finish "$B"
check "a second end does not end the session in the last row" "$(status "$b") $(status "$a") $(sealed "$a")" "completed active no"
edit_status "$a" 'del(.conversation)'; orphan "$B"
check "nor one an older aib started" "$(status "$a") $(sealed "$a")" "active no"

# 8. The client died before its end hook ran: no `claude` among the parents.
barrack orphan
sleep 600 & R=$!
AIB_LIVE_PID="$R" start "$A" startup; a="$SID"; AIB_LIVE_PID="$Q" start "$B" startup; b="$SID"
kill "$R"; wait "$R" 2>/dev/null
orphan "$A"
check "an orphan end finds its conversation, not the last row" "$(status "$a") $(status "$b")" "completed active"
orphan cccccccc-3333-4333-8333-333333333333
check "an orphan end of an unknown conversation ends nobody" "$(status "$b") $(row "$b")" "active 1"

orphan_blank() { ( _aib_anchor_pid() { echo "1 low"; }; _ARCH_END_DONE=""; cmd_hook_end claude </dev/null ) >/dev/null 2>&1; }
kill "$R" 2>/dev/null; sleep 600 & R=$!
barrack orphan-blank
AIB_LIVE_PID="$R" start "$B" startup; b="$SID"; kill "$R"; wait "$R" 2>/dev/null
orphan_blank
check "an orphan end that names no conversation is not taken for the last one" "$(status "$b") $(sealed "$b")" "active no"
barrack empty-sidecar
start "$B" startup; b="$SID"; : > "sessions/.live/$b.status"
orphan cccccccc-3333-4333-8333-333333333333
check "an empty sidecar does not make a session anybody's" "$(status "$b") $(row "$b")" "active 1"
barrack codex-active
mkdir -p sessions/.live; echo codex-20261229-000000-11111111 > sessions/.active
event "$A" Stop
check "an event of Claude does not claim a Codex session" "$(ls sessions/.live | grep -c codex)" "0"

# 9. Sessions an older aib started have no conversation: by process, as before …
barrack old
start "$A" startup; a="$SID"; edit_status "$a" 'del(.conversation)'
event "$A" Stop
check "an old session still gets its events" "$(last "$a")" "Stop"
check "and is not given a conversation" "$(jq -r '.conversation // "none"' "sessions/.live/$a.status")" "none"
finish "$A"
check "and its end" "$(status "$a") $(sealed "$a")" "completed yes"
# … but its hooks never land on a session known to be another conversation's.
barrack old-shared
start "$A" startup; a="$SID"; edit_status "$a" 'del(.conversation)'
start "$B" startup; b="$SID"; event "$A" Stop; finish "$A"
check "an old session's hooks do not touch the new one" "$(last "$b") $(status "$b") $(row "$b")" "SessionStart active 1"
finish "$B"
check "the new one ends on its own" "$(status "$b")" "completed"

# 10. No payload: one conversation is certain, two are not.
barrack no-payload
start "$A" startup; a="$SID"
"$AIB_BIN" hook event claude Stop </dev/null >/dev/null 2>&1
check "no payload, one conversation: as before" "$(last "$a")" "Stop"
start "$B" startup; b="$SID"
"$AIB_BIN" hook event claude Stop </dev/null >/dev/null 2>&1; "$AIB_BIN" hook end claude </dev/null >/dev/null 2>&1
check "no payload, two conversations: nobody is ended" "$(last "$b") $(status "$a") $(status "$b")" "SessionStart active active"
echo '{ broken "pid": '"$P"',' > sessions/.live/claude-20200101-000000-broken00.status
"$AIB_BIN" hook end claude </dev/null >/dev/null 2>&1
check "also next to a damaged sidecar" "$(status "$a") $(status "$b")" "active active"
rm -f sessions/.live/claude-20200101-000000-broken00.status
finish "$B"; AIB_LIVE_PID="$Q" start cccccccc-3333-4333-8333-333333333333 startup; c="$SID"
"$AIB_BIN" hook end claude </dev/null >/dev/null 2>&1; "$AIB_BIN" hook event claude Stop </dev/null >/dev/null 2>&1
check "no payload and no map: another process's session is not touched" "$(status "$c") $(last "$c")" "active SessionStart"

# 11. A payload over the read limit is cut; only the base fields before the tool's count.
barrack large
start "$A" startup; a="$SID"; start "$B" startup; b="$SID"
big="$(head -c 90000 /dev/zero | tr '\0' x)"
printf '{"session_id":"%s","hook_event_name":"PostToolUse","tool_name":"Bash","tool_input":{"session_id":"%s"},"tool_response":"%s"}' "$A" "$B" "$big" \
    | "$AIB_BIN" hook event claude PostToolUse >/dev/null 2>&1
check "a cut payload still names its conversation" "$(last "$a") $(last "$b")" "PostToolUse SessionStart"
printf '{"hook_event_name":"PostToolUse","tool_name":"Bash","tool_input":{"session_id":"%s"},"tool_response":"%s"}' "$B" "$big" \
    | "$AIB_BIN" hook event claude PostToolUse >/dev/null 2>&1
check "an id inside the tool's input is not a conversation" "$(last "$b")" "SessionStart"

# 12. A damaged sidecar next to it does not stop the others.
echo '{"conversation": "'"$A"'", broken' > sessions/.live/claude-20200101-000000-broken00.status
event "$A" Stop
check "a damaged sidecar is skipped" "$(last "$a")" "Stop"

# 13. Hooks that overlap. A slow one, which found its session before that was over, does not
#     bring it back; two starts of one conversation do not both give way.
barrack overlap
start "$A" startup; a="$SID"; finish "$A"
aib_live_write "$a" working PostToolUse tool_activity
check "a late write does not reopen an ended session" "$(last "$a")" "SessionEnd"
start "$B" startup; b="$SID"; edit_status "$b" '.superseded_by = "claude-x"'
aib_live_write "$b" done Stop turn_complete
check "nor one that was replaced" "$(_aib_sidecar_field "$b" superseded_by)" "claude-x"
barrack two-starts
for s in one two; do payload "$A" SessionStart compact > in; _ARCH_PAYLOAD="$(cat in)"; aib_live_write "claude-$s" working SessionStart session_start; done
_aib_supersede_earlier claude-one; _aib_supersede_earlier claude-two
check "of two overlapping starts exactly one goes on" "$(_aib_conversation_session "$A")" "claude-one"
_ARCH_PAYLOAD=""
# The same for real: the hook is registered twice, both start at once.
barrack two-hooks
for s in 1 2 3; do payload "$A" SessionStart startup | "$AIB_BIN" hook start claude > "$TMP/out-$s" 2>/dev/null & pids[$s]=$!; done
wait "${pids[1]}" "${pids[2]}" "${pids[3]}"
one="$(_aib_conversation_session "$A")"
check "of hooks that start one conversation together, the one that goes on has its file and row and is named" \
    "$(ls "sessions/$one.md" 2>/dev/null) $(row "$one") $(cat "$TMP"/out-[123] | grep -c "Your session file: sessions/$one.md")" "sessions/$one.md 1 1"
barrack gave-way
( _aib_supersede_earlier() { edit_status "$1" '.superseded_by = "claude-x"'; }; payload "$A" SessionStart startup | cmd_hook_start claude ) > "$TMP/out" 2>/dev/null
check "the one that gave way makes no file, no row and says nothing" "$(files) $(grep -c '^| claude-' SESSIONS.md) $(wc -c < "$TMP/out" | tr -d ' ')" "0 0 0"
# A lock that is held is waited for, not passed; one left by a killed hook is taken over.
barrack held-lock
start "$A" startup; a="$SID"; edit_status "$a" '.session_id = "claude-old"'; mv "sessions/.live/$a.status" sessions/.live/claude-old.status
_ARCH_PAYLOAD="$(payload "$A" SessionStart startup)"; aib_live_write claude-new working SessionStart session_start; _ARCH_PAYLOAD=""
mkdir "sessions/.live/.start-$A"; _aib_supersede_earlier claude-new
check "a start that did not get its turn marks nobody and leaves the lock" "$(_aib_sidecar_field claude-old superseded_by)$([ -d "sessions/.live/.start-$A" ] && echo held)" "held"
touch -t 202601010000 "sessions/.live/.start-$A"; _aib_supersede_earlier claude-new
check "an old lock is no turn" "$(_aib_sidecar_field claude-old superseded_by) $(ls -d sessions/.live/.start-* 2>/dev/null | wc -l | tr -d ' ')" "claude-new 0"
# Another end takes .active away between the look and the read (here: it cannot be read).
barrack active-gone
start "$A" startup; a="$SID"; chmod 000 sessions/.active; finish "$A"
check "an end goes through when .active is gone by the time it is read" "$(status "$a") $(sealed "$a")" "completed yes"
# `claude rc` quits: all its conversations end at the same moment.
barrack all-end
ids=()
for n in 1 2 3 4 5 6 7 8; do start "${n}${n}${n}${n}${n}${n}${n}${n}-1111-4111-8111-111111111111" startup; ids+=("$SID"); done
pids=()
for n in 1 2 3 4 5 6 7 8; do finish "${n}${n}${n}${n}${n}${n}${n}${n}-1111-4111-8111-111111111111" & pids+=($!); done
wait "${pids[@]}"
(cleanup_stale) >/dev/null 2>&1   # a row another end wrote back goes here
done_n=0; for s in "${ids[@]}"; do [ "$(status "$s") $(sealed "$s") $(row "$s")" = "completed yes 0" ] && done_n=$((done_n + 1)); done
check "conversations that end together are all completed, sealed and off the index" "$done_n $(ls SESSIONS.md* | tr '\n' ' ')" "8 SESSIONS.md "

exit "$FAILED"
