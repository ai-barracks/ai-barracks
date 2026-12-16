#!/usr/bin/env bash
# 1.12: aib doctor checks that the model Codex is set to is one this account can use.
# On 2026-12-16 ~/.codex/config.toml named a model missing from the account's catalog,
# and every `codex exec` failed with 400 until a model was passed by hand.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
AIB="$ROOT/bin/aib"
fail() { echo "FAIL: $1"; exit 1; }
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/bin" "$TMP/codex-home" "$TMP/b"; cd "$TMP/b"
export CODEX_HOME="$TMP/codex-home" AIB_CLIENT_DIRS="$TMP/bin"
# A codex that answers --version and `debug models` from a fixed catalog (one hidden model).
cat > "$TMP/bin/codex" <<'EOF'
#!/bin/sh
case "$1 $2" in
  "--version "*) echo "codex-cli 0.160.0" ;;
  "debug models") [ -n "${FAKE_CATALOG_FAIL:-}" ] && exit 3
                  echo '{"models":[{"slug":"gpt-a","visibility":"list"},{"slug":"gpt-hidden","visibility":"hide"}]}' ;;
  *) exit 99 ;;
esac
EOF
chmod +x "$TMP/bin/codex"
# A broken claude (fails --version) must not stop doctor before the Codex lines.
printf '#!/bin/sh\nexit 99\n' > "$TMP/bin/claude"; chmod +x "$TMP/bin/claude"
doctor() { PATH="$TMP/bin:$PATH" "$AIB" doctor "$@" 2>&1; }
model_json() { PATH="$TMP/bin:$PATH" "$AIB" doctor --json 2>/dev/null | jq -c '.models.codex'; }

# A) top-level model missing from the catalog -> warning names it; JSON says known:false
printf 'model = "gpt-gone"   # old\n\n[profiles.x]\nmodel = "gpt-a"\n' > "$CODEX_HOME/config.toml"
out="$(doctor)"
echo "$out" | grep -q 'Codex model: gpt-gone .*not in' || fail "A: doctor should warn about gpt-gone: $out"
echo "$out" | grep -q "$CODEX_HOME/config.toml" || fail "A: warning should name the config file: $out"
[ "$(model_json)" = "{\"configured\":\"gpt-gone\",\"known\":false,\"source\":\"$CODEX_HOME/config.toml\"}" ] \
    || fail "A: JSON got $(model_json)"

# B) a listed or hidden catalog model is fine
printf 'model="gpt-a"\n' > "$CODEX_HOME/config.toml"
out="$(doctor)"; echo "$out" | grep -q "Codex model: gpt-a" || fail "B: listed model should be reported"
echo "$out" | grep -q "not in" && fail "B: listed model must not warn"
printf "model = 'gpt-hidden'\n" > "$CODEX_HOME/config.toml"
[ "$(model_json | jq -r .known)" = true ] || fail "B: hidden catalog model counts as usable (got $(model_json))"

# C) no top-level model (only a profile sets one) -> account default, nothing to check
printf '[profiles.x]\nmodel = "gpt-gone"\n' > "$CODEX_HOME/config.toml"
out="$(doctor)"; echo "$out" | grep -q "Codex model: account default" || fail "C: no top-level model means the account default: $(doctor)"
[ "$(model_json)" = '{"configured":null,"known":null,"source":null}' ] || fail "C: JSON got $(model_json)"

# D) the catalog cannot be read -> say it was not checked, never call it wrong
printf 'model = "gpt-gone"\n' > "$CODEX_HOME/config.toml"
out="$(FAKE_CATALOG_FAIL=1 doctor)"
echo "$out" | grep -q 'Codex model: gpt-gone .*not checked' || fail "D: unreadable catalog should be 'not checked': $out"
echo "$out" | grep -q 'not in' && fail "D: unreadable catalog must not be reported as a wrong model"
[ "$(FAKE_CATALOG_FAIL=1 PATH="$TMP/bin:$PATH" "$AIB" doctor --json 2>/dev/null | jq -c '.models.codex.known')" = null ] \
    || fail "D: JSON known should be null"

# E) codex not installed -> no model line at all
rm "$TMP/bin/codex"
out="$(PATH="/usr/bin:/bin" "$AIB" doctor 2>&1)"; echo "$out" | grep -q "Codex model" && fail "E: no codex means no model line"

echo "PASS: doctor checks the Codex model against the account catalog"
