#!/usr/bin/env bash
# 1.20 `aib git auto`: what a run writes down, and when it is tried again.
source "$(dirname "$0")/lib/git_auto.sh"
barrack busy; D="$TMP/busy"; auto set "$D" --commit 15m >/dev/null 2>&1; G="$HOME/.aib/git-auto"

# --- 9. written down, and tried again ---
auto run "$D" --commit >/dev/null 2>&1 || fail "run"
chmod 500 "$G/state"; out="$(auto run "$D" --commit --json 2>/dev/null)" && fail "a result that was not written down is a success"; chmod 700 "$G/state"
[ "$(jq -r .error <<<"$out")" = settings ] || fail "record: $out"
printf broken > "$TMP/new"; echo keep > "$TMP/index"; mkdir "$TMP/dir"
perl "$ROOT/scripts/git-auto-tools.pl" put-index "$TMP/dir" "$TMP/index" 2>/dev/null && fail "a read error replaced the index"; [ "$(cat "$TMP/index")" = keep ] || fail "the index was cut short"
# Before its time, held back, then free: the next tick does it, not the one a day later.
auto set "$D" --commit off >/dev/null 2>&1; auto set "$D" --commit 1d >/dev/null 2>&1; echo soon >> "$D/a.txt"; touch "$D/.git/MERGE_HEAD"
auto run "$D" --commit >/dev/null 2>&1; rm "$D/.git/MERGE_HEAD"; at="$(head_of "$D")"; tick 300; tick 300; [ "$(head_of "$D")" != "$at" ] || fail "a run that was held back waited for the interval"
# The same change again after it was gone is a new one.
export AIB_GIT_AUTO_SETTLE=2; echo same > "$D/s"; auto run "$D" --commit >/dev/null 2>&1; rm "$D/s"; auto run "$D" --commit >/dev/null 2>&1; sleep 3; echo same > "$D/s"
auto run "$D" --commit >/dev/null 2>&1; is "$D" .commit.reason settling "seen before it was gone"; export AIB_GIT_AUTO_SETTLE=0
pass "a result that cannot be written is an error; a read error keeps the index; held back is tried soon; a change that comes back is new"
