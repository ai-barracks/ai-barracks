#!/usr/bin/env bash
# 1.11.0 (issue ai-barracks-cc#1 "Git 초기화가 안된 Barrack"): `aib init` makes a
# folder that is in no git repository a repository (`git init`, no commit), leaves
# one inside a repository as it is, and skips git with --no-git. The preview
# (`aib init --dry-run [--json]`) says which of these init will do.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL: $1"; exit 1; }
pass() { echo "PASS: $1"; }
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
export HOME="$TMP/home" AIB_CODEX_HOOKS=0 AIB_NO_UPDATE_CHECK=1 AIB_CLAUDE_SETTINGS="$TMP/home/claude-settings.json" \
       AIB_REGISTER_FORCE=1 AIB_REGISTRY="$TMP/home/.aib/barracks.json" CODEX_HOME="$TMP/codex-home" \
       GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
unset GIT_DIR GIT_WORK_TREE GIT_CEILING_DIRECTORIES
mkdir -p "$HOME"
AIB="$ROOT/bin/aib"
command -v git >/dev/null 2>&1 || { echo "SKIP: git not installed"; exit 0; }
# The temp folder itself must be in no repository for these cases to mean anything.
git -C "$TMP" rev-parse --show-toplevel >/dev/null 2>&1 && { echo "SKIP: $TMP is inside a git repository"; exit 0; }
real() { (cd "$1" && pwd -P); }

# --- 1. a folder in no repository becomes one -------------------------------------
"$AIB" init "$TMP/a" --dry-run --json > "$TMP/a.json" 2>/dev/null || fail "dry-run"
[ -e "$TMP/a" ] && fail "dry-run created the folder"
jq -e '.git == {state: "init", toplevel: null, message: null}' "$TMP/a.json" >/dev/null || fail "preview git: $(jq -c .git "$TMP/a.json")"
"$AIB" init "$TMP/a" --dry-run 2>&1 | grep -q 'git .*init — a new repository, no commit' || fail "text preview has no git line"
out=$("$AIB" init "$TMP/a" </dev/null 2>&1) || fail "init: $out"
[ -d "$TMP/a/.git" ] || fail "no .git after init"
[ "$(git -C "$TMP/a" rev-parse --show-toplevel)" = "$(real "$TMP/a")" ] || fail "repository root is not the barrack"
git -C "$TMP/a" rev-parse --verify -q HEAD >/dev/null && fail "init made a commit"
grep -q 'Git repository initialized' <<<"$out" || fail "init did not say it made a repository"
# Sessions' liveness files stay out of git (the .gitignore init lays down).
git -C "$TMP/a" check-ignore -q sessions/.live/x.status || fail ".gitignore does not cover sessions/.live in the new repository"
jq -e '.git.state == "existing"' <("$AIB" init "$TMP/a" --dry-run --json 2>/dev/null) >/dev/null || fail "second preview is not existing"
out=$("$AIB" init "$TMP/a" </dev/null 2>&1) || fail "second init"
grep -qi 'git' <<<"$(grep -v gitignore <<<"$out")" && fail "re-init at the repository root talked about git: $out"
pass "no repository: init runs git init (no commit), preview says init; re-init leaves it"

# --- 2. inside a repository: no nested repository ----------------------------------
mkdir -p "$TMP/mono/tools"
git -C "$TMP/mono" init -q || fail "fixture repo"
jq -e --arg top "$(real "$TMP/mono")" '.git == {state: "existing", toplevel: $top, message: null}' \
    <("$AIB" init "$TMP/mono/tools/barrack" --dry-run --json 2>/dev/null) >/dev/null || fail "preview inside a repository"
out=$("$AIB" init "$TMP/mono/tools/barrack" </dev/null 2>&1) || fail "init inside a repository"
[ -e "$TMP/mono/tools/barrack/.git" ] && fail "nested repository created"
grep -q "Git: inside the repository at $(real "$TMP/mono")" <<<"$out" || fail "init did not name the enclosing repository: $out"
pass "inside a repository: no nested git init, preview and init name the repository"

# --- 3. --no-git ---------------------------------------------------------------------
jq -e '.git.state == "off"' <("$AIB" init "$TMP/b" --no-git --dry-run --json 2>/dev/null) >/dev/null || fail "preview --no-git"
"$AIB" init "$TMP/b" --no-git </dev/null >/dev/null 2>&1 || fail "init --no-git"
[ -e "$TMP/b/.git" ] && fail "--no-git made a repository"
pass "--no-git: no repository"

# --- 4. variables that point git elsewhere do not redirect it ------------------------
git -C "$TMP/mono" rev-parse --git-dir >/dev/null || fail "fixture"
before=$(cd "$TMP/mono/.git" && find . -type f | LC_ALL=C sort | xargs cksum)
GIT_DIR="$TMP/mono/.git" GIT_WORK_TREE="$TMP/mono" "$AIB" init "$TMP/c" </dev/null >/dev/null 2>&1 || fail "init with GIT_DIR set"
[ -d "$TMP/c/.git" ] || fail "GIT_DIR in the environment stopped init from making the barrack a repository"
[ "$before" = "$(cd "$TMP/mono/.git" && find . -type f | LC_ALL=C sort | xargs cksum)" ] || fail "GIT_DIR made init touch another repository"
pass "GIT_DIR/GIT_WORK_TREE in the environment are ignored"

# --- 5. git cannot tell (dubious ownership, any language): left as it is -----------
# A git that answers in Korean unless LC_ALL=C, and refuses like a repository owned by
# someone else does.
mkdir -p "$TMP/shim"
cat > "$TMP/shim/git" <<'SHIM'
#!/bin/sh
for a in "$@"; do
    case "$a" in
        rev-parse)
            if [ "${LC_ALL:-}" = C ]; then echo "fatal: detected dubious ownership in repository at '/x'" >&2
            else echo "fatal: '/x' 저장소의 소유권이 의심스럽습니다" >&2; fi
            exit 128 ;;
        init) echo "init ran" > "$GIT_SHIM_LOG"; exit 0 ;;
    esac
done
exit 0
SHIM
chmod +x "$TMP/shim/git"
export GIT_SHIM_LOG="$TMP/shim.log"
jq -e '.git.state == "unknown" and (.git.message | contains("dubious ownership"))' \
    <(PATH="$TMP/shim:$PATH" "$AIB" init "$TMP/d" --dry-run --json 2>/dev/null) >/dev/null || fail "preview when git cannot tell"
out=$(PATH="$TMP/shim:$PATH" "$AIB" init "$TMP/d" </dev/null 2>&1) || fail "init when git cannot tell"
[ -e "$GIT_SHIM_LOG" ] && fail "init ran git init although git could not tell"
grep -q 'could not tell' <<<"$out" || fail "no warning when git could not tell: $out"
# A repository-less answer in another language would read as "not a repository" only in English.
cat > "$TMP/shim/git" <<'SHIM'
#!/bin/sh
for a in "$@"; do
    case "$a" in
        rev-parse)
            if [ "${LC_ALL:-}" = C ]; then echo "fatal: not a git repository (or any of the parent directories): .git" >&2
            else echo "fatal: 깃 저장소가 아닙니다 (또는 상위 디렉터리 중 하나도): .git" >&2; fi
            exit 128 ;;
        init) echo "init ran" > "$GIT_SHIM_LOG"; exit 0 ;;
    esac
done
exit 0
SHIM
LANG=ko_KR.UTF-8 PATH="$TMP/shim:$PATH" "$AIB" init "$TMP/e" </dev/null >/dev/null 2>&1 || fail "init with a Korean git"
[ -e "$GIT_SHIM_LOG" ] || fail "a git answering in Korean was not read as 'not a repository'"
pass "git cannot tell: warned, no git init; its answer is read in English"
