#!/usr/bin/env bash
# aib 1.18: `aib sessions log` stamps the time and appends one line to a section of this
# session's record. Sessions had been damaged by ad-hoc scripts and stamped with guessed
# times (2026-12). Nothing else in the file changes, lines written at the same moment all
# stay, and when it is not certain which session is meant nothing is written.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
AIB="$ROOT/bin/aib"
fail() { echo "FAIL: $1"; FAILED=1; }
pass() { echo "PASS: $1"; }
FAILED=0
TMP="$(mktemp -d)"; trap 'kill "$P" 2>/dev/null; rm -rf "$TMP"' EXIT
export HOME="$TMP/home" AIB_NO_UPDATE_CHECK=1 AIB_CODEX_HOOKS=0
unset MAP_SESSION_ID CODEX_SESSION_ID CLAUDE_CODE_SESSION_ID CLAUDECODE CLAUDE_ENV_FILE AIB_WRAPPER_SESSION_ID AIB_WRAPPER_ROOT AIB_LIVE_CLIENT AIB_LIVE_LSTART
mkdir -p "$HOME" "$TMP/b" "$TMP/bin"; cd "$TMP/b" || exit 1
touch agent.yaml
sleep 600 & P=$!
export AIB_LIVE_PID="$P"
T='[0-2][0-9]:[0-5][0-9]'
U1=11111111-1111-4111-8111-111111111111
U2=22222222-2222-4222-8222-222222222222

start() {  # <conversation>; prints the new session's ID
    printf '{"session_id":"%s","transcript_path":"","hook_event_name":"SessionStart","source":"startup"}' "$1" \
        | "$AIB" hook start claude 2>/dev/null | sed -n 's/^\[AIB SESSION\] Your session file: sessions\/\(.*\)\.md$/\1/p'
}
log() { "$AIB" sessions log "$@" > "$TMP/out" 2> "$TMP/err"; }
# lines <file> <section>: its body, without comments and blank lines.
lines() { awk -v h="## $2" '/^## / { on = ($0 == h); next } on && !/^<!--/ && NF' "$1"; }
refused() {  # <what> <word in the error> <file> <arguments>...
    local what="$1" word="$2" f="$3" before; shift 3
    before="$(shasum "$f")"
    if log "$@"; then fail "$what: was written"
    elif [ "$(shasum "$f")" != "$before" ]; then fail "$what: refused, but the file changed"
    elif ! grep -qi -- "$word" "$TMP/err"; then fail "$what: the error does not say '$word': $(cat "$TMP/err")"
    else pass "$what: refused, the file is as it was"; fi
}

# --- 1. One line in each section, and nothing else -------------------------------------------
S1="$(start "$U1")"; F="sessions/$S1.md"
[ -n "$S1" ] && [ -f "$F" ] || { echo "FAIL: no session to begin with"; exit 1; }
chmod 640 "$F"; cp "$F" "$TMP/before.md"
log --session "$S1" "요청 → 결과" && log --session "$S1" --section Decisions "결정 하나" \
    && log --session "$S1" --section Blockers "막힘" && log --session "$S1" --section Retries "실패 → 원인: x" || fail "append: $(cat "$TMP/err")"
[[ "$(lines "$F" Log)" =~ ^-\ \[$T\]\ 요청\ →\ 결과$ ]] && [ "$(lines "$F" Decisions)" = "- 결정 하나" ] && [ "$(lines "$F" Blockers)" = "- 막힘" ] \
    && [[ "$(lines "$F" Retries)" =~ ^-\ \[$T\]\ 실패\ →\ 원인:\ x$ ]] && pass "Log and Retries get the time, Decisions and Blockers a plain line" \
    || fail "lines: $(lines "$F" Log) / $(lines "$F" Decisions) / $(lines "$F" Blockers) / $(lines "$F" Retries)"
[ "$(diff "$TMP/before.md" "$F" | grep -c '^>')" = 4 ] && [ "$(diff "$TMP/before.md" "$F" | grep -c '^<')" = 0 ] \
    && pass "four lines more, no other change" || fail "diff: $(diff "$TMP/before.md" "$F")"
perl -e 'exit(((stat shift)[2] & 0777) == 0640 ? 0 : 1)' "$F" && pass "the file keeps its mode" || fail "the mode changed"
log --session "$S1" "둘째" && [ "$(lines "$F" Log | sed -n '2s/^- \[.....\] //p')" = "둘째" ] && grep -q "^- \[$T\] 둘째$" "$TMP/out" \
    && pass "after the last entry, and the line is shown" || fail "second line: $(lines "$F" Log); out: $(cat "$TMP/out")"
log --session "$S1" $'첫 줄\n  둘째 줄\r\n\n셋째  줄\n' && [ "$(lines "$F" Log | sed -n '3s/^- \[.....\] //p')" = "첫 줄 둘째 줄 셋째  줄" ] \
    && pass "line breaks become one space" || fail "folded: $(lines "$F" Log | sed -n 3p)"
log --session "$S1" -- '--dry-run은 $HOME `date` \n %s & 그대로' && [ "$(lines "$F" Log | sed -n '4s/^- \[.....\] //p')" = '--dry-run은 $HOME `date` \n %s & 그대로' ] \
    && pass "the text is taken as it is" || fail "special characters: $(lines "$F" Log | sed -n 4p)"

# --- 2. Bytes: no final newline, CRLF, bytes that are not UTF-8, an example in a code block ------
mk() { printf '# Session: %s\n\n- **Status**: active\n- **Task**: x\n\n' "$1"; }
{ mk raw; printf '## Log\n- [09:00] a\n  - 자세히 \377\376\n```md\n## Decisions\n- 예문\n```\n\n\n## Decisions\n- d'; } > sessions/raw.md
log --session raw "b" && log --session raw --section Decisions "e" || fail "raw: $(cat "$TMP/err")"
now="$(LC_ALL=C sed -n 's/^- \[\(..:..\)\] b$/\1/p' sessions/raw.md)"
{ mk raw; printf '## Log\n- [09:00] a\n  - 자세히 \377\376\n```md\n## Decisions\n- 예문\n```\n- [%s] b\n\n\n## Decisions\n- d\n- e' "$now"; } | cmp -s - sessions/raw.md \
    && pass "every other byte stays, a heading inside a code block is no section" || fail "raw bytes: $(cat -v sessions/raw.md)"
{ mk crlf; printf '## Log\n<!-- 안내 -->\n\n## Decisions\n'; } | perl -pe 's/\n/\r\n/' > sessions/crlf.md
log --session crlf "x" && [ "$(grep -c $'\r$' sessions/crlf.md)" = "$(wc -l < sessions/crlf.md | tr -d ' ')" ] && grep -q $'\\] x\r$' sessions/crlf.md \
    && pass "CRLF files keep their line ends" || fail "crlf: $(cat -v sessions/crlf.md) $(cat "$TMP/err")"
{ mk crlf2; printf '## Log\n```sh\n## Decisions\n```\n\n## Decisions\n- d\n'; } | perl -pe 's/\n/\r\n/' > sessions/crlf2.md; cp sessions/crlf2.md "$TMP/crlf2"
log --session crlf2 "x" && log --session crlf2 --section Decisions "e" && [ "$(diff "$TMP/crlf2" sessions/crlf2.md | grep -c '^>')" = 2 ] \
    && [ "$(sed -n '9,10p;14p' sessions/crlf2.md | tr -d '\r' | sed 's/\[..:..\]/[T]/' | tr '\n' '|')" = '```|- [T] x|- e|' ] \
    && pass "a code block in a CRLF file ends where it ends" || fail "crlf with a code block: $(cat -v sessions/crlf2.md) $(cat "$TMP/err")"

# --- 3. Not written ----------------------------------------------------------------------------
refused "an empty text" "text" "$F" --session "$S1" $' \n '
refused "two texts" "quotes" "$F" --session "$S1" 배포 완료
refused "an unknown section" "Log" "$F" --session "$S1" --section Notes "x"
refused "an unknown option" "option" "$F" --session "$S1" --sectoin Log "x"
refused "a text that opens a comment" "comment" "$F" --session "$S1" '여기부터 <!-- 숨김'
refused "a text that opens a code block" "code block" "$F" --session "$S1" --section Decisions '```sh'
refused "a comment that inline code seems to close" "comment" "$F" --session "$S1" '<!-- `-->`'
refused "text that is not UTF-8" "UTF-8" "$F" --session "$S1" $'\377\376'
refused "a session without a file" "no session file" "$F" --session claude-20990101-000000-aaaaaaaa "x"
refused "a path instead of an ID" "session ID" "$F" --session "../$S1" "x"
{ mk nosec; printf '## Log\n'; } > sessions/nosec.md
refused "a file without that section" "Retries" sessions/nosec.md --session nosec --section Retries "x"
{ mk twice; printf '## Log\n- a\n\n## Log\n- b\n'; } > sessions/twice.md
refused "a section that is there twice" "Log" sessions/twice.md --session twice "x"
{ mk open; printf '## Log\n```\n- a\n'; } > sessions/open.md
refused "a section with an open code block" "open" sessions/open.md --session open "x"
for st in completed interrupted; do
    mk "$st" | sed "s/: active/: $st/" > "sessions/$st.md"; printf '## Log\n' >> "sessions/$st.md"
    refused "a session that is $st" "$st" "sessions/$st.md" --session "$st" "x"
done
{ mk sealed; printf '## Log\n'; } > sessions/sealed.md
mkdir -p sessions/.seals; shasum -a 256 sessions/sealed.md > sessions/.seals/sealed.sha256
refused "a sealed file that says active" "seal" sessions/sealed.md --session sealed "x"
ln -s "$PWD/$F" sessions/link.md
refused "a link" "no session file" "$F" --session link "x"
( cd "$TMP" && "$AIB" sessions log --session "$S1" x >/dev/null 2>&1 ) && fail "outside a barrack" || pass "outside a barrack: refused"

# --- 4. Which session: --session, MAP_SESSION_ID, this process -----------------------------------
n() { lines "sessions/$1.md" Log | grep -c -- "$2"; }
log "내 프로세스" && [ "$(n "$S1" '내 프로세스')" = 1 ] && pass "without an ID: the session of this Claude process" || fail "own process: $(cat "$TMP/err")"
S2="$(start "$U2")"                       # a second conversation in the same process (claude rc)
[ "$S2" != "$S1" ] && [ -f "sessions/$S2.md" ] || fail "no second session"
refused "two conversations in one process and nothing says which" "--session" "sessions/$S2.md" "어느 쪽"
[ "$(n "$S1" '어느 쪽')" = 0 ] || fail "it went to the first one"
CLAUDE_CODE_SESSION_ID="$U1" log "대화 하나" && [ "$(n "$S1" '대화 하나')" = 1 ] && [ "$(n "$S2" '대화 하나')" = 0 ] \
    && pass "the conversation tells them apart" || fail "by conversation: $(cat "$TMP/err")"
MAP_SESSION_ID="$S2" log "지도" && [ "$(n "$S2" '지도')" = 1 ] && pass "MAP_SESSION_ID" || fail "MAP_SESSION_ID: $(cat "$TMP/err")"
MAP_SESSION_ID="$S2" log --session "$S1" "직접" && [ "$(n "$S1" '직접')" = 1 ] && [ "$(n "$S2" '직접')" = 0 ] \
    && pass "--session goes before MAP_SESSION_ID" || fail "--session: $(cat "$TMP/err")"
# A session of aib 1.17.0 or older has no conversation on record: it may be the one that asks.
AIB_LIVE_PID=$$; export AIB_LIVE_PID
OLD="$(start "")"; NEW="$(start "$U1")"
[ -n "$OLD" ] && [ -n "$NEW" ] && [ "$(jq -r '.conversation // "none"' "sessions/.live/$OLD.status")" = none ] || fail "the fixture needs a session without a conversation"
refused "beside an older session without a conversation, and nothing says which" "--session" "sessions/$NEW.md" "옛 세션"
CLAUDE_CODE_SESSION_ID="$U1" log "새 대화" && [ "$(n "$NEW" '새 대화')" = 1 ] && pass "its own conversation still says which" || fail "conversation beside an older session: $(cat "$TMP/err")"
CLAUDE_CODE_SESSION_ID="$U2" refused "a conversation that is not on record" "--session" "sessions/$NEW.md" "x"
jq '.event = "SessionEnd"' "sessions/.live/$OLD.status" > "$TMP/st" && cp "$TMP/st" "sessions/.live/$OLD.status"
log "혼자" && [ "$(n "$NEW" '혼자')" = 1 ] && pass "once the older one has ended it is clear again" || fail "after the older one ended: $(cat "$TMP/err")"
# The other way round: the one without a conversation started last, so the process names it.
OLD="$(start "")"; [ -n "$OLD" ] && [ "$OLD" != "$NEW" ] || fail "the fixture needs a second session"
refused "a session without a conversation beside one that has one" "--session" "sessions/$OLD.md" "거꾸로"
CLAUDE_CODE_SESSION_ID="$U1" log "아는 대화" && [ "$(n "$NEW" '아는 대화')" = 1 ] && pass "the conversation still finds its own" || fail "conversation, older session last: $(cat "$TMP/err")"
jq '.event = "SessionEnd"' "sessions/.live/$NEW.status" > "$TMP/st" && cp "$TMP/st" "sessions/.live/$NEW.status"
log "남은 하나" && [ "$(n "$OLD" '남은 하나')" = 1 ] && pass "alone in its process it is certain without a conversation" || fail "alone: $(cat "$TMP/err")"
AIB_LIVE_PID="$P"
echo "$S1" > sessions/.active
MAP_SESSION_ID=claude-20990101-000000-aaaaaaaa refused "MAP_SESSION_ID without a file here" "no session file" "$F" "x"
AIB_LIVE_PID=1 refused "another process, .active or not" "--session" "$F" "x"
MAP_SESSION_ID=codex-20990101-000000-aaaaaaaa refused "MAP_SESSION_ID of another client" "MAP_SESSION_ID" "$F" "x"
# Codex: a shared server hands every session the MAP_SESSION_ID of the one that started it.
own="codex-native-$(printf %s cdx-1 | shasum -a 256 | cut -d' ' -f1)"
{ mk "$own"; printf '## Log\n'; } > "sessions/$own.md"; { mk codex-server; printf '## Log\n'; } > sessions/codex-server.md
export AIB_LIVE_CLIENT=codex MAP_SESSION_ID=codex-server
CODEX_SESSION_ID=cdx-1 log "코덱스" && [ "$(n "$own" 코덱스)" = 1 ] && [ "$(n codex-server 코덱스)" = 0 ] \
    && pass "Codex: its own session, not the server's" || fail "Codex: $(cat "$TMP/err")"
CODEX_SESSION_ID=cdx-unknown refused "a Codex session nobody knows" "--session" sessions/codex-server.md "x"
log "옛 코덱스" && [ "$(n codex-server '옛 코덱스')" = 1 ] && pass "Codex without its own ID: MAP_SESSION_ID" || fail "older Codex: $(cat "$TMP/err")"
unset AIB_LIVE_CLIENT MAP_SESSION_ID

# --- 5. At the same moment -------------------------------------------------------------------------
pids=""; for i in $(seq 1 20); do "$AIB" sessions log --session "$S2" "동시 $i 끝" >/dev/null 2>>"$TMP/many.err" & pids="$pids $!"; done
bad=0; for p in $pids; do wait "$p" || bad=$((bad + 1)); done
once=0; for i in $(seq 1 20); do [ "$(grep -c "\] 동시 $i 끝\$" "sessions/$S2.md")" = 1 ] && once=$((once + 1)); done
[ "$bad" = 0 ] && [ "$once" = 20 ] && [ "$(n "$S2" 동시)" = 20 ] && pass "20 at once: 20 lines, each once" || fail "20 at once: $bad failed, $once of 20 once; $(head -2 "$TMP/many.err")"
[ -z "$(find sessions -name '.records-*' -o -name "$S2.md.*")" ] && pass "no temporary file is left" || fail "left: $(find sessions -name '.records-*' -o -name "$S2.md.*")"
# The agent edits the file while aib works on its copy: the edit stays, and so does the line.
# Nobody else may read the copies meanwhile, whatever the umask.
cat > "$TMP/bin/awk" <<SH
#!/bin/sh
case "\$*" in *.live/.*/snap*) copied=1 ;; *) copied=0 ;; esac
if [ "\$copied" = 1 ] && [ -e "$TMP/edit-now" ]; then rm "$TMP/edit-now"; sed 's/^- \*\*Task\*\*: .*/- **Task**: 방금 고침/' "$PWD/sessions/$S2.md" > "$TMP/edited"; cat "$TMP/edited" > "$PWD/sessions/$S2.md"; fi
exec /usr/bin/awk "\$@"
SH
cat > "$TMP/bin/cp" <<SH
#!/bin/sh
find "$PWD/sessions/.live" -path '*/.live/.*/*' -type f \( -perm -040 -o -perm -004 \) >> "$TMP/open"
exec /bin/cp "\$@"
SH
chmod +x "$TMP/bin/awk" "$TMP/bin/cp"; touch "$TMP/edit-now"; : > "$TMP/open"; chmod 600 "sessions/$S2.md"
umask 022
PATH="$TMP/bin:$PATH" log --session "$S2" "편집과 함께" && [ ! -e "$TMP/edit-now" ] && grep -q '^- \*\*Task\*\*: 방금 고침$' "sessions/$S2.md" && [ "$(n "$S2" '편집과 함께')" = 1 ] \
    && pass "an edit in between is kept" || fail "edit in between: $(grep Task "sessions/$S2.md") / $(n "$S2" '편집과 함께') / $(cat "$TMP/err")"
[ ! -s "$TMP/open" ] && perl -e 'exit(((stat shift)[2] & 0777) == 0600 ? 0 : 1)' "sessions/$S2.md" && pass "a private record has no copy that others can read" || fail "others could read $(sort -u "$TMP/open")"
# `aib check run` writes the Check line of the same file.
pids=""; for i in $(seq 1 6); do "$AIB" sessions log --session "$S2" "확인 곁 $i" >/dev/null 2>&1 & pids="$pids $!"; "$AIB" check run --session "$S2" -- true >/dev/null 2>&1 & pids="$pids $!"; done
# shellcheck disable=SC2086
wait $pids
[ "$(n "$S2" '확인 곁')" = 6 ] && grep -q '^- \*\*Check\*\*: `true` — aib check run' "sessions/$S2.md" && pass "beside aib check run no line is lost" || fail "beside check run: $(n "$S2" '확인 곁') of 6, $(grep 'Check\*\*' "sessions/$S2.md")"
"$AIB" sessions log --help | grep -q -- '--section' && pass "--help" || fail "--help"
exit "$FAILED"
