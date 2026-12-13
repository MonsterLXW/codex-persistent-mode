<#
.SYNOPSIS
  Allow ALL models in a Codex model catalog to use persistent mode.

.DESCRIPTION
  Patches a Codex model catalog (default ~/.codex/models.json) so every model
  advertises a "persistent" reasoning-effort preset alongside the standard
  levels. Idempotent: safe to re-run; existing levels and models are kept.
  Also normalizes plain-string effort levels into the preset object shape
  Codex expects ({effort, description}), and can add missing models.

  Makes the Codex app/CLI offer persistent mode per model: sessions checkpoint
  and survive restarts, and the effort picker exposes "persistent".

.PARAMETER CatalogPath
  Path to the model catalog JSON (default: ~/.codex/models.json).

.PARAMETER EnsureModels
  Model slugs to add if missing (full catalog entry with persistent enabled).

.PARAMETER PersistentDescription
  Description text shown next to the persistent effort option in the UI.

.PARAMETER DryRun
  Report planned changes without writing.

.EXAMPLE
  .\enable-persistent-codex.ps1
  .\enable-persistent-codex.ps1 -EnsureModels qwen4, llama4 -DryRun
#>
[CmdletBinding()]
param(
    [string]$CatalogPath = (Join-Path $env:USERPROFILE '.codex\models.json'),
    [string[]]$EnsureModels = @(),
    [string]$PersistentDescription = 'Persistent mode - session state, memory, and checkpoints survive restarts; continue interrupted work from any terminal.',
    [switch]$DryRun
)

$ErrorActionPreference = 'Stop'

function New-StandardLevels([string]$desc) {
    @(
        [pscustomobject]@{ effort = 'none';     description = 'No reasoning overhead - fastest responses.' },
        [pscustomobject]@{ effort = 'low';      description = 'Light reasoning for simple tasks.' },
        [pscustomobject]@{ effort = 'medium';   description = 'Balanced reasoning (default).' },
        [pscustomobject]@{ effort = 'high';     description = 'Deep reasoning for complex work.' },
        [pscustomobject]@{ effort = 'xhigh';    description = 'Maximum reasoning depth.' },
        [pscustomobject]@{ effort = 'persistent'; description = $desc }
    )
}

# --- Load (or initialize) the catalog ---
if (Test-Path $CatalogPath) {
    $catalog = Get-Content $CatalogPath -Raw | ConvertFrom-Json
} else {
    $catalog = [pscustomobject]@{ models = @() }
    Write-Host ">> catalog not found; will create: $CatalogPath"
}
if (-not $catalog.PSObject.Properties['models']) {
    $catalog | Add-Member -NotePropertyName models -NotePropertyValue @() -Force
}
$models = @($catalog.models)
$changes = 0

# --- Add requested models if missing ---
foreach ($slug in $EnsureModels) {
    if (-not ($models | Where-Object { $_.slug -eq $slug })) {
        $models += [pscustomobject]@{
            slug                          = $slug
            display_name                  = $slug
            description                   = "Persistent-mode enabled model '$slug'."
            supported_reasoning_levels    = New-StandardLevels $PersistentDescription
            shell_type                    = 'shell_command'
            visibility                    = 'list'
            supported_in_api              = $true
            priority                      = 0
            support_verbosity             = $false
            truncation_policy             = [pscustomobject]@{ mode = 'tokens'; limit = 262144 }
            experimental_supported_tools  = @()
            base_instructions             = 'You are an expert coding assistant. Help the user inspect, write, debug, and improve code. Use available tools when appropriate. Your session is persistent: decisions, completed tasks, and context are checkpointed and survive restarts.'
        }
        Write-Host ">> added model: $slug"
        $changes++
    }
}

# --- Guarantee a persistent preset on every model ---
foreach ($m in $models) {
    $touched = $false
    $levels = @()
    if ($m.PSObject.Properties['supported_reasoning_levels'] -and $m.supported_reasoning_levels) {
        $levels = @($m.supported_reasoning_levels)
    }
    # Normalize plain strings ("low") into preset objects ({effort, description}).
    $levels = foreach ($l in $levels) {
        if ($l -is [string]) { [pscustomobject]@{ effort = $l; description = '' } } else { $l }
    }
    if ($levels.Count -eq 0) {
        $levels = New-StandardLevels $PersistentDescription
        $touched = $true
        Write-Host ">> seeded effort levels (incl. persistent) for: $($m.slug)"
    }
    $efforts = @($levels | ForEach-Object { $_.effort })
    if ($efforts -notcontains 'persistent') {
        $levels += [pscustomobject]@{ effort = 'persistent'; description = $PersistentDescription }
        $touched = $true
        Write-Host ">> added 'persistent' effort to: $($m.slug)"
    }
    if ($touched) {
        if ($m.PSObject.Properties['supported_reasoning_levels']) {
            $m.supported_reasoning_levels = $levels
        } else {
            $m | Add-Member -NotePropertyName supported_reasoning_levels -NotePropertyValue $levels -Force
        }
        $changes++
    }
}

# --- Report / write ---
if ($changes -eq 0) {
    Write-Host ">> already up to date: all $($models.Count) model(s) expose persistent mode"
    return
}
if ($DryRun) {
    Write-Host ">> dry run: $changes change(s) planned; catalog not written"
    return
}
if (Test-Path $CatalogPath) { Copy-Item $CatalogPath "$CatalogPath.bak" -Force }
$catalog.models = $models
$catalog | ConvertTo-Json -Depth 20 | Set-Content -Path $CatalogPath -Encoding utf8
Write-Host ">> wrote catalog with persistent mode on $($models.Count) model(s) (backup: $CatalogPath.bak)"