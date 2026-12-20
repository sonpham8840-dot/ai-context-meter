# Stops AI Context Meter, removes it, start-on-login and the bridge extension.
# Settings in %APPDATA%\AIContextMeter are kept; pass -Purge to delete them too.
param([switch]$Purge)
Get-Process AIContextMeter -ErrorAction SilentlyContinue | Stop-Process -Force
Remove-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run' -Name 'AIContextMeter' -ErrorAction SilentlyContinue
Remove-Item (Join-Path $env:LOCALAPPDATA 'Programs\AIContextMeter') -Recurse -Force -ErrorAction SilentlyContinue
foreach ($editor in @('.vscode', '.vscode-insiders', '.cursor', '.windsurf')) {
    Get-ChildItem (Join-Path $env:USERPROFILE "$editor\extensions") -Directory -Filter 'local.ai-context-meter-bridge-*' -ErrorAction SilentlyContinue |
        Remove-Item -Recurse -Force
}
if ($Purge) {
    Remove-Item (Join-Path $env:APPDATA 'AIContextMeter') -Recurse -Force -ErrorAction SilentlyContinue
    Write-Host 'Removed settings.'
}
Write-Host 'AI Context Meter uninstalled.'
