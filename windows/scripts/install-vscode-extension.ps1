# Copies the AI Context Meter bridge extension into VS Code / Cursor / Windsurf.
# The extension writes the active terminal tab (PID + cwd) to %APPDATA%\AIContextMeter\active-terminal.json
# so the HUD can follow the Claude Code / Codex / AGY CLI session running in that tab.
$ErrorActionPreference = 'Stop'
$root = Resolve-Path (Join-Path $PSScriptRoot '..\..')
$src = Join-Path $root 'vscode-extension'
$version = (Get-Content (Join-Path $src 'package.json') -Raw | ConvertFrom-Json).version
$name = "local.ai-context-meter-bridge-$version"
$installed = $false

foreach ($editor in @('.vscode', '.vscode-insiders', '.cursor', '.windsurf')) {
    $base = Join-Path $env:USERPROFILE "$editor\extensions"
    if (-not (Test-Path (Join-Path $env:USERPROFILE $editor))) { continue }
    New-Item -ItemType Directory -Force $base | Out-Null
    Get-ChildItem $base -Directory -Filter 'local.ai-context-meter-bridge-*' -ErrorAction SilentlyContinue |
        Remove-Item -Recurse -Force
    Copy-Item $src (Join-Path $base $name) -Recurse
    Write-Host "Installed bridge extension: $base\$name"
    $installed = $true
}
if (-not $installed) {
    Write-Host 'No VS Code / Cursor / Windsurf installation detected; skipped the bridge extension.'
}
