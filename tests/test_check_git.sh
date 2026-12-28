#!/usr/bin/env bash
# aib 1.18: `aib check run` records which code it ran on (git: {head, dirty}), and a handoff
# says when that code has changed since: an old "통과" is not one for the code of today.
# What aib and the agent write all the time (sessions/, SESSIONS.md) is not that code.
set -uo pipefail
AIB="$(cd "$(dirname "$0")/.." && pwd)/bin/aib"
fail() { echo "FAIL: $1"; FAILED=1; }
pass() { echo "PASS: $1"; }
FAILED=0
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
export HOME="$TMP/home" AIB_NO_UPDATE_CHECK=1 GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 \
       GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
unset AIB_WRAPPER_SESSION_ID AIB_WRAPPER_ROOT AIB_CHECK_TIMEOUT
mkdir -p "$HOME"
CHANGED='확인한 뒤 코드가 바뀜'

barrack() {  # <folder>: a barrack with one active session s1; the caller is in it afterwards
    mkdir -p "$1/sessions" "$1/src"; cd "$1" || exit 1
    touch agent.yaml; echo one > src/a.txt; echo '| s1 |' > SESSIONS.md
    printf '# Session: s1\n\n- **Status**: active\n- **Task**: 작업\n- **Done**: 끝\n- **Check**: (pending)\n\n## Log\n- [09:00] a → b\n' > sessions/s1.md
}
commit() { git add -A . >/dev/null 2>&1 && git commit -q -m "$1"; }
run() { "$AIB" check run --session s1 -- "${1:-true}" >/dev/null 2>&1; }
rec() { jq -c "$1" sessions/.checks/runs/s1.json; }
handed() { "$AIB" handoff s1 --query '' --json 2>/dev/null | jq -r .summary.check; }

# --- 1. Not a repository; a repository without a commit --------------------------------------
barrack "$TMP/plain"; run
[ "$(rec '[has("git"), .git]')" = '[true,null]' ] && pass "outside a repository git is null" || fail "plain folder: $(rec '[has("git"), .git]')"
git init -q . && run && [ "$(rec .git)" = null ] && pass "without a commit too" || fail "no commit yet: $(rec .git)"

# --- 2. head and dirty ------------------------------------------------------------------------
barrack "$TMP/repo"; git init -q .; commit one; one="$(git rev-parse HEAD)"
run
[ "$(rec .git)" = "{\"head\":\"$one\",\"dirty\":false}" ] && pass "the commit, and clean" || fail "clean: $(rec .git)"
run; echo '| s2 |' >> SESSIONS.md; echo x > sessions/s2.md
[ -n "$(git status --porcelain)" ] || fail "the fixture should have changed records"
run; [ "$(rec .git.dirty)" = false ] && pass "aib's own records do not make it dirty" || fail "records: $(git status --porcelain)"
echo new > src/b.txt; run; [ "$(rec .git.dirty)" = true ] && pass "a new file does" || fail "untracked file: $(rec .git)"
rm src/b.txt; echo two > src/a.txt; run; [ "$(rec .git.dirty)" = true ] && pass "a changed file does" || fail "changed file: $(rec .git)"
echo one > src/a.txt; run 'echo built > src/out.txt'; [ "$(rec .git.dirty)" = false ] && pass "what the command itself makes does not" || fail "taken after the command: $(rec .git)"
rm src/out.txt
"$AIB" check run --json -- true 2>/dev/null | jq -e --arg h "$one" '.git == {head: $h, dirty: false}' >/dev/null && pass "--json without a session has it" || fail "--json without a session"

# --- 3. The handoff ---------------------------------------------------------------------------
run; line="$(jq -r .check_line sessions/.checks/runs/s1.json)"
[ "$(handed)" = "$line" ] && pass "the same code: the Check as it is" || fail "same code: $(handed)"
commit "records only"
[ "$(git rev-parse HEAD)" != "$one" ] && [ "$(handed)" = "$line" ] && pass "a commit of the records only: as it is" || fail "records only: $(handed)"
echo two > src/a.txt
[ "$(handed)" = "$line (aib check run: $CHANGED)" ] && pass "changed and not committed: it says so" || fail "open change: $(handed)"
commit two
[ "$(handed)" = "$line (aib check run: $CHANGED)" ] && pass "changed and committed: it says so" || fail "new commit: $(handed)"
f="$("$AIB" handoff s1 --query '' --write 2>/dev/null | head -1)"
grep -qF -- "- Check: $line (aib check run: $CHANGED)" "$f" && pass "the handoff file has it too" || fail "handoff file: $(grep Check "$f")"
grep -qF "$CHANGED" sessions/s1.md && fail "the record itself was changed" || pass "the record itself stays"
# Checked before the commit, as most sessions do: that commit may be the very code checked.
echo three > src/a.txt; run; line="$(jq -r .check_line sessions/.checks/runs/s1.json)"
[ "$(handed)" = "$line" ] && pass "uncommitted then and now: nothing is claimed" || fail "dirty, same commit: $(handed)"
commit three
case "$(handed)" in *"$CHANGED"*) fail "claims a change it cannot know: $(handed)" ;;
    "$line (aib check run: 확인한 뒤 새 커밋이 있음, "*) pass "uncommitted then, committed now: only that is said" ;; *) fail "dirty, then a commit: $(handed)" ;; esac
# The agent put its own words around aib's result; or replaced it.
run; line="$(jq -r .check_line sessions/.checks/runs/s1.json)"; echo four > src/a.txt
sed -i.bak "s/^\(- \*\*Check\*\*: .*\)$/\1 · 화면 확인 → 통과/" sessions/s1.md
[ "$(handed)" = "$line · 화면 확인 → 통과 (aib check run: $CHANGED)" ] && pass "with the agent's own words after it" || fail "extended Check: $(handed)"
sed -i.bak 's/^- \*\*Check\*\*: .*$/- **Check**: 눈으로 봄 → 통과/' sessions/s1.md
[ "$(handed)" = "눈으로 봄 → 통과" ] && pass "a Check that is not the run: as it is" || fail "own Check: $(handed)"
# Records of aib 1.17 and older have no git.
run; echo five > src/a.txt; line="$(jq -r .check_line sessions/.checks/runs/s1.json)"
jq 'del(.git)' sessions/.checks/runs/s1.json > m && mv m sessions/.checks/runs/s1.json
[ "$(handed)" = "$line" ] && pass "a record without git: nothing is said" || fail "old record: $(handed)"

# --- 4. Several barracks in one repository -------------------------------------------------------
mkdir -p "$TMP/mono"; cd "$TMP/mono" && git init -q .; barrack "$TMP/mono/one"; mkdir -p "$TMP/mono/two"; echo x > "$TMP/mono/two/y.txt"
(cd "$TMP/mono" && commit all); echo y > "$TMP/mono/two/y.txt"; run; line="$(jq -r .check_line sessions/.checks/runs/s1.json)"
[ "$(rec .git.dirty)" = false ] && (cd "$TMP/mono" && commit neighbour) && [ "$(handed)" = "$line" ] \
    && pass "a neighbour's changes are not this barrack's" || fail "neighbour: $(rec .git) / $(handed)"
exit "$FAILED"
