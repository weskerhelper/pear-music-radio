$ErrorActionPreference = 'Stop'
$project = Split-Path $PSScriptRoot
$fixture = Join-Path $PSScriptRoot 'fixture'
if (-not ([IO.Path]::GetFullPath($fixture)).StartsWith(([IO.Path]::GetFullPath($PSScriptRoot) + [IO.Path]::DirectorySeparatorChar), [StringComparison]::OrdinalIgnoreCase)) {
    throw 'Unsafe fixture path.'
}
if (Test-Path $fixture) { Remove-Item -LiteralPath $fixture -Recurse -Force }
$runner = Join-Path $fixture 'runner'
$package = Join-Path $fixture 'package'
New-Item -ItemType Directory -Force -Path (Join-Path $runner 'plugins'),(Join-Path $runner 'scripts'),
    (Join-Path $package 'plugins'),(Join-Path $package 'scripts') | Out-Null
Set-Content -LiteralPath (Join-Path $runner 'vise_core.dll') -Value 'fixture'
Set-Content -LiteralPath (Join-Path $runner 'pear-music-version.txt') -Value 'v0.4.0'
Set-Content -LiteralPath (Join-Path $runner 'plugins\ytm_pear_radio.toml') -Value 'custom = true'
Set-Content -LiteralPath (Join-Path $runner 'plugins\ytm_pear_radio.asi') -Value 'old'
foreach ($name in @('plugins\ytm_pear_radio.asi','plugins\pear_phone_bridge.asi',
    'scripts\pear_phone.luau','scripts\pear_radio_hint.luau',
    'scripts\pear_radio_volume.luau','plugins\ytm_pear_radio.toml')) {
    Set-Content -LiteralPath (Join-Path $package $name) -Value "new $name"
}
foreach ($name in @('README.md','LICENSE','THIRD_PARTY_NOTICES.md',
    'third_party/VISE-LICENSE.txt','third_party/phone-kit-LICENSE-MIT.txt',
    'third_party/Snake-LICENSE.txt')) {
    $destination = Join-Path $package ('Pear Music Docs/' + $name)
    New-Item -ItemType Directory -Force -Path (Split-Path $destination) | Out-Null
    Copy-Item -LiteralPath (Join-Path $project $name) -Destination $destination
}
New-Item -ItemType Directory -Force -Path (Join-Path $package 'scripts/pear_phone') | Out-Null
Set-Content -LiteralPath (Join-Path $package 'scripts/pear_phone/new-theme.png') -Value 'new phone asset'
Set-Content -LiteralPath (Join-Path $package 'plugins/pear_extra.asi') -Value 'new Pear plugin'
Set-Content -LiteralPath (Join-Path $package 'Pear Music Docs/CHANGELOG.md') -Value 'new guide'
Set-Content -LiteralPath (Join-Path $package 'pear-music-version.txt') -Value 'v0.4.1'
$zip = Join-Path $fixture 'pear-music-0.4.1-windows-x64.zip'
Compress-Archive -Path (Join-Path $package '*') -DestinationPath $zip
$digest = (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash.ToLowerInvariant()
$script:mockRelease = [pscustomobject]@{
    tag_name = 'v0.4.1'
    assets = @([pscustomobject]@{
        name = 'pear-music-0.4.1-windows-x64.zip'
        digest = "sha256:$digest"
        browser_download_url = 'https://github.com/weskerhelper/pear-music-radio/releases/download/v0.4.1/pear-music-0.4.1-windows-x64.zip'
    })
}
function Invoke-RestMethod { param($Uri,$Headers,$TimeoutSec) return $script:mockRelease }
function Invoke-WebRequest { param($Uri,$OutFile,[switch]$UseBasicParsing,$TimeoutSec) Copy-Item -LiteralPath $script:zip -Destination $OutFile }
$script:zip = $zip
. (Join-Path $project 'pear-music-updater.ps1') -RunnerRoot $runner
if ((Get-Content -LiteralPath (Join-Path $runner 'pear-music-version.txt') -Raw).Trim() -ne 'v0.4.1') { throw 'Version was not updated.' }
if (-not (Test-Path -LiteralPath (Join-Path $runner 'Pear Music Docs/README.md'))) { throw 'Player README was not installed.' }
foreach ($name in @('scripts/pear_phone/new-theme.png', 'plugins/pear_extra.asi', 'Pear Music Docs/CHANGELOG.md')) {
    if (-not (Test-Path -LiteralPath (Join-Path $runner $name))) { throw "New Pear file was not installed: $name" }
}
if ((Get-Content -LiteralPath (Join-Path $runner 'plugins\ytm_pear_radio.toml') -Raw).Trim() -ne 'custom = true') { throw 'Custom config changed.' }
if ((Get-Content -LiteralPath (Join-Path $runner 'plugins\ytm_pear_radio.asi') -Raw).Trim() -ne 'new plugins\ytm_pear_radio.asi') { throw 'Radio was not replaced.' }
$backups = @(Get-ChildItem -LiteralPath (Join-Path $runner 'pear-music-backups') -Directory)
if ($backups.Count -ne 1 -or (Get-Content -LiteralPath (Join-Path $backups[0].FullName 'plugins\ytm_pear_radio.asi') -Raw).Trim() -ne 'old') {
    throw 'Old radio backup is missing.'
}
Write-Host 'Updater smoke test passed.'
$radioHash = (Get-FileHash -LiteralPath (Join-Path $runner 'plugins\ytm_pear_radio.asi')).Hash
Set-Content -LiteralPath (Join-Path $runner 'pear-music-version.txt') -Value 'v0.4.0'
$script:mockRelease.assets[0].digest = 'sha256:' + ('0' * 64)
$rejected = $false
try { . (Join-Path $project 'pear-music-updater.ps1') -RunnerRoot $runner }
catch { $rejected = $_.Exception.Message -match 'SHA-256' }
if (-not $rejected -or (Get-FileHash -LiteralPath (Join-Path $runner 'plugins\ytm_pear_radio.asi')).Hash -ne $radioHash) {
    throw 'Digest mismatch was not safely rejected.'
}
Write-Host 'Digest rejection test passed.'

$unsafePackage = Join-Path $fixture 'unsafe-package'
New-Item -ItemType Directory -Path $unsafePackage | Out-Null
Copy-Item -Path (Join-Path $package '*') -Destination $unsafePackage -Recurse
Set-Content -LiteralPath (Join-Path $unsafePackage 'plugins/unrelated.asi') -Value 'should not install'
$unsafeZip = Join-Path $fixture 'unsafe.zip'
Compress-Archive -Path (Join-Path $unsafePackage '*') -DestinationPath $unsafeZip
$script:zip = $unsafeZip
$script:mockRelease.assets[0].digest = 'sha256:' + (Get-FileHash -LiteralPath $unsafeZip -Algorithm SHA256).Hash.ToLowerInvariant()
$rejected = $false
try { . (Join-Path $project 'pear-music-updater.ps1') -RunnerRoot $runner }
catch { $rejected = $_.Exception.Message -match 'Unexpected or duplicate ZIP entry' }
if (-not $rejected -or (Test-Path -LiteralPath (Join-Path $runner 'plugins/unrelated.asi')) -or
    (Get-FileHash -LiteralPath (Join-Path $runner 'plugins/ytm_pear_radio.asi')).Hash -ne $radioHash) {
    throw 'Unsafe new file was not rejected before installation.'
}
Write-Host 'Unrelated plugin rejection test passed.'
