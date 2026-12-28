param([string]$RunnerRoot = $PSScriptRoot)
$ErrorActionPreference = 'Stop'

$root = [IO.Path]::GetFullPath($RunnerRoot)
if (-not (Test-Path -LiteralPath (Join-Path $root 'vise_core.dll')) -or
    -not (Test-Path -LiteralPath (Join-Path $root 'plugins')) -or
    -not (Test-Path -LiteralPath (Join-Path $root 'scripts'))) {
    throw 'Run this updater from the folder you launch the game from, containing vise_core.dll, plugins, and scripts.'
}

function Assert-GameClosed {
    $busy = @(Get-Process | Where-Object { $_.ProcessName -match 'vodka|gta|vise|larp' })
    if ($busy.Count) {
        throw ('Close the game and launcher first: ' + (($busy | ForEach-Object ProcessName) -join ', '))
    }
}

function Test-PearPackagePath([string]$name) {
    if ($name.Length -gt 240) { return $false }
    $parts = $name.Split('/')
    if ($parts.Count -gt 12) { return $false }
    foreach ($part in $parts) {
        if ($part -cnotmatch '^[A-Za-z0-9][A-Za-z0-9 _.-]*$' -or
            $part.EndsWith('.') -or $part.EndsWith(' ') -or
            $part -match '^(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(?:\.|$)') { return $false }
    }
    if (@('pear-music-version.txt', 'pear-music-updater.ps1', 'Pear Music Update.cmd') -ccontains $name) { return $true }
    if ($name -cmatch '^plugins/(?:ytm_pear_|pear_)[A-Za-z0-9_.-]+\.(?:asi|toml)$') { return $true }
    if ($name -cmatch '^scripts/pear_[A-Za-z0-9_.-]+\.luau$') { return $true }
    if ($name -cmatch '^scripts/pear_[A-Za-z0-9_.-]+/.+$') { return $true }
    if ($name -cmatch '^(?:Pear Music Docs|Pear Music)/.+$') { return $true }
    return $false
}

Assert-GameClosed
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$headers = @{ 'User-Agent' = 'PearMusicUpdater'; 'Accept' = 'application/vnd.github+json';
    'X-GitHub-Api-Version' = '2022-11-28' }
$api = 'https://api.github.com/repos/weskerhelper/pear-music-radio/releases/latest'
Write-Host 'Checking the latest Pear Music release...'
$release = Invoke-RestMethod -Uri $api -Headers $headers -TimeoutSec 15
$tag = [string]$release.tag_name
if ($tag -cnotmatch '^v\d{1,2}\.\d{1,2}\.\d{1,2}$') { throw "Unexpected release version: $tag" }
$available = [version]$tag.Substring(1)
$versionPath = Join-Path $root 'pear-music-version.txt'
$installedTag = if (Test-Path -LiteralPath $versionPath) { (Get-Content -LiteralPath $versionPath -Raw).Trim() } else { 'v0.0.0' }
if ($installedTag -cnotmatch '^v\d{1,2}\.\d{1,2}\.\d{1,2}$') { throw "Unexpected installed version: $installedTag" }
$installed = [version]$installedTag.Substring(1)
if ($available -le $installed) {
    Write-Host "Pear Music $installedTag is current."
    return
}

$assetName = "pear-music-$($tag.Substring(1))-windows-x64.zip"
$asset = @($release.assets | Where-Object { $_.name -ceq $assetName })
if ($asset.Count -ne 1 -or [string]$asset[0].digest -cnotmatch '^sha256:[0-9a-fA-F]{64}$') {
    throw 'The official Windows ZIP or its SHA-256 digest is missing from this release.'
}
$url = "https://github.com/weskerhelper/pear-music-radio/releases/download/$tag/$assetName"
if ([string]$asset[0].browser_download_url -cne $url) { throw 'Unexpected release download URL.' }
$temp = Join-Path ([IO.Path]::GetTempPath()) ("pear-music-update-" + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $temp | Out-Null
$zipPath = Join-Path $temp $assetName
$stage = Join-Path $temp 'stage'
New-Item -ItemType Directory -Path $stage | Out-Null
try {
    Write-Host "Downloading Pear Music $tag..."
    Invoke-WebRequest -Uri $url -OutFile $zipPath -UseBasicParsing -TimeoutSec 120
    $expected = ([string]$asset[0].digest).Substring(7)
    if ((Get-FileHash -LiteralPath $zipPath -Algorithm SHA256).Hash -ine $expected) {
        throw 'The ZIP SHA-256 does not match the digest published by GitHub.'
    }

    Add-Type -AssemblyName System.IO.Compression
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $legacy = $tag -ceq 'v0.2.0'
    $required = @('plugins/ytm_pear_radio.asi', 'plugins/pear_phone_bridge.asi',
        'scripts/pear_phone.luau', 'scripts/pear_radio_hint.luau')
    if (-not $legacy) { $required += 'scripts/pear_radio_volume.luau', 'pear-music-version.txt' }
    if ($available -ge [version]'0.4.0') {
        $required += 'Pear Music Docs/README.md', 'Pear Music Docs/LICENSE',
            'Pear Music Docs/THIRD_PARTY_NOTICES.md',
            'Pear Music Docs/third_party/VISE-LICENSE.txt',
            'Pear Music Docs/third_party/phone-kit-LICENSE-MIT.txt',
            'Pear Music Docs/third_party/Snake-LICENSE.txt'
    }
    $seen = @{}
    $packageFiles = @()
    $archive = [IO.Compression.ZipFile]::OpenRead($zipPath)
    try {
        foreach ($entry in $archive.Entries) {
            $name = $entry.FullName.Replace('\', '/')
            if ($name.EndsWith('/')) { continue }
            if ($legacy -and @('README.md','LICENSE','THIRD_PARTY_NOTICES.md') -ccontains $name) { continue }
            if (-not (Test-PearPackagePath $name) -or $seen.ContainsKey($name)) {
                throw "Unexpected or duplicate ZIP entry: $name"
            }
            $seen[$name] = $true
            $packageFiles += $name
            $output = Join-Path $stage ($name.Replace('/', [IO.Path]::DirectorySeparatorChar))
            New-Item -ItemType Directory -Force -Path (Split-Path $output) | Out-Null
            $inputStream = $entry.Open()
            $outputStream = [IO.File]::Create($output)
            try { $inputStream.CopyTo($outputStream) }
            finally { $outputStream.Dispose(); $inputStream.Dispose() }
        }
    } finally { $archive.Dispose() }
    foreach ($name in $required) { if (-not $seen.ContainsKey($name)) { throw "ZIP is missing $name" } }
    if ($legacy -and -not $seen.ContainsKey('pear-music-version.txt')) {
        Set-Content -LiteralPath (Join-Path $stage 'pear-music-version.txt') -Value $tag -NoNewline
        $seen['pear-music-version.txt'] = $true
    }
    $packageVersion = (Get-Content -LiteralPath (Join-Path $stage 'pear-music-version.txt') -Raw).Trim()
    if ($packageVersion -cne $tag) { throw 'ZIP version does not match its GitHub release.' }

    Assert-GameClosed
    $backup = Join-Path $root ("pear-music-backups\" + (Get-Date -Format 'yyyyMMdd-HHmmss') + '-' + [guid]::NewGuid().ToString('N').Substring(0,8))
    $plan = @()
    foreach ($name in $packageFiles) {
        $relative = $name.Replace('/', [IO.Path]::DirectorySeparatorChar)
        $destination = Join-Path $root $relative
        if ($name -cmatch '^plugins/(?:ytm_pear_|pear_)[A-Za-z0-9_.-]+\.toml$' -and
            (Test-Path -LiteralPath $destination)) { continue }
        $source = Join-Path $stage $relative
        if (-not (Test-Path -LiteralPath $source -PathType Leaf)) { throw "Staged file missing: $name" }
        $plan += [pscustomobject]@{ Name=$name; Path=$destination; Source=$source;
            Backup=(Join-Path $backup $relative); HadFile=(Test-Path -LiteralPath $destination); Remove=$false }
    }
    if ($legacy) {
        foreach ($name in @('plugins\pear_update_test.asi', 'scripts\pear_update_test.luau')) {
            $destination = Join-Path $root $name
            if (Test-Path -LiteralPath $destination) {
                $plan += [pscustomobject]@{ Name=$name; Path=$destination; Source=$null;
                    Backup=(Join-Path $backup $name); HadFile=$true; Remove=$true }
            }
        }
    }
    # Finish every backup and hash check before changing any installed file.
    foreach ($item in $plan) {
        if (-not $item.HadFile) { continue }
        New-Item -ItemType Directory -Force -Path (Split-Path $item.Backup) | Out-Null
        Copy-Item -LiteralPath $item.Path -Destination $item.Backup -Force
        if ((Get-FileHash -LiteralPath $item.Path).Hash -ne (Get-FileHash -LiteralPath $item.Backup).Hash) {
            throw "Backup verification failed: $($item.Name)"
        }
    }
    Assert-GameClosed
    $applied = @()
    try {
        foreach ($item in $plan) {
            $applied += $item
            if ($item.Remove) { Remove-Item -LiteralPath $item.Path; continue }
            New-Item -ItemType Directory -Force -Path (Split-Path $item.Path) | Out-Null
            Copy-Item -LiteralPath $item.Source -Destination $item.Path -Force
            if ((Get-FileHash -LiteralPath $item.Source).Hash -ne (Get-FileHash -LiteralPath $item.Path).Hash) {
                throw "Install verification failed: $($item.Name)"
            }
        }
    } catch {
        foreach ($item in ($applied | Sort-Object -Property Path -Descending)) {
            if ($item.HadFile) { Copy-Item -LiteralPath $item.Backup -Destination $item.Path -Force }
            else { Remove-Item -LiteralPath $item.Path -Force -ErrorAction SilentlyContinue }
        }
        throw
    }
    Write-Host "Installed Pear Music $tag. Backup: $backup"
    Write-Host 'Start the launcher and game to use the update.'
} finally {
    Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue
}
