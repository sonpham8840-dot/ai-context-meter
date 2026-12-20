# Builds dist\AIContextMeter.exe (a single ~6 MB file, no runtime needed).
#
# Toolchains, in order of preference:
#   1. MSVC  (rustup default host x86_64-pc-windows-msvc + Visual Studio Build Tools)
#   2. llvm-mingw + the x86_64-pc-windows-gnullvm toolchain (no Visual Studio needed):
#        rustup toolchain install stable-x86_64-pc-windows-gnullvm --profile minimal
#        llvm-mingw from https://github.com/mstorsjo/llvm-mingw/releases (ucrt-x86_64.zip),
#        unpacked under %USERPROFILE%\.llvm-mingw or pointed to by $env:LLVM_MINGW
$ErrorActionPreference = 'Stop'
$root = Resolve-Path (Join-Path $PSScriptRoot '..')
$cargo = Get-Command cargo -ErrorAction SilentlyContinue
if (-not $cargo) { $cargo = Get-Item "$env:USERPROFILE\.cargo\bin\cargo.exe" -ErrorAction SilentlyContinue }
if (-not $cargo) { throw 'Rust is required: https://rustup.rs' }
if ($cargo.Source) { $cargo = $cargo.Source } else { $cargo = $cargo.FullName }

function Find-LlvmMingw {
    if ($env:LLVM_MINGW -and (Test-Path "$env:LLVM_MINGW\bin\x86_64-w64-mingw32-clang.exe")) { return "$env:LLVM_MINGW\bin" }
    $hit = Get-ChildItem "$env:USERPROFILE\.llvm-mingw\*\bin\x86_64-w64-mingw32-clang.exe" -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($hit) { return $hit.DirectoryName }
    return $null
}

Push-Location $root
try {
    $hasMsvc = (& $cargo -vV 2>$null | Select-String 'host: .*msvc') -and (Get-Command link.exe -ErrorAction SilentlyContinue)
    $vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
    if (-not $hasMsvc -and (Test-Path $vswhere)) {
        $hasMsvc = [bool](& $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath)
    }
    $llvm = Find-LlvmMingw
    if ($hasMsvc) {
        & $cargo build --release
    } elseif ($llvm) {
        $env:PATH = "$llvm;$env:PATH"
        & $cargo +stable-x86_64-pc-windows-gnullvm build --release
    } else {
        throw 'No usable linker: install Visual Studio Build Tools (C++), or llvm-mingw + the gnullvm toolchain (see comments in this script).'
    }
    if ($LASTEXITCODE -ne 0) { throw 'cargo build failed' }
    New-Item -ItemType Directory -Force (Join-Path $root 'dist') | Out-Null
    Copy-Item (Join-Path $root 'target\release\AIContextMeter.exe') (Join-Path $root 'dist\AIContextMeter.exe') -Force
    Write-Host "Built $root\dist\AIContextMeter.exe"
} finally {
    Pop-Location
}
