$ErrorActionPreference = 'Stop'
$project = Split-Path $PSScriptRoot
$fixture = Join-Path $PSScriptRoot 'fixture'
if (Test-Path $fixture) { Remove-Item -LiteralPath $fixture -Recurse -Force }
$runner = Join-Path $fixture 'runner'
$package = Join-Path $fixture 'package'
New-Item -ItemType Directory -Force -Path (Join-Path $runner 'plugins'),(Join-Path $runner 'scripts'),
    (Join-Path $package 'plugins'),(Join-Path $package 'scripts') | Out-Null
Set-Content -LiteralPath (Join-Path $runner 'vise_core.dll') -Value 'fixture'
Set-Content -LiteralPath (Join-Path $runner 'pear-music-version.txt') -Value 'v0.2.0'
Set-Content -LiteralPath (Join-Path $runner 'plugins\ytm_pear_radio.toml') -Value 'custom = true'
Set-Content -LiteralPath (Join-Path $runner 'plugins\ytm_pear_radio.asi') -Value 'old'
foreach ($name in @('plugins\ytm_pear_radio.asi','plugins\pear_phone_bridge.asi',
    'scripts\pear_phone.luau','scripts\pear_radio_hint.luau',
    'scripts\pear_radio_volume.luau','plugins\ytm_pear_radio.toml')) {
    Set-Content -LiteralPath (Join-Path $package $name) -Value "new $name"
}
Set-Content -LiteralPath (Join-Path $package 'pear-music-version.txt') -Value 'v0.3.0'
$zip = Join-Path $fixture 'pear-music-0.3.0-windows-x64.zip'
Compress-Archive -Path (Join-Path $package '*') -DestinationPath $zip
$digest = (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash.ToLowerInvariant()
$script:mockRelease = [pscustomobject]@{
    tag_name = 'v0.3.0'
    assets = @([pscustomobject]@{
        name = 'pear-music-0.3.0-windows-x64.zip'
        digest = "sha256:$digest"
        browser_download_url = 'https://github.com/weskerhelper/pear-music-radio/releases/download/v0.3.0/pear-music-0.3.0-windows-x64.zip'
    })
}
function Invoke-RestMethod { param($Uri,$Headers,$TimeoutSec) return $script:mockRelease }
function Invoke-WebRequest { param($Uri,$OutFile,[switch]$UseBasicParsing,$TimeoutSec) Copy-Item -LiteralPath $script:zip -Destination $OutFile }
$script:zip = $zip
. (Join-Path $project 'pear-music-updater.ps1') -RunnerRoot $runner
if ((Get-Content -LiteralPath (Join-Path $runner 'pear-music-version.txt') -Raw).Trim() -ne 'v0.3.0') { throw 'Version was not updated.' }
if ((Get-Content -LiteralPath (Join-Path $runner 'plugins\ytm_pear_radio.toml') -Raw).Trim() -ne 'custom = true') { throw 'Custom config changed.' }
if ((Get-Content -LiteralPath (Join-Path $runner 'plugins\ytm_pear_radio.asi') -Raw).Trim() -ne 'new plugins\ytm_pear_radio.asi') { throw 'Radio was not replaced.' }
$backups = @(Get-ChildItem -LiteralPath (Join-Path $runner 'pear-music-backups') -Directory)
if ($backups.Count -ne 1 -or (Get-Content -LiteralPath (Join-Path $backups[0].FullName 'plugins\ytm_pear_radio.asi') -Raw).Trim() -ne 'old') {
    throw 'Old radio backup is missing.'
}
Write-Host 'Updater smoke test passed.'
$radioHash = (Get-FileHash -LiteralPath (Join-Path $runner 'plugins\ytm_pear_radio.asi')).Hash
Set-Content -LiteralPath (Join-Path $runner 'pear-music-version.txt') -Value 'v0.2.0'
$script:mockRelease.assets[0].digest = 'sha256:' + ('0' * 64)
$rejected = $false
try { . (Join-Path $project 'pear-music-updater.ps1') -RunnerRoot $runner }
catch { $rejected = $_.Exception.Message -match 'SHA-256' }
if (-not $rejected -or (Get-FileHash -LiteralPath (Join-Path $runner 'plugins\ytm_pear_radio.asi')).Hash -ne $radioHash) {
    throw 'Digest mismatch was not safely rejected.'
}
Write-Host 'Digest rejection test passed.'
