#!/usr/bin/env bash
# scripts/handoff-rank.pl: char-bigram + BM25 IDF evidence ranker for `aib handoff`
# and `aib rules check`. Korean needs perl (macOS /usr/bin/awk is byte-based).
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
RANK="${SCRIPT_DIR}/../scripts/handoff-rank.pl"
fail() { echo "FAIL: $1"; exit 1; }
pass() { echo "PASS: $1"; }

TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
BR="$TMP/barrack"; mkdir -p "$BR/wiki/topics" "$BR/sessions"
cd "$BR" || fail "cd"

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
cat > sessions/claude-20261113-070326-8466edf0.md <<'EOF'
# Session
## Log
- [07:10] 리모트 끊김 로그
## Decisions
- 원격 끊김 대비 tmux 별도 socket 사용
EOF
printf '## Decisions\n- 리모트 원격 끊김 remote control\n' > sessions/claude-20260531-2320.council-x.FINAL.md
printf -- '- 리모트, 원격, remote control, rc\n- 끊김, 끊겼, 단절, 재단절\n' > wiki/Aliases.md

ALL=(wiki/topics/remote.md wiki/topics/noise.md RULES.md sessions/claude-20261113-070326-8466edf0.md sessions/claude-20260531-2320.council-x.FINAL.md)
rank() { perl "$RANK" "$@"; }
Q="리모트 세션이 또 끊겼다"

out="$(rank --query "$Q" --aliases wiki/Aliases.md -- "${ALL[@]}")" || fail "rank exit"
echo "$out" | jq -e '.groups[0].path == "wiki/topics/remote.md"' >/dev/null || fail "top group: $(echo "$out" | jq -c '[.groups[].path]')"
echo "$out" | jq -e '[.groups[0].items[].date] | (index("2026-11-13") != null) and (index("2026-11-30") != null)' >/dev/null \
    || fail "dates: $(echo "$out" | jq -c '[.groups[0].items[].date]')"
echo "$out" | jq -e 'any(.groups[]; .path == "RULES.md")' >/dev/null || fail "RULES group missing"
pass "t_alias_finds_counterexamples"

echo "$out" | jq -e '.groups[0].items[] | select(.text | test("native CLI")) | .date == "2026-11-13"' >/dev/null || fail "heading date"
pass "t_heading_date"

sess="$(echo "$out" | jq -c '[.groups[] | select(.path | test("8466edf0")) | .items[].text]')"
echo "$sess" | grep -q "socket" || fail "session Decisions missing: $sess"
echo "$sess" | grep -q "로그" && fail "session Log must not be a source: $sess"
pass "t_session_sections_only"

echo "$out" | jq -e 'all(.groups[]; .path | test("council") | not)' >/dev/null || fail "council md used"
pass "t_non_session_md_ignored"

echo "$out" | jq -e 'all(.groups[].items[]; (.line|type)=="number" and (.score|type)=="number" and (.hash|length)==40 and .kind != null)' >/dev/null \
    || fail "item types: $(echo "$out" | jq -c '.groups[0].items[0]')"
pass "t_item_fields"

out="$(rank --query "$Q" --aliases /dev/null -- "${ALL[@]}")" || fail "no alias exit"
echo "$out" | jq -e '(.groups[0].path // "") != "wiki/topics/remote.md"' >/dev/null || fail "without aliases should miss"
pass "t_without_alias_misses"

out="$(rank --query "$Q" --aliases wiki/Aliases.md --exclude RULES.md -- "${ALL[@]}")"
echo "$out" | jq -e 'all(.groups[]; .path != "RULES.md")' >/dev/null || fail "exclude"
pass "t_exclude"

out="$(rank --query "$Q" --aliases wiki/Aliases.md --limit 1 --per-group 1 -- "${ALL[@]}")"
echo "$out" | jq -e '(.groups|length)==1 and (.groups[0].items|length)==1' >/dev/null || fail "limits"
pass "t_limits"

out="$(rank --query "$Q" --aliases wiki/Aliases.md --flat --limit 2 -- "${ALL[@]}")"
echo "$out" | jq -e '(.items|length)==2 and (has("groups")|not)' >/dev/null || fail "flat: $out"
pass "t_flat"

mkdir -p "$TMP/empty" && out="$(cd "$TMP/empty" && rank --query "$Q" --)"; rc=$?
[ "$rc" = 0 ] && echo "$out" | jq -e '.groups == [] and .chunks == 0' >/dev/null || fail "empty: rc=$rc $out"
out="$(rank --query "" -- "${ALL[@]}")"
echo "$out" | jq -e '.groups == []' >/dev/null || fail "empty query"
pass "t_empty_barrack"

printf -- '- [2026-11-01] 리모트 \xff\xfe 끊김\r\n' > wiki/topics/bad.md
out="$(rank --query "리모트 끊김" -- wiki/topics/bad.md)"; rc=$?
[ "$rc" = 0 ] && echo "$out" | jq -e '.groups[0].items[0].line == 1' >/dev/null || fail "bad bytes: rc=$rc $out"
pass "t_bad_bytes"

printf -- '- 유일한 원격 기록\n' > "$TMP/one.md"
out="$(rank --query "원격" -- "$TMP/one.md")"
echo "$out" | jq -e '.groups[0].items[0].score > 0' >/dev/null || fail "single chunk score: $out"
pass "t_single_chunk"

out="$(rank --query "Remote Control PTY" -- RULES.md)"
echo "$out" | jq -e '.groups[0].path == "RULES.md"' >/dev/null || fail "rules only"
pass "t_rules_only_no_aliases"

printf -- '- aib리모트 설정\n- 다른 줄\n' > "$TMP/mixed.md"
out="$(rank --query "aib" -- "$TMP/mixed.md")"
echo "$out" | jq -e '.groups[0].items[0].line == 1' >/dev/null || fail "mixed script: $out"
pass "t_mixed_script_tokens"

a="$(PERL_HASH_SEED=1 PERL_PERTURB_KEYS=1 rank --query "$Q" --aliases wiki/Aliases.md -- "${ALL[@]}")"
b="$(PERL_HASH_SEED=7 PERL_PERTURB_KEYS=1 rank --query "$Q" --aliases wiki/Aliases.md -- "${ALL[@]}")"
[ "$a" = "$b" ] || fail "nondeterministic output"
pass "t_deterministic"

perl -CS -Mutf8 -MUnicode::Normalize -e 'print "- ".NFD("리모트 연결")."\n"' > "$TMP/nfd.md"
out="$(rank --query "리모트" -- "$TMP/nfd.md")"
echo "$out" | jq -e '.groups[0].items[0].line == 1' >/dev/null || fail "nfd: $out"
pass "t_nfd_text"

mkdir -p "wiki/topics/원격"; printf -- '- 원격 기록\n' > "wiki/topics/원격/노트.md"
out="$(rank --query "원격" -- "wiki/topics/원격/노트.md")"
echo "$out" | jq -e '.groups[0].path == "wiki/topics/원격/노트.md"' >/dev/null || fail "korean path: $out"
pass "t_korean_path"

printf -- '- 원격접속, remote control\n' > "$TMP/al.md"
printf -- '- git remote and access control\n- remote control 연결\n' > "$TMP/mw.md"
out="$(rank --query "원격접속 문제" --aliases "$TMP/al.md" -- "$TMP/mw.md")"
echo "$out" | jq -e '[.groups[].items[].line] == [2]' >/dev/null || fail "multiword alias: $out"
pass "t_multiword_alias_contiguous"

cat > "$TMP/dates.md" <<'EOF'
- [2026-11-30] 원격 끊김 원격 끊김 첫째
- [2026-11-30] 원격 끊김 원격 끊김 둘째
- [2026-11-13] 원격 끊김 셋째
EOF
out="$(rank --query "원격 끊김" --per-group 2 -- "$TMP/dates.md")"
echo "$out" | jq -e '[.groups[0].items[].date] | sort == ["2026-11-13","2026-11-30"]' >/dev/null || fail "2-pass dates: $out"
out="$(rank --query "원격 끊김" --per-group 3 -- "$TMP/dates.md")"
echo "$out" | jq -e '(.groups[0].items|length) == 3' >/dev/null || fail "fill after distinct dates: $out"
pass "t_two_dates_kept"

printf -- '- 원격 같은 문장\n- 원격 같은 문장\n' > "$TMP/dup.md"
out="$(rank --query "원격" -- "$TMP/dup.md")"
echo "$out" | jq -e '(.groups[0].items|length) == 1' >/dev/null || fail "dedupe: $out"
pass "t_dedupe_text"

cat > "$TMP/fence.md" <<'EOF'
```
- 원격 코드 안
```
<!--
- 원격 주석 안
-->
- 원격 밖
EOF
out="$(rank --query "원격" -- "$TMP/fence.md")"
echo "$out" | jq -e '[.groups[0].items[].line] == [7]' >/dev/null || fail "fence/comment: $out"
pass "t_fenced_and_comments"

cat > "$TMP/nest.md" <<'EOF'
- [2026-11-12] 상위 원격 항목
  이어지는 줄 끊김
  - 하위 항목 tmux
EOF
out="$(rank --query "tmux" -- "$TMP/nest.md")"
echo "$out" | jq -e '.groups[0].items[0].line == 3 and .groups[0].items[0].date == "2026-11-12"' >/dev/null || fail "nested date: $out"
out="$(rank --query "끊김" -- "$TMP/nest.md")"
echo "$out" | jq -e '.groups[0].items[0].line == 1 and (.groups[0].items[0].text | test("이어지는"))' >/dev/null || fail "continuation: $out"
pass "t_continuation_parent"

out="$(rank --dump -- wiki/topics/remote.md)"
echo "$out" | jq -e '(.chunks|length)==3 and .chunks[0].id=="wiki/topics/remote.md:4" and (.chunks[0].hash|length)==40' >/dev/null || fail "dump: $out"
h1="$(rank --query "OAuth" -- wiki/topics/remote.md | jq -r '.groups[0].items[0].hash')"
[ "$h1" = "$(echo "$out" | jq -r '.chunks[0].hash')" ] || fail "dump hash differs from ranked item hash"
pass "t_dump"
printf -- '- 상위 A\n  - 하위 원격\n' > "$TMP/h1.md"; printf -- '- 상위 B\n  - 하위 원격\n' > "$TMP/h2.md"; printf -- '- 상위 A\n  - 하위 원격\n' > "$TMP/h3.md"
printf -- '- 상위 A\n  - 하위 Remote\n' > "$TMP/h4.md"; printf -- '- 상위 A\n  - 하위 remote\n' > "$TMP/h5.md"
hh() { rank --dump -- "$1" | jq -r '.chunks[1].hash'; }
[ "$(hh "$TMP/h1.md")" = "$(hh "$TMP/h3.md")" ] || fail "same text must hash the same"
[ "$(hh "$TMP/h1.md")" != "$(hh "$TMP/h2.md")" ] || fail "parent change must change the hash"
[ "$(hh "$TMP/h4.md")" != "$(hh "$TMP/h5.md")" ] || fail "case change must change the hash"
pass "t_hash_context_and_case"

# --- Aliases template: aib init creates it, aib sync scaffolds it once and keeps edits ---
AIB_BIN="${SCRIPT_DIR}/../bin/aib"
export AIB_REGISTRY="$TMP/reg.json" AIB_CLAUDE_SETTINGS="$TMP/cs.json" AIB_GEMINI_SETTINGS="$TMP/gs.json" AIB_CODEX_HOOKS=0 AIB_NO_UPDATE_CHECK=1
"$AIB_BIN" init "$TMP/fresh" >/dev/null 2>&1 || fail "init"
[ -f "$TMP/fresh/wiki/Aliases.md" ] || fail "init did not create wiki/Aliases.md"
rm "$TMP/fresh/wiki/Aliases.md"
"$AIB_BIN" sync "$TMP/fresh" >/dev/null 2>&1
[ -f "$TMP/fresh/wiki/Aliases.md" ] || fail "sync did not scaffold wiki/Aliases.md"
printf -- '- 내 동의어, mine\n' >> "$TMP/fresh/wiki/Aliases.md"
"$AIB_BIN" sync "$TMP/fresh" >/dev/null 2>&1
grep -q "내 동의어" "$TMP/fresh/wiki/Aliases.md" || fail "sync overwrote user aliases"
pass "t_aliases_template"
