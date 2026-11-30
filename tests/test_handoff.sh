#!/usr/bin/env bash
# aib handoff: summary of a session + related evidence from the same barrack,
# previewed (snapshot) and then written to sessions/.handoff/ for the next agent.
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
AIB_BIN="${SCRIPT_DIR}/../bin/aib"
fail() { echo "FAIL: $1"; exit 1; }
pass() { echo "PASS: $1"; }

TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
export AIB_REGISTRY="$TMP/reg.json" AIB_NO_UPDATE_CHECK=1
BR="$TMP/barrack"; mkdir -p "$BR/wiki/topics" "$BR/sessions"
cd "$BR" || fail "cd"
touch agent.yaml
SID="claude-20261130-053224-7ead99d0"
cat > wiki/topics/remote.md <<'EOF'
# Remote Workflow

## Remote Control OAuth 만료 진단
- [2026-10-30] OAuth session expired → 재로그인

## 재단절 후 tmux 분리 복구 (2026-11-13)
- native CLI에서 tmux resume
- [2026-11-30] 로그인 대기 tmux에서 Login successful 후 RC active
EOF
printf -- '- [2026-05-08] 세션 카운트가 0으로 떨어짐\n' > wiki/topics/noise.md
printf -- '# Rules\n- [2026-11-13] 장시간 Remote Control은 임시 PTY에만 의존하지 않는다\n' > RULES.md
printf -- '- 리모트, 원격, remote control, rc\n- 끊김, 끊겼, 단절, 재단절\n' > wiki/Aliases.md
{
    printf '# Session: %s\n\n- **Status**: completed\n- **Task**: 리모트 세션 끊김 대응\n\n## Log\n<!-- Format hint -->\n' "$SID"
    for i in 1 2 3 4 5 6 7; do printf -- '- [0%s:00] 로그 %s — %s\n' "$i" "$i" "$(printf 'long body %.0s' $(seq 1 40))"; done
    printf '\n## Decisions\n- tmux 별도 socket 사용\n\n## Blockers\n- RC URL 미발급\n\n## Retries\n\n## Wiki Extractions\n- none\n'
} > "sessions/$SID.md"
printf '# Session\n- **Task**: (pending)\n\n## Log\n\n## Blockers\n' > sessions/claude-20261130-090000-aaaaaaaa.md

h() { "$AIB_BIN" handoff "$@"; }

out="$(h "$SID" --json 2>/dev/null)"; rc=$?
[ "$rc" = 0 ] || fail "preview exit $rc"
[ "$(printf '%s\n' "$out" | wc -l | tr -d ' ')" = 1 ] || fail "json must be one line"
echo "$out" | jq -e '.schema==1 and .source.id=="'"$SID"'" and .source.bytes>0 and (.summary.log|length)==5 and (.groups|length)>=1' >/dev/null \
    || fail "schema: $(echo "$out" | jq -c '{schema,source,logs:(.summary.log|length)}')"
echo "$out" | jq -e '(.preview_id|test("^[0-9]{8}-[0-9]{6}-[0-9]+-[0-9a-f]+$")) and (.default_picks|length)>=1 and (.summary_bytes|type)=="number"' >/dev/null \
    || fail "preview fields"
echo "$out" | jq -e 'all(.groups[].items[]; (.render_bytes|type)=="number")' >/dev/null || fail "render_bytes"
echo "$out" | jq -e '[.. | nulls] | length == 0' >/dev/null || fail "nulls in json"
pass "t_json_schema"
pass "t_json_single_line"

echo "$out" | jq -e '(.query|test("리모트 세션 끊김 대응")) and (.query|test("RC URL 미발급"))' >/dev/null || fail "default query: $(echo "$out" | jq .query)"
pass "t_default_query_from_task"

echo "$out" | jq -e 'all(.groups[]; .path != "sessions/'"$SID"'.md")' >/dev/null || fail "source session used as evidence"
pass "t_excludes_source"

echo "$out" | jq -e '.estimate.handoff_bytes < .estimate.current_bytes' >/dev/null || fail "estimate: $(echo "$out" | jq -c .estimate)"
pass "t_estimate"

q="$(h "$SID" --json --query "리모트 세션이 또 끊겼다" 2>/dev/null)"
echo "$q" | jq -e '.groups[0].path=="wiki/topics/remote.md"' >/dev/null || fail "query top group"
echo "$q" | jq -e '[.default_picks[] | select(startswith("wiki/topics/remote.md:"))] | length >= 2' >/dev/null \
    || fail "default picks should keep two dates of the top group: $(echo "$q" | jq -c .default_picks)"
pass "t_default_keeps_two_dates"

PID="$(echo "$q" | jq -r .preview_id)"
[ -f "sessions/.handoff/previews/$PID.json" ] || fail "snapshot missing"
[ "$(cat sessions/.handoff/.gitignore)" = "*" ] || fail "self-ignoring .gitignore"
w="$(h "$SID" --write --preview "$PID" --json 2>/dev/null)"; rc=$?
[ "$rc" = 0 ] || fail "write exit $rc: $w"
F="$(echo "$w" | jq -r .file)"
case "$F" in sessions/.handoff/"$SID"-*.md) ;; *) fail "file path: $F" ;; esac
[ -f "$F" ] || fail "handoff file not written"
grep -q "^## 관련 근거" "$F" && grep -q "^## 이전 세션 요약" "$F" || fail "file sections"
echo "$w" | jq -e '(.prompt|test("'"$F"'")) and (.prompt|test("sessions/'"$SID"'.md")) and .handoff_bytes > 0' >/dev/null || fail "write json: $w"
[ "$(wc -c < "$F" | tr -d ' ')" = "$(echo "$w" | jq .handoff_bytes)" ] || fail "handoff_bytes != file size"
tail -1 sessions/.handoff/log.jsonl | jq -e '.src=="'"$SID"'" and .preview_id=="'"$PID"'" and (.picked==.default_picks) and (.shown|length)>=(.picked|length) and .handoff_bytes>0 and (.aib_version|length)>0' >/dev/null \
    || fail "log: $(tail -1 sessions/.handoff/log.jsonl)"
grep -q '\[2026-11-30\] \[2026-11-30\]' "$F" && fail "date printed twice"
grep -q -- '- \[2026-11-13\] native CLI' "$F" || fail "heading date not prefixed: $(cat "$F")"
pass "t_write_from_preview"

first="$(echo "$q" | jq -r '.groups[0].items[0].id')"
w="$(h "$SID" --write --preview "$PID" --pick "$first" --add wiki/topics/noise.md --json 2>/dev/null)" || fail "pick/add exit"
F="$(echo "$w" | jq -r .file)"
[ "$(sed -n '/^## 관련 근거/,/^## /p' "$F" | grep -c '^- ')" = 1 ] || fail "one picked item expected: $(cat "$F")"
grep -A2 "^## 사용자가 추가한 근거" "$F" | grep -q "wiki/topics/noise.md" || fail "added section"
tail -1 sessions/.handoff/log.jsonl | jq -e '.picked==["'"$first"'"] and .added==["wiki/topics/noise.md"]' >/dev/null || fail "log pick/add"
w="$(h "$SID" --write --preview "$PID" --no-pick --json 2>/dev/null)" || fail "no-pick exit"
F="$(echo "$w" | jq -r .file)"
[ "$(sed -n '/^## 관련 근거/,/^## /p' "$F" | grep -c '^- \[')" = 0 ] || fail "no-pick still has evidence"
tail -1 sessions/.handoff/log.jsonl | jq -e '.picked==[]' >/dev/null || fail "log no-pick"
pass "t_pick_and_add"

h "$SID" --write --preview "$PID" --pick "wiki/topics/remote.md:999" >/dev/null 2>&1; [ $? = 1 ] || fail "unknown pick must exit 1"
pass "t_unknown_pick"

for bad in /etc/hosts ../x wiki/../../x missing.md; do
    h "$SID" --write --preview "$PID" --add "$bad" >/dev/null 2>&1; [ $? = 1 ] || fail "--add $bad must exit 1"
done
ln -s RULES.md link.md
h "$SID" --write --preview "$PID" --add link.md >/dev/null 2>&1; [ $? = 1 ] || fail "--add symlink must exit 1"
pass "t_add_rejects"

cp wiki/topics/remote.md "$TMP/remote.bak"
sed -i '' 's/OAuth session expired/OAuth token expired/' wiki/topics/remote.md
oauth="$(echo "$q" | jq -r '[.groups[].items[] | select(.text|test("OAuth"))][0].id')"
h "$SID" --write --preview "$PID" --pick "$oauth" >/dev/null 2>"$TMP/err"; rc=$?
[ "$rc" = 2 ] && grep -q stale_preview "$TMP/err" || fail "changed item must be stale_preview (rc=$rc)"
cp "$TMP/remote.bak" wiki/topics/remote.md
printf -- '- [09:00] later\n' >> "sessions/$SID.md"
h "$SID" --write --preview "$PID" >/dev/null 2>&1; [ $? = 2 ] || fail "changed source must be stale_preview"
pass "t_stale_preview"

w="$(h "$SID" --write --json 2>/dev/null)" || fail "write without preview"
[ -f "$(echo "$w" | jq -r .file)" ] || fail "fresh write file"
pass "t_write_without_preview"

h "../RULES" --json >/dev/null 2>"$TMP/err"; rc=$?
[ "$rc" = 1 ] && grep -qi "invalid session id" "$TMP/err" || fail "bad id rc=$rc"
pass "t_rejects_bad_id"
h "claude-20990101-0000" --json >/dev/null 2>&1; [ $? = 1 ] || fail "missing session"
pass "t_missing_session"
h "$SID" --write --preview "nope" >/dev/null 2>&1; [ $? = 1 ] || fail "bad preview id"
pass "t_bad_preview_id"

out="$(h claude-20261130-090000-aaaaaaaa --json 2>/dev/null)" || fail "pending exit"
echo "$out" | jq -e '.groups==[] and .default_picks==[] and .query==""' >/dev/null || fail "pending: $out"
out="$(h "$SID" --json --query '' 2>/dev/null)"
echo "$out" | jq -e '.groups==[]' >/dev/null || fail "empty --query must skip search"
pass "t_pending_task_no_query"

AIB_PERL=/nonexistent/perl h "$SID" --json >/dev/null 2>"$TMP/err"; rc=$?
[ "$rc" = 3 ] && [ -s "$TMP/err" ] || fail "ranker failure must exit 3 with a message (rc=$rc)"
pass "t_ranker_failure_is_loud"

touch -t 202601010000 sessions/.handoff/previews/"$PID".json
old_md="$(ls sessions/.handoff/*.md | head -1)"; touch -t 202601010000 "$old_md"
h --prune >/dev/null 2>&1 || fail "prune exit"
[ ! -f sessions/.handoff/previews/"$PID".json ] && [ ! -f "$old_md" ] || fail "prune did not remove old files"
[ -f sessions/.handoff/log.jsonl ] || fail "prune must keep the log"
pass "t_prune"

h --help | grep -q "aib handoff" || fail "help"
pass "t_help"

printf 'node_modules/\n' > .gitignore
AIB_LIVE_PID=$$ "$AIB_BIN" hook start claude >/dev/null 2>&1
grep -qx 'sessions/.handoff/' .gitignore || fail "hook start did not ignore sessions/.handoff/"
pass "t_gitignore"

mkdir -p "$TMP/plain" && cd "$TMP/plain" && h "$SID" >/dev/null 2>&1 && fail "outside barrack must fail"
pass "t_outside_barrack"
