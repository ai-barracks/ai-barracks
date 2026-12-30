#!/usr/bin/env bash
# 1.20 `aib git auto`: a run that is killed half way.
source "$(dirname "$0")/lib/git_auto.sh"
barrack busy; D="$TMP/busy"; auto set "$D" --commit 15m >/dev/null 2>&1; G="$HOME/.aib/git-auto"

# --- 7. killed half way ------------------------------------------------------------------------------
for when in before after; do
    at="$(head_of "$D")"; echo "$when" >> "$D/a.txt"; tick; AIB_GIT_AUTO_TEST_KILL=$when tick 2>/dev/null; [ -e "$D/.git/index.lock" ] || fail "$when: not killed inside"
    tick; [ ! -e "$D/.git/index.lock" ] || fail "$when: our lock stayed"; tick
    [ "$(git -C "$D" rev-list --count "$at..HEAD")" = 1 ] && [ -z "$(git -C "$D" status --porcelain)" ] || fail "$when: $(git -C "$D" status --porcelain) $(auto status "$D" 2>&1)"
done
pass "killed before or after the branch moved: the next tick finishes it, one commit, a clean index"

# --- 8. killed, and then switched off or moved on; what a run cannot write down --------------------------
for when in before after; do
    at="$(head_of "$D")"; echo "off $when" >> "$D/a.txt"; tick; AIB_GIT_AUTO_TEST_KILL=$when tick 2>/dev/null; [ -e "$D/.git/index.lock" ] || fail "off $when: not killed inside"
    if [ "$when" = before ]; then auto set "$D" --commit off >/dev/null 2>&1
    else jq '.barracks = {}' "$HOME/.aib/git-auto.json" > "$TMP/c" && cat "$TMP/c" > "$HOME/.aib/git-auto.json"; tick; fi
    [ ! -e "$D/.git/index.lock" ] && ! ls "$G"/journal-* >/dev/null 2>&1 || fail "off $when: git stays locked"
    git -C "$D" diff --cached --quiet || fail "off $when: the index is not what the branch has"
    auto set "$D" --commit 15m >/dev/null 2>&1; commit_twice
done
echo moved >> "$D/a.txt"; tick; AIB_GIT_AUTO_TEST_KILL=after tick 2>/dev/null; ours="$(head_of "$D")"
git -C "$D" update-ref refs/heads/main "$(git -C "$D" commit-tree -p "$ours" -m later "$ours^{tree}")"; tick
[ ! -e "$D/.git/index.lock" ] && [ -z "$(git -C "$D" status --porcelain)" ] || fail "moved on after the kill: $(git -C "$D" status --porcelain)"
echo gone >> "$D/a.txt"; tick; AIB_GIT_AUTO_TEST_KILL=after tick 2>/dev/null; mv "$D/.git/refs/heads/main" "$TMP/ref"; tick
[ -e "$D/.git/index.lock" ] && ls "$G"/journal-* >/dev/null 2>&1 || fail "gave the lock up without knowing where the branch is"
mv "$TMP/ref" "$D/.git/refs/heads/main"; tick; [ ! -e "$D/.git/index.lock" ] && [ -z "$(git -C "$D" status --porcelain)" ] || fail "not finished once it could be read"
pass "a commit that was cut off is finished also when it is off by now or the branch moved on; unreadable is not an answer"
