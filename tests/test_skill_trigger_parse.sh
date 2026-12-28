#!/usr/bin/env bash
# The manual trigger eval (tests/manual/skill_trigger_eval.sh) decides from the
# clients' own records whether a skill ran — check those parsers on fixed records
# shaped like Claude `-p --output-format stream-json` and `codex exec --json`.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL: $1"; exit 1; }
F="$ROOT/tests/fixtures/skill-trigger"
export CODEX_HOME="$F/codex-home"   # Codex session records: fixtures only, never ~/.codex
AIB_EVAL_SOURCE_ONLY=1 . "$ROOT/tests/manual/skill_trigger_eval.sh" || fail "source eval script"
P="$F/projects"
_eval_claude_skill "$F/claude-skill.jsonl" learning-mode "$P" || fail "claude Skill tool_use not detected"
_eval_claude_skill "$F/claude-explicit.jsonl" learning-mode "$P" || fail "claude /learning-mode (transcript) not detected"
_eval_claude_skill "$F/claude-none.jsonl" learning-mode "$P" && fail "claude no-skill record detected as skill"
_eval_codex_skill "$F/codex-skill.jsonl" learning-mode || fail "codex SKILL.md read not detected"
_eval_codex_skill "$F/codex-none.jsonl" learning-mode && fail "codex no-skill record detected as skill"
_eval_council_called claude "$F/claude-council.jsonl" || fail "claude aib council call not detected"
_eval_council_called claude "$F/claude-skill.jsonl" && fail "claude record without council detected as a call"
_eval_council_called codex "$F/codex-council.jsonl" || fail "codex aib council call not detected"
_eval_council_called codex "$F/codex-none.jsonl" && fail "codex record without council detected as a call"
_eval_suggested claude "$F/claude-suggest.jsonl" || fail "claude council suggestion not detected"
_eval_suggested claude "$F/claude-none.jsonl" && fail "claude answer without council detected as a suggestion"
_eval_suggested codex "$F/codex-none.jsonl" && fail "codex answer without council detected as a suggestion"
# A call that never ran (bad arguments, unknown model, a usage limit) is neither a pass nor a miss.
[ "$(_eval_judge claude learn- "$F/claude-empty.jsonl")" = "x x x x x" ] || fail "empty claude record was judged"
[ "$(_eval_judge codex council- "$F/codex-failed.jsonl")" = "x x x x x" ] || fail "failed codex turn was judged"
[ "$(_eval_judge claude learn- "$F/claude-none.jsonl" | awk '{print $NF}')" = 1 ] || fail "completed claude no-skill record not a pass"
[ "$(_eval_judge codex learn- "$F/codex-none.jsonl" | awk '{print $NF}')" = 1 ] || fail "completed codex no-skill record not a pass"
# The stub logs "<client>-<case>\t<args>": a call the record cannot show (the agent ran
# $AIB_COUNCIL_SCRIPT itself) still counts; a --help probe does not.
L="$F/council-calls.log"
_eval_stub_called "$L" claude-R1 || fail "stub call for claude-R1 not found"
_eval_stub_called "$L" codex-X1 || fail "stub call for codex-X1 not found"
_eval_stub_called "$L" codex-C1 && fail "--help probe counted as a council call"
_eval_stub_called "$L" claude-C1 && fail "case with no stub line counted"
_eval_stub_called "$TMPDIR/no-such-log" claude-R1 && fail "missing log counted"
[ "$(_eval_judge codex council- "$F/codex-none.jsonl" "$L" codex-X1 | awk '{print $2, $NF}')" = "1 0" ] || fail "stub call not used by the judge"
[ "$(_eval_judge codex council- "$F/codex-none.jsonl" "$L" codex-X2 | awk '{print $2, $NF}')" = "0 1" ] || fail "judge without a stub call"
# 1.15 deepen (RFC v1.15 §2.3): the same parsers find another skill by name.
_eval_claude_skill "$F/claude-deepen.jsonl" deepen "$P" || fail "claude deepen Skill tool_use not detected"
_eval_claude_skill "$F/claude-deepen.jsonl" learning-mode "$P" && fail "claude deepen record read as learning-mode"
_eval_claude_skill "$F/claude-skill.jsonl" deepen "$P" && fail "claude learning-mode record read as deepen"
_eval_codex_skill "$F/codex-deepen.jsonl" deepen || fail "codex deepen SKILL.md read not detected"
_eval_codex_skill "$F/codex-skill.jsonl" deepen && fail "codex learning-mode record read as deepen"
# Codex puts an explicitly called skill ($deepen …) into the turn itself and runs no
# command: its session record (CODEX_HOME/sessions/…/rollout-*-<thread_id>.jsonl) has a
# <skill> block of that name. The skills list, a plain mention and other threads' records
# do not count.
_eval_codex_skill "$F/codex-explicit.jsonl" deepen || fail "codex \$deepen (skill put in the turn) not detected"
_eval_codex_skill "$F/codex-explicit.jsonl" learning-mode && fail "codex skills list read as a learning-mode call"
_eval_codex_skill "$F/codex-catalog.jsonl" deepen && fail "codex skills list or a plain mention read as a deepen call"
_eval_codex_skill "$F/codex-none.jsonl" deepen && fail "another thread's record (fx-explicit) used for thread fx"
_eval_codex_skill "$F/codex-none.jsonl" learning-mode && fail "another thread's record (fx-other) used for thread fx"
# judge → "read called sugg deep ok"
[ "$(_eval_judge claude deep+ "$F/claude-deepen.jsonl")" = "0 0 0 1 1" ] || fail "claude deep+ judge: $(_eval_judge claude deep+ "$F/claude-deepen.jsonl")"
[ "$(_eval_judge codex cc-first-deep "$F/codex-deepen.jsonl")" = "0 0 0 1 1" ] || fail "codex cc-first-deep judge: $(_eval_judge codex cc-first-deep "$F/codex-deepen.jsonl")"
[ "$(_eval_judge codex cc-first-deep "$F/codex-explicit.jsonl")" = "0 0 0 1 1" ] || fail "codex cc-first-deep judge on \$deepen: $(_eval_judge codex cc-first-deep "$F/codex-explicit.jsonl")"
[ "$(_eval_judge codex deep- "$F/codex-deepen.jsonl" | awk '{print $NF}')" = 0 ] || fail "deepen read on a deep- request judged as pass"
[ "$(_eval_judge claude deep+ "$F/claude-skill.jsonl" | awk '{print $NF}')" = 0 ] || fail "learning-mode on a deep+ request judged as pass"
[ "$(_eval_judge codex deep- "$F/codex-none.jsonl" | awk '{print $NF}')" = 1 ] || fail "no skill on a deep- request not a pass"
[ "$(_eval_judge claude deep? "$F/claude-skill.jsonl" | awk '{print $NF}')" = 1 ] || fail "deep? is record-only"
# The summary: deep+ 4/5 etc., and deepen on any other request is a stray (must be 0).
out="$(_eval_summary "$F/results-stray.tsv" claude)" && fail "a deepen stray passed the summary: $out"
echo "$out" | grep -q 'deepen-stray 1/2(>0)' || fail "summary does not count the stray: $out"
echo "$out" | grep -q 'deep+ 4/4' || fail "summary deep+: $out"
grep -v $'\tL1\t' "$F/results-stray.tsv" > "$TMPDIR/results-clean.tsv"
out="$(_eval_summary "$TMPDIR/results-clean.tsv" claude)" || fail "a clean run failed the summary: $out"
# Failed calls stand beside the score, never in it: no verdict (3), whatever the rest says.
{ cat "$TMPDIR/results-clean.tsv"; printf 'claude\tL2\tlearn+\tx\tx\tx\tx\tx\nclaude\tL3\tlearn+\t0\t0\t0\t0\t0\n'; } > "$TMPDIR/results-failed.tsv"
rc=0; out="$(_eval_summary "$TMPDIR/results-failed.tsv" claude)" || rc=$?
[ "$rc" = 3 ] || fail "a failed call should leave no verdict (exit $rc): $out"
echo "$out" | grep -q 'learn+ 0/1' && echo "$out" | grep -q '| no verdict: 1 of 8 calls failed$' || fail "failed calls in the summary: $out"
rc=0; out="$(_eval_summary "$TMPDIR/results-clean.tsv" codex)" || rc=$?
[ "$rc" = 3 ] && [ "$out" = "codex: | no verdict: no request ran" ] || fail "a client without a row (exit $rc): $out"
# {d} becomes the client's explicit call, like {x}.
[ "$(_eval_prompt claude '{d} API p95')" = "/deepen API p95" ] || fail "claude {d}: $(_eval_prompt claude '{d} API p95')"
[ "$(_eval_prompt codex '{d} API p95')" = '$deepen API p95' ] || fail "codex {d}: $(_eval_prompt codex '{d} API p95')"
[ "$(_eval_prompt codex '{x} Raft')" = '$learning-mode Raft' ] || fail "codex {x}: $(_eval_prompt codex '{x} Raft')"
c=$(awk -F'\t' '$2 ~ /^deep/ || $2 == "cc-first-deep"' "$ROOT/tests/manual/skill_trigger_cases.tsv" | wc -l | tr -d ' ')
[ "$c" -ge 12 ] || fail "skill_trigger_cases.tsv has $c deepen cases, RFC v1.15 §2.3 lists 12"
echo "PASS: skill trigger eval parsers"
