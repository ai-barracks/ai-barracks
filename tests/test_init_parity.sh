#!/usr/bin/env bash
# 1.8.1: `aib init` alone lays down what `aib init` + `aib sync` does.
# Before, a barrack made with the CLI alone had no GROWTH.md (which the
# protocol tells the agent to read), no docs/ or skills, and kept the literal
# "aib_version: {{AIB_VERSION}}" in agent.yaml until the first sync, while
# CommandCenter (init + sync) produced the full set.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL: $1"; exit 1; }
pass() { echo "PASS: $1"; }
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
export HOME="$TMP/home" AIB_CODEX_HOOKS=0 AIB_NO_UPDATE_CHECK=1 AIB_CLAUDE_SETTINGS="$TMP/home/claude-settings.json"
mkdir -p "$HOME" "$TMP/cli/same" "$TMP/cc/same"
AIB="$ROOT/bin/aib"
VERSION=$(sed -n 's/^AIB_VERSION="\(.*\)"/\1/p' "$AIB")

"$AIB" init "$TMP/cli/same" </dev/null >/dev/null 2>&1 || fail "aib init failed"
"$AIB" init "$TMP/cc/same" </dev/null >/dev/null 2>&1 && "$AIB" sync "$TMP/cc/same" </dev/null >/dev/null 2>&1 || fail "init + sync failed"

B="$TMP/cli/same"
for f in GROWTH.md docs/session-protocol.md docs/growth-protocol.md docs/wiki-protocol.md skills/council/SKILL.md skills/learning-mode/SKILL.md skills/deepen/SKILL.md wiki/Aliases.md; do
    [ -f "$B/$f" ] || fail "init did not create $f"
done
grep -q '{{' "$B/agent.yaml" && fail "agent.yaml keeps a placeholder: $(grep '{{' "$B/agent.yaml")"
grep -qx "aib_version: ${VERSION}" "$B/agent.yaml" || fail "agent.yaml aib_version is not ${VERSION}"
pass "init alone: GROWTH.md, docs/, skills, Aliases and the version are there"

# Same files, same bytes (both folders are named "same"; the registry and
# symlink targets are compared as listings, not by absolute path).
list() { (cd "$1" && find . \( -type f -o -type l \) -not -path './sessions/*' | LC_ALL=C sort); }
diff <(list "$TMP/cli/same") <(list "$TMP/cc/same") > "$TMP/list.diff" || fail "file lists differ: $(cat "$TMP/list.diff")"
while IFS= read -r f; do
    if [ -L "$TMP/cli/same/$f" ]; then
        [ "$(readlink "$TMP/cli/same/$f")" = "$(readlink "$TMP/cc/same/$f")" ] || fail "symlink differs: $f"
    else
        cmp -s "$TMP/cli/same/$f" "$TMP/cc/same/$f" || fail "content differs: $f"
    fi
done < <(list "$TMP/cli/same")
pass "init alone and init + sync give the same files and bytes"

# A sync right after init changes nothing.
before=$(cd "$B" && find . -type f -not -path './sessions/*' -exec cksum {} + | LC_ALL=C sort)
"$AIB" sync "$B" </dev/null >/dev/null 2>&1 || fail "sync after init failed"
after=$(cd "$B" && find . -type f -not -path './sessions/*' -exec cksum {} + | LC_ALL=C sort)
[ "$before" = "$after" ] || fail "sync after init still changed files"
pass "sync right after init is a no-op"
