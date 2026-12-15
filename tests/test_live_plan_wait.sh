#!/usr/bin/env bash
# 1.10: a Claude plan to approve (ExitPlanMode) or a question to answer
# (AskUserQuestion) shows as blocked, the same as a permission prompt.
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
AIB_BIN="${SCRIPT_DIR}/../bin/aib"
fail() { echo "FAIL: $1"; exit 1; }
pass() { echo "PASS: $1"; }
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
cd "$TMP"; mkdir -p sessions; touch agent.yaml
SID="claude-20261215-0900"
echo "$SID" > sessions/.active

state()  { "$AIB_BIN" sessions state "$SID"; }
reason() { jq -r '.reason // empty' "sessions/.live/${SID}.status"; }
pre()    { printf '%s' "$1" | AIB_LIVE_PID=$$ "$AIB_BIN" hook event "${2:-claude}" PreToolUse; }

pre '{"session_id":"x","hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"ls"}}'
[ "$(state)" = working ] || fail "Bash -> working"
[ "$(reason)" = tool_activity ] || fail "Bash reason"
pass "ordinary tool stays working"

pre '{"session_id":"x","permission_mode":"plan","hook_event_name":"PreToolUse","tool_name":"ExitPlanMode","tool_input":{"plan":"1. edit\n2. test"}}'
[ "$(state)" = blocked ] || fail "ExitPlanMode -> blocked"
[ "$(reason)" = plan_approval ] || fail "ExitPlanMode reason"
printf '%s' '{"tool_name":"ExitPlanMode"}' | AIB_LIVE_PID=$$ "$AIB_BIN" hook event claude PostToolUse
[ "$(state)" = working ] || fail "PostToolUse after approval -> working"
pass "plan approval waits, approval resumes"

pre '{"hook_event_name":"PreToolUse", "tool_name" : "AskUserQuestion", "tool_input":{"questions":[]}}'
[ "$(state)" = blocked ] || fail "AskUserQuestion -> blocked"
[ "$(reason)" = question ] || fail "AskUserQuestion reason"
AIB_LIVE_PID=$$ "$AIB_BIN" hook event claude Stop </dev/null
[ "$(state)" = done ] || fail "Stop clears the wait"
pass "question waits (spaced JSON), Stop clears it"

# The name only inside tool_input (escaped, e.g. writing this test) must not block.
pre '{"hook_event_name":"PreToolUse","tool_name":"Write","tool_input":{"content":"{\"tool_name\":\"ExitPlanMode\"}"}}'
[ "$(state)" = working ] || fail "escaped name inside tool_input must not block"
# A payload larger than what is read still maps by the leading tool_name.
big="$(head -c 200000 /dev/zero | tr '\0' 'a')"
pre "{\"tool_name\":\"Edit\",\"tool_input\":{\"new_string\":\"${big}\"}}"
[ "$(state)" = working ] || fail "large Edit payload -> working"
pre "{\"tool_name\":\"ExitPlanMode\",\"tool_input\":{\"plan\":\"${big}\"}}"
[ "$(state)" = blocked ] || fail "large plan -> blocked"
pass "escaped name ignored; large payloads read by their head"

# Malformed or empty payload: working, never an error.
pre 'not-json' || fail "malformed payload must exit 0"
[ "$(state)" = working ] || fail "malformed -> working"
AIB_LIVE_PID=$$ "$AIB_BIN" hook event claude PreToolUse </dev/null || fail "empty stdin must exit 0"
[ "$(state)" = working ] || fail "empty -> working"
pass "malformed/empty payload stays working"

# Other clients keep their own mapping (Codex has no such tools here).
pre '{"tool_name":"ExitPlanMode"}' gemini
[ "$(state)" = working ] || fail "non-claude client unaffected"
pass "non-claude client unaffected"

echo "ALL PASS"
