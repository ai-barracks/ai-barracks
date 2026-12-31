#!/usr/bin/env bash
# 62 made-up council calls (Claude 12/5/34, Codex 16/7/45) got into a real ~/.aib/usage: only
# tests/run.sh turned the records off, so a test file run alone, or its stub section sourced for
# a trial of council.sh (what happened on 2026-12-30), wrote into the HOME of whoever ran it.
# Every test file now isolates its own records, and tests/run.sh fails one that does not.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL: $1"; exit 1; }
pass() { echo "PASS: $1"; }
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
unset AIB_USAGE AIB_USAGE_DIR AIB_DEFAULTS

# --- tests/run.sh finds a file that leaves records in its HOME, also when the caller had them off ---
mkdir -p "$TMP/tree/tests"; cp "$ROOT/tests/run.sh" "$TMP/tree/tests/run.sh"
echo '{"type":"result","usage":{"input_tokens":12,"output_tokens":34}}' > "$TMP/raw.json"
call="/bin/bash '$ROOT/scripts/usage-call.sh' claude council '' '$TMP/raw.json'"
printf 'export AIB_USAGE=off\n%s\n' "$call" > "$TMP/tree/tests/test_a_isolated.sh"
AIB_USAGE=off /bin/bash "$TMP/tree/tests/run.sh" > "$TMP/out" 2>&1 || fail "run.sh refused an isolated test: $(cat "$TMP/out")"
printf '%s\n' "$call" > "$TMP/tree/tests/test_b_leaks.sh"
if AIB_USAGE=off /bin/bash "$TMP/tree/tests/run.sh" > "$TMP/out" 2>&1; then fail "run.sh passed a test that wrote usage records into its HOME"; fi
grep -q 'FAIL: test_b_leaks.sh' "$TMP/out" || fail "run.sh does not name the file: $(cat "$TMP/out")"
pass "run.sh fails a test file that writes usage records into its HOME"

# --- the incident: the stub section of a council test, sourced to try council.sh --------------------
mkdir -p "$TMP/tried/home" "$TMP/tried/tests"
sed -n '/^ROOT=/,/^export COUNCIL_STUB_CALLS=/p' "$ROOT/tests/test_council_defaults.sh" > "$TMP/tried/tests/head.sh"
ran="$(HOME="$TMP/tried/home" /bin/bash -c 'source "$1" >/dev/null && eval "$2" && echo ran' _ "$TMP/tried/tests/head.sh" "$call" 2>&1)"
[ "$ran" = ran ] || fail "the stub section of test_council_defaults.sh cannot be sourced: $ran"
[ ! -e "$TMP/tried/home/.aib/usage" ] || fail "test_council_defaults.sh: its stub section leaves the usage records on"
pass "the stub section of the council test turns the records off"
echo "ALL PASS"
