#!/usr/bin/env bash
# aib 1.18: `aib check run` records which code it ran on (git: {head, dirty, content}), and a handoff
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
[ "$(rec '[.git.head, .git.dirty]')" = "[\"$one\",false]" ] && [[ "$(rec .git.content)" != null ]] && pass "the commit, and clean" || fail "clean: $(rec .git)"
run; echo '| s2 |' >> SESSIONS.md; echo x > sessions/s2.md
[ -n "$(git status --porcelain)" ] || fail "the fixture should have changed records"
run; [ "$(rec .git.dirty)" = false ] && pass "aib's own records do not make it dirty" || fail "records: $(git status --porcelain)"
echo new > src/b.txt; run; [ "$(rec .git.dirty)" = true ] && pass "a new file does" || fail "untracked file: $(rec .git)"
rm src/b.txt; echo two > src/a.txt; run; [ "$(rec .git.dirty)" = true ] && pass "a changed file does" || fail "changed file: $(rec .git)"
echo one > src/a.txt; run 'echo built > src/out.txt'; [ "$(rec .git.dirty)" = false ] && pass "what the command itself makes does not" || fail "taken after the command: $(rec .git)"
rm src/out.txt
"$AIB" check run --json -- true 2>/dev/null | jq -e --arg h "$one" '.git.head == $h and .git.dirty == false and (.git.content | test("^[0-9a-f]{64}$"))' >/dev/null && pass "--json without a session has it" || fail "--json without a session"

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
[ "$(handed)" = "$line" ] && pass "that very content committed: nothing is said" || fail "committed as checked: $(handed)"
echo four > src/a.txt; run; line="$(jq -r .check_line sessions/.checks/runs/s1.json)"; echo five > src/a.txt
[ "$(handed)" = "$line (aib check run: $CHANGED)" ] && pass "uncommitted then, edited since: it says so" || fail "dirty, then edited: $(handed)"
commit five; [ "$(handed)" = "$line (aib check run: $CHANGED)" ] && pass "and after the commit too" || fail "dirty, edited, committed: $(handed)"
echo four > src/a.txt; [ "$(handed)" = "$line" ] && pass "put back: nothing is said" || fail "put back: $(handed)"
# A record of aib 1.18.0 has no content: only the new commit is said.
jq 'del(.git.content)' sessions/.checks/runs/s1.json > "$TMP/m" && cp "$TMP/m" sessions/.checks/runs/s1.json
case "$(handed)" in *"$CHANGED"*) fail "claims a change it cannot know: $(handed)" ;; "$line (aib check run: 확인한 뒤 새 커밋이 있음, "*) pass "a record without content: as in 1.18.0" ;; *) fail "no content: $(handed)" ;; esac
git checkout -q -- src/a.txt
# Ignored records are no error, and looking leaves the repository as it is.
echo SESSIONS.md > .git/info/exclude; git rm -q --cached SESSIONS.md; run; [[ "$(jq -r .git.content sessions/.checks/runs/s1.json)" =~ ^[0-9a-f]{64}$ ]] && pass "an ignored SESSIONS.md: no error" || fail "ignored SESSIONS.md: $(rec .git)"
git reset -q; : > .git/info/exclude; echo loose > src/a.txt; sleep 1
look() { find .git -type f -exec stat -f '%N %z %m' {} + 2>/dev/null | sort; }; before="$(look)"; run; handed >/dev/null
[ "$before" = "$(look)" ] && pass "nothing in .git changes, no time either" || fail "looking changed .git: $(diff <(echo "$before") <(look) | head -3)"
git checkout -q -- src/a.txt
# A flag in the index changes no file, and hides none.
echo B > src/a.txt; run; line="$(jq -r .check_line sessions/.checks/runs/s1.json)"
git update-index --assume-unchanged src/a.txt; git update-index --skip-worktree SESSIONS.md
[ "$(handed)" = "$line" ] && pass "only a flag in the index: nothing is said" || fail "index flags: $(handed)"
echo C > src/a.txt; [ "$(handed)" = "$line (aib check run: $CHANGED)" ] && pass "an edit that such a flag hides from git: it says so" || fail "hidden edit: $(handed)"
git update-index --no-assume-unchanged src/a.txt; git update-index --no-skip-worktree SESSIONS.md
echo B > src/a.txt; git update-index --skip-worktree src/a.txt; [ "$(handed)" = "$line" ] || fail "skip-worktree alone: $(handed)"
echo C > src/a.txt; [ "$(handed)" = "$line (aib check run: $CHANGED)" ] && pass "skip-worktree hides none either" || fail "skip-worktree: $(handed)"
git update-index --no-skip-worktree src/a.txt; git checkout -q -- src/a.txt
# Names, links and the right to run are content too; line ends are taken as they are.
for change in 'chmod +x src/a.txt' 'mv src/new.txt src/new2.txt' 'ln -sf /nowhere src/link' 'rm src/a.txt'; do
    echo new > src/new.txt; ln -sf a.txt src/link; run; line="$(jq -r .check_line sessions/.checks/runs/s1.json)"; eval "$change"
    [ "$(handed)" = "$line (aib check run: $CHANGED)" ] && pass "$change: it says so" || fail "$change: $(handed)"
    rm -f src/new.txt src/new2.txt src/link; git checkout -q -- src/a.txt; chmod 644 src/a.txt
done
printf 'a\r\n' > src/crlf.txt; commit crlf; git config core.autocrlf true; printf 'a\r\nb\r\n' > src/crlf.txt; run; line="$(jq -r .check_line sessions/.checks/runs/s1.json)"; commit crlf2
[ "$(handed)" = "$line" ] && pass "line ends that git converts, committed as checked: nothing is said" || fail "crlf: $(handed)"
git config --unset core.autocrlf
# Too much to read, or not files alone: no content, and the words of 1.18.0. Records do not count.
none() { [ "$(rec '[.git.dirty, .git.content]')" = '[true,null]' ]; }
big() { perl -e 'open my $f, ">", $ARGV[0] or die; truncate $f, 201 * 1048576' "$1"; }
big src/big; run; line="$(jq -r .check_line sessions/.checks/runs/s1.json)"
none && [ "$(handed)" = "$line" ] && pass "over 200 MB: not read" || fail "big: $(rec .git) $(handed)"
rm src/big; big sessions/big; run; [[ "$(rec .git.content)" != null ]] && pass "a large file under sessions/ is not in the way" || fail "big record: $(rec .git)"
rm sessions/big; mkdir src/many; perl -e 'for (1..20000) { open my $f, ">", "src/many/$_" or die }'; run
none && pass "over 20,000 files: no content" || fail "many files: $(rec .git)"
rm -rf src/many; mkdir src/nest; git -C src/nest init -q .; echo n > src/nest/n; run
none && pass "another repository inside: no content" || fail "nested: $(rec .git)"
rm -rf src/nest; echo s > src/secret.txt; chmod 000 src/secret.txt; run
none || [ "$(id -u)" = 0 ] && pass "a file that cannot be read: no content" || fail "unreadable: $(rec .git)"
chmod 600 src/secret.txt; rm src/secret.txt
mkdir src/locked; echo l > src/locked/l; echo d > src/dirty.txt; chmod 000 src/locked; run
none || [ "$(id -u)" = 0 ] && pass "a new folder that cannot be opened: no content, though git lists the rest" || fail "locked folder: $(rec .git)"
chmod 700 src/locked; rm -rf src/locked src/dirty.txt
# An id that is none is not compared.
run; line="$(jq -r .check_line sessions/.checks/runs/s1.json)"; cp sessions/.checks/runs/s1.json "$TMP/run.json"
for cut in 40 63 65; do
    jq --argjson n "$cut" '.git.content = (.git.content + "0")[:$n]' "$TMP/run.json" > sessions/.checks/runs/s1.json
    [ "$(handed)" = "$line" ] && pass "an id of $cut digits: not compared" || fail "id of $cut digits: $(handed)"
done
# How the caller has git read paths does not bring aib's records in.
GIT_LITERAL_PATHSPECS=1 run; line="$(jq -r .check_line sessions/.checks/runs/s1.json)"
[ "$(rec .git.dirty)" = false ] && [ "$(GIT_LITERAL_PATHSPECS=1 handed)" = "$line" ] && pass "with GIT_LITERAL_PATHSPECS too" || fail "literal pathspecs: $(rec .git) $(GIT_LITERAL_PATHSPECS=1 handed)"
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
printf '#!/bin/bash\ncase "$*" in *"-r .source.id"*) if [ -e "%s/armed" ]; then rm "%s/armed"; in="$(cat)"; "%s" check run --session s1 -- "exit 3" >/dev/null 2>&1; echo later > src/a.txt; printf "%%s\\n" "$in" | %s "$@"; exit; fi ;; esac\nexec %s "$@"\n' \
    "$TMP" "$TMP" "$AIB" "$(command -v jq)" "$(command -v jq)" > "$TMP/bin/jq"; chmod +x "$TMP/bin/jq"
got="$(PATH="$TMP/bin:$PATH" handed)"
[ ! -e "$TMP/armed" ] && [ "$(rec .result)" = '"fail"' ] && [ "$got" = "$line" ] && pass "a run published meanwhile: nothing is said about the older Check" \
    || fail "another run meanwhile: stub $([ -e "$TMP/armed" ] && echo "did not run" || echo ran), record $(rec .result), $got"
git checkout -q -- src/a.txt
# Nor do the caller's settings for git and perl change what is read. (--json: this very run's.)
now() { "$AIB" check run --session s1 --json -- true 2>/dev/null | jq -c .git; }
printf 'caf\303\251 \355\225\234\n' > src/utf8.txt; cp src/utf8.txt "src/$(printf '\355\225\234').txt"; git_now="$(now)"
[[ "$(jq -r .content <<<"$git_now")" =~ ^[0-9a-f]{64}$ ]] || fail "names and bytes beyond ASCII: $git_now"
for set in PERL_UNICODE=D PERLIO=:crlf PERLIO=:utf8; do
    got="$(export "$set"; now)"; [ -n "$got" ] && [ "$got" = "$git_now" ] && pass "the same id with $set" || fail "$set: $git_now, $got"
done
got="$(export GIT_DIR="$PWD/.git" GIT_WORK_TREE="$PWD/src"; now)"
[ "$(jq -c '[(.head | length), .content]' <<<"$got")" = '[40,null]' ] && pass "GIT_WORK_TREE of another folder: no content" || fail "work tree elsewhere: $got"
rm "src/$(printf '\355\225\234').txt" src/utf8.txt

# --- 4. Looking at the code runs no program that the repository names -----------------------------
prog() { printf '#!/bin/sh\necho ran >> "%s/ran"\n%s\n' "$TMP" "$2" > "$TMP/$1"; chmod +x "$TMP/$1"; }
prog monitor 'exit 1'; prog hook 'exit 0'; prog clean 'cat'
# A hook that the settings name (git 2.54 and later; an older git does not know it).
printf '#!/bin/sh\necho ran >> "%s/ran2"\n' "$TMP" > "$TMP/hook2"; chmod +x "$TMP/hook2"; git config hook.own.event post-index-change; git config hook.own.command "$TMP/hook2"
echo h > src/h.txt; git add src/h.txt; git reset -q; rm src/h.txt; [ -s "$TMP/ran2" ] || echo "(this git runs no hook from the settings: $(git --version))"
: > "$TMP/ran2"; echo changed > src/a.txt; run; handed >/dev/null
[ ! -s "$TMP/ran2" ] && pass "no hook that the settings name runs" || fail "a hook from the settings ran $(wc -l < "$TMP/ran2") times"
git config --remove-section hook.own; git checkout -q -- src/a.txt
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
    echo changed > src/a.txt; : > "$TMP/ran"; got="$(handed)"; [[ "$got" == *"$CHANGED)" ]] || { echo "handoff: ran $(wc -l < "$TMP/ran") times, $got"; exit 1; }
) > "$TMP/global.out" && pass "a filter in the user's own settings: compared as usual" || fail "global filter: $(cat "$TMP/global.out")"
rm .git/info/attributes
# A submodule: its commit is compared as in 1.18.0, also when it asks not to be looked at.
git checkout -q -- src/a.txt; git init -q "$TMP/sub"; (cd "$TMP/sub" && echo m > m && commit m)
git -c protocol.file.allow=always submodule add -q "$TMP/sub" sub 2>/dev/null; git config -f .gitmodules submodule.sub.ignore all; commit sub
run; line="$(jq -r .check_line sessions/.checks/runs/s1.json)"; [ "$(rec '[.git.dirty, .git.content]')" = '[false,null]' ] && [ "$(handed)" = "$line" ] || fail "submodule: $(rec .git) $(handed)"
git -C sub commit -q --allow-empty -m n; [ "$(handed)" = "$line (aib check run: $CHANGED)" ] && pass "a submodule at another commit: it says so" || fail "submodule moved: $(handed)"

# --- 5. Several barracks in one repository -------------------------------------------------------
mkdir -p "$TMP/mono"; cd "$TMP/mono" && git init -q .; barrack "$TMP/mono/one"; mkdir -p "$TMP/mono/two"; echo x > "$TMP/mono/two/y.txt"
(cd "$TMP/mono" && commit all); echo y > "$TMP/mono/two/y.txt"; run; line="$(jq -r .check_line sessions/.checks/runs/s1.json)"
[ "$(rec .git.dirty)" = false ] && (cd "$TMP/mono" && commit neighbour) && [ "$(handed)" = "$line" ] \
    && pass "a neighbour's changes are not this barrack's" || fail "neighbour: $(rec .git) / $(handed)"
exit "$FAILED"
