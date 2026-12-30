# Shared by tests/test_git_auto_*.sh (sourced, no test of its own).
# 1.20 `aib git auto`: commit and push at intervals the user chose per barrack. Real git in
# temporary repositories with a local bare remote; no network, and launchctl is a stand-in.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL: $1"; exit 1; }
pass() { echo "PASS: $1"; }
command -v git >/dev/null 2>&1 || { echo "SKIP: git not installed"; exit 0; }
TMP="$(cd "$(mktemp -d)" && pwd -P)"; trap 'rm -rf "$TMP"' EXIT
export HOME="$TMP/home" AIB_CODEX_HOOKS=0 AIB_NO_UPDATE_CHECK=1 AIB_CLAUDE_SETTINGS="$TMP/home/claude-settings.json" \
       AIB_REGISTER_FORCE=1 AIB_REGISTRY="$TMP/home/.aib/barracks.json" CODEX_HOME="$TMP/codex-home" \
       GIT_CONFIG_GLOBAL="$TMP/home/gitconfig" GIT_CONFIG_NOSYSTEM=1 AIB_LAUNCHCTL="$TMP/launchctl" AIBWT_HOME="$TMP/wt" AIB_GIT_AUTO_SETTLE=0
unset GIT_DIR GIT_WORK_TREE AIBWT_TASK_ID
mkdir -p "$HOME/.aib"; echo '[]' > "$AIB_REGISTRY"
git config --global user.name T; git config --global user.email t@example.invalid; git config --global init.defaultBranch main
cat > "$AIB_LAUNCHCTL" <<EOT
#!/bin/sh
echo "\$@" >> "$TMP/launchctl.log"
case "\$1" in print) [ -f "$TMP/loaded" ] ;; bootstrap) touch "$TMP/loaded" ;; bootout) rm -f "$TMP/loaded" ;; esac
EOT
chmod +x "$AIB_LAUNCHCTL"
AIB="$ROOT/bin/aib"; NOW="$(date +%s)"; HOUR=3700
auto() { /bin/bash "$AIB" git auto "$@"; }
tick() { AIB_GIT_AUTO_NOW=$((NOW + ${1:-$HOUR})) auto tick; }
j() { auto status "$1" --json 2>/dev/null | jq -r "$2"; }
is() { local got; got="$(j "$1" "$2")"; [ "$got" = "$3" ] || fail "$4: $2 is '$got', not '$3'"; }
head_of() { git -C "$1" rev-parse "${2:-HEAD}"; }
register() { jq --arg p "$1" '. + [{path:$p,name:"x",description:"",expertise:"",topics:""}]' "$AIB_REGISTRY" > "$TMP/r" && mv "$TMP/r" "$AIB_REGISTRY"; }
# a barrack with its own repository, one commit, and a bare remote that has it
barrack() {
    local d="$TMP/$1"; mkdir -p "$d/sessions"; echo "name: $1" > "$d/agent.yaml"; echo one > "$d/a.txt"
    git -C "$d" init -q; git -C "$d" add -A; git -C "$d" commit -qm first; register "$d"
    [ "${2:-}" = alone ] || { git init -q --bare "$TMP/$1.git"; git -C "$d" remote add origin "$TMP/$1.git"; git -C "$d" push -qu origin main; }
}
commit_twice() { tick; tick; }      # seen, then the same two looks later
