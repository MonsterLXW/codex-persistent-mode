# Codex Persistent Mode — any AI model

Make **any** AI model (local vLLM, Ollama, LM Studio, OpenRouter, a corporate
gateway, Bedrock, Vertex…) run in Codex CLI's **persistent mode**: sessions are
saved locally, the model + provider you used are remembered per thread, and you
can resume, fork, or queue messages onto them later — even after a restart.

Tested with `codex-cli 0.177.4`.

## What "persistent mode" actually is in Codex

Codex has no single `persistent = true` switch. Persistence is the combination
of three built-in mechanisms that work for *any* model provider you define:

1. **Thread persistence** — every session transcript is saved under
   `$CODEX_HOME` (default `~/.codex/sessions`, plus `history.jsonl`). On by
   default; only `[history] persistence = "none"` turns it off.
2. **Per-thread provider memory** — each thread stores its `model`,
   `model_provider`, and `reasoning_effort`. When you `codex resume`, Codex
   re-injects the *saved* provider/model, so the conversation continues on the
   same model even if your default config changed. A cold resume resolves the
   saved provider from `config.toml`.
3. **Live-session persistence** — the background daemon (`daemon_auto_start`,
   stable) keeps sessions alive: `codex queue --thread <id> --message "..."`
   drops messages onto a running or stopped session, and `--resume` re-attaches
   the TUI to it.

So "letting any AI model use persistent mode" = define the model as a custom
provider, and persistence comes for free. The only things that can break it:

- a provider that doesn't speak a wire API Codex supports (`responses` or
  `chat`),
- auth settings that make every request fail (then threads save but never run),
- `wire_api` mismatched with what your server actually exposes.

## Quick start (the easy way)

Run the one-liner for your OS with **no arguments** and answer a few short
questions — it takes about 30 seconds:

```powershell
# Windows (PowerShell):
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/MonsterLXW/codex-persistent-mode/main/scripts/setup-persistent.ps1 -UseBasicParsing)))
```
```bash
# Linux / macOS / WSL:
curl -fsSL https://raw.githubusercontent.com/MonsterLXW/codex-persistent-mode/main/scripts/setup-persistent.sh | bash
```

The wizard asks (Enter always accepts the [bracketed] suggestion):

| # | Question | Why it matters |
|---|----------|----------------|
| 1 | Where does your model run? (local / Ollama / cloud gateway / custom) | picks sensible defaults for everything below |
| 2 | Base URL | where Codex sends your prompts |
| 3 | Model name | what your server lists in `/v1/models` |
| 4 | Wire API (`responses` or `chat`) | which endpoint shape your server exposes |
| 5 | API key? | if yes, the env var that will hold it (suggested from the URL) |
| 6 | Provider id | internal name for the route (default `my-local`) |

Then it installs Codex if needed, writes the config (existing settings are
preserved, nothing is overwritten blindly), smoke-tests a real session against
your backend, and proves persistence by checking the saved thread's metadata.
You see a summary and confirm **before** anything is written.

Want to peek first? Add `-DryRun` (PowerShell) / `--dry-run` (bash) and it
prints the config it would write without touching any files.

Prefer flags over questions? Everything the wizard collects is a parameter:

```bash
# from a clone (or anywhere):
./scripts/setup-persistent.ps1 -BaseUrl http://localhost:8000/v1 -Model qwen3-coder
./scripts/setup-persistent.sh  --base-url http://localhost:8000/v1 --model qwen3-coder
# keyed gateway: add -EnvKey MY_PROVIDER_API_KEY / --env-key MY_PROVIDER_API_KEY
# preview only:  add -DryRun / --dry-run
# force wizard:  add -Interactive / --interactive

# automate persistent mode across EVERY model in the Codex catalog
# (adds the "persistent" effort preset to all models; idempotent, backs up first):
./scripts/enable-persistent-codex.ps1 [-EnsureModels slug1,slug2] [-DryRun]
```

After setup, daily use:

```bash
codex -p persistent      # start a persistent session on that model
codex resume --last      # later — continue it on the SAME model, no flags
```

## The core config (any OpenAI-compatible server)

`~/.codex/persistent.config.toml` (a *profile*; layer it with `-p persistent`,
or merge the blocks into `~/.codex/config.toml`):

```toml
model = "my-model"
model_provider = "my-local"

[model_providers.my-local]
name = "My local model"
base_url = "http://localhost:8000/v1"
wire_api = "responses"        # or "chat" if the server only has /v1/chat/completions
requires_openai_auth = false  # local/no-key servers: skip the ChatGPT login dance
# env_key = "MY_PROVIDER_API_KEY"  # keyed gateways: key read from this env var
```

For a keyed gateway, set the env var persistently so the key survives restarts —
`setx MY_PROVIDER_API_KEY <key>` (Windows, user scope) or an `export` line in your
shell profile (Linux/macOS) — then restart the app.

### Wire API choice

| Server exposes…                | Set            |
|--------------------------------|----------------|
| `/v1/responses` (vLLM ≥ 0.9, most gateways) | `wire_api = "responses"` |
| only `/v1/chat/completions`    | `wire_api = "chat"`       |
| Ollama / LM Studio             | omit (built-in `--oss` handles it) |

### Auth choice

| Provider type        | Auth config                                    |
|----------------------|------------------------------------------------|
| No key (local)       | `requires_openai_auth = false`                 |
| API key in env       | `env_key = "MY_PROVIDER_API_KEY"`              |
| External token fetch | `[model_providers.x.auth]` with a `command`    |
| AWS Bedrock          | built-in `model_provider = "amazon-bedrock"`   |
| GCP Vertex           | built-in `model_provider = "gcp"`              |

See `config/providers.example.toml` for full blocks (vLLM, Ollama, LM Studio,
OpenRouter, Azure, Bedrock, Vertex, keyed gateway).

## Verifying persistence

```bash
# Run a throwaway session
codex exec --skip-git-repo-check -p persistent "Reply with exactly: PERSISTENT-OK"

# Confirm the thread was saved (newest first)
ls -t ~/.codex/sessions | head    # Windows: ls ~/.codex/sessions

# Continue the saved thread — provider/model are restored from thread metadata
codex resume --last

# Queue a message onto a saved session without opening the TUI
codex queue --thread <session-id-or-name> --message "keep going" --resume
```

The setup scripts do exactly this — plus they grep the newest rollout's
metadata for `model_provider`/`model`, proving the saved thread will reconnect
to the same backend on resume, not just that a transcript file exists.

## If something goes wrong

- **Smoke test failed** → run `codex doctor`, then check the server is really
  up: `curl <base_url>/models` (add `-H "Authorization: Bearer <key>"` for
  keyed providers). Most common causes: wrong `wire_api` (try the other one),
  a dead/expired tunnel URL, or the key env var not set in this terminal.
- **Sessions don't seem to save** → check `[history] persistence` in
  `~/.codex/config.toml`; transcripts live under `~/.codex/sessions`.
- **Desktop app didn't change** → the ChatGPT/Codex app shares
  `~/.codex/config.toml`; restart the app after config or env-var changes.
- **Just experimenting** → `-DryRun` / `--dry-run` prints the config without
  writing anything, so you can re-run it as many times as you like.

## Notes & gotchas

- Reserved provider IDs (`openai`, `ollama`, `lmstudio`, `amazon-bedrock`,
  `amazon-bedrock-runtime`, `gcp`) can't be redefined as custom providers —
  use a unique ID for anything else.
- A resume request that explicitly picks a *different* provider can't change
  the thread's saved provider; start a new session instead if you want to move
  models mid-thread.
- Cap history size with `[history] max_bytes = 104857600` (100 MiB) so the
  oldest entries get dropped and compacted automatically.
- `codex doctor` checks config, auth, and runtime health if a session misbehaves.
- The ChatGPT/Codex **desktop app** shares `~/.codex/config.toml` — config and
  env-var changes need an app restart to take effect. Verify the backend really
  serves your model before wiring it (`curl <base_url>/models` with the key);
  ephemeral tunnel URLs die silently, so re-probe after any restart.