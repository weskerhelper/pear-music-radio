$ErrorActionPreference = 'Stop'
$version = (Get-Content -LiteralPath (Join-Path $PSScriptRoot 'pear-music-version.txt') -Raw).Trim()
if ($version -cnotmatch '^v\d{1,2}\.\d{1,2}\.\d{1,2}$') { throw 'Invalid player version.' }
$plain = $version.Substring(1)
$parts = $plain.Split('.')
$encoded = [int]$parts[0] * 10000 + [int]$parts[1] * 100 + [int]$parts[2]
$cargo = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'radio\Cargo.toml') -Raw
$lock = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'radio\Cargo.lock') -Raw
$bridge = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'phone\phone_bridge.cpp') -Raw
if ($cargo -notmatch ('(?m)^version = "' + [regex]::Escape($plain) + '"\r?$') -or
    $lock -notmatch ('(?s)name = "vi_radio"\s+version = "' + [regex]::Escape($plain) + '"') -or
    $bridge -notmatch ('installed_version = ' + $encoded + '\s*;') -or
    $bridge -notmatch ('PearMusic/' + [regex]::Escape($plain)) -or
    $bridge -notmatch ('view\("' + [regex]::Escape($plain) + '"\)')) {
    throw 'Source, bridge, and package versions do not match.'
}
$folder = Join-Path $PSScriptRoot 'build\player-zip'
if (-not ([IO.Path]::GetFullPath($folder)).StartsWith(([IO.Path]::GetFullPath((Join-Path $PSScriptRoot 'build')) + [IO.Path]::DirectorySeparatorChar), [StringComparison]::OrdinalIgnoreCase)) {
    throw 'Unsafe player staging path.'
}
if (Test-Path -LiteralPath $folder) { Remove-Item -LiteralPath $folder -Recurse -Force }
New-Item -ItemType Directory -Path $folder | Out-Null
$files = @{
    'radio\target\release\vi_radio.dll' = 'plugins\ytm_pear_radio.asi'
    'radio\ytm_pear_radio.toml' = 'plugins\ytm_pear_radio.toml'
    'build\pear_phone_bridge.asi' = 'plugins\pear_phone_bridge.asi'
    'phone\pear_phone.luau' = 'scripts\pear_phone.luau'
    'phone\pear_radio_hint.luau' = 'scripts\pear_radio_hint.luau'
    'phone\pear_radio_volume.luau' = 'scripts\pear_radio_volume.luau'
    'phone\pear_phone\icon.png' = 'scripts\pear_phone\icon.png'
    'pear-music-version.txt' = 'pear-music-version.txt'
    'pear-music-updater.ps1' = 'pear-music-updater.ps1'
    'Pear Music Update.cmd' = 'Pear Music Update.cmd'
    'README.md' = 'Pear Music Docs\README.md'
    'LICENSE' = 'Pear Music Docs\LICENSE'
    'THIRD_PARTY_NOTICES.md' = 'Pear Music Docs\THIRD_PARTY_NOTICES.md'
    'third_party\VISE-LICENSE.txt' = 'Pear Music Docs\third_party\VISE-LICENSE.txt'
    'third_party\phone-kit-LICENSE-MIT.txt' = 'Pear Music Docs\third_party\phone-kit-LICENSE-MIT.txt'
    'third_party\Snake-LICENSE.txt' = 'Pear Music Docs\third_party\Snake-LICENSE.txt'
}
foreach ($item in $files.GetEnumerator()) {
    $source = Join-Path $PSScriptRoot $item.Key
    if (-not (Test-Path -LiteralPath $source)) { throw "Missing $($item.Key)" }
    $destination = Join-Path $folder $item.Value
    New-Item -ItemType Directory -Force -Path (Split-Path $destination) | Out-Null
    Copy-Item -LiteralPath $source -Destination $destination
}
$zip = Join-Path $PSScriptRoot ("build\pear-music-$($version.Substring(1))-windows-x64.zip")
Compress-Archive -Path (Join-Path $folder '*') -DestinationPath $zip -Force
Add-Type -AssemblyName System.IO.Compression.FileSystem
$archive = [IO.Compression.ZipFile]::OpenRead($zip)
try {
    $actual = @($archive.Entries | Where-Object { $_.Length -gt 0 } |
        ForEach-Object { $_.FullName.Replace('\', '/') } | Sort-Object)
    $expected = @($files.Values | ForEach-Object { $_.Replace('\', '/') } | Sort-Object)
    if (@(Compare-Object -ReferenceObject $expected -DifferenceObject $actual).Count -ne 0 -or
        @($actual | Where-Object { $_ -match '(^|/)(target|build)/|\.exe$|\.pdb$|build_script' }).Count -ne 0) {
        throw 'Player ZIP contains an unexpected or build-only file.'
    }
} finally { $archive.Dispose() }
& (Join-Path $PSScriptRoot 'tests\previous-updater-smoke.ps1') -ZipPath $zip
Get-FileHash -LiteralPath $zip -Algorithm SHA256 | Select-Object Path,Hash
