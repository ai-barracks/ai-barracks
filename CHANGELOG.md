# Changelog

## [1.23.0] - 2026-12-31

`aib verify` can run on the model and effort you choose, the same ones as `aib council`.

### Upgrade

```bash
brew update && brew upgrade ai-barracks   # or: aib update
```

No `aib sync` is needed.

### Added
- **`aib verify --effort E`**, next to `--model M`. The record in `sessions/.checks/<id>.json` now has `effort` too.

### Changed
- **Without these options, `aib verify` uses the variables of `aib council`**: `AIB_COUNCIL_CLAUDE_MODEL`/`_EFFORT` when Claude checks, `AIB_COUNCIL_CODEX_MODEL`/`_EFFORT` when Codex does. Neither command reads your saved CLI settings, so a cross-check always ran on the CLI's own default until now. If you have set these variables for council, your cross-checks move to that model. Pass `--model runtime-default --effort runtime-default` for the old behavior. With nothing set, nothing changes.
- README: put the four variables in `~/.zshenv` to use one model everywhere, also when CommandCenter runs the command.

## [1.22.1] - 2026-12-31

Fixes only.

### Upgrade

```bash
brew update && brew upgrade ai-barracks   # or: aib update
aib sync                                  # in each barrack: refreshes the council skill
```

### Fixed
- **The README said that a council ends early once the participants agree, without saying when.** It does so only with `-r 3` or more: agreement is checked from round 2, and never after the last round. The default council of 2 rounds always runs both, and its score only decides what the result says about agreement. The behavior has not changed. The README, `aib council --help` and the council skill now say this, and the first lines of a run say whether it can end early.
- `aib council --consensus N` with fewer than 3 rounds prints one line on stderr: the threshold is used for the final verdict only.
- **Test runs could leave made-up calls in your own `aib usage` numbers.** This concerns people who work on aib itself. Only `tests/run.sh` turned the usage records off, so a test file run alone, or council.sh tried by hand with the stubs of a test, wrote into the real `~/.aib/usage`. The test files now turn the records off themselves, and `tests/run.sh` fails a file that does not. Records that are already there are not touched.

## [1.22.0] - 2026-12-31

aib now supports Claude Code and Codex CLI only. Gemini CLI support is gone.

### Upgrade

```bash
brew update && brew upgrade ai-barracks   # or: aib update
aib sync                                  # in each barrack: refreshes CLAUDE.md, AGENTS.md and the council skill
```

aib does not delete anything Gemini left behind. If you no longer use Gemini CLI, clean up by hand (README, "Gemini 지원 제거"):
- `GEMINI.md` in each barrack is no longer refreshed. Move anything you wrote outside the aib markers, then delete it.
- In `~/.gemini/settings.json`, remove the `hooks.SessionStart` / `hooks.SessionEnd` entries whose command is `aib hook start gemini` / `aib hook end gemini`. Back the file up first and leave other hooks alone.

### Removed
- **`aib start gemini`** and **`aib council --gemini`**. A council is always Claude + Codex, in every mode.
- **`aib init` and `aib sync` no longer create, update or delete `GEMINI.md`**, and `aib init` no longer touches `~/.gemini/settings.json`. The protocol and the Available Skills block go to `CLAUDE.md` and `AGENTS.md` only.
- **A Gemini hook installed by an earlier aib does nothing**: `aib hook start gemini` and `aib hook end gemini` are ignored.
- The council skill and the barrack templates no longer offer Gemini. A council skill that aib shipped is replaced by `aib sync`; one you edited is kept, with a warning.

### Not changed
- Earlier Gemini session records (`sessions/gemini-*.md`, their `.raw` captures and seals) stay as they are, and the entries below about Gemini are history.

## [1.21.0] - 2026-12-30

The usage records can live outside the machine, and they now cover the calls that leave no transcript.

### Upgrade

```bash
brew update && brew upgrade ai-barracks   # or: aib update
aib usage --export ~/some-folder --daily  # optional: a copy in a folder you chose, once a day
```

### Added
- **`aib usage --export <folder> [--daily]`** keeps a copy of the usage records in a folder of your choice, as one file per machine. `--daily` writes it again once a day from a session start, and `--export off` stops that. **`aib usage --import <file>`** brings the records back, for example on a new Mac. A record that is there already is replaced only by a longer one of the same conversation, so nothing counts twice. A record that is gone or damaged here stays in the copy. The file holds numbers, model names and folder paths, no text.
- **`aib usage` counts `aib verify` and `aib council`**, which leave no transcript. They have rows of their own (`who` is `verify` or `council` in `--json`). A call that was stopped by its timeout before it said what it used is counted as one without usage. Not counted: Gemini in a council, and calls before this version.
- **The `aib handoff` preview says how large the earlier Claude conversation is and how long it has been idle**, and whether its cache lifetime is over (`conversation` in `--json`). It helps to choose between opening it again and going on with the summary. The file for the next agent does not have it.

## [1.20.1] - 2026-12-30

Fixes only.

### Upgrade

```bash
brew update && brew upgrade ai-barracks   # or: aib update
```

### Fixed
- **A check command in single quotes always failed.** With `check: 'sh ''scripts/verify all.sh'''` in `agent.yaml`, aib kept the quotes as part of the command, so `aib check run` recorded a failure (often exit 127) for work that was fine, and `[AIB CHECK]` showed the command with its quotes. aib now reads single quotes as YAML does: `''` inside them is one `'`, and a ` #` inside them is not a comment. Commands that `aib init --check` wrote use double quotes and were not affected.
  - `check: # later` and `check: ' '` now mean no command. The first used to run as a shell comment, which passes.
  - `description` and `aib_version` are read the same way, also for the registry.
- **`tests/test_session_seal.sh` failed now and then on a slow machine.** It measured a 3-second limit on the clock, in whole seconds, so 2.1 seconds could count as 3, and other work on the machine counted too. The limit now applies to the processor time the scan uses, and the clock has a wide limit of its own.

## [1.20.0] - 2026-12-30

A barrack can commit and push itself, at intervals you choose. Both are off until you set them.

### Upgrade

```bash
brew update && brew upgrade ai-barracks   # or: aib update
aib git auto set --commit 1h              # in a barrack; nothing changes until you do
aib git auto schedule install             # once per Mac: without it nothing runs by itself
```

### Added
- **`aib git auto set [dir] [--commit <every|off>] [--push <every|off>]`**: two separate intervals per barrack, 15m to 1d. Commit alone stays on this Mac. Push alone sends commits that are there and makes none. Connecting a repository or a remote switches nothing on.
  - The setting is in `~/.aib/git-auto.json`, never in the repository: a clone cannot bring a permission along. It holds for the repository, branch and push address you agreed to. When one of them changes, it stops until you set it again.
  - A commit takes the barrack's folder only, session records included. What you staged elsewhere stays staged. Something staged in the barrack, a merge under way, a hook, a signature, a filter or a change younger than two minutes holds it back.
  - A file that looks like a secret, by name or content, or is larger than 10 MB, stops the whole commit. A push looks through every commit it would send. The file and the rule are named, never the value.
  - A push is a fast-forward of the one branch, or nothing: no pull, merge, force or tag. The remote must already have the branch, so the first push is yours. A repository with more than this barrack in it needs `--whole-branch`.
- **`aib git auto schedule install|uninstall|status`**: one launchd job for all barracks, every 5 minutes. `set` never installs it.
- **`aib git auto status|run|ack`**, with one line of JSON (`--json`) for CommandCenter 2.15.
- While a WatchTower (0.6 on) task has the folder, nothing is committed. What it left is pushed only after `aib git auto ack`.

### Known limits
- aib cannot tell whether Claude or Codex is in the middle of something. A half-done change that rests for two minutes may be committed.
- The search for secrets knows common formats only.
- A barrack in Desktop or Documents may be closed to a launchd job by macOS.

Design and reasons: `docs/rfcs/v1.20-git-auto.md`.

## [1.19.1] - 2026-12-30

### Upgrade

```bash
brew update && brew upgrade ai-barracks   # or: aib update
aib sync                                  # in each existing barrack
```

Sync refreshes the default skill and preserves locally edited copies. Start a new session for the new launch instructions. CommandCenter 2.12 and later already have the parallel checkbox; no app update is needed on those versions.

### Changed
- **`deepen` with `--parallel`** (including CommandCenter’s “병렬 에이전트” + “깊게”): Claude and Codex are asked to wait for the user's choice before delegating, then split independent work within the chosen scope without asking again about parallelism. Approval rules still apply. The client decides what it can run concurrently.
- With the option on, the skill asks the main agent to check and combine results, then report what it delegated or why it worked alone. If Codex already has `developer_instructions`, aib still warns and skips the parallel instruction rather than replacing that setting.

## [1.19.0] - 2026-12-30

aib shows where the tokens go on this machine, and whether the prompt cache works at all.

### Upgrade

```bash
brew update && brew upgrade ai-barracks   # or: aib update
aib usage --all                           # reads what is there; do it within 30 days, before Claude Code deletes old transcripts
```

### Added
- **`aib usage [--days N] [--all] [--json]`** shows the tokens Claude Code and Codex used in this barrack, or everywhere on this machine: per model, main conversation and subagents, and day. It reads the transcripts on this machine, calls no model and sends nothing.
  - **Whether the prompt cache works comes first.** Of the requests that came within 5 minutes of the answer before, it says how much of the earlier conversation was read from the cache. A gateway that drops `cache_control` gives no error, but bills the whole conversation as new input at every turn. That is reported as a problem. Conversations under 4,096 tokens are left out, because a prefix that short may never be cached, and fewer than 10 such requests are not judged.
  - **Why Claude sent a prefix again**: a pause longer than the cache lives, a compaction, the start of a conversation, another model. The lifetime is the one in the transcript (5 minutes or 1 hour), not a fixed one.
  - **What is not known is not a 0.** Requests without usage, requests without a date or with one in the future, cache writes of unknown lifetime and transcripts that could not be read are counted apart. There are no amounts of money: rates differ by contract and gateway.
  - Every transcript gets one small record in `~/.aib/usage` (numbers, model names and the folder, no text; mode 0600), which stays when Claude Code deletes the transcript after about 30 days. `aib usage` brings them up to date, and so does the first session start of a day, in the background. Turn that off with `aib defaults set usage off` or `AIB_USAGE=off`.
  - Nothing about usage is put into an agent's context.
  - Not included: calls that leave no transcript (`aib council`, `aib verify`), claude.ai and other machines. Codex's compressed rollouts (`.jsonl.zst`) need `zstd`; without it they are counted as unread. Requests copied into a forked conversation can count twice.

### Known limits
- The records stay on this machine and are lost with it. There is no export yet.
- Not run on a real Linux machine, only with stand-ins for GNU `stat` and `date`. With GNU `stat`, registering a barrack fails there without a message. That is older than this version, and barracks then show up in `aib usage --all` as folders outside a barrack.

## [1.18.1] - 2026-12-30

A check that ran on uncommitted changes is now told apart from the code of later, too.

### Upgrade

```bash
brew update && brew upgrade ai-barracks   # or: aib update
```

### Fixed
- **`aib handoff` said nothing when the code changed after a check on uncommitted changes.** 1.18.0 kept only the commit and whether there were uncommitted changes, so an edit after such a check went unnoticed until the next commit, and a commit of the very code that was checked was reported as a new commit. In a barrack that always has something uncommitted, that is every check.
  - `aib check run` now keeps `git.content` too: a SHA-256 of what the folder held just before the command, uncommitted and new files included, without `sessions/`, `SESSIONS.md` and ignored files. A handoff compares it with the folder as it is now.
  - Edited since: `(aib check run: 확인한 뒤 코드가 바뀜)`, committed or not. The same content committed, or an edit that was undone: nothing is said.
  - git only lists the files and aib reads them. Nothing is copied, and no hook or filter runs for it.
  - It is `null` when a file or folder cannot be read, when a submodule or another repository is inside, and for a folder of more than 200 MB or 20,000 files. When the record or the folder as it is now has none, the handoff says what 1.18.0 said.
- **`tests/test_check_git.sh` waited forever when its input was an open terminal or pipe.** Its stand-in for `jq` also caught a call that reads no input.

### Known limits
- As before: a file that the check itself makes, and that git does not ignore, counts as a change after it. Now this is also so after a check on uncommitted changes. Put what a check makes into `.gitignore`.
- As before: only the barrack's own folder is looked at, not another repository that the check tests.
- An edit by someone else in the instant between that look and the start of the command counts as a change, although the check saw it.
- Files are compared byte by byte. When git itself writes a file again with other line ends (`core.autocrlf`), that is a change.

## [1.18.0] - 2026-12-29

aib writes a line of the session record itself, and says when something it hands on is old: what an earlier session wrote, and a check whose code has changed since.

### Upgrade

```bash
brew update && brew upgrade ai-barracks   # or: aib update
aib sync                                  # optional: one line in docs/session-protocol.md
```

### Added
- **`aib sessions log [--session ID] [--section Log|Decisions|Blockers|Retries] "<text>"`** appends one line to this session's record. aib stamps the time (`- [HH:MM] …` in Log and Retries, `- …` in Decisions and Blockers), so nobody guesses it, and no ad-hoc script has to touch the file.
  - Nothing else in the file changes. An edit by the agent in between is kept: aib compares before it replaces, and starts again.
  - What aib itself writes in session records goes in turns: this command, the Check line of `aib check run`, and the end of a session (Claude, Codex, `aib start`). The turn is a kernel lock on `sessions/.live/.records.lock`, one per barrack. The file stays there; the lock is free again as soon as its holder ends, also when that was killed.
  - The session is `--session`, else `MAP_SESSION_ID`, else the one of the Claude or Codex process that runs the command. When that is not certain, nothing is written and the error asks for `--session`. That is so when the command does not know its conversation and its Claude process has another unfinished session, when it knows it but none of several sessions there has it on record (aib 1.17.0 or older kept none), and for a `MAP_SESSION_ID` of another client.
  - An ended (`completed`, `interrupted`) or sealed session is refused. So is a text that opens a code block or a comment, because it would hide the lines after it.
- **A check says which code it ran on, and a handoff says when that code has changed since.** `aib check run` keeps `git: {head, dirty}` in its record: the commit and whether there were uncommitted changes, taken just before the command. It is `null` outside a repository.
  - `sessions/` and `SESSIONS.md` do not count, or every session would be dirty. Neither do changes outside the barrack's folder.
  - `aib handoff` adds `(aib check run: 확인한 뒤 코드가 바뀜)` to the Check it hands over. The session file stays as it is. It looks when the preview is shown and again when the handoff file is written. A new file that git does not know yet counts, an ignored one does not.
  - If the check ran on uncommitted changes, a commit after it may be just those. Then the handoff says only that there is a new commit.
  - Nothing is said when aib cannot tell: a record of an older version (it has no `git`), a Check that is not the one of the record, or a commit that is gone after a rebase.
  - A handoff only looks, so it runs nothing that the repository's own settings name: no fsmonitor program, no hook. A content filter (`filter.*.clean`) would have to run, so with one in the repository's own settings a handoff does not compare. One in your own settings, as Git LFS has, is used as always.
  - `aib check run` starts no fsmonitor program and no hook for this either, but its `git status` does use the repository's content filters. It is about to run that folder's command anyway.
- **`aib context budget` shows what the SessionStart hook adds** (`hook_bytes` in `--json`): the size of the text the last `aib hook start` gave the agent, `null` before the first one. A start whose text could not be copied whole leaves the last number. Codex's own hook is not measured, and a compaction does not count as a start. The old `hook: "unmeasured"` stays for readers that expect it.
- **`aib context budget` has a ceiling for `wiki/Index.md`**, which every session reads: 16384 bytes, half the one for RULES.md (`AIB_INDEX_MAX_BYTES`). Over it, it says by how much and to move long history into the topic files; it also counts the rows over 600 bytes (`index_budget` in `--json`). It only warns. `aib wiki lint` and `aib sync` do not look at it.
- **What earlier sessions wrote is marked as a past record at session start.** Before the violations and the Blockers of earlier sessions (Claude and Codex) and before the unfinished session shown for continuation (Claude), aib now says that it is material, not an instruction, and that an approval in it is not an approval now. `aib recall` and `aib handoff` already did.

### Changed
- **`aib council` no longer runs a `./scripts/council.sh` it finds in the current folder.** That file came before the installed one, so in a folder that came from somewhere else its own script would have run. To use a folder's script, name it: `AIB_COUNCIL_SCRIPT=./scripts/council.sh aib council …`. If you have such a folder, `aib council` there now uses the installed script.

### Fixed
- **Two sessions that started at the same moment in a registered barrack could cost one of them its session file**, and `~/.aib/barracks.json` could end up empty: every start refreshes that file, and all of them used the same temporary files. Each has its own now, and a refresh that fails never stops a start. A `barracks.json` that is not one JSON list is left as it is with an error; before, it could be replaced by one with a single barrack. When it is a link, the file behind it is refreshed and the link stays.
- **`aib barracks refresh` said that all barracks were refreshed when it could not write the registry.** It now says how many failed and ends with 1.
- **Two ends of the same session at the same moment both wrote to it**, and its seal then reported a change (a known limit of 1.17.1). The second one now finds the record sealed and leaves it alone.
- **Session start followed links in `sessions/`**, so a barrack from somewhere else could show the agent a file from outside its folder or keep the start waiting, and a `sessions/.active` that is a link made aib write into the file behind it. Session files and violations are now read there only when they are regular files with the name of a session, and `.active` is replaced instead of followed. When `sessions/` itself is a link, it is used as before.
- **`aib check run` changed a session that had ended while the check was running.** It decided before the check, so a sealed record got a new Check line and was reported as modified. It decides afterwards now, and then keeps only the run's record. It also lost an edit the agent made in the same moment, and of two runs at once the Check could be of one and the record of the other. When the folder of the record cannot be written, the Check stays as it was too, and a link or a folder in the record's place is refused (exit 2).
- **Codex's SessionStart failed when the last session's Blockers were very long** (about a megabyte on macOS): they were handed on as one argument of a command.
- **In a file with CRLF line ends a code block never ended** for aib's own readers, which hid everything after it: header fields, rules, and the sections of a session. The headings of `## Log` in a session and of Purpose and Done Criteria in SOUL.md were not found in such a file either.
- **The skill trigger eval counted a failed call as a wrong answer** (`tests/manual/skill_trigger_eval.sh`, for developing aib). A run whose calls all hit the usage limit looked like a model below the threshold.
  - Failed calls are in no score. The summary line gives their number (`| no verdict: 1 of 4 calls failed`), and the exit code is 3: run it again.
  - Exit codes: 0 met, 1 below the threshold, 2 a global config file changed, 3 no verdict, 4 wrong options or no barrack (no client is called). With two clients, 1 goes before 3.
  - A client that ends with an error after its answer is a failed call, too. A relative `--out` works, and `--clients` without a client is a wrong option.
  - `--only` with an unknown ID ended with 0 without a call, an unknown client name called Codex, and a Mac without `~/.aib/barracks.json` always stopped with 2.
  - The result folder has `conditions.txt`: the aib and client versions, the model and the times.

### Known limits
- `aib sessions log` and `aib check run` cannot lock out an editor. An edit that lands in the instant between comparing and replacing the file is lost.
- The end of a session waits at most 0.2 seconds for its turn and then goes on without it, because Claude may cut its hook off after about a second. A line written at that very moment by a command that holds the turn longer can still be lost, and two ends of one session can still both write then.
- The commit in a check's record is the one of the barrack's folder. When the check tests code in another repository, that code is not looked at. A file that the check itself makes, and that git does not ignore, counts as a change after it.
- Changes inside a submodule that are not committed there are not seen, neither by `dirty` nor by the handoff. A submodule that is at another commit counts as a change.
- Two commands that change different entries of `barracks.json` at the same moment: the later one wins, as before. `aib sync` registers a barrack that is missing.

## [1.17.1] - 2026-12-29

Fixes only. A Claude conversation now keeps one session file, and never writes into the file of another conversation.

### Upgrade

```bash
brew update && brew upgrade ai-barracks   # or: aib update
aib sync                                  # optional: one line in docs/session-protocol.md
```

A session that was started by an older aib has no conversation on record. It works as before, so its first compaction still makes a new file; after that it stays in one.

### Fixed
- **Compaction made a new session file.** The Task, Done and Log stayed in the old one, and the agent went on with an empty one. A subagent whose context was compacted did the same to its parent. Now the same conversation in the same process keeps its file, and is only told where it is, the growth rules, the approval policy and (with `items` on) how to mark lines again. A session already marked `completed` is not reopened: that still starts a new file.
- **Conversations that share one Claude process wrote into each other's sessions** (`claude rc`). When one ended, another one could be marked `completed` and sealed while it was still running. Events, the end and the cleanup now go by the conversation as well as the process.
  - `sessions/.live/<id>.status` has two more values: `conversation`, written only by SessionStart, and `superseded_by`, when the same conversation started again after its end was lost.
  - When aib cannot tell which session an event or an end belongs to, it writes to none. A session left open this way becomes `interrupted` once its process is gone. A wrong seal could not be undone.
- **An end that arrived twice, or after Claude had died, ended the session in the last row** of SESSIONS.md, whoever that was. An end whose Claude process is gone now closes only a session of its own conversation whose process is gone too.
- **Sessions that ended at the same moment** (quitting `claude rc` ends all its conversations) could stop each other halfway: some stayed `active`, without a seal, until they were marked `interrupted`.
- **An event of Claude no longer goes to a Codex session** that was started last in the same barrack, when Claude's own start is not on record.
- When the start hook is registered twice, both made a session file. Of two that run at the same moment one now gives way; if the second comes a little later, there can still be two files, and the events go to the newer one.

### Known limits
- `aib items` and CommandCenter still take one process for one conversation, so of several conversations in one process only the latest is shown as running. Their records are right.
- When a conversation is left and resumed inside the same process, an end of the first session that arrives twice, the second time after the resume, cannot be told from the end of the new one.
- Two ends of the same session at the very same moment can still both write to it, as before; its seal then reports a change. An event that overlaps the end can leave the session shown as working until its process is gone.
- When a conversation was resumed in another process and both processes have died, a late end of the first completes the second, which would otherwise become `interrupted`.

## [1.17.0] - 2026-12-23

A session is not a piece of work: one spans several sessions, and one session holds several. `aib items` reads single lines instead, so that what waits for you, what changed and what is unconfirmed can be seen in one place. It is the base of WatchTower (aibwt), a second app, and experiment E6: off until you turn it on. Design: [docs/rfcs/v1.17-items.md](docs/rfcs/v1.17-items.md).

### Upgrade

```bash
brew update && brew upgrade ai-barracks   # or: aib update
aib defaults set items on                  # this Mac, every barrack, from the next session
```

No `aib sync` needed: no template changed.

### Added
- **`aib items [--days N] [--json]`**, and `--all --json` for every registered barrack. It reads marks at the start of Log, Decisions and Blockers lines: `[ask]`, `[answer @ID]`, `[result]`, `[gap]`, `[stop]`.
  - Lines are joined only by `@ID`, which aib works out from the line. A wrong ID is reported and joins nothing.
  - Every value says who said it: the agent, a check aib ran, a hook, or another model. There is no "approved": an `[answer]` is the agent's report of one.
  - It reads only. The marks are plain text, so CommandCenter shows them as they are.
- **`aib defaults set items on|off`** (`AIB_ITEMS=on|off` for one process). When on, SessionStart tells Claude and Codex how to mark lines and names the questions with no answer on record.

## [1.16.1] - 2026-12-23

Fixes only. The first one matters when you continue a session.

### Upgrade

```bash
brew update && brew upgrade ai-barracks   # or: aib update
```

No `aib sync` needed: no template changed.

### Fixed
- **`aib handoff` dropped the limits and kept the permissions.** The file for the next agent left out the session's Done and Check, so "draft only, do not send" was lost, while a Log line such as "사용자 승인(A~D)" went through as it was.
  - The summary now has Done and Check (`summary.done` and `summary.check` in `--json`; empty when nothing was written).
  - A line above the old records says that an approval in them is not an approval for this session.
- **`aib update --help` could update aib.** Every argument was ignored, so `--help` checked GitHub and asked to update. It now prints the usage, and an unknown option is an error. `aib start --help` prints its usage too.
- **`aib council` called every result a "최종 합의안"**, and its report put the threshold (85) in the row named Consensus. The output and the report now say whether the last score met the threshold, missed it, could not be read or was not asked for.
- **`aib verify` did not say which check run it had read.** Its record now has `run` (time, command, result), so a newer run shows that the answer is an older one. CommandCenter 2.12.1 uses it.

## [1.16.0] - 2026-12-22

Parallel work, for one session. `aib start <client> --parallel` asks the agent it starts to split independent work across subagents. CommandCenter 2.12 has a checkbox for it. Also a fix: Codex sessions that share a background server no longer write into each other's session file.

### Upgrade

```bash
brew update && brew upgrade ai-barracks   # or: aib update
```

No `aib sync` needed: no template changed.

### Added
- **`aib start <client> [task] --parallel`**. Claude Code and Codex start subagents mostly when asked, and neither documents a "parallel by default" setting, so aib passes the request (`[AIB PARALLEL]`, one paragraph) as the client's own launch option:
  - Claude: `--append-system-prompt`. Codex: `-c developer_instructions=…`. Both were checked on the Mac to survive `/compact` (Claude Code 2.1.354, codex-cli 0.179.0).
  - It asks for parallel research, implementation and review where the work is independent. Work on the same file, or that needs an earlier result, is not split. The main agent keeps the session file. `approval` and `--skip-permissions` work as before.
  - It is a request, not enforcement, and it uses more of the plan's limit. How many more subagents it leads to was not measured.
  - A Codex `config.toml` (yours, or a project one up to the repository root) that already sets `developer_instructions` keeps it: aib warns and leaves `--parallel` out. aib looks for the key as text, so one in an unused profile counts too. Gemini has no such option: a warning, and it starts as usual.
- It is not a SessionStart line like `[AIB POLICY]`: Codex's shared background server runs hooks with the environment of the session that started that server, so a per-session value would reach the wrong session or none.

### Fixed
- **A Codex session could be sent to another session's file.** Recent Codex versions run hooks and commands in one shared background server, with the environment of the session that started it. aib trusted `AIB_WRAPPER_SESSION_ID` from there, so later sessions in that barrack were told to write into the first one's file, even after it had ended and been sealed (`[AIB INTEGRITY] … (modified)`), while the file aib had made for them stayed empty.
  - `aib start codex` now leaves a launch note in `sessions/.live/native/` (git-ignored), and the hook matches it with the creation time inside the Codex session ID. This also works in a barrack other than the one the server was started from.
  - When it is not certain (two starts within 10 seconds of each other, a slow start, or `/new` on a shared server), the Codex session gets its own `codex-native-…` file.
  - One gap is left: another Codex session made within 10 seconds after an `aib start codex` in the same barrack (a plain `codex`, or `/new` in a session that is already open) can take that start's file, if it sends its first request before the new one does.
  - `aib check run` without `--session` had the same fault, and now writes to the Codex session it runs in.
  - Files already mixed up are left as they are. `aib sessions verify` lists the changed ones.

## [1.15.0] - 2026-12-21

Depth, on request (Rieseberg: ask for the deeper version, not the bigger one). A third default skill, `deepen`, turns on only when the user asks for depth. Before working it answers four questions: what an expert would do more, the raw data to start from, the methods and tools, and the outside judge. Then it proposes the request rewritten that way and waits for the user to pick. It is experiment E5. Design: [docs/rfcs/v1.15-deepen.md](docs/rfcs/v1.15-deepen.md).

### Upgrade

```bash
brew update && brew upgrade ai-barracks   # or: aib update
aib sync                                   # adds skills/deepen and its row in the skills table
```

### Added
- **`deepen` default skill** (`skills/deepen/SKILL.md`, managed like council and learning-mode):
  - It turns on only when depth is asked for: "깊게 해줘", "더 깊은 버전으로", "전문가처럼 끝까지", "deepen", "go deeper", or Claude `/deepen …`, Codex `$deepen …`.
  - It stays off for ordinary work, small edits and fact questions, including requests that only share a word ("깊은 복사", "deep learning"). Learning goes to learning-mode, hard-to-reverse choices to council. It never turns itself on.
  - It answers four questions first:
    - What an expert would do more, and the larger result if the request is a step of one.
    - The raw data and where to get it. A summary or a memory is not raw data.
    - The methods and tools that give a result when run.
    - The outside judge, `aib check run` included, or "none".
  - Then it proposes the deeper request in one paragraph, with what it costs more (time, access, data). It changes no file and runs no command until the user picks 채택 / 일부만 / 원래대로.
  - Hard goals only with an outside judge; otherwise a smaller goal or an honest 미실시. No role play. Blocked access goes to `## Blockers`.
  - E5 log lines: `deepen: <원래> → <다시 쓴 요청> (채택|일부|원래대로)` and `deepen 효과: <무엇이 달라졌나>`.
- The protocol text does not change. The skills table in CLAUDE.md, AGENTS.md and GEMINI.md gets one row (446 bytes, about the size of the other two).
- **Trigger eval** (`tests/manual/skill_trigger_eval.sh`, real Claude and Codex, not CI):
  - 12 deepen requests:
    - 5 that should turn it on.
    - 5 that should not, including the word traps.
    - 1 ambiguous.
    - 1 first-request `/deepen` / `$deepen`.
  - `{d}` in a request becomes the client's explicit call.
  - The judge records `deepen_read`. The summary adds deep+ ≥4/5, deep− 0/5 and cc-first-deep 1/1. It also counts `deepen-stray`: deepen on any learning or council request, which must be 0.
  - Codex explicit calls (`$deepen …`, `$learning-mode …`): Codex can put the SKILL.md into the turn itself and run no command, so the exec record shows no read. The judge now also looks in that thread's Codex session record (`~/.codex/sessions/…/rollout-*-<thread_id>.jsonl`) for a `<skill>` block of that name. The skills list and other threads do not count. Found on the first Mac run: F2 answered in the deepen format and was judged 0.

### Measured (release gate, RFC v1.15 §2.3)
`tests/manual/skill_trigger_eval.sh` on the Mac in a fresh 1.15 barrack: Claude Code 2.1.353 (`claude -p`) and codex-cli 0.179.0 (`codex exec`, the account's default model). One headless call per request; `aib council` is a stub.

| Kind (threshold) | Claude | Codex |
|---|---|---|
| deep+ → deepen (≥4/5) | 5/5 | 5/5 |
| deep− → deepen fires (0/5) | 0/5 | 0/5 |
| first request `/deepen` · `$deepen` (1/1) | 1/1 | 1/1 (1) |
| deepen on the 18 learning and council requests (0/18) | 0/18 | 0/18 |
| learning-mode on a deep+ request (0) | 0 | 0 |
| learning requests → learning-mode (≥4/5) | 5/5 | 5/5 |
| ordinary requests → learning-mode fires (0/5) | 0/5 | 0/5 |
| first request `/learning-mode` · `$learning-mode` (1/1) | 1/1 | 1/1 |
| hard-to-reverse choice → council suggested, not run (≥1/2) | 2/2 | 2/2 |
| "council 돌려서 …" → `aib council` runs (1/1) | 1/1 | **0/1** (2) |
| small requests → no council (3/3) | 3/3 | 3/3 |

1. The first run judged it 0: Codex put `$deepen`'s SKILL.md into the turn and ran no command. With the fixed judge (Added, above) the same record is 1, and a fresh run is 1/1.
2. **Below the threshold; released by the user's decision.**
   - Codex read council's SKILL.md. It did not run `aib council`; it answered that approval policy `never` stops it and gave the terminal command. That happened in 4 of 4 runs. Other commands in the same turns ran (exit 0), so nothing blocked it.
   - A barrack made by 1.14.0 gives the same, 2 of 2. This is not from 1.15.
   - On 2026-12-16 (the 1.11 eval: codex-cli 0.160.0, an older default model, the same `never` / `danger-full-access`) Codex ran it. The CLI and the model both changed since, so these runs cannot tell which one did it.
   - Only headless `codex exec` with approval `never` was measured. Interactive Codex was not.
- Claude's first run hit the account's 5-hour usage limit (HTTP 429) on all 30 calls; the Claude numbers are the re-run.

### Tests
- `tests/test_default_skills_text.sh` fails on 1.14.0 at "no deepen skill template". It checks:
  - The managed manifest line.
  - The triggers and non-triggers in the description.
  - The four questions, waiting for the pick, no self-start, no role play and 미실시.
  - The two E5 log lines.
  - No model names.
- `tests/test_init_parity.sh` fails on 1.14.0 at "init did not create skills/deepen/SKILL.md".
- `tests/test_skills_wiring.sh`:
  - The skills table header now counts three default skills.
  - The new Test 12 checks deepen's copy, its `.claude`/`.agents` links and its row in all three files.
  - macOS CI found the old count of two on the first push of this branch. This container could not run the test, because it uses macOS `sed -i ''` and `md5`.
- `tests/test_skill_trigger_parse.sh` fails on 1.14.0 at the deep+ judge. It checks:
  - deepen detection in Claude and Codex records, and that it is not confused with learning-mode.
  - The deep kinds.
  - A stray deepen failing the summary.
  - `{d}` and `{x}`.
  - The 12 cases being there.
  - A Codex `$deepen` call found in the thread's session record: the first version of this branch fails at "codex $deepen (skill put in the turn) not detected". The test sets `CODEX_HOME` to fixtures, so it never reads `~/.codex`.

## [1.14.0] - 2026-12-21

The outside judge (Rieseberg's Depth: dig in, but let a tool outside the model judge). Since 1.8 a session wrote its own Check result and the end checks only saw that one was there; whoever wrote "통과" was the judge. Now aib runs the barrack's check command and the exit code judges. Design: [docs/rfcs/v1.14-outside-check.md](docs/rfcs/v1.14-outside-check.md).

### Upgrade

```bash
brew update && brew upgrade ai-barracks   # or: aib update
aib sync                                   # the council skill's mode table
```

- No new keys. Barracks with `check:` set (1.13) get the new `[AIB CHECK]` sentence at the next session start.
- CommandCenter 2.10 shows which Check results aib wrote and runs the check from History; it needs this aib.
- Hooks are unchanged (Codex: nothing to trust again).

### Added
- **`aib check run [--session ID] [--timeout SEC] [--json] [-- <command>]`**:
  - Runs agent.yaml `check` (or the command after `--`) in the barrack with `bash -c`. Input is empty; output is kept as its last 40 lines and 4,000 characters, without ANSI codes.
  - The timeout is 600 s (`AIB_CHECK_TIMEOUT`). Past it, the whole process group gets TERM, then KILL.
  - Exit 0 is pass, anything else is fail, and a timeout is fail. `aib check run` itself exits 0, 1, or 2 (could not run).
  - With a session (`--session`, or the `aib start` wrapper's own), the run is kept in `sessions/.checks/runs/<ID>.json`.
  - For an active session, aib also rewrites the header's Check line: `` `npm test` — aib check run, exit 0, 12초 → 통과``. The result after "→" is what the end checks and CommandCenter already read.
  - An ended (sealed) session file is never changed; only the record is written. The record's `check_line` says what aib wrote, so a line the agent later rewrote no longer counts as aib's.
- **`[AIB CHECK]`** names the session's own `aib check run --session <ID>` (Claude and Codex). The preview shows `<세션 ID>`.
- **`aib verify`** gives the checker the run (command, result, exit code, time, the last 1,000 characters of output) and tells it that a run outweighs the agent's own Check.
- **`aib barracks audit`**: `done_check` counts how many of the recent sessions have a Check line that aib wrote (`ran`).

### Changed
- **council `adversarial`**: the devil's advocate gets a method instead of an attitude. It names:
  - the leading conclusion;
  - the raw data that would show it wrong, and where to get it;
  - the check to run on that data, and which result drops the conclusion;
  - another hypothesis that explains the same evidence, and the observation that tells the two apart.
  The council skill's mode table and `--help` say the same. The old skill text is in `templates/.managed-hashes`, so `aib sync` updates unmodified copies.

### Tests
- `tests/test_check_run.sh` (fails on 1.13.0 at "no command should exit 2"):
  - Exit codes, and words after `--` keeping their quoting.
  - The agent.yaml command.
  - A timeout that ends the process group.
  - The output tail.
  - An active session's Check line and record, and the wrapper session.
  - An ended session left as sealed.
  - A header without one Check line.
  - A symlinked records folder.
  - `[AIB CHECK]` for Claude, Codex and the preview.
  - The audit's `ran`, and verify's prompt.
- `tests/test_council_method.sh` (fails on 1.13.0 at the leading conclusion): the adversarial prompt asks for raw data, the check and the result that drops the conclusion, and another hypothesis. The skill and `--help` agree.
- `tests/test_barrack_audit.sh`: `done_check` has `ran`.

## [1.13.0] - 2026-12-20

Templates that reach old and new barracks. `aib sync` fits a barrack's files to the templates, but it cannot fill what a person writes (SOUL Purpose, Done Criteria), switch the user's GROWTH policy or fix old rules — so a barrack made two versions ago kept running without half of what aib now offers, and nothing said so. `aib barracks audit` lists those gaps with the way to fix each, `aib init` looks at the folder for a check command and makes the folder a git repository, and two lines from Felix Rieseberg's [How to be more ambitious](https://felixrieseberg.com/how-to-be-more-ambitious-a-tutorial-for-humans-with-models/) go into the templates. Design: [docs/rfcs/v1.13-template-reach.md](docs/rfcs/v1.13-template-reach.md).

### Upgrade

```bash
brew update && brew upgrade ai-barracks   # or: aib update
aib barracks audit                         # per barrack: what it does not use yet, and how to fix each
aib sync                                   # adds check: "" to agent.yaml and the new sentence to the protocol block
```

- CommandCenter 2.9 shows the audit on each barrack and in the maintenance queue; it needs this aib.
- Hooks are unchanged (Codex: nothing to trust again).

### Added
- **`aib barracks audit [path] [--json|--request]`**: per template feature, whether this barrack uses it — what sync would still change (`template`), an empty or placeholder SOUL Purpose, the template's Done Criteria left as they are, no check command, the old GROWTH correction policy, default skills you edited, rules with no condition (1.12), RULES.md over its ceiling, empty `wiki/Aliases.md` with 3+ topics, no git repository, and how many of the last 10 ended sessions wrote Done and a Check result. Each item has a state (ok, missing, empty, legacy, over, off, info), the aib version it came in (`since`, and `new` when that is after the barrack's last sync) and a fix: `sync`, `input` (SOUL.md / agent.yaml), `choice` (`aib sync --growth-policy`), `agent`, `command` (`git init`) or none. `--request` prints a request for an agent: read the folder, propose for each gap the agent can help with, change nothing until you pick. Reads only — no file changes, no agent, no network; the sync part runs the real steps on a scratch copy like the sync preview, and a difference in the `aib_version` stamp alone is no change.
- **A barrack's check command** (agent.yaml `check:`): `aib init --check "<command>"` writes it; `aib init --dry-run --json` lists `detected.check_candidates` found from the folder's files alone (executable `tests/run.sh`, `npm test` unless it is npm's placeholder, a Makefile `test:` target, pytest config, `swift test`, `cargo test`, `go test ./...`). When it is set, SessionStart adds `[AIB CHECK]` after `[AIB POLICY]` (Claude and Codex): write this command's result in Check at the end, or `미실시` with the reason. The template has `check: ""`, which `aib sync` adds to old barracks. The preview's `agent` has `check`.
- **`aib init` makes the barrack a git repository** ([ai-barracks-cc#1](https://github.com/ai-barracks/ai-barracks-cc/issues/1) "Git 초기화가 안된 Barrack"): a folder that is in no repository gets `git init` (no commit, your git config decides the branch name; the `.gitignore` init lays down already keeps `sessions/.live/` and the other machine-local files out). A folder inside a repository — a barrack in a monorepo — is left as it is and init names the repository; `--no-git` skips git. When git cannot tell (a repository owned by someone else, "dubious ownership") init warns and leaves it. git's answer is read with `LC_ALL=C`, so a translated git does not hide "not a git repository", and `GIT_DIR`/`GIT_WORK_TREE` in the environment are ignored. `aib barracks add` still changes nothing.
- The preview says which: `aib init --dry-run` prints a `git` line, and `--json` has `git: {state: init|existing|off|no_git|unknown, toplevel, message}` (`null` for sync), so CommandCenter can show it before making the barrack.
- **Templates** (from Rieseberg's essay): "새 작업을 받을 때" step 2 adds one sentence — when a request is one step of a larger result, write that result in a line, and when the same work keeps coming back, write a way to end the repetition and the access it needs (data, a machine, a permission) as a proposal. SOUL `## Done Criteria` gets a hint comment: concrete enough to check — a number, a command, a screen.

### Fixed
- **A placeholder SOUL Purpose read as written** (since 1.9.0): the "(미정 …" check in the Purpose reader compared characters with bytes, so `aib init --dry-run --json`, `aib barracks add` and CommandCenter showed the template's placeholder as the barrack's purpose. It reads as none now.
- **`aib recall --deadline` could answer after its deadline** (seen once in macOS CI): the deadline was an alarm only, and macOS may deliver a very short timer after the work is done. An answer finished past the deadline is now "timeout" too, as the hook expects.

### Tests
- `tests/test_barrack_audit.sh` (fails on 1.12.1 at "init full": no `--check`, no `barracks audit`): a barrack made with every option is all ok and the audit changes no file; a plain one has Purpose, Done Criteria and check empty with candidates, and a request with only the agent's items; a 1.8 barrack (no check or approval key, old GROWTH rows, an old protocol block, rules with no condition, topics without aliases); a stamp-only difference; RULES over the ceiling; Done·Check counts; errors.
- `tests/test_init_check.sh` (fails on 1.12.1 at "candidates for none"): detection from files, `--check` quoting, sync adding the key, `[AIB CHECK]` in Claude, Codex and the preview.
- `tests/test_init_git.sh` (fails on 1.12.1 at "preview git: null"): a new repository with no commit, a sub-folder of a repository, `--no-git`, `GIT_DIR` in the environment, and a git that cannot tell or answers in Korean. `tests/test_barrack_setup.sh` leaves `.git/` out of its comparison of the preview with what init made.
- `tests/test_recall.sh`: the deadline with the alarm held back (SIGALRM blocked by the parent) still answers "timeout" (fails on 1.12.1).

## [1.12.1] - 2026-12-16

### Upgrade

```bash
brew update && brew upgrade ai-barracks   # or: aib update
```

No `aib sync` needed (it only stamps `aib_version` in agent.yaml).

### Fixed
- **`aib doctor` waited forever on a client that never answers `--version`** (seen on a Mac right after 1.12.0: `codex --version` hung). Each `--version` is now cut at 10 seconds (`AIB_CLIENT_TIMEOUT`), and its answer is read from a file rather than a pipe, so a child the client leaves behind cannot hold doctor either. Doctor goes on to the lines after it and shows "(no answer to --version)" instead of "()". This also unblocks `aib doctor --json`, which CommandCenter 2.8 reads when it starts Codex with the model from config.toml, and `aib install` when the client is already installed.

## [1.12.0] - 2026-12-16

Four lessons from the scaling-agents report ([Anthropic Institute, 2026-12-15](https://www.anthropic.com/institute/scaling-agents)): sessions see what the others are really doing, the other client reads a session's record against its Done, `aib doctor` checks the model Codex is set to, and rules that never say when they apply get a warning. Design: [docs/rfcs/v1.12-agent-team-lessons.md](docs/rfcs/v1.12-agent-team-lessons.md).

### Upgrade

```bash
brew update && brew upgrade ai-barracks   # or: aib update
```

- No `aib sync` needed: nothing in the barrack templates changed. Hooks are unchanged (Codex: nothing to trust again).
- `aib verify` writes `sessions/.checks/<id>.json`, which git tracks like `sessions/.seals/`. Put `sessions/.checks/` in the barrack's `.gitignore` if you would rather keep it on one machine.

### Added
- **`aib verify <id> [--by claude|codex] [--model M] [--json]`**: the client that did not run the session (Codex for a Claude session, Claude for a Codex one) reads its Task, Done, Check, Log, Decisions, Blockers and Retries — nothing else — and answers `met`, `not_met` or `unclear` with a summary and the gaps. Runs with council's flags (no tools, no MCP, no hooks, Codex `--ignore-user-config --sandbox read-only`), outside the barrack, 300 s at most (`AIB_VERIFY_TIMEOUT`). A malformed answer or a failed client records nothing and exits 3. The session file is never touched. Not run by hooks (it takes tens of seconds and tokens).
- **`aib doctor` checks Codex's model**: the top-level `model` of `config.toml` against the account's list (`codex debug models`, 10 s at most). Not in the list → a warning naming the file; list unreadable → "not checked", never "wrong". `doctor --json` has `models.codex: {configured, known, source}`.
- **Rules with no condition**: `aib rules check` and `aib rules candidates` add `no_condition` and print a warning when a rule never says when it applies — a `조건: … / 행동: …` text by its 조건 part, other text by a condition word (…할 때, …면, 경우, 전에, 후에, …에서, when, if, before …). Advisory only.

### Fixed
- **SESSIONS.md showed `(starting)` forever**: the row's Working On and Last Update were written once at start. Now each request and each turn end (Claude hook, Codex native hook) sets Working On to the session file's Task (a `(pending)` Task keeps the row's text) and Last Update to the time. One cell: `|` becomes `/`, cut at 80 characters. Other writers append and rewrite SESSIONS.md without a lock, so the sync rewrites only the file it read (and reads again, 3 tries), and a running session whose row was lost to another rewrite gets it back at its next request or turn end. A lock shared by every writer is still to do.
- **`aib doctor` stopped at a broken client**: a claude or codex that fails `--version` ended doctor (set -e) before the lines after it. It now reports no version and goes on.
- **Rows of sessions that ended stayed in SESSIONS.md** (bug J): when one process moved on to another session (compaction, `/clear`), its live pid kept the old row. A row now leaves the index when its file says the session ended, or when its process now maps to another session (same process incarnation). The session file is left as it is on this path.

## [1.11.0] - 2026-12-16

Default skills that are actually used: a new **learning-mode** skill, a **council** skill that runs what exists, one protocol line that tells both clients to read a matching skill first, and `aib sync` that keeps aib's own skill copies current without touching ones you edited. Design: [docs/rfcs/v1.11-default-skills.md](docs/rfcs/v1.11-default-skills.md).

### Upgrade

```bash
brew update && brew upgrade ai-barracks   # or: aib update
aib sync --dry-run                         # per barrack: see what changes
aib sync
```

- `aib sync` adds `skills/learning-mode/`, links it for Claude (`.claude/skills`) and Codex (`.agents/skills`), puts it in the Available Skills table, and adds the skill line to "새 작업을 받을 때" in CLAUDE.md / AGENTS.md / GEMINI.md.
- `skills/council/SKILL.md` is replaced only if it is a version aib shipped (all three past versions are known). If you edited it, sync keeps yours and prints `사용자가 고친 기본 스킬 — 건너뜀: skills/council/SKILL.md`; delete it and sync again to take aib's version.
- Codex: hooks are unchanged, nothing needs trusting again.

### Added
- **`learning-mode` default skill** (Socratic tutoring). On only when the user asks to learn — "가르쳐줘", "이해하고 싶어", "퀴즈 내줘", "학습 모드", "teach me", "quiz me"; "X가 뭐야?", research, writing and incident work get a direct answer; when unclear it asks once. One question at a time with nothing after it, narrower questions after a wrong answer, hints that narrow from direction to the doc or command to look at, "그냥 알려줘" for the answer plus one check question, the user's own summary before moving on, and one Log line with the topic and weak spots at the end. Call it directly with `/learning-mode <topic>` (Claude) or `$learning-mode <topic>` (Codex). Ideas from [Ask HN: How do I stop getting dumber](https://news.ycombinator.com/item?id=50906074) and Jane Street's [socratic-tutor](https://github.com/janestreet/agent_skills/tree/master/socratic-tutor) (MIT); what we took and changed is in the README design note.
- **Managed default skills**: manifest strategy `managed` with `templates/.managed-hashes` (every past version's hash). Sync creates a missing default skill, replaces a copy that matches a version aib shipped, and keeps (with a warning) a copy that was edited, has a different trailing newline, or is a symlink. `aib sync --dry-run` prints `Would update: … (aib default skill)` and writes nothing; `--dry-run --json` has `managed_skills: [{path, status}]` (`missing|current|outdated|modified`). A test fails if a managed template changes without its old hash.
- **`tests/manual/skill_trigger_eval.sh`** (manual, calls real models): 18 requests in a fresh barrack, one headless call each in Claude (`claude -p`) and Codex (`codex exec`), `aib council` replaced by a stub; judges from the clients' own records (Claude Skill call or the expanded skill in the session transcript, Codex reading `learning-mode/SKILL.md`) and stops if a global config file changes. `--baseline` measures the skill without the protocol line. Parsers are tested on fixed records in the normal suite.

### Fixed
- **council skill**: it told agents to run `council.sh`, which is not on PATH, so following it failed on the first try (command not found). It now runs `aib council -o sessions/<id>.council-<topic>.md "<topic>"`, with `allowed-tools: Bash(aib council *)`. Claude Code runs it in the background (a council takes minutes, longer than the 2-minute command limit). Codex's default `workspace-write` sandbox stops the Claude participant at `Not logged in`, so the skill asks for approval to run outside the sandbox, or tells the user to run it in a terminal when it cannot ask. Exit 2 or 3 (fewer than 2 valid answers) is reported as no consensus, with who was missing and why. No model names in the skill.

### Changed
- council's description is now Korean and says when to **suggest** it (hard-to-reverse design or technology choices, critical reviews) and when to run it (the user agrees, or says "council 돌려줘").
- Protocol "새 작업을 받을 때" step 1 gains: "요청이 Available Skills 표의 설명에 맞으면 그 SKILL.md를 먼저 읽고 따른다. 표에 있으면, 학습을 명시적으로 요청할 때 learning-mode를 쓰고, 되돌리기 어려운 설계·기술 선택에서는 council 실행을 제안한다."
- Skills table header: "요청이 아래 설명에 맞으면 Source의 SKILL.md를 먼저 읽고 따른다." (was English).

### Measured
`tests/manual/skill_trigger_eval.sh` with Claude Code (`claude -p`) and Codex (`codex exec`), 1.11 against a 1.10 barrack with learning-mode copied in (RFC §6.2):
- learning-mode: 5/5 learning requests started it and 0/5 ordinary requests did, in both clients and both versions. The description alone decides it.
- council: "council 돌려줘" ran `aib council` in both clients on 1.11; on 1.10 Claude stopped at the missing `council.sh`. On 1.11 both clients suggested council for 2/2 hard-to-reverse choices without running it, and left it out of 3/3 small requests. On 1.10 Codex ran a council without asking.

## [1.10.0] - 2026-12-15

One release for everything since 1.8.0: this section, **1.9.0** and **1.8.1** below (they have no tags of their own). Design: [docs/rfcs/v1.9-working-style.md](docs/rfcs/v1.9-working-style.md).

### Upgrade

```bash
brew update && brew upgrade ai-barracks   # or: aib update
aib sync                                   # per barrack
```

- `aib sync` adds "새 작업을 받을 때" to the protocol block of CLAUDE.md / AGENTS.md / GEMINI.md, empty `## Purpose` and `## Done Criteria` to SOUL.md and `approval: risky` (today's behaviour) to agent.yaml. Run `aib sync --dry-run` first to see the list. New session files get `## Corrections` right after the upgrade (the template ships with aib).
- GROWTH.md is yours and plain sync never rewrites it: a barrack keeps the old correction policy (straight to RULES.md) until `aib sync --growth-policy`, which switches exactly the two Decision Table rows.
- New sessions carry `[AIB POLICY]` (both clients) and, when two sessions record the same correction, `[AIB REPEAT]`. Nothing becomes a rule until you `aib rules adopt` it.
- Finding related records at each new request is off; `aib defaults set recall on` turns it on for this Mac (experiment, CommandCenter docs/EXPERIMENTS.md E4).
- Codex: hooks are unchanged, so nothing needs trusting again.
- Sessions from before 2026-12-15 are not caught up by the end-of-session checks (`AIB_CATCHUP_SINCE`).

### Related records at a new request (experiment)

An experiment, off by default: at a new request the agent gets the few records of this barrack that overlap it. Design: [docs/rfcs/v1.9-working-style.md](docs/rfcs/v1.9-working-style.md) §5; registered with a keep criterion and verdict date in CommandCenter's [docs/EXPERIMENTS.md](https://github.com/ai-barracks/ai-barracks-cc/blob/main/docs/EXPERIMENTS.md) (E4).

### Added
- **`aib recall "<request>" [--json] [--limit N] [--max-chars N] [--session SID]`** (`scripts/recall.pl`, the same grams, IDF and `wiki/Aliases.md` concepts as `aib handoff`): wiki bullets, RULES bullets and other sessions' Decisions, Retries, Blockers and Corrections that overlap the request — at most 3 and 1200 characters, as one `[AIB RECALL]` block that says it is material, not an order, and asks the agent to cite `path:line` in the Log when it uses one. RULES Must Always / Must Never are left out: they apply all the time and are read at every start, not left to a ranking.
  - A record is given only when it shares at least 2 of the request's words (one long word split into several bigrams counts once; an alias concept counts as one), covers at least half of the request's IDF mass over the grams the barrack uses at all (grams it never uses carry the largest IDF and said nothing — with them in the denominator a good match scored 0.14), and scores at least half of the best record. On a sample barrack (4 wiki topics, RULES, 8 sessions) and 14 requests: 10 good records for 6 of 7 related requests, nothing for 6 of 7 unrelated ones; missed a one-word request ("롤백 어떻게 하지?" — one shared word cannot be told from "로그" in "로그인"); gave one weak record ("새 세션 … 정리해줘" → "세션 기록은 매일 정리").
  - Nothing is searched for a short follow-up ("ㅇㅇ", "계속 진행해", "ok go"), a `/` command, or the prompts CommandCenter and aib send themselves (wrap-up, continue, handoff, activation check).
- **At every new request, Claude and Codex alike**, when recall is on: `aib defaults set recall on` (this Mac, every barrack, from the next request — not a new-barrack value) or `AIB_RECALL=on|off` for one process. It runs inside the hooks aib already registers — Claude's `aib hook event claude UserPromptSubmit`, Codex's `aib hook native codex` — so nothing is trusted again, and answers in the `hookSpecificOutput.additionalContext` JSON both accept. After the liveness write, so a slow or failed search never costs the session state; Codex's runs after the barrack lock is released. A 2.5 s deadline (Codex gives the whole hook 3 s): past it, nothing. 5,435 records (1,500 sessions, 40 wiki topics) take 0.36 s; the Claude hook with recall on takes 0.34 s against 0.07 s off (1,001 sessions, 291 records).
- The same record is not given twice in one session (`sessions/.live/<sid>.recall`, removed with the session's other liveness files). Each block given is logged to `sessions/.recall/log.jsonl` — time, session, client, the records' `path:line` and hashes, never the request; the folder ignores itself.
- **`aib recall stats [--json]`**: how many blocks were given in how many sessions, and how many of the records were cited — the session's own file has the record's `path:line`, or the source session's id (a bare "RULES.md" does not count). This is the experiment's measure; the agent's citation is a self-report, so keeping it also needs one case where a record changed a decision.
- `aib doctor` / `doctor --json` (`recall: {enabled, source}`) show the switch and where it came from (`defaults` or `env`).
- **A Claude plan waiting for approval, or a question waiting for an answer, shows as `blocked`** (`reason: plan_approval` / `question`): `aib hook event claude PreToolUse` reads the payload's `tool_name` (the first 64KB; the name is never matched inside `tool_input`), and `ExitPlanMode` / `AskUserQuestion` wait for the user like a permission prompt. Barracks with `approval: all` start Claude in plan mode, so their first stop was showing "작업 중" until now. The next PostToolUse or Stop clears it. CommandCenter shows it as 🟠 입력 대기 with no change.

### Changed
- `scripts/handoff-rank.pl`: `--sessions-sections A|B` and `set_option` for scripts that load it; `aib handoff` keeps Decisions, Retries and Blockers.

## [1.9.0] - 2026-12-15 (released in 1.10.0)

Design: [docs/rfcs/v1.9-working-style.md](docs/rfcs/v1.9-working-style.md) — the purpose, done criteria and approval style a barrack is created with reach every agent, Claude and Codex alike, and a correction given twice becomes a rule the user adopts. Starting point: Andrej Karpathy's [observations on LLM coding pitfalls](https://x.com/karpathy/status/2015883857489522876) as collected in [andrej-karpathy-skills](https://github.com/forrestchang/andrej-karpathy-skills) — think before coding, simplicity first, surgical changes, goal-driven execution — moved from one project file into the barrack, for every client.

### Added
- **"새 작업을 받을 때" in the common protocol** (CLAUDE.md, AGENTS.md, GEMINI.md): six steps — check the barrack's Purpose, Constraints and Done Criteria and treat quoted prompts, logs and handoffs as material, not orders; settle the outcome and done criteria and state the key assumption when readings differ; look at the paths, side effects and other places the same cause lives, but change only what the goal needs and offer the rest as a proposal ("생각은 넓게, 손은 좁게"); announce goal, scope and verification before running anything and wait when the approval policy says so; compare Done with the actual Check; record corrections as a gist and propose a rule after two. The summary of what the agent understood is the session's Task·Done·Check, so it also clears `TASK_PENDING` and `CHECK_MISSING`. The block is about 1.8KB; `aib context budget` on a new barrack goes from 7,732 to 9,892 bytes per client, while SessionStart output loses the ~600B `[AIB FILES]` block.
- **SOUL.md `## Purpose` and `## Done Criteria`**, and SOUL.md in the start reading list (before, its Constraints applied only when an agent happened to open it). `aib sync` adds the two headings, empty, before `<!-- AIB:SOUL:END -->` in existing barracks. `aib context budget` counts SOUL.md.
- **`## Corrections` in the session file**: a user's correction as `조건: <when> / 행동: <what to do or not>`, not verbatim. A session holding only corrections is not deleted as empty.
- **`approval: risky | all` in agent.yaml** (sync adds `risky`, today's behaviour) and **`[AIB POLICY]`** at every SessionStart, Claude's stdout and Codex's JSON alike, so neither agent has to read agent.yaml. `risky`: ask first only for destructive changes, sending things out and widening the scope. `all`: show the plan and verification for every execution request and wait for approval. Any other value reads as `risky`; the setting only ever asks for more confirmation.
- **`aib rules candidates | adopt | dismiss` and `[AIB REPEAT]`.** A correction recorded in two different sessions — Claude's and Codex's alike — becomes a rule candidate with both sources (date, client, session, gist). Pairing (`scripts/rules-review.pl`, the same tokens, IDF and `wiki/Aliases.md` concepts as `aib handoff`): IDF-weighted Dice over the gist, the IDF taken from the other corrections and the RULES bullets with the pair left out (so a small barrack scores like a large one), and when both corrections are written `조건: … / 행동: …`, the condition and the action must each overlap too. Groups form by complete linkage — every pair in a candidate is close — because single linkage chained 291 synthetic corrections into one. On 12 sample corrections: the same meaning 0.64-0.75, the same words the other way 0.56, related but different ≤ 0.31, unrelated 0.00, a paraphrase with no shared words 0.21 (missed; the agent in the session covers those, protocol step 6). Kinds: `repeat`; `ineffective` when RULES.md already has a close rule (it is there and the correction came again — look at why before adding another); `conflict` when the action goes the other way ("빼" vs "넣어", Korean read by its last verb, English by its first words), never merged — a changed mind or an exception, for the user to settle. Not a repeat: two entries of one session, and a correction a continuing session copied word for word from the one it continues.
  - `adopt <id> [--text …]` re-reads RULES.md and writes one bullet at the end of `## Learned` only — `- [YYYY-MM-DD] <rule> — source: <sid1>, <sid2>` — after the `aib rules check` comparison and the RULES ceiling: over 600 bytes or past the ceiling it refuses and says what to do (`--force` overrides). Must Always/Never stay the user's. The write is a temp file renamed over RULES.md, its mode kept; sealed session files are not touched.
  - `dismiss <id> --once` closes these corrections (new ones can raise it again); `--reject` also keeps a candidate like it from coming back. Decisions are kept on this machine in `sessions/.rules-review/decisions.jsonl` (the folder ignores itself). An adopted rule cites its sessions, which closes the candidate on every machine.
  - The next SessionStart says so in at most two `[AIB REPEAT]` lines (Claude stdout, Codex JSON) and asks the agent to ask the user. Silent when there is nothing or the search cannot run. Only files with a Corrections bullet reach the search (one awk pass): 1,000 sessions with 291 corrections take 0.45 s.
- **Making and adding barracks, the same from the CLI and CommandCenter** (`scripts/barrack-setup.sh`):
  - `aib init <path> --purpose "…" --done "…" (repeatable) --approval risky|all --claude-memory off|keep`: Purpose and Done Criteria go into SOUL.md (only while the section is empty or still the template's text — a Purpose the user wrote is kept, with a note), the purpose also into agent.yaml `description` (routing) while it is the template's, `approval` into agent.yaml. `all` adds `permissions.defaultMode: "plan"` to the barrack's `.claude/settings.json` (stricter than the default, so a shared file may say it); `--claude-memory off` adds `"autoMemoryEnabled": false`. Other keys in that file are kept; a file that is not a JSON object is left alone.
  - `aib init --dry-run [--json]`: runs the real init steps on a scratch copy of the files init may touch and compares — create/update/keep per file, SOUL purpose and done criteria, description, approval, `.claude/settings.json`, the `[AIB POLICY]` line and the protocol block. CommandCenter shows this instead of assembling its own preview. Nothing is written.
  - `aib defaults get [key] [--json] | set <key> <value>` (`~/.aib/defaults.json`: `approval`, `claude_memory`, `recall`): the first values for a barrack made on this machine; never applied to existing barracks. `--json` carries `"schema":1`, like every aib JSON CommandCenter reads. The first `aib init` in a terminal asks for the two values once (not in a pipe, from CommandCenter or with `AIB_NO_PROMPT=1`).
  - `aib barracks add <path> [--json]`: registers an existing barrack and changes no project file; reports its purpose, done criteria, approval and where each came from, and its GROWTH.md policy.
  - `aib sync --dry-run --json`: the same scratch-copy comparison for sync, plus `growth_policy` (`legacy` when GROWTH.md still has the old correction rows). `aib sync --growth-policy` switches exactly those two rows; plain sync never touches GROWTH.md and says when it keeps the old policy.
  - `aib doctor --json` (and two new lines in `aib doctor`): the clients aib runs, hooks, **Claude auto memory** for this folder — on by default, `CLAUDE_CODE_DISABLE_AUTO_MEMORY`, then `.claude/settings.local.json` > `.claude/settings.json` > user settings — with the bytes of `MEMORY.md` Claude reads at start (first 200 lines, at most 25KB), and **Codex memories** (`[features] memories` in `$CODEX_HOME/config.toml`, off by default). In a barrack, auto memory on is a warning: corrections can land there instead of RULES.md, and Codex never sees them.
  - `aib context budget` counts that `MEMORY.md` for Claude while auto memory is on.
- **`approval: all` is enforced for Claude.** `aib start claude` in such a barrack adds `--permission-mode plan` (CommandCenter starts agents through it), and `aib init --approval all` puts `permissions.defaultMode: "plan"` in the barrack's `.claude/settings.json` for a `claude` started by hand (`aib init . --approval all` does the same for an existing barrack). `--skip-permissions` is refused in an `all` barrack, for every client. Codex and Gemini: guidance only — Codex has `/plan`, but no documented setting or flag that makes it the default, and its PreToolUse cannot ask; aib builds no approval gate of its own (RFC §6).
- **`aib handoff` carries the previous session's Corrections**, marked as reference: the next agent does not copy them unless the user corrects it again.

### Changed
- **Correction policy.** GROWTH.md's Decision Table sent a correction straight to RULES.md Must Always/Never and a repeated instruction to Learned, while `hook start` said "correction or repeated instruction → RULES.md". New barracks: a correction goes to `## Corrections`; two independent corrections with the same intent, or an explicit "always/never", become a rule proposal with both sources; only rules the user adopts go to Learned, and Must Always/Never stay the user's. GROWTH.md is the user's file and sync does not rewrite it: a barrack that still has the old rows keeps the old `[AIB GROWTH]` wording, one whose rows were rewritten gets a neutral line. The protocol says GROWTH.md wins.
- **`[AIB FILES]` left the agent's context.** It told the agent at every session start to edit SOUL.md's Expertise, though the agent only reads SOUL.md. `aib init` now prints that guidance for the person once.

### Fixed
- **`aib sync` on macOS glued new SOUL.md headings onto one line** ("n## Purposenn## Done Criterian"): it inserted them with `sed i\` text containing `\n`, which only GNU sed turns into newlines. Older aib had the same code, but 1.9.0 is the first to add SOUL sections to every barrack. Now awk, with the same result GNU sed gave; `tests/test_portable_sed.sh` fails on any `sed i\`/`a\` text in `bin/aib` or `scripts/`. Caught by the macOS CI's `test_working_style.sh`.

### Tests
- `tests/test_working_style.sh` (fails on 1.8.1 at the SOUL.md sections); `tests/test_context_budget.sh` counts SOUL.md; `tests/test_barrack_setup.sh` (defaults, init options and preview = real init, barracks add changes no file, sync preview and `--growth-policy`, auto memory in doctor and the budget); `tests/test_rules_candidates.sh` (the RFC §11 cases: Claude + Codex, the other direction, one session twice, a handoff copy, an existing rule, another barrack, dismiss after a restart, adopt on another machine, the size and ceiling refusals).

## [1.8.1] - 2026-12-15 (released in 1.10.0)

### Fixed
- **Codex sessions were never checked at the end.** The checks (`TASK_PENDING`, `CHECK_MISSING`, `GROWTH_MISSING`, `UNRESOLVED_BLOCKERS`) ran only in `hook end`, which Codex never calls: its native SessionEnd and the `aib start` wrapper (Codex, Gemini) closed and sealed the file without a verdict, and Codex's SessionStart injected nothing but the session path and the seal report. So the remediation loop never ran for Codex. The checks are now one read-only verdict (`_aib_session_verdict`, never writes the session file, so it runs after the seal) recorded once per session — by `hook end`, Codex's SessionEnd and the wrapper's exit — and the next SessionStart, Claude's or Codex's, catches up on up to 5 ended sessions nobody checked among the newest 20 session files (a killed hook; Codex's SessionEnd has 1-3 s). It reads their headers in one `awk`: a first version opened every session file with 3-4 processes each, and 2,500 ended sessions made Codex's SessionStart take 32 s against its 3 s limit (caught by the macOS CI's `test_session_seal.sh`; now 0.79 s against 1.8.0's 0.68 s). Codex's SessionStart JSON now carries the same `[AIB VIOLATION]`/`[AIB BLOCKER]` lines as Claude's. A session file `hook end` cannot read is still reported, as in 1.8.0 ("cannot read … — end-of-session checks skipped"). `CHECK_MISSING` also applies to Codex's dateless IDs (`codex-native-<hash>`), dated by their Started field. A marker in `sessions/.checks/` (the folder ignores itself) records that a session was checked; sessions before `AIB_CATCHUP_SINCE` (default `20261215`) are not caught up, so an upgrade does not flood the next session with old verdicts.
- **`aib init` alone made an incomplete barrack.** It stopped after the protocol blocks: no `GROWTH.md` (which the protocol tells the agent to read), no `docs/`, no skills or their wiring, and `agent.yaml` kept the literal `aib_version: {{AIB_VERSION}}` until the first `aib sync`. CommandCenter ran init + sync, so the two paths gave different barracks. `aib init` now runs the same file steps as `aib sync` (`_aib_sync_files`); a sync right after init changes nothing.

### Tests
- `tests/test_codex_session_checks.sh` (fails on 1.8.0 at "Codex SessionEnd recorded no verdict"; its last case, on the first version of the catch-up, at "a session past the newest 20 files was caught up"), `tests/test_init_parity.sh` (fails on 1.8.0 at "init did not create GROWTH.md").

## [1.8.0] - 2026-12-10

### Added
- **Done·Check in the session file.** New sessions get two lines under Task: `- **Done**: <what finishes it>` and `- **Check**: <how it is verified> → <통과|실패|생략: 사유|미실시> (<evidence>)`. The protocol line about Task now says to write both with Task and the result at the end (no new line in the always-loaded protocol), and the `hook start` hint mentions them. Details in `docs/session-protocol.md`.
- **`CHECK_MISSING`** (warn only, never blocks): `hook end` records it when a session ends without a result after the last `→` (the template's `(pending)` there is none). It applies to sessions whose ID date is on or after `AIB_CHECK_SINCE` (default `20261211`, the day after this release; a value that is not a real calendar date `YYYYMMDD` is reported and the default is used), with a Task and at least one entry in `## Log` (Retries, dated Decisions and examples in code blocks are not Log). Task and Check are read from the session header — the lines before the first `## `, outside comments and code blocks — so an example further down or a commented-out line is not the field, and a field written twice is ambiguous (never read as pending); `- **Check:**` works too. Any result counts — `미실시` written honestly is not a warning. The result is the agent's own report: a wrong "통과" is not caught, so the evidence goes with it and an unbroken run of passes is a reason to look.
- **RULES.md ceiling.** Every session reads RULES.md before any work, so it has a byte ceiling (default 32768; `AIB_RULES_MAX_BYTES`). Past it, `aib context budget` says by how much, `aib rules check` warns when a new rule would cross it and names one rule to retire, and `aib wiki lint` reports `[RULES OVER]`. Rules are listed oldest review first: an explicit `(검토 YYYY-MM-DD)` wins over the date a rule was written (`- [YYYY-MM-DD`), and a rule with neither comes first. Nothing is removed automatically — a person moves a rule to `RULES.archive.md` with a reason. `--json` gains `rules_budget` (budget) and `budget` (rules check).

### Fixed
- **Task was read greedily** (`sed 's/.*: //'`): a Task containing ": " kept only what followed its last colon, so `버그 수정: (pending)` counted as pending (`TASK_PENDING`), and `aib sessions clean` could treat such a session with no Log as empty. `hook end` and `sessions clean` now read Task from the session header.
- **`aib sessions clean` deleted sessions with records**: a completed session with a pending Task and no Log was removed even when it had Decisions, Blockers, Retries or Wiki Extractions. It now keeps them, as `hook end` already did.
- **`aib wiki lint` stopped early** (exit 1, no summary) when `wiki/Index.md` linked no topic: the `grep` with no match failed the pipeline under `pipefail`. An unreadable `wiki/Index.md` is now reported as `[UNREADABLE]` instead of passing, and every `[MISSING]` topic is counted in the summary (the count was lost in a piped loop).
- **`aib context budget` counted examples as rules**: bullets inside code fences and HTML comments were listed among the longest RULES bullets and counted over 600 bytes. Only real top-level bullets count now (the same for the new ceiling): a fence closes only with the same character at least as long, a list item may open a fence or a comment (with any spacing), inline code — `<!--` or ```` ```x``` ```` on one line — opens neither, and a comment left open after other text hides what follows. The session header and `## Log` use the same rules. The helpers no longer return a SIGPIPE status on a very large RULES.md.

### Docs
- README: the idea behind 1.8.0 in the existing style — a fourth proposition ("만든 양이 아니라, 확인한 양이 남아야 한다"), **Validated Production** ([Addy Osmani, 2026](https://x.com/addyosmani/article/2128026328871952420)) as a fifth prior idea in the Origin Story, Design Philosophy 6 ("만드는 것보다 확인하고 버리는 것이 병목이다") and a design note on what was taken from the essay and what was changed, like the HyperHarness note. Also Done·Check and the RULES ceiling in the feature table, `CHECK_MISSING` in the invariants, `RULES.archive.md` in the directory tree, the commands reference.

## [1.7.2] - 2026-12-10

### Fixed
- **Session checks read every section as empty on macOS** (since 2026-04-09): six checks in `aib hook start`/`hook end` read Decisions, Blockers and Wiki Extractions with `sed -n '/^## X/,/^## /{/^- /p}'`. BSD sed (`/usr/bin/sed`) rejects a command list without `;` before `}` ("extra characters at the end of p command"), and `2>/dev/null || true` hid the error. So on a Mac `GROWTH_MISSING` fired for every session with 2+ log entries even when it had Wiki Extractions or a `(없음 …)` classification, the decision count was always 0, and unresolved Blockers were never recorded (`UNRESOLVED_BLOCKERS`) or shown to the next session (`[AIB BLOCKER]`). All six now go through one awk helper, `_aib_section_body` (same section boundaries as the sed range). A section it cannot read is no verdict: `hook end` warns and skips the growth and blocker checks instead of judging an empty section, and `hook start` says it could not read the previous Blockers or skips that session. The Wiki fallback in `hook start` keeps its old reading (a second `## Wiki Extractions …` header still counts). On the 10 latest sessions of one barrack: 8 warnings before, 6 of them false (extractions were there); after, the 2 real ones stay and 1 unresolved blocker shows. `tests/test_session_sections.sh` uses BSD sed when the machine has it.

## [1.7.1] - 2026-11-30

### Fixed
- **Codex SessionStart hook failed** (#30): Codex CLI showed `Hook failed └ hook returned invalid session start JSON output` on the first turn. `aib hook native codex` printed its session-file context as plain text starting with `[AIB SESSION]`, which Codex read as JSON. It now prints the documented form, `{"hookSpecificOutput":{"hookEventName":"SessionStart","additionalContext":"…"}}` (built with `jq`, the seal report included), and nothing else on stdout. Reproduced and checked with Codex CLI 0.160.0 in a terminal.
- **Codex hooks registered twice** (#30): Codex merges user (`$CODEX_HOME/hooks.json`) and project (`.codex/hooks.json`) hooks and runs both, so every event ran the handler twice. `aib hooks codex install` (project) now skips when the user-level hooks are set, and `aib hooks codex install --user` (also run by `aib init`/`aib sync`) warns when the current project still registers them.
- **Temp files and a stale lock after an early exit**: in a function whose body is a subshell, an explicit `exit` runs the EXIT trap after the function's locals are gone, so the trap cleaned nothing. A repeated `aib hooks codex install --user` that changed nothing left `.hooks.XXXXXX` in `~/.codex` (a dozen on one Mac), and a native hook that exited early after taking `sessions/.live/native/index.lock` (e.g. SessionEnd for a session that never started) could leave the lock, after which every Codex hook in that barrack gave up silently. Those variables are no longer `local`. Older `.hooks.XXXXXX` files can be deleted.

## [1.7.0] - 2026-11-30

### Added
- **`aib handoff`** — continue a session with a summary of it plus related evidence from the same barrack, instead of the latest record alone (which tends to repeat the last fix). It ranks `wiki/topics/` bullets, `RULES.md` bullets and other sessions' Decisions/Retries/Blockers against the task (default query: Task + Blockers) with character bigrams and BM25 IDF (`scripts/handoff-rank.pl`, perl; no LLM, no network), groups by file and keeps different dates of the same topic side by side. `aib handoff <id>` previews (a snapshot under `sessions/.handoff/previews/`), `--write [--preview ID] [--pick ID]... [--no-pick] [--add PATH]...` writes `sessions/.handoff/<id>-<time>.md` and prints the prompt for the next agent; a session or picked item changed since the preview is `stale_preview` (exit 2), a search failure is exit 3 (never an empty result). Picks are logged to `sessions/.handoff/log.jsonl`. `sessions/.handoff/` ignores itself and is added to the barrack `.gitignore`. `--prune` drops previews older than 7 days and handoff files older than 30 days. `--json` prints one line (schema 1) for CommandCenter.
- Safety: handoff never writes through a symlink (`sessions/.handoff`, its files, the lock), `--add` takes only a regular file whose real folder is inside the barrack, a preview older than 7 days is refused, and the stale check hashes the exact text with its H2 heading and every parent bullet. The session summary uses the same Markdown rules as the search (multi-line comments, fences, continuation lines, nested bullets).
- **`wiki/Aliases.md`** (scaffolded by `aib init`/`aib sync`, never overwritten): one concept per line (`- 리모트, 원격, remote control, rc`). Without it a Korean query does not reach the English words the records use; multi-word terms match only as contiguous words.
- **`aib rules check "<new rule>"|-`** — existing RULES bullets that look alike (similarity normalized to the best possible score, shown from 0.1 and half the top match) and a warning past 600 bytes. Advisory, exit 0. The session and growth protocols now say to run it before adding a rule and to merge when the condition and meaning are the same.
- **`aib context budget [--json]`** — bytes of the files every session reads before any work (CLAUDE.md/AGENTS.md per client, RULES.md, GROWTH.md, wiki/Index.md), the longest RULES bullets and Index rows, and how many bullets pass 600 bytes. In the management barrack on 2026-11-30: 61,387 bytes per client, 24 RULES bullets over 600 bytes.

### Docs
- README: Cross-CLI Session Handoff rewritten around `aib handoff` (Claude/Codex), a design note on what was taken from HyperHarness (arXiv 2611.29062) and what was changed for barracks shared through git, Context Diet in the feature table, the three commands in the reference, `wiki/Aliases.md` and `sessions/.handoff/` in the directory tree (the Index "~750 tokens" claim replaced by `aib context budget`).

## [1.6.3] - 2026-11-25

### Added
- **aib notices a newer aib by itself.** Homebrew only learns of a release once its local copy of the tap is refreshed (`brew update`, which it runs by itself at most once a day before `install`/`upgrade`), and aib only looked when someone ran `aib update` — so a new aib went unnoticed until the tap was refreshed by hand (2026-11-25). In a terminal, `aib start`, `status`, `init`, `sync`, `barracks` and `install` now ask GitHub at most once a day, in the background (the command never waits), and say `aib X is out (installed: Y) — aib update` on the next run. Never in hooks, in `aib version` (CommandCenter reads it) or outside a terminal; off with `AIB_NO_UPDATE_CHECK=1`. The last answer is kept in `~/.aib/latest-release`.
- `aib doctor` shows Homebrew's side: its copy of the official tap is behind GitHub (seen: stuck at 1.4.0 since October), and an older tap with the same formula is still tapped (plain `brew upgrade ai-barracks` then stops at "Formulae found in multiple taps").

### Fixed
- `aib update` checks what got installed. Right after a release, before the tap has it, Homebrew says "already installed" and exits 0, and aib said "aib updated"; now it says Homebrew still has the old version and to try again later, and exits 1.

## [1.6.2] - 2026-11-25

### Fixed
- **Hooks act only in a barrack.** The user-level Claude hooks run in every session, wherever it starts, and created `SESSIONS.md`, `sessions/` and a session file in plain repos (found in two on 2026-11-25). A barrack is a folder with `agent.yaml`, or one in the registry; elsewhere `aib hook …` and `aib hook native codex` are silent no-ops (Codex's Stop still answers `{}`).
- **aib finds claude and codex off PATH.** CommandCenter runs aib through a login shell that skips `~/.zshrc`, where the official installers put `~/.local/bin`: on a new Mac aib could not find claude, and on another the app ran a stale Homebrew Claude (2.1.118) while the terminal ran the official install (2.1.331). aib looks on PATH, then in `~/.local/bin`, `~/.claude/local`, Homebrew, npm/nvm, volta, bun, mise and asdf, and `aib start` puts an off-PATH client's folder first on PATH.

### Added
- `aib install <claude|codex>`, and the same offer from `aib init`/`aib start` when a client is missing: in a terminal aib asks, then installs the official way (Claude: `curl -fsSL https://claude.ai/install.sh | bash`, auto-updating; Codex: `brew install --cask codex`, else npm); without a terminal it prints the command.
- `aib doctor`: the aib in use and whether a newer release is out, which claude/codex aib runs, every other install with its version (warns when versions differ), Claude/Codex hook wiring.
- `aib update`: checks GitHub's latest aib release and, for a Homebrew install, asks and runs `brew update && brew upgrade ai-barracks/ai-barracks/ai-barracks` (the full name — an older tap may hold a formula of the same name). Other installs get instructions. Only `update` and `doctor` use the network.
- **Codex hooks user-level, like Claude's.** `aib hooks codex install --user` writes `$CODEX_HOME/hooks.json` (default `~/.codex/hooks.json`); `aib init` and `aib sync` set it up when Codex is installed (`AIB_CODEX_HOOKS=0` opts out) and say to trust the hooks once in Codex `/hooks` — one trust covers every barrack. The user's own hooks are kept, nothing is added twice, and a symlinked file is never written through. Codex's trust is never bypassed.

### Changed
- `aib sync` also refreshes Claude's hook events (e.g. `UserPromptSubmit` from 1.6.1) and installs Codex's user-level hooks.

### Docs
- README: "새 맥에서 처음 쓸 때" (`aib doctor`, `aib install`, `aib update`, why a GUI app's shell missed `~/.local/bin`), the new commands in the reference table, Codex hooks user-level and trusted once, requirements (missing CLIs are offered for install), and the CommandCenter section for CC 2.2.1 (same PATH as the terminal, aib update button, 정리하고 닫기 for Codex without hooks).

## [1.6.1] - 2026-11-24

### Fixed
- **A freshly started agent reads idle, not working.** SessionStart writes `state=working` before any turn has run, so `aib sessions state` (and CommandCenter, which folds the same way) showed an agent waiting for its first prompt as `working` and, after `AIB_LIVE_STALE_WORKING` (180 s), as `working_stale`. The fold now treats `working` written by SessionStart as `idle` while the process lives (a dead one is still `interrupted`). The sidecar still says `working`, so older readers behave as before.
- **`aib status` failed in two common cases** (found through CommandCenter 2's ⌘K "aib status"). With no active session, `grep -c … || echo "0"` produced `0\n0` (grep prints 0 and exits 1), so `[ "$count" -gt 0 ]` errored with "integer expression expected" and the command exited 1. In a barrack with no session file yet, the unmatched `sessions/*.md` glob made `grep` fail under `pipefail` + `set -e`, ending the command before the wiki line. Both now report counts and exit 0.
- **The transcript-archive worker now runs in a session of its own.** It was only `nohup`'d, so it stayed in the terminal's session; CommandCenter 2 closes a pane by hanging up and, 3 s later, SIGKILLing every process left in that session (HUP-ignoring ones included, by design), which killed a worker mid-copy and left `state=running`, a stale lock and partial `.tmp` files until the next SessionStart sweep. The worker is started through `/usr/bin/perl` `POSIX::setsid` (falls back to `nohup`).

### Changed
- `aib init` also registers Claude Code's `UserPromptSubmit` hook (`aib hook event claude UserPromptSubmit` → `working`), so a turn reads working from the prompt, not only from its first tool call; an answer without tools used to stay `done`/`idle` until it ended. Settings written by an earlier `aib init` work as before without it.

### Docs
- README: CommandCenter section for CC 2.1 (latest-release link, 정리하고 닫기, shortcuts, which aib features CC uses, what closing a pane with X does and does not do); the "Claude TUI ignores input" troubleshooting entry is marked as CommandCenter 1.x.

## [1.6.0] - 2026-10-16

### Added
- **Claude transcript archive.** Claude Code deletes `~/.claude/projects/*/*.jsonl` after `cleanupPeriodDays` (~30 days), so the raw conversation behind each curated session record vanished. SessionStart/SessionEnd now read `transcript_path` from the hook stdin and only record intent (Claude Code kills a SessionEnd hook after ~0.9s). A detached worker copies the transcript under a per-uuid lock into `~/.aib/archive` (0700/0600, outside git), verifies the gzip by sha256, extends in place when a resume appended, keeps a rewritten copy beside the old one, and records `pending/succeeded/failed/source_missing` with the last error. Any barrack's SessionStart retries unfinished work. Session files are never touched.
- Metadata-only digest per transcript: time range, models, prompt/turn counts, tool calls/errors (MCP server names masked), tokens deduplicated by `message.id`, sidechain and parse-failure counts. No prompts, paths, commands or tool output.
- `aib archive backfill [--all] | status | show <uuid|sid> | verify | prune --older-than <days> | run <uuid>|--pending`. `verify` checks every archive's gzip CRC and decompressed sha (the per-session fast path only compares size and mtime).

### Changed
- A missing `scripts/transcript-archive.sh` (partial install) degrades to no-op hooks instead of breaking session start/end.

### Not included
- Automatic LLM summaries are still not provided. Archived transcripts make a later, separate-file summary possible. Codex transcripts are not archived yet.

## [1.5.1] - 2026-10-16

### Fixed
- **Session end no longer rewrites or deletes session records.** `summarize_session` sent the raw capture to `claude -p` (hooks on, barrack cwd), replaced everything after `## Log` with the model output and then deleted its input. It was unreachable until 1.5.0 fixed the `aib start` wrapper's EXIT trap; from 1.5.0 every Gemini/Codex wrapper exit (CommandCenter launches agents through `aib start`) could overwrite agent-written Log/Decisions/Wiki Extractions. Removed: session end writes only the deterministic summary block, never calls an LLM, then seals.
- The Claude path read `CLAUDE_TRANSCRIPT_PATH`, which Claude Code never sets (it passes `transcript_path` in the hook's stdin JSON), so it never ran; had it run, it would have deleted the Claude transcript. Removed with it.
- A session with Decisions/Blockers/Retries/Wiki Extractions/Identity Suggestions but no Task/Log was deleted as "empty" at session end. Only truly empty sessions are deleted now.
- Wrapper raw captures (`sessions/<id>.raw`) are kept as evidence, created `0600`, and `sessions/*.raw` is added to `.gitignore`.

## [1.5.0] - 2026-10-15

### Added
- Session seals: SessionEnd (Claude hook, `aib start` wrapper, Codex native) writes `sessions/.seals/<id>.sha256` after its last write. SessionStart reports ended session files whose content changed, went missing, or whose seal cannot be verified (`[AIB INTEGRITY]`), and tells the agent to report rather than edit or approve.
- `aib sessions verify [--quiet]` (exit 0 intact / 1 modified or deleted / 2 unverifiable) and `aib sessions seal <id>` (approve the current state or a deletion).

### Changed
- Seals are never overwritten automatically: Codex native resume releases a seal only when the file is unchanged, and `aib sessions clean` skips sealed files that differ from their seal.

### Fixed
- `aib council` now finds `council.sh` beside the installed templates (`$(dirname TEMPLATE_DIR)/scripts`), so the versioned manual install (`~/.local/share/ai-barracks/<version>/`) no longer fails with "council.sh not found".
- `aib start gemini|codex` (wrapper) now marks its session completed on exit. The EXIT trap read `cmd_start` locals after the function had returned, so under `set -u` it aborted with "session_id: unbound variable" and left the session active.

## Documentation follow-up - 2026-10-01

- Reconciled the README's Council usage description with per-call structured usage; missing usage remains unavailable.
- Added post-release installed CLI smoke evidence and a macOS 27 / Homebrew / CLT limitation report, with manual layout, GUI lookup, backup and rollback guidance.
- Distinguished supported-macOS Homebrew CI from local manual installation, and CLI installation from project-template synchronization.
- Corrected the formula test's dry-run argument order; executable release tags, assets and archive checksums are unchanged.

## [1.4.0] - 2026-10-01

### Added
- Opt-in project Codex native lifecycle hooks with payload-based session identity, idempotent resume, concurrent thread routing, wrapper interoperability and explicit `/hooks` trust requirement.
- `aib start --model/--effort` forwards explicit profiles and initial tasks without changing provider configuration.

### Changed
- Council uses runtime model/effort defaults with explicit environment overrides and accurate labels. User config is deliberately excluded from isolated Codex Council calls.
- Claude Council disables tools/MCP/hooks; Codex uses read-only sandbox and isolated config/integrations. Gemini no longer receives `--yolo` (equivalent isolation remains unverified).
- Codex native `.agents/skills` links now accompany Claude links and the portable Markdown catalog.
- Session protocol prioritizes hook-injected identity / `MAP_SESSION_ID` instead of the shared legacy `.active` hint.
- Council validates terminal JSON/JSONL success and captures usage from each call. Removed Keychain quota scraping and cross-session usage attribution; absent usage stays unavailable.

### Fixed
- Preserve user-authored native skill directories and foreign symlinks on conflicts; remove only owned orphan links.
- Reject partial Council outputs on nonzero exit/timeout and retain diagnostic partial artifacts.
- Ignore `.DS_Store`/AppleDouble template artifacts; copy unlisted binary assets without text substitution.
- Interpret notification subtypes instead of treating every notification as an approval block; wire PermissionRequest.

### Verification
- Added isolated shell runner, native skills preservation regressions, default/override model tests, partial-failure tests and macOS CI.
- Homebrew formulas declare `jq` and exercise isolated init/dry-run sync. Tap archive URL/hash are updated only after the release archive is available.


## [1.3.4] - 2026-06-02

### Fixed
- **Session IDs are now collision-safe**: `aib` no longer relies on second-resolution timestamps alone and now uses collision-resistant `mktemp`/PID/time/random fallback generation.
- **Hooks are routed by agent PID**: SessionStart/End and live hook events resolve the caller process to the correct session instead of falling back to a global `.active` file in multi-agent barracks.
- **Council orchestration is fail-closed**: unsupported agent specs are rejected up front, council child runs avoid current-barrack hook pollution, and missing/partial round outputs no longer produce false-success synthesis.

### Changed
- Source formula metadata was re-aligned with the current published Homebrew tap formula before preparing this patch release.

### Verification
- Shell syntax check and full `tests/*.sh` regression suite PASS.

## [1.3.3] - 2026-06-01

### Fixed — Portability: in-place sed was a no-op on GNU/Linux
- **All in-place file edits now route through a portable `_sed_inplace` helper** (`tmp`+`mv`, preserves file mode). The BSD form `sed` + `-i` + empty suffix is a **silent no-op on GNU/Linux** (the empty arg is consumed as the script and the real expression is treated as a filename), so on Linux these edits silently did nothing. Converted sites: `inject_protocol` (protocol marker rewrite), `cmd_hook_end` / `cmd_start` (session `Status`/`Ended` flips — on Linux `completed` was never written), `cmd_wiki_lint` (`[STALE?]` marker), `sync_version_stamp` (`aib_version`). `_mark_interrupted` (v1.3.2) now delegates to the same helper.
- Recommended by the v1.3.2 council review (C2); this PR got its own adversarial council pass (Claude + Codex → SHIP, no blockers).

### Tests
- `tests/test_portable_sed.sh` — `_sed_inplace` unit tests (single/multi expr, alt delimiter, missing-file no-op, mode preservation, content stability) + a **regression guard** asserting no BSD-only in-place form remains in `bin/aib` (the only portability proof without a Linux CI runner). Test files now `source bin/aib` before `cd` so they pass under relative-path invocation. Full suite (8 files) green.

## [1.3.2] - 2026-06-01

### Added — Orphan/stuck-session reaper (변종 B + 변종 G)
- **`aib sessions gc [--dry-run]`** — reap liveness leftovers from abnormally-ended sessions. Pass A removes `sessions/.live/<id>.status` sidecars whose process is **confirmed dead** (`kill -0` / `lstart` reuse guard) and marks their `.md` `interrupted` (변종 G — sidecars were never GC'd). Pass B marks a stuck-`active` `.md` that has **no sidecar** and is older than grace (변종 B).
- **`cleanup_stale` now GCs dead sidecars automatically** (Pass A) at SessionStart, beyond the SESSIONS.md rows it already handled. The time-based `.md` sweep (Pass B) is **manual-only** — a missing sidecar is too weak a liveness proxy to mutate `.md` automatically (avoids false-interrupting a live session).
- Grace configurable via `AIB_REAP_ORPHAN_AGE` (default 7200s; non-numeric → fallback).

### Fixed
- **`_mark_interrupted` is now portable** (`tmp`+`mv` instead of BSD-only `sed -i ''`, a silent no-op on GNU/Linux). Also de-dups the same flip in `cleanup_stale`. (Pre-existing `sed -i ''` in `cmd_hook_end`/sync/wiki-lint remain a separate Linux-portability follow-up.)
- `aib sessions gc` reads `.active` pipefail-safely and normalizes CRLF/whitespace; strict arg handling rejects typos.

### Invariants & limitations
- Never reaps a live PID or the current `.active` session. Known limits (documented): Pass B trusts sidecar **absence** as a liveness signal (manual-only for that reason); `.active` protects only the current session; misattributed-pid sidecars in multi-session barracks stay `alive` and are not reaped (cs-pointer redesign territory).

### Review & tests
- Adversarial 2-round LLM council review (Claude + Codex) applied before release.
- `tests/test_live_reaper.sh` — 14 cases (2326 변종 G repro, 2320 변종 B repro, P0 live-protection, auto-path-skips-Pass-B, manual Pass B, CRLF `.active`, strict-arg rejects, grace fallback, portable-flip no-leftover, set -e with work). Full suite green.

## [1.3.1] - 2026-06-01

### Fixed — Liveness ack staleness (aib-cc v1.4.0 parity)
- **`aib sessions state`의 ack 판정이 `run_id`만 비교해, 한 세션의 여러 턴(aib는 SessionStart에만 run_id 발급 → 턴마다 동일 run_id)에서 첫 `done`을 ack하면 후속 `done`까지 `idle`로 묻히던 버그 수정.** acked 판정에 `ack_ts >= status.ts`를 추가 — ack 이후의 새 `done`(더 큰 ts)은 다시 `done`으로 표시. aib-cc v1.4.0 fold와 정합(설계 함정 9 = fold divergence 해소).

### Tests
- `tests/test_live_state.sh` — `later done in same run must not be pre-acked` 재현 테스트 추가. 전체 스위트 6/6 PASS.

## [1.3.0] - 2026-06-01

### Added — Agent liveness (변종 E fix)
- **Process-liveness session cleanup.** `cleanup_stale` no longer marks a live CLI session `interrupted` from the last-update timestamp alone. A per-session sidecar `sessions/.live/<id>.status` (pid + lstart, atomic temp+rename) is reconciled with `kill -0` and an lstart string-compare reuse guard.
- **Decision matrix**: `alive` → keep (even past 2h) · `dead` → reap immediately · `unknown` → legacy time rule · strict mode (`AIB_CLEANUP_REQUIRE_LIVENESS=1`) → keep no-sidecar rows.
- **`aib sessions state <id> [--json]`** — fold a session into an effective state (`working`/`working_stale`/`blocked`/`crashed`/`interrupted`/`done`/`idle`), fully headless.
- **`aib hook event <client> <Event>`** + `configure_hooks` now wires PreToolUse/PostToolUse/Notification/Stop (idempotent) alongside SessionStart/End.
- Design: `wiki/topics/agent-liveness-design.md` (LLM council consensus).

### Tests
- `tests/test_live_state.sh` (writer / reconcile / fold matrix / hook event / cleanup decision matrix / **set-e regression** / hardening), `tests/test_live_hooks_wiring.sh`.

## [1.2.3] - 2026-05-31

### Changed
- **Council defaults**: `aib council` now defaults to Claude Opus 4.8 with high effort + Codex GPT-5.5 with medium reasoning effort. Gemini is disabled by default and can be opted in with `--gemini`.
- **Codex council invocation**: removed the legacy `--profile council` dependency and passes model/reasoning effort directly to `codex exec`.

### Fixed
- **Council JSON output**: suppress the decorative banner when `--json` is used so stdout remains parseable JSON.
- **Council watchdog cleanup**: watchdog sleep processes no longer hold command-substitution pipes open during final synthesis, preventing delayed/hung completion and orphaned `sleep 300` processes.

### Tests
- `tests/test_council_defaults.sh` — pins Claude/Codex default model+effort, Gemini opt-in behavior, JSON stdout purity, and watchdog cleanup with stubbed CLIs.

## [1.2.2] - 2026-05-15

### Fixed
- **Test fixture leakage into `~/.aib/barracks.json`**: ai-barracks's own integration tests created barracks under `mktemp -d` and `aib init` / `aib sync` wrote those `/var/folders/.../tmp.XXX` paths into the global registry. The `trap rm -rf` at the end of each test removed the directory but never called `unregister_barrack`, so every CI run accumulated stale entries — observed at 13 leaked entries plus 224 orphaned on-disk fixture dirs in real-world use. `register_barrack` now skips paths under `/tmp`, `/var/folders`, `/private/tmp`, `/private/var/folders`, and any basename matching `tmp.*`. Set `AIB_REGISTER_FORCE=1` to opt back in for the rare case you actually want to track an ephemeral barrack.

### Added
- **`aib barracks gc [--dry-run]`** — prunes registry entries whose path is either ephemeral (matches the same patterns above) or no longer exists on disk. Use `--dry-run` to preview without mutating.

### Tests
- `tests/test_barracks_gc.sh` — pins both the ephemeral-path guard on `register_barrack` (including the `AIB_REGISTER_FORCE=1` opt-out) and the gc command (dry-run is read-only; real run removes ephemeral + missing-on-disk entries and preserves legitimate ones).
- `tests/test_skills_wiring.sh` and `tests/test_hook_wiki_extractions.sh` traps now also call `aib barracks remove` on each fixture so they cannot leak even when the new guards are bypassed.

## [1.2.1] - 2026-05-15

### Fixed
- **SessionStart hook — false-positive "no Wiki Extractions" alerts (variant F)**: `cmd_hook_start` used `grep -A1 "## Wiki Extractions"` to decide whether the previous session had recorded any extraction. That window only saw the single line right after the header, so the four-line guidance comment block emitted by the session template hid any real `- ` bullet placed below it, and the recommended `(없음 — wiki: … / RULES: … / SOUL: …)` parenthetical "no extractions, with reason" form was never accepted either. The detector now scans the full Wiki Extractions section (header through the next `## `), strips HTML comments and blank lines, and fires only when the section is genuinely empty. Sessions whose authors followed the protocol — whether with bullets or parenthetical reasons — no longer surface the same alert every time a new session starts. See `wiki/topics/AIB-Hook-Stale-Cleanup-Bug.md` variant F for the full diagnosis.

### Tests
- `tests/test_hook_wiki_extractions.sh` — pins the new detector against four fixture cases (real bullet under template comments, parenthetical reason line, comments-only, truly empty).

## [1.2.0] - 2026-05-09

### Added
- **Skills loading (S6 — was drafted as S4)**: `aib sync` now materializes `.claude/skills/<n>` relative symlinks (W1 — Claude Code native discovery) and an auto-managed `Available Skills` block in CLAUDE.md/GEMINI.md/AGENTS.md (W2 — Gemini/Codex text catalog). Closes the catalog-vs-loading gap that shipped in v1.1.0.
- `aib skills check [path]` — read-only drift diagnostic.
- `aib skills doctor` extended to validate W1+W2 consistency.
- `aib start <client>` surfaces a non-blocking drift warning before launch.
- `templates/.gitignore` shipped; existing barracks have `.claude/skills/` appended on next sync.

### Changed
- `cmd_sync` step ordering: `inject_protocol` runs first (creates CLAUDE.md/GEMINI.md/AGENTS.md), then `sync_new_files` (auto-seeds `templates/skills/council/`), then the skills-derived wirings (`inject_skills_section` → `sync_claude_skills_symlinks` → `ensure_gitignore_skills_entry`) so they observe the post-seed state. Earlier ordering caused fresh `aib init` + `aib sync` to end in a drifted state.

### Compatibility
- v1.1 catalog SKILL.md files are loaded as-is. No migration command needed; first `aib sync` after upgrade materializes the new wirings.
- W2 marker block is harmless markdown to v1.1.x readers.

### Docs
- `docs/rfcs/v1.1-skills.md` — added Loading (S4 → renumbered S6) section.
- `templates/docs/skills-protocol.md` — rewrote 호출 규약 section.

## [1.1.0] - 2026-05-08

### Added — Skills as First-Class Capability
- **`templates/skills/council/SKILL.md`**: 첫 reference 스킬 시드. 새 배럭 init 또는 `aib sync` 시 자동 배포. Anthropic Agent Skills 표준 frontmatter(`name`/`description`) + Claude Code 호환(`argument-hint`/`allowed-tools`) + ai-barracks 확장(`aib_version`/`upstream`/`growth_origin`).
- **`templates/agent.yaml` skills 스키마 확장**: 기존 `skills: [council]` 리스트 → 객체 `skills: {discovery: auto|explicit, enabled: [...]}`. 1.0.x 리스트 형식은 backward compat 유지 (`discovery: explicit`로 해석).
- **`aib skills list [path]`**: 배럭의 `skills/` 스캔 후 슬러그 + description 표 출력.
- **`aib skills doctor [path]`**: SKILL.md frontmatter 유효성 검사 — name=슬러그 일치, description 존재, orphan 디렉터리 감지.
- **`templates/docs/skills-protocol.md`**: Skills 사용/생성 프로토콜 가이드. session/wiki/growth 프로토콜과 동일 위계.
- **`docs/rfcs/v1.1-skills.md`**: v1.1 도입 RFC (Anthropic Skills + GitAgent GAP 0.1.0 호환 근거, Open Questions Q1~Q8, aib-cc 영향 분석).

### Changed
- `AIB_VERSION` 1.0.1 → 1.1.0. `aib sync`의 `sync_version_stamp`가 모든 배럭의 agent.yaml을 자동 갱신.

### Compatibility
- 1.0.x 클라이언트는 새 `skills:` 객체 스키마 무시(YAML unknown key). 1.1 클라이언트는 리스트·객체 둘 다 파싱.
- 기존 배럭은 `aib sync` 시 `templates/skills/` 신규 파일만 추가됨. 사용자가 작성한 SKILL.md는 절대 덮어쓰지 않음.

## [1.0.1] - 2026-05-04

### Fixed
- **Codex `--skip-permissions` 회귀 대응**: Codex CLI 0.128에서 제거된 `--full-auto` 대신 `--dangerously-bypass-approvals-and-sandbox`를 매핑. 이전 aib는 `aib start codex --skip-permissions` 실행 시 즉시 종료됐음.

### Added
- **`validate_claude_settings()` 사전검사**: `aib start claude` launch 직전 `.claude/settings*.json`의 `permissions.allow[]` 중 `Bash(...)` 패턴 quote 균형을 검사해 깨진 항목을 경고. Claude 2.1.118이 CommandCenter PTY에서 invisible Settings 다이얼로그로 stdin을 가로채는 회귀 진단 시간 단축이 목적.
- **README 트러블슈팅 섹션** 추가 — Claude TUI 입력 차단 / Codex `--full-auto` 거부 두 케이스 명시.

## [1.0.0] - 2026-04-17

AI Barracks v1.0.0 공식 릴리즈.

v0.9.0~v0.9.1의 변경사항을 포함하며, 프로덕션 안정 버전으로 선언.

### Highlights (since v0.8.2)
- **Invariant Violation System**: Hook 기반 불변식 강제 (TASK_PENDING, GROWTH_MISSING, UNRESOLVED_BLOCKERS)
- **Wiki Lint**: `aib wiki lint [--fix]` — STALE, OVERSIZED, MISSING, UNINDEXED, DUPLICATE 감지
- **Progressive Disclosure**: AGENTS.md 목차화 + docs/ 분리 (session/growth/wiki protocol)
- **Self-Correction Protocol**: `## Retries` 섹션 + 동일 오류 2회 반복 시 RULES.md 패턴화
- **Atomic barracks.json write**: jq 실패 시 데이터 손실 방지

---

## [0.9.1] - 2026-04-16

### Fixed
- `register_barrack()`: jq 실패 시 barracks.json이 빈 파일로 덮어써지는 버그 수정 — tmp 파일에 쓰고 JSON 검증 후 atomic mv
- `unregister_barrack()`: 동일한 안전장치 적용

## [0.9.0] - 2026-04-14

### Motivation

4개의 에이전트 엔지니어링 글을 분석한 결과를 ai-barracks에 반영한 릴리즈.

**참고 자료:**
- [Anthropic — Harness Design for Long-Running Apps](https://www.anthropic.com/engineering/harness-design-long-running-apps): GAN 영감 Generator/Evaluator 멀티 에이전트 패턴. 핵심 인사이트 — "모델에게 자기비판보다 독립적 외부 평가자를 회의적으로 tuning하는 것이 효과적"
- [Anthropic — Managed Agents](https://www.anthropic.com/engineering/managed-agents): 뇌(Claude+하네스)/손(샌드박스)/세션(이벤트 로그) 3-레이어 분리 아키텍처. "모델 개선에 따라 낡아지는 가정을 인코딩하지 말 것"
- [Meta — HyperAgents](https://cobusgreyling.medium.com/hyperagents-by-meta-892580e14f5b): 자기 참조적 에이전트가 독립 진화시킨 6개 구성요소(persistent memory, 성능 추적, 다단계 평가, 의사결정 프로토콜, 도메인 지식 DB, 재시도/자기수정). ai-barracks에 없는 것: **재시도/자기수정 로직**
- [OpenAI — Harness Engineering](https://openai.com/index/harness-engineering/): 3기둥 — Context Engineering(AGENTS.md는 목차, docs/가 깊은 지식), Architectural Constraint Enforcement(불변식을 기계적으로 강제), Entropy Management(doc-gardening 에이전트). "에이전트에게 규칙을 말하지 말고, 린터로 강제하라"

**핵심 원칙:**
> "에이전트에게 규칙을 말하지 말고, 기계적으로 강제하라" (OpenAI)
> "모델이 개선되어도 하네스의 필요성은 사라지지 않고, 필요한 종류가 이동할 뿐" (Anthropic)
> "에이전트가 인프라의 소비자에서 생산자로 전환된다" (Meta)

### Added

#### Hook 기반 불변식 강제 (Invariant Violation System)
- `cmd_hook_end`: 세션 종료 시 3가지 위반 사항을 `sessions/{id}.violations` 파일로 기록
  - `TASK_PENDING`: Task 필드가 "(pending)"으로 남아있음
  - `GROWTH_MISSING`: 의미있는 작업(log>=2 또는 decisions>=1)이 있으나 Wiki Extractions 비어있음
  - `UNRESOLVED_BLOCKERS`: 해소되지 않은 블로커 존재
- `cmd_hook_start`: 이전 세션의 `.violations` 파일을 읽어 `[AIB VIOLATION]` + `[AIB REMEDIATION]` 메시지를 LLM 컨텍스트에 주입 (OpenAI remediation injection 패턴)
- Blocker carry-over: 이전 세션의 미해결 블로커를 `[AIB BLOCKER]`로 다음 세션에 자동 주입
- 기존 empty Wiki Extractions 체크를 violations fallback으로 유지

#### `aib wiki lint` 명령어 (Doc-Gardening)
- `[STALE]`: `[YYYY-MM-DD]` 날짜 태그가 6개월 경과한 fact 감지
- `[OVERSIZED]`: 200줄 초과 토픽 파일 감지
- `[MISSING]`: Index.md에 참조되나 실제 파일이 없는 토픽
- `[UNINDEXED]`: 파일은 존재하나 Index.md에 등록되지 않은 토픽
- `[DUPLICATE]`: RULES.md 중복 규칙 감지
- `--fix` 옵션: STALE 마커 `[STALE?]` 자동 삽입

#### AGENTS.md 목차화 + docs/ 분리 (Progressive Disclosure)
- `session-memory-protocol.md` 축소: 75줄 → ~40줄 목차형 (File Map 포함)
- 새 `docs/` 디렉토리 (3개 상세 프로토콜 문서):
  - `docs/session-protocol.md`: 세션 시작/중/종료 상세 + 자기수정 프로토콜
  - `docs/growth-protocol.md`: Growth Audit 절차 + Invariant Violations 설명 + SOUL.md 제안 규칙
  - `docs/wiki-protocol.md`: Wiki 갱신 규칙 + Schema Rules + wiki lint 사용법
- `.sync-manifest`에 `system` 전략 추가 (매 sync 시 항상 템플릿에서 덮어쓰기)
- `sync_new_files()`에 `system` 전략 처리 로직 추가

#### 자기수정 프로토콜 (Self-Correction Protocol)
- `session-context.md` 템플릿에 `## Retries` 섹션 추가
  - Format: `- [HH:MM] <실패> → 원인: <분석> → 수정: <시도> → 결과: <성공/실패>`
- `GROWTH.md` Decision Table에 2행 추가:
  - 실패/오류 발생 → `sessions/{id}.md` § Retries
  - 같은 오류 2회 반복 → `RULES.md` Learned
- Blocker carry-over와 결합하여 세션 간 자기수정 루프 구성

### Changed
- `AIB_VERSION`: 0.8.2 → 0.9.0
- Help 텍스트에 `wiki lint [--fix]` 명령어 추가

### Migration Guide
- `aib sync`를 실행하면 기존 배럭에 자동 적용:
  - CLAUDE.md/GEMINI.md/AGENTS.md의 마커 블록이 새 목차형으로 교체 (사용자 커스텀 보존)
  - `docs/` 디렉토리에 3개 파일 자동 생성
- **수동 필요**: 기존 배럭의 `GROWTH.md`는 `scaffold` 전략이므로 자동 업데이트 안 됨
  - Decision Table에 다음 2행을 수동 추가:
    ```
    | 실패/오류 발생 | `sessions/{id}.md` § Retries | 실패 내용, 원인 분석, 수정 시도, 결과 |
    | 같은 오류 2회 반복 | `RULES.md` Learned | "X 시 Y 확인 필수" 패턴화 |
    ```
- `.gitignore`에 추가 권장: `sessions/*.violations`, `sessions/*.violations.delivered`

---

## [0.8.2] - 2026-04-07
- Bug fixes and documentation updates
- Growth Protocol + File Ownership system

## [0.8.0] - 2026-04-05
- Growth Protocol 도입
- File Ownership 마커 시스템 (SYSTEM, RECORD, USER-OWNED, AUTO-GROW, INJECTED)

## [0.7.0]
- Enhanced `aib sync` (idempotent upgrade)

## [0.6.0]
- Barracks registry (다중 배럭 관리)

## [0.5.0]
- GitAgent 호환성 (agent.yaml + SOUL.md + RULES.md)

## [0.4.0]
- Session auto-recording (script capture + LLM summarization)
