#!/usr/bin/env bash
# 1.13: a barrack's check command (agent.yaml `check:`).
#  - `aib init --dry-run --json` reports `detected.check_candidates` from the folder's
#    files alone (nothing is run): tests/run.sh, npm test, make test, pytest,
#    swift test, cargo test, go test ./...
#  - `aib init --check "<cmd>"` writes it; the template has `check: ""`, which sync
#    adds to an old barrack
#  - SessionStart says it ([AIB CHECK]) when it is set, Claude and Codex alike
# Design: docs/rfcs/v1.13-template-reach.md.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
AIB="$ROOT/bin/aib"
fail() { echo "FAIL: $1"; exit 1; }
pass() { echo "PASS: $1"; }
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
export HOME="$TMP/home" AIB_CODEX_HOOKS=0 AIB_NO_UPDATE_CHECK=1 AIB_CLAUDE_SETTINGS="$TMP/home/claude-settings.json" \
       AIB_REGISTER_FORCE=1 AIB_REGISTRY="$TMP/home/.aib/barracks.json" CODEX_HOME="$TMP/codex-home" \
       AIB_LIVE_PID=$$ AIB_LIVE_LSTART="test" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
unset AIB_WRAPPER_SESSION_ID AIB_WRAPPER_ROOT AIB_START_TASK
mkdir -p "$HOME"
cands() { "$AIB" init "$1" --dry-run --json 2>/dev/null | jq -c '[.detected.check_candidates[] | .command]'; }
expect() {  # <dir> <json array of commands>
    local got; got="$(cands "$1")"
    [ "$got" = "$2" ] || fail "candidates for $(basename "$1"): want $2, got $got"
}

# --- 1. detection from files ----------------------------------------------------------
mkdir -p "$TMP/none" "$TMP/sh/tests" "$TMP/shx/tests" "$TMP/npmdef" "$TMP/npm" "$TMP/make" "$TMP/py" "$TMP/pycfg" \
         "$TMP/swift" "$TMP/rust" "$TMP/go" "$TMP/many/tests" "$TMP/mk2"
expect "$TMP/none" '[]'
expect "$TMP/missing-folder" '[]'
printf '#!/bin/sh\n' > "$TMP/sh/tests/run.sh"                    # not executable
expect "$TMP/sh" '[]'
printf '#!/bin/sh\n' > "$TMP/shx/tests/run.sh"; chmod +x "$TMP/shx/tests/run.sh"
expect "$TMP/shx" '["tests/run.sh"]'
printf '{"scripts":{"test":"echo \\"Error: no test specified\\" && exit 1"}}\n' > "$TMP/npmdef/package.json"
expect "$TMP/npmdef" '[]'
printf '{"name":"x","scripts":{"test":"vitest run"}}\n' > "$TMP/npm/package.json"
expect "$TMP/npm" '["npm test"]'
printf 'build:\n\tcc x.c\n\ntest: build\n\t./x --test\n' > "$TMP/make/Makefile"
expect "$TMP/make" '["make test"]'
printf 'all:\n\techo testing: no target\n' > "$TMP/mk2/Makefile"
expect "$TMP/mk2" '[]'
printf '[project]\nname = "x"\n\n[tool.pytest.ini_options]\naddopts = "-q"\n' > "$TMP/py/pyproject.toml"
expect "$TMP/py" '["pytest"]'
printf '[metadata]\nname = x\n\n[tool:pytest]\ntestpaths = tests\n' > "$TMP/pycfg/setup.cfg"
expect "$TMP/pycfg" '["pytest"]'
printf '// swift-tools-version:5.9\n' > "$TMP/swift/Package.swift"
expect "$TMP/swift" '["swift test"]'
printf '[package]\nname = "x"\n' > "$TMP/rust/Cargo.toml"
expect "$TMP/rust" '["cargo test"]'
printf 'module x\n' > "$TMP/go/go.mod"
expect "$TMP/go" '["go test ./..."]'
printf '#!/bin/sh\n' > "$TMP/many/tests/run.sh"; chmod +x "$TMP/many/tests/run.sh"
printf '{"scripts":{"test":"jest"}}\n' > "$TMP/many/package.json"; printf 'module x\n' > "$TMP/many/go.mod"
expect "$TMP/many" '["tests/run.sh","npm test","go test ./..."]'
"$AIB" init "$TMP/npm" --dry-run --json 2>/dev/null | jq -e '.detected.check_candidates == [{command: "npm test", source: "package.json"}]' >/dev/null \
    || fail "candidate shape"
pass "detection: files only, in a fixed order, npm's default and a Makefile without test: are not candidates"

# --- 2. --check writes agent.yaml; the template has an empty key ------------------------
"$AIB" init "$TMP/a" </dev/null >/dev/null 2>&1 || fail "init a"
grep -q '^check: ""' "$TMP/a/agent.yaml" || fail "template agent.yaml has no empty check key: $(grep -n check "$TMP/a/agent.yaml")"
"$AIB" init "$TMP/b" --check 'make test -k "fast suite"' --dry-run --json > "$TMP/b.json" 2>/dev/null || fail "preview --check"
jq -e '.agent.check == "make test -k \"fast suite\""' "$TMP/b.json" >/dev/null || fail "preview agent.check: $(jq -c .agent "$TMP/b.json")"
[ -e "$TMP/b" ] && fail "preview created the folder"
"$AIB" init "$TMP/b" --check 'make test -k "fast suite"' </dev/null >/dev/null 2>&1 || fail "init --check"
grep -q '^check: "make test -k \\"fast suite\\""  # ' "$TMP/b/agent.yaml" || fail "agent.yaml check: $(grep '^check' "$TMP/b/agent.yaml")"
[ "$(grep -c '^check:' "$TMP/b/agent.yaml")" = 1 ] || fail "more than one check key"
"$AIB" init "$TMP/b" --check "" </dev/null >/dev/null 2>&1 && fail "an empty --check was accepted"
"$AIB" init "$TMP/b" --check </dev/null >/dev/null 2>&1 && fail "--check without a value was accepted"
pass "--check: written quoted with its comment, once; the template key is empty"

# --- 3. an old barrack gets the key from sync ------------------------------------------
"$AIB" init "$TMP/old" </dev/null >/dev/null 2>&1 || fail "init old"
grep -v '^check:' "$TMP/old/agent.yaml" > "$TMP/y" && cat "$TMP/y" > "$TMP/old/agent.yaml"
"$AIB" sync "$TMP/old" >/dev/null 2>&1 || fail "sync"
grep -q '^check: ""' "$TMP/old/agent.yaml" || fail "sync did not add the check key"
pass "sync adds check: \"\" to an old barrack"

# --- 4. SessionStart says it when it is set ---------------------------------------------
cd "$TMP/a" || fail cd
"$AIB" hook start claude > "$TMP/start-a.out" 2>/dev/null || fail "hook start a"
grep -q 'AIB CHECK' "$TMP/start-a.out" && fail "[AIB CHECK] with an empty check"
"$AIB" hook end claude >/dev/null 2>&1
cd "$TMP/b" || fail cd
"$AIB" hook start claude > "$TMP/start-b.out" 2>/dev/null || fail "hook start b"
grep -q '^\[AIB CHECK\] .*make test -k "fast suite"' "$TMP/start-b.out" || fail "no [AIB CHECK] line: $(grep -n AIB "$TMP/start-b.out")"
grep -q '미실시' "$TMP/start-b.out" || fail "[AIB CHECK] does not say what to write when it cannot run"
"$AIB" hook end claude >/dev/null 2>&1
jq -n '{hook_event_name:"SessionStart",session_id:"chk-1"}' | "$AIB" hook native codex > "$TMP/codex.out" || fail "Codex SessionStart"
[ "$(jq -s length "$TMP/codex.out")" = 1 ] || fail "Codex SessionStart printed more than one JSON value"
jq -r '.hookSpecificOutput.additionalContext' "$TMP/codex.out" | grep -q '^\[AIB CHECK\] .*make test' || fail "Codex context has no [AIB CHECK]"
jq -n '{hook_event_name:"SessionEnd",session_id:"chk-1"}' | "$AIB" hook native codex >/dev/null 2>&1
"$AIB" init "$TMP/b" --dry-run --json 2>/dev/null | jq -e '.prompt_preview.policy_line | test("\\[AIB CHECK\\]")' >/dev/null \
    || fail "preview policy_line has no [AIB CHECK]"
pass "SessionStart: [AIB CHECK] names the command (Claude, Codex, preview); none when empty"
