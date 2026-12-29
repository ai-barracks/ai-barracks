#!/usr/bin/env bash
# The manual trigger eval, run whole with stub clients: its exit code tells a skill that
# did not fire (1) from a call that failed (3), a changed global config (2) and wrong
# options (4), and no client is called when the options are wrong. In 2026-12 a run whose
# 30 calls all hit the usage limit (429) read like a model that missed the threshold.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
EVAL="$ROOT/tests/manual/skill_trigger_eval.sh"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
export HOME="$TMP/home"          # no ~/.aib/barracks.json, no client settings
export CODEX_HOME="$TMP/codex-home" CLAUDE_CONFIG_DIR="$TMP/claude-home" CALLS="$TMP/calls"
mkdir -p "$HOME" "$TMP/bin"
bad=0
fail() { echo "FAIL: $1"; bad=$((bad + 1)); }

# STUB_CLAUDE / STUB_CODEX: skill (learning-mode runs) | none (an answer, no skill) | error
# (the call fails) | late (as skill, but the client ends with an error after its last event) | config (as skill, and a global config file changes meanwhile).
cat > "$TMP/bin/claude" <<'STUB'
#!/bin/bash
[ "${1:-}" != --version ] || { echo "9.9.1 (Claude Code)"; exit 0; }
echo claude >> "$CALLS"
echo '{"type":"system","subtype":"init","session_id":"stub","model":"stub-model"}'
case "$STUB_CLAUDE" in
    error) echo '{"type":"result","is_error":true,"result":"usage limit (429)"}'; exit 1 ;;
    late) echo '{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Skill","input":{"skill":"learning-mode"}}]}}'
          echo '{"type":"result","subtype":"success","result":"ok"}'; exit 7 ;;
    config) mkdir -p "$HOME/.claude"; echo '{"changed":true}' > "$HOME/.claude/settings.json" ;;
esac
[ "$STUB_CLAUDE" = none ] || echo '{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Skill","input":{"skill":"learning-mode"}}]}}'
echo '{"type":"result","subtype":"success","result":"ok"}'
STUB
cat > "$TMP/bin/codex" <<'STUB'
#!/bin/bash
[ "${1:-}" != --version ] || { echo "codex-cli 9.9.2"; exit 0; }
echo codex >> "$CALLS"
echo '{"type":"thread.started","thread_id":"stub"}'
[ "$STUB_CODEX" != error ] || { echo '{"type":"turn.failed","error":{"message":"429"}}'; exit 1; }
[ "$STUB_CODEX" = none ] || echo '{"type":"item.completed","item":{"type":"command_execution","command":"cat skills/learning-mode/SKILL.md"}}'
echo '{"type":"turn.completed"}'
[ "$STUB_CODEX" != late ] || exit 7
STUB
printf '#!/bin/sh\necho "no init today" >&2\nexit 1\n' > "$TMP/bin/aib-broken"
chmod +x "$TMP/bin"/*
export PATH="$TMP/bin:$PATH" STUB_CLAUDE=skill STUB_CODEX=skill

# expect <what> <exit code> <calls> <eval arguments>...
n=0
expect() {
    local what="$1" want="$2" calls="$3" rc=0 got; shift 3
    n=$((n + 1)); : > "$CALLS"; rm -rf "$HOME/.claude"
    perl -e 'alarm shift; exec @ARGV' 120 /bin/bash "$EVAL" --out "$TMP/out-$n" "$@" > "$TMP/$n.out" 2> "$TMP/$n.err" || rc=$?
    got="$(wc -l < "$CALLS" | tr -d ' ')"
    if [ "$rc" = "$want" ] && [ "$got" = "$calls" ]; then echo "PASS: $what → exit $rc, $got call(s)"
    else fail "$what: exit $rc with $got call(s), want $want with $calls — $(tail -2 "$TMP/$n.out" "$TMP/$n.err" 2>/dev/null | tr '\n' ' ')"; fi
}
says() { grep -qF -- "$2" "$TMP/$n.out" || fail "$1: the summary should say '$2': $(cat "$TMP/$n.out")"; }

expect "threshold met" 0 1 --clients claude --only L1
says "threshold met" "learn+ 1/1"
grep -q '^aib: .*bin/aib (aib v' "$TMP/out-$n/conditions.txt" 2>/dev/null && grep -q '^claude: 9.9.1' "$TMP/out-$n/conditions.txt" \
    && grep -q '^claude model: stub-model$' "$TMP/out-$n/conditions.txt" \
    && [ "$(grep -cE '^(started|ended): [0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}' "$TMP/out-$n/conditions.txt")" = 2 ] \
    || fail "conditions.txt: $(cat "$TMP/out-$n/conditions.txt" 2>&1)"
STUB_CLAUDE=none expect "the skill does not fire" 1 1 --clients claude --only L1
STUB_CLAUDE=error expect "a failed call on a request that should not fire" 3 1 --clients claude --only N1
says "failed learn-" "no verdict: 1 of 1 calls failed"
STUB_CLAUDE=error expect "a failed call on a request that should fire" 3 1 --clients claude --only L1
STUB_CLAUDE=none STUB_CODEX=error expect "Codex fails to run, Claude misses the threshold" 1 2 --clients claude,codex --only L1
STUB_CODEX=error expect "Claude meets the threshold, Codex fails to run" 3 2 --clients claude,codex --only L1
says "both clients" "claude: learn+ 1/1"
expect "--only matches nothing" 3 0 --clients claude --only NOPE
STUB_CLAUDE=config expect "a global config file changes" 2 1 --clients claude --only L1,L2
expect "unknown option" 4 0 --bogus
expect "an option without its value" 4 0 --clients claude --only
expect "unknown client" 4 0 --clients claude,gemini --only L1
expect "aib init fails" 4 0 --aib "$TMP/bin/aib-broken" --clients claude --only L1
expect "no client in --clients" 4 0 --clients ' ' --only L1
expect "only commas in --clients" 4 0 --clients ' , ' --only L1
STUB_CLAUDE=late STUB_CODEX=late expect "a client that ends with an error after its answer" 3 2 --clients claude,codex --only L1
says "error after the answer" "codex: learn+ 0/0 | no verdict: 1 of 1 calls failed"
grep -qE $'^claude\tL1\tlearn\\+\tx' "$TMP/out-$n/results.tsv" || fail "the call counts: $(cat "$TMP/out-$n/results.tsv")"
# A relative --out: the clients run in another folder.
mkdir -p "$TMP/cwd"; n=$((n + 1)); : > "$CALLS"; rc=0
( cd "$TMP/cwd" && /bin/bash "$EVAL" --out results --clients claude --only L1 ) > "$TMP/$n.out" 2> "$TMP/$n.err" || rc=$?
[ "$rc" = 0 ] && [ "$(wc -l < "$CALLS" | tr -d ' ')" = 1 ] && [ -s "$TMP/cwd/results/records/claude-L1.jsonl" ] && [ -s "$TMP/cwd/results/results.tsv" ] \
    && echo "PASS: a relative --out → exit 0, 1 call" || fail "a relative --out: exit $rc, $(tail -2 "$TMP/$n.err" | tr '\n' ' ')"
[ "$bad" = 0 ] || { echo "$bad failed"; exit 1; }
echo "ALL PASS"
