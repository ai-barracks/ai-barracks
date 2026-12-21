#!/usr/bin/env bash
# aib barracks audit (1.13): does this barrack really use what the templates offer?
# `aib sync` fits a barrack's files to the templates but cannot fill what a person
# writes (SOUL Purpose, Done Criteria, the check command), switch the user's GROWTH
# policy, or fix old rules. The audit lists those gaps beside what sync would still
# change, each with the aib version it came in and the way to fix it. It reads only:
# no file of the barrack changes, no agent and no network is called.
# Design: docs/rfcs/v1.13-template-reach.md. Sourced by bin/aib after
# barrack-setup.sh and context-diet.sh (it uses their helpers).

# _aib_audit_sync_changes <target>: [{path, action}] that `aib sync` would create or
# update, found the way the sync preview finds them (the real steps on a scratch
# copy). An agent.yaml that differs only in its aib_version stamp is not a change.
_aib_audit_sync_changes() {
    local target="$1" scratch name before after files
    name="$(basename "$target")"
    scratch="$(mktemp -d "${TMPDIR:-/tmp}/aib-audit.XXXXXX")" || return 1
    before="$scratch/before/$name"; after="$scratch/after/$name"
    if ! { _aib_preview_copy "$target" "$before" && _aib_preview_copy "$target" "$after"; }; then
        rm -rf "$scratch"; return 1
    fi
    ( _aib_sync_files "$after" false ) >/dev/null 2>&1 || true
    files="$(_aib_preview_diff "$before" "$after")"
    if [ -f "$before/agent.yaml" ] && [ -f "$after/agent.yaml" ] \
        && [ "$(grep -v '^aib_version:' "$before/agent.yaml")" = "$(grep -v '^aib_version:' "$after/agent.yaml")" ]; then
        files="$(jq -c 'map(select(.path != "agent.yaml"))' <<<"$files")"
    fi
    rm -rf "$scratch"
    jq -c 'map(select(.action != "keep"))' <<<"$files"
}

# _aib_audit_rules_nocond <file>: {count, lines, total} — top-level RULES bullets whose
# text (date tag, review tag and "— source: …" left out) says no condition (1.12 rule).
_aib_audit_rules_nocond() {
    local f="$1"
    [ -f "$f" ] || { echo '{"count":0,"lines":[],"total":0}'; return 0; }
    _md_bullets "$f" | jq -R -s -c "$_RULES_COND_JQ"'
        [split("\n")[] | select(length > 0) | split("\t")
         | {line: (.[0] | tonumber), text: (.[2:] | join("\t"))}
         | .text |= (sub("^- "; "") | sub("^\\[[0-9]{4}-[0-9]{2}-[0-9]{2}\\]\\s*"; "")
                     | gsub("\\(검토 [0-9]{4}-[0-9]{2}-[0-9]{2}\\)"; "") | sub("\\s+—\\s*source:.*$"; ""))]
        | [.[] | select(.text | aib_has_condition | not) | .line] as $no
        | {count: ($no | length), lines: $no, total: length}'
}

# _aib_audit_done_check <target>: {sessions, done, check, ran} over the 10 most recent
# ended sessions that have a Task — how many wrote a Done and a Check result, and (1.14)
# how many Check results aib wrote from `aib check run`.
_aib_audit_done_check() {
    local target="$1" f id status task dn check result run n=0 d=0 c=0 r=0
    [ -d "$target/sessions" ] || { echo '{"sessions":0,"done":0,"check":0,"ran":0}'; return 0; }
    while IFS= read -r id; do
        f="$target/sessions/$id.md"
        [ -f "$f" ] && ! [ -L "$f" ] && [ -r "$f" ] || continue
        status=$(_aib_header_field "$f" Status) || status=""
        [ "$status" = active ] && continue
        task=$(_aib_header_field "$f" Task) || task=""
        [ -n "$task" ] && [ "$task" != "(pending)" ] || continue
        n=$((n + 1))
        dn=$(_aib_header_field "$f" Done) || dn=""
        [ -n "$dn" ] && [ "$dn" != "(pending)" ] && d=$((d + 1))
        check=$(_aib_header_field "$f" Check) || check=""
        if [[ "$check" == *"→"* ]]; then
            result="${check##*→}"; result="${result#"${result%%[![:space:]]*}"}"
            [ -n "$result" ] && [[ "$result" != "(pending)"* ]] && c=$((c + 1))
        fi
        # 1.14: Check is the result aib wrote from `aib check run` (its record says so).
        run="$target/sessions/.checks/runs/$id.json"
        if [ -n "$check" ] && [ -f "$run" ] && ! [ -L "$run" ] \
           && jq -e --arg c "$check" '.schema == 1 and .check_line == $c' "$run" >/dev/null 2>&1; then r=$((r + 1)); fi
        [ "$n" -ge 10 ] && break
    done < <(find "$target/sessions" -maxdepth 1 -name '*.md' -type f 2>/dev/null \
                | sed 's|.*/||; s|\.md$||' | awk '{ k = $0; sub(/^[^-]*-/, "", k); print k "\t" $0 }' \
                | LC_ALL=C sort -r | cut -f2)
    jq -cn --argjson n "$n" --argjson d "$d" --argjson c "$c" --argjson r "$r" '{sessions: $n, done: $d, check: $c, ran: $r}'
}

# _aib_audit_aliases <target>: {topics, groups} — wiki/topics/*.md files and the
# bundle lines of wiki/Aliases.md (comments and blockquotes left out).
_aib_audit_aliases() {
    local target="$1" topics=0 groups=0
    [ -d "$target/wiki/topics" ] && topics=$(find "$target/wiki/topics" -maxdepth 1 -name '*.md' -type f 2>/dev/null | wc -l | tr -d ' ')
    [ -f "$target/wiki/Aliases.md" ] && groups=$(LC_ALL=C awk "${_AIB_MD_AWK:?}"'
        { if (md_skip()) next } /^- [^ ]/ { n++ } END { print n + 0 }' "$target/wiki/Aliases.md")
    jq -cn --argjson t "$topics" --argjson g "$groups" '{topics: $t, groups: $g}'
}

_AIB_AUDIT_JQ='
def ver: try (split(".") | map(tonumber)) catch null;
def item($id; $title; $state; $since; $why; $detail; $fix):
  {id: $id, title: $title, state: $state, since: $since,
   new: (($since != null) and ($stamp | ver) != null and (($since | ver) > ($stamp | ver))),
   why: $why, detail: $detail,
   fix: ({kind: "none", field: null, command: null, agent: false} + $fix)};
def todo: .state != "ok" and .state != "info";
def ask:
  if .id == "purpose" then
    "SOUL.md `## Purpose`가 비어 있습니다 — 이 배럭이 무엇을 위해 있는지 한 줄 안 두 개. README·문서·코드에서 찾은 근거를 함께 적어 주세요."
  elif .id == "done_criteria" then
    "SOUL.md `## Done Criteria`가 " + (if .detail.default then "템플릿 기본 그대로입니다" else "비어 있습니다" end)
    + " — 이 배럭의 작업이 끝났다고 할 기준 2–4개. 확인할 수 있게 구체적으로(숫자·명령·화면)."
  elif .id == "check_command" then
    "agent.yaml `check:`(확인 명령)가 " + (if .state == "missing" then "없습니다" else "비어 있습니다" end)
    + " — 이 배럭의 작업이 맞는지 보는 명령 하나. "
    + (if (.detail.candidates | length) > 0
       then "폴더에서 찾은 후보: " + ([.detail.candidates[] | "\(.command) (\(.source))"] | join(", ")) + "."
       else "폴더에서 찾은 후보는 없습니다." end)
    + " 돌려 볼 수 있으면 걸린 시간과 결과도 알려 주세요."
  elif .id == "rules_condition" then
    "RULES.md에 언제 따르는지가 안 보이는 규칙이 \(.detail.count)개 있습니다 ("
    + ([.detail.lines[] | "RULES.md:\(.)"] | join(", "))
    + ") — 규칙마다 \"…할 때\"처럼 조건을 붙인 문장 안. 조건을 붙일 수 없는 규칙은 그대로 두자고 적어 주세요."
  elif .id == "rules_size" then
    "RULES.md가 상한을 넘었습니다 (\(.detail.bytes) / \(.detail.max) bytes) — RULES.archive.md로 옮길 규칙 안. 검토가 오래된 것부터: "
    + ([.detail.oldest[] | "RULES.md:\(.line)"] | join(", ")) + "."
  elif .id == "aliases" then
    "wiki/Aliases.md에 묶음이 없습니다 (토픽 \(.detail.topics)개) — wiki/topics에서 같은 개념을 다르게 부르는 말을 묶은 줄 3–5개 안 (형식: `- 리모트, 원격, remote control`)."
  else empty end;
[ item("template"; "템플릿 반영"; (if ($sync | length) > 0 then "legacy" else "ok" end); null;
       "프로토콜 블록·빠진 섹션과 키·문서·기본 스킬을 지금 aib에 맞춘다";
       {files: $sync}; {kind: "sync", command: "aib sync"}),
  item("purpose"; "SOUL 목적"; (if $soul.purpose == null then "empty" else "ok" end); "1.9.0";
       "에이전트가 시작 때 읽고 요청을 해석하는 기준";
       {value: $soul.purpose}; {kind: "input", field: "soul.purpose", agent: true}),
  item("done_criteria"; "SOUL 완료 기준";
       (if ($soul.done_criteria | length) == 0 or $soul.done_criteria == $tsoul.done_criteria then "empty" else "ok" end); "1.9.0";
       "세션의 Done을 정하는 기준 — 템플릿 기본 두 줄은 어느 배럭에나 같은 말";
       {count: ($soul.done_criteria | length), default: (($soul.done_criteria | length) > 0 and $soul.done_criteria == $tsoul.done_criteria)};
       {kind: "input", field: "soul.done_criteria", agent: true}),
  item("check_command"; "확인 명령";
       (if $has_check | not then "missing" elif $check == "" then "empty" else "ok" end); "1.13.0";
       "Check에 명령을 실제로 돌린 결과를 적게 한다";
       {value: $check, candidates: $candidates}; {kind: "input", field: "agent.check", agent: true}),
  item("growth_policy"; "교정 정책 (GROWTH.md)";
       (if $growth == "legacy" then "legacy" elif $growth == "custom" then "info" else "ok" end); "1.9.0";
       "교정을 바로 규칙으로 쓰지 않고, 두 세션에서 받은 것만 규칙 후보로 올린다";
       {policy: $growth}; (if $growth == "legacy" then {kind: "choice", command: "aib sync --growth-policy"} else {} end)),
  item("skills"; "기본 스킬";
       (if any($managed[]; .status == "modified") then "info" else "ok" end); "1.11.0";
       "고친 기본 스킬은 aib 업데이트가 덮어쓰지 않는다";
       {modified: [$managed[] | select(.status == "modified") | .path]}; {}),
  item("rules_condition"; "규칙의 적용 조건"; (if $nocond.count > 0 then "legacy" else "ok" end); "1.12.0";
       "언제 따르는지 없는 규칙은 서로 부딪힐 때 판단할 근거가 없다";
       $nocond; (if $nocond.count > 0 then {kind: "agent", agent: true} else {} end)),
  item("rules_size"; "RULES 크기"; (if $rb.over then "over" else "ok" end); "1.8.0";
       "RULES.md는 매 세션 시작에 전부 읽는다";
       {bytes: $rb.bytes, max: $rb.max, oldest: $rb.oldest}; (if $rb.over then {kind: "agent", agent: true} else {} end)),
  item("aliases"; "같은 말 묶음 (wiki/Aliases.md)";
       (if $aliases.topics >= 3 and $aliases.groups == 0 then "empty" else "ok" end); "1.7.0";
       "handoff·rules check·recall이 바꿔 말한 표현도 찾게 한다";
       $aliases; (if $aliases.topics >= 3 and $aliases.groups == 0 then {kind: "agent", agent: true} else {} end)),
  item("git"; "Git 저장소";
       (if $git.state == "existing" then "ok" elif $git.state == "init" then "off" else "info" end); "1.13.0";
       "세션 기록과 규칙 변경이 이력으로 남는다";
       {state: (if $git.state == "init" then "none" else $git.state end), toplevel: $git.toplevel, message: $git.message};
       (if $git.state == "init" then {kind: "command", command: ("git -C " + ($target | @sh) + " init")} else {} end)),
  item("done_check"; "최근 세션의 Done·Check"; "info"; "1.8.0";
       "작업 방식이 실제로 쓰이는지 — 최근 끝난 세션 10개까지";
       $dc; {})
] as $items
| ([$items[] | select(.state != "info")] | length) as $total
| ([$items[] | select(.state == "ok")] | length) as $ok
| ([$items[] | select(todo and .fix.agent) | ask]) as $asks
| {schema: 1, target: $target, name: $name,
   aib_version: {barrack: (if $stamp == "" then null else $stamp end), current: $current},
   summary: {total: $total, ok: $ok, todo: ($total - $ok), info: ([$items[] | select(.state == "info")] | length)},
   items: $items,
   request: (if ($asks | length) == 0 then null else
     ("이 배럭의 템플릿 점검(`aib barracks audit`)에서 사람이 정해야 할 빈 곳이 나왔습니다. 항목마다 이 폴더의 파일을 읽고 안을 만들어 보여 주세요. 파일은 아직 고치지 말고, 제가 고른 안만 반영하세요.\n"
      + ([range(0; $asks | length) as $i | "\($i + 1). \($asks[$i])"] | join("\n"))) end)}'

# _aib_audit_json <target>
_aib_audit_json() {
    local target="$1" plan sync
    plan="$(_aib_git_plan "$target" on)"
    sync="$(_aib_audit_sync_changes "$target")" || sync='[]'
    local has_check=false
    grep -q '^check:' "$target/agent.yaml" 2>/dev/null && has_check=true
    jq -cn --arg target "$target" --arg name "$(basename "$target")" \
        --arg stamp "$(_aib_yaml_value "$target/agent.yaml" aib_version)" --arg current "$AIB_VERSION" \
        --argjson sync "$sync" \
        --argjson soul "$(_aib_soul_json "$target")" --argjson tsoul "$(_aib_soul_json "$TEMPLATE_DIR")" \
        --argjson has_check "$has_check" --arg check "$(_aib_check_value "$target")" \
        --argjson candidates "$(_aib_check_candidates "$target")" \
        --arg growth "$(_aib_growth_policy "$target")" \
        --argjson managed "$(_aib_managed_json "$target")" \
        --argjson nocond "$(_aib_audit_rules_nocond "$target/RULES.md")" \
        --argjson rb "$(cd "$target" && _rules_budget_json 3)" \
        --argjson aliases "$(_aib_audit_aliases "$target")" \
        --argjson git "$(jq -cn --arg s "${plan%%$'\t'*}" --arg d "${plan#*$'\t'}" \
            '{state: $s, toplevel: (if $s == "existing" then $d else null end), message: (if $s == "unknown" then $d else null end)}')" \
        --argjson dc "$(_aib_audit_done_check "$target")" \
        "$_AIB_AUDIT_JQ"
}

_aib_audit_text() {
    jq -r '
        def ko: {ok: "ok", missing: "없음", empty: "비어 있음", legacy: "옛 방식", over: "넘침", off: "꺼짐", info: "참고"}[.] // .;
        def how:
          if .fix.kind == "sync" then "aib sync"
          elif .fix.kind == "input" then
            (if .fix.field == "soul.purpose" then "SOUL.md ## Purpose에 한 줄"
             elif .fix.field == "soul.done_criteria" then "SOUL.md ## Done Criteria"
             elif .fix.field == "agent.check" then "agent.yaml check:"
               + (if (.detail.candidates | length) > 0 then " (후보: " + ([.detail.candidates[].command] | join(", ")) + ")" else "" end)
             else .fix.field end)
            + (if .fix.agent then " (에이전트 안 가능)" else "" end)
          elif .fix.kind == "agent" then "에이전트 안"
          elif .fix.kind == "choice" or .fix.kind == "command" then .fix.command
          else "" end;
        def detail:
          if .id == "template" and .state != "ok" then ": " + ([.detail.files[] | "\(.action) \(.path)"] | join(", "))
          elif .id == "rules_condition" and .state != "ok" then ": \(.detail.count)개 (" + ([.detail.lines[] | "RULES.md:\(.)"] | join(", ")) + ")"
          elif .id == "done_criteria" and .detail.default then ": 템플릿 기본 그대로"
          elif .id == "rules_size" then ": \(.detail.bytes) / \(.detail.max) bytes"
          elif .id == "skills" and .state == "info" then ": 고침 " + (.detail.modified | join(", "))
          elif .id == "growth_policy" and .state == "info" then ": 사용자가 직접 씀"
          elif .id == "git" and .state == "info" then ": " + (.detail.message // .detail.state)
          elif .id == "aliases" and .state != "ok" then ": 토픽 \(.detail.topics)개, 묶음 0"
          elif .id == "done_check" then ": 세션 \(.detail.sessions)개 중 Done \(.detail.done) · Check 결과 \(.detail.check) · aib가 돌림 \(.detail.ran // 0)"
          else "" end;
        def todo: .state != "ok" and .state != "info";
        "배럭 점검 — \(.name) (\(.target))",
        "  마지막 sync aib \(.aib_version.barrack // "?"), 지금 aib \(.aib_version.current)",
        "템플릿 활용 \(.summary.ok)/\(.summary.total)" + (if .summary.todo > 0 then " — 할 일 \(.summary.todo)" else "" end),
        (.items[] | "  " + (if .state == "ok" then "✓" elif .state == "info" then "·" else "✗" end) + " " + .title + detail
            + (if todo then " — " + (.state | ko) else "" end)
            + (if .new then " (\(.since)에서 생김)" else "" end)
            + (if todo and how != "" then "\n      → " + how else "" end)),
        (if .request != null then "", "에이전트에게 안을 받으려면: aib barracks audit \(.target | @sh) --request" else empty end)' <<<"$1"
}

cmd_barracks_audit() {
    local target="" mode=text
    while [ $# -gt 0 ]; do
        case "$1" in
            --json) [ "$mode" = text ] || { log_err "--json and --request do not go together"; return 1; }; mode=json ;;
            --request) [ "$mode" = text ] || { log_err "--json and --request do not go together"; return 1; }; mode=request ;;
            -h|--help)
                echo "Usage: aib barracks audit [path] [--json|--request]"
                echo "  What the templates offer that this barrack does not use yet, and how to fix each:"
                echo "  sync (aib sync), input (SOUL.md / agent.yaml), choice, agent (--request: a request"
                echo "  for an agent to propose; you adopt), command (git init). Reads only."
                return 0 ;;
            -*) log_err "Unknown option: $1 (aib barracks audit --help)"; return 1 ;;
            *) [ -z "$target" ] || { log_err "One path only"; return 1; }; target="$1" ;;
        esac
        shift
    done
    target="${target:-.}"
    target="$(cd "$target" 2>/dev/null && pwd)" || { log_err "No such folder: ${1:-$target}"; return 1; }
    [ -f "$target/agent.yaml" ] || { log_err "Not a barrack (no agent.yaml): $target"; return 1; }
    local out
    out="$(_aib_audit_json "$target")" || { log_err "audit failed"; return 1; }
    case "$mode" in
        json) printf '%s\n' "$out" ;;
        request)
            if [ "$(jq -r '.request // empty' <<<"$out")" = "" ]; then
                log_info "에이전트에게 맡길 빈 곳이 없습니다"
            else
                jq -r .request <<<"$out"
            fi ;;
        *) _aib_audit_text "$out" ;;
    esac
}
