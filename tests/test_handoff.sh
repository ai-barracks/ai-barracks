#!/usr/bin/env bash
# aib handoff: summary of a session + related evidence from the same barrack,
# previewed (snapshot) and then written to sessions/.handoff/ for the next agent.
set -uo pipefail
export AIB_USAGE=off   # also when run alone: nothing into the real ~/.aib/usage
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
echo "$q" | jq -e '.default_picks as $d | [.groups[].items[] | select(.id as $i | $d | index($i)) | select(.path=="wiki/topics/remote.md") | .date] | unique | length >= 2' >/dev/null \
    || fail "default picks of the top group must span two dates"
echo "$q" | jq -e '.default_picks as $d | ([.groups[].items[] | select(.id as $i | $d | index($i)) | .render_bytes] | add) <= 2048' >/dev/null || fail "budget"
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

# --- Codex review regressions (2026-11-30) ---
fresh_preview() { h "$SID" --json --query "${1:-리모트 세션이 또 끊겼다}" 2>/dev/null; }
cp "sessions/$SID.md" "$TMP/src.bak"

# Blockers: multi-line comments and fences are not bullets; continuation and nested bullets stay.
cat >> "sessions/$SID.md" <<'EOF2'
<!--
- hidden blocker
-->
```
- code sample
```
EOF2
python3 - "sessions/$SID.md" <<'PY'
import sys; p=sys.argv[1]; s=open(p).read()
s=s.replace("- RC URL 미발급\n","- RC URL 미발급\n  인증 대기 중\n  - 하위 메모\n",1); open(p,"w").write(s)
PY
b="$(fresh_preview | jq -c .summary.blockers)"
echo "$b" | grep -q "hidden\|code sample" && fail "comment/fence in blockers: $b"
echo "$b" | grep -q "인증 대기 중" && echo "$b" | grep -q "하위 메모" || fail "continuation/nested missing: $b"
printf '## Blockers\n<!-- 예: ``` 짝 없는 펜스\n-->\n- 실제 블로커\n' > sessions/claude-20261130-100000-bbbbbbbb.md
b2="$(h claude-20261130-100000-bbbbbbbb --json --query '' 2>/dev/null | jq -c .summary.blockers)"
[ "$b2" = '["실제 블로커"]' ] || fail "fence inside a comment swallowed a blocker: $b2"
rm sessions/claude-20261130-100000-bbbbbbbb.md
pass "t_summary_markdown"
cp "$TMP/src.bak" "sessions/$SID.md"

# 1.16.1: what the last session was held to goes along, and what it was allowed does not
# read as permission. "Do not send" used to be dropped while "사용자 승인" went through.
cat > sessions/claude-20261222-100000-cccccccc.md <<'EOF2'
# Session: claude-20261222-100000-cccccccc

- **Status**: completed
- **Task**: 보고서 초안
- **Done**: 초안만 쓴다. 보내지 않는다
- **Check**: `make check` | "출처" 대조 → 미실시

## Log
- [10:30] 사용자 승인(A~D) → A 완료
- **Done**: 로그 안의 가짜

## Decisions
EOF2
D=claude-20261222-100000-cccccccc
h "$D" --json --query '' 2>/dev/null | jq -e '.schema == 1 and .summary.done == "초안만 쓴다. 보내지 않는다"
    and .summary.check == "`make check` | \"출처\" 대조 → 미실시"' >/dev/null || fail "summary has no Done/Check: $(h "$D" --json --query '' 2>/dev/null | jq -c .summary)"
F="$(h "$D" --write --query '' --json 2>/dev/null | jq -r .file)"
grep -qxF -- '- Done: 초안만 쓴다. 보내지 않는다' "$F" && grep -qxF -- '- Check: `make check` | "출처" 대조 → 미실시' "$F" || fail "handoff file has no Done/Check: $(cat "$F")"
grep -n '이번 세션의 승인이 아니다' "$F" | head -1 | cut -d: -f1 > "$TMP/note"; grep -n '사용자 승인(A~D)' "$F" | head -1 | cut -d: -f1 > "$TMP/appr"
[ -s "$TMP/note" ] && [ "$(cat "$TMP/note")" -lt "$(cat "$TMP/appr")" ] || fail "past approvals carry no caution before them: $(cat "$F")"
for v in '(pending)' ''; do   # nothing written: no empty line
    sed -i.bak -e "s/^- \*\*Done\*\*: 초안.*/- **Done**: $v/" -e "s/^- \*\*Check\*\*: .make.*/- **Check**: $v/" "sessions/$D.md"
    F="$(h "$D" --write --query '' --json 2>/dev/null | jq -r .file)"
    ! grep -qE '^- (Done|Check):' "$F" || fail "an unwritten Done/Check was handed over ('$v'): $(cat "$F")"
    cp "sessions/$D.md.bak" "sessions/$D.md"
done
# A limit written under Done goes along; only the header's own fields count; a command
# in Check keeps its spaces.
cat > "sessions/$D.md" <<'EOF2'
# Session: claude-20261222-100000-cccccccc

- **Status**: completed
  - **Done**: 가짜 — Status 아래
- **Done**: 초안 작성
  - 발송 금지
- **Check**: `grep -F 'a  b' out` → 통과

## Log
- **Task**: 로그의 가짜 — 사용자 승인
EOF2
h "$D" --json --query '' 2>/dev/null | jq -e --arg c "\`grep -F 'a  b' out\` → 통과" '.summary.done == "초안 작성 — 발송 금지" and .summary.check == $c and .summary.task == ""' >/dev/null \
    || fail "header fields: $(h "$D" --json --query '' 2>/dev/null | jq -c .summary)"
rm -f "sessions/$D.md" "sessions/$D.md.bak"
pass "t_done_check_and_past_approvals"

# Parent context and long text reach the handoff file.
printf -- '- 테스트 환경에서만\n  - 원격 끊김 시 tmux 재시작 %s 운영 환경에서는 실행 금지\n' "$(printf '긴설명%.0s' $(seq 1 120))" > wiki/topics/nested.md
pv="$(fresh_preview "원격 끊김 tmux 재시작")"; npid="$(echo "$pv" | jq -r .preview_id)"
nid="$(echo "$pv" | jq -r '[.groups[].items[] | select(.path=="wiki/topics/nested.md")][0].id')"
F="$(h "$SID" --write --preview "$npid" --pick "$nid" --json 2>/dev/null | jq -r .file)"
grep -q "(상위: 테스트 환경에서만)" "$F" || fail "parent context missing: $(cat "$F")"
grep -q "운영 환경에서는 실행 금지" "$F" || fail "long bullet truncated"
printf -- '- 최상위 조건\n  - 중간 조건 A\n    - 깊은 원격 항목 tmux\n' > wiki/topics/deep.md
pv="$(fresh_preview "깊은 원격 항목 tmux")"; dpid="$(echo "$pv" | jq -r .preview_id)"
did="$(echo "$pv" | jq -r '[.groups[].items[] | select(.path=="wiki/topics/deep.md" and (.text|test("깊은")))][0].id')"
echo "$pv" | jq -e --arg i "$did" '[.groups[].items[] | select(.id==$i)][0].parent == "최상위 조건 > 중간 조건 A"' >/dev/null || fail "ancestor chain: $(echo "$pv" | jq -c --arg i "$did" '[.groups[].items[] | select(.id==$i)][0].parent')"
sed -i '' 's/중간 조건 A/중간 조건 B/' wiki/topics/deep.md
h "$SID" --write --preview "$dpid" --pick "$did" >/dev/null 2>&1; [ $? = 2 ] || fail "middle ancestor change must be stale"
rm wiki/topics/deep.md
pass "t_parent_and_long_text"

# Stale: a case-only change and a parent-only change are both changes.
pv="$(fresh_preview "원격 끊김 tmux 재시작")"; npid="$(echo "$pv" | jq -r .preview_id)"
sed -i '' 's/테스트 환경에서만/운영 환경에서만/' wiki/topics/nested.md
h "$SID" --write --preview "$npid" --pick "$nid" >/dev/null 2>&1; [ $? = 2 ] || fail "parent change must be stale"
pv="$(fresh_preview)"; npid="$(echo "$pv" | jq -r .preview_id)"
oid="$(echo "$pv" | jq -r '[.groups[].items[] | select(.text|test("OAuth"))][0].id')"
sed -i '' 's/OAuth session expired/oauth session expired/' wiki/topics/remote.md
h "$SID" --write --preview "$npid" --pick "$oid" >/dev/null 2>&1; [ $? = 2 ] || fail "case change must be stale"
cp "$TMP/remote.bak" wiki/topics/remote.md
pass "t_stale_case_and_parent"

# --write without --preview honours --query/--limit.
w="$(h "$SID" --write --query '' --json 2>/dev/null)" || fail "fresh write with empty query"
grep -q -- "- (없음)" "$(echo "$w" | jq -r .file)" || fail "--query '' must skip the search on write"
tail -1 sessions/.handoff/log.jsonl | jq -e '.shown == [] and .query == ""' >/dev/null || fail "log of empty-query write"
pass "t_write_fresh_options"

# Intermediate symlink in --add.
mkdir -p "$TMP/outside" && printf 'secret\n' > "$TMP/outside/secret.md" && ln -s "$TMP/outside" outside
h "$SID" --write --add outside/secret.md >/dev/null 2>&1; [ $? = 1 ] || fail "--add through a symlinked dir must fail"
rm outside
pass "t_add_intermediate_symlink"

# A stale lock whose owner is gone is taken over; a live owner blocks.
mkdir -p sessions/.handoff/.lock && echo 999999 > sessions/.handoff/.lock/pid
h "$SID" --write --json >/dev/null 2>&1 || fail "dead-owner lock not taken over"
[ ! -d sessions/.handoff/.lock ] || fail "lock left behind"
mkdir -p sessions/.handoff/.lock && touch -t 202601010000 sessions/.handoff/.lock
h "$SID" --write --json >/dev/null 2>&1 || fail "orphan lock without pid not taken over"
mkdir -p "$TMP/extlock" && echo 999999 > "$TMP/extlock/pid" && ln -s "$TMP/extlock" sessions/.handoff/.lock
h "$SID" --write >/dev/null 2>&1; [ $? = 1 ] && [ -f "$TMP/extlock/pid" ] || fail "symlinked lock must be refused and its target kept"
rm sessions/.handoff/.lock
pass "t_lock_dead_owner"

# TTL is enforced when loading a preview.
pv="$(fresh_preview)"; npid="$(echo "$pv" | jq -r .preview_id)"
touch -t 202601010000 "sessions/.handoff/previews/$npid.json"
h "$SID" --write --preview "$npid" >/dev/null 2>"$TMP/err"; rc=$?
[ "$rc" = 1 ] && grep -q "older than 7 days" "$TMP/err" || fail "expired preview must fail (rc=$rc)"
pass "t_preview_ttl"

# Never write through symlinks; a failed preview save is a failure, not JSON.
mv sessions/.handoff "$TMP/handoff.real"; mkdir -p "$TMP/elsewhere"; ln -s "$TMP/elsewhere" sessions/.handoff
out="$(h "$SID" --json 2>/dev/null)"; rc=$?
[ "$rc" = 1 ] && [ -z "$out" ] && [ -z "$(ls -A "$TMP/elsewhere")" ] || fail "symlinked .handoff: rc=$rc out=${out:0:40}"
rm sessions/.handoff; printf 'x' > sessions/.handoff
out="$(h "$SID" --json 2>/dev/null)"; rc=$?
[ "$rc" = 1 ] && [ -z "$out" ] || fail "unwritable .handoff must fail without JSON (rc=$rc)"
rm sessions/.handoff; mv "$TMP/handoff.real" sessions/.handoff
ln -s "$TMP/elsewhere/log" sessions/.handoff/log.jsonl.tmp-target 2>/dev/null; mv sessions/.handoff/log.jsonl "$TMP/log.bak"
ln -s "$TMP/elsewhere/log" sessions/.handoff/log.jsonl
h "$SID" --write >/dev/null 2>&1; [ $? = 1 ] && [ ! -e "$TMP/elsewhere/log" ] || fail "symlinked log.jsonl must be refused"
rm -f sessions/.handoff/log.jsonl sessions/.handoff/log.jsonl.tmp-target; mv "$TMP/log.bak" sessions/.handoff/log.jsonl
pass "t_no_symlink_writes"

printf 'node_modules/\n' > .gitignore
AIB_LIVE_PID=$$ "$AIB_BIN" hook start claude >/dev/null 2>&1
grep -qx 'sessions/.handoff/' .gitignore || fail "hook start did not ignore sessions/.handoff/"
pass "t_gitignore"

mkdir -p "$TMP/plain" && cd "$TMP/plain" && h "$SID" >/dev/null 2>&1 && fail "outside barrack must fail"
pass "t_outside_barrack"
