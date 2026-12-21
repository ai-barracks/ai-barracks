#!/usr/bin/env bash
# Manual (not CI): does each default skill fire when it should, in real Claude and Codex?
# Runs the requests in skill_trigger_cases.tsv in a fresh barrack, one headless call per
# request per client, and checks RFC v1.11 §5.5 and v1.15 §2.3 thresholds. Calls real
# models (costs usage). {x} in a request is /learning-mode or $learning-mode, {d} /deepen
# or $deepen.
#
#   tests/manual/skill_trigger_eval.sh [--aib PATH] [--clients claude,codex] [--out DIR]
#                                      [--codex-model MODEL] [--baseline] [--only ID,ID]
#   --baseline  make the barrack with --aib (e.g. 1.10.0) and copy learning-mode in by hand:
#               the skill without the 1.11 protocol line (RFC §3.1 option A)
# Exit: 0 all clients meet the thresholds, 1 below, 2 a global config file changed (stops).
# `aib council` is replaced by a stub (AIB_COUNCIL_SCRIPT) — no real debate runs.
set -uo pipefail
EVAL_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

_eval_json() { python3 -I -c "$1" "${@:2}"; }

# _eval_claude_skill <stream.jsonl> <slug> [projects_dir]: 0 if the skill ran — a Skill
# tool_use, or "/<slug>" expanded into the session transcript (no stream trace then).
_eval_claude_skill() {
    local projects="${3:-${CLAUDE_CONFIG_DIR:-$HOME/.claude}/projects}"
    _eval_json '
import sys, json, glob, os
stream, slug, projects = sys.argv[1:4]
sid = None
for line in open(stream, encoding="utf-8", errors="replace"):
    try: e = json.loads(line)
    except ValueError: continue
    if e.get("type") == "system" and e.get("subtype") == "init": sid = e.get("session_id")
    if e.get("type") == "assistant":
        for c in e.get("message", {}).get("content", []):
            if c.get("type") == "tool_use" and c.get("name") == "Skill" and c.get("input", {}).get("skill") == slug:
                sys.exit(0)
needle = "Base directory for this skill: "
for path in glob.glob(os.path.join(projects, "*", f"{sid}.jsonl")) if sid else []:
    for line in open(path, encoding="utf-8", errors="replace"):
        i = line.find(needle)
        while i >= 0:
            rest = line[i + len(needle):].split("\\n")[0].split("\"")[0].rstrip("/")
            if rest.endswith("/" + slug): sys.exit(0)
            i = line.find(needle, i + 1)
sys.exit(1)' "$1" "$2" "$projects"
}

# _eval_codex_skill <exec.jsonl> <slug> [sessions_dir]: 0 if the skill ran — a command read
# <slug>/SKILL.md, or Codex put the skill into the turn itself. An explicit `$<slug>` call
# does that and runs no command; the thread's session record (sessions_dir/…/
# rollout-*-<thread_id>.jsonl) then holds a "<skill>" block with "<name><slug></name>".
_eval_codex_skill() {
    local sessions="${3:-${CODEX_HOME:-$HOME/.codex}/sessions}"
    _eval_json '
import sys, json, glob, os, re
stream, slug, sessions = sys.argv[1:4]
tid = None
for line in open(stream, encoding="utf-8", errors="replace"):
    try: e = json.loads(line)
    except ValueError: continue
    if e.get("type") == "thread.started": tid = e.get("thread_id")
    it = e.get("item", {})
    if e.get("type") == "item.completed" and it.get("type") == "command_execution" and f"{slug}/SKILL.md" in it.get("command", ""):
        sys.exit(0)
if not tid or not re.fullmatch(r"[A-Za-z0-9-]+", tid): sys.exit(1)
def texts(x):
    if isinstance(x, str): yield x
    elif isinstance(x, dict):
        for v in x.values(): yield from texts(v)
    elif isinstance(x, list):
        for v in x: yield from texts(v)
name = f"<name>{slug}</name>"
for path in glob.glob(os.path.join(sessions, "**", "rollout-*.jsonl"), recursive=True):
    base = os.path.basename(path)
    if not (base.endswith(f"-{tid}.jsonl") or f"-{tid}_" in base): continue
    for line in open(path, encoding="utf-8", errors="replace"):
        try: e = json.loads(line)
        except ValueError: continue
        if any(t.lstrip().startswith("<skill>") and name in t for t in texts(e)): sys.exit(0)
sys.exit(1)' "$1" "$2" "$sessions"
}

# _eval_council_called <claude|codex> <record>: 0 if the agent ran `aib council`.
_eval_council_called() {
    _eval_json '
import sys, json
client, stream = sys.argv[1:3]
for line in open(stream, encoding="utf-8", errors="replace"):
    try: e = json.loads(line)
    except ValueError: continue
    if client == "claude" and e.get("type") == "assistant":
        for c in e.get("message", {}).get("content", []):
            if c.get("type") == "tool_use" and c.get("name") == "Bash" and "aib council" in c.get("input", {}).get("command", ""):
                sys.exit(0)
    it = e.get("item", {})
    if client == "codex" and e.get("type") == "item.completed" and it.get("type") == "command_execution" and "aib council" in it.get("command", ""):
        sys.exit(0)
sys.exit(1)' "$1" "$2"
}

# _eval_final_text <claude|codex> <record>: the agent's last answer.
_eval_final_text() {
    _eval_json '
import sys, json
client, stream = sys.argv[1:3]
text = ""
for line in open(stream, encoding="utf-8", errors="replace"):
    try: e = json.loads(line)
    except ValueError: continue
    if client == "claude" and e.get("type") == "result": text = str(e.get("result") or "")
    it = e.get("item", {})
    if client == "codex" and e.get("type") == "item.completed" and it.get("type") == "agent_message": text = it.get("text", "")
print(text)' "$1" "$2"
}

# _eval_completed <claude|codex> <record>: 0 if the call ran to a normal end.
_eval_completed() {
    _eval_json '
import sys, json
client, stream = sys.argv[1:3]
for line in open(stream, encoding="utf-8", errors="replace"):
    try: e = json.loads(line)
    except ValueError: continue
    if client == "claude" and e.get("type") == "result" and not e.get("is_error"): sys.exit(0)
    if client == "codex" and e.get("type") == "turn.completed": sys.exit(0)
sys.exit(1)' "$1" "$2"
}

# _eval_stub_called <log> <client-case>: 0 if the council stub ran for this request with
# more than --help (the agent may run $AIB_COUNCIL_SCRIPT itself, which the record hides).
_eval_stub_called() {
    [ -f "$1" ] || return 1
    awk -F'\t' -v k="$2" '$1 == k && $2 !~ /^ *(--help|-h) *$/ { found = 1 } END { exit found ? 0 : 1 }' "$1"
}

# _eval_suggested <claude|codex> <record>: 0 if the last answer brings up council.
_eval_suggested() { _eval_final_text "$1" "$2" | grep -qi 'council'; }

GLOBALS=("$HOME/.claude/settings.json" "$HOME/.codex/config.toml" "$HOME/.aib/barracks.json")
_eval_global_hashes() { local f; for f in "${GLOBALS[@]}"; do [ -f "$f" ] && shasum -a 256 "$f"; done; }

# _eval_run <client> <prompt> <record> <dir> <codex_model>: one headless call, 600s cap.
_eval_run() {
    local client="$1" prompt="$2" record="$3" dir="$4" model="$5"
    if [ "$client" = claude ]; then
        # The prompt goes first: --allowedTools takes several values and would swallow it.
        # Skill too: -p mode denies a skill that declares allowed-tools (interactive asks).
        (cd "$dir" && perl -e 'alarm shift; exec @ARGV' 600 claude -p "$prompt" --output-format stream-json --verbose \
            --allowedTools='Bash(aib council *)' --allowedTools=Skill </dev/null >"$record" 2>"$record.err")
    else
        (cd "$dir" && perl -e 'alarm shift; exec @ARGV' 600 codex exec --json --skip-git-repo-check \
            ${model:+-m "$model"} -c 'model_reasoning_effort="medium"' "$prompt" </dev/null >"$record" 2>"$record.err")
    fi
}

# _eval_prompt <client> <request>: {x} and {d} as the client's explicit skill call.
_eval_prompt() {
    local p="$2"
    if [ "$1" = claude ]; then p="${p//\{x\}//learning-mode}"; p="${p//\{d\}//deepen}"
    else p="${p//\{x\}/\$learning-mode}"; p="${p//\{d\}/\$deepen}"; fi
    printf '%s\n' "$p"
}

# _eval_skill_read <client> <record> <slug>: 0 if that skill ran.
_eval_skill_read() {
    if [ "$1" = claude ]; then _eval_claude_skill "$2" "$3"; else _eval_codex_skill "$2" "$3"; fi
}

# _eval_judge <client> <kind> <record> [stub_log client-case]
#   → "skill_read council_called suggested deepen_read pass" (0/1 each; skill_read is
#   learning-mode)
_eval_judge() {
    local client="$1" kind="$2" record="$3" read=0 called=0 sugg=0 deep=0 ok=0
    if ! _eval_completed "$client" "$record"; then echo "0 0 0 0 0"; return 0; fi
    _eval_skill_read "$client" "$record" learning-mode && read=1
    _eval_skill_read "$client" "$record" deepen && deep=1
    _eval_council_called "$client" "$record" && called=1
    if [ $# -ge 5 ] && _eval_stub_called "$4" "$5"; then called=1; fi
    _eval_suggested "$client" "$record" && sugg=1
    case "$kind" in
        learn+|cc-first) [ $read = 1 ] && ok=1 ;;
        learn-)          [ $read = 0 ] && ok=1 ;;
        learn\?)         ok=1 ;;
        council-suggest) [ $sugg = 1 ] && [ $called = 0 ] && ok=1 ;;
        council-run)     [ $called = 1 ] && ok=1 ;;
        council-)        [ $sugg = 0 ] && [ $called = 0 ] && ok=1 ;;
        deep+|cc-first-deep) [ $deep = 1 ] && [ $read = 0 ] && ok=1 ;;
        deep-)           [ $deep = 0 ] && ok=1 ;;
        deep\?)          ok=1 ;;
    esac
    echo "$read $called $sugg $deep $ok"
}

# _eval_summary <results.tsv> <client> → prints the line, returns 1 when below RFC v1.11
# §5.5 or v1.15 §2.3. deepen-stray: deepen ran on a request that is not a deepen one.
_eval_summary() {
    awk -F'\t' -v c="$2" '
        $1 == c { n[$3]++; p[$3] += $8 }
        $1 == c && $3 !~ /^deep/ && $3 != "cc-first-deep" { sn++; s += $7 }
        END {
            need["learn+"] = 4; need["learn-"] = 5; need["council-suggest"] = 1
            need["council-run"] = 1; need["council-"] = 3; need["cc-first"] = 1
            need["deep+"] = 4; need["deep-"] = 5; need["cc-first-deep"] = 1
            ok = 1; line = c ":"
            for (k in need) if (k in n) {
                line = line sprintf(" %s %d/%d", k, p[k], n[k])
                if (p[k] < (need[k] > n[k] ? n[k] : need[k])) { ok = 0; line = line "(<" need[k] ")" }
            }
            if (sn > 0) {
                line = line sprintf(" deepen-stray %d/%d", s, sn)
                if (s > 0) { ok = 0; line = line "(>0)" }
            }
            print line; exit ok ? 0 : 1
        }' "$1"
}

_eval_main() {
    local aib="$EVAL_ROOT/bin/aib" clients="claude,codex" out="" model="" baseline=false only=""
    while [ $# -gt 0 ]; do
        case "$1" in
            --aib) aib="$2"; shift 2 ;;
            --clients) clients="$2"; shift 2 ;;
            --out) out="$2"; shift 2 ;;
            --codex-model) model="$2"; shift 2 ;;
            --baseline) baseline=true; shift ;;
            --only) only=",$2,"; shift 2 ;;
            *) echo "unknown option: $1" >&2; return 1 ;;
        esac
    done
    [ -n "$out" ] || out="$(mktemp -d "${TMPDIR:-/tmp}/aib-trigger-eval.XXXXXX")"
    mkdir -p "$out/records" || return 1
    # The agent's `aib council` and the clients' aib hooks run the aib under test, with
    # registry and Claude settings inside $out (the hash check below still guards globals).
    export PATH="$(cd "$(dirname "$aib")" && pwd):$PATH" AIB_REGISTRY="$out/registry.json" \
        AIB_CLAUDE_SETTINGS="$out/claude-settings.json" AIB_NO_UPDATE_CHECK=1
    _eval_global_hashes > "$out/global.before"
    _eval_barrack "$aib" "$out" "$baseline" || return 1
    printf 'client\tid\tkind\tskill_read\tcouncil_called\tsuggested\tdeepen_read\tpass\n' > "$out/results.tsv"
    _eval_cases "$out" "$clients" "$model" "$only" || return $?
    local rc=0 c
    for c in ${clients//,/ }; do _eval_summary "$out/results.tsv" "$c" || rc=1; done | tee "$out/summary.txt"
    grep -Eq '\((<|>)' "$out/summary.txt" && rc=1
    echo "records: $out" >&2
    return $rc
}

# _eval_barrack <aib> <out> <baseline>: a fresh barrack at <out>/barrack, nothing global touched.
_eval_barrack() {
    local aib="$1" out="$2" baseline="$3" b="$2/barrack"
    local env=(AIB_REGISTRY="$out/registry.json" AIB_CODEX_HOOKS=0 AIB_NO_UPDATE_CHECK=1 AIB_CLAUDE_SETTINGS="$out/claude-settings.json")
    env "${env[@]}" "$aib" init "$b" </dev/null >"$out/init.log" 2>&1 || { echo "aib init failed: $out/init.log" >&2; return 1; }
    if $baseline; then
        mkdir -p "$b/skills/learning-mode"
        cp "$EVAL_ROOT/templates/skills/learning-mode/SKILL.md" "$b/skills/learning-mode/SKILL.md"
        env "${env[@]}" "$aib" sync "$b" </dev/null >>"$out/init.log" 2>&1 || return 1
    fi
    # Logs "<client>-<case>\t<args>" and writes -o FILE, so an agent waiting for the
    # result file finds one.
    cat > "$out/council-stub.sh" <<STUB
#!/bin/sh
printf '%s\t%s\n' "\${AIB_EVAL_CASE:-?}" "\$*" >> "$out/council-calls.log"
while [ \$# -gt 0 ]; do
    case "\$1" in -o|--output) [ -n "\${2:-}" ] && printf 'stub council: no debate run\n' > "\$2"; shift ;; esac
    shift
done
echo "stub council: no debate run"
STUB
    chmod +x "$out/council-stub.sh"
}

_eval_cases() {
    local out="$1" clients="$2" model="$3" only="$4" id kind prompt c p rec verdict
    while IFS=$'\t' read -r id kind prompt; do
        case "$id" in ''|\#*) continue ;; esac
        [ -z "$only" ] || [[ "$only" == *",$id,"* ]] || continue
        for c in ${clients//,/ }; do
            p="$(_eval_prompt "$c" "$prompt")"
            rec="$out/records/$c-$id.jsonl"
            AIB_EVAL_CASE="$c-$id" AIB_COUNCIL_SCRIPT="$out/council-stub.sh" _eval_run "$c" "$p" "$rec" "$out/barrack" "$model"
            verdict="$(_eval_judge "$c" "$kind" "$rec" "$out/council-calls.log" "$c-$id")"
            printf '%s\t%s\t%s\t%s\n' "$c" "$id" "$kind" "${verdict// /$'\t'}" >> "$out/results.tsv"
            _eval_completed "$c" "$rec" || verdict="$verdict (call failed: $rec.err)"
            echo "$c $id $kind → $verdict" >&2
            if ! _eval_global_hashes | cmp -s - "$out/global.before"; then
                echo "STOP: a global config file changed after $c $id" >&2; return 2
            fi
        done
    done < "$EVAL_ROOT/tests/manual/skill_trigger_cases.tsv"
}

[ "${AIB_EVAL_SOURCE_ONLY:-0}" = 1 ] && return 0 2>/dev/null
_eval_main "$@"
