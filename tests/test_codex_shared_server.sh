#!/usr/bin/env bash
# 1.16.0: Codex's shared background server runs every session's hooks and commands with the
# environment of the session that started the server. AIB_WRAPPER_SESSION_ID then names
# that session: later ones were told to write into its file, even after it had ended and
# been sealed (2026-12-20, codex-cli 0.179.0). aib now finds the session a hook belongs to
# by itself, and when it cannot be certain the Codex session gets a file of its own.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
AIB="$ROOT/bin/aib"
fail() { echo "FAIL: $1"; [ ! -s "$TMP/out" ] || tail -20 "$TMP/out"; exit 1; }
pass() { echo "PASS: $1"; }
TMP="$(mktemp -d)"; trap 'touch "$TMP/quit"; wait; rm -rf "$TMP"' EXIT
export HOME="$TMP/home" CODEX_HOME="$TMP/codex-home" AIB_CODEX_HOOKS=0 AIB_NO_UPDATE_CHECK=1 AIB_RECALL=0 \
       AIB_REGISTRY="$TMP/home/.aib/barracks.json" AIB_LIVE_PID=$$ AIB_LIVE_LSTART="test"
unset AIB_WRAPPER_SESSION_ID AIB_WRAPPER_ROOT AIB_START_TASK MAP_SESSION_ID CODEX_SESSION_ID CODEX_THREAD_ID
mkdir -p "$HOME" "$CODEX_HOME" "$TMP/bin" "$TMP/barrack" "$TMP/other"
for b in barrack other; do touch "$TMP/$b/AGENTS.md"; printf 'name: %s\n' "$b" > "$TMP/$b/agent.yaml"; done
cd "$TMP/barrack" || exit 1
B="$(pwd -P)"

# uuid7 <seconds from now>: a Codex session ID. Its first 48 bits are the creation time (ms).
now_ms() { perl -MTime::HiRes=time -e 'printf "%d", time * 1000'; }
uuid7() { local ms=$(( $(now_ms) + $1 * 1000 )); printf '%08x-%04x-7abc-8def-%06x%06x\n' $((ms >> 16)) $((ms & 65535)) $RANDOM $RANDOM; }
# hook <event> <native id>, in the environment the caller sets up.
hook() { jq -n --arg e "$1" --arg s "$2" '{hook_event_name:$e,session_id:$s}' | "$AIB" hook native codex; }
# server_hook <env session> <env root> <event> <native id>: the same hook run by a server
# which <env session> had started.
server_hook() { ( export AIB_WRAPPER_SESSION_ID="$1" AIB_WRAPPER_ROOT="$2"; hook "$3" "$4" ); }
told() { jq -r '.hookSpecificOutput.additionalContext' "$1" | sed -n 's/^\[AIB SESSION\] Your session file: .*\/sessions\/\(.*\)\.md$/\1/p'; }
wait_for() { local i; for i in {1..100}; do [ -e "$1" ] && return 0; sleep 0.1; done; fail "timed out waiting for ${1##*/}"; }
export -f now_ms uuid7 hook server_hook
export AIB TMP

# `codex` here runs $TMP/act.<name>, then stays open until $TMP/quit.<name>.
cat > "$TMP/bin/codex" <<'SH'
#!/bin/bash
echo "$AIB_WRAPPER_SESSION_ID" > "$TMP/$NAME.sid"
[ ! -f "$TMP/act.$NAME" ] || . "$TMP/act.$NAME"
touch "$TMP/$NAME.ready"
until [ -e "$TMP/quit.$NAME" ] || [ -e "$TMP/quit" ]; do sleep 0.1; done
SH
chmod +x "$TMP/bin/codex"
# open_codex <name>: `aib start codex` in the background; its own session ID in $TMP/<name>.sid.
open_codex() { NAME="$1" PATH="$TMP/bin:$PATH" "$AIB" start codex </dev/null >"$TMP/$1.log" 2>&1 & eval "pid_$1=$!"; wait_for "$TMP/$1.ready"; }
close_codex() { touch "$TMP/quit.$1"; eval "wait \$pid_$1"; }

# --- 1. The server's session has ended: nobody is sent to its file --------------------------
open_codex old; old="$(cat "$TMP/old.sid")"
( until [ -e "$TMP/old.closed" ]; do
      [ -e "sessions/.live/native/$old.wrapper" ] || ! grep -q '^- \*\*Status\*\*: active' "sessions/$old.md" || touch "$TMP/gap"
  done ) & watcher=$!
close_codex old; touch "$TMP/old.closed"; wait "$watcher"
[ ! -e "$TMP/gap" ] || fail "while a session ends, its file looked like one of an older aib (note gone, still active)"
[ -f "sessions/.seals/$old.sha256" ] || fail "setup: the first session is not sealed"
before="$(shasum "sessions/$old.md")"
server_hook "$old" "$B" SessionStart "$(uuid7 0)" > "$TMP/out"
sid="$(told "$TMP/out")"
[ -n "$sid" ] && [ "$sid" != "$old" ] || fail "a later session was told to write into the ended session: '$sid'"
[ "$(shasum "sessions/$old.md")" = "$before" ] || fail "the ended session file changed"
# The agent may have put Status back to active; the seal still says it ended.
sed -i.bak 's/^- \*\*Status\*\*: .*/- **Status**: active/' "sessions/$old.md" && rm -f "sessions/$old.md.bak"
server_hook "$old" "$B" SessionStart "$(uuid7 0)" > "$TMP/out"
[ "$(told "$TMP/out")" != "$old" ] || fail "a sealed session was reused because its Status said active"
# Killed, it could not end its session: the file still says active, but it is not theirs.
printf 'uuid7 0 > "$TMP/killed.id"; server_hook "%s" "%s" SessionStart "$(cat "$TMP/killed.id")" >/dev/null\n' "$old" "$B" > "$TMP/act.killed"
open_codex killed; killed="$(cat "$TMP/killed.sid")"
kill -9 "$pid_killed"; wait "$pid_killed" 2>/dev/null; touch "$TMP/quit.killed"
for id in "$(uuid7 900)" "$(uuid7 901)" "$(cat "$TMP/killed.id")"; do
    server_hook "$killed" "$B" SessionStart "$id" > "$TMP/out"
    [ "$(told "$TMP/out")" != "$killed" ] || fail "a later session was told to write into a killed session"
done
pass "a server started by an ended session: later sessions do not get its file"

# --- 2. `aib start codex` on that server gets the file aib made for it ----------------------
printf 'server_hook "%s" "%s" SessionStart "$(uuid7 0)" > "$TMP/new.json"\n' "$old" "$B" > "$TMP/act.new"
open_codex new; new="$(cat "$TMP/new.sid")"
[ "$(told "$TMP/new.json")" = "$new" ] || fail "told $(told "$TMP/new.json"), not its own $new"
( cd "$TMP/other" && printf 'server_hook "%s" "%s" SessionStart "$(uuid7 0)" > "$TMP/far.json"\n' "$old" "$B" > "$TMP/act.far" && open_codex far && touch "$TMP/quit.far" && wait )
[ "$(told "$TMP/far.json")" = "$(cat "$TMP/far.sid")" ] || fail "another barrack: told $(told "$TMP/far.json"), not its own $(cat "$TMP/far.sid")"
pass "aib start codex on a shared server: its own file, in this barrack and in another"

# --- 3. Sessions side by side ---------------------------------------------------------------
# `new` is running and has its Codex session. A second one and a plain `codex` come on.
printf 'uuid7 0 > "$TMP/two.id"; server_hook "%s" "%s" SessionStart "$(cat "$TMP/two.id")" > "$TMP/two.json"\n' "$new" "$B" > "$TMP/act.two"
open_codex two; two="$(cat "$TMP/two.sid")"
[ "$(told "$TMP/two.json")" = "$two" ] || fail "second session: told $(told "$TMP/two.json"), not its own $two"
server_hook "$new" "$B" SessionStart "$(uuid7 0)" > "$TMP/out"
case "$(told "$TMP/out")" in codex-native-*) ;; *) fail "a plain codex got the file of an aib session: $(told "$TMP/out")" ;; esac
server_hook "$new" "$B" UserPromptSubmit "$(cat "$TMP/two.id")" > "$TMP/out"
jq -e '.event == "UserPromptSubmit"' "sessions/.live/$two.status" >/dev/null || fail "later events of the second session went elsewhere"
close_codex two
[ -z "$(find sessions/.live/native -name "$two*")" ] || fail "the ended session left its launch note behind"
pass "side by side: each aib session keeps its own file; a plain codex gets a separate one"

# Two starts that have not reported yet, and a Codex session that could be either.
open_codex p; open_codex q
id="$(uuid7 1)"
server_hook "$old" "$B" SessionStart "$id" > "$TMP/out"; own="$(told "$TMP/out")"
case "$own" in codex-native-*) ;; *) fail "guessed between two sessions: $own" ;; esac
# Nor is a third start the answer for a session that one of the first two may have made.
open_codex r3
server_hook "$old" "$B" SessionStart "$(uuid7 0)" > "$TMP/out"
case "$(told "$TMP/out")" in codex-native-*) ;; *) fail "guessed the newest of three sessions: $(told "$TMP/out")" ;; esac
close_codex r3
# It stays there when the other start is gone, and the start that is left is not free to take.
close_codex p
server_hook "$old" "$B" UserPromptSubmit "$id" > "$TMP/out"
jq -e '.event == "UserPromptSubmit"' "sessions/.live/$own.status" >/dev/null || fail "the session moved to another file midway"
server_hook "$old" "$B" SessionStart "$(uuid7 1)" > "$TMP/out"
case "$(told "$TMP/out")" in codex-native-*) ;; *) fail "a plain codex took a start that may have reported already" ;; esac
close_codex q
# A Codex session made before a start, by less than a second or by an hour, or long after
# it is not that start's session.
until [ $(( $(now_ms) % 1000 )) -lt 300 ]; do sleep 0.05; done
id="$(uuid7 0)"; open_codex late
server_hook "$old" "$B" SessionStart "$id" > "$TMP/out"
case "$(told "$TMP/out")" in codex-native-*) ;; *) fail "a session made just before a start was taken for it" ;; esac
for off in -3600 3600; do
    server_hook "$old" "$B" SessionStart "$(uuid7 $off)" > "$TMP/out"
    case "$(told "$TMP/out")" in codex-native-*) ;; *) fail "a session made ${off}s away was taken for this start" ;; esac
done
close_codex late
pass "not certain: a separate file, never a guess"

# --- 4. Without a shared server the environment is right, /new included ----------------------
cat > "$TMP/act.solo" <<'SH'
hook SessionStart "$(uuid7 0)" > "$TMP/solo1.json"; id="$(uuid7 900)"; hook SessionStart "$id" > "$TMP/solo2.json"
CODEX_SESSION_ID="$id" "$AIB" check run -- 'echo after-new' > "$TMP/solo.chk" 2>&1
SH
open_codex solo; solo="$(cat "$TMP/solo.sid")"
[ "$(told "$TMP/solo1.json")" = "$solo" ] || fail "own process: told $(told "$TMP/solo1.json")"
[ "$(told "$TMP/solo2.json")" = "$solo" ] || fail "own process, /new: told $(told "$TMP/solo2.json")"
grep -q '^- \*\*Check\*\*: `echo after-new`' "sessions/$solo.md" || fail "own process, /new: check run lost the session"
close_codex solo
# Hooks off or not trusted: the session is still known to its own commands.
printf 'CODEX_SESSION_ID="$(uuid7 0)" "$AIB" check run -- "echo no-hooks" >/dev/null 2>&1\n' > "$TMP/act.nohook"
open_codex nohook
grep -q '^- \*\*Check\*\*: `echo no-hooks`' "sessions/$(cat "$TMP/nohook.sid").md" || fail "own process without hooks: check run lost the session"
close_codex nohook
# A start by an older aib left no launch note: its environment is used while it is active.
sed 's/^- \*\*Status\*\*: .*/- **Status**: active/' "sessions/$new.md" > sessions/codex-older-aib.md
server_hook codex-older-aib "$B" SessionStart "$(uuid7 900)" > "$TMP/out"
[ "$(told "$TMP/out")" = codex-older-aib ] || fail "a session started by an older aib lost its file"
( export AIB_WRAPPER_SESSION_ID=codex-older-aib AIB_WRAPPER_ROOT="$B" CODEX_SESSION_ID="$(uuid7 900)"; "$AIB" check run -- 'echo older' ) > "$TMP/out" 2>&1
grep -q '^- \*\*Check\*\*: `echo older`' sessions/codex-older-aib.md || fail "check run lost a session started by an older aib"
pass "no shared server: the session keeps its file across /new; older starts keep theirs"

# --- 5. aib check run inside such a session --------------------------------------------------
( export AIB_WRAPPER_SESSION_ID="$new" AIB_WRAPPER_ROOT="$B" CODEX_SESSION_ID="$(cat "$TMP/two.id")"
  "$AIB" check run --json -- 'echo not-mine' ) > "$TMP/out" 2>&1 || fail "check run"
! grep -q 'not-mine' "sessions/$new.md" || fail "check run wrote its result into another session's Check"
jq -e '.session_id == null' "$TMP/out" >/dev/null || fail "check run named a session that is not this one"
printf 'uuid7 0 > "$TMP/chk.id"; server_hook "%s" "%s" SessionStart "$(cat "$TMP/chk.id")" >/dev/null\n' "$new" "$B" > "$TMP/act.chk"
open_codex chk; chk="$(cat "$TMP/chk.sid")"
( export AIB_WRAPPER_SESSION_ID="$new" AIB_WRAPPER_ROOT="$B" CODEX_SESSION_ID="$(cat "$TMP/chk.id")"
  "$AIB" check run -- 'echo mine' ) > "$TMP/out" 2>&1 || fail "check run"
grep -q '^- \*\*Check\*\*: `echo mine`' "sessions/$chk.md" || fail "check run did not write its own session's Check"
( cd "$TMP/other" && export AIB_WRAPPER_SESSION_ID="$new" AIB_WRAPPER_ROOT="$B" CODEX_SESSION_ID="$(uuid7 0)" && "$AIB" check run -- true ) > "$TMP/out" 2>&1 \
    || fail "check run in another barrack stopped on the server's session"
# Another client started from a Codex shell inherits CODEX_SESSION_ID: not its session.
( export CODEX_SESSION_ID="$(cat "$TMP/chk.id")"; "$AIB" check run --json -- 'echo nested' ) > "$TMP/out" 2>&1 || fail "check run"
jq -e '.session_id == null' "$TMP/out" >/dev/null && ! grep -q nested "sessions/$chk.md" || fail "a client started inside Codex wrote into the Codex session's Check"
close_codex chk; close_codex new
pass "aib check run: the result goes to this Codex session, not to the server's"
