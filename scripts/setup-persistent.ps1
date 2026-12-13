<#
.SYNOPSIS
  Set up Codex CLI persistent mode for any AI model and verify it works.

.DESCRIPTION
  1. Ensures Codex CLI is installed (installs/updates via npm if missing).
  2. Writes a profile (~/.codex/persistent.config.toml) wiring your model's
     provider into Codex. Sessions on that provider persist automatically.
  3. Smoke-tests the provider with `codex exec`.
  4. Verifies the session thread was saved to disk (persistence proof).

.EXAMPLE
  .\setup-persistent.ps1 -BaseUrl http://192.168.68.72:8890/v1 -Model Qwen4-35B-A3B-Abliterated
  .\setup-persistent.ps1   # uses defaults: http://localhost:8000/v1, my-model, responses wire API
#>
param(
    [string]$BaseUrl  = "http://localhost:8000/v1",
    [string]$Model    = "my-model",
    [string]$Provider = "my-local",
    [ValidateSet("responses", "chat")]
    [string]$WireApi  = "responses",
    [string]$CodexHome = $env:CODEX_HOME
)

$ErrorActionPreference = "Stop"
if (-not $CodexHome) { $CodexHome = Join-Path $env:USERPROFILE ".codex" }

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
$profilePath = Join-Path $CodexHome "persistent.config.toml"
@"
model = "$Model"
model_provider = "$Provider"

[model_providers.$Provider]
name = "$Provider ($BaseUrl)"
base_url = "$BaseUrl"
wire_api = "$WireApi"
requires_openai_auth = false
"@ | Set-Content -Path $profilePath -Encoding utf8
Write-Host ">> Wrote profile: $profilePath"

$configPath = Join-Path $CodexHome "config.toml"
$providerBlock = @"

[model_providers.$Provider]
name = "$Provider ($BaseUrl)"
base_url = "$BaseUrl"
wire_api = "$WireApi"
requires_openai_auth = false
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
codex exec --skip-git-repo-check -p persistent "Reply with exactly: PERSISTENT-OK"
if ($LASTEXITCODE -ne 0) { throw "codex exec failed (exit $LASTEXITCODE). Check the provider URL/wire_api and try 'codex doctor'." }

# 4. Verify persistence
$sessionsAfter = @(Get-ChildItem -Path (Join-Path $CodexHome "sessions") -Recurse -File -ErrorAction SilentlyContinue).Count
$new = $sessionsAfter - $sessionsBefore
Write-Host ">> Session threads: $sessionsBefore before, $sessionsAfter after (+$new)"
if ($new -lt 1) { Write-Warning "No new session file detected - history persistence may be disabled. Check [history] persistence in config." }

Write-Host ""
Write-Host "Done. Persistent mode is live for '$Model' on '$Provider'."
Write-Host "  Start a session:   codex -p persistent"
Write-Host "  Resume the last:   codex resume --last   (model+provider restored from thread metadata)"
Write-Host "  Queue a message:   codex queue --thread <id-or-name> --message `"keep going`" --resume"