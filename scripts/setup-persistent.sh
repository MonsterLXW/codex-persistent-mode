#!/usr/bin/env bash
# Set up Codex CLI persistent mode for any AI model and verify it works.
#
#   ./setup-persistent.sh --base-url http://localhost:8000/v1 --model my-model
#   ./setup-persistent.sh --interactive        # or run with no args at all
#
# Steps: (optional wizard) -> ensure codex installed -> write profile
# -> smoke test -> verify session saved.
set -euo pipefail

BASE_URL="http://localhost:8000/v1"
MODEL="my-model"
PROVIDER="my-local"
WIRE_API="responses"   # responses | chat
ENV_KEY=""             # name of env var holding the API key ("" = no auth)
INTERACTIVE=0
DRY_RUN=0
GOT_CONFIG=0   # did the caller pass any actual config flags?

while [[ $# -gt 0 ]]; do
  case "$1" in
    --base-url) BASE_URL="$2"; GOT_CONFIG=1; shift 2;;
    --model)    MODEL="$2";    GOT_CONFIG=1; shift 2;;
    --provider) PROVIDER="$2"; GOT_CONFIG=1; shift 2;;
    --wire-api) WIRE_API="$2"; GOT_CONFIG=1; shift 2;;
    --env-key)  ENV_KEY="$2";  GOT_CONFIG=1; shift 2;;
    --interactive) INTERACTIVE=1; GOT_CONFIG=1; shift;;
    --dry-run)  DRY_RUN=1; shift;;   # preview modifier, not a config choice
    *) echo "unknown arg: $1" >&2; exit 1;;
  esac
done

# No config choices given (or nothing at all) = run the wizard.
# That includes "--dry-run" alone: it previews the wizard's suggestion.
if [[ "$GOT_CONFIG" -eq 0 ]]; then INTERACTIVE=1; fi

# --- Interactive wizard: asks a few questions, then auto-configures ---
# Reads from /dev/tty when available so it works under `curl ... | bash`.
ask_default() { # ask_default <prompt> <default>  -> result in $REPLY
  # Question goes to stdout (always visible); answers come from the tty when
  # one exists, otherwise the default is used (safe under `curl ... | bash`,
  # where stdin is the script itself and must not be consumed).
  local prompt="$1" def="$2" ans=""
  echo "  $prompt [$def]"
  if { exec 3</dev/tty; } 2>/dev/null; then
    read -r -u 3 ans || ans=""
    exec 3<&-
  fi
  REPLY="${ans:-$def}"
}
ask_url() { # ask_url <default> -> validated URL in $BASE_URL
  local def="$1"
  while true; do
    ask_default "Base URL" "$def"
    if [[ "$REPLY" =~ ^https?://[^[:space:]]+$ ]]; then BASE_URL="$REPLY"; return; fi
    echo "    Hmm, that doesn't look like a URL. Try something like http://localhost:8000/v1"
  done
}
ask_choice() { # ask_choice <prompt> <default> <options space-separated> -> $REPLY
  local prompt="$1" def="$2" opts="$3"
  while true; do
    ask_default "$prompt ($opts)" "$def"
    case " $opts " in *" $REPLY "*) return;; esac
    echo "    Please pick one of: $opts"
  done
}
ask_yesno() { # ask_yesno <prompt> <default y|n> -> 0 if yes, 1 if no
  local prompt="$1" def="$2"
  while true; do
    ask_default "$prompt" "$def"
    case "$(echo "$REPLY" | tr 'A-Z' 'a-z')" in
      y|yes) return 0;; n|no) return 1;;
    esac
    echo "    Please answer y or n."
  done
}
ask_slug() { # ask_slug <prompt> <default> -> validated slug in $REPLY
  local prompt="$1" def="$2"
  while true; do
    ask_default "$prompt" "$def"
    if [[ "$REPLY" =~ ^[A-Za-z0-9._-]+$ ]]; then return; fi
    echo "    Use letters, numbers, dot, dash or underscore only (no spaces)."
  done
}

if [[ "$INTERACTIVE" -eq 1 ]]; then
  echo ""
  echo "Codex Persistent Mode - quick setup"
  echo "===================================="
  echo "  Your conversations will be saved locally and can be resumed"
  echo "  later on the same model. Press Enter at any question to"
  echo "  accept the [bracketed] suggestion."
  echo ""
  echo "  Where does your model run?"
  echo "    1) Local server  (vLLM / LM Studio / llama.cpp / TGI)"
  echo "    2) Ollama"
  echo "    3) Cloud / API gateway  (OpenRouter, DashScope, corporate proxy...)"
  echo "    4) Custom (any OpenAI-compatible URL)"
  ask_choice "Choice" "1" "1 2 3 4"
  case "$REPLY" in
    1) ask_url "http://localhost:8000/v1"
       ask_default "Model name / id (what your server lists in /v1/models)" "my-model"; MODEL="$REPLY"
       ask_choice "Wire API" "responses" "responses chat"; WIRE_API="$REPLY"
       ENV_KEY="" ;;
    2) ask_url "http://localhost:11434/v1"
       ask_default "Model name (e.g. 'ollama list')" "qwen3-coder"; MODEL="$REPLY"
       ask_choice "Wire API" "chat" "responses chat"; WIRE_API="$REPLY"
       ENV_KEY="" ;;
    3) ask_url "https://openrouter.ai/api/v1"
       ask_default "Model name (the gateway's model id)" "my-model"; MODEL="$REPLY"
       ask_choice "Wire API (most gateways: chat)" "chat" "responses chat"; WIRE_API="$REPLY"
       if ask_yesno "Does this endpoint need an API key? (y/n)" "y"; then
         case "$BASE_URL" in
           *openrouter*) KEY_SUGGEST="OPENROUTER_API_KEY" ;;
           *dashscope*)  KEY_SUGGEST="DASHSCOPE_API_KEY" ;;
           *)            KEY_SUGGEST="MY_PROVIDER_API_KEY" ;;
         esac
         ask_slug "Env var that will hold your key" "$KEY_SUGGEST"; ENV_KEY="$REPLY"
       else
         ENV_KEY=""
       fi ;;
    *) ask_url "$BASE_URL"
       ask_default "Model name / id" "$MODEL"; MODEL="$REPLY"
       ask_choice "Wire API" "$WIRE_API" "responses chat"; WIRE_API="$REPLY"
       if ask_yesno "Does this endpoint need an API key? (y/n)" "n"; then
         ask_slug "Env var that will hold your key" "MY_PROVIDER_API_KEY"; ENV_KEY="$REPLY"
       else
         ENV_KEY=""
       fi ;;
  esac
  ask_slug "Provider id (internal name for this route)" "$PROVIDER"; PROVIDER="$REPLY"
  echo ""
  echo "  Here's what I'll set up:"
  echo "    model:     $MODEL"
  echo "    provider:  $PROVIDER -> $BASE_URL [$WIRE_API]${ENV_KEY:+, key from env var $ENV_KEY}"
  echo "    files:     ~/.codex/persistent.config.toml + config.toml merge"
  echo "               (your existing settings are preserved)"
  echo ""
  if [[ "$DRY_RUN" -eq 1 ]]; then
    echo "  Dry run - nothing was written. Re-run without --dry-run to apply."
    exit 0
  fi
  if ! ask_yesno "Proceed? (y/n)" "y"; then
    echo "  Cancelled - nothing was changed. Re-run anytime."
    exit 0
  fi
  echo ""
fi

if [[ "$DRY_RUN" -eq 1 ]]; then
  # flags-driven path (no wizard): preview only
  echo ">> dry run - would write:"
  echo "   model = \"$MODEL\""
  echo "   model_provider = \"$PROVIDER\""
  echo "   [model_providers.$PROVIDER] base_url = \"$BASE_URL\" wire_api = \"$WIRE_API\"${ENV_KEY:+ env_key = \"$ENV_KEY\"}"
  echo ">> no files touched; re-run without --dry-run to apply."
  exit 0
fi

ENV_LINE=""
if [[ -n "$ENV_KEY" ]]; then ENV_LINE="env_key = \"$ENV_KEY\""; fi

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
$ENV_LINE
EOF
echo ">> Wrote profile: $PROFILE"

CONFIG="$CODEX_HOME/config.toml"
PROVIDER_BLOCK="[model_providers.$PROVIDER]
name = \"$PROVIDER ($BASE_URL)\"
base_url = \"$BASE_URL\"
wire_api = \"$WIRE_API\"
requires_openai_auth = false
$ENV_LINE"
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
BEFORE=$( { find "$CODEX_HOME/sessions" -type f 2>/dev/null || true; } | wc -l | tr -d ' ')
codex exec --skip-git-repo-check --config 'approval_policy="never"' -p persistent "Reply with exactly: PERSISTENT-OK" \
  || { echo "codex exec failed. Check base_url/wire_api, then run: codex doctor" >&2; exit 1; }

# 4. Verify persistence
AFTER=$( { find "$CODEX_HOME/sessions" -type f 2>/dev/null || true; } | wc -l | tr -d ' ')
echo ">> Session threads: $BEFORE before, $AFTER after (+$((AFTER - BEFORE)))"
if [[ "$AFTER" -le "$BEFORE" ]]; then
  echo "WARNING: no new session file detected - check [history] persistence in config." >&2
fi

# 5. Prove the saved thread remembered the backend route (model + provider),
#    so `codex resume` reconnects to the same backend, not just "a file exists".
LATEST=$( { find "$CODEX_HOME/sessions" -name '*.jsonl' -type f -printf '%T@ %p\n' 2>/dev/null || true; } | sort -rn | head -1 | cut -d' ' -f2-)
if [[ -n "$LATEST" ]]; then
  if grep -q "\"model_provider\":\"$PROVIDER\"" "$LATEST"; then
    echo ">> Thread metadata saved provider: $PROVIDER (resume restores it)"
  else
    echo "WARNING: newest rollout did not record model_provider=\"$PROVIDER\"." >&2
  fi
  SAVED_MODEL=$(grep -m1 -o '"model":"[^"]*"' "$LATEST" | cut -d'"' -f4 || true)
  if [[ -n "$SAVED_MODEL" ]]; then echo ">> Thread metadata saved model: $SAVED_MODEL"; fi
fi

echo ""
echo "Done. Persistent mode is live for '$MODEL' on '$PROVIDER'."
echo "  Start a session:   codex -p persistent"
echo "  Resume the last:   codex resume --last   (model+provider restored from thread metadata)"
echo "  Queue a message:   codex queue --thread <id-or-name> --message \"keep going\" --resume"
if [[ -n "$ENV_KEY" ]]; then
  echo ""
  echo "Note: '$PROVIDER' reads its API key from env var $ENV_KEY."
  echo "  Set it persistently (then restart any Codex/ChatGPT desktop app):"
  echo "    echo 'export $ENV_KEY=<your-key>' >> ~/.bashrc   # or your shell's profile"
fi