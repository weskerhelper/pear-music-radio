param([Parameter(Mandatory=$true)][string]$ZipPath)
$ErrorActionPreference = 'Stop'
$project = Split-Path $PSScriptRoot
$zip = [IO.Path]::GetFullPath($ZipPath)
Add-Type -AssemblyName System.IO.Compression.FileSystem
$archive = [IO.Compression.ZipFile]::OpenRead($zip)
try {
    $versionEntry = $archive.GetEntry('pear-music-version.txt')
    if (-not $versionEntry) { throw 'Candidate ZIP has no version marker.' }
    $reader = [IO.StreamReader]::new($versionEntry.Open())
    try { $candidateTag = $reader.ReadToEnd().Trim() }
    finally { $reader.Dispose() }
} finally { $archive.Dispose() }
if ($candidateTag -cnotmatch '^v\d{1,2}\.\d{1,2}\.\d{1,2}$') { throw 'Invalid candidate version.' }
$candidate = [version]$candidateTag.Substring(1)
$previous = $null
foreach ($tag in (& git -C $project tag --list 'v*')) {
    if ($tag -cnotmatch '^v\d{1,2}\.\d{1,2}\.\d{1,2}$') { continue }
    $number = [version]$tag.Substring(1)
    if ($number -lt $candidate -and ($null -eq $previous -or $number -gt $previous.Number)) {
        $previous = [pscustomobject]@{ Tag=$tag; Number=$number }
    }
}
if (-not $previous) { Write-Host 'No earlier stable updater to test.'; return }
$source = (& git -C $project show ($previous.Tag + ':pear-music-updater.ps1') | Out-String)
if ($LASTEXITCODE -ne 0 -or -not $source) { throw "Cannot read updater from $($previous.Tag)." }

$tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\') + '\'
$fixture = Join-Path $tempRoot ('pear-music-compat-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $fixture | Out-Null
try {
    $priorScript = Join-Path $fixture 'prior-updater.ps1'
    [IO.File]::WriteAllText($priorScript, $source)
    $runner = Join-Path $fixture 'runner'
    New-Item -ItemType Directory -Force -Path (Join-Path $runner 'plugins'),(Join-Path $runner 'scripts') | Out-Null
    Set-Content -LiteralPath (Join-Path $runner 'vise_core.dll') -Value 'test runner'
    Set-Content -LiteralPath (Join-Path $runner 'pear-music-version.txt') -Value $previous.Tag
    $assetName = "pear-music-$($candidateTag.Substring(1))-windows-x64.zip"
    if ([IO.Path]::GetFileName($zip) -cne $assetName) { throw 'Candidate ZIP name does not match version.' }
    $digest = (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash.ToLowerInvariant()
    $script:compatRelease = [pscustomobject]@{
        tag_name = $candidateTag
        assets = @([pscustomobject]@{
            name = $assetName
            digest = "sha256:$digest"
            browser_download_url = "https://github.com/weskerhelper/pear-music-radio/releases/download/$candidateTag/$assetName"
        })
    }
    $script:compatZip = $zip
    function Invoke-RestMethod { param($Uri,$Headers,$TimeoutSec) return $script:compatRelease }
    function Invoke-WebRequest { param($Uri,$OutFile,[switch]$UseBasicParsing,$TimeoutSec)
        Copy-Item -LiteralPath $script:compatZip -Destination $OutFile }
    function Get-Process { return @() }
    . $priorScript -RunnerRoot $runner
    $installed = (Get-Content -LiteralPath (Join-Path $runner 'pear-music-version.txt') -Raw).Trim()
    if ($installed -cne $candidateTag) { throw 'Previous updater did not install candidate version.' }
    Write-Host "$($previous.Tag) updater accepted $candidateTag ZIP."
} finally {
    if ([IO.Path]::GetFullPath($fixture).StartsWith($tempRoot, [StringComparison]::OrdinalIgnoreCase) -and
        (Split-Path $fixture -Leaf) -match '^pear-music-compat-[0-9a-f]{32}$') {
        Remove-Item -LiteralPath $fixture -Recurse -Force -ErrorAction SilentlyContinue
    }
}
