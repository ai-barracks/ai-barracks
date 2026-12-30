#!/usr/bin/env bash
# Integration tests for v1.2.0 skills loading wiring.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
AIB_BIN="${SCRIPT_DIR}/../bin/aib"

fail() { echo "FAIL: $1"; exit 1; }
pass() { echo "PASS: $1"; }

FIXTURES=()
# Clean up both the on-disk fixture directories AND any registry entries that
# `aib sync` / `aib init` may have written into ~/.aib/barracks.json for them.
# Prior to this trap, fixtures leaked into the global registry on every CI run.
cleanup_fixtures() {
    for d in "${FIXTURES[@]:-}"; do
        [ -z "$d" ] && continue
        "$AIB_BIN" barracks remove "$d" >/dev/null 2>&1 || true
        rm -rf "$d"
    done
}
trap cleanup_fixtures EXIT

[ -x "$AIB_BIN" ] || fail "$AIB_BIN not executable"

# --- Fixture helper ---
make_fixture_barrack() {
    local dir
    dir="$(mktemp -d)"
    FIXTURES+=("$dir")
    mkdir -p "$dir/skills/council" "$dir/skills/kanban"
    cat > "$dir/agent.yaml" <<'EOF'
name: test
description: test fixture
EOF
    cat > "$dir/skills/council/SKILL.md" <<'EOF'
---
name: council
description: "Cross-LLM debate for high-stakes decisions."
---
# Council
EOF
    cat > "$dir/skills/kanban/SKILL.md" <<'EOF'
---
name: kanban
description: "Lightweight kanban board for the barrack."
---
# Kanban
EOF
    echo "$dir"
}

# --- Test 1: inject_skills_section creates marker block in all three .md files ---
B1=$(make_fixture_barrack)

"$AIB_BIN" sync "$B1" >/dev/null 2>&1 || fail "sync failed on fixture"

for cfg in CLAUDE.md AGENTS.md; do
    grep -q "<!-- AIB:SKILLS:START -->" "$B1/$cfg" || fail "$cfg missing SKILLS marker"
    grep -q "<!-- AIB:SKILLS:END -->" "$B1/$cfg" || fail "$cfg missing SKILLS end marker"
    # Verify the table row actually rendered (not just the slug name appearing somewhere)
    grep -qE '^\| `council` \|.*Cross-LLM debate' "$B1/$cfg" || fail "$cfg missing council row with description"
    grep -qE '^\| `kanban` \|.*Lightweight kanban board' "$B1/$cfg" || fail "$cfg missing kanban row with description"
done
[ ! -e "$B1/GEMINI.md" ] || fail "sync created GEMINI.md (Gemini support was removed)"
pass "Test 1: inject_skills_section populates CLAUDE.md and AGENTS.md, no GEMINI.md"

# --- Test 2: sync is idempotent for skills section ---
B2=$(make_fixture_barrack)
"$AIB_BIN" sync "$B2" >/dev/null 2>&1
HASH1=$(cat "$B2/CLAUDE.md" | md5)
"$AIB_BIN" sync "$B2" >/dev/null 2>&1
HASH2=$(cat "$B2/CLAUDE.md" | md5)
[ "$HASH1" = "$HASH2" ] || fail "CLAUDE.md not idempotent under double sync ($HASH1 vs $HASH2)"
pass "Test 2: sync is idempotent"

# --- Test 3: user content above and below SKILLS markers is preserved ---
B3=$(make_fixture_barrack)
"$AIB_BIN" sync "$B3" >/dev/null 2>&1
# Insert user content above and below the SKILLS block
python3 - "$B3/CLAUDE.md" <<'PY'
import sys, pathlib
p = pathlib.Path(sys.argv[1])
text = p.read_text()
sm = "<!-- AIB:SKILLS:START -->"
em = "<!-- AIB:SKILLS:END -->"
i = text.index(sm)
j = text.index(em) + len(em)
new = text[:i] + "\n## My Custom Section Above\nHello above.\n\n" + text[i:j] + "\n\n## My Custom Section Below\nHello below.\n" + text[j:]
p.write_text(new)
PY
"$AIB_BIN" sync "$B3" >/dev/null 2>&1
grep -q "My Custom Section Above" "$B3/CLAUDE.md" || fail "user content above SKILLS markers was lost"
grep -q "My Custom Section Below" "$B3/CLAUDE.md" || fail "user content below SKILLS markers was lost"
pass "Test 3: user content outside markers preserved"

# --- Test 4: aib sync creates relative symlinks under .claude/skills/ ---
B4=$(make_fixture_barrack)
"$AIB_BIN" sync "$B4" >/dev/null 2>&1
[ -L "$B4/.claude/skills/council" ] || fail ".claude/skills/council symlink not created"
[ -L "$B4/.claude/skills/kanban" ] || fail ".claude/skills/kanban symlink not created"
target=$(readlink "$B4/.claude/skills/council")
[ "$target" = "../../skills/council" ] || fail "council symlink target wrong: '$target' (expected ../../skills/council)"
# Resolve through the symlink to confirm it points to a real directory containing SKILL.md
[ -f "$B4/.claude/skills/council/SKILL.md" ] || fail "council symlink does not resolve to SKILL.md"
pass "Test 4: relative symlinks created and resolve"

# --- Test 5: deleting a skill removes the corresponding symlink ---
B5=$(make_fixture_barrack)
"$AIB_BIN" sync "$B5" >/dev/null 2>&1
[ -L "$B5/.claude/skills/kanban" ] || fail "precondition: kanban symlink not present"
rm -rf "$B5/skills/kanban"
"$AIB_BIN" sync "$B5" >/dev/null 2>&1
[ ! -e "$B5/.claude/skills/kanban" ] || fail "orphan kanban symlink not removed"
[ -L "$B5/.claude/skills/council" ] || fail "council symlink should remain"
pass "Test 5: orphan symlink removed when skill deleted"

# --- Test 6: renaming a skill slug yields a new symlink (and old one cleaned) ---
B6=$(make_fixture_barrack)
"$AIB_BIN" sync "$B6" >/dev/null 2>&1
mv "$B6/skills/kanban" "$B6/skills/sprint"
# Update SKILL.md frontmatter to match new slug
sed -i '' 's/name: kanban/name: sprint/' "$B6/skills/sprint/SKILL.md"
"$AIB_BIN" sync "$B6" >/dev/null 2>&1
[ -L "$B6/.claude/skills/sprint" ] || fail "sprint symlink not created after rename"
[ ! -e "$B6/.claude/skills/kanban" ] || fail "old kanban symlink not cleaned after rename"
pass "Test 6: slug rename refreshes symlinks"

# --- Test 7: check_skills_drift detects post-sync edits ---
B7=$(make_fixture_barrack)
"$AIB_BIN" sync "$B7" >/dev/null 2>&1
# In-sync: command should succeed silently
"$AIB_BIN" skills doctor "$B7" >/dev/null 2>&1 || fail "doctor failed on freshly-synced barrack"
# Now add a new skill WITHOUT running sync — drift!
mkdir -p "$B7/skills/retrospective"
cat > "$B7/skills/retrospective/SKILL.md" <<'EOF'
---
name: retrospective
description: "End-of-sprint retrospective facilitation."
---
EOF
# Doctor should now warn about drift
out="$("$AIB_BIN" skills doctor "$B7" 2>&1 || true)"
echo "$out" | grep -qi "drift\|out of sync\|sync needed" || fail "doctor did not detect new skill as drift: $out"
pass "Test 7: drift detected after adding skill without sync"

# --- Test 8: 'aib skills check' (read-only diagnostic exposed for cmd_start) ---
B8=$(make_fixture_barrack)
"$AIB_BIN" sync "$B8" >/dev/null 2>&1
out="$(cd "$B8" && "$AIB_BIN" skills check 2>&1)"
echo "$out" | grep -qi "drift" && fail "fresh barrack should not warn drift: $out"
# Add skill without sync
mkdir -p "$B8/skills/standup"
cat > "$B8/skills/standup/SKILL.md" <<'EOF'
---
name: standup
description: "Daily standup helper."
---
EOF
out2="$(cd "$B8" && "$AIB_BIN" skills check 2>&1 || true)"
echo "$out2" | grep -qi "drift" || fail "drift not surfaced after new skill: $out2"
pass "Test 8: 'aib skills check' surfaces drift"

# --- Test 9: aib sync ensures .claude/skills/ is gitignored ---
B9=$(make_fixture_barrack)
# No .gitignore yet — sync should create or skip per init policy.
# We accept either: created with the entry, OR not created at all.
"$AIB_BIN" sync "$B9" >/dev/null 2>&1
if [ -f "$B9/.gitignore" ]; then
    grep -q "^\.claude/skills/$" "$B9/.gitignore" || fail ".gitignore exists but missing .claude/skills/ entry"
fi

# Now create a .gitignore with unrelated content; sync should append
B9b=$(make_fixture_barrack)
echo "node_modules/" > "$B9b/.gitignore"
"$AIB_BIN" sync "$B9b" >/dev/null 2>&1
grep -q "^\.claude/skills/$" "$B9b/.gitignore" || fail "sync did not append .claude/skills/ to existing .gitignore"
grep -q "^node_modules/$" "$B9b/.gitignore" || fail "sync clobbered existing .gitignore content"
pass "Test 9: .claude/skills/ is gitignored after sync"

# --- Test 10: aib init + aib sync converges in a single pass ---
# Regression test for cmd_sync ordering bug — sync must materialize wirings
# for skills auto-seeded by sync_new_files (e.g., templates/skills/council).
B10=$(mktemp -d)
FIXTURES+=("$B10")
"$AIB_BIN" init "$B10/fresh" >/dev/null 2>&1 || fail "aib init failed"
"$AIB_BIN" sync "$B10/fresh" >/dev/null 2>&1 || fail "aib sync failed"
"$AIB_BIN" skills check "$B10/fresh" >/dev/null 2>&1 || {
    out=$("$AIB_BIN" skills check "$B10/fresh" 2>&1 || true)
    fail "fresh init+sync produces drift: $out"
}
pass "Test 10: init + sync converges in one pass"

# --- Test 11: learning-mode is a default skill (1.11.0) ---
B11=$(mktemp -d)
FIXTURES+=("$B11")
"$AIB_BIN" init "$B11/fresh" >/dev/null 2>&1 || fail "aib init failed"
L="$B11/fresh"
[ -f "$L/skills/learning-mode/SKILL.md" ] || fail "init did not create skills/learning-mode/SKILL.md"
cmp -s "$L/skills/learning-mode/SKILL.md" "$(cd "$(dirname "$0")/.." && pwd)/templates/skills/learning-mode/SKILL.md" || fail "learning-mode differs from the template"
for client_dir in .claude .agents; do
    [ "$(readlink "$L/$client_dir/skills/learning-mode")" = "../../skills/learning-mode" ] || fail "$client_dir/skills/learning-mode link missing"
done
for cfg in CLAUDE.md AGENTS.md; do
    grep -q '^| `learning-mode` |' "$L/$cfg" || fail "$cfg skills table has no learning-mode row"
done
[ ! -e "$L/GEMINI.md" ] || fail "init created GEMINI.md (Gemini support was removed)"
"$AIB_BIN" skills doctor "$L" >/dev/null 2>&1 || fail "skills doctor: $("$AIB_BIN" skills doctor "$L" 2>&1 | tail -3)"
grep -qF 'Registered skills: 3. 요청이 아래 설명에 맞으면 Source의 SKILL.md를 먼저 읽고 따른다.' "$L/CLAUDE.md" || fail "skills table header is not the 1.11 line with three default skills (1.15): $(grep 'Registered skills' "$L/CLAUDE.md")"
grep -q "Read the file path's SKILL.md body before invoking." "$L/AGENTS.md" && fail "old English header still in AGENTS.md"
pass "Test 11: learning-mode default skill, links, table row, doctor"

# --- Test 12: deepen is a default skill (1.15.0, RFC v1.15) — same barrack as Test 11 ---
[ -f "$L/skills/deepen/SKILL.md" ] || fail "init did not create skills/deepen/SKILL.md"
cmp -s "$L/skills/deepen/SKILL.md" "$(cd "$(dirname "$0")/.." && pwd)/templates/skills/deepen/SKILL.md" || fail "deepen differs from the template"
for client_dir in .claude .agents; do
    [ "$(readlink "$L/$client_dir/skills/deepen")" = "../../skills/deepen" ] || fail "$client_dir/skills/deepen link missing"
done
for cfg in CLAUDE.md AGENTS.md; do
    grep -q '^| `deepen` |' "$L/$cfg" || fail "$cfg skills table has no deepen row"
done
pass "Test 12: deepen default skill, links, table row"

echo "All skills wiring tests passed."
