#!/usr/bin/env bash
# 1.11.0: aib's default skills are "managed" — sync replaces a copy only when it is
# a version aib itself shipped (known hash), keeps a copy the user edited (warning),
# recreates a missing one, and never writes in --dry-run.
# Fixtures: tests/fixtures/managed-skills/council-<commit>.md = the template at <commit>.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL: $1"; exit 1; }
pass() { echo "PASS: $1"; }
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
export HOME="$TMP/home" AIB_CODEX_HOOKS=0 AIB_NO_UPDATE_CHECK=1 AIB_CLAUDE_SETTINGS="$TMP/home/claude-settings.json" \
       AIB_REGISTRY="$TMP/home/barracks.json" CODEX_HOME="$TMP/codex-home"
mkdir -p "$HOME"
AIB="$ROOT/bin/aib"
TPL="$ROOT/templates/skills/council/SKILL.md"
REL=skills/council/SKILL.md
hash() { if command -v shasum >/dev/null 2>&1; then shasum -a 256 "$1" | cut -d' ' -f1; else sha256sum "$1" | cut -d' ' -f1; fi; }
new_barrack() { "$AIB" init "$TMP/$1" </dev/null >/dev/null 2>&1 || fail "aib init $1"; echo "$TMP/$1"; }
sync() { "$AIB" sync "$@" </dev/null 2>&1; }

# --- old versions update ---------------------------------------------------------
for fx in "$ROOT"/tests/fixtures/managed-skills/council-*.md; do
    B=$(new_barrack "old-$(basename "$fx" .md)")
    cp "$fx" "$B/$REL"
    out=$(sync "$B") || fail "sync with $(basename "$fx"): $out"
    cmp -s "$B/$REL" "$TPL" || fail "$(basename "$fx") was not replaced by the current template"
    if [ "$(hash "$fx")" = "$(hash "$TPL")" ]; then
        echo "$out" | grep -q "Updated: $REL" && fail "current version reported as updated"
    else
        echo "$out" | grep -q "Updated: $REL (aib default skill)" || fail "no Updated line for $(basename "$fx"): $out"
    fi
done
pass "old versions update"

# --- user edit kept --------------------------------------------------------------
B=$(new_barrack edited)
printf '\n- 내 배럭 메모\n' >> "$B/$REL"; before=$(hash "$B/$REL")
out=$(sync "$B"); rc=$?
[ $rc -eq 0 ] || fail "sync exit $rc on a user-edited skill"
[ "$(hash "$B/$REL")" = "$before" ] || fail "user-edited skill was overwritten"
echo "$out" | grep -q "사용자가 고친 기본 스킬 — 건너뜀: $REL" || fail "no warning for user-edited skill: $out"
pass "user edit kept"

# --- trailing newline --------------------------------------------------------------
B=$(new_barrack newline)
perl -0pi -e 's/\n\z//' "$B/$REL"; before=$(hash "$B/$REL")
out=$(sync "$B"); rc=$?
[ $rc -eq 0 ] && [ "$(hash "$B/$REL")" = "$before" ] || fail "newline-only edit not kept (rc=$rc)"
echo "$out" | grep -q "사용자가 고친 기본 스킬" || fail "newline-only edit not warned"
pass "trailing newline"

# --- symlinked copy -----------------------------------------------------------------
B=$(new_barrack linked)
cp "$ROOT/tests/fixtures/managed-skills/council-8345341.md" "$TMP/mine.md"; target_hash=$(hash "$TMP/mine.md")
rm "$B/$REL"; ln -s "$TMP/mine.md" "$B/$REL"
printf 'mine\n' > "$B/skills/council/notes.md"
out=$(sync "$B"); rc=$?
[ $rc -eq 0 ] || fail "sync exit $rc on a symlinked skill"
[ -L "$B/$REL" ] && [ "$(readlink "$B/$REL")" = "$TMP/mine.md" ] || fail "symlink replaced"
[ "$(hash "$TMP/mine.md")" = "$target_hash" ] || fail "symlink target overwritten"
[ "$(cat "$B/skills/council/notes.md")" = mine ] || fail "other file in the skill folder changed"
echo "$out" | grep -q "사용자가 고친 기본 스킬" || fail "symlinked skill not warned"
pass "symlinked copy"

# --- missing recreated -----------------------------------------------------------------
B=$(new_barrack missing)
rm -rf "$B/skills/council"
sync "$B" >/dev/null || fail "sync after delete"
cmp -s "$B/$REL" "$TPL" || fail "deleted default skill not recreated"
pass "missing recreated"

# --- converges -------------------------------------------------------------------------
B=$(new_barrack converge)
cp "$ROOT/tests/fixtures/managed-skills/council-8345341.md" "$B/$REL"
sync "$B" >/dev/null || fail "first sync"
out=$(sync "$B") || fail "second sync"
echo "$out" | grep -q "Updated: skills/" && fail "second sync updated again: $out"
pass "converges"

# --- dry-run writes nothing --------------------------------------------------------------
B=$(new_barrack dry)
cp "$ROOT/tests/fixtures/managed-skills/council-8345341.md" "$B/$REL"; before=$(hash "$B/$REL")
out=$("$AIB" sync "$B" --dry-run 2>&1) || fail "dry-run: $out"
echo "$out" | grep -q "\[dry-run\] Would update: $REL (aib default skill)" || fail "dry-run text has no Would update: $out"
"$AIB" sync "$B" --dry-run --json > "$TMP/dry.json" 2>/dev/null || fail "dry-run --json"
[ "$(hash "$B/$REL")" = "$before" ] || fail "dry-run wrote the skill"
jq -e --arg p "$REL" '(.managed_skills[] | select(.path == $p) | .status) == "outdated"
    and ([.files[] | select(.path == $p) | .action] == ["update"])' "$TMP/dry.json" >/dev/null \
    || fail "dry-run json: $(jq -c '{managed_skills, f: [.files[] | select(.path|startswith("skills/"))]}' "$TMP/dry.json")"
printf '\nedit\n' >> "$B/$REL"
"$AIB" sync "$B" --dry-run --json > "$TMP/dry2.json" 2>/dev/null || fail "dry-run --json (edited)"
jq -e --arg p "$REL" '(.managed_skills[] | select(.path == $p) | .status) == "modified"' "$TMP/dry2.json" >/dev/null \
    || fail "edited copy not reported modified: $(jq -c .managed_skills "$TMP/dry2.json")"
pass "dry-run writes nothing"

# --- runtime file stays out -----------------------------------------------------------------
B=$(new_barrack runtime)
[ ! -e "$B/.managed-hashes" ] || fail ".managed-hashes copied into the barrack"
"$AIB" sync "$B" --dry-run --json > "$TMP/rt.json" 2>/dev/null || fail "dry-run --json"
jq -e '[.files[] | select(.path == ".managed-hashes")] | length == 0' "$TMP/rt.json" >/dev/null || fail ".managed-hashes in preview files"
pass "runtime file stays out"

# --- history complete -----------------------------------------------------------------------
if [ "$(git -C "$ROOT" rev-parse --is-shallow-repository 2>/dev/null)" = false ]; then
    while IFS=: read -r rel strategy; do
        [ "$strategy" = managed ] || continue
        current=$(hash "$ROOT/templates/$rel")
        for c in $(git -C "$ROOT" log --format=%h -- "templates/$rel"); do
            h=$(git -C "$ROOT" show "$c:templates/$rel" 2>/dev/null | { if command -v shasum >/dev/null 2>&1; then shasum -a 256; else sha256sum; fi; } | cut -d' ' -f1)
            [ "$h" = "$current" ] && continue
            grep -q "^$rel $h\$" "$ROOT/templates/.managed-hashes" || fail "$rel@$c ($h) missing from templates/.managed-hashes"
        done
    done < <(grep -v '^#' "$ROOT/templates/.sync-manifest")
    pass "history complete"
else
    echo "SKIP: history complete (shallow clone)"
fi
