#!/usr/bin/env bash
# 1.20 `aib git auto`: a remote that is missing, ahead or another one, and WatchTower.
source "$(dirname "$0")/lib/git_auto.sh"

# --- 5. no remote, a wrong one, a remote ahead ----------------------------------------------------
barrack solo alone; D="$TMP/solo"
[ "$(auto set "$D" --push 1h --json 2>/dev/null | jq -r .error)" = no_remote ] || fail "push without a remote"
git init -q --bare "$TMP/empty.git"; git -C "$D" remote add origin "$TMP/empty.git"
[ "$(auto set "$D" --push 1h --json 2>/dev/null | jq -r .error)" = remote_branch_missing ] || fail "first push"
git -C "$D" remote set-url origin "https://u:hunter2secret@example.invalid/x.git"; out="$(auto set "$D" --push 1h --json 2>/dev/null)"
[ "$(jq -r .error <<<"$out")" = url_credentials ] && ! grep -q hunter2secret <<<"$out" || fail "a password in the URL: $out"
is "$D" .push.state off "a refused push is off"
barrack gone; D="$TMP/gone"
[ "$(auto set "$D" --push 1h --expect-url "$TMP/shown.git" --json 2>/dev/null | jq -r .error)" = remote_changed ] || fail "another address than the one shown"
[ "$(auto set "$D" --push 1h --expect-branch shown --json 2>/dev/null | jq -r .error)" = branch_changed ] || fail "another branch than the one shown"
auto set "$D" --push 1h --expect-url "$TMP/gone.git" --expect-branch main >/dev/null 2>&1 || fail "expected and so"; git -C "$D" commit -q --allow-empty -m x; mv "$TMP/gone.git" "$TMP/away.git"
tick; [ "$(j "$D" .push.result)" != pushed ] || fail "pushed to nowhere"; [ "$(j "$D" .push.since)" != null ] || fail "no time of the failure"
mv "$TMP/away.git" "$TMP/gone.git"; auto run "$D" --push >/dev/null 2>&1; is "$D" .push.result pushed "back again"
git clone -q "$TMP/gone.git" "$TMP/other"; git -C "$TMP/other" commit -q --allow-empty -m theirs; git -C "$TMP/other" push -q; r="$(head_of "$TMP/gone.git" main)"
git -C "$D" commit -q --allow-empty -m ours; tick 9999; [ "$(head_of "$TMP/gone.git" main)" = "$r" ] || fail "overwrote the remote"
is "$D" .push.reason remote_ahead "remote ahead"; git -C "$D" fetch -q; tick 9999; is "$D" .push.reason diverged "diverged"
git init -q --bare "$TMP/evil.git"; git -C "$D" push -q "$TMP/evil.git" main~1:refs/heads/main; git -C "$D" remote set-url origin "$TMP/evil.git"; r="$(head_of "$TMP/evil.git" main)"
tick 9999; [ "$(head_of "$TMP/evil.git" main)" = "$r" ] || fail "pushed to another address than agreed"; is "$D" '.push.state + " " + .push.reason' "reconfirm remote_changed" "changed address"
auto set "$D" --push off >/dev/null 2>&1; rm -rf "$TMP/evil.git"; is "$D" .push.state off "off without a remote"
pass "no remote, no branch there, a password in the URL: refused; lost, ahead, diverged or moved: nothing is sent"

barrack both; auto set "$TMP/both" --commit 1h --push 1h >/dev/null 2>&1 || fail "set both"
# --- 8. WatchTower ------------------------------------------------------------------------------------
D="$TMP/both"; O="$AIBWT_HOME/occupancy"; wt() { mkdir -p "$O"; jq -nc --arg f "$1" --arg p "$2" --argjson e "$3" '{schema:1,task:"t",folder:$f,phase:$p,ended_at:$e}' > "$O/t.json"; }
at="$(head_of "$D")"; echo 3 >> "$D/a.txt"; wt "$D" waiting null; commit_twice; [ "$(head_of "$D")" = "$at" ] || fail "committed a task's half-changed files"
is "$D" .commit.reason wt_busy "waiting task"
wt "$D" done "$(date +%s)"; commit_twice; [ "$(head_of "$D")" != "$at" ] || fail "a finished task still holds the commit back: $(auto status "$D" 2>&1)"
[ "$(head_of "$D.git" main)" = "$at" ] && is "$D" .push.reason wt_unreviewed "unseen result" || fail "pushed a result nobody looked at"
AIBWT_TASK_ID=t auto ack "$D" >/dev/null 2>&1 && fail "a task acknowledged itself"
AIBWT_TASK_ID=t auto set "$D" --push 15m >/dev/null 2>&1 && fail "a task changed an interval"
auto ack "$D" >/dev/null 2>&1 || fail ack; tick 9999; [ "$(head_of "$D.git" main)" = "$(head_of "$D")" ] || fail "not pushed after ack: $(auto status "$D" 2>&1)"
echo '{' > "$O/t.json"; echo 4 >> "$D/a.txt"; tick 99999; is "$D" .commit.reason wt_unknown "unreadable"
rm -rf "$O"; mkdir -p "$AIBWT_HOME/tasks/1"; tick 99999; is "$D" .commit.reason wt_unknown "an older WatchTower"; rm -rf "$AIBWT_HOME"
pass "a WatchTower task holds commits back while it has the folder, and pushes until its result was looked at"
