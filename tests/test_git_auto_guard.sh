#!/usr/bin/env bash
# 1.20 `aib git auto`: what the user staged, sensitive files, work in progress, killed half way.
source "$(dirname "$0")/lib/git_auto.sh"

# --- 3. what the user staged ---------------------------------------------------------------------
mkdir -p "$TMP/mono/one/sessions" "$TMP/mono/[x]*" "$TMP/mono/x"; M="$TMP/mono"
for d in one '[x]*' x; do echo "name: x" > "$M/$d/agent.yaml"; echo 1 > "$M/$d/f"; done
git -C "$M" init -q; git -C "$M" add -A; git -C "$M" commit -qm first; register "$M/one"; register "$M/[x]*"
auto set "$M/one" --commit 15m >/dev/null 2>&1 || fail "set in a shared repository"
echo 2 > "$M/one/f"; echo 2 > "$M/x/f"; git -C "$M" add x/f; echo 3 > "$M/x/f"; echo new > "$M/x/new"; git -C "$M" add x/new
staged="$(git -C "$M" diff --cached)"; commit_twice
[ "$(git -C "$M" show --name-only --format= HEAD)" = one/f ] || fail "the commit has other files: $(git -C "$M" show --name-only --format= HEAD) $(auto status "$M/one" 2>&1)"
[ "$(git -C "$M" diff --cached)" = "$staged" ] || fail "what was staged elsewhere changed"
echo 4 > "$M/one/f"; echo mine > "$M/one/g"; git -C "$M" add one/g; at="$(head_of "$M")"; index="$(git -C "$M" ls-files -s)"; commit_twice
[ "$(head_of "$M")" = "$at" ] && [ "$(git -C "$M" ls-files -s)" = "$index" ] || fail "a staged file in the barrack was not left alone"
is "$M/one" '.commit.result + " " + .commit.reason' "blocked staged" "staged in the barrack"
git -C "$M" reset -q; auto set "$M/[x]*" --commit 15m >/dev/null 2>&1; echo 9 > "$M/[x]*/f"; auto set "$M/one" --commit off >/dev/null 2>&1; commit_twice
[ "$(git -C "$M" show --name-only --format= HEAD)" = '[x]*/f' ] || fail "a folder name was read as a pattern: $(git -C "$M" show --name-only --format= HEAD)"
git -C "$M" remote add origin "$TMP/mono.git"; git init -q --bare "$TMP/mono.git"; git -C "$M" push -q origin main
out="$(auto set "$M/one" --push 1h --json 2>/dev/null)" && fail "push of a shared branch without saying so"
[ "$(jq -r .error <<<"$out")" = whole_branch ] || fail "shared: $out"
auto set "$M/one" --push 1h --whole-branch >/dev/null 2>&1 || fail "--whole-branch"
[ "$(j "$M/one" '.repo.shared_with | length')" = 1 ] || fail "shared_with"
pass "staged elsewhere stays staged; staged in the barrack holds it back; names are literal; a shared branch needs --whole-branch"

# --- 4. sensitive files --------------------------------------------------------------------------
barrack safe; D="$TMP/safe"; auto set "$D" --commit 15m --push 15m >/dev/null 2>&1; at="$(head_of "$D")"
secret="ghp_$(printf 'aB3%.0s' 1 2 3 4 5 6 7 8 9 10 11 12)"
echo K=1 > "$D/.env"; echo fine > "$D/b.txt"; commit_twice
[ "$(head_of "$D")" = "$at" ] || fail "committed next to a .env"
is "$D" '.commit.reason + " " + .commit.files[0]' "sensitive .env (env-file)" "env"
rm "$D/.env"; echo "token $secret" > "$D/b.txt"; commit_twice
[ "$(head_of "$D")" = "$at" ] || fail "committed a token"; is "$D" '.commit.files[0]' "b.txt (github-token)" "token"
grep -rq "$secret" "$HOME/.aib" && fail "the token itself was written down"
echo K= > "$D/.env.example"; echo fine > "$D/b.txt"; commit_twice; [ "$(head_of "$D" HEAD~1)" = "$at" ] || fail ".env.example: $(auto status "$D" 2>&1)"
echo "$secret" > "$D/c"; git -C "$D" add c; git -C "$D" commit -qm c; git -C "$D" rm -q c; git -C "$D" commit -qm "gone again"
r="$(head_of "$TMP/safe.git" main)"; tick 9000; [ "$(head_of "$TMP/safe.git" main)" = "$r" ] || fail "pushed a token that a later commit removed"
is "$D" '.push.reason + " " + .push.files[0]' "sensitive c (github-token)" "history"
pass "a sensitive file stops the whole commit, and the push of any commit that had it; the value is written nowhere"

# --- 6. work in progress, another branch, hooks, git's lock ------------------------------------------
barrack busy; D="$TMP/busy"; auto set "$D" --commit 15m >/dev/null 2>&1; echo 2 >> "$D/a.txt"; at="$(head_of "$D")"
no() { commit_twice; [ "$(head_of "$D" main)" = "$at" ] || fail "committed: $1"; is "$D" .commit.reason "$1" "$2"; }
touch "$D/.git/MERGE_HEAD"; no operation "merge"; rm "$D/.git/MERGE_HEAD"
touch "$D/.git/index.lock"; no index_locked "git at work"; [ -e "$D/.git/index.lock" ] || fail "removed a lock of somebody else"; rm "$D/.git/index.lock"
git -C "$D" switch -qc side; no branch_changed "other branch"; [ "$(head_of "$D" side)" = "$at" ] || fail "committed on another branch"; git -C "$D" switch -q main
printf '#!/bin/sh\ntouch %s/ran\n' "$TMP" > "$D/.git/hooks/pre-commit"; chmod +x "$D/.git/hooks/pre-commit"; no hooks "hook"; rm "$D/.git/hooks/pre-commit"
git -C "$D" config filter.f.clean "touch $TMP/ran; cat"; echo '*.txt filter=f' > "$D/.gitattributes"; no filter "filter"; rm "$D/.gitattributes"
git -C "$D" config commit.gpgsign true; no signing "signing"; git -C "$D" config --unset commit.gpgsign
[ ! -e "$TMP/ran" ] || fail "a hook or filter ran"
mkdir -p "$D/inner"; git -C "$D/inner" init -q; git -C "$D/inner" commit -q --allow-empty -m i; no nested_repo "nested"; rm -rf "$D/inner"
echo a > "$D/young"; export AIB_GIT_AUTO_SETTLE=120; no settling "still changing"
jq '.seen.at -= 200' "$HOME"/.aib/git-auto/state/"$(printf %s "$D" | shasum -a 256 | cut -c1-24)".json > "$TMP/s" && cp "$TMP/s" "$HOME"/.aib/git-auto/state/"$(printf %s "$D" | shasum -a 256 | cut -c1-24)".json
echo log >> "$D/sessions/s.md"; tick; [ "$(head_of "$D")" != "$at" ] || fail "a session record that goes on held the commit back"; export AIB_GIT_AUTO_SETTLE=0
pass "merge, git's lock, another branch, hook, filter, signing, inner repository and a fresh change hold it back"
