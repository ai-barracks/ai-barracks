#!/usr/bin/env bash
# 1.9.0: making and adding barracks the same way from the CLI and CommandCenter.
#  - aib defaults: personal defaults, used only for NEW barracks
#  - aib init --purpose/--done/--approval/--claude-memory, and --dry-run --json
#    (the real steps on a scratch copy: the preview is what init then does)
#  - aib barracks add: registers an existing barrack, changes no project file
#  - aib sync --dry-run --json (+ GROWTH.md policy), aib sync --growth-policy
#  - aib doctor --json and the context budget see Claude auto memory
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL: $1"; exit 1; }
pass() { echo "PASS: $1"; }
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
export HOME="$TMP/home" AIB_CODEX_HOOKS=0 AIB_NO_UPDATE_CHECK=1 AIB_CLAUDE_SETTINGS="$TMP/home/claude-settings.json" \
       AIB_REGISTER_FORCE=1 AIB_REGISTRY="$TMP/home/.aib/barracks.json" CODEX_HOME="$TMP/codex-home"
unset CLAUDE_CODE_DISABLE_AUTO_MEMORY CLAUDE_CONFIG_DIR AIB_DEFAULTS
mkdir -p "$HOME"
AIB="$ROOT/bin/aib"
hashes() { (cd "$1" && find . \( -type f -o -type l \) -not -path './sessions/*' | LC_ALL=C sort | while IFS= read -r f; do
    if [ -L "$f" ]; then printf '%s -> %s\n' "$f" "$(readlink "$f")"; else printf '%s %s\n' "$f" "$(cksum < "$f")"; fi; done); }

# --- 1. aib defaults ---------------------------------------------------------------
"$AIB" defaults get --json | jq -e '.schema == 1 and .approval == "risky" and .claude_memory == "keep" and .recall == "off" and .saved == false' >/dev/null \
    || fail "built-in defaults: $("$AIB" defaults get --json)"
"$AIB" init "$TMP/plain" </dev/null >/dev/null 2>&1 || fail "plain init"
[ -f "$HOME/.aib/defaults.json" ] && fail "init without a terminal asked for and saved defaults"
"$AIB" defaults set approval sometimes >/dev/null 2>&1 && fail "invalid value accepted"
"$AIB" defaults set color blue >/dev/null 2>&1 && fail "unknown key accepted"
"$AIB" defaults set approval all >/dev/null 2>&1 || fail "defaults set"
[ "$("$AIB" defaults get approval)" = all ] || fail "defaults get approval"
pass "defaults: built-ins, validation, set/get; no prompt without a terminal"

# --- 2. init --dry-run --json writes nothing and is what init does ------------------
args=(--purpose "사내 데이터 파이프라인 운영과 장애 대응" --done "재현 테스트로 확인" --done "롤백 방법을 적었다" --claude-memory off)
"$AIB" init "$TMP/new" "${args[@]}" --dry-run --json > "$TMP/preview.json" 2>/dev/null || fail "init --dry-run --json"
[ -e "$TMP/new" ] && fail "dry-run created the folder"
[ "$(jq -s length "$TMP/preview.json")" = 1 ] || fail "preview is not one JSON value"
jq -e '.kind == "init" and .barrack_exists == false and .summary.update == 0 and .summary.create > 10
       and .soul.purpose == "사내 데이터 파이프라인 운영과 장애 대응" and .soul.done_criteria == ["재현 테스트로 확인", "롤백 방법을 적었다"]
       and .agent.approval == "all" and .agent.description == "사내 데이터 파이프라인 운영과 장애 대응"
       and .claude_settings == {permissions: {defaultMode: "plan"}, autoMemoryEnabled: false}
       and (.prompt_preview.policy_line | startswith("[AIB POLICY] 실행 전 승인: 모든 실행 요청"))
       and (.prompt_preview.protocol | contains("## 새 작업을 받을 때"))' "$TMP/preview.json" >/dev/null \
    || fail "preview content: $(jq -c 'del(.files, .prompt_preview)' "$TMP/preview.json")"
"$AIB" init "$TMP/new" "${args[@]}" </dev/null >/dev/null 2>&1 || fail "init with options"
diff <(jq -r '.files[].path' "$TMP/preview.json" | LC_ALL=C sort) \
     <(cd "$TMP/new" && find . \( -type f -o -type l \) -not -path './sessions/*' -not -path './.git/*' | sed 's|^\./||' | LC_ALL=C sort) >/dev/null \
    || fail "preview file list differs from what init made"
pass "init --dry-run --json: nothing written; same files and values as the real init (approval from defaults)"

# --- 3. what the options wrote -------------------------------------------------------
B="$TMP/new"
[ "$(sed -n '/^## Purpose/{n;p;}' "$B/SOUL.md")" = "사내 데이터 파이프라인 운영과 장애 대응" ] || fail "SOUL Purpose"
[ "$(sed -n '/^## Done Criteria/,/AIB:SOUL:END/p' "$B/SOUL.md" | grep '^- ' | tr '\n' '|')" = "- 재현 테스트로 확인|- 롤백 방법을 적었다|" ] || fail "SOUL Done Criteria"
grep -qx 'description: "사내 데이터 파이프라인 운영과 장애 대응"' "$B/agent.yaml" || fail "agent.yaml description"
grep -q '^approval: all ' "$B/agent.yaml" || fail "agent.yaml approval"
[ "$(grep -c '^approval:' "$B/agent.yaml")" = 1 ] || fail "approval written twice"
jq -e '.permissions.defaultMode == "plan" and .autoMemoryEnabled == false' "$B/.claude/settings.json" >/dev/null || fail ".claude/settings.json"
"$AIB" init "$B" --dry-run --json | jq -e '.barrack_exists and .summary.create == 0 and .summary.update == 0' >/dev/null || fail "a second init would change files"
pass "init options: SOUL Purpose/Done Criteria, description, approval, Claude plan mode and auto memory off"

# --- 4. existing barracks keep their own settings ------------------------------------
mkdir -p "$TMP/own/.claude"
printf '{"model": "opus", "permissions": {"allow": ["Bash(ls)"]}}\n' > "$TMP/own/.claude/settings.json"
"$AIB" defaults set approval risky >/dev/null 2>&1
"$AIB" init "$TMP/own" --approval all --claude-memory off </dev/null >/dev/null 2>&1 || fail "init into a folder with settings"
jq -e '.model == "opus" and .permissions.allow == ["Bash(ls)"] and .permissions.defaultMode == "plan" and .autoMemoryEnabled == false' \
    "$TMP/own/.claude/settings.json" >/dev/null || fail "settings merge lost keys: $(cat "$TMP/own/.claude/settings.json")"
python3 - "$TMP/own/SOUL.md" <<'PY'
import sys, re
p = sys.argv[1]; t = open(p).read()
open(p, "w").write(re.sub(r"(## Purpose\n).*?\n", r"\1우리 팀이 직접 쓴 목적\n", t, count=1, flags=re.S))
PY
"$AIB" defaults set approval all >/dev/null 2>&1
cp "$TMP/own/agent.yaml" "$TMP/own.agent.before"
"$AIB" init "$TMP/own" --purpose "덮어쓰면 안 되는 목적" </dev/null >/dev/null 2>"$TMP/own.err" || fail "re-init"
grep -qx '우리 팀이 직접 쓴 목적' "$TMP/own/SOUL.md" || fail "init overwrote a Purpose the user wrote"
grep -q 'already written — kept' "$TMP/own.err" || fail "no note that the Purpose was kept"
"$AIB" init "$TMP/plain" </dev/null >/dev/null 2>&1 || fail "re-init plain"
grep -q '^approval: risky ' "$TMP/plain/agent.yaml" || fail "defaults (approval all) reached an existing barrack: $(grep '^approval' "$TMP/plain/agent.yaml")"
[ -e "$TMP/plain/.claude/settings.json" ] && jq -e '.permissions.defaultMode == "plan"' "$TMP/plain/.claude/settings.json" >/dev/null 2>&1 \
    && fail "defaults put an existing barrack in plan mode"
pass "existing folders: other settings keys kept; a user's Purpose kept; defaults do not reach existing barracks"

# A SOUL.md with CRLF line ends: the same headings, and the file keeps its line ends (1.18).
"$AIB" init "$TMP/crlf" </dev/null >/dev/null 2>&1 && perl -pi -e 's/\n/\r\n/' "$TMP/crlf/SOUL.md" || fail "init crlf"
"$AIB" init "$TMP/crlf" --purpose "CRLF 배럭" --done "하나" --done "둘" </dev/null >/dev/null 2>&1 || fail "init options with a CRLF SOUL.md"
[ "$(grep -c $'\r$' "$TMP/crlf/SOUL.md")" = "$(wc -l < "$TMP/crlf/SOUL.md" | tr -d ' ')" ] || fail "mixed line ends: $(grep -vn $'\r$' "$TMP/crlf/SOUL.md" | head -5)"
(AIB_SOURCE_ONLY=1 source "$AIB"; set +e; [ "$(_aib_soul_json "$TMP/crlf")" = '{"done_criteria":["하나","둘"],"purpose":"CRLF 배럭"}' ]) || fail "Purpose and Done Criteria of a CRLF SOUL.md: $(AIB_SOURCE_ONLY=1 source "$AIB"; _aib_soul_json "$TMP/crlf")"
pass "a SOUL.md with CRLF line ends is filled and read like one with LF"

# --- 5. aib barracks add: registry only ------------------------------------------------
"$AIB" init "$TMP/old" </dev/null >/dev/null 2>&1 || fail "init old"
(
    AIB_SOURCE_ONLY=1 source "$AIB"; set +e
    # A 1.8 barrack: no Purpose/Done Criteria, no approval key, the old GROWTH rows.
    python3 - "$TMP/old/SOUL.md" "$TMP/old/agent.yaml" "$TMP/old/GROWTH.md" "$_AIB_GROWTH_OLD_CORRECTION_ROW" "$_AIB_GROWTH_OLD_REPEAT_ROW" <<'PY'
import re, sys
soul, yaml, growth, old1, old2 = sys.argv[1:6]
t = open(soul).read()
t = re.sub(r"## Purpose\n.*?\n\n", "", t, count=1, flags=re.S)
t = re.sub(r"## Done Criteria\n.*?\n\n(?=<!-- AIB:SOUL:END -->)", "", t, count=1, flags=re.S)
open(soul, "w").write(t)
open(yaml, "w").write(re.sub(r"^approval:.*\n", "", open(yaml).read(), count=1, flags=re.M))
lines = open(growth).read().split("\n")
lines = [old1 if l.startswith("| 사용자의 교정") else old2 if l.startswith("| 같은 취지의 독립된 교정") else l for l in lines]
open(growth, "w").write("\n".join(lines))
PY
) || fail "1.8 fixture"
"$AIB" barracks remove "$TMP/old" >/dev/null 2>&1
hashes "$TMP/old" > "$TMP/old.before"
"$AIB" barracks add "$TMP/old" --json > "$TMP/add.json" 2>/dev/null || fail "barracks add"
hashes "$TMP/old" | diff - "$TMP/old.before" >/dev/null || fail "barracks add changed project files"
jq -e '.registered and .files_changed == 0 and .purpose.value == null and .approval == {value: "risky", source: "default"} and .growth_policy == "legacy"' \
    "$TMP/add.json" >/dev/null || fail "add JSON: $(cat "$TMP/add.json")"
jq -e --arg p "$TMP/old" 'any(.[]; .path == $p)' "$AIB_REGISTRY" >/dev/null || fail "not in the registry"
"$AIB" barracks add "$TMP/home" >/dev/null 2>&1 && fail "a folder without agent.yaml was added"
pass "barracks add: registered, project files unchanged, purpose/approval and their sources reported"

# --- 6. sync --dry-run --json and --growth-policy --------------------------------------
"$AIB" sync "$TMP/old" --dry-run --json > "$TMP/sync.json" 2>/dev/null || fail "sync --dry-run --json"
hashes "$TMP/old" | diff - "$TMP/old.before" >/dev/null || fail "sync preview changed files"
jq -e '.kind == "sync" and .growth_policy == {current: "legacy", after: "legacy", update_available: true}
       and any(.files[]; .path == "SOUL.md" and .action == "update") and any(.files[]; .path == "GROWTH.md" and .action == "keep")' \
    "$TMP/sync.json" >/dev/null || fail "sync preview: $(jq -c '{growth_policy, files: [.files[] | select(.action != "keep")]}' "$TMP/sync.json")"
"$AIB" sync "$TMP/old" --dry-run --json --growth-policy | jq -e '.growth_policy.after == "corrections" and any(.files[]; .path == "GROWTH.md" and .action == "update")' >/dev/null \
    || fail "growth-policy preview"
"$AIB" sync "$TMP/old" </dev/null >/dev/null 2>&1 || fail "sync"
grep -qF '`RULES.md` Must Always/Never | "파일 수정 전' "$TMP/old/GROWTH.md" || fail "plain sync changed GROWTH.md's policy"
"$AIB" sync "$TMP/old" --growth-policy </dev/null >/dev/null 2>&1 || fail "sync --growth-policy"
(AIB_SOURCE_ONLY=1 source "$AIB"; set +e; [ "$(_aib_growth_policy "$TMP/old")" = corrections ]) || fail "--growth-policy did not switch the rows"
grep -c '^| ' "$TMP/old/GROWTH.md" | grep -qx "$(grep -c '^| ' "$ROOT/templates/GROWTH.md")" || fail "GROWTH.md table rows changed in number"
"$AIB" sync "$TMP/old" --json >/dev/null 2>&1 && fail "--json without --dry-run accepted"
pass "sync: JSON preview writes nothing; GROWTH.md policy changes only with --growth-policy"

# --- 7. Claude auto memory: doctor --json and the context budget ----------------------
cd "$TMP/old" || fail cd
enc=$(pwd | sed 's/[^A-Za-z0-9]/-/g')
mkdir -p "$HOME/.claude/projects/$enc/memory"
seq 1 300 | sed 's/^/- remembered /' > "$HOME/.claude/projects/$enc/memory/MEMORY.md"
want=$(head -n 200 "$HOME/.claude/projects/$enc/memory/MEMORY.md" | wc -c | tr -d ' ')
"$AIB" doctor --json > "$TMP/doc.json" || fail "doctor --json"
jq -e --argjson w "$want" '.schema == 1 and .claude_auto_memory.enabled == true and .claude_auto_memory.source == "default"
       and .claude_auto_memory.loaded_bytes == $w and .codex_memories.enabled == false' "$TMP/doc.json" >/dev/null || fail "doctor: $(jq -c .claude_auto_memory "$TMP/doc.json")"
"$AIB" context budget --json | jq -e --argjson w "$want" 'any(.files[]; (.path | endswith("/memory/MEMORY.md")) and .bytes == $w and .load == "auto:claude")' >/dev/null \
    || fail "budget does not count MEMORY.md"
CLAUDE_CODE_DISABLE_AUTO_MEMORY=1 "$AIB" doctor --json | jq -e '.claude_auto_memory.enabled == false' >/dev/null || fail "env switch ignored"
mkdir -p .claude && echo '{"autoMemoryEnabled": false}' > .claude/settings.json
"$AIB" doctor --json | jq -e '.claude_auto_memory.enabled == false and (.claude_auto_memory.source | endswith(".claude/settings.json"))' >/dev/null || fail "project setting ignored"
"$AIB" context budget --json | jq -e 'any(.files[]; .path | endswith("MEMORY.md")) | not' >/dev/null || fail "budget counts MEMORY.md while auto memory is off"
mkdir -p "$CODEX_HOME" && printf '[features]\nmemories = true\n' > "$CODEX_HOME/config.toml"
"$AIB" doctor --json | jq -e '.codex_memories.enabled == true' >/dev/null || fail "Codex memories on not seen"
pass "auto memory: doctor --json and the budget see Claude's MEMORY.md (first 200 lines) and the switches; Codex memories"

echo "ALL PASS"
