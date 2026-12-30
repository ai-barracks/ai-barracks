#!/usr/bin/env bash
# 1.20 `aib git auto`: the four combinations, changing and switching off, settings and the schedule.
source "$(dirname "$0")/lib/git_auto.sh"

# --- 1. off by default; the four combinations -----------------------------------------------
for c in none commit push both; do barrack "$c"; echo two >> "$TMP/$c/a.txt"; done
is "$TMP/none" '[.commit.every, .push.every, .commit.state, .push.state] | map(tostring) | join(" ")' "null null off off" "default"
[ ! -e "$HOME/.aib/git-auto.json" ] || fail "status wrote a setting"
echo mine > "$TMP/push/own.txt"; git -C "$TMP/push" add own.txt; git -C "$TMP/push" commit -qm "by hand" -- own.txt
auto set "$TMP/commit" --commit 1h >/dev/null 2>&1 || fail "set commit"
auto set "$TMP/push" --push 1h >/dev/null 2>&1 || fail "set push"
auto set "$TMP/both" --commit 1h --push 1h >/dev/null 2>&1 || fail "set both"
[ "$(perl -e 'printf "%o", (stat shift)[2] & 0777' "$HOME/.aib/git-auto.json")" = 600 ] || fail "settings are not private"
for c in none commit push both; do eval "b_$c=$(head_of "$TMP/$c") r_$c=$(head_of "$TMP/$c.git" main)"; done
tick 60; [ "$(head_of "$TMP/commit")" = "$b_commit" ] || fail "committed before an interval had passed"
commit_twice
[ "$(head_of "$TMP/none")" = "$b_none" ] && [ "$(head_of "$TMP/none.git" main)" = "$r_none" ] || fail "neither set, something moved"
[ "$(head_of "$TMP/commit" HEAD~1)" = "$b_commit" ] && [ "$(head_of "$TMP/commit.git" main)" = "$r_commit" ] || fail "commit alone: $(auto status "$TMP/commit" 2>&1)"
[ -z "$(git -C "$TMP/commit" status --porcelain)" ] || fail "not clean after the commit: $(git -C "$TMP/commit" status --porcelain)"
[ "$(head_of "$TMP/push")" = "$b_push" ] && [ "$(head_of "$TMP/push.git" main)" = "$b_push" ] || fail "push alone: $(auto status "$TMP/push" 2>&1)"
[ "$(git -C "$TMP/push" status --porcelain)" = " M a.txt" ] || fail "push alone touched the work tree"
[ "$(head_of "$TMP/both" HEAD~1)" = "$b_both" ] && [ "$(head_of "$TMP/both.git" main)" = "$(head_of "$TMP/both")" ] || fail "both: $(auto status "$TMP/both" 2>&1)"
[ "$(git -C "$TMP/both" rev-parse origin/main)" = "$(head_of "$TMP/both")" ] || fail "the tracking branch was not updated"
is "$TMP/both" '.commit.result + " " + .push.result' "committed pushed" "both"
pass "off by default; none, commit only, push only and both do just that, after the interval"

# --- 2. change, off, no change, nothing twice --------------------------------------------------
D="$TMP/commit"; at="$(head_of "$D")"
tick 9000; tick 9000; [ "$(head_of "$D")" = "$at" ] || fail "a commit without a change"
is "$D" .commit.result no_changes "nothing to do"
auto set "$D" --commit 1d >/dev/null 2>&1; is "$D" .commit.every 1d "changed interval"; is "$D" .push.every null "push stayed off"
echo x >> "$D/a.txt"; tick 9000; tick 9000; [ "$(head_of "$D")" = "$at" ] || fail "the new interval is not used"
auto set "$D" --commit off >/dev/null 2>&1; is "$D" .commit.state off "off"
tick 999999; tick 999999; [ "$(head_of "$D")" = "$at" ] || fail "committed while off"
jq -e --arg d "$D" '.barracks | has($d) | not' "$HOME/.aib/git-auto.json" >/dev/null || fail "off left a setting"
auto set "$D" --commit 5m >/dev/null 2>&1; [ $? -eq 2 ] || fail "an unknown interval was taken"
auto set "$D" --commit 15m >/dev/null 2>&1; tick
pids=(); for i in 1 2 3 4 5; do AIB_GIT_AUTO_NOW=$((NOW + HOUR)) auto tick & pids+=($!); done; for p in "${pids[@]}"; do wait "$p"; done
[ "$(git -C "$D" rev-list --count "$at..HEAD")" = 1 ] || fail "five ticks at once made $(git -C "$D" rev-list --count "$at..HEAD") commits"
pass "interval changed and switched off; no empty commit; ticks at the same time commit once"

# --- 9. settings, schedule, removal --------------------------------------------------------------------
chmod 666 "$HOME/.aib/git-auto.json"; auto status "$TMP/both" >/dev/null 2>&1 && fail "settings anybody can write were used"; chmod 600 "$HOME/.aib/git-auto.json"
rm -rf "$TMP/none/.git"; git -C "$TMP/none" init -q; auto set "$TMP/both" --commit 1h >/dev/null 2>&1
mv "$TMP/both/.git" "$TMP/old.git"; git clone -q --bare "$TMP/both.git" "$TMP/both/.git"; git -C "$TMP/both" config core.bare false
is "$TMP/both" .commit.state reconfirm "another repository at the same path"
grep -q bootstrap "$TMP/launchctl.log" && fail "set installed the schedule"
is "$TMP/push" '.schedule | [.installed, .active] | map(tostring) | join(" ")' "false false" "no schedule"
auto schedule install >/dev/null 2>&1 && auto schedule install >/dev/null 2>&1 || fail "schedule install"
[ "$(grep -c bootstrap "$TMP/launchctl.log")" = 1 ] || fail "installed twice"
P="$HOME/Library/LaunchAgents/com.aibarracks.git-auto.plist"; plutil -lint "$P" >/dev/null 2>&1 || ! command -v plutil >/dev/null || fail "plist"
grep -q '<integer>300</integer>' "$P" || fail "interval of the job"
is "$TMP/push" .schedule.active true "schedule"
auto schedule uninstall >/dev/null 2>&1; [ ! -e "$P" ] && is "$TMP/push" .push.every 1h "uninstall keeps the settings"
grep -q "^enable " "$TMP/launchctl.log" || fail "a job that was disabled is not enabled again"
echo '{' > "$TMP/bad"; cp "$HOME/.aib/git-auto.json" "$TMP/good"; cat "$TMP/bad" > "$HOME/.aib/git-auto.json"
out="$(auto status "$TMP/push" --json 2>/dev/null)" && fail "broken settings are fine"; [ "$(jq -r .error <<<"$out")" = settings ] || fail "broken settings: $out"
/bin/bash "$AIB" barracks remove "$TMP/push" >/dev/null 2>&1 && fail "removed, but the permission could not be"
jq -e --arg p "$TMP/push" 'any(.[]; .path == $p)' "$AIB_REGISTRY" >/dev/null || fail "unregistered with its permission left"
cat "$TMP/good" > "$HOME/.aib/git-auto.json"
# Registered again later: counted from now, not from then.
/bin/bash "$AIB" barracks remove "$TMP/commit" >/dev/null 2>&1 || fail "remove"; register "$TMP/commit"; at="$(head_of "$TMP/commit")"
auto set "$TMP/commit" --commit 1h >/dev/null 2>&1; echo again >> "$TMP/commit/a.txt"; tick 60; tick 60; [ "$(head_of "$TMP/commit")" = "$at" ] || fail "an old count went on"
/bin/bash "$AIB" barracks remove "$TMP/push" >/dev/null 2>&1; jq -e --arg d "$TMP/push" '.barracks | has($d) | not' "$HOME/.aib/git-auto.json" >/dev/null || fail "an unregistered barrack kept its permission"
pass "settings must be private; another repository needs a new yes; one schedule, installed only when asked; removal revokes"
