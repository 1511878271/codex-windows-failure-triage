# Fix the Chromium "personal profile error" dialog that appears after a Codex desktop update.
#
# Root cause (openai/codex#58021): the built-in Chromium PDF viewer component extension is registered
# in "Secure Preferences" with an absolute path to the PREVIOUS version's WindowsApps directory
# (OpenAI.Codex_<oldversion>_...\app\resources\pdf).  Stores updates remove that directory, so the
# protected-preferences check fails on the next launch and Chromium shows:
#   发生个人资料错误 / 系统无法读取您的偏好设置。...
# Deleting the affected "Secure Preferences" files (with the app closed) makes Chromium regenerate
# them pointing at the current version; the dialog stops.  It returns on the next update, so re-run
# this after each update.
#
#   powershell -NoProfile -ExecutionPolicy Bypass -File fix-profile-error.ps1
#   powershell ... -CloseApp     # also closes ChatGPT/Codex if running
#
# Exit codes: 0 nothing stale (or fixed), 2 app running, 1 error.

[CmdletBinding()]
param(
    [string]$PackageName = 'OpenAI.Codex',
    [string]$PackageFamily = 'OpenAI.Codex_2p2nqsd0c76g0',
    [switch]$CloseApp,
    [switch]$WhatIf
)

$ErrorActionPreference = 'Stop'

function Get-ProfileRoots {
    $roots = @()
    $real = Join-Path $env:APPDATA 'Codex\web\Codex'
    if (Test-Path $real) { $roots += $real }
    $virt = Join-Path $env:LOCALAPPDATA ("Packages\{0}\LocalCache\Roaming\Codex\web\Codex" -f $PackageFamily)
    if (Test-Path $virt) { $roots += $virt }
    return $roots
}

$pkg = Get-AppxPackage -Name $PackageName -ErrorAction SilentlyContinue | Select-Object -First 1
if (-not $pkg) { Write-Host "Package $PackageName is not installed."; exit 1 }
$currentVersion = $pkg.Version.ToString()

$running = @(Get-Process ChatGPT -ErrorAction SilentlyContinue) + @(Get-Process codex -ErrorAction SilentlyContinue)
if ($running.Count -gt 0) {
    if ($CloseApp) {
        Write-Host 'Closing Codex desktop processes...'
        Get-Process ChatGPT, codex, extension-host -ErrorAction SilentlyContinue | ForEach-Object { try { $_.Kill() } catch {} }
        Get-CimInstance Win32_Process -Filter "Name='cmd.exe'" -ErrorAction SilentlyContinue |
            Where-Object { $_.CommandLine -match 'codex-chrome-native-host' } |
            ForEach-Object { try { Stop-Process -Id $_.ProcessId -Force } catch {} }
        Start-Sleep -Seconds 3
    } else {
        Write-Host 'Codex is running. Quit ChatGPT/Codex completely (including tray), then re-run.'
        Write-Host 'Or pass -CloseApp to close it automatically.'
        exit 2
    }
}

$staleFiles = @()
foreach ($root in Get-ProfileRoots) {
    $prefs = Get-ChildItem -LiteralPath $root -Recurse -Force -File -Filter 'Secure Preferences' -ErrorAction SilentlyContinue
    foreach ($f in $prefs) {
        $text = Get-Content -LiteralPath $f.FullName -Raw -Encoding UTF8 -ErrorAction SilentlyContinue
        if (-not $text) { continue }
        $versions = @([regex]::Matches($text, 'OpenAI\.Codex_([0-9]+\.[0-9]+\.[0-9]+\.[0-9]+)_x64__2p2nqsd0c76g0') | ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique)
        $otherVersions = @($versions | Where-Object { $_ -ne $currentVersion })
        if ($otherVersions.Count -gt 0) {
            $staleFiles += [pscustomobject]@{ File = $f; Versions = ($otherVersions -join ',') }
        }
    }
}

if ($staleFiles.Count -eq 0) {
    Write-Host ("No stale Secure Preferences found (current version $currentVersion).")
    exit 0
}

$backupDir = Join-Path $env:LOCALAPPDATA ("chatgpt-launcher\secure-prefs-backup-{0}" -f (Get-Date -Format 'yyyyMMdd-HHmmss'))
if (-not $WhatIf) { New-Item -ItemType Directory -Path $backupDir -Force | Out-Null }

foreach ($s in $staleFiles) {
    $rel = $s.File.FullName
    Write-Host ("Stale Secure Preferences (pdf path -> version {0}, current {1}): {2}" -f $s.Versions, $currentVersion, $rel)
    if (-not $WhatIf) {
        $leaf = Split-Path $rel -Leaf
        $parent = Split-Path (Split-Path $rel -Parent) -Leaf
        $dst = Join-Path $backupDir ($parent + '__' + $leaf)
        Copy-Item -LiteralPath $rel -Destination $dst -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath $rel -Force
        Write-Host ("  removed (backup: {0})" -f $dst)
    }
}

Write-Host 'Done. Launch Codex again; Chromium regenerates Secure Preferences pointing at the current version.'
