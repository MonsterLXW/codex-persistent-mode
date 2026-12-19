<#
.SYNOPSIS
  Set up Codex CLI persistent mode for any AI model and verify it works.

.DESCRIPTION
  0. Asks a few quick questions (where the model runs, URL, model id, API key)
     and auto-configures everything. Runs automatically when no parameters
     are passed; force it with -Interactive.
  1. Ensures Codex CLI is installed (installs/updates via npm if missing).
  2. Writes a profile (~/.codex/persistent.config.toml) wiring your model's
     provider into Codex. Sessions on that provider persist automatically.
  3. Smoke-tests the provider with `codex exec`.
  4. Verifies the session thread was saved to disk (persistence proof).

.EXAMPLE
  .\setup-persistent.ps1 -BaseUrl http://localhost:8000/v1 -Model qwen3-coder
  .\setup-persistent.ps1 -BaseUrl https://gateway.example.com/v1 -Model my-model -EnvKey MY_PROVIDER_API_KEY
  .\setup-persistent.ps1 -Interactive   # wizard; also the default with no parameters
#>
param(
    [string]$BaseUrl  = "http://localhost:8000/v1",
    [string]$Model    = "my-model",
    [string]$Provider = "my-local",
    [ValidateSet("responses", "chat")]
    [string]$WireApi  = "responses",
    [string]$EnvKey   = "",   # name of the env var holding the API key ("" = no auth)
    [string]$CodexHome = $env:CODEX_HOME,
    [switch]$Interactive
)

$ErrorActionPreference = "Stop"
if (-not $CodexHome) { $CodexHome = Join-Path $env:USERPROFILE ".codex" }

# 0. Interactive wizard: asks a few questions, then auto-configures.
function Ask-Default([string]$Prompt, [string]$Default) {
    $r = Read-Host ("  " + $Prompt + " [" + $Default + "]")
    if ([string]::IsNullOrWhiteSpace($r)) { $Default } else { $r.Trim() }
}

if ($Interactive -or $PSBoundParameters.Count -eq 0) {
    Write-Host ""
    Write-Host "== Codex Persistent Mode - quick setup =="
    Write-Host "   (press Enter to accept the [bracketed] default)"
    Write-Host ""
    Write-Host "  Where does your model run?"
    Write-Host "    1) Local server  (vLLM / LM Studio / llama.cpp / TGI)"
    Write-Host "    2) Ollama"
    Write-Host "    3) Cloud / API gateway  (OpenRouter, DashScope, corporate proxy...)"
    Write-Host "    4) Custom (any OpenAI-compatible URL)"
    $where = Ask-Default "Choice" "1"
    switch ($where) {
        "2" {
            $BaseUrl = Ask-Default "Base URL" "http://localhost:11434/v1"
            $Model   = Ask-Default "Model id" "qwen3-coder"
            $WireApi = Ask-Default "Wire API (responses|chat)" "chat"
            $EnvKey  = ""
        }
        "3" {
            $BaseUrl = Ask-Default "Base URL" "https://openrouter.ai/api/v1"
            $Model   = Ask-Default "Model id" "my-model"
            $WireApi = Ask-Default "Wire API (responses|chat)" "chat"
            $keyAns  = Ask-Default "API key? (y/n)" "y"
            if ($keyAns -match '^(y|yes)$') {
                $suggest = if ($BaseUrl -match 'openrouter') { "OPENROUTER_API_KEY" }
                           elseif ($BaseUrl -match 'dashscope') { "DASHSCOPE_API_KEY" }
                           else { "MY_PROVIDER_API_KEY" }
                $EnvKey = Ask-Default "Env var holding the key" $suggest
            } else { $EnvKey = "" }
        }
        default {
            $BaseUrl = Ask-Default "Base URL" "http://localhost:8000/v1"
            $Model   = Ask-Default "Model id" "my-model"
            $WireApi = Ask-Default "Wire API (responses|chat)" "responses"
            $keyAns  = Ask-Default "API key? (y/n)" "n"
            if ($keyAns -match '^(y|yes)$') {
                $EnvKey = Ask-Default "Env var holding the key" "MY_PROVIDER_API_KEY"
            } else { $EnvKey = "" }
        }
    }
    if ($WireApi -notin @("responses", "chat")) { $WireApi = "responses" }
    $Provider = Ask-Default "Provider id" $Provider
    $envNote = if ($EnvKey) { " envKey=$EnvKey" } else { "" }
    Write-Host ""
    Write-Host "  -> model=$Model provider=$Provider base=$BaseUrl wire=$WireApi$envNote"
    Write-Host ""
}

# 1. Codex installed?
$codex = Get-Command codex -ErrorAction SilentlyContinue
if (-not $codex) {
    Write-Host ">> Codex not found. Installing @openai/codex globally via npm..."
    npm install -g "@openai/codex@latest"
    $codex = Get-Command codex
}
Write-Host (">> " + (codex --version))

# 2. Write the profile + merge the provider into base config.toml
#    (resume/fork/queue commands don't take -p, so the provider block must
#     resolve from the base config for saved threads to reconnect)
if (-not (Test-Path $CodexHome)) { New-Item -ItemType Directory -Path $CodexHome | Out-Null }
$envLine = ""
if ($EnvKey) { $envLine = "`nenv_key = `"$EnvKey`"" }
$profilePath = Join-Path $CodexHome "persistent.config.toml"
@"
model = "$Model"
model_provider = "$Provider"

[model_providers.$Provider]
name = "$Provider ($BaseUrl)"
base_url = "$BaseUrl"
wire_api = "$WireApi"
requires_openai_auth = false$envLine
"@ | Set-Content -Path $profilePath -Encoding utf8
Write-Host ">> Wrote profile: $profilePath"

$configPath = Join-Path $CodexHome "config.toml"
$providerBlock = @"

[model_providers.$Provider]
name = "$Provider ($BaseUrl)"
base_url = "$BaseUrl"
wire_api = "$WireApi"
requires_openai_auth = false$envLine
"@
if (Test-Path $configPath) {
    $existing = Get-Content $configPath -Raw
    if ($existing -notmatch "(?m)^\[model_providers\.$Provider\]") {
        Add-Content -Path $configPath -Value $providerBlock -Encoding utf8
        Write-Host ">> Merged provider '$Provider' into base config.toml"
    } else {
        Write-Host ">> Provider '$Provider' already in base config.toml - left untouched"
    }
    # Point the base defaults at the new provider so resume/fork/queue
    # (which don't take -p) land on it too.
    $existing = $existing -replace '(?m)^model\s*=.*$', "model = `"$Model`""
    $existing = $existing -replace '(?m)^model_provider\s*=.*$', "model_provider = `"$Provider`""
    if ($existing -notmatch '(?m)^model\s*=')  { $existing = "model = `"$Model`"`n" + $existing }
    if ($existing -notmatch '(?m)^model_provider\s*=') { $existing = "model_provider = `"$Provider`"`n" + $existing }
    Set-Content -Path $configPath -Value $existing -Encoding utf8 -NoNewline
    Write-Host ">> Set base defaults: model=`"$Model`" model_provider=`"$Provider`""
} else {
    Set-Content -Path $configPath -Value ($providerBlock.TrimStart() + "`nmodel = `"$Model`"`nmodel_provider = `"$Provider`"") -Encoding utf8
    Write-Host ">> Created base config.toml with provider '$Provider'"
}

# 3. Smoke test (non-interactive session on the provider)
Write-Host ">> Smoke test: codex exec -p persistent ..."
$sessionsBefore = @(Get-ChildItem -Path (Join-Path $CodexHome "sessions") -Recurse -File -ErrorAction SilentlyContinue).Count
codex exec --skip-git-repo-check --config 'approval_policy="never"' -p persistent "Reply with exactly: PERSISTENT-OK"
if ($LASTEXITCODE -ne 0) { throw "codex exec failed (exit $LASTEXITCODE). Check the provider URL/wire_api and try 'codex doctor'." }

# 4. Verify persistence
$sessionsAfter = @(Get-ChildItem -Path (Join-Path $CodexHome "sessions") -Recurse -File -ErrorAction SilentlyContinue).Count
$new = $sessionsAfter - $sessionsBefore
Write-Host ">> Session threads: $sessionsBefore before, $sessionsAfter after (+$new)"
if ($new -lt 1) { Write-Warning "No new session file detected - history persistence may be disabled. Check [history] persistence in config." }

# 5. Prove the saved thread remembered the backend route (model + provider),
#    so `codex resume` reconnects to the same backend, not just "a file exists".
$latest = Get-ChildItem -Path (Join-Path $CodexHome "sessions") -Recurse -File -Filter *.jsonl -ErrorAction SilentlyContinue |
    Sort-Object LastWriteTime -Descending | Select-Object -First 1
if ($latest) {
    # scan the whole rollout: model can appear well past the first lines
    $prov = Select-String -Path $latest.FullName -Pattern '"model_provider"\s*:\s*"([^"]+)"' | Select-Object -First 1
    if ($prov) {
        $saved = $prov.Matches[0].Groups[1].Value
        Write-Host ">> Thread metadata saved provider: $saved (resume restores it)"
        if ($saved -ne $Provider) { Write-Warning "Saved provider '$saved' != expected '$Provider'." }
    } else { Write-Warning "Could not find model_provider in newest rollout metadata." }
    $mod = Select-String -Path $latest.FullName -Pattern '"model"\s*:\s*"([^"]+)"' | Select-Object -First 1
    if ($mod) { Write-Host (">> Thread metadata saved model: " + $mod.Matches[0].Groups[1].Value) }
}

Write-Host ""
Write-Host "Done. Persistent mode is live for '$Model' on '$Provider'."
Write-Host "  Start a session:   codex -p persistent"
Write-Host "  Resume the last:   codex resume --last   (model+provider restored from thread metadata)"
Write-Host "  Queue a message:   codex queue --thread <id-or-name> --message `"keep going`" --resume"
if ($EnvKey) {
    Write-Host ""
    Write-Host "Note: '$Provider' reads its API key from env var $EnvKey."
    Write-Host "  Set it persistently (then restart any Codex/ChatGPT desktop app):"
    Write-Host "    setx $EnvKey <your-key>     # user scope; new processes inherit it"
}