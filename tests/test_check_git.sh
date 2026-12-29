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
# Another run's record: the Check in the file is not the one it is about.
git checkout -q -- src/a.txt; run; echo six > src/a.txt; sed -i.bak 's/^- \*\*Check\*\*: .*$/- **Check**: `true` — aib check run, exit 0, 99초 → 통과/' sessions/s1.md
[ "$(handed)" = '`true` — aib check run, exit 0, 99초 → 통과' ] && pass "a Check of another run: as it is" || fail "another run's Check: $(handed)"
# Records of aib 1.17 and older have no git.
run; echo five > src/a.txt; line="$(jq -r .check_line sessions/.checks/runs/s1.json)"
jq 'del(.git)' sessions/.checks/runs/s1.json > m && mv m sessions/.checks/runs/s1.json
[ "$(handed)" = "$line" ] && pass "a record without git: nothing is said" || fail "old record: $(handed)"

# A commit that is gone (rebased away and collected): nothing can be compared, nothing is said.
git checkout -q -- . 2>/dev/null; commit clean; run; line="$(jq -r .check_line sessions/.checks/runs/s1.json)"
for dirty in false true; do
    jq --argjson d "$dirty" '.git = {head: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", dirty: $d}' sessions/.checks/runs/s1.json > "$TMP/m" && cp "$TMP/m" sessions/.checks/runs/s1.json
    [ "$(handed)" = "$line" ] && pass "a commit that is gone (dirty $dirty): nothing is said" || fail "gone commit, dirty $dirty: $(handed)"
done
# A new file that was not added yet is new code too.
run; line="$(jq -r .check_line sessions/.checks/runs/s1.json)"; [ "$(rec .git.dirty)" = false ] || fail "the fixture should be clean: $(git status --porcelain)"
echo 'src/ignored*' > .git/info/exclude; echo x > src/ignored.txt
[ "$(handed)" = "$line" ] && pass "an ignored file does not count" || fail "ignored file: $(handed)"
echo new > src/new.txt
[ "$(handed)" = "$line (aib check run: $CHANGED)" ] && pass "a new file that git does not know yet: it says so" || fail "new file: $(handed)"

# The words are those of the moment they are shown or written, not of the preview.
preview() { "$AIB" handoff s1 --query '' --json 2>/dev/null > "$TMP/p.json"; jq -r .preview_id "$TMP/p.json"; }
write() { grep '^- Check: ' "$("$AIB" handoff s1 --write --preview "$1" 2>/dev/null | head -1)"; }
p="$(preview)"; rm src/new.txt
[ "$(jq -r .summary.check "$TMP/p.json")" = "$line (aib check run: $CHANGED)" ] && [ "$(write "$p")" = "- Check: $line" ] \
    && pass "undone after the preview: the handoff file does not say it" || fail "undone after the preview: $(write "$p")"
p="$(preview)"; echo new > src/new.txt
[ "$(jq -r .summary.check "$TMP/p.json")" = "$line" ] && [ "$(write "$p")" = "- Check: $line (aib check run: $CHANGED)" ] \
    && pass "changed after the preview: the handoff file says it" || fail "changed after the preview: $(write "$p")"
"$AIB" handoff s1 --query '' --json 2>/dev/null > "$TMP/p.json"; f="$("$AIB" handoff s1 --write --no-pick --preview "$(jq -r .preview_id "$TMP/p.json")" --json 2>/dev/null)"
# (jq ends the file with one more line break than the preview counts.)
[ "$(jq '.estimate.handoff_bytes + 1' "$TMP/p.json")" = "$(jq .handoff_bytes <<<"$f")" ] && pass "the size in the preview counts the words too" \
    || fail "size: preview $(jq -c '[.summary_bytes, .estimate]' "$TMP/p.json"), file $f"
rm -f src/new.txt
# Another run is published while the handoff is being put together: its record says nothing about
# the Check that is handed over. (The stub runs it just before aib looks at the record.)
run; line="$(jq -r .check_line sessions/.checks/runs/s1.json)"; mkdir -p "$TMP/bin"; touch "$TMP/armed"
printf '#!/bin/bash\ncase "$*" in *.source.id*.summary.check*|*"-r .source.id"*) if [ -e "%s/armed" ]; then rm "%s/armed"; in="$(cat)"; "%s" check run --session s1 -- "exit 3" >/dev/null 2>&1; echo later > src/a.txt; printf "%%s\\n" "$in" | %s "$@"; exit; fi ;; esac\nexec %s "$@"\n' \
    "$TMP" "$TMP" "$AIB" "$(command -v jq)" "$(command -v jq)" > "$TMP/bin/jq"; chmod +x "$TMP/bin/jq"
got="$(PATH="$TMP/bin:$PATH" handed)"
[ ! -e "$TMP/armed" ] && [ "$(rec .result)" = '"fail"' ] && [ "$got" = "$line" ] && pass "a run published meanwhile: nothing is said about the older Check" \
    || fail "another run meanwhile: stub $([ -e "$TMP/armed" ] && echo "did not run" || echo ran), record $(rec .result), $got"
git checkout -q -- src/a.txt

# --- 4. Looking at the code runs no program that the repository names -----------------------------
prog() { printf '#!/bin/sh\necho ran >> "%s/ran"\n%s\n' "$TMP" "$2" > "$TMP/$1"; chmod +x "$TMP/$1"; }
prog monitor 'exit 1'; prog hook 'exit 0'; prog clean 'cat'
: > "$TMP/ran"; git config core.fsmonitor "$TMP/monitor"; mkdir -p "$TMP/hooks"; cp "$TMP/hook" "$TMP/hooks/post-index-change"; git config core.hooksPath "$TMP/hooks"
git status >/dev/null 2>&1; [ -s "$TMP/ran" ] || fail "the fixture's fsmonitor does not run at all"
: > "$TMP/ran"; touch src/a.txt; run; [ "$(rec .git.dirty)" = false ] || fail "with fsmonitor: $(rec .git)"
[ ! -s "$TMP/ran" ] && pass "aib check run does not start the repository's fsmonitor" || fail "check run started it $(wc -l < "$TMP/ran") times"
: > "$TMP/ran"; touch src/a.txt; echo changed > src/a.txt; got="$(handed)"
[ ! -s "$TMP/ran" ] && [[ "$got" == *"$CHANGED)" ]] && pass "nor does a handoff" || fail "handoff started it $(wc -l < "$TMP/ran") times: $got"
git config --unset core.fsmonitor; git config --unset core.hooksPath
# A filter has to run to compare a file, so a handoff of a repository that brings its own compares nothing.
for where in local included; do
    git checkout -q -- src/a.txt
    if [ "$where" = local ]; then git config filter.own.clean "$TMP/clean"; else
        printf '[filter "own"]\n\tclean = %s\n' "$TMP/clean" > .git/more; git config include.path more; fi
    echo '*.txt filter=own' > .git/info/attributes
    # The check itself runs the folder's command, so its look uses the folder's filter, as git does.
    : > "$TMP/ran"; touch -t 202001010000 src/a.txt; run; line="$(jq -r .check_line sessions/.checks/runs/s1.json)"
    [ -s "$TMP/ran" ] && [ "$(rec .git.dirty)" = false ] && pass "aib check run compares with that filter ($where)" || fail "check run with a filter ($where): ran $(wc -l < "$TMP/ran") times, $(rec .git)"
    echo changed > src/a.txt
    : > "$TMP/ran"; git diff --quiet; [ -s "$TMP/ran" ] || fail "the fixture's filter does not run at all ($where)"
    : > "$TMP/ran"; got="$(handed)"
    [ ! -s "$TMP/ran" ] && [ "$got" = "$line" ] && pass "a filter in the repository's own settings ($where): not run, nothing is said" || fail "own filter ($where): ran $(wc -l < "$TMP/ran") times, $got"
    rm .git/info/attributes; git config --unset filter.own.clean; git config --unset include.path
done
git config --file "$TMP/global" filter.mine.clean "$TMP/clean"; echo '*.txt filter=mine' > .git/info/attributes
(   export GIT_CONFIG_GLOBAL="$TMP/global"
    git checkout -q -- src/a.txt; touch -t 202001010000 src/a.txt; : > "$TMP/ran"; run; [ -s "$TMP/ran" ] && [ "$(rec .git.dirty)" = false ] || { echo "check run: ran $(wc -l < "$TMP/ran") times, $(rec .git)"; exit 1; }
    echo changed > src/a.txt; : > "$TMP/ran"; got="$(handed)"; [ -s "$TMP/ran" ] && [[ "$got" == *"$CHANGED)" ]] || { echo "handoff: ran $(wc -l < "$TMP/ran") times, $got"; exit 1; }
) > "$TMP/global.out" && pass "a filter in the user's own settings: used by both, compared as usual" || fail "global filter: $(cat "$TMP/global.out")"
rm .git/info/attributes

# --- 5. Several barracks in one repository -------------------------------------------------------
mkdir -p "$TMP/mono"; cd "$TMP/mono" && git init -q .; barrack "$TMP/mono/one"; mkdir -p "$TMP/mono/two"; echo x > "$TMP/mono/two/y.txt"
(cd "$TMP/mono" && commit all); echo y > "$TMP/mono/two/y.txt"; run; line="$(jq -r .check_line sessions/.checks/runs/s1.json)"
[ "$(rec .git.dirty)" = false ] && (cd "$TMP/mono" && commit neighbour) && [ "$(handed)" = "$line" ] \
    && pass "a neighbour's changes are not this barrack's" || fail "neighbour: $(rec .git) / $(handed)"
exit "$FAILED"
