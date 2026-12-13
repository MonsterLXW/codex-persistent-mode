#!/usr/bin/env bash
# Set up Codex CLI persistent mode for any AI model and verify it works.
#
#   ./setup-persistent.sh --base-url http://localhost:8000/v1 --model my-model
#
# Steps: ensure codex installed -> write profile -> smoke test -> verify session saved.
set -euo pipefail

BASE_URL="http://localhost:8000/v1"
MODEL="my-model"
PROVIDER="my-local"
WIRE_API="responses"   # responses | chat

while [[ $# -gt 0 ]]; do
  case "$1" in
    --base-url) BASE_URL="$2"; shift 2;;
    --model)    MODEL="$2"; shift 2;;
    --provider) PROVIDER="$2"; shift 2;;
    --wire-api) WIRE_API="$2"; shift 2;;
    *) echo "unknown arg: $1" >&2; exit 1;;
  esac
done

CODEX_HOME="${CODEX_HOME:-$HOME/.codex}"

# 1. Codex installed?
if ! command -v codex >/dev/null 2>&1; then
  echo ">> Codex not found. Installing @openai/codex globally via npm..."
  npm install -g @openai/codex@latest
fi
echo ">> $(codex --version)"

# 2. Write the profile + merge the provider into base config.toml
#    (resume/fork/queue commands don't take -p, so the provider block must
#     resolve from the base config for saved threads to reconnect)
mkdir -p "$CODEX_HOME"
PROFILE="$CODEX_HOME/persistent.config.toml"
cat > "$PROFILE" <<EOF
model = "$MODEL"
model_provider = "$PROVIDER"

[model_providers.$PROVIDER]
name = "$PROVIDER ($BASE_URL)"
base_url = "$BASE_URL"
wire_api = "$WIRE_API"
requires_openai_auth = false
EOF
echo ">> Wrote profile: $PROFILE"

CONFIG="$CODEX_HOME/config.toml"
PROVIDER_BLOCK="[model_providers.$PROVIDER]
name = \"$PROVIDER ($BASE_URL)\"
base_url = \"$BASE_URL\"
wire_api = \"$WIRE_API\"
requires_openai_auth = false"
touch "$CONFIG"
if grep -q "^\[model_providers\.$PROVIDER\]" "$CONFIG"; then
  echo ">> Provider '$PROVIDER' already in base config.toml - left untouched"
else
  printf '\n%s\n' "$PROVIDER_BLOCK" >> "$CONFIG"
  echo ">> Merged provider '$PROVIDER' into base config.toml"
fi
# Point the base defaults at the new provider so resume/fork/queue
# (which don't take -p) land on it too.
if grep -q "^model_provider\s*=" "$CONFIG" 2>/dev/null || grep -q "^model_provider *=" "$CONFIG"; then
  sed -i.bak -E "s|^model *=.*|model = \"$MODEL\"|; s|^model_provider *=.*|model_provider = \"$PROVIDER\"|" "$CONFIG" && rm -f "$CONFIG.bak"
else
  printf 'model = "%s"\nmodel_provider = "%s"\n' "$MODEL" "$PROVIDER" | cat - "$CONFIG" > "$CONFIG.tmp" && mv "$CONFIG.tmp" "$CONFIG"
fi
echo ">> Set base defaults: model=\"$MODEL\" model_provider=\"$PROVIDER\""

# 3. Smoke test
echo ">> Smoke test: codex exec -p persistent ..."
BEFORE=$(find "$CODEX_HOME/sessions" -type f 2>/dev/null | wc -l | tr -d ' ')
codex exec --skip-git-repo-check -p persistent "Reply with exactly: PERSISTENT-OK" \
  || { echo "codex exec failed. Check base_url/wire_api, then run: codex doctor" >&2; exit 1; }

# 4. Verify persistence
AFTER=$(find "$CODEX_HOME/sessions" -type f 2>/dev/null | wc -l | tr -d ' ')
echo ">> Session threads: $BEFORE before, $AFTER after (+$((AFTER - BEFORE)))"
if [[ "$AFTER" -le "$BEFORE" ]]; then
  echo "WARNING: no new session file detected - check [history] persistence in config." >&2
fi

echo ""
echo "Done. Persistent mode is live for '$MODEL' on '$PROVIDER'."
echo "  Start a session:   codex -p persistent"
echo "  Resume the last:   codex resume --last   (model+provider restored from thread metadata)"
echo "  Queue a message:   codex queue --thread <id-or-name> --message \"keep going\" --resume"