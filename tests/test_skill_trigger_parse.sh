#!/usr/bin/env bash
# The manual trigger eval (tests/manual/skill_trigger_eval.sh) decides from the
# clients' own records whether a skill ran — check those parsers on fixed records
# shaped like Claude `-p --output-format stream-json` and `codex exec --json`.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL: $1"; exit 1; }
F="$ROOT/tests/fixtures/skill-trigger"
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
# A call that never ran (bad arguments, unknown model) is a failure, never a pass.
[ "$(_eval_judge claude learn- "$F/claude-empty.jsonl" | awk '{print $NF}')" = 0 ] || fail "empty claude record judged as pass"
[ "$(_eval_judge codex council- "$F/codex-failed.jsonl" | awk '{print $NF}')" = 0 ] || fail "failed codex turn judged as pass"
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
echo "PASS: skill trigger eval parsers"
