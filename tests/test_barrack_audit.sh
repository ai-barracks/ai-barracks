#!/usr/bin/env bash
# 1.13: `aib barracks audit [path] [--json|--request]` reports, per template feature,
# whether a barrack really uses it — the gaps `aib sync` cannot fill (an empty
# Purpose, the template's Done Criteria, the old GROWTH policy, rules with no
# condition, empty Aliases, no check command, no repository) beside what sync would
# still change. It reads only: no file changes, no agent, no network.
# Design: docs/rfcs/v1.13-template-reach.md.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
AIB="$ROOT/bin/aib"
fail() { echo "FAIL: $1"; exit 1; }
pass() { echo "PASS: $1"; }
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
export HOME="$TMP/home" AIB_CODEX_HOOKS=0 AIB_NO_UPDATE_CHECK=1 AIB_CLAUDE_SETTINGS="$TMP/home/claude-settings.json" \
       AIB_REGISTER_FORCE=1 AIB_REGISTRY="$TMP/home/.aib/barracks.json" CODEX_HOME="$TMP/codex-home" \
       GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
unset GIT_DIR GIT_WORK_TREE AIB_RULES_MAX_BYTES
mkdir -p "$HOME"
have_git=true; command -v git >/dev/null 2>&1 || have_git=false
hashes() { (cd "$1" && find . -path ./.git -prune -o -type f -print | LC_ALL=C sort | xargs cksum); }
state() { jq -r --arg id "$2" '.items[] | select(.id == $id) | .state' "$1"; }
ITEMS='["template","purpose","done_criteria","check_command","growth_policy","skills","rules_condition","rules_size","aliases","git","done_check"]'

# --- 1. a barrack made with every option: nothing to do --------------------------------
mkdir -p "$TMP/full/tests" && printf '#!/bin/sh\nexit 0\n' > "$TMP/full/tests/run.sh" && chmod +x "$TMP/full/tests/run.sh"
"$AIB" init "$TMP/full" --purpose "데이터 파이프라인 운영" --done "쿼리 결과를 실제로 확인했다" --check "tests/run.sh" </dev/null >/dev/null 2>&1 || fail "init full"
hashes "$TMP/full" > "$TMP/full.before"
"$AIB" barracks audit "$TMP/full" --json > "$TMP/full.json" 2>"$TMP/err" || fail "audit --json: $(cat "$TMP/err")"
hashes "$TMP/full" | diff - "$TMP/full.before" >/dev/null || fail "audit changed files in the barrack"
jq -e --argjson ids "$ITEMS" '.schema == 1 and ([.items[].id] == $ids)' "$TMP/full.json" >/dev/null || fail "item ids: $(jq -c '[.items[].id]' "$TMP/full.json")"
jq -e '.items | all(has("id") and has("title") and has("state") and has("since") and has("new") and has("why") and has("detail") and (.fix | has("kind") and has("field") and has("command") and has("agent")))' \
    "$TMP/full.json" >/dev/null || fail "item shape: $(jq -c '.items[0]' "$TMP/full.json")"
for id in template purpose done_criteria check_command growth_policy skills rules_condition rules_size aliases; do
    [ "$(state "$TMP/full.json" $id)" = ok ] || fail "full barrack: $id is $(state "$TMP/full.json" $id): $(jq -c --arg id $id '.items[] | select(.id == $id)' "$TMP/full.json")"
done
if $have_git; then [ "$(state "$TMP/full.json" git)" = ok ] || fail "git: $(state "$TMP/full.json" git)"; fi
[ "$(state "$TMP/full.json" done_check)" = info ] || fail "done_check is not info"
jq -e '.request == null and .summary.todo == 0 and .summary.total == (.summary.ok + .summary.todo)
       and .aib_version.barrack == .aib_version.current' "$TMP/full.json" >/dev/null || fail "summary: $(jq -c '{summary, request, aib_version}' "$TMP/full.json")"
out=$("$AIB" barracks audit "$TMP/full" 2>&1) || fail "text audit"
grep -q '템플릿 활용' <<<"$out" || fail "text has no summary line: $out"
out=$("$AIB" barracks audit "$TMP/full" --request 2>/dev/null) || fail "--request with nothing to ask"
[ -z "$out" ] || fail "--request printed a request with nothing to ask: $out"
pass "full barrack: all ok, files unchanged, no request"

# --- 2. a plain new barrack: the person's fields are empty -------------------------------
mkdir -p "$TMP/plain" && printf '{"scripts":{"test":"jest"}}\n' > "$TMP/plain/package.json"
"$AIB" init "$TMP/plain" --no-git </dev/null >/dev/null 2>&1 || fail "init plain"
"$AIB" barracks audit "$TMP/plain" --json > "$TMP/plain.json" 2>/dev/null || fail "audit plain"
[ "$(state "$TMP/plain.json" purpose)" = empty ] || fail "purpose: $(state "$TMP/plain.json" purpose)"
# (the same reading as the init preview and barracks add: the placeholder is no Purpose)
"$AIB" init "$TMP/p2" --dry-run --json 2>/dev/null | jq -e '.soul.purpose == null' >/dev/null || fail "init preview reads the placeholder as a Purpose"
[ "$(state "$TMP/plain.json" done_criteria)" = empty ] || fail "the template's Done Criteria count as written"
[ "$(state "$TMP/plain.json" check_command)" = empty ] || fail "check_command: $(state "$TMP/plain.json" check_command)"
[ "$(state "$TMP/plain.json" template)" = ok ] || fail "a new barrack needs sync: $(jq -c '.items[0].detail' "$TMP/plain.json")"
if $have_git; then [ "$(state "$TMP/plain.json" git)" = off ] || fail "git: $(state "$TMP/plain.json" git)"; fi
jq -e '.items[] | select(.id == "check_command") | .detail.candidates == [{command: "npm test", source: "package.json"}]
       and .fix == {kind: "input", field: "agent.check", command: null, agent: true}' "$TMP/plain.json" >/dev/null \
    || fail "check_command: $(jq -c '.items[] | select(.id == "check_command")' "$TMP/plain.json")"
jq -e '(.items[] | select(.id == "purpose") | .fix == {kind: "input", field: "soul.purpose", command: null, agent: true})
       and (.items[] | select(.id == "git") | .fix.kind == "command" and (.fix.command | test("git")))' "$TMP/plain.json" >/dev/null \
    || fail "fix: $(jq -c '[.items[] | {id, fix}]' "$TMP/plain.json")"
req=$(jq -r .request "$TMP/plain.json")
"$AIB" barracks audit "$TMP/plain" --request > "$TMP/req.txt" 2>/dev/null || fail "--request"
[ "$(cat "$TMP/req.txt")" = "$req" ] || fail "--request differs from .request"
grep -q 'Purpose' <<<"$req" && grep -q 'Done Criteria' <<<"$req" && grep -q 'npm test' <<<"$req" || fail "request misses an item: $req"
grep -q '고른 안만' <<<"$req" || fail "request does not hold the agent to proposals: $req"
grep -qi 'git init' <<<"$req" && fail "request asks the agent for git, which is a command: $req"
jq -e '.summary.todo >= 3' "$TMP/plain.json" >/dev/null || fail "todo: $(jq -c .summary "$TMP/plain.json")"
pass "plain barrack: purpose/done/check empty with candidates, request has only the agent's items"

# --- 3. a 1.8 barrack: sync gaps, old policy, rules and aliases -----------------------
"$AIB" init "$TMP/old" --no-git --purpose "운영" --done "확인했다" </dev/null >/dev/null 2>&1 || fail "init old"
(
    AIB_SOURCE_ONLY=1 source "$AIB"; set +e
    python3 - "$TMP/old/agent.yaml" "$TMP/old/GROWTH.md" "$TMP/old/CLAUDE.md" "$_AIB_GROWTH_OLD_CORRECTION_ROW" "$_AIB_GROWTH_OLD_REPEAT_ROW" <<'PY'
import re, sys
yaml, growth, claude, old1, old2 = sys.argv[1:6]
t = open(yaml).read()
t = re.sub(r"^(approval|check):.*\n", "", t, flags=re.M)
t = re.sub(r"^aib_version:.*$", "aib_version: 1.8.0", t, flags=re.M)
open(yaml, "w").write(t)
lines = open(growth).read().split("\n")
lines = [old1 if l.startswith("| 사용자의 교정") else old2 if l.startswith("| 같은 취지의 독립된 교정") else l for l in lines]
open(growth, "w").write("\n".join(lines))
c = open(claude).read()
open(claude, "w").write(c.replace("## 새 작업을 받을 때", "## 옛 문구"))
PY
) || fail "1.8 fixture"
cat >> "$TMP/old/RULES.md" <<'EOF'
- [2026-01-02] 커밋 메시지는 짧게 쓴다
- [2026-01-03] 릴리즈할 때 태그를 다시 확인한다
- [2026-01-04] Always write the test first
EOF
mkdir -p "$TMP/old/wiki/topics"
for t in release hooks council; do printf '# %s\n' "$t" > "$TMP/old/wiki/topics/$t.md"; done
hashes "$TMP/old" > "$TMP/old.before"
"$AIB" barracks audit "$TMP/old" --json > "$TMP/old.json" 2>/dev/null || fail "audit old"
hashes "$TMP/old" | diff - "$TMP/old.before" >/dev/null || fail "audit changed the old barrack"
jq -e '.aib_version.barrack == "1.8.0"' "$TMP/old.json" >/dev/null || fail "stamp: $(jq -c .aib_version "$TMP/old.json")"
jq -e '.items[] | select(.id == "template") | .state == "legacy" and .fix.kind == "sync"
       and ([.detail.files[].path] | index("CLAUDE.md") != null and index("agent.yaml") != null)' "$TMP/old.json" >/dev/null \
    || fail "template: $(jq -c '.items[] | select(.id == "template")' "$TMP/old.json")"
[ "$(state "$TMP/old.json" check_command)" = missing ] || fail "check_command: $(state "$TMP/old.json" check_command)"
jq -e '.items[] | select(.id == "growth_policy") | .state == "legacy" and .fix.kind == "choice" and .fix.command == "aib sync --growth-policy"' \
    "$TMP/old.json" >/dev/null || fail "growth: $(jq -c '.items[] | select(.id == "growth_policy")' "$TMP/old.json")"
jq -e '.items[] | select(.id == "rules_condition") | .state == "legacy" and .fix.kind == "agent" and .detail.count == 2 and (.detail.lines | length) == 2' \
    "$TMP/old.json" >/dev/null || fail "rules_condition: $(jq -c '.items[] | select(.id == "rules_condition")' "$TMP/old.json")"
jq -e '.items[] | select(.id == "aliases") | .state == "empty" and .detail.topics == 3' "$TMP/old.json" >/dev/null \
    || fail "aliases: $(jq -c '.items[] | select(.id == "aliases")' "$TMP/old.json")"
# new = the feature came after the barrack's last sync (aib_version 1.8.0)
jq -e '[.items[] | select(.new) | .id] as $n | ($n | index("check_command")) != null and ($n | index("rules_condition")) != null
       and ($n | index("growth_policy")) != null and ($n | index("aliases")) == null and ($n | index("rules_size")) == null' \
    "$TMP/old.json" >/dev/null || fail "new: $(jq -c '[.items[] | {id, since, new}]' "$TMP/old.json")"
req=$(jq -r .request "$TMP/old.json")
grep -q 'RULES.md:' <<<"$req" && grep -q 'Aliases' <<<"$req" || fail "request misses rules or aliases: $req"
grep -q 'growth' <<<"$req" && fail "request includes the growth choice: $req"
out=$("$AIB" barracks audit "$TMP/old" 2>&1)
grep -q 'aib sync --growth-policy' <<<"$out" && grep -q '1.13' <<<"$out" || fail "text audit: $out"
pass "1.8 barrack: sync gaps listed, missing check key, legacy growth, 2 rules with no condition, empty aliases, new since 1.8.0"

# --- 4. only the version stamp differs: nothing to sync -------------------------------
sed 's/^aib_version:.*/aib_version: 1.12.1/' "$TMP/full/agent.yaml" > "$TMP/y" && cat "$TMP/y" > "$TMP/full/agent.yaml"
"$AIB" barracks audit "$TMP/full" --json > "$TMP/stamp.json" 2>/dev/null || fail "audit stamp"
[ "$(state "$TMP/stamp.json" template)" = ok ] || fail "a stamp-only difference asks for sync: $(jq -c '.items[0].detail' "$TMP/stamp.json")"
jq -e '[.items[] | select(.new) | .id] == ["check_command","git"]' "$TMP/stamp.json" >/dev/null || fail "new after 1.12.1: $(jq -c '[.items[] | select(.new) | .id]' "$TMP/stamp.json")"
pass "stamp only: template ok; only 1.13 features are new"

# --- 5. RULES over the ceiling -----------------------------------------------------------
AIB_RULES_MAX_BYTES=100 "$AIB" barracks audit "$TMP/old" --json > "$TMP/over.json" 2>/dev/null || fail "audit over"
jq -e '.items[] | select(.id == "rules_size") | .state == "over" and .detail.max == 100 and .detail.bytes > 100 and .fix.kind == "agent"' \
    "$TMP/over.json" >/dev/null || fail "rules_size: $(jq -c '.items[] | select(.id == "rules_size")' "$TMP/over.json")"
grep -q 'RULES.archive.md' <<<"$(jq -r .request "$TMP/over.json")" || fail "request does not name RULES.archive.md"
pass "RULES over the ceiling: over, the agent proposes what to retire"

# --- 6. Done·Check in recent ended sessions ----------------------------------------------
mk() {  # <id> <status> <task> <done> <check>
    cat > "$TMP/plain/sessions/$1.md" <<EOF
# Session: $1

- **Client**: claude
- **Started**: 2026-12-01 10:00
- **Ended**: 2026-12-01 11:00
- **Status**: $2
- **Task**: $3
- **Done**: $4
- **Check**: $5

## Log
- [10:10] x → y
EOF
}
mk claude-20261201-100000-aaaa0001 completed "작업 1" "테스트 통과" "tests/run.sh → 통과 (12/12)"
mk codex-20261202-100000-aaaa0002 completed "작업 2" "화면 확인" "(pending)"
mk claude-20261203-100000-aaaa0003 completed "(pending)" "(pending)" "(pending)"
mk claude-20261204-100000-aaaa0004 active "작업 4" "x" "y → 통과"
"$AIB" barracks audit "$TMP/plain" --json > "$TMP/dc.json" 2>/dev/null || fail "audit sessions"
jq -e '.items[] | select(.id == "done_check") | .state == "info" and .detail == {sessions: 2, done: 2, check: 1, ran: 0}' "$TMP/dc.json" >/dev/null \
    || fail "done_check: $(jq -c '.items[] | select(.id == "done_check")' "$TMP/dc.json")"
pass "done_check: ended sessions with a Task, how many wrote Done and a Check result"

# --- 7. errors -------------------------------------------------------------------------------
mkdir -p "$TMP/nobarrack"
"$AIB" barracks audit "$TMP/nobarrack" --json >/dev/null 2>&1 && fail "a folder without agent.yaml was audited"
"$AIB" barracks audit "$TMP/plain" --json --request >/dev/null 2>&1 && fail "--json with --request accepted"
(cd "$TMP/plain" && "$AIB" barracks audit --json) | jq -e --arg p "$(cd "$TMP/plain" && pwd)" '.target == $p' >/dev/null || fail "default path is not ."
pass "errors: not a barrack, --json with --request; default path"
