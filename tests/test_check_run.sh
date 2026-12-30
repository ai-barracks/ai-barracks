#!/usr/bin/env bash
# 1.14: `aib check run` — aib runs the check command (agent.yaml `check:` or the one
# after --) and the exit code judges: pass / fail / timeout. With a session it keeps the
# run in sessions/.checks/runs/<id>.json and, for an active session, rewrites the
# header's Check line; an ended session file is never touched. [AIB CHECK] names the
# command to run, `aib barracks audit` counts the Check results aib wrote, and
# `aib verify` reads the run. Design: docs/rfcs/v1.14-outside-check.md.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
AIB="$ROOT/bin/aib"
fail() { echo "FAIL: $1"; exit 1; }
pass() { echo "PASS: $1"; }
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
export HOME="$TMP/home" AIB_CODEX_HOOKS=0 AIB_NO_UPDATE_CHECK=1 AIB_CLAUDE_SETTINGS="$TMP/home/claude-settings.json" \
       AIB_REGISTER_FORCE=1 AIB_REGISTRY="$TMP/home/.aib/barracks.json" CODEX_HOME="$TMP/codex-home" \
       AIB_LIVE_PID=$$ AIB_LIVE_LSTART="test" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
unset AIB_WRAPPER_SESSION_ID AIB_WRAPPER_ROOT AIB_START_TASK AIB_CHECK_TIMEOUT
mkdir -p "$HOME"

# --- 1. no command, not a barrack, the command's exit code ------------------------------
"$AIB" init "$TMP/b" </dev/null >/dev/null 2>&1 || fail "init"
cd "$TMP/b" || fail cd
"$AIB" check run >/dev/null 2>&1; [ $? -eq 2 ] || fail "no command should exit 2"
( cd "$TMP" && "$AIB" check run -- true >/dev/null 2>&1 ); [ $? -eq 2 ] || fail "outside a barrack should exit 2"
"$AIB" check run --bogus >/dev/null 2>&1; [ $? -eq 2 ] || fail "unknown option should exit 2"
"$AIB" check run -- 'exit 0' >/dev/null 2>&1 || fail "pass should exit 0"
"$AIB" check run -- 'echo nope; exit 3' > "$TMP/fail.out" 2>&1; [ $? -eq 1 ] || fail "fail should exit 1"
grep -q 'exit 3' "$TMP/fail.out" && grep -q '→ 실패' "$TMP/fail.out" && grep -q '^nope$' "$TMP/fail.out" || fail "fail output: $(cat "$TMP/fail.out")"
out="$("$AIB" check run --json -- printf '%s|' 'a b' "c'd")" || fail "several words after --"
jq -e '.result == "pass" and .tail == "a b|c'"'"'d|" and .source == "argument" and .session_id == null and .check_line == null' <<<"$out" >/dev/null \
    || fail "several words keep their quoting: $out"
# agent.yaml check, double-quoted with an escaped quote inside
sed -i.bak 's/^check: .*/check: "printf \\"%s\\" ok; exit 0"  # 확인 명령/' agent.yaml && rm -f agent.yaml.bak
out="$("$AIB" check run --json)" || fail "agent.yaml check: $out"
jq -e '.command == "printf \"%s\" ok; exit 0" and .source == "agent.yaml" and .tail == "ok" and .exit == 0 and (.seconds | type == "number")' <<<"$out" >/dev/null \
    || fail "agent.yaml command: $out"
# 1.19.2: single quotes ('' is one ') — the quotes used to stay in the command (exit 127)
cp agent.yaml "$TMP/agent.yaml.keep"
set_check() { { grep -v '^check:' "$TMP/agent.yaml.keep"; printf 'check: %s\n' "$1"; } > agent.yaml; }
set_check "'printf ''%s # %s'' a b'  # note"
out="$("$AIB" check run --json)" || fail "single-quoted check: $out"
jq -e '.command == "printf '"'%s # %s'"' a b" and .exit == 0 and .tail == "a # b"' <<<"$out" >/dev/null || fail "single-quoted command: $out"
set_check "'true'"; out="$("$AIB" check run --json)" || fail "plain single-quoted check: $out"
[ "$(jq -r .command <<<"$out")" = true ] || fail "plain single-quoted command: $out"
for empty in "# later" "'' # none" "' '" '""'; do
    set_check "$empty"; "$AIB" check run >/dev/null 2>&1; [ $? -eq 2 ] || fail "check: $empty is no command (exit 2)"
done
# a value that goes on in the next line: the first half alone would pass
{ grep -v '^check:' "$TMP/agent.yaml.keep"; printf "check: 'echo ''hello\n  world'' && false'\n"; } > agent.yaml
"$AIB" check run >/dev/null 2>&1 && fail "half of a multi-line check must not pass"
cp "$TMP/agent.yaml.keep" agent.yaml
pass "exit code judges (0 pass, 1 fail, 2 could not run); -- words keep their quoting; agent.yaml check"

# --- 2. timeout ends the whole process group --------------------------------------------
start=$(date +%s)
"$AIB" check run --timeout 1 --json -- 'sleep 31337 & sleep 31337; echo never' > "$TMP/to.json" 2>/dev/null; rc=$?
[ "$rc" -eq 1 ] || fail "timeout should exit 1 (got $rc)"
[ $(( $(date +%s) - start )) -lt 20 ] || fail "timeout took too long"
jq -e '.result == "timeout" and .exit == null and .timeout == 1' "$TMP/to.json" >/dev/null || fail "timeout record: $(cat "$TMP/to.json")"
sleep 1
pgrep -f 'sleep 31337' >/dev/null && fail "a child of the check command survived the timeout"
AIB_CHECK_TIMEOUT=abc "$AIB" check run -- true >/dev/null 2>&1; [ $? -eq 2 ] || fail "a bad AIB_CHECK_TIMEOUT should exit 2"
pass "timeout: TERM/KILL to the process group, result timeout, exit 1"

# --- 3. the output tail -----------------------------------------------------------------
out="$("$AIB" check run --json -- 'for i in $(seq 1 100); do printf "\033[32mline %s\033[0m\n" $i; done')"
jq -e '(.tail | split("\n") | length) == 40 and (.tail | startswith("line 61")) and (.tail | endswith("line 100")) and (.tail | test("\u001b") | not)' <<<"$out" >/dev/null \
    || fail "tail: last 40 lines without colour: $(jq -c .tail <<<"$out" | head -c 300)"
out="$("$AIB" check run --json -- 'perl -Mutf8 -CS -e "print \"가\" x 5000, \"\n\""')"
jq -e '(.tail | length) <= 4001 and (.tail | startswith("…")) and (.tail | endswith("가"))' <<<"$out" >/dev/null \
    || fail "tail: 4000 characters, cut on a character: $(jq -c '.tail | length' <<<"$out")"
out="$("$AIB" check run --json -- 'printf "50%%\r100%%\n"')"
[ "$(jq -r .tail <<<"$out")" = "100%" ] || fail "carriage-return overwrites: $(jq -c .tail <<<"$out")"
pass "tail: 40 lines, 4000 characters, no ANSI codes or progress overwrites"

# --- 4. an active session: the Check line and the record ---------------------------------
"$AIB" hook start claude > "$TMP/start.out" 2>/dev/null || fail "hook start"
sid="$(cat sessions/.active)"
f="sessions/$sid.md"
chmod 640 "$f"
"$AIB" check run --session "$sid" -- 'echo 12 passing' > "$TMP/run.out" 2>&1 || fail "run with session: $(cat "$TMP/run.out")"
line="$(grep '^- \*\*Check\*\*:' "$f")"
[[ "$line" =~ ^-\ \*\*Check\*\*:\ \`echo\ 12\ passing\`\ —\ aib\ check\ run,\ exit\ 0,\ [0-9]+초\ →\ 통과$ ]] || fail "Check line: $line"
[ "$(grep -c '\*\*Check\*\*' "$f")" = 1 ] || fail "more than one Check line"
rec="sessions/.checks/runs/$sid.json"
jq -e --arg s "$sid" --arg l "${line#- \*\*Check\*\*: }" \
    '.schema == 1 and .session_id == $s and .result == "pass" and .exit == 0 and .check_line == $l and .tail == "12 passing"
     and (.at | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}$"))' "$rec" >/dev/null || fail "record: $(cat "$rec")"
perl -e 'exit(((stat shift)[2] & 0777) == 0640 ? 0 : 1)' "$f" || fail "the session file lost its mode"
grep -q '^## Log' "$f" && grep -q '^- \*\*Done\*\*: (pending)' "$f" || fail "the rest of the file changed"
# A record that cannot be written: the Check stays too, or the two would be of different runs.
unwritten() {  # <what>: a failing check now ends with 2 and leaves Check and record as they were
    local rc=0
    "$AIB" check run --session "$sid" -- 'exit 3' > "$TMP/uw.out" 2>&1 || rc=$?
    [ "$rc" = 2 ] && grep -q 'could not write the record of this run' "$TMP/uw.out" || fail "$1: exit $rc, $(cat "$TMP/uw.out")"
    [ "$(grep '^- \*\*Check\*\*:' "$f")" = "$line" ] || fail "$1: the Check is of a run without a record: $(grep '^- \*\*Check\*\*:' "$f")"
    [ -z "$(find sessions/.checks/runs -name '.*' -type f)" ] || fail "$1: left $(find sessions/.checks/runs -name '.*' -type f)"
}
cp "$rec" "$TMP/rec.before"
if [ "$(id -u)" != 0 ]; then
    chmod 500 sessions/.checks/runs; unwritten "a folder that cannot be written"; chmod 700 sessions/.checks/runs
    cmp -s "$rec" "$TMP/rec.before" || fail "the record changed"
fi
mkdir "$TMP/outside"; echo mine > "$TMP/outside/file"
rm "$rec"; mkdir "$rec"; unwritten "a folder in the record's place"; [ -z "$(ls -A "$rec")" ] || fail "written into the folder: $(ls -A "$rec")"; rmdir "$rec"
ln -s "$TMP/outside" "$rec"; unwritten "a link to a folder"; rm "$rec"
ln -s "$TMP/outside/file" "$rec"; unwritten "a link to a file"; [ -L "$rec" ] || fail "the link was replaced"; rm "$rec"
[ "$(ls -A "$TMP/outside") $(cat "$TMP/outside/file")" = "file mine" ] || fail "written outside the barrack: $(ls -A "$TMP/outside")"
cp "$TMP/rec.before" "$rec"
grep -q 'Check에 적음' "$TMP/run.out" || fail "text output does not say where: $(cat "$TMP/run.out")"
"$AIB" check run --session "$sid" -- 'exit 4' >/dev/null 2>&1
grep -q '^- \*\*Check\*\*: `exit 4` — aib check run, exit 4, [0-9]*초 → 실패$' "$f" || fail "second run: $(grep Check "$f")"
jq -e '.result == "fail" and .exit == 4' "$rec" >/dev/null || fail "record keeps the last run: $(cat "$rec")"
[ -z "$(find sessions/.checks/runs -name '.*')" ] || fail "temporary files left behind"
"$AIB" check run --session "no-such" -- true >/dev/null 2>&1; [ $? -eq 2 ] || fail "unknown session should exit 2"
"$AIB" check run --session "../x" -- true >/dev/null 2>&1; [ $? -eq 2 ] || fail "a path as session should exit 2"
pass "active session: aib writes the Check line (result after →), the record keeps the last run"

# A session started by `aib start` names itself (AIB_WRAPPER_SESSION_ID).
AIB_WRAPPER_SESSION_ID="$sid" "$AIB" check run -- 'echo from-wrapper' >/dev/null 2>&1 || fail "wrapper session"
grep -q '`echo from-wrapper`' "$f" || fail "AIB_WRAPPER_SESSION_ID was not used: $(grep Check "$f")"

# The end checks read aib's line as a result (no CHECK_MISSING for it).
perl -0pi -e 's/^- \*\*Task\*\*: .*$/- **Task**: 확인 명령 시험/m; s/(## Log\n(?:<!--.*\n)*)/$1- [10:00] 시험 → 끝\n/' "$f"
"$AIB" hook end claude > "$TMP/end.out" 2>&1
[ -f "$f" ] || fail "the session file is gone: $(cat "$TMP/end.out")"
grep -q CHECK_MISSING "$TMP/end.out" sessions/.violations* 2>/dev/null && fail "aib's Check line read as missing"
before="$(shasum "$f")"
"$AIB" check run --session "$sid" -- 'echo later' > "$TMP/ended.out" 2>&1 || fail "run on an ended session"
[ "$(shasum "$f")" = "$before" ] || fail "an ended session file changed"
jq -e '.check_line == null and .tail == "later"' "$rec" >/dev/null || fail "ended session record: $(cat "$rec")"
grep -q '끝난 세션' "$TMP/ended.out" || fail "text output for an ended session: $(cat "$TMP/ended.out")"
pass "ended session: the file stays as sealed; only the record changes (check_line null)"

# --- 5. no single Check line; a symlinked records folder --------------------------------
cat > sessions/manual-1.md <<'EOF'
# Session: manual-1

- **Status**: active
- **Task**: x

## Log
- **Check**: not the header
EOF
"$AIB" check run --session manual-1 -- true > "$TMP/nocheck.out" 2>&1 || fail "no Check line should still run"
grep -q 'no single Check line' "$TMP/nocheck.out" || fail "no warning: $(cat "$TMP/nocheck.out")"
grep -q '^- \*\*Check\*\*: not the header$' sessions/manual-1.md || fail "a Check line below the header was changed"
jq -e '.check_line == null' sessions/.checks/runs/manual-1.json >/dev/null || fail "record without a Check line"
mv sessions/.checks/runs "$TMP/runs-real"; mkdir -p "$TMP/elsewhere"; ln -s "$TMP/elsewhere" sessions/.checks/runs
"$AIB" check run --session "$sid" -- true >/dev/null 2>&1; [ $? -eq 2 ] || fail "a symlinked runs folder should exit 2"
[ -z "$(ls -A "$TMP/elsewhere")" ] || fail "wrote through the link"
rm sessions/.checks/runs; mv "$TMP/runs-real" sessions/.checks/runs
pass "a header without one Check line is left alone (warning); a symlinked records folder is refused"

# --- 6. [AIB CHECK] names the command to run ---------------------------------------------
sed -i.bak 's/^check: .*/check: "make test"  # 확인 명령/' agent.yaml && rm -f agent.yaml.bak
"$AIB" hook start claude > "$TMP/start2.out" 2>/dev/null || fail "hook start 2"
sid2="$(cat sessions/.active)"
grep -qF "[AIB CHECK] 이 배럭의 확인 명령: make test (agent.yaml check) — 끝낼 때 \`aib check run --session $sid2\`" "$TMP/start2.out" \
    || fail "Claude [AIB CHECK]: $(grep 'AIB CHECK' "$TMP/start2.out")"
"$AIB" hook end claude >/dev/null 2>&1
jq -n '{hook_event_name:"SessionStart",session_id:"chk-run-1"}' | "$AIB" hook native codex > "$TMP/codex.out" || fail "Codex SessionStart"
csid="$(jq -r '.hookSpecificOutput.additionalContext' "$TMP/codex.out" | sed -n 's/.*`aib check run --session \([^`]*\)`.*/\1/p')"
[ -n "$csid" ] && [ -f "sessions/$csid.md" ] || fail "Codex [AIB CHECK] should name its own session: '$csid'"
jq -n '{hook_event_name:"SessionEnd",session_id:"chk-run-1"}' | "$AIB" hook native codex >/dev/null 2>&1
"$AIB" init "$TMP/p" --check "make test" --dry-run --json 2>/dev/null | jq -e '.prompt_preview.policy_line | contains("--session <세션 ID>")' >/dev/null \
    || fail "preview [AIB CHECK]"
pass "[AIB CHECK]: aib check run --session <this session> (Claude, Codex); the preview shows the placeholder"

# --- 7. audit counts aib's Check results; verify reads the run ----------------------------
mk() {  # <sid> <check>
    cat > "sessions/$1.md" <<EOF
# Session: $1

- **Client**: Claude Code
- **Started**: 2026-12-20 09:00
- **Ended**: 2026-12-20 10:00
- **Status**: completed
- **Task**: 작업 $1
- **Done**: 시험 통과
- **Check**: $2

## Log
- [09:30] 작업 → 끝
EOF
}
rm -f sessions/*.md
mk claude-20261220-090000-aaaa '`make test` — aib check run, exit 0, 3초 → 통과'
mk claude-20261220-091000-bbbb 'make test → 통과'
jq -n '{schema:1, session_id:"claude-20261220-090000-aaaa", command:"make test", source:"agent.yaml", result:"pass", exit:0,
        seconds:3.2, timeout:600, at:"2026-12-20T09:55", tail:"ok 12", check_line:"`make test` — aib check run, exit 0, 3초 → 통과"}' \
    > sessions/.checks/runs/claude-20261220-090000-aaaa.json
# A record whose line the agent later rewrote is not aib's result any more.
jq -n '{schema:1, session_id:"claude-20261220-091000-bbbb", command:"make test", source:"agent.yaml", result:"fail", exit:2,
        seconds:1, timeout:600, at:"2026-12-20T10:05", tail:"", check_line:"`make test` — aib check run, exit 2, 1초 → 실패"}' \
    > sessions/.checks/runs/claude-20261220-091000-bbbb.json
"$AIB" barracks audit --json | jq -e '.items[] | select(.id == "done_check") | .detail == {sessions: 2, done: 2, check: 2, ran: 1}' >/dev/null \
    || fail "audit done_check: $("$AIB" barracks audit --json | jq -c '.items[] | select(.id == "done_check") | .detail')"
"$AIB" barracks audit | grep -q 'aib가 돌림 1' || fail "audit text: $("$AIB" barracks audit | grep -i done)"
mkdir -p "$TMP/bin"
cat > "$TMP/bin/codex" <<EOF
#!/bin/bash
printf '%s\n' "\$@" > "$TMP/codex.args"
echo '{"type":"thread.started"}'; echo '{"type":"turn.started"}'
jq -cn '{type:"item.completed",item:{type:"agent_message",text:"{\"verdict\":\"met\",\"summary\":\"s\",\"gaps\":[]}"}}'
echo '{"type":"turn.completed","usage":{"input_tokens":5,"output_tokens":7}}'
EOF
chmod +x "$TMP/bin/codex"
AIB_CLIENT_DIRS="$TMP/bin" PATH="$TMP/bin:$PATH" "$AIB" verify claude-20261220-090000-aaaa --json >/dev/null 2>&1 || fail "verify"
grep -q 'Check 실행 기록(aib가 돌림): `make test` → pass, exit 0, 3.2초' "$TMP/codex.args" || fail "verify prompt has no run: $(grep -n '실행' "$TMP/codex.args")"
grep -q '출력 끝: ok 12' "$TMP/codex.args" || fail "verify prompt has no tail"
pass "audit: ran counts Check lines aib wrote; verify gives the checker the run"
echo "ALL PASS"
