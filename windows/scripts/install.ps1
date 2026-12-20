# Installs AI Context Meter (Rust build) for the current user:
#   1. builds dist\AIContextMeter.exe if it is missing (or pass -Exe to use a downloaded one)
#   2. copies it to %LOCALAPPDATA%\Programs\AIContextMeter
#   3. installs the VS Code / Cursor / Windsurf bridge extension
#   4. registers start-on-login (HKCU\...\Run) and starts the app
param([string]$Exe)
$ErrorActionPreference = 'Stop'
$root = Resolve-Path (Join-Path $PSScriptRoot '..')
if (-not $Exe) {
    $Exe = Join-Path $root 'dist\AIContextMeter.exe'
    if (-not (Test-Path $Exe)) { & (Join-Path $PSScriptRoot 'build.ps1') }
}
$target = Join-Path $env:LOCALAPPDATA 'Programs\AIContextMeter'
New-Item -ItemType Directory -Force $target | Out-Null
Get-Process AIContextMeter -ErrorAction SilentlyContinue | Stop-Process -Force
Start-Sleep -Milliseconds 300
Copy-Item $Exe (Join-Path $target 'AIContextMeter.exe') -Force

& (Join-Path $PSScriptRoot 'install-vscode-extension.ps1')

$installed = Join-Path $target 'AIContextMeter.exe'
Set-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run' -Name 'AIContextMeter' -Value "`"$installed`""
Start-Process -FilePath $installed
Write-Host "Installed to $installed and registered start on login. Look for the ring icon in the system tray."
